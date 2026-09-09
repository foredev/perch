# Perch Milestone 3 Implementation Plan — Ingest

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 2: `2026-09-09-perch-milestone-2.md`.

**Goal:** Perch absorbs a firehose. Subscribed messages land in a bounded ring buffer and a
topic tree, with per-topic counts and rates, at thousands of messages per second, without
the network path ever touching the UI and with memory that cannot grow without bound.

**Architecture:** `MessageStore` owns a `MessageRing` (fixed capacity, byte budget) and a
`TopicTree`, guarded by a lock rather than an actor — ingest happens on NIO event-loop
threads and must never suspend. Topics are interned to integer ids on first sight, so the
hot path does no repeated string parsing or hashing of long topics. The UI never reads the
store directly: a coalescer publishes a snapshot at most once per display frame.

The UI itself is Milestone 4 (stream, detail pane) and Milestone 5 (tree pane). This
milestone ends with messages counted and visible as a rate in the sidebar, and with
benchmarks that fail if ingest gets slower.

**Tech Stack:** As Milestone 2, plus `os_unfair_lock` for the hot path and Swift Testing's
`.timeLimit` for the throughput guards.

---

## Task 1: Message and the ring buffer

**Files:**
- Create: `Sources/PerchCore/Ingest/Message.swift`, `MessageRing.swift`
- Test: `Tests/PerchCoreTests/MessageRingTests.swift`

```swift
public struct Message: Sendable, Identifiable {
    public let id: UInt64          // monotonic sequence, assigned on ingest
    public let topicID: TopicID
    public let payload: Data
    public let qos: QoS
    public let retained: Bool
    public let timestamp: Date
}
```

`MessageRing` is fixed-capacity with a total payload byte budget. Full means overwrite the
oldest and count the drop; it never blocks the producer and never grows.

**Tests first:**
1. `appendingBeyondCapacityOverwritesOldest`
2. `sequenceNumbersAreMonotonicAcrossWraparound`
3. `exceedingTheByteBudgetEvictsOldestUntilItFits`
4. `oneOversizedPayloadDoesNotEmptyTheRing` — a single 2 MB message must not evict everything
5. `droppedCountIsReported`
6. `snapshotIsStableWhileAppendsContinue` — take a snapshot, keep appending, snapshot unchanged
7. `mostRecentReturnsNewestFirst`
8. `concurrentAppendsFromManyTasksLoseNothing` — run under `--sanitize=thread`

**Commit** `feat: add bounded message ring`

---

## Task 2: Topic interning and the topic tree

**Files:**
- Create: `Sources/PerchCore/Ingest/TopicIndex.swift`, `TopicTree.swift`
- Test: `Tests/PerchCoreTests/TopicTreeTests.swift`

`TopicIndex` maps a topic string to a `TopicID` once; the hot path then works in integers.
`TopicTree` holds one node per level with `messageCount`, `lastMessageID`, `retained`, and
a `RateMeter`.

**Tests first:**
1. `sameTopicInternsToTheSameID`
2. `differentTopicsGetDifferentIDs`
3. `insertingBuildsOneNodePerLevel` — `a/b/c` yields 3 nodes
4. `countsAccumulateAtEveryLevel` — a message on `a/b/c` counts for `a`, `a/b`, `a/b/c`
5. `retainedFlagIsSetAndCleared` — a retained message marks the node; an empty retained
   payload clears it, which is how "clear retained" is meant to look
6. `nodeCapStopsCreatingNodesButNotCounting` — past the cap, messages still count on
   existing nodes and the tree reports that it is capped
7. `emptyLevelsArePreserved` — `a//b` is three levels in MQTT, not two
8. `leadingSlashIsALevel`
9. `systemTopicsAreKeptSeparate` — `$SYS/...` does not merge into ordinary topics
10. `childrenAreSortedForStableDisplay`

**Commit** `feat: add topic interning and topic tree`

---

## Task 3: Rate meters

**Files:**
- Create: `Sources/PerchCore/Ingest/RateMeter.swift`
- Test: `Tests/PerchCoreTests/RateMeterTests.swift`

Exponentially weighted rate with an injected time source, so it is tested by arithmetic
rather than by sleeping.

**Tests first:**
1. `steadyRateConvergesToTheTrueRate` — 100/s fed for 10 s reads ~100/s
2. `rateDecaysToZeroWhenTrafficStops`
3. `burstDoesNotSpikeAboveThePeakRate`
4. `rateIsZeroBeforeAnyMessage`
5. `clockGoingBackwardsIsIgnored` — a system clock adjustment must not produce a negative rate

**Commit** `feat: add per-topic rate meters`

---

## Task 4: The message store

**Files:**
- Create: `Sources/PerchCore/Ingest/MessageStore.swift`
- Test: `Tests/PerchCoreTests/MessageStoreTests.swift`

Combines ring, index and tree behind one lock; marks itself dirty on ingest.

**Tests first:**
1. `ingestingAMessageUpdatesRingAndTree`
2. `dirtyFlagIsSetOnIngestAndClearedByDrain`
3. `drainWithNoTrafficReportsNothingToDo`
4. `statisticsCountTotalAndDropped`
5. `clearResetsEverything`
6. `pausedStoreKeepsIngestingButStopsDraining` — pause is a UI concern, not a network one

**Commit** `feat: add message store`

---

## Task 5: Frame coalescing

**Files:**
- Create: `Sources/PerchCore/Ingest/Coalescer.swift`
- Test: `Tests/PerchCoreTests/CoalescerTests.swift`

Publishes at most one snapshot per interval regardless of ingest rate.

**Tests first:**
1. `tenThousandIngestsProduceAtMostOneFlushPerInterval`
2. `flushIsSkippedEntirelyWhenNothingChanged`
3. `stoppingPreventsFurtherFlushes`

**Commit** `feat: coalesce UI updates to one per frame`

---

## Task 6: Wire ingest into the connection

**Files:**
- Modify: `Sources/PerchCore/Broker/BrokerConnection.swift`, `Sources/PerchCore/AppModel.swift`,
  `Sources/Perch/ConnectionsSidebar.swift`
- Test: `Tests/PerchCoreTests/IntegrationTests.swift`

`BrokerConnection` gains a `MessageStore` and pumps `createPublishListener()` into it.

**Tests:**
1. `subscribedMessagesReachTheStore` — publish from a second client, assert it arrives
2. `retainedMessagesArriveOnSubscribe`
3. `messagesKeepArrivingAcrossAReconnect` — the case that matters after Milestone 2's bug
4. `payloadBytesSurviveExactly` — binary payload compared byte for byte

Sidebar rows show `1 234 msgs · 12.4/s` while connected.

**Commit** `feat: pump subscribed messages into the store`

---

## Task 7: Throughput guards

**Files:**
- Test: `Tests/PerchCoreTests/ThroughputTests.swift`

1. `ingestOfTwoHundredThousandMessagesStaysUnderBudget` — synthetic, no broker; asserts
   both wall-clock and that memory stayed bounded (ring never exceeds its budget)
2. `tenThousandRealMessagesArriveWithoutLoss` — through Mosquitto at QoS 0, allowing for
   broker-side drops but asserting Perch itself loses none of what it received
3. `topicExplosionOfFiftyThousandTopicsStaysBounded`

These exist so a future change cannot quietly make Perch slow; they print the measured
figures so a regression is legible.

**Commit** `test: guard ingest throughput`

---

## Definition of done

- 200 000 synthetic messages ingested well under a second, memory bounded
- 10 000 real messages through Mosquitto with nothing lost inside Perch
- No allocation of a `String` per message on the hot path
- Sidebar shows a live message count and rate in the running app
- `swift test` green with and without Docker


---

## Outcome

Complete. 187 tests green with and without Docker.

Measured on an M-series Mac, release build:

| Guard | Result |
|---|---|
| Synthetic ingest, single producer | 874 624 msg/s |
| Synthetic ingest, 8 concurrent producers | 725 220 msg/s |
| 100 000 messages with the coalescer running | 834 781 msg/s, 5 flushes |
| 10 000 messages through real Mosquitto | 10 000 received, 0 dropped in Perch |
| 50 000 distinct topics, cap 20 000 | 20 000 nodes, capped flag set, 0.042 s |
| 200 000 messages into a 10 000 ring | 10 000 held, 190 000 counted as dropped |

The "5 flushes for 100 000 messages" line is the design thesis holding: ingest cost
does not scale with UI updates.

Two things the tests corrected rather than confirmed:

**Rate reads needed an explicit evaluation time.** `TopicTree` computed rates against
`Date()` internally, which made them untestable and snapshots irreproducible. With
`asOf:` exposed, one of my own assertions turned out to be wrong: one second of
100/s traffic read through a two-second window is ~40/s, not ~100/s.

**Locale.** The traffic-summary tests asserted a comma as the grouping separator; this
machine's locale groups with a non-breaking space. The formatting was right and the
test was wrong — it now compares digits, not separators.

Verification was done headlessly: the display was locked partway through, so the
sidebar's traffic line was moved into `PerchCore` as `TrafficSummary` and tested
there rather than by screenshot. What remains unverified visually is only that the
line renders in the row — the wording, rounding, pluralisation, dropped-message and
capped-tree cases are all covered by tests.
