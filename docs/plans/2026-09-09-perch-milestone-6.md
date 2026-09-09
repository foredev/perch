# Perch Milestone 6 Implementation Plan — Publishing

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 5: `2026-09-09-perch-milestone-5.md`.

**Goal:** Perch can send. A compose panel builds a payload as text, JSON, hex, base64 or a
file, publishes it at any QoS with or without retain and with MQTT 5 properties, and
remembers named messages per profile so they can be re-fired.

**Architecture:** A publish is the one thing Perch does that changes somebody else's state,
so every guard is a pure function in `PerchCore` with a test: topic validity, payload
parsing, and the warnings shown before sending. The UI composes; it does not decide.

**Tech Stack:** As Milestone 5, plus `client.v5.publish(to:payload:qos:retain:properties:)`
for MQTT 5 properties (confirmed present in mqtt-nio 2.13).

---

## Task 1: Payload input parsing

**Files:**
- Create: `Sources/PerchCore/Payload/PayloadInput.swift`
- Test: `Tests/PerchCoreTests/PayloadInputTests.swift`

```swift
public enum PayloadInputFormat: Sendable, CaseIterable { case text, json, hex, base64, file }
```

`PayloadInput.bytes()` returns the payload or a descriptive error.

**Tests first:**
1. `textIsEncodedAsUTF8`
2. `emptyTextIsAValidEmptyPayload` — clearing a retained value needs it
3. `jsonMustParseBeforeItCanBeSent` — a typo becomes an error, not a broken message
4. `validJSONIsSentByteForByteAsTyped` — not reformatted; whitespace is the author's business
5. `hexAcceptsSpacesNewlinesAndAn0xPrefix`
6. `hexRejectsOddDigitCounts` and `hexRejectsNonHexCharacters`
7. `base64RoundTrips` and `base64RejectsInvalidInput`
8. `fileInputReadsTheFile` and `missingFileErrorNamesThePath`
9. `payloadsOverTheSizeLimitAreRejectedWithTheirSize` — 64 MB default cap
10. `unicodeSurvivesTextEncoding`

**Commit** `feat: parse publish payloads`

---

## Task 2: Topic validity and publish warnings

**Files:**
- Create: `Sources/PerchCore/Broker/PublishDraft.swift`
- Test: `Tests/PerchCoreTests/PublishDraftTests.swift`

**Tests first (validity):**
1. `emptyTopicIsRejected`
2. `wildcardsAreRejectedInAPublishTopic` — `+` and `#` are illegal in a PUBLISH (§3.3.2.1)
3. `topicsOverSixtyFiveThousandBytesAreRejected`
4. `nullCharacterInATopicIsRejected`
5. `ordinaryTopicsPass`, including empty levels and `$SYS` prefixes

**Tests first (warnings — shown, not blocking):**
6. `retainedPublishWarns` — it outlives the session for every future subscriber
7. `emptyRetainedPayloadWarnsThatItClearsAValue`
8. `publishingToASystemTopicWarns`
9. `largePayloadWarnsWithItsSize`
10. `qosTwoOnAV311ConnectionDoesNotWarn` — legal, no noise
11. `nothingUnusualProducesNoWarnings` — warnings must stay rare enough to mean something

**Commit** `feat: validate publish topics and warn before risky sends`

---

## Task 3: Publishing with MQTT 5 properties

**Files:**
- Modify: `Sources/PerchCore/Broker/BrokerConnection.swift`, `AppModel.swift`
- Test: `Tests/PerchCoreTests/IntegrationTests.swift`

**Tests:**
1. `publishedMessagesArriveWithTheirPayloadIntact` — subscribe with a second connection
2. `publishedUserPropertiesArriveOnAV5Connection`
3. `publishingWithPropertiesOnAV311ConnectionDropsThemWithoutFailing` — 3.1.1 has no
   properties; sending must still succeed rather than error
4. `retainedPublishIsDeliveredToALaterSubscriber`
5. `publishRecordsAnEventWithTopicAndSize`

**Commit** `feat: publish with MQTT 5 properties`

---

## Task 4: Saved messages

**Files:**
- Modify: `Sources/PerchCore/AppModel.swift`
- Test: `Tests/PerchCoreTests/AppModelTests.swift`

**Tests first:**
1. `savingAMessageStoresItOnTheProfile`
2. `savedMessagesSurviveAReload` — they live in profiles.json
3. `updatingASavedMessageKeepsItsIdentity`
4. `deletingASavedMessageRemovesIt`
5. `savedMessagesAreScopedToTheirProfile`
6. `savingAMessageWithABinaryPayloadRoundTrips`

**Commit** `feat: remember named messages per broker`

---

## Task 5: The publish panel

**Files:**
- Create: `Sources/Perch/PublishPanel.swift`
- Modify: `Sources/Perch/MessagePane.swift`, `PerchApp.swift`

Topic field, format picker, payload editor with live validation, QoS, retain, MQTT 5
property rows, a warning strip, and a saved-message list with Save / Update / Delete.
`⌘↩` sends. Warnings appear inline; a retained publish confirms.

**Commit** `feat: add the publish panel`

---

## Task 6: Verify

Publish from the running app to a live broker and confirm arrival, including a retained
value seen by a later subscriber and a user property surviving on MQTT 5.

**Commit** `docs: record milestone 6 verification`

---

## Definition of done

- Wildcards rejected in publish topics, with the spec reference in the test
- Hex, base64 and file payloads parsed with errors that name the problem
- MQTT 5 properties arrive; MQTT 3.1.1 publishes still succeed without them
- Saved messages persist in `profiles.json` and re-fire
- `swift test` green with and without Docker, measured not assumed
