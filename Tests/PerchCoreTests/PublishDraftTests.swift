import Foundation
import Testing
@testable import PerchCore

@Suite struct PublishTopicValidationTests {
    private func validate(_ topic: String) throws {
        try PublishDraft(topic: topic, input: PayloadInput(format: .text, text: "x")).validateTopic()
    }

    @Test func ordinaryTopicsPass() throws {
        try validate("fore/tele/unit-7/status")
        try validate("single")
        // Empty levels are legal in a publish topic.
        try validate("a//b")
        try validate("/leading")
        // Publishing to a $ topic is unusual but not illegal.
        try validate("$SYS/custom")
    }

    @Test func emptyTopicIsRejected() {
        #expect(throws: PublishError.emptyTopic) { try validate("") }
    }

    @Test func wildcardsAreRejectedInAPublishTopic() {
        // MQTT 3.1.1 §3.3.2.1: the topic of a PUBLISH must not contain wildcards. Brokers
        // reject the packet and close the connection, so catching it here is kinder.
        #expect(throws: PublishError.wildcardInTopic) { try validate("fore/+/status") }
        #expect(throws: PublishError.wildcardInTopic) { try validate("fore/#") }
        #expect(throws: PublishError.wildcardInTopic) { try validate("#") }
    }

    @Test func nullCharacterIsRejected() {
        #expect(throws: PublishError.invalidCharacterInTopic) { try validate("a\0b") }
    }

    @Test func oversizedTopicIsRejected() {
        #expect(throws: PublishError.topicTooLong) { try validate(String(repeating: "a", count: 70_000)) }
    }
}

@Suite struct PublishWarningTests {
    private func draft(
        topic: String = "fore/cmd/unit-7",
        text: String = "go",
        format: PayloadInputFormat = .text,
        qos: QoS = .atMostOnce,
        retain: Bool = false
    ) -> PublishDraft {
        var draft = PublishDraft(topic: topic, input: PayloadInput(format: format, text: text))
        draft.qos = qos
        draft.retain = retain
        return draft
    }

    @Test func nothingUnusualProducesNoWarnings() {
        // Warnings must stay rare enough to be read.
        #expect(draft().warnings.isEmpty)
    }

    @Test func retainedPublishWarns() {
        let warnings = draft(retain: true).warnings

        #expect(warnings.contains { $0.localizedCaseInsensitiveContains("retain") })
    }

    @Test func emptyRetainedPayloadSaysItClearsTheValue() {
        let warnings = draft(text: "", retain: true).warnings

        #expect(warnings.contains { $0.localizedCaseInsensitiveContains("clear") })
    }

    @Test func systemTopicWarns() {
        let warnings = draft(topic: "$SYS/broker/thing").warnings

        #expect(warnings.contains { $0.contains("$SYS") })
    }

    @Test func largePayloadWarnsWithItsSize() {
        let warnings = draft(text: String(repeating: "x", count: 2 << 20)).warnings

        #expect(warnings.contains { $0.localizedCaseInsensitiveContains("large") })
    }

    @Test func anUnparseablePayloadDoesNotProduceASizeWarning() {
        // While typing hex, half a byte is normal; it is an error at send time, not a
        // warning now.
        #expect(draft(text: "0", format: .hex).warnings.isEmpty)
    }
}

@Suite struct PublishDraftPristineTests {
    @Test func anUntouchedDraftIsPristine() {
        // An empty panel must not scold the user before they have typed anything.
        #expect(PublishDraft().isPristine)
    }

    @Test func typingATopicEndsPristine() {
        #expect(!PublishDraft(topic: "a", input: PayloadInput()).isPristine)
    }

    @Test func typingAPayloadEndsPristine() {
        #expect(!PublishDraft(topic: "", input: PayloadInput(format: .text, text: "x")).isPristine)
    }

    @Test func aPristineDraftStillReportsItsValidationError() {
        // The error exists — the view decides when to show it — so Publish stays disabled.
        #expect(PublishDraft().validationError != nil)
    }
}

@Suite struct PublishDraftConversionTests {
    @Test func draftBecomesASavedPublish() throws {
        var draft = PublishDraft(topic: "fore/cmd/x", input: PayloadInput(format: .hex, text: "00ff"))
        draft.qos = .exactlyOnce
        draft.retain = true

        let saved = try draft.makeSavedPublish(name: "reboot")

        #expect(saved.name == "reboot")
        #expect(saved.topic == "fore/cmd/x")
        #expect(saved.payload == Data([0x00, 0xFF]))
        #expect(saved.qos == .exactlyOnce)
        #expect(saved.retain)
    }

    @Test func conversionValidatesTheTopic() {
        let draft = PublishDraft(topic: "fore/#", input: PayloadInput(format: .text, text: "x"))

        #expect(throws: PublishError.wildcardInTopic) {
            _ = try draft.makeSavedPublish(name: "bad")
        }
    }

    @Test func propertiesAreCarried() throws {
        var draft = PublishDraft(topic: "a/b", input: PayloadInput(format: .text, text: "x"))
        draft.properties.userProperties = [UserProperty(name: "trace", value: "abc")]
        draft.properties.contentType = "text/plain"

        let saved = try draft.makeSavedPublish(name: "with properties")

        #expect(saved.properties.userProperties.first?.value == "abc")
        #expect(saved.properties.contentType == "text/plain")
    }

    @Test func aSavedPublishCanBeLoadedBackIntoADraft() {
        let saved = SavedPublish(
            name: "reboot",
            topic: "fore/cmd/x",
            payload: Data([0x00, 0xFF]),
            qos: .atLeastOnce,
            retain: true
        )

        let draft = PublishDraft(saved)

        #expect(draft.topic == "fore/cmd/x")
        // Binary payloads come back as hex, since that is the only lossless text form.
        #expect(draft.input.format == .hex)
        #expect(draft.input.text.replacingOccurrences(of: " ", with: "").lowercased() == "00ff")
        #expect(draft.qos == .atLeastOnce)
        #expect(draft.retain)
    }

    @Test func aTextPayloadComesBackAsText() {
        let saved = SavedPublish(name: "hello", topic: "a", payload: Data("hello".utf8))

        let draft = PublishDraft(saved)

        #expect(draft.input.format == .text)
        #expect(draft.input.text == "hello")
    }

    @Test func aJSONPayloadComesBackAsJSON() {
        let saved = SavedPublish(name: "json", topic: "a", payload: Data(#"{"a":1}"#.utf8))

        #expect(PublishDraft(saved).input.format == .json)
    }
}
