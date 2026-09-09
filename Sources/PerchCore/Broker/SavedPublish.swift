import Foundation

/// A named message stored on a profile so it can be re-fired without retyping.
public struct SavedPublish: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var topic: String
    public var payload: Data
    public var qos: QoS
    public var retain: Bool
    /// MQTT 5 properties to send with it. Ignored on a 3.1.1 connection.
    public var properties: MessageProperties

    public init(
        id: UUID = UUID(),
        name: String,
        topic: String,
        payload: Data,
        qos: QoS = .atMostOnce,
        retain: Bool = false,
        properties: MessageProperties = MessageProperties()
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.payload = payload
        self.qos = qos
        self.retain = retain
        self.properties = properties
    }
}
