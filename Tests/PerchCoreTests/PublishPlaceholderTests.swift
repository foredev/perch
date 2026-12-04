import Foundation
import Testing
@testable import PerchCore

@Suite struct PublishDraftPlaceholderTests {
    private func draft(
        topic: String = "devices/{device}/cmd",
        text: String = #"{"action":"{action}"}"#,
        format: PayloadInputFormat = .json
    ) -> PublishDraft {
        PublishDraft(topic: topic, input: PayloadInput(format: format, text: text))
    }

    @Test func aDraftWithoutPlaceholdersHasNone() {
        let plain = draft(topic: "devices/unit-7/cmd", text: #"{"a":1}"#)

        #expect(plain.placeholderNames.isEmpty)
        #expect(!plain.hasPlaceholders)
        #expect(plain.validationError == nil)
    }

    @Test func namesComeFromTopicPayloadAndResponseTopic() {
        var draft = draft()
        draft.properties.responseTopic = "replies/{client}"

        #expect(draft.placeholderNames == ["device", "action", "client"])
    }

    @Test func bytePayloadFormatsHaveNoPlaceholders() {
        // Hex, base64 and files are bytes; braces there are data.
        #expect(draft(text: "{x}", format: .base64).placeholderNames == ["device"])
        #expect(draft(text: "/tmp/{x}", format: .file).placeholderNames == ["device"])
    }

    @Test func anUnfilledPlaceholderBlocksSendingWithAClearMessage() {
        var draft = draft()
        draft.placeholderValues = ["action": "reboot"]

        #expect(draft.unfilledPlaceholders == ["device"])
        #expect(draft.validationError == "Fill in {device}")
        #expect(throws: PublishError.unfilledPlaceholders(["device"])) { try draft.makeOutgoing() }
    }

    @Test func anEmptyValueCountsAsUnfilled() {
        var draft = draft()
        draft.placeholderValues = ["device": "", "action": "reboot"]

        #expect(draft.unfilledPlaceholders == ["device"])
    }

    @Test func theOutgoingMessageIsResolved() throws {
        var draft = draft()
        draft.properties.responseTopic = "replies/{device}"
        draft.placeholderValues = ["device": "unit-7", "action": "reboot"]

        let outgoing = try draft.makeOutgoing()

        #expect(outgoing.topic == "devices/unit-7/cmd")
        #expect(outgoing.payload == Data(#"{"action":"reboot"}"#.utf8))
        #expect(outgoing.properties.responseTopic == "replies/unit-7")
        #expect(draft.resolvedTopic == "devices/unit-7/cmd")
    }

    @Test func jsonIsValidatedAfterResolving() {
        var draft = draft(text: #"{"level":{level}}"#)
        draft.placeholderValues = ["device": "unit-7", "level": "3"]
        #expect(draft.validationError == nil)

        draft.placeholderValues["level"] = "not a number"
        #expect(draft.validationError?.hasPrefix("Not valid JSON") == true)
    }

    @Test func theResolvedTopicIsValidated() {
        var draft = draft()
        draft.placeholderValues = ["device": "#", "action": "x"]

        #expect(draft.validationError == PublishError.wildcardInTopic.localizedDescription)
    }

    @Test func aWildcardResponseTopicIsRejected() {
        var draft = PublishDraft(topic: "a", input: PayloadInput(format: .text, text: "x"))
        draft.properties.responseTopic = "replies/#"

        #expect(draft.validationError == PublishError.wildcardInResponseTopic.localizedDescription)
    }

    @Test func savingKeepsTheTemplateAndDropsTheValues() throws {
        var draft = draft(text: #"{"level":{level}}"#)
        draft.placeholderValues = ["device": "unit-7"]

        // Not valid JSON until filled, and not filled at all: still saveable.
        #expect(draft.saveValidationError == nil)
        let saved = try draft.makeSavedPublish(name: "dim")

        #expect(saved.topic == "devices/{device}/cmd")
        #expect(saved.payload == Data(#"{"level":{level}}"#.utf8))
    }

    @Test func aLoadedCommandIsUpdatedInPlaceWhenSaved() throws {
        let command = SavedPublish(name: "reboot", topic: "devices/{device}/cmd", payload: Data("go".utf8))

        let draft = PublishDraft(command)

        #expect(draft.commandID == command.id)
        #expect(draft.commandName == "reboot")
        #expect(try draft.makeSavedPublish(name: "reboot").id == command.id)
        #expect(try PublishDraft().with(topic: "a").makeSavedPublish(name: "new").id != command.id)
    }

    @Test func aJSONTemplateLoadsBackAsJSON() {
        let command = SavedPublish(name: "dim", topic: "a", payload: Data(#"{"level":{level}}"#.utf8))

        #expect(PublishDraft(command).input.format == .json)
    }

    @Test func textThatOnlyStartsWithABraceLoadsAsText() {
        // Loading must not make a text command fail JSON validation it never had to pass.
        let command = SavedPublish(name: "odd", topic: "a", payload: Data("{not json".utf8))

        #expect(PublishDraft(command).input.format == .text)
    }

    @Test func fillingFromATopicTakesWhatTheTopicReveals() {
        var draft = draft()
        draft.placeholderValues = ["action": "reboot", "device": "old"]

        let matched = draft.fillPlaceholders(fromTopic: "devices/unit-7/log")
        #expect(matched)
        #expect(draft.placeholderValues == ["action": "reboot", "device": "unit-7"])

        let mismatched = draft.fillPlaceholders(fromTopic: "sensors/unit-8")
        #expect(!mismatched)
        #expect(draft.placeholderValues["device"] == "unit-7")
    }

    @Test func aPlainTopicIsNotFilledFromTheTree() {
        var plain = draft(topic: "devices/unit-7/cmd", text: "go", format: .text)

        let filled = plain.fillPlaceholders(fromTopic: "devices/unit-7/cmd")
        #expect(!filled)
    }

    @Test func warningsLookAtTheResolvedPayload() {
        var draft = draft(text: "{size}", format: .text)
        let large = "Large payload: 1 MB."
        #expect(!draft.warnings.contains(large))

        // Six bytes as typed, a megabyte once filled: only the resolved payload warns.
        draft.placeholderValues = ["device": "x", "size": String(repeating: "a", count: PublishDraft.largePayloadThreshold)]

        #expect(draft.warnings.contains(large))
    }

    @Test func aLiteralBraceWordIsAPlaceholderAndCanBeSentAsTyped() throws {
        // A message saved before placeholders existed may contain `{name}` literally. It
        // is now a placeholder like any other, and giving it its own text sends it as it
        // was.
        let greeting = SavedPublish(name: "greet", topic: "displays/lobby", payload: Data("Hello {name}".utf8))

        #expect(throws: PublishError.unfilledPlaceholders(["name"])) {
            try PublishDraft(greeting).makeOutgoing()
        }
        let sent = try PublishDraft(greeting, values: ["name": "{name}"]).makeOutgoing()
        #expect(sent.payload == Data("Hello {name}".utf8))
    }
}

@Suite struct CommandFitTests {
    private func command(_ topic: String, payload: String = "go") -> SavedPublish {
        SavedPublish(name: topic, topic: topic, payload: Data(payload.utf8))
    }

    @Test func aTemplateFitsTopicsItsMatchFillsCompletely() {
        let reboot = command("devices/{device}/cmd")

        #expect(reboot.values(fitting: "devices/unit-7") == ["device": "unit-7"])
        #expect(reboot.values(fitting: "devices/unit-7/status") == ["device": "unit-7"])
        #expect(reboot.values(fitting: "devices") == nil)
        #expect(reboot.values(fitting: "sensors/unit-7") == nil)
    }

    @Test func aTemplateNeedingAValueTheTopicCannotGiveDoesNotFit() {
        let dim = command("devices/{device}/cmd", payload: #"{"level":{level}}"#)

        #expect(dim.values(fitting: "devices/unit-7") == nil)
    }

    @Test func aFixedCommandFitsItsTopicAndTheNodesAboveIt() {
        let reboot = command("devices/unit-7/cmd")

        #expect(reboot.values(fitting: "devices/unit-7/cmd") == [:])
        #expect(reboot.values(fitting: "devices/unit-7") == [:])
        #expect(reboot.values(fitting: "devices") == [:])
        #expect(reboot.values(fitting: "devices/unit-7/cmd/ack") == nil)
        #expect(reboot.values(fitting: "devices/unit-70") == nil)
    }
}

@Suite struct ResendTests {
    @Test func aResendKeepsTopicPayloadAndQoSButNeverRetains() {
        var properties = MessageProperties()
        properties.contentType = "application/json"
        properties.responseTopic = "replies/x"
        properties.correlationData = Data([1, 2])
        let message = Message(
            id: 1,
            topicID: TopicID(0),
            payload: Data([0x00, 0xFF]),
            qos: .exactlyOnce,
            retained: true,
            timestamp: Date(),
            properties: properties
        )

        let resend = SavedPublish.resend(of: message, topic: "devices/unit-7/state")

        #expect(resend.topic == "devices/unit-7/state")
        #expect(resend.payload == Data([0x00, 0xFF]))
        #expect(resend.qos == .exactlyOnce)
        #expect(!resend.retain)
        #expect(resend.properties.contentType == "application/json")
        // Someone else's request/response exchange is not ours to restart.
        #expect(resend.properties.responseTopic == nil)
        #expect(resend.properties.correlationData == nil)

        let draft = PublishDraft(resending: message, topic: "devices/unit-7/state")
        #expect(draft.commandID == nil)
        #expect(!draft.retain)
        #expect(draft.input.format == .hex)
    }

    @Test func aResendFromTheStreamMatchesOneFromTheStore() {
        var properties = MessageProperties()
        properties.contentType = "text/plain"
        properties.correlationData = Data([9])
        let detail = MessageDetail(
            messageID: 4,
            timestamp: Date(),
            topic: "sensors/kitchen/temp",
            qos: .atLeastOnce,
            retained: true,
            payload: PayloadFormatter.format(Data("21.5".utf8)),
            properties: properties,
            rawPayload: Data("21.5".utf8)
        )

        let resend = SavedPublish.resend(of: detail)
        #expect(resend.topic == "sensors/kitchen/temp")
        #expect(resend.payload == Data("21.5".utf8))
        #expect(resend.qos == .atLeastOnce)
        #expect(!resend.retain)
        #expect(resend.properties.contentType == "text/plain")
        #expect(resend.properties.correlationData == nil)

        let draft = PublishDraft(resending: detail)
        #expect(draft.topic == "sensors/kitchen/temp")
        #expect(draft.input.text == "21.5")
        #expect(draft.commandID == nil)
        #expect(!draft.retain)
    }
}

private extension PublishDraft {
    func with(topic: String) -> PublishDraft {
        var copy = self
        copy.topic = topic
        return copy
    }
}
