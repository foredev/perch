# Perch Milestone 5 Implementation Plan — The Topic Tree

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 4: `2026-09-09-perch-milestone-4.md`.

**Goal:** The topic namespace becomes browsable. An outline with per-node message counts,
rates, retained markers and the latest value; selecting a node inspects that topic;
retained values can be cleared.

**Architecture:** The outline is materialized lazily from the expansion set — a broker with
200 000 topics must cost only the rows actually on screen. Node rows come from `PerchCore`
so their content and ordering are tested without a screen. Clearing a retained value is a
publish that changes broker state, so it is confirmed in the UI and proved against a real
broker in tests.

**Tech Stack:** As Milestone 4, plus `DisclosureGroup` rows in a `List`.

---

## Task 1: The outline model

**Files:**
- Create: `Sources/PerchCore/Ingest/TopicOutline.swift`
- Modify: `Sources/PerchCore/Ingest/TopicTree.swift`
- Test: `Tests/PerchCoreTests/TopicOutlineTests.swift`

`TopicOutline.rows(expanded:)` returns a flat list of visible rows with depth, so the view
renders a `List` without recursion and without building nodes nobody can see.

**Tests first:**
1. `collapsedOutlineShowsOnlyRoots`
2. `expandingARootRevealsItsChildrenOnly`
3. `depthIsReportedForIndentation`
4. `rowsAreSortedByNameAtEveryLevel`
5. `leafRowsAreNotExpandable`
6. `expandingAnUnknownPathIsIgnored`
7. `hugeTreeCostsOnlyTheVisibleRows` — 50 000 topics, one root expanded, time-bounded
8. `nodeCarriesCountRateRetainedAndChildCount`
9. `cappedTreeIsReported` so the view can say so

## Task 2: Latest value per node

**Files:**
- Modify: `Sources/PerchCore/Ingest/TopicOutline.swift`, `MessageStream.swift`
- Test: `Tests/PerchCoreTests/TopicOutlineTests.swift`

A node's latest message is found through its `lastMessageID` and the ring's binary search —
no scan, no copy.

**Tests first:**
1. `latestValueForALeafIsItsMostRecentMessage`
2. `latestValueIsNilForAnInteriorNodeThatNeverReceivedAMessage` — `fore` is a path segment,
   not a topic
3. `latestValueIsNilOnceTheMessageHasBeenEvictedFromTheRing`
4. `previewIsBoundedForAHugePayload`

**Commit** `feat: add topic outline with latest values`

---

## Task 3: Clearing retained values

**Files:**
- Modify: `Sources/PerchCore/Broker/BrokerConnection.swift`, `AppModel.swift`
- Test: `Tests/PerchCoreTests/IntegrationTests.swift`

`clearRetained(topic:)` publishes a zero-byte retained message at QoS 1 — the only way to
forget a retained value in MQTT.

**Tests:**
1. `clearingRetainedRemovesItFromTheBroker` — set retained, clear, reconnect a fresh
   client and assert nothing arrives
2. `clearingRetainedClearsTheTreeFlag`
3. `clearingRetainedOnADisconnectedConnectionThrows`
4. `clearingRetainedIsRecordedAsAnEvent` — it changes broker state, so it belongs in the log

**Commit** `feat: clear retained values`

---

## Task 4: Tree filtering

**Files:**
- Modify: `Sources/PerchCore/Ingest/TopicOutline.swift`
- Test: `Tests/PerchCoreTests/TopicOutlineTests.swift`

A search string narrows the outline to matching nodes and their ancestors, so matches stay
in context.

**Tests first:**
1. `searchKeepsMatchingLeavesAndTheirAncestors`
2. `searchIsCaseInsensitive`
3. `searchMatchesAnyPathSegment`
4. `nonMatchingBranchesDisappear`
5. `searchAutomaticallyRevealsMatches` — a match deep in a collapsed branch is visible
6. `emptySearchRestoresTheExpansionSet`

**Commit** `feat: filter the topic tree`

---

## Task 5: The tree pane UI

**Files:**
- Create: `Sources/Perch/TopicTreeView.swift`
- Modify: `Sources/Perch/RootView.swift`, `MessagePane.swift`

Rows show name, count, rate, a retained pin, and the latest value's preview. Context menu:
Copy topic, Filter stream to this topic, Clear retained (confirmed). A banner when the tree
is capped. Selecting a node filters the stream to that topic.

**Commit** `feat: add the topic tree pane`

---

## Task 6: Verify

Live broker, a realistic hierarchy, screenshots via `scripts/ui/`, and a retained value
cleared through the UI with the broker confirming it is gone.

**Commit** `docs: record milestone 5 verification`

---

## Definition of done

- 50 000-topic tree browsable with only visible rows materialized
- Counts, rates and retained flags correct at every level
- Clearing a retained value verified gone by an independent client
- Selecting a node filters the stream to that topic
- `swift test` green with and without Docker
