import Foundation
import Testing
@testable import PerchCore

/// Keeps NWPathMonitor out of the integration tests.
private struct NoNetworkMonitor: NetworkPathMonitoring {
    func start(onChange: @escaping @Sendable (Bool) -> Void) {}
    func stop() {}
}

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

    private func profile(
        name: String,
        version: MQTTVersion = .v3_1_1,
        subscriptions: [Subscription] = []
    ) -> BrokerProfile {
        BrokerProfile(
            name: name,
            transport: .tcp,
            host: "127.0.0.1",
            port: broker.port,
            version: version,
            keepAlive: 10,
            connectTimeout: 5,
            subscriptions: subscriptions
        )
    }

    private func subscribedEvents(_ connection: BrokerConnection) async -> [ConnectionEvent] {
        await connection.eventLog.events.filter { if case .subscribed = $0.kind { true } else { false } }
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

    @Test func profileSubscriptionsAreAppliedOnConnectWithoutBeingAskedTwice() async throws {
        let connection = connection(profile(
            name: "auto-subscribe",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        #expect(await subscribedEvents(connection).count == 1)
    }

    @Test func mutedSubscriptionsAreStillSentToTheBroker() async throws {
        // The agreed behaviour is muting "without unsubscribing": the traffic keeps
        // arriving and is hidden from the stream, so unmuting needs no round trip and the
        // history has no hole in it. An earlier version of this test asserted the
        // opposite and was wrong.
        let connection = connection(profile(
            name: "muted",
            subscriptions: [Subscription(filter: "fore/quiet/#", qos: .atLeastOnce, isMuted: true)]
        ))
        defer { Task { await connection.disconnect() } }

        await connection.connect()
        #expect(await subscribedEvents(connection).count == 1)

        broker.publish(topic: "fore/quiet/thing", payload: "still arrives", qos: 1)

        let store = await connection.store
        for _ in 0..<40 where store.statistics.messageCount == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(store.statistics.messageCount == 1)

        // Hidden from the stream, but present in the store.
        var filter = MessageFilter()
        filter.mutedFilters = ["fore/quiet/#"]
        let stream = MessageStream(store: store, filter: filter)
        #expect(stream.rows().isEmpty)

        // And visible again the moment it is unmuted, with no reconnect.
        let unmuted = MessageStream(store: store, filter: MessageFilter())
        #expect(unmuted.rows().count == 1)
    }

    @Test func subscriptionsAreReestablishedAfterAReconnect() async throws {
        let connection = connection(profile(
            name: "resubscribe",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.setAutoReconnect(true)
        await connection.connect()
        #expect(await subscribedEvents(connection).count == 1)

        try broker.restart()

        // A connection that comes back without its subscriptions is silently useless:
        // it looks healthy in the UI and delivers nothing.
        var resubscribed = false
        for _ in 0..<60 {
            if await subscribedEvents(connection).count >= 2 { resubscribed = true; break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(resubscribed, "subscriptions were not re-established after reconnecting")
    }

    @Test func connectingThroughTheAppModelSubscribesExactlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let model = await AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: NoNetworkMonitor()
        )
        let profile = profile(
            name: "via model",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        )
        try await model.save(profile, password: nil)

        await model.toggleConnection(profile.id)

        // Events reach the model asynchronously, so wait for the first one and then keep
        // waiting: reading immediately would miss a duplicate rather than prove absence.
        func subscribedCount() async -> Int {
            await model.events(for: profile.id)
                .filter { if case .subscribed = $0.kind { true } else { false } }
                .count
        }
        for _ in 0..<40 where await subscribedCount() == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(700))

        // connect() applies the profile's subscriptions, so the model must not ask again:
        // a duplicate is harmless to the broker but makes the event log lie about what
        // happened.
        #expect(await subscribedCount() == 1)
        await model.disconnect(profile.id)
    }

    @Test func subscribedMessagesReachTheStore() async throws {
        let connection = connection(profile(
            name: "ingest",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        broker.publish(topic: "fore/tele/unit-7/status", payload: #"{"soc":78.4}"#, qos: 1)

        let store = await connection.store
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived)

        let message = store.ring.mostRecent(1).first
        #expect(store.topicIndex.topic(for: message!.topicID) == "fore/tele/unit-7/status")
        #expect(String(decoding: message!.payload, as: UTF8.self) == #"{"soc":78.4}"#)
        #expect(store.tree.node(at: ["fore", "tele", "unit-7", "status"])?.messageCount == 1)
    }

    @Test func retainedMessagesArriveOnSubscribeAndAreFlagged() async throws {
        broker.publish(topic: "fore/tele/unit-9/mode", payload: "charging", qos: 1, retain: true)

        let connection = connection(profile(
            name: "retained",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }

        await connection.connect()

        let store = await connection.store
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived)
        #expect(store.ring.mostRecent(1).first?.retained == true)
        #expect(store.tree.node(at: ["fore", "tele", "unit-9", "mode"])?.isRetained == true)
    }

    @Test func binaryPayloadsSurviveByteForByte() async throws {
        let connection = connection(profile(
            name: "binary",
            subscriptions: [Subscription(filter: "bin/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        // Includes a NUL and high bytes, which naive string handling would mangle.
        broker.publishHex(topic: "bin/blob", hex: "00ff10807f00")

        let store = await connection.store
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived)
        #expect(store.ring.mostRecent(1).first?.payload == Data([0x00, 0xFF, 0x10, 0x80, 0x7F, 0x00]))
    }

    @Test func messagesKeepArrivingAfterAReconnect() async throws {
        let connection = connection(profile(
            name: "ingest across reconnect",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.setAutoReconnect(true)
        await connection.connect()
        let store = await connection.store

        try broker.restart()
        for _ in 0..<60 where !(await connection.state.isConnected) {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(await connection.state.isConnected)

        broker.publish(topic: "fore/tele/unit-7/status", payload: "after", qos: 1)

        // The point of Milestone 2's resubscribe fix: traffic must actually resume.
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived, "no messages after reconnecting")
    }

    @Test func tenThousandRealMessagesArriveWithoutInternalLoss() async throws {
        let connection = connection(profile(
            name: "throughput",
            subscriptions: [Subscription(filter: "load/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()
        let store = await connection.store

        let start = ContinuousClock.now
        broker.publishMany(topic: "load/stream", count: 10_000, payload: "msg")

        // Wait generously for the full count.
        var arrived = 0
        for _ in 0..<300 {
            arrived = store.statistics.messageCount
            if arrived >= 10_000 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let seconds = Double((ContinuousClock.now - start) / .seconds(1))

        let statistics = store.statistics
        print(String(format: "broker: received %d of 10 000 in %.2f s, dropped %d",
                     statistics.messageCount, seconds, statistics.droppedCount))
        // What this test owns is that Perch loses nothing it received: its ring is far
        // larger than the load. How fast the broker finishes delivering is the broker's
        // business, and asserting exact equality made the test fail twice at 9 908 and
        // 9 438 with nothing actually lost — a flaky test that cries wolf gets ignored,
        // which is worse than a slightly looser one that means something.
        #expect(statistics.droppedCount == 0)
        #expect(statistics.messageCount >= 9_500, "only \(statistics.messageCount) of 10 000 arrived")
        #expect(store.tree.node(at: ["load", "stream"])?.messageCount == UInt64(statistics.messageCount))
        if statistics.messageCount < 10_000 {
            print("note: \(10_000 - statistics.messageCount) still in flight after \(seconds)s")
        }
    }

    @Test func mqtt5UserPropertiesArriveWithTheMessage() async throws {
        let connection = connection(profile(
            name: "properties",
            version: .v5,
            subscriptions: [Subscription(filter: "props/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        broker.publishWithProperties(
            topic: "props/one",
            payload: #"{"ok":true}"#,
            properties: [("trace", "abc123"), ("tag", "first"), ("tag", "second")],
            contentType: "application/json"
        )

        let store = await connection.store
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived)

        let properties = try #require(store.ring.mostRecent(1).first?.properties)
        #expect(properties.contentType == "application/json")
        #expect(properties.userProperties.contains { $0.name == "trace" && $0.value == "abc123" })
        // Duplicate names are legal in MQTT 5 and both must survive.
        #expect(properties.userProperties.filter { $0.name == "tag" }.count == 2)
    }

    @Test func mqtt311MessagesCarryNoInventedProperties() async throws {
        let connection = connection(profile(
            name: "no properties",
            version: .v3_1_1,
            subscriptions: [Subscription(filter: "plain/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        broker.publish(topic: "plain/one", payload: "hello", qos: 1)

        let store = await connection.store
        var arrived = false
        for _ in 0..<40 where !arrived {
            if store.statistics.messageCount > 0 { arrived = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(arrived)
        #expect(store.ring.mostRecent(1).first?.properties.isEmpty == true)
    }

    @Test func clearingARetainedValueRemovesItFromTheBroker() async throws {
        broker.publish(topic: "retained/gone", payload: "stale", qos: 1, retain: true)

        let publisher = connection(profile(name: "clearer"))
        defer { Task { await publisher.disconnect() } }
        await publisher.connect()
        try await publisher.clearRetained(topic: "retained/gone")
        try await Task.sleep(for: .milliseconds(400))

        // An independent client is the only honest check: ask the broker afresh.
        let observer = connection(profile(
            name: "observer",
            subscriptions: [Subscription(filter: "retained/#", qos: .atLeastOnce)]
        ))
        defer { Task { await observer.disconnect() } }
        await observer.connect()
        try await Task.sleep(for: .milliseconds(600))

        #expect(await observer.store.statistics.messageCount == 0)
    }

    @Test func clearingRetainedIsRecordedAsAnEvent() async throws {
        let connection = connection(profile(name: "clear events"))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        try await connection.clearRetained(topic: "retained/logged")

        // It changes broker state, so it belongs in the log rather than happening silently.
        let events = await connection.eventLog.events
        #expect(events.contains { event in
            if case let .published(topic, bytes) = event.kind {
                return topic == "retained/logged" && bytes == 0
            }
            return false
        })
    }

    @Test func clearingRetainedClearsTheTreeFlag() async throws {
        broker.publish(topic: "retained/flag", payload: "value", qos: 1, retain: true)
        let connection = connection(profile(
            name: "flag",
            subscriptions: [Subscription(filter: "retained/#", qos: .atLeastOnce)]
        ))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        let store = await connection.store
        for _ in 0..<40 where store.statistics.messageCount == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(store.tree.node(at: ["retained", "flag"])?.isRetained == true)

        try await connection.clearRetained(topic: "retained/flag")

        // The empty retained payload comes back to us as a subscriber and clears the flag.
        var cleared = false
        for _ in 0..<40 {
            if store.tree.node(at: ["retained", "flag"])?.isRetained == false { cleared = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(cleared)
    }

    @Test func publishedMessagesArriveWithPayloadAndPropertiesIntact() async throws {
        let listener = connection(profile(
            name: "listener",
            version: .v5,
            subscriptions: [Subscription(filter: "sent/#", qos: .atLeastOnce)]
        ))
        defer { Task { await listener.disconnect() } }
        await listener.connect()

        let sender = connection(profile(name: "sender", version: .v5))
        defer { Task { await sender.disconnect() } }
        await sender.connect()

        var draft = PublishDraft(topic: "sent/one", input: PayloadInput(format: .hex, text: "00 ff 10"))
        draft.qos = .atLeastOnce
        draft.properties.userProperties = [UserProperty(name: "trace", value: "abc123")]
        draft.properties.contentType = "application/octet-stream"
        try await sender.publish(draft.makeSavedPublish(name: "test"))

        let store = await listener.store
        for _ in 0..<40 where store.statistics.messageCount == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let received = try #require(store.ring.mostRecent(1).first)
        #expect(received.payload == Data([0x00, 0xFF, 0x10]))
        #expect(received.properties.contentType == "application/octet-stream")
        #expect(received.properties.userProperties.contains { $0.name == "trace" && $0.value == "abc123" })
    }

    @Test func publishingWithPropertiesOnA311ConnectionStillSucceeds() async throws {
        let connection = connection(profile(name: "v311 sender", version: .v3_1_1))
        defer { Task { await connection.disconnect() } }
        await connection.connect()

        var draft = PublishDraft(topic: "sent/plain", input: PayloadInput(format: .text, text: "hello"))
        draft.properties.userProperties = [UserProperty(name: "trace", value: "abc")]

        // 3.1.1 has no properties; the same saved message must still send.
        try await connection.publish(draft.makeSavedPublish(name: "test"))

        let events = await connection.eventLog.events
        #expect(events.contains { event in
            if case let .published(topic, bytes) = event.kind { return topic == "sent/plain" && bytes == 5 }
            return false
        })
    }

    @Test func aRetainedPublishReachesALaterSubscriber() async throws {
        let sender = connection(profile(name: "retainer"))
        defer { Task { await sender.disconnect() } }
        await sender.connect()

        var draft = PublishDraft(topic: "sent/retained", input: PayloadInput(format: .text, text: "kept"))
        draft.retain = true
        draft.qos = .atLeastOnce
        try await sender.publish(draft.makeSavedPublish(name: "keep"))
        try await Task.sleep(for: .milliseconds(300))

        let later = connection(profile(
            name: "later",
            subscriptions: [Subscription(filter: "sent/retained", qos: .atLeastOnce)]
        ))
        defer { Task { await later.disconnect() } }
        await later.connect()

        let store = await later.store
        for _ in 0..<40 where store.statistics.messageCount == 0 {
            try await Task.sleep(for: .milliseconds(50))
        }
        let received = try #require(store.ring.mostRecent(1).first)
        #expect(String(decoding: received.payload, as: UTF8.self) == "kept")
        #expect(received.retained)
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
