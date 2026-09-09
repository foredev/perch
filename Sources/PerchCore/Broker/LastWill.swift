import Foundation

/// Message the broker publishes on Perch's behalf if the connection drops ungracefully.
public struct LastWill: Codable, Sendable, Equatable {
    public var topic: String
    public var payload: Data
    public var qos: QoS
    public var retain: Bool

    public init(topic: String, payload: Data, qos: QoS = .atMostOnce, retain: Bool = false) {
        self.topic = topic
        self.payload = payload
        self.qos = qos
        self.retain = retain
    }
}
