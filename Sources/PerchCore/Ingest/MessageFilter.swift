import Foundation

/// What the stream is currently showing. Predicates combine with AND.
public struct MessageFilter: Sendable, Equatable {
    /// MQTT-style topic filter, e.g. `sensors/+/status`.
    public var topicFilter: String = ""
    /// Free text, matched against the topic and the payload.
    public var searchText: String = ""
    public var usesRegex: Bool = false
    public var allowedQoS: Set<QoS> = Set(QoS.allCases)
    public var retainedOnly: Bool = false
    /// Topic filters whose traffic is hidden. Set from the profile's muted subscriptions
    /// rather than typed by the user.
    public var mutedFilters: [String] = []
    /// The profile's subscriptions that are *not* muted. A message covered by one of
    /// these stays visible even if a muted filter also matches it: muting a broad filter
    /// must not hide traffic the user is watching through a narrower one.
    public var audibleFilters: [String] = []

    public init() {}

    public var isActive: Bool {
        !topicFilter.isEmpty
            || !searchText.isEmpty
            || retainedOnly
            || allowedQoS != Set(QoS.allCases)
            || !mutedFilters.isEmpty
    }

    /// How many of the QoS and retained switches are hiding traffic right now.
    ///
    /// Drives the filter menu's badge. It lives here so "the control is quiet unless it is
    /// actually filtering" is one tested rule rather than a condition spelled out in the
    /// view — the old bar lit all three QoS buttons when every level was allowed, which
    /// made the default state the loudest thing on screen.
    public var hiddenCategoryCount: Int {
        (QoS.allCases.count - allowedQoS.count) + (retainedOnly ? 1 : 0)
    }

    /// Puts every message category back on screen.
    ///
    /// Deliberately leaves the topic filter and the search text alone: those are what the
    /// user typed, and throwing them away is a different intent from un-hiding a QoS level.
    public mutating func showAllCategories() {
        allowedQoS = Set(QoS.allCases)
        retainedOnly = false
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

        if !mutedFilters.isEmpty, isMuted(topic) { return false }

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

    /// A topic is muted when a muted filter covers it and no audible filter does.
    private func isMuted(_ topic: String) -> Bool {
        guard mutedFilters.contains(where: { TopicFilter($0).matches(topic) }) else { return false }
        return !audibleFilters.contains(where: { TopicFilter($0).matches(topic) })
    }

    /// Text payloads are searched as text; anything else as hex, so binary payloads are
    /// still searchable rather than silently unmatchable.
    private func searchableBody(of message: Message) -> String {
        if let text = String(data: message.payload, encoding: .utf8) { return text }
        return message.payload.map { String(format: "%02x", $0) }.joined()
    }
}
