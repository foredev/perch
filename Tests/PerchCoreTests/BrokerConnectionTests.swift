import Foundation
import Testing
@testable import PerchCore

/// These need no broker: they point at a port nothing listens on and assert Perch reports
/// the real failure and schedules a retry instead of throwing or hanging.
@Suite struct BrokerConnectionFailureTests {
    /// Port 1 is privileged and unused, so connections are refused immediately.
    private func deadProfile() -> BrokerProfile {
        BrokerProfile(name: "dead", transport: .tcp, host: "127.0.0.1", port: 1, keepAlive: 5, connectTimeout: 0.3)
    }

    private func connection(_ profile: BrokerProfile) -> BrokerConnection {
        BrokerConnection(
            profile: profile,
            secrets: InMemorySecretStore(),
            // Tiny delays so the reconnect path is exercised without slow tests.
            backoff: BackoffPolicy(base: 0.05, factor: 2, cap: 0.2, jitterFraction: 0)
        )
    }

    @Test func connectingToADeadPortFailsWithoutThrowing() async {
        let connection = connection(deadProfile())

        await connection.connect()

        let state = await connection.state
        guard case let .failed(reason) = state else {
            Issue.record("expected .failed, got \(state)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test func failureIsRecordedInTheEventLogWithItsRealReason() async {
        let connection = connection(deadProfile())

        await connection.connect()

        let events = await connection.eventLog.events
        let failure = events.first { $0.severity == .error }
        #expect(failure != nil)
        // Not a generic message: it should mention refusal or the connection itself.
        #expect(failure?.message.count ?? 0 > "Connection failed: ".count)
    }

    @Test func failureSchedulesAReconnect() async throws {
        let connection = connection(deadProfile())
        await connection.setAutoReconnect(true)

        await connection.connect()
        // Long enough for the 0.05s backoff to elapse and a second attempt to be logged.
        try await Task.sleep(for: .milliseconds(400))

        let events = await connection.eventLog.events
        let scheduled = events.filter { if case .reconnectScheduled = $0.kind { true } else { false } }
        #expect(!scheduled.isEmpty)
        let attempts = events.filter { $0.kind == .connecting }
        #expect(attempts.count >= 2)
    }

    @Test func disconnectStopsFurtherReconnectAttempts() async throws {
        let connection = connection(deadProfile())
        await connection.setAutoReconnect(true)
        await connection.connect()
        try await Task.sleep(for: .milliseconds(150))

        await connection.disconnect()
        let attemptsAfterDisconnect = await connection.eventLog.events.filter { $0.kind == .connecting }.count
        try await Task.sleep(for: .milliseconds(400))

        let attemptsLater = await connection.eventLog.events.filter { $0.kind == .connecting }.count
        #expect(attemptsLater == attemptsAfterDisconnect)
        let state = await connection.state
        #expect(state == .disconnected)
    }

    @Test func autoReconnectIsOffByDefaultSoAFailureStaysPut() async throws {
        let connection = connection(deadProfile())

        await connection.connect()
        try await Task.sleep(for: .milliseconds(300))

        let attempts = await connection.eventLog.events.filter { $0.kind == .connecting }.count
        #expect(attempts == 1)
    }

    @Test func stateStreamReportsConnectingThenFailed() async throws {
        let connection = connection(deadProfile())
        let states = await connection.states()

        await connection.connect()

        var seen: [ConnectionState] = []
        for await state in states {
            seen.append(state)
            if case .failed = state { break }
        }
        #expect(seen.contains(.connecting))
        #expect(seen.last?.isConnected == false)
    }

    @Test func clearingRetainedWhileDisconnectedThrows() async {
        let connection = connection(deadProfile())

        await #expect(throws: BrokerConnectionError.notConnected) {
            try await connection.clearRetained(topic: "a/b")
        }
    }

    @Test func publishingWhileDisconnectedThrows() async {
        let connection = connection(deadProfile())

        await #expect(throws: BrokerConnectionError.notConnected) {
            try await connection.publish(SavedPublish(name: "x", topic: "a/b", payload: Data("hi".utf8)))
        }
    }
}
