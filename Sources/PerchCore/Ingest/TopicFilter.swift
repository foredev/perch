import Foundation

/// MQTT topic filter matching, wildcards included.
///
/// The `$`-topic rule is the one most implementations miss: per MQTT 3.1.1 §4.7.2, a
/// wildcard at the first level does not match topics beginning with `$`. Without it,
/// subscribing to `#` floods the stream with broker statistics nobody asked for.
public struct TopicFilter: Sendable, Equatable {
    public let pattern: String
    private let levels: [String]

    public init(_ pattern: String) {
        self.pattern = pattern
        levels = pattern.isEmpty
            ? []
            : pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }

    /// A filter for a topic and everything beside it: the parent level plus `/#`.
    ///
    /// Many devices answer a command on a sibling topic (`devices/unit-7/cmd` answered
    /// on `devices/unit-7/ack`), so this is what Show Replies filters to. A single-level
    /// topic has no parent worth widening to, so it stays as it is.
    public static func siblings(of topic: String) -> String {
        guard let slash = topic.lastIndex(of: "/") else { return topic }
        return topic[..<slash] + "/#"
    }

    public var isWildcard: Bool {
        levels.contains("#") || levels.contains("+")
    }

    public func matches(_ topic: String) -> Bool {
        guard !levels.isEmpty else { return false }
        let topicLevels = topic.split(separator: "/", omittingEmptySubsequences: false).map(String.init)

        if let first = topicLevels.first, first.hasPrefix("$") {
            // A system topic is only reachable by a filter that names the prefix itself.
            guard let filterFirst = levels.first, filterFirst != "#", filterFirst != "+" else { return false }
        }

        return match(topicLevels, from: 0, filterIndex: 0)
    }

    private func match(_ topicLevels: [String], from topicIndex: Int, filterIndex: Int) -> Bool {
        var topicIndex = topicIndex
        var filterIndex = filterIndex

        while filterIndex < levels.count {
            let filterLevel = levels[filterIndex]

            if filterLevel == "#" {
                // Matches the remaining levels, and the parent itself: "sport/#" matches
                // "sport" (§4.7.1.2).
                return true
            }
            guard topicIndex < topicLevels.count else { return false }
            if filterLevel != "+", filterLevel != topicLevels[topicIndex] {
                return false
            }
            topicIndex += 1
            filterIndex += 1
        }

        return topicIndex == topicLevels.count
    }
}
