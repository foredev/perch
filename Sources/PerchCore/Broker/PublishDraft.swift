import Foundation

public enum PublishError: Error, LocalizedError, Sendable, Equatable {
    case emptyTopic
    case wildcardInTopic
    case invalidCharacterInTopic
    case topicTooLong
    /// Placeholders still without a value, in order of appearance.
    case unfilledPlaceholders([String])
    case wildcardInResponseTopic

    public var errorDescription: String? {
        switch self {
        case .emptyTopic:
            "A topic is required"
        case .wildcardInTopic:
            "A publish topic cannot contain + or # — those are for subscribing"
        case .invalidCharacterInTopic:
            "The topic contains a character MQTT does not allow"
        case .topicTooLong:
            "The topic is longer than MQTT's 65 535 byte limit"
        case let .unfilledPlaceholders(names):
            "Fill in " + names.map { "{\($0)}" }.joined(separator: ", ")
        case .wildcardInResponseTopic:
            "A response topic cannot contain + or #"
        }
    }
}

/// A message being composed.
///
/// Publishing is the one thing Perch does that changes state for everybody else, so
/// validity and warnings live here as pure functions rather than in the view.
///
/// The topic, payload and response topic are templates: they may hold `{name}`
/// placeholders, filled from `placeholderValues` at send time. Saving keeps the
/// templates; sending uses the resolved values.
public struct PublishDraft: Sendable, Equatable {
    /// MQTT's own topic length limit.
    public static let topicByteLimit = 65_535
    /// Above this, sending is worth a second look.
    public static let largePayloadThreshold = 1 << 20

    public var topic: String
    public var input: PayloadInput
    public var qos: QoS = .atMostOnce
    public var retain: Bool = false
    public var properties = MessageProperties()
    /// Values for the placeholders, by name. Never persisted: they describe one send,
    /// not the command.
    public var placeholderValues: [String: String] = [:]
    /// The command this draft was loaded from, so saving updates it rather than adding a
    /// copy. Nil for a draft that has never been saved.
    public var commandID: UUID?
    /// The name to save the command under.
    public var commandName: String = ""
    /// False for an MQTT 3.1.1 broker, which has no properties. The response topic is
    /// then kept for saving but never sent, so it neither asks for values nor blocks a
    /// send: a command saved against an MQTT 5 broker still works on a 3.1.1 one.
    public var responseTopicApplies = true

    public init(topic: String = "", input: PayloadInput = PayloadInput()) {
        self.topic = topic
        self.input = input
    }

    /// Rebuilds a draft from a saved message, choosing the format that shows the payload
    /// losslessly.
    public init(_ saved: SavedPublish) {
        let format: PayloadInputFormat
        let text: String
        if saved.payload.isEmpty {
            format = .text
            text = ""
        } else if let decoded = String(data: saved.payload, encoding: .utf8) {
            format = Self.looksLikeJSON(decoded) ? .json : .text
            text = decoded
        } else {
            // Hex is the only lossless text form for arbitrary bytes.
            format = .hex
            text = saved.payload.map { String(format: "%02x", $0) }.joined(separator: " ")
        }

        self.init(topic: saved.topic, input: PayloadInput(format: format, text: text))
        qos = saved.qos
        retain = saved.retain
        properties = saved.properties
        commandID = saved.id
        commandName = saved.name
    }

    /// A draft that sends a command with the given placeholder values.
    public init(_ saved: SavedPublish, values: [String: String]) {
        self.init(saved)
        placeholderValues = values
    }

    /// A received message as a new draft, for Edit and Resend. Retain is off: resending
    /// is for repeating a message, not for changing what every future subscriber sees.
    /// Content type and user properties describe the payload and come along; a response
    /// topic and correlation data belong to the original sender's exchange and do not.
    public init(resending message: Message, topic: String) {
        self.init(resent: SavedPublish.resend(of: message, topic: topic))
    }

    /// The same, from the stream's view of a message.
    public init(resending detail: MessageDetail) {
        self.init(resent: SavedPublish.resend(of: detail))
    }

    private init(resent: SavedPublish) {
        self.init(resent)
        commandID = nil
        commandName = ""
    }

    /// Text only becomes JSON when it is an object or array, or would be one once its
    /// placeholders are filled. A text message that merely starts with a brace stays
    /// text, so loading it never makes it fail validation it never had to pass.
    private static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[" else {
            return false
        }
        let names = Placeholders.names(in: text)
        let sample = Placeholders.resolve(text, values: Dictionary(uniqueKeysWithValues: names.map { ($0, "0") }))
        return (try? JSONSerialization.jsonObject(with: Data(sample.utf8))) != nil
    }

    // MARK: - Placeholders

    /// Hex, base64 and files are bytes, not text, so braces in them are just data.
    private var payloadTakesPlaceholders: Bool {
        input.format == .text || input.format == .json
    }

    private var templates: [String] {
        var texts = [topic]
        if payloadTakesPlaceholders { texts.append(input.text) }
        if responseTopicApplies, let responseTopic = properties.responseTopic { texts.append(responseTopic) }
        return texts
    }

    /// Every placeholder in the topic, payload and response topic, in order of first
    /// appearance. Empty for most drafts, and then the UI shows nothing about them.
    public var placeholderNames: [String] {
        Placeholders.names(in: templates)
    }

    public var hasPlaceholders: Bool { !placeholderNames.isEmpty }

    /// Placeholders without a value yet, in order of appearance.
    public var unfilledPlaceholders: [String] {
        placeholderNames.filter { (placeholderValues[$0] ?? "").isEmpty }
    }

    public var resolvedTopic: String {
        Placeholders.resolve(topic, values: placeholderValues)
    }

    /// The payload as it will be sent. Unchanged for formats that do not take placeholders.
    public var resolvedInput: PayloadInput {
        guard payloadTakesPlaceholders else { return input }
        return PayloadInput(format: input.format, text: Placeholders.resolve(input.text, values: placeholderValues))
    }

    public var resolvedResponseTopic: String? {
        guard responseTopicApplies else { return nil }
        return properties.responseTopic.map { Placeholders.resolve($0, values: placeholderValues) }
    }

    /// Fills the placeholders a topic reveals, as when the user selects a node in the
    /// topic tree. Values the topic does not reveal are left as they were. Returns false
    /// when the topic does not fit the template.
    @discardableResult
    public mutating func fillPlaceholders(fromTopic concrete: String) -> Bool {
        guard Placeholders.contains(topic),
              let captured = Placeholders.match(template: topic, topic: concrete)
        else { return false }
        placeholderValues.merge(captured) { _, new in new }
        return true
    }

    // MARK: - Validation

    /// Validates the topic as typed. Braces are legal topic characters, so a template
    /// passes the same rules as a resolved topic.
    public func validateTopic() throws {
        try Self.validate(topic: topic)
    }

    static func validate(topic: String) throws {
        guard !topic.isEmpty else { throw PublishError.emptyTopic }
        // §3.3.2.1: wildcards are for subscriptions. A broker rejects the packet and drops
        // the connection, so catching it here is kinder than learning it that way.
        guard !topic.contains("+"), !topic.contains("#") else { throw PublishError.wildcardInTopic }
        guard !topic.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw PublishError.invalidCharacterInTopic
        }
        guard topic.utf8.count <= PublishDraft.topicByteLimit else { throw PublishError.topicTooLong }
    }

    private static func validate(responseTopic: String?) throws {
        // A response topic is a topic the responder publishes to, so the same rule holds.
        guard let responseTopic else { return }
        guard !responseTopic.contains("+"), !responseTopic.contains("#") else {
            throw PublishError.wildcardInResponseTopic
        }
    }

    /// True while nothing has been entered. The view uses this to hold back validation
    /// messages: telling someone their topic is missing before they have typed is noise,
    /// not help. The error itself is still reported, so Publish stays disabled.
    public var isPristine: Bool {
        topic.isEmpty && input.text.isEmpty
    }

    /// True for a draft nobody has touched, whichever kind of broker it is for.
    public var isBlank: Bool {
        var blank = PublishDraft()
        blank.responseTopicApplies = responseTopicApplies
        return self == blank
    }

    /// Non-nil while the draft cannot be sent. Checks what will actually go out: JSON is
    /// validated after its placeholders are filled, since `{"n": {count}}` is only JSON
    /// once `count` has a value.
    public var validationError: String? {
        do {
            _ = try makeOutgoing()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Non-nil while the draft cannot be saved as a command. Unfilled placeholders are
    /// fine here: a command is a template.
    public var saveValidationError: String? {
        do {
            _ = try makeSavedPublish(name: commandName)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Things worth saying before sending, but not worth blocking.
    ///
    /// Kept deliberately rare: a warning that appears on every publish stops being read.
    public var warnings: [String] {
        var warnings: [String] = []
        let size = resolvedInput.estimatedByteCount

        if retain {
            if size == 0 {
                warnings.append("An empty retained payload clears the retained value on this topic.")
            } else {
                warnings.append("Retained: the broker keeps this and sends it to every future subscriber.")
            }
        }
        if topic.hasPrefix("$") {
            warnings.append("$SYS and other $ topics are usually the broker's own; most brokers reject writes to them.")
        }
        if let size, size >= PublishDraft.largePayloadThreshold {
            warnings.append("Large payload: \(size / (1 << 20)) MB.")
        }
        return warnings
    }

    // MARK: - Conversion

    /// The draft as a command to save: templates kept, placeholder values dropped. Keeps
    /// `commandID` when there is one, so saving a loaded command updates it in place.
    public func makeSavedPublish(name: String) throws -> SavedPublish {
        try validateTopic()
        // On 3.1.1 the response topic is not on screen, so it must not block saving.
        if responseTopicApplies { try Self.validate(responseTopic: properties.responseTopic) }
        let payload: Data
        if payloadTakesPlaceholders, Placeholders.contains(input.text) {
            // Whether a JSON template is valid depends on the values, so it is checked
            // when sending. Saving keeps the text exactly as typed.
            payload = Data(input.text.utf8)
            guard payload.count <= PayloadInput.sizeLimit else {
                throw PayloadInputError.tooLarge(bytes: payload.count, limit: PayloadInput.sizeLimit)
            }
        } else {
            payload = try input.bytes()
        }
        return SavedPublish(
            id: commandID ?? UUID(),
            name: name,
            topic: topic,
            payload: payload,
            qos: qos,
            retain: retain,
            properties: properties
        )
    }

    /// The message to send: every placeholder filled and everything validated.
    public func makeOutgoing() throws -> SavedPublish {
        let unfilled = unfilledPlaceholders
        guard unfilled.isEmpty else { throw PublishError.unfilledPlaceholders(unfilled) }

        let topic = resolvedTopic
        try Self.validate(topic: topic)
        var properties = properties
        properties.responseTopic = resolvedResponseTopic
        try Self.validate(responseTopic: properties.responseTopic)

        return SavedPublish(
            name: commandName.isEmpty ? "ad hoc" : commandName,
            topic: topic,
            payload: try resolvedInput.bytes(),
            qos: qos,
            retain: retain,
            properties: properties
        )
    }
}

/// A command that fits a topic, with the placeholder values the topic supplies.
public struct CommandMatch: Sendable, Equatable, Identifiable {
    public var id: UUID { command.id }
    public let command: SavedPublish
    public let values: [String: String]

    public init(command: SavedPublish, values: [String: String]) {
        self.command = command
        self.values = values
    }
}

extension SavedPublish {
    /// A received message, ready to send again as it arrived but never retained.
    public static func resend(of message: Message, topic: String) -> SavedPublish {
        resend(topic: topic, payload: message.payload, qos: message.qos, properties: message.properties)
    }

    /// The same, from the stream's view of a message, which already knows its topic.
    public static func resend(of detail: MessageDetail) -> SavedPublish {
        resend(topic: detail.topic, payload: detail.rawPayload, qos: detail.qos, properties: detail.properties)
    }

    private static func resend(
        topic: String,
        payload: Data,
        qos: QoS,
        properties received: MessageProperties
    ) -> SavedPublish {
        var properties = MessageProperties()
        properties.contentType = received.contentType
        properties.userProperties = received.userProperties
        return SavedPublish(
            name: "resend",
            topic: topic,
            payload: payload,
            qos: qos,
            retain: false,
            properties: properties
        )
    }

    /// Placeholders in the command's topic, payload and response topic. The response
    /// topic only counts where it is sent, which is MQTT 5.
    public func placeholderNames(includingResponseTopic: Bool = true) -> [String] {
        var draft = PublishDraft(self)
        draft.responseTopicApplies = includingResponseTopic
        return draft.placeholderNames
    }

    /// The placeholder values that let this command be sent for `topic`, or nil when it
    /// does not belong there.
    ///
    /// A templated command fits a topic its template matches, as long as the match fills
    /// every placeholder the command has. A fixed command fits the node it publishes to
    /// and every node above it, so right-clicking a device offers the device's commands.
    public func values(fitting concrete: String, includingResponseTopic: Bool = true) -> [String: String]? {
        let names = placeholderNames(includingResponseTopic: includingResponseTopic)
        if Placeholders.contains(topic) {
            guard let captured = Placeholders.match(template: topic, topic: concrete),
                  names.allSatisfy({ !(captured[$0] ?? "").isEmpty })
            else { return nil }
            return captured
        }
        guard names.isEmpty else { return nil }
        return topic == concrete || topic.hasPrefix(concrete + "/") ? [:] : nil
    }
}
