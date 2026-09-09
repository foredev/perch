import Foundation

public enum SubscriptionError: Error, LocalizedError, Equatable, Sendable {
    case emptyFilter
    /// `#` matches every remaining level, so it is only meaningful as the final level.
    case misplacedMultiLevelWildcard
    /// `+` and `#` must each occupy an entire level: `a/+/b` is valid, `a/b+` is not.
    case wildcardWithinLevel

    public var errorDescription: String? {
        switch self {
        case .emptyFilter:
            "A topic filter is required"
        case .misplacedMultiLevelWildcard:
            "# matches everything after it, so it can only be the last level"
        case .wildcardWithinLevel:
            "+ and # must each take a whole level, as in a/+/b — not a/b+"
        }
    }
}

/// A topic filter Perch subscribes to on connect, plus its presentation in the UI.
public struct Subscription: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var filter: String
    public var qos: QoS
    /// Colour used to tint this subscription's messages in the stream and tree.
    public var colorHex: String?
    /// Muted subscriptions stay subscribed but are hidden from the stream.
    public var isMuted: Bool

    public init(
        id: UUID = UUID(),
        filter: String,
        qos: QoS = .atMostOnce,
        colorHex: String? = nil,
        isMuted: Bool = false
    ) {
        self.id = id
        self.filter = filter
        self.qos = qos
        self.colorHex = colorHex
        self.isMuted = isMuted
    }

    public func validate() throws {
        guard !filter.isEmpty else { throw SubscriptionError.emptyFilter }

        let levels = filter.split(separator: "/", omittingEmptySubsequences: false)

        for level in levels where level.contains("#") || level.contains("+") {
            guard level == "#" || level == "+" else {
                throw SubscriptionError.wildcardWithinLevel
            }
        }

        if let hashIndex = levels.firstIndex(of: "#"), hashIndex != levels.index(before: levels.endIndex) {
            throw SubscriptionError.misplacedMultiLevelWildcard
        }
    }
}
