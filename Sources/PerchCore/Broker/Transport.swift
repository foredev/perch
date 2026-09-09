/// How Perch reaches a broker.
public enum Transport: String, Codable, Sendable, CaseIterable, Equatable {
    case tcp, tls, ws, wss

    public var defaultPort: Int {
        switch self {
        case .tcp: 1883
        case .tls: 8883
        case .ws: 80
        case .wss: 443
        }
    }

    public var isEncrypted: Bool {
        self == .tls || self == .wss
    }

    public var scheme: String {
        switch self {
        case .tcp: "mqtt"
        case .tls: "mqtts"
        case .ws: "ws"
        case .wss: "wss"
        }
    }
}

/// Protocol level used for a connection.
public enum MQTTVersion: String, Codable, Sendable, CaseIterable, Equatable {
    case v3_1_1 = "3.1.1"
    case v5 = "5.0"
}
