import Foundation
import Testing
@testable import PerchCore

/// Requires Docker. Skipped entirely when it is unavailable.
@Suite(.serialized, .enabled(if: MosquittoContainer.isDockerAvailable, "Docker is not available"))
final class BrokerIntegrationTests {
    let broker: MosquittoContainer
    let secrets = InMemorySecretStore()

    init() throws {
        broker = try MosquittoContainer()
    }

    deinit {
        broker.stop()
    }

    private func profile(name: String, version: MQTTVersion = .v3_1_1) -> BrokerProfile {
        BrokerProfile(
            name: name,
            transport: .tcp,
            host: "127.0.0.1",
            port: broker.port,
            version: version,
            keepAlive: 10,
            connectTimeout: 5
        )
    }

    private func connection(_ profile: BrokerProfile) -> BrokerConnection {
        BrokerConnection(
            profile: profile,
            secrets: secrets,
            backoff: BackoffPolicy(base: 0.1, factor: 2, cap: 1, jitterFraction: 0)
        )
    }

    @Test func connectsAndReportsANewSession() async throws {
        let connection = connection(profile(name: "v311"))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let state = await connection.state
        #expect(state == .connected(sessionPresent: false))
        let events = await connection.eventLog.events
        #expect(events.contains { $0.kind == .connected(sessionPresent: false) })
    }

    @Test func mqtt5ConnectsToo() async throws {
        let connection = connection(profile(name: "v5", version: .v5))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let state = await connection.state
        #expect(state.isConnected)
    }

    @Test func subscribeReportsGrantedQoS() async throws {
        let connection = connection(profile(name: "subscribe"))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        try await connection.subscribe([
            Subscription(filter: "fore/tele/#", qos: .atLeastOnce),
            Subscription(filter: "fore/cmd/+", qos: .exactlyOnce),
        ])

        let events = await connection.eventLog.events
        let granted = events.compactMap { event -> [(filter: String, qos: QoS)]? in
            if case let .subscribed(list) = event.kind { return list } else { return nil }
        }.flatMap { $0 }
        #expect(granted.count == 2)
        #expect(granted.first { $0.filter == "fore/tele/#" }?.qos == .atLeastOnce)
        #expect(granted.first { $0.filter == "fore/cmd/+" }?.qos == .exactlyOnce)
    }

    @Test func publishSucceedsAndIsLogged() async throws {
        let connection = connection(profile(name: "publish"))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        try await connection.publish(SavedPublish(
            name: "status",
            topic: "fore/tele/unit-7/status",
            payload: Data(#"{"soc":78.4}"#.utf8),
            qos: .atLeastOnce
        ))

        let events = await connection.eventLog.events
        #expect(events.contains { $0.kind == .published(topic: "fore/tele/unit-7/status", bytes: 12) })
    }

    @Test func invalidSubscriptionIsRejectedBeforeReachingTheBroker() async throws {
        let connection = connection(profile(name: "invalid"))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        await #expect(throws: BrokerConnectionError.self) {
            try await connection.subscribe([Subscription(filter: "fore/#/status", qos: .atMostOnce)])
        }
    }

    @Test func reconnectsOnItsOwnAfterTheBrokerRestarts() async throws {
        let connection = connection(profile(name: "resilient"))
        defer { Task { await connection.disconnect() } }
        await connection.setAutoReconnect(true)
        await connection.connect()
        #expect(await connection.state.isConnected)

        try broker.restart()

        // Give the close listener and backoff time to bring it back.
        var recovered = false
        for _ in 0..<60 {
            if await connection.state.isConnected { recovered = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(recovered, "connection did not recover after the broker restarted")

        let events = await connection.eventLog.events
        // The loss must be visible, not silently papered over.
        #expect(events.contains { if case .disconnected = $0.kind { true } else { false } })
        #expect(events.filter { $0.kind == .connecting }.count >= 2)
    }

    @Test func disconnectIsNotMistakenForADrop() async throws {
        let connection = connection(profile(name: "graceful"))
        await connection.setAutoReconnect(true)
        await connection.connect()

        await connection.disconnect()
        try await Task.sleep(for: .milliseconds(500))

        let state = await connection.state
        #expect(state == .disconnected)
        let events = await connection.eventLog.events
        #expect(!events.contains { if case .reconnectScheduled = $0.kind { true } else { false } })
    }
}
