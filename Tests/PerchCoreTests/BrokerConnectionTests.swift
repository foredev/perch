import Foundation
import Testing
@testable import PerchCore

/// These need no broker: they point at a port nothing listens on and assert Perch reports
/// the real failure and schedules a retry instead of throwing or hanging.
/// Counts Keychain reads, because each one can cost the user a password prompt.
final class CountingSecrets: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }

    func setSecret(_ value: String?, for key: SecretKey) throws {}

    func secret(for key: SecretKey) throws -> String? {
        lock.withLock { reads += 1 }
        return "hunter2"
    }
}

@Suite struct KeychainReadTests {
    private func profile() -> BrokerProfile {
        BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, username: "robert", connectTimeout: 0.2)
    }

    @Test func thePasswordIsReadOncePerConnectionNotOncePerAttempt() async throws {
        let secrets = CountingSecrets()
        let connection = BrokerConnection(
            profile: profile(),
            secrets: secrets,
            backoff: BackoffPolicy(base: 0.05, factor: 1, cap: 0.05, jitterFraction: 0)
        )
        await connection.setAutoReconnect(true)

        await connection.connect()
        try await Task.sleep(for: .milliseconds(500))
        await connection.disconnect()

        // Several attempts happened; each Keychain read can cost a password prompt on an
        // ad-hoc signed build, so a flapping broker must not mean a prompt per retry.
        let attempts = await connection.eventLog.events.filter { $0.kind == .connecting }.count
        #expect(attempts >= 2, "expected retries, saw \(attempts)")
        #expect(secrets.readCount == 1, "read the Keychain \(secrets.readCount) times for \(attempts) attempts")
    }

    @Test func changingTheProfileForgetsTheCachedPassword() async throws {
        let secrets = CountingSecrets()
        var profile = profile()
        let connection = BrokerConnection(profile: profile, secrets: secrets)

        await connection.connect()
        profile.username = "someone-else"
        await connection.update(profile: profile)
        await connection.connect()

        // A different account needs a fresh look; caching across an edit would send the
        // old password.
        #expect(secrets.readCount == 2)
    }

    @Test func savingANewPasswordForgetsTheCachedOne() async throws {
        let secrets = CountingSecrets()
        let profile = profile()
        let connection = BrokerConnection(profile: profile, secrets: secrets)

        await connection.connect()
        // Same username, corrected password: the usual fix for a broker stuck retrying.
        await connection.update(profile: profile, passwordChanged: true)
        await connection.connect()

        #expect(secrets.readCount == 2)
    }

    @Test func connectActionStopsAnAttemptInsteadOfRestartingIt() {
        #expect(ConnectionState.disconnected.connectAction == .connect)
        #expect(ConnectionState.failed(reason: "refused").connectAction == .connect)
        #expect(ConnectionState.connected(sessionPresent: false).connectAction == .disconnect)
        #expect(ConnectionState.connecting.connectAction == .stopConnecting)
        #expect(ConnectionState.reconnecting(attempt: 3, delay: 4).connectAction == .stopConnecting)
    }

    @Test func aProfileWithoutAUsernameNeverReadsTheKeychain() async throws {
        let secrets = CountingSecrets()
        let anonymous = BrokerProfile(name: "anon", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        let connection = BrokerConnection(profile: anonymous, secrets: secrets)

        await connection.connect()

        #expect(secrets.readCount == 0)
    }
}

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

    @Test func disconnectingDuringAConnectAttemptIsNotAFailure() async throws {
        // Tearing the client down makes the in-flight connect throw "I/O on closed
        // channel". That is the disconnect working, not the connection failing, and
        // showing it as failed contradicts what the user just asked for.
        let connection = connection(BrokerProfile(
            name: "slow",
            host: "127.0.0.1",
            port: 1,
            connectTimeout: 5
        ))

        let connecting = Task { await connection.connect() }
        try await Task.sleep(for: .milliseconds(60))
        await connection.disconnect()
        _ = await connecting.value

        let state = await connection.state
        #expect(state == .disconnected, "ended as \(state)")
        let failures = await connection.eventLog.events.filter { $0.severity == .error }
        #expect(failures.isEmpty, "recorded \(failures.map(\.message))")
    }

    @Test func overlappingConnectsShutDownEveryClientTheyCreate() async throws {
        // What happens on wake: a connect is in flight when the network path changes and
        // triggers a reconnect. mqtt-nio traps in deinit if a client is deallocated
        // without shutdown, so every client created here must be shut down — otherwise
        // the app dies later, when the channel that still holds it finally closes.
        let connection = connection(BrokerProfile(
            name: "waking",
            host: "127.0.0.1",
            port: 1,
            connectTimeout: 1
        ))
        await connection.setAutoReconnect(true)

        async let first: Void = connection.connect()
        try await Task.sleep(for: .milliseconds(40))
        await connection.networkPathChanged(satisfied: true)
        async let second: Void = connection.connect()
        _ = await (first, second)

        await connection.disconnect()
        try await Task.sleep(for: .milliseconds(600))

        let created = await connection.clientsCreated
        let shutDown = await connection.clientsShutDown
        #expect(created > 0)
        #expect(created == shutDown, "created \(created) clients but shut down \(shutDown)")
    }

    @Test func aSleepWakeCycleLeavesNoClientBehind() async throws {
        // The reported crash: laptop asleep, opened, app dies within seconds. On wake the
        // path monitor reports the network back and reconnects while the previous attempt
        // is still unwinding.
        let connection = connection(BrokerProfile(
            name: "sleeper",
            host: "127.0.0.1",
            port: 1,
            connectTimeout: 1
        ))
        await connection.setAutoReconnect(true)
        await connection.connect()

        // Going to sleep, then waking.
        await connection.networkPathChanged(satisfied: false)
        try await Task.sleep(for: .milliseconds(30))
        await connection.networkPathChanged(satisfied: true)
        try await Task.sleep(for: .milliseconds(400))

        await connection.disconnect()
        try await Task.sleep(for: .milliseconds(400))

        let created = await connection.clientsCreated
        let shutDown = await connection.clientsShutDown
        #expect(created > 1, "expected a reconnect attempt, saw \(created) clients")
        #expect(created == shutDown, "created \(created) clients but shut down \(shutDown)")
    }

    @Test func repeatedWakeUpsDoNotAccumulateClients() async throws {
        let connection = connection(BrokerProfile(
            name: "flapping",
            host: "127.0.0.1",
            port: 1,
            connectTimeout: 0.4
        ))
        await connection.setAutoReconnect(true)
        await connection.connect()

        for _ in 0..<5 {
            await connection.networkPathChanged(satisfied: false)
            await connection.networkPathChanged(satisfied: true)
            try await Task.sleep(for: .milliseconds(60))
        }

        await connection.disconnect()
        try await Task.sleep(for: .milliseconds(600))

        let created = await connection.clientsCreated
        let shutDown = await connection.clientsShutDown
        #expect(created == shutDown, "created \(created) clients but shut down \(shutDown)")
    }

    @Test func publishingWhileDisconnectedThrows() async {
        let connection = connection(deadProfile())

        await #expect(throws: BrokerConnectionError.notConnected) {
            try await connection.publish(SavedPublish(name: "x", topic: "a/b", payload: Data("hi".utf8)))
        }
    }
}
