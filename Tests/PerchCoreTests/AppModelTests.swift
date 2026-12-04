import Foundation
import Testing
@testable import PerchCore

/// The real NWPathMonitor would fire during tests and trigger reconnects of its own.
private struct StubNetworkMonitor: NetworkPathMonitoring {
    func start(onChange: @escaping @Sendable (Bool) -> Void) {}
    func stop() {}
}

@Suite @MainActor final class AppModelTests {
    let directory: URL
    let secrets = InMemorySecretStore()
    let model: AppModel

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            backoff: BackoffPolicy(base: 0.1, factor: 2, cap: 0.3, jitterFraction: 0),
            networkMonitor: StubNetworkMonitor()
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func startsEmptyOnFirstLaunch() {
        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
    }

    @Test func addingAProfilePersistsItAndSelectsIt() throws {
        let profile = BrokerProfile(name: "local", host: "localhost")

        try model.save(profile, password: nil)

        #expect(model.profiles.map(\.id) == [profile.id])
        #expect(model.selectedProfileID == profile.id)
        // A second model over the same directory must see it.
        let reloaded = AppModel(profileStore: ProfileStore(directory: directory), secrets: secrets)
        #expect(reloaded.profiles.map(\.name) == ["local"])
    }

    @Test func loadingSelectsTheFirstProfileSoTheUIIsNeverEmptyHanded() throws {
        let first = BrokerProfile(name: "first", host: "a")
        try model.save(first, password: nil)
        try model.save(BrokerProfile(name: "second", host: "b"), password: nil)

        let reloaded = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: StubNetworkMonitor()
        )

        #expect(reloaded.selectedProfileID == first.id)
    }

    @Test func reloadDoesNotStealAnExistingSelection() throws {
        let first = BrokerProfile(name: "first", host: "a")
        let second = BrokerProfile(name: "second", host: "b")
        try model.save(first, password: nil)
        try model.save(second, password: nil)
        model.selectedProfileID = second.id

        model.reload()

        #expect(model.selectedProfileID == second.id)
    }

    @Test func toggleConnectsWhenDisconnectedAndDisconnectsWhenConnected() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)

        await model.toggleConnection(profile.id)

        #expect(model.connectionCount == 1)
    }

    @Test func toggleStopsABrokerThatKeepsRetrying() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.toggleConnection(profile.id)
        #expect(model.state(for: profile.id).connectAction == .stopConnecting)

        // Pressing the button again used to restart the attempt, so the broker could
        // never be stopped to fix its details.
        await model.toggleConnection(profile.id)

        #expect(model.state(for: profile.id) == .disconnected)
        try await Task.sleep(for: .milliseconds(500))
        let attempts = model.events(for: profile.id).filter { $0.kind == .connecting }.count
        #expect(attempts == 1, "kept retrying after being stopped: \(attempts) attempts")
        #expect(model.state(for: profile.id) == .disconnected)
    }

    @Test func savingAPasswordPutsItInTheSecretStoreNotTheProfile() throws {
        let profile = BrokerProfile(name: "auth", host: "localhost", username: "admin")

        try model.save(profile, password: "hunter2")

        let stored = try secrets.secret(for: SecretKey(profileID: profile.id, kind: .password))
        #expect(stored == "hunter2")
        let text = try String(contentsOf: ProfileStore(directory: directory).fileURL, encoding: .utf8)
        #expect(!text.contains("hunter2"))
    }

    @Test func editingAProfileReplacesItInPlace() throws {
        var profile = BrokerProfile(name: "before", host: "localhost")
        try model.save(profile, password: nil)

        profile.name = "after"
        profile.port = 8883
        try model.save(profile, password: nil)

        #expect(model.profiles.count == 1)
        #expect(model.profiles.first?.name == "after")
        #expect(model.profiles.first?.port == 8883)
    }

    @Test func selectionSurvivesARename() throws {
        var profile = BrokerProfile(name: "before", host: "localhost")
        try model.save(profile, password: nil)

        profile.name = "renamed"
        try model.save(profile, password: nil)

        #expect(model.selectedProfileID == profile.id)
    }

    @Test func deletingAProfileRemovesItsSecrets() throws {
        let profile = BrokerProfile(name: "doomed", host: "localhost", username: "admin")
        try model.save(profile, password: "hunter2")

        try model.delete(profile.id)

        #expect(model.profiles.isEmpty)
        #expect(model.selectedProfileID == nil)
        // No orphaned Keychain items for a profile that no longer exists.
        #expect(try secrets.secret(for: SecretKey(profileID: profile.id, kind: .password)) == nil)
    }

    @Test func deletingOneProfileSelectsAnother() throws {
        let first = BrokerProfile(name: "first", host: "a")
        let second = BrokerProfile(name: "second", host: "b")
        try model.save(first, password: nil)
        try model.save(second, password: nil)

        try model.delete(second.id)

        #expect(model.selectedProfileID == first.id)
    }

    @Test func aFailingConnectionKeepsRetryingByItself() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)

        await model.connect(profile.id)
        try await Task.sleep(for: .milliseconds(800))

        // App connections retry on their own; the user should not have to click again.
        let attempts = model.events(for: profile.id).filter { $0.kind == .connecting }.count
        #expect(attempts >= 2)
    }

    @Test func stateAndEventsAreVisibleAsSoonAsConnectReturns() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)

        await model.connect(profile.id)

        // No polling: the events emitted during connect() must already be in the model.
        // Subscribing to the actor's stream in a detached Task raced with connect, so the
        // connecting/connected/failed events were emitted before anyone was listening and
        // the UI showed an idle broker that was in fact connected.
        let events = model.events(for: profile.id)
        #expect(!events.isEmpty, "no events after connect returned")
        #expect(events.contains { $0.kind == .connecting })
        #expect(model.state(for: profile.id) != .disconnected)
    }

    @Test func stateAndEventsSurviveASecondConnect() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)
        let first = model.events(for: profile.id).count

        await model.connect(profile.id)

        // Reconnecting must add events, not duplicate the log or reset it.
        #expect(model.events(for: profile.id).count > first)
    }

    @Test func disconnectingIsReflectedImmediately() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)

        await model.disconnect(profile.id)

        #expect(model.state(for: profile.id) == .disconnected)
    }

    @Test func connectingCreatesExactlyOneConnectionPerProfile() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)

        await model.connect(profile.id)
        await model.connect(profile.id)

        #expect(model.connectionCount == 1)
    }

    @Test func ingestedMessagesReachTheModelWithoutABroker() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)

        // Write straight into the connection's store, as the publish listener does.
        let store = try #require(model.store(for: profile.id))
        for index in 0..<500 {
            store.ingest(topic: "a/\(index % 5)", payload: Data([1, 2, 3]), qos: QoS.atMostOnce, retained: false)
        }

        // The coalescer carries it to the model within a frame or two.
        var seen = 0
        for _ in 0..<60 {
            seen = model.statistics(for: profile.id)?.messageCount ?? 0
            if seen == 500 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(seen == 500)
        #expect(model.statistics(for: profile.id)?.topicCount == 5)
        #expect((model.messagesPerSecond(for: profile.id) ?? 0) > 0)
    }

    @Test func pausingStopsUpdatesButNotIngest() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)
        let store = try #require(model.store(for: profile.id))

        model.togglePause(profile.id)
        #expect(model.isPaused(profile.id))
        for _ in 0..<100 {
            store.ingest(topic: "a", payload: Data([1]), qos: QoS.atMostOnce, retained: false)
        }
        try await Task.sleep(for: .milliseconds(200))

        // The figures the UI shows are frozen, while the ring keeps filling.
        #expect(model.statistics(for: profile.id)?.messageCount == 0)
        #expect(store.statistics.messageCount == 100)

        model.togglePause(profile.id)
        var seen = 0
        for _ in 0..<40 {
            seen = model.statistics(for: profile.id)?.messageCount ?? 0
            if seen == 100 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(seen == 100)
    }

    @Test func pausingAProfileWithNoConnectionIsHarmless() throws {
        let profile = BrokerProfile(name: "idle", host: "localhost")
        try model.save(profile, password: nil)

        model.togglePause(profile.id)

        #expect(model.isPaused(profile.id) == false)
    }

    @Test func clearingHistoryEmptiesTheStoreButKeepsTheConnection() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)
        let store = try #require(model.store(for: profile.id))
        for _ in 0..<50 {
            store.ingest(topic: "a/b", payload: Data([1]), qos: QoS.atMostOnce, retained: false)
        }

        model.clearHistory(profile.id)

        #expect(store.statistics.messageCount == 0)
        #expect(store.statistics.totalIngested == 0)
        #expect(store.tree.nodeCount == 0)
        #expect(model.statistics(for: profile.id)?.messageCount == 0)
        // Clearing history is not disconnecting.
        #expect(model.connectionCount == 1)
    }

    @Test func savingAMessageStoresItOnTheProfileAndPersists() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        let message = SavedPublish(name: "reboot", topic: "fore/cmd/unit-7", payload: Data("{}".utf8), qos: .atLeastOnce)

        try model.saveMessage(message, on: profile.id)

        #expect(model.savedPublishes(for: profile.id).map(\.name) == ["reboot"])
        // Saved messages live in profiles.json, so a new model sees them.
        let reloaded = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: StubNetworkMonitor()
        )
        #expect(reloaded.savedPublishes(for: profile.id).first?.topic == "fore/cmd/unit-7")
    }

    @Test func updatingASavedMessageKeepsItsIdentity() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        var message = SavedPublish(name: "reboot", topic: "a", payload: Data())
        try model.saveMessage(message, on: profile.id)

        message.topic = "b"
        message.qos = .exactlyOnce
        try model.saveMessage(message, on: profile.id)

        #expect(model.savedPublishes(for: profile.id).count == 1)
        #expect(model.savedPublishes(for: profile.id).first?.topic == "b")
        #expect(model.savedPublishes(for: profile.id).first?.qos == .exactlyOnce)
    }

    @Test func deletingASavedMessageRemovesIt() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        let message = SavedPublish(name: "reboot", topic: "a", payload: Data())
        try model.saveMessage(message, on: profile.id)

        try model.deleteMessage(message.id, on: profile.id)

        #expect(model.savedPublishes(for: profile.id).isEmpty)
    }

    @Test func savedMessagesAreScopedToTheirProfile() throws {
        let first = BrokerProfile(name: "first", host: "a")
        let second = BrokerProfile(name: "second", host: "b")
        try model.save(first, password: nil)
        try model.save(second, password: nil)

        try model.saveMessage(SavedPublish(name: "only here", topic: "x", payload: Data()), on: first.id)

        #expect(model.savedPublishes(for: first.id).count == 1)
        #expect(model.savedPublishes(for: second.id).isEmpty)
    }

    @Test func aBinaryPayloadAndItsPropertiesRoundTripThroughDisk() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        var message = SavedPublish(name: "blob", topic: "bin", payload: Data([0x00, 0xFF, 0x10]))
        message.properties.userProperties = [UserProperty(name: "trace", value: "abc")]
        message.properties.contentType = "application/octet-stream"

        try model.saveMessage(message, on: profile.id)
        let reloaded = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: StubNetworkMonitor()
        )

        let restored = reloaded.savedPublishes(for: profile.id).first
        #expect(restored?.payload == Data([0x00, 0xFF, 0x10]))
        #expect(restored?.properties.userProperties.first?.name == "trace")
        #expect(restored?.properties.contentType == "application/octet-stream")
    }

    @Test func addingASubscriptionPersistsItOnTheProfile() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)

        try model.addSubscription(filter: "fore/tele/#", qos: .atLeastOnce, on: profile.id)

        let saved = model.profiles.first?.subscriptions
        #expect(saved?.map(\.filter) == ["fore/tele/#"])
        #expect(saved?.first?.qos == .atLeastOnce)
        // Subscriptions live in profiles.json, so a new model sees them.
        let reloaded = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: StubNetworkMonitor()
        )
        #expect(reloaded.profiles.first?.subscriptions.map(\.filter) == ["fore/tele/#"])
    }

    @Test func anInvalidFilterIsRejectedWithItsReason() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)

        // '#' must be the last level; the broker would drop the connection over it.
        #expect(throws: SubscriptionError.misplacedMultiLevelWildcard) {
            try model.addSubscription(filter: "fore/#/status", qos: .atMostOnce, on: profile.id)
        }
        #expect(throws: SubscriptionError.emptyFilter) {
            try model.addSubscription(filter: "  ", qos: .atMostOnce, on: profile.id)
        }
        #expect(model.profiles.first?.subscriptions.isEmpty == true)
    }

    @Test func whitespaceAroundAFilterIsTrimmed() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)

        // Pasted filters arrive with stray spaces and newlines.
        try model.addSubscription(filter: "  fore/tele/#\n", qos: .atMostOnce, on: profile.id)

        #expect(model.profiles.first?.subscriptions.first?.filter == "fore/tele/#")
    }

    @Test func addingTheSameFilterTwiceUpdatesRatherThanDuplicates() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "fore/#", qos: .atMostOnce, on: profile.id)

        try model.addSubscription(filter: "fore/#", qos: .exactlyOnce, on: profile.id)

        // Two identical filters would mean the broker sending everything twice.
        #expect(model.profiles.first?.subscriptions.count == 1)
        #expect(model.profiles.first?.subscriptions.first?.qos == .exactlyOnce)
    }

    @Test func deletingASubscriptionRemovesIt() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "fore/#", qos: .atMostOnce, on: profile.id)
        let subscription = try #require(model.profiles.first?.subscriptions.first)

        try model.deleteSubscription(subscription.id, on: profile.id)

        #expect(model.profiles.first?.subscriptions.isEmpty == true)
    }

    @Test func mutingASubscriptionKeepsItButMarksIt() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "$SYS/#", qos: .atMostOnce, on: profile.id)
        let subscription = try #require(model.profiles.first?.subscriptions.first)

        try model.setSubscriptionMuted(true, id: subscription.id, on: profile.id)

        #expect(model.profiles.first?.subscriptions.first?.isMuted == true)
        #expect(model.profiles.first?.subscriptions.count == 1)
    }

    @Test func pausingASubscriptionKeepsItButStopsAskingTheBroker() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)
        try model.addSubscription(filter: "alerts/#", qos: .atMostOnce, on: profile.id)
        let sensors = try #require(model.profiles.first?.subscriptions.first)

        try model.setSubscriptionPaused(true, id: sensors.id, on: profile.id)

        #expect(model.profiles.first?.subscriptions.count == 2)
        #expect(model.profiles.first?.subscriptions.first?.isPaused == true)
        #expect(model.subscriptionsToApply(for: profile.id).map(\.filter) == ["alerts/#"])

        try model.setSubscriptionPaused(false, id: sensors.id, on: profile.id)

        #expect(model.subscriptionsToApply(for: profile.id).map(\.filter) == ["sensors/#", "alerts/#"])
    }

    @Test func subscribingAgainToAPausedFilterResumesIt() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)
        let subscription = try #require(model.profiles.first?.subscriptions.first)
        try model.setSubscriptionPaused(true, id: subscription.id, on: profile.id)

        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)

        #expect(model.profiles.first?.subscriptions.count == 1)
        #expect(model.profiles.first?.subscriptions.first?.isPaused == false)
    }

    @Test func editingASubscriptionChangesItsFilterAndQoS() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)
        var subscription = try #require(model.profiles.first?.subscriptions.first)

        subscription.filter = "  sensors/+/temp "
        subscription.qos = .atLeastOnce
        try model.updateSubscription(subscription, on: profile.id)

        let saved = try #require(model.profiles.first?.subscriptions.first)
        #expect(saved.id == subscription.id)
        #expect(saved.filter == "sensors/+/temp")
        #expect(saved.qos == .atLeastOnce)
        #expect(model.profiles.first?.subscriptions.count == 1)
    }

    @Test func editingASubscriptionIntoAnotherOnesFilterIsRefused() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)
        try model.addSubscription(filter: "alerts/#", qos: .atMostOnce, on: profile.id)
        var alerts = try #require(model.profiles.first?.subscriptions.last)

        alerts.filter = "sensors/#"

        #expect(throws: SubscriptionError.duplicateFilter) {
            try model.updateSubscription(alerts, on: profile.id)
        }
        #expect(model.profiles.first?.subscriptions.map(\.filter) == ["sensors/#", "alerts/#"])
    }

    @Test func editingAPausedSubscriptionKeepsItPaused() throws {
        let profile = BrokerProfile(name: "broker", host: "localhost")
        try model.save(profile, password: nil)
        try model.addSubscription(filter: "sensors/#", qos: .atMostOnce, on: profile.id)
        let original = try #require(model.profiles.first?.subscriptions.first)
        try model.setSubscriptionPaused(true, id: original.id, on: profile.id)
        var paused = try #require(model.profiles.first?.subscriptions.first)

        paused.filter = "sensors/kitchen/#"
        try model.updateSubscription(paused, on: profile.id)

        #expect(model.profiles.first?.subscriptions.first?.isPaused == true)
        #expect(model.subscriptionsToApply(for: profile.id).isEmpty)
    }

    @Test func subscriptionsSavedBeforePausingExistedStillLoad() throws {
        let json = Data("""
        { "filter" : "sensors/#", "id" : "5C2E0C48-1C4D-4E5C-9E0B-4F2C7A1B3D22", "isMuted" : true, "qos" : 1 }
        """.utf8)

        let subscription = try JSONDecoder().decode(Subscription.self, from: json)

        #expect(subscription.filter == "sensors/#")
        #expect(subscription.isMuted)
        #expect(!subscription.isPaused)
        #expect(subscription.isActive)
    }

    @Test func pausedSubscriptionsSurviveARoundTrip() throws {
        let original = Subscription(filter: "sensors/#", qos: .atLeastOnce, isPaused: true)

        let decoded = try JSONDecoder().decode(Subscription.self, from: JSONEncoder().encode(original))

        #expect(decoded == original)
    }

    @Test func subscriptionsAreScopedToTheirProfile() throws {
        let first = BrokerProfile(name: "first", host: "a")
        let second = BrokerProfile(name: "second", host: "b")
        try model.save(first, password: nil)
        try model.save(second, password: nil)

        try model.addSubscription(filter: "only/here/#", qos: .atMostOnce, on: first.id)

        #expect(model.profiles.first { $0.id == first.id }?.subscriptions.count == 1)
        #expect(model.profiles.first { $0.id == second.id }?.subscriptions.isEmpty == true)
    }

    @Test func statisticsAreNilForAProfileThatHasNeverConnected() throws {
        let profile = BrokerProfile(name: "idle", host: "localhost")
        try model.save(profile, password: nil)

        #expect(model.statistics(for: profile.id) == nil)
        #expect(model.store(for: profile.id) == nil)
    }

    @Test func deletingAProfileStopsItsCoalescer() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)

        try model.delete(profile.id)
        try await Task.sleep(for: .milliseconds(200))

        #expect(model.statistics(for: profile.id) == nil)
    }

    @Test func stateForAnUnconnectedProfileIsDisconnected() throws {
        let profile = BrokerProfile(name: "idle", host: "localhost")
        try model.save(profile, password: nil)

        #expect(model.state(for: profile.id) == .disconnected)
    }

    @Test func aFailedConnectionSurfacesItsStateAndEvents() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)

        await model.connect(profile.id)

        // The UI reads state and events from the model, so they must arrive there.
        // Auto-reconnect is on for app connections, so the state passes through .failed
        // into .reconnecting; asserting on .failed alone would be a race.
        var settled = false
        for _ in 0..<40 {
            switch model.state(for: profile.id) {
            case .failed, .reconnecting: settled = true
            default: break
            }
            if settled { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(settled)
        #expect(model.state(for: profile.id).isConnected == false)

        let failure = model.events(for: profile.id).first { $0.severity == .error }
        #expect(failure != nil)
        // The reason must reach the UI, not just a generic label.
        #expect(failure?.message.count ?? 0 > "Connection failed: ".count)
    }

    @Test func deletingAConnectedProfileTearsItsConnectionDown() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)

        try model.delete(profile.id)
        try await Task.sleep(for: .milliseconds(300))

        #expect(model.connectionCount == 0)
    }
}
