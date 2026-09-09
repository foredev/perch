import Foundation

/// Identifies an interned topic. An integer on the hot path instead of a string, so
/// ingest does no repeated parsing or hashing of long topic names.
public struct TopicID: Hashable, Sendable, Comparable {
    public let rawValue: Int

    public init(_ rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: TopicID, rhs: TopicID) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// One received message. A struct so snapshots the UI renders cannot change underneath it.
public struct Message: Sendable, Identifiable, Equatable {
    /// Monotonic sequence assigned on ingest, unique for the lifetime of a store.
    public let id: UInt64
    public let topicID: TopicID
    public let payload: Data
    public let qos: QoS
    public let retained: Bool
    public let timestamp: Date

    public init(
        id: UInt64,
        topicID: TopicID,
        payload: Data,
        qos: QoS,
        retained: Bool,
        timestamp: Date
    ) {
        self.id = id
        self.topicID = topicID
        self.payload = payload
        self.qos = qos
        self.retained = retained
        self.timestamp = timestamp
    }

    public var byteCount: Int { payload.count }
}
