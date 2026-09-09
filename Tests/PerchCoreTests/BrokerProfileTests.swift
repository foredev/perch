import Foundation
import Testing
@testable import PerchCore

@Suite struct TransportTests {
    @Test func defaultPortMatchesTransport() {
        #expect(Transport.tcp.defaultPort == 1883)
        #expect(Transport.tls.defaultPort == 8883)
        #expect(Transport.ws.defaultPort == 80)
        #expect(Transport.wss.defaultPort == 443)
    }

    @Test func onlyTLSTransportsAreEncrypted() {
        #expect(Transport.tcp.isEncrypted == false)
        #expect(Transport.ws.isEncrypted == false)
        #expect(Transport.tls.isEncrypted)
        #expect(Transport.wss.isEncrypted)
    }
}

@Suite struct BrokerProfileTests {
    @Test func profileRoundTripsThroughJSON() throws {
        let profile = BrokerProfile(
            name: "Fore prod",
            transport: .wss,
            host: "mqtt.example.com",
            port: 443,
            version: .v5,
            username: "admin",
            tls: TLSConfig(caCertificatePath: "/tmp/ca.pem", allowUntrusted: true),
            lastWill: LastWill(topic: "perch/status", payload: Data("offline".utf8), qos: .atLeastOnce, retain: true),
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atMostOnce, colorHex: "#4C9AFF", isMuted: false)],
            savedPublishes: [SavedPublish(name: "reboot", topic: "fore/cmd/unit-7", payload: Data("{}".utf8))]
        )

        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(BrokerProfile.self, from: data)

        #expect(decoded == profile)
    }

    @Test func decodingToleratesMissingOptionalFields() throws {
        let json = Data("""
        { "id": "5B8E1F9C-0000-4000-8000-000000000001", "name": "minimal", "host": "localhost" }
        """.utf8)

        let profile = try JSONDecoder().decode(BrokerProfile.self, from: json)

        #expect(profile.name == "minimal")
        #expect(profile.host == "localhost")
        #expect(profile.transport == .tcp)
        #expect(profile.port == 1883)
        #expect(profile.version == .v5)
        #expect(profile.cleanStart)
        #expect(profile.keepAlive == 60)
        #expect(profile.connectTimeout == 10)
        #expect(profile.username == nil)
        #expect(profile.subscriptions.isEmpty)
        #expect(profile.clientID.hasPrefix("perch-"))
    }

    @Test func webSocketPathDefaultsToMQTT() {
        #expect(BrokerProfile(name: "ws", transport: .ws, host: "h").webSocketPath == "/mqtt")
        // An empty path would produce an invalid upgrade request.
        #expect(BrokerProfile(name: "ws", host: "h", webSocketPath: "").webSocketPath == "/mqtt")
    }

    @Test func webSocketPathAndTLSPathsRoundTripThroughJSON() throws {
        let profile = BrokerProfile(
            name: "secure ws",
            transport: .wss,
            host: "mqtt.example.com",
            tls: TLSConfig(
                caCertificatePath: "/certs/ca.pem",
                clientCertificatePath: "/certs/client.pem",
                clientKeyPath: "/certs/client.key",
                allowUntrusted: false
            ),
            webSocketPath: "/broker/mqtt"
        )

        let decoded = try JSONDecoder().decode(BrokerProfile.self, from: try JSONEncoder().encode(profile))

        #expect(decoded.webSocketPath == "/broker/mqtt")
        #expect(decoded.tls?.caCertificatePath == "/certs/ca.pem")
        #expect(decoded.tls?.usesMutualTLS == true)
    }

    @Test func generatedClientIDIsPrefixedAndUnique() {
        let first = BrokerProfile.generateClientID()
        let second = BrokerProfile.generateClientID()

        #expect(first.hasPrefix("perch-"))
        #expect(first != second)
        // Brokers commonly cap client IDs at 23 characters for MQTT 3.1 compatibility.
        #expect(first.count <= 23)
    }

    @Test func newProfileTakesDefaultPortForItsTransport() {
        let profile = BrokerProfile(name: "local", transport: .tls, host: "localhost")

        #expect(profile.port == 8883)
    }
}

@Suite struct SubscriptionValidationTests {
    @Test func validFilterPasses() throws {
        try Subscription(filter: "fore/+/status", qos: .atLeastOnce).validate()
        try Subscription(filter: "#", qos: .atMostOnce).validate()
    }

    @Test func emptyFilterIsRejected() {
        let subscription = Subscription(filter: "", qos: .atMostOnce)

        #expect(throws: SubscriptionError.emptyFilter) {
            try subscription.validate()
        }
    }

    @Test func multiLevelWildcardMustBeLastLevel() {
        #expect(throws: SubscriptionError.misplacedMultiLevelWildcard) {
            try Subscription(filter: "fore/#/status", qos: .atMostOnce).validate()
        }
    }

    @Test func wildcardMustOccupyAWholeLevel() {
        #expect(throws: SubscriptionError.wildcardWithinLevel) {
            try Subscription(filter: "fore/unit+/status", qos: .atMostOnce).validate()
        }
        #expect(throws: SubscriptionError.wildcardWithinLevel) {
            try Subscription(filter: "fore/tele#", qos: .atMostOnce).validate()
        }
    }
}
