/// MQTT quality of service level.
public enum QoS: Int, Codable, Sendable, CaseIterable, Equatable {
    case atMostOnce = 0
    case atLeastOnce = 1
    case exactlyOnce = 2
}
