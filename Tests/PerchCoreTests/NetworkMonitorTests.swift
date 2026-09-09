import Foundation
import Testing
@testable import PerchCore

@Suite struct NetworkAwareReconnectTests {
    /// Long backoff on purpose: if a retry happens quickly, only the network trigger can
    /// have caused it.
    private func connection() -> BrokerConnection {
        BrokerConnection(
            profile: BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2),
            secrets: InMemorySecretStore(),
            backoff: BackoffPolicy(base: 30, factor: 2, cap: 60, jitterFraction: 0)
        )
    }

    private func connectingCount(_ connection: BrokerConnection) async -> Int {
        await connection.eventLog.events.filter { $0.kind == .connecting }.count
    }

    @Test func losingTheNetworkIsRecorded() async {
        let connection = connection()

        await connection.networkPathChanged(satisfied: false)

        let events = await connection.eventLog.events
        #expect(events.contains { $0.kind == .networkUnavailable })
        #expect(events.last?.severity == .warning)
    }

    @Test func regainingTheNetworkIsRecorded() async {
        let connection = connection()
        await connection.networkPathChanged(satisfied: false)

        await connection.networkPathChanged(satisfied: true)

        let events = await connection.eventLog.events
        #expect(events.contains { $0.kind == .networkRestored })
    }

    @Test func regainingTheNetworkRetriesImmediatelyInsteadOfWaitingOutTheBackoff() async throws {
        let connection = connection()
        await connection.setAutoReconnect(true)
        await connection.connect()
        let before = await connectingCount(connection)

        await connection.networkPathChanged(satisfied: true)
        try await Task.sleep(for: .milliseconds(600))

        // The scheduled retry is 30 seconds away, so any new attempt came from the network.
        #expect(await connectingCount(connection) > before)
    }

    @Test func regainingTheNetworkDoesNothingAfterADeliberateDisconnect() async throws {
        let connection = connection()
        await connection.setAutoReconnect(true)
        await connection.connect()
        await connection.disconnect()
        let before = await connectingCount(connection)

        await connection.networkPathChanged(satisfied: true)
        try await Task.sleep(for: .milliseconds(400))

        #expect(await connectingCount(connection) == before)
        #expect(await connection.state == .disconnected)
    }

    @Test func repeatedRestoresDoNotStackAttempts() async throws {
        let connection = connection()
        await connection.setAutoReconnect(true)
        await connection.connect()
        let before = await connectingCount(connection)

        // Wi-Fi flapping can emit several satisfied paths in a row.
        for _ in 0..<5 { await connection.networkPathChanged(satisfied: true) }
        try await Task.sleep(for: .milliseconds(800))

        // At most one retry in flight, not five piled up.
        #expect(await connectingCount(connection) <= before + 2)
    }
}

@Suite struct NetworkMonitorTests {
    @Test func monitorReportsAPathShortlyAfterStarting() async throws {
        let monitor = NetworkMonitor()
        let received = SendableBox<Bool?>(nil)

        monitor.start { satisfied in received.value = satisfied }
        defer { monitor.stop() }

        for _ in 0..<40 where received.value == nil {
            try await Task.sleep(for: .milliseconds(50))
        }

        // Either answer is fine; what matters is that a path is reported at all.
        #expect(received.value != nil)
    }
}

/// Small helper so a callback can hand a value back to a test.
final class SendableBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
