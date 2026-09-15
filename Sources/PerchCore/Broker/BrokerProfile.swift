import Foundation

/// Everything Perch needs to connect to one broker, minus its secrets.
///
/// Secrets (password, client-key passphrase) are held by a `SecretStore` keyed by this
/// profile's `id`, so the persisted JSON stays safe to read, diff and share.
public struct BrokerProfile: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    /// The folder this profile is filed under in the sidebar, or `nil` for the root.
    /// Folders are optional: a profile that has never been filed carries no value here and
    /// writes no key, so a library without folders produces the JSON it always did.
    public var folderID: UUID?
    public var transport: Transport
    public var host: String
    public var port: Int
    public var clientID: String
    public var version: MQTTVersion
    public var username: String?
    public var tls: TLSConfig?
    public var cleanStart: Bool
    public var keepAlive: TimeInterval
    /// How long to wait for a connection before giving up.
    public var connectTimeout: TimeInterval
    /// URL path for ws/wss connections. Brokers behind a proxy often use something other
    /// than the conventional /mqtt.
    public var webSocketPath: String
    /// MQTT 5 session expiry, in seconds. `nil` means the broker's default.
    public var sessionExpiry: TimeInterval?
    public var lastWill: LastWill?
    public var subscriptions: [Subscription]
    public var savedPublishes: [SavedPublish]

    public init(
        id: UUID = UUID(),
        name: String,
        folderID: UUID? = nil,
        transport: Transport = .tcp,
        host: String,
        port: Int? = nil,
        clientID: String = BrokerProfile.generateClientID(),
        version: MQTTVersion = .v5,
        username: String? = nil,
        tls: TLSConfig? = nil,
        cleanStart: Bool = true,
        keepAlive: TimeInterval = 60,
        connectTimeout: TimeInterval = 10,
        webSocketPath: String = "/mqtt",
        sessionExpiry: TimeInterval? = nil,
        lastWill: LastWill? = nil,
        subscriptions: [Subscription] = [],
        savedPublishes: [SavedPublish] = []
    ) {
        self.id = id
        self.name = name
        self.folderID = folderID
        self.transport = transport
        self.host = host
        self.port = port ?? transport.defaultPort
        self.clientID = clientID
        self.version = version
        self.username = username
        self.tls = tls
        self.cleanStart = cleanStart
        self.keepAlive = keepAlive
        self.connectTimeout = connectTimeout
        self.webSocketPath = webSocketPath.isEmpty ? "/mqtt" : webSocketPath
        self.sessionExpiry = sessionExpiry
        self.lastWill = lastWill
        self.subscriptions = subscriptions
        self.savedPublishes = savedPublishes
    }

    /// MQTT 3.1 permits only 23 characters, and some brokers still enforce it.
    public static func generateClientID() -> String {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        return "perch-\(suffix)"
    }

    public var displayAddress: String {
        "\(transport.scheme)://\(host):\(port)"
    }
}

// Hand-written decoding so a hand-edited profiles.json missing newer fields still loads,
// and so `port` falls back to the default for its transport rather than zero.
extension BrokerProfile {
    private enum CodingKeys: String, CodingKey {
        case id, name, folderID, transport, host, port, clientID, version, username, tls
        case cleanStart, keepAlive, connectTimeout, webSocketPath
        case sessionExpiry, lastWill, subscriptions, savedPublishes
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let transport = try container.decodeIfPresent(Transport.self, forKey: .transport) ?? .tcp
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            folderID: try container.decodeIfPresent(UUID.self, forKey: .folderID),
            transport: transport,
            host: try container.decode(String.self, forKey: .host),
            port: try container.decodeIfPresent(Int.self, forKey: .port) ?? transport.defaultPort,
            clientID: try container.decodeIfPresent(String.self, forKey: .clientID)
                ?? BrokerProfile.generateClientID(),
            version: try container.decodeIfPresent(MQTTVersion.self, forKey: .version) ?? .v5,
            username: try container.decodeIfPresent(String.self, forKey: .username),
            tls: try container.decodeIfPresent(TLSConfig.self, forKey: .tls),
            cleanStart: try container.decodeIfPresent(Bool.self, forKey: .cleanStart) ?? true,
            keepAlive: try container.decodeIfPresent(TimeInterval.self, forKey: .keepAlive) ?? 60,
            connectTimeout: try container.decodeIfPresent(TimeInterval.self, forKey: .connectTimeout) ?? 10,
            webSocketPath: try container.decodeIfPresent(String.self, forKey: .webSocketPath) ?? "/mqtt",
            sessionExpiry: try container.decodeIfPresent(TimeInterval.self, forKey: .sessionExpiry),
            lastWill: try container.decodeIfPresent(LastWill.self, forKey: .lastWill),
            subscriptions: try container.decodeIfPresent([Subscription].self, forKey: .subscriptions) ?? [],
            savedPublishes: try container.decodeIfPresent([SavedPublish].self, forKey: .savedPublishes) ?? []
        )
    }
}
