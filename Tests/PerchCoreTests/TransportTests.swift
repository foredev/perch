import Foundation
import Testing
@testable import PerchCore

/// Proves the transports over real sockets. The TLS mapping has been unit-tested since
/// Milestone 2, but a mapping that compiles is not a connection that works.
@Suite(.serialized, .enabled(if: MosquittoContainer.isDockerAvailable, "Docker is not available"))
final class TransportSocketTests {
    let certificates: TestCertificates
    let broker: MosquittoContainer
    let secrets = InMemorySecretStore()

    init() throws {
        certificates = try TestCertificates()
        broker = try MosquittoContainer(certificates: certificates)
    }

    deinit {
        broker.stop()
        certificates.cleanUp()
    }

    private func profile(
        name: String,
        transport: Transport,
        port: Int,
        tls: TLSConfig? = nil,
        host: String = "127.0.0.1",
        timeout: TimeInterval = 8
    ) -> BrokerProfile {
        BrokerProfile(
            name: name,
            transport: transport,
            host: host,
            port: port,
            version: .v5,
            tls: tls,
            keepAlive: 10,
            connectTimeout: timeout
        )
    }

    private func connection(_ profile: BrokerProfile) -> BrokerConnection {
        BrokerConnection(profile: profile, secrets: secrets, backoff: BackoffPolicy(base: 0.1, factor: 2, cap: 1, jitterFraction: 0))
    }

    private func failureReason(_ connection: BrokerConnection) async -> String? {
        if case let .failed(reason) = await connection.state { return reason }
        return nil
    }

    // MARK: - WebSocket

    @Test func connectsOverWebSocket() async throws {
        let connection = connection(profile(name: "ws", transport: .ws, port: broker.webSocketPort))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "ws failed: \(reason)")
    }

    @Test func webSocketCarriesMessagesBothWays() async throws {
        var profile = profile(name: "ws traffic", transport: .ws, port: broker.webSocketPort)
        profile.subscriptions = [Subscription(filter: "ws/#", qos: .atLeastOnce)]
        let connection = connection(profile)
        defer { Task { await connection.disconnect() } }
        await connection.connect()
        let connected = await connection.state.isConnected
        #expect(connected)

        try await connection.publish(SavedPublish(
            name: "over ws",
            topic: "ws/echo",
            payload: Data("hello over websockets".utf8),
            qos: .atLeastOnce
        ))

        let store = await connection.store
        for _ in 0..<60 where store.statistics.messageCount == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(String(decoding: store.ring.mostRecent(1).first?.payload ?? Data(), as: UTF8.self)
                == "hello over websockets")
    }

    // MARK: - TLS

    @Test func connectsOverTLSWithAPrivateCA() async throws {
        let tls = TLSConfig(caCertificatePath: certificates.caCertificate.path)
        let connection = connection(profile(name: "tls", transport: .tls, port: broker.tlsPort, tls: tls))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "tls failed: \(reason)")
    }

    @Test func tlsFailsWithoutTheCAAndSaysWhy() async throws {
        // No trust roots: the broker's certificate is signed by a CA the system does not know.
        let connection = connection(profile(name: "tls untrusted", transport: .tls, port: broker.tlsPort, tls: TLSConfig()))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        #expect(connected == false)
        let reason = await failureReason(connection) ?? ""
        // A generic "connection failed" would send the user hunting for a network problem.
        #expect(reason.localizedCaseInsensitiveContains("cert")
                || reason.localizedCaseInsensitiveContains("tls")
                || reason.localizedCaseInsensitiveContains("ssl"),
                "unhelpful failure reason: \(reason)")
    }

    @Test func allowUntrustedConnectsToAPrivateCA() async throws {
        // The escape hatch, and the only reason this connection can succeed.
        let tls = TLSConfig(allowUntrusted: true)
        let connection = connection(profile(name: "tls insecure", transport: .tls, port: broker.tlsPort, tls: tls))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "failed: \(reason)")
    }

    @Test func tlsVerifiesTheHostnameAgainstTheCertificate() async throws {
        // The certificate carries SANs for 127.0.0.1 and localhost, so both must work.
        let tls = TLSConfig(caCertificatePath: certificates.caCertificate.path)
        let connection = connection(profile(name: "tls by name", transport: .tls, port: broker.tlsPort, tls: tls, host: "localhost"))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "failed: \(reason)")
    }

    // MARK: - Mutual TLS

    @Test func mutualTLSConnectsWithAClientCertificate() async throws {
        let tls = TLSConfig(
            caCertificatePath: certificates.caCertificate.path,
            clientCertificatePath: certificates.clientCertificate.path,
            clientKeyPath: certificates.clientKey.path
        )
        #expect(tls.usesMutualTLS)
        let connection = connection(profile(name: "mtls", transport: .tls, port: broker.mutualTLSPort, tls: tls))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "mtls failed: \(reason)")
    }

    @Test func mutualTLSIsRefusedWithoutAClientCertificate() async throws {
        // Same listener, no client certificate: the broker requires one.
        let tls = TLSConfig(caCertificatePath: certificates.caCertificate.path)
        let connection = connection(profile(name: "mtls missing", transport: .tls, port: broker.mutualTLSPort, tls: tls))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        #expect(connected == false)
    }

    // MARK: - Secure WebSocket

    @Test func connectsOverSecureWebSocket() async throws {
        let tls = TLSConfig(caCertificatePath: certificates.caCertificate.path)
        let connection = connection(profile(name: "wss", transport: .wss, port: broker.secureWebSocketPort, tls: tls))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let connected = await connection.state.isConnected
        let reason = await failureReason(connection) ?? "-"
        #expect(connected, "wss failed: \(reason)")
    }

    // MARK: - Failure shape

    @Test func aClosedPortFailsWithinTheConnectTimeout() async throws {
        let connection = connection(profile(name: "closed", transport: .tcp, port: broker.port + 900, timeout: 1))

        let start = ContinuousClock.now
        await connection.connect()
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        let connected = await connection.state.isConnected
        #expect(connected == false)
        // The configured timeout is respected rather than hanging on a dead port.
        #expect(seconds < 4, "took \(seconds)s with a 1s timeout")
    }
}
