import Foundation

public enum PublishError: Error, LocalizedError, Sendable, Equatable {
    case emptyTopic
    case wildcardInTopic
    case invalidCharacterInTopic
    case topicTooLong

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
        }
    }
}

/// A message being composed.
///
/// Publishing is the one thing Perch does that changes state for everybody else, so
/// validity and warnings live here as pure functions rather than in the view.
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
            let looksLikeJSON = decoded.first(where: { !$0.isWhitespace }).map { $0 == "{" || $0 == "[" } ?? false
            format = looksLikeJSON ? .json : .text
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
    }

    public func validateTopic() throws {
        guard !topic.isEmpty else { throw PublishError.emptyTopic }
        // §3.3.2.1: wildcards are for subscriptions. A broker rejects the packet and drops
        // the connection, so catching it here is kinder than learning it that way.
        guard !topic.contains("+"), !topic.contains("#") else { throw PublishError.wildcardInTopic }
        guard !topic.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw PublishError.invalidCharacterInTopic
        }
        guard topic.utf8.count <= PublishDraft.topicByteLimit else { throw PublishError.topicTooLong }
    }

    /// True while nothing has been entered. The view uses this to hold back validation
    /// messages: telling someone their topic is missing before they have typed is noise,
    /// not help. The error itself is still reported, so Publish stays disabled.
    public var isPristine: Bool {
        topic.isEmpty && input.text.isEmpty
    }

    /// Non-nil while the draft cannot be sent.
    public var validationError: String? {
        do {
            try validateTopic()
        } catch {
            return error.localizedDescription
        }
        return input.validationError
    }

    /// Things worth saying before sending, but not worth blocking.
    ///
    /// Kept deliberately rare: a warning that appears on every publish stops being read.
    public var warnings: [String] {
        var warnings: [String] = []
        let size = input.estimatedByteCount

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

    public func makeSavedPublish(name: String) throws -> SavedPublish {
        try validateTopic()
        return SavedPublish(
            name: name,
            topic: topic,
            payload: try input.bytes(),
            qos: qos,
            retain: retain,
            properties: properties
        )
    }
}
