# Perch Milestone 4 Implementation Plan — The Stream

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 3: `2026-09-09-perch-milestone-3.md`.

**Goal:** Perch becomes usable. Every message is visible in a virtualized, filterable
stream; selecting one shows its payload pretty-printed as JSON, as text, or as a hex dump,
with its MQTT 5 properties.

**Architecture:** Formatting and filtering are pure functions in `PerchCore`, tested
without a screen — the display was locked during Milestone 3 and that turned out to be the
right pressure: string formatting belongs in testable code, not in a view. The stream view
reads a coalesced snapshot and never touches the ring per message. `Table` is
NSTableView-backed, so row reuse is the framework's job; ours is to keep the row model
cheap and to slice, never copy, the history.

**Tech Stack:** As Milestone 3, plus `Table`, `TextEditor` for payload display, and
`MQTTProperties` from mqtt-nio for MQTT 5 metadata.

---

## Task 1: Payload formatting

**Files:**
- Create: `Sources/PerchCore/Payload/PayloadFormat.swift`, `PayloadFormatter.swift`
- Test: `Tests/PerchCoreTests/PayloadFormatterTests.swift`

```swift
public enum PayloadFormat: Sendable, Equatable { case json, text, binary, empty }
```

`PayloadFormatter.format(_:)` returns the detected format plus display text. JSON is
pretty-printed with sorted keys off (insertion order preserved is not possible with
JSONSerialization, so key order is documented as sorted); invalid JSON falls back to text
with the parse error attached, never discarding the raw bytes.

**Tests first:**
1. `objectAndArrayAreDetectedAsJSON`
2. `bareNumberIsNotTreatedAsJSON` — `42` is a plain text payload in practice
3. `invalidJSONFallsBackToTextAndKeepsTheRawBytes`
4. `invalidJSONReportsTheParseError`
5. `jsonIsPrettyPrintedWithIndentation`
6. `nonUTF8BytesBecomeAHexDump` — never replacement characters
7. `hexDumpShowsOffsetsBytesAndASCII`
8. `emptyPayloadIsItsOwnFormat` — an empty retained payload is meaningful, not an error
9. `payloadsOverOneMegabyteAreTruncatedWithAMarker`
10. `truncationHappensOnAByteBoundaryNotMidCharacter`
11. `crlfAndTabsSurviveTextDisplay`
12. `veryLongSingleLineDoesNotHangFormatting` — 5 MB of one line, time-bounded

**Commit** `feat: add payload formatting`

---

## Task 2: MQTT 5 properties on messages

**Files:**
- Modify: `Sources/PerchCore/Ingest/Message.swift`, `Sources/PerchCore/Broker/BrokerConnection.swift`
- Test: `Tests/PerchCoreTests/MessagePropertiesTests.swift`, `IntegrationTests.swift`

```swift
public struct MessageProperties: Sendable, Equatable {
    public var userProperties: [(name: String, value: String)]
    public var contentType: String?
    public var responseTopic: String?
    public var correlationData: Data?
}
```

**Tests first:**
1. `messagesHaveNoPropertiesByDefault` — MQTT 3.1.1 must not invent any
2. `userPropertiesArePreservedInOrder` — duplicates with the same name are legal
3. `propertiesAreDisplayedAsNameValuePairs`

**Integration:** publish with `-D publish user-property` via mosquitto_pub on a v5
connection and assert the property arrives.

**Commit** `feat: carry MQTT 5 properties through to the message`

---

## Task 3: Topic filters and stream filtering

**Files:**
- Create: `Sources/PerchCore/Ingest/TopicFilter.swift`, `MessageFilter.swift`
- Test: `Tests/PerchCoreTests/TopicFilterTests.swift`, `MessageFilterTests.swift`

`TopicFilter` implements MQTT wildcard matching properly, including the `$`-topic rules
that trip up most implementations.

**Tests first (TopicFilter):**
1. `exactTopicMatches`
2. `singleLevelWildcardMatchesOneLevelOnly`
3. `multiLevelWildcardMatchesRemainingLevels`
4. `multiLevelWildcardMatchesTheParentItself` — `a/#` matches `a`, per spec
5. `hashAloneMatchesEverythingExceptDollarTopics` — `#` must not match `$SYS/...`
6. `plusAtRootDoesNotMatchDollarTopics`
7. `explicitDollarPrefixMatchesSystemTopics` — `$SYS/#` does
8. `emptyLevelsAreMatchedExactly`
9. `caseIsSignificant`

**Tests first (MessageFilter):** topic glob, case-insensitive payload substring, regex
with an invalid pattern reported rather than crashing, QoS set, retained-only, muted
subscriptions excluded, and all predicates combining with AND.

**Commit** `feat: add topic and message filtering`

---

## Task 4: The stream view model

**Files:**
- Create: `Sources/PerchCore/Ingest/MessageStream.swift`
- Test: `Tests/PerchCoreTests/MessageStreamTests.swift`

Turns the store plus a filter into display rows, newest first, without copying history per
frame.

**Tests first:**
1. `rowsAreNewestFirst`
2. `rowsCarryTopicTextResolvedOnce` — the id-to-string lookup happens per row, not per cell
3. `filteringNarrowsRowsWithoutTouchingTheStore`
4. `pausingFreezesTheRowsWhileIngestContinues`
5. `resumingShowsWhatArrivedWhilePaused`
6. `rowLimitCapsWhatIsMaterialized` — 250 000 held, 2 000 materialized
7. `previewIsASingleLineAndBounded` — a 1 MB payload must not become a 1 MB cell string
8. `previewOfBinaryPayloadIsSafeToRender`

**Commit** `feat: add stream row model`

---

## Task 5: Stream and detail UI

**Files:**
- Create: `Sources/Perch/StreamView.swift`, `Sources/Perch/PayloadView.swift`,
  `Sources/Perch/FilterBar.swift`
- Modify: `Sources/Perch/RootView.swift`

Stream: `Table` with time, topic, QoS, retained, size, preview; selection drives the
detail pane. Filter bar: topic filter field, payload search, QoS toggles, retained-only,
pause. `Space` pauses, `⌘F` focuses search, `⌘⌫` clears history.

Detail: format picker (Auto/JSON/Text/Hex), payload in a monospaced selectable view,
properties list, and copy buttons for topic and payload.

**Commit** `feat: add the message stream and payload detail`

---

## Task 6: Verify

Unit and integration tests as usual, plus — if the display is available — an
accessibility-driven pass with `scripts/ui/ax.swift` confirming rows appear, the filter
narrows them, and the detail pane shows a pretty-printed payload. If the display is
locked, the same assertions run against `MessageStream` and `PayloadFormatter` directly
and the visual check is deferred, stated as such.

**Commit** `docs: record milestone 4 verification`

---

## Definition of done

- 250 000 messages held with a smooth stream, filters applied without copying history
- JSON pretty-printed, binary shown as hex, non-UTF8 never mangled, oversized truncated
- MQTT 5 user properties visible on a v5 connection
- `$SYS` wildcard rules correct, with tests that would fail on the naive implementation
- `swift test` green with and without Docker


---

## Outcome

Complete. 259 tests green with and without Docker.

Three defects surfaced only by driving the running app against a live broker:

**Numbers were being rewritten.** A payload of `{"soc":78.4}` displayed as
`78.400000000000006`, and a 20-digit integer lost its low digits, because
`JSONSerialization` round-trips numbers through `Double`. Replaced re-serialization
with a scanner that copies tokens verbatim and only changes whitespace. Validity
still comes from `JSONSerialization`, whose output is now discarded. Key order is
preserved as a side effect, where `sortedKeys` had been reordering fields into an
arrangement nothing published.

**Short payloads floated in the middle of the detail pane.** A `ScrollView` with both
axes centres undersized content, and `maxWidth`/`maxHeight` cannot fix it: inside a
scroll view the proposal is unbounded, so `.infinity` resolves to the text's own
size. The viewport dimensions now come from a `GeometryReader`.

**Two pieces of copy were misleading:** an example topic filter used as the field's
prompt read like an applied filter, and the tree placeholder said "Connect to a
broker" to a user who was already connected.

Also fixed, found while reading the new code rather than by a failing test:
`MessageStream.detail(for:)` copied the whole ring via `snapshot()` to find one
message, so selecting a row cost a quarter-million-element copy.
`MessageRing.message(withID:)` now binary searches under the lock.

Verified in the app: 45 rows streaming at 22/s, JSON pretty-printed with nested
indentation and exact values, retained messages pinned, a binary payload shown as
`00000000 00 FF 10 80 41 42`, and the topic/QoS/retained/size columns populated.
