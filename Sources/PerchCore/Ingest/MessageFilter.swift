import Foundation

/// What the stream is currently showing. Predicates combine with AND.
public struct MessageFilter: Sendable, Equatable {
    /// MQTT-style topic filter, e.g. `fore/+/status`.
    public var topicFilter: String = ""
    /// Free text, matched against the topic and the payload.
    public var searchText: String = ""
    public var usesRegex: Bool = false
    public var allowedQoS: Set<QoS> = Set(QoS.allCases)
    public var retainedOnly: Bool = false

    public init() {}

    public var isActive: Bool {
        !topicFilter.isEmpty
            || !searchText.isEmpty
            || retainedOnly
            || allowedQoS != Set(QoS.allCases)
    }

    /// Non-nil when `usesRegex` is on and the pattern will not compile. Surfaced so a
    /// half-typed pattern reads as "not valid yet" rather than "nothing matches".
    public var regexError: String? {
        guard usesRegex, !searchText.isEmpty else { return nil }
        do {
            _ = try Regex(searchText)
            return nil
        } catch {
            return (error as NSError).localizedDescription
        }
    }

    public func matches(_ message: Message, topicIndex: TopicIndex) -> Bool {
        guard allowedQoS.contains(message.qos) else { return false }
        if retainedOnly, !message.retained { return false }

        let topic = topicIndex.topic(for: message.topicID) ?? ""

        if !topicFilter.isEmpty, !TopicFilter(topicFilter).matches(topic) {
            return false
        }

        guard !searchText.isEmpty else { return true }
        let haystacks = [topic, searchableBody(of: message)]

        if usesRegex {
            guard let regex = try? Regex(searchText) else { return false }
            return haystacks.contains { $0.contains(regex) }
        }
        return haystacks.contains { $0.localizedCaseInsensitiveContains(searchText) }
    }

    /// Text payloads are searched as text; anything else as hex, so binary payloads are
    /// still searchable rather than silently unmatchable.
    private func searchableBody(of message: Message) -> String {
        if let text = String(data: message.payload, encoding: .utf8) { return text }
        return message.payload.map { String(format: "%02x", $0) }.joined()
    }
}
