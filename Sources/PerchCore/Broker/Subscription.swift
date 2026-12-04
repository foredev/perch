import Foundation

public enum SubscriptionError: Error, LocalizedError, Equatable, Sendable {
    case emptyFilter
    /// `#` matches every remaining level, so it is only meaningful as the final level.
    case misplacedMultiLevelWildcard
    /// `+` and `#` must each occupy an entire level: `a/+/b` is valid, `a/b+` is not.
    case wildcardWithinLevel
    /// Another subscription on the same broker already uses this filter.
    case duplicateFilter

    public var errorDescription: String? {
        switch self {
        case .emptyFilter:
            "A topic filter is required"
        case .misplacedMultiLevelWildcard:
            "# matches everything after it, so it can only be the last level"
        case .wildcardWithinLevel:
            "+ and # must each take a whole level, as in a/+/b — not a/b+"
        case .duplicateFilter:
            "This broker already has a subscription with this filter"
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
    /// Paused subscriptions are kept in the list but not sent to the broker, so nothing
    /// arrives for them until they are resumed.
    public var isPaused: Bool

    public init(
        id: UUID = UUID(),
        filter: String,
        qos: QoS = .atMostOnce,
        colorHex: String? = nil,
        isMuted: Bool = false,
        isPaused: Bool = false
    ) {
        self.id = id
        self.filter = filter
        self.qos = qos
        self.colorHex = colorHex
        self.isMuted = isMuted
        self.isPaused = isPaused
    }

    /// Whether the broker should be asked for this filter.
    public var isActive: Bool { !filter.isEmpty && !isPaused }

    private enum CodingKeys: String, CodingKey {
        case id, filter, qos, colorHex, isMuted, isPaused
    }

    /// Written by hand so profiles saved before a field existed still load: a synthesized
    /// decoder would reject the whole profiles.json over one missing key.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        filter = try container.decode(String.self, forKey: .filter)
        qos = try container.decode(QoS.self, forKey: .qos)
        colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex)
        isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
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
