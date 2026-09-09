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

/// MQTT 5 metadata attached to a message. Empty for MQTT 3.1.1, which has none.
public struct MessageProperties: Sendable, Equatable {
    /// Name/value pairs from the publisher. Duplicate names are legal and order matters.
    public var userProperties: [(name: String, value: String)] = []
    public var contentType: String?
    public var responseTopic: String?
    public var correlationData: Data?

    public init() {}

    public var isEmpty: Bool {
        userProperties.isEmpty && contentType == nil && responseTopic == nil && correlationData == nil
    }

    /// Standard properties first, then user properties: the former are fewer and better
    /// known, so they belong at the top of the detail pane.
    public var displayPairs: [(name: String, value: String)] {
        var pairs: [(name: String, value: String)] = []
        if let contentType { pairs.append((name: "Content type", value: contentType)) }
        if let responseTopic { pairs.append((name: "Response topic", value: responseTopic)) }
        if let correlationData {
            pairs.append((name: "Correlation data", value: correlationData.map { String(format: "%02x", $0) }.joined()))
        }
        pairs.append(contentsOf: userProperties)
        return pairs
    }

    public static func == (lhs: MessageProperties, rhs: MessageProperties) -> Bool {
        lhs.userProperties.map(\.name) == rhs.userProperties.map(\.name)
            && lhs.userProperties.map(\.value) == rhs.userProperties.map(\.value)
            && lhs.contentType == rhs.contentType
            && lhs.responseTopic == rhs.responseTopic
            && lhs.correlationData == rhs.correlationData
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
    public let properties: MessageProperties

    public init(
        id: UInt64,
        topicID: TopicID,
        payload: Data,
        qos: QoS,
        retained: Bool,
        timestamp: Date,
        properties: MessageProperties = MessageProperties()
    ) {
        self.id = id
        self.topicID = topicID
        self.payload = payload
        self.qos = qos
        self.retained = retained
        self.timestamp = timestamp
        self.properties = properties
    }

    public var byteCount: Int { payload.count }
}
