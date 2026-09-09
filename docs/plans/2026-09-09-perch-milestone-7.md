# Perch Milestone 7 Implementation Plan — History and Charts

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 6: `2026-09-09-perch-milestone-6.md`.

**Goal:** Selecting a topic shows its recent values as a list and, when the values are
numeric, as a chart — including a numeric field picked out of a JSON payload.

**Architecture:** Numeric extraction and series building are pure functions in `PerchCore`.
The series is read from the existing ring, so the chart costs a bounded scan and no extra
storage: history is a view of what is already held, not a second copy of it. A topic's
messages are found by scanning newest-first with an explicit budget, because a rare topic
in a full ring would otherwise mean walking a quarter of a million messages per frame.

**Tech Stack:** As Milestone 6, plus Swift Charts.

---

## Task 1: Numeric extraction

**Files:**
- Create: `Sources/PerchCore/Payload/NumericValue.swift`
- Test: `Tests/PerchCoreTests/NumericValueTests.swift`

`NumericValue.extract(from:path:)` returns a `Double` for a bare numeric payload or for a
dotted path into a JSON payload.

**Tests first:**
1. `bareIntegerAndDecimalPayloadsAreNumeric`
2. `negativeAndExponentFormsWork`
3. `whitespaceAroundABareNumberIsTolerated`
4. `nonNumericTextIsNotNumeric`
5. `topLevelJSONFieldIsExtracted` — `soc` from `{"soc":78.4}`
6. `nestedPathIsExtracted` — `nested.cells.0`
7. `missingPathYieldsNil`
8. `booleanAndStringFieldsAreNotNumbers` — `{"ok":true}` is not a series
9. `numericStringFieldIsRejected` — `{"soc":"78.4"}` is text, and silently coercing it
   would invent a measurement
10. `emptyPayloadYieldsNil`
11. `binaryPayloadYieldsNil`

## Task 2: Discovering plottable fields

**Files:** as above
**Test:** `Tests/PerchCoreTests/NumericValueTests.swift`

`NumericValue.numericPaths(in:)` lists the paths worth offering in a picker.

**Tests first:**
1. `bareNumberOffersTheWholePayload` — a single unnamed series
2. `flatObjectOffersEachNumericField`
3. `nestedObjectsOfferDottedPaths`
4. `arraysOfferIndexedPaths`
5. `nonNumericFieldsAreNotOffered`
6. `pathsAreSortedForAStablePicker`
7. `deeplyNestedPayloadsStopAtADepthLimit` — a pathological payload must not produce
   thousands of picker entries

**Commit** `feat: extract numeric values from payloads`

---

## Task 3: Topic history and series

**Files:**
- Create: `Sources/PerchCore/Ingest/TopicHistory.swift`
- Test: `Tests/PerchCoreTests/TopicHistoryTests.swift`

**Tests first:**
1. `historyReturnsOnlyTheSelectedTopicsMessages`
2. `historyIsNewestFirstAndCapped`
3. `scanBudgetBoundsTheWorkForARareTopic` — a topic with one message in a 200 000-message
   ring costs a bounded scan, asserted by comparison rather than by the clock
4. `seriesCarriesTimestampsAndValues`
5. `seriesSkipsMessagesWhereThePathIsMissing` — a fleet that changes payload shape
   mid-stream must not break the chart
6. `seriesIsChronologicalForPlotting` — oldest first, unlike the list
7. `emptySeriesWhenNothingIsNumeric`
8. `seriesIsDownsampledAboveThePointLimit`
9. `downsamplingKeepsTheFirstAndLastPoint` — the ends of a series carry its trend
10. `valueRangeIsReportedForAxisScaling`
11. `aFlatSeriesStillGetsAUsableRange` — every value identical must not produce a
    zero-height axis

**Commit** `feat: build per-topic history and numeric series`

---

## Task 4: History and chart UI

**Files:**
- Create: `Sources/Perch/TopicHistoryView.swift`
- Modify: `Sources/Perch/TopicTreeView.swift`, `RootView.swift`

Selecting a tree node shows, beneath the tree: the topic, a field picker when there is
more than one plottable path, a Swift Chart of the series, and the recent values as a
list. No chart when nothing is numeric — a chart of nothing is worse than none.

**Commit** `feat: add per-topic history and chart`

---

## Task 5: Verify

Live broker publishing a changing numeric field; confirm the chart appears, the picker
lists the numeric paths, and a payload-shape change does not break it.

**Commit** `docs: record milestone 7 verification`

---

## Definition of done

- A bare numeric payload and a JSON field both plot
- A numeric string is not silently treated as a number
- History for a rare topic in a full ring stays bounded
- Downsampling keeps the ends of the series
- `swift test` green with and without Docker, measured
