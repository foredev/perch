import Foundation
import MQTTNIO
import NIOCore

public enum BrokerConnectionError: Error, Equatable, Sendable, LocalizedError {
    case notConnected
    case invalidSubscription(filter: String, reason: String)
    /// The broker refused the subscription a request's replies would arrive on, as an
    /// ACL denial does.
    case replySubscriptionRefused(topic: String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected"
        // Left to the default rendering, which the event log already shows for it.
        case .invalidSubscription: nil
        case let .replySubscriptionRefused(topic): "The broker refused to subscribe to \(topic), so no reply can arrive"
        }
    }
}

/// One broker connection: owns its `MQTTClient`, tracks state, and records every
/// lifecycle event. One actor per profile, so connections never share mutable state.
///
/// `connect()` deliberately does not throw. A tool that has to be babysat through a
/// broker restart is the wrong tool, so failures become state plus an event, and — when
/// auto-reconnect is on — a scheduled retry.
public actor BrokerConnection {
    public private(set) var profile: BrokerProfile
    public private(set) var state: ConnectionState = .disconnected
    public private(set) var eventLog: EventLog
    /// Everything received on this connection. Shared with the UI, which drains it per
    /// frame rather than reading it per message.
    public let store: MessageStore
    /// Pairs MQTT 5 replies with the sends that asked for them. Fed from the same
    /// listener as the store.
    public let replies: ReplyTracker
    /// Response topics that recent sends in this session wait on. Kept even while a saved
    /// subscription covers one, so pausing or deleting that subscription hands the topic
    /// back to a reply subscription instead of silently losing the replies.
    private var replyTopics: [String] = []
    /// The reply topics Perch itself subscribed to, not the user. Never saved to the
    /// profile, and forgotten when the user disconnects.
    public private(set) var transientFilters: [String] = []

    private let secrets: any SecretStore
    private let backoff: BackoffPolicy
    private var client: MQTTClient?
    private var autoReconnect = false
    private var reconnectTask: Task<Void, Never>?
    private var attempt = 0
    /// Set while an explicit disconnect is in progress, so the close listener does not
    /// mistake a deliberate teardown for a dropped connection.
    private var isDisconnecting = false
    /// The password, read from the secret store at most once per profile.
    ///
    /// Reading it per attempt meant a Keychain prompt per attempt on an ad-hoc signed
    /// build, so a broker that flapped produced a queue of password dialogs. Outer
    /// optional: nil means "not looked up yet".
    private var cachedPassword: String??
    /// Nil until the first path report, so an initial "satisfied" is not treated as a change.
    private var lastKnownPathSatisfied: Bool?

    /// Counts every client this connection creates and every one it shuts down. mqtt-nio
    /// traps in deinit if a client is deallocated without shutdown, so these must match.
    private(set) var clientsCreated = 0
    private(set) var clientsShutDown = 0
    /// Every client created and not yet shut down, keyed by identity.
    private var liveClients: [ObjectIdentifier: MQTTClient] = [:]
    /// Bumped per connect attempt, so a stale attempt cannot act on behalf of a newer one.
    private var clientGeneration = 0

    private var stateContinuations: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]
    private var eventContinuations: [UUID: AsyncStream<ConnectionEvent>.Continuation] = [:]

    deinit {
        // Last resort, for a connection dropped without disconnecting. Async shutdown on a
        // detached task rather than syncShutdownGracefully, which traps outright if it
        // happens to run on an event loop thread.
        for client in liveClients.values {
            Task.detached { try? await client.shutdown() }
        }
    }

    public init(
        profile: BrokerProfile,
        secrets: any SecretStore,
        backoff: BackoffPolicy = .default,
        eventCapacity: Int = 500,
        store: MessageStore = MessageStore(),
        replies: ReplyTracker = ReplyTracker()
    ) {
        self.profile = profile
        self.secrets = secrets
        self.backoff = backoff
        self.eventLog = EventLog(capacity: eventCapacity)
        self.store = store
        self.replies = replies
    }

    // MARK: - Observation

    public func states() -> AsyncStream<ConnectionState> {
        let id = UUID()
        return AsyncStream { continuation in
            stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeStateContinuation(id) }
            }
        }
    }

    public func events() -> AsyncStream<ConnectionEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            eventContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id) }
            }
        }
    }

    private func removeStateContinuation(_ id: UUID) { stateContinuations[id] = nil }
    private func removeEventContinuation(_ id: UUID) { eventContinuations[id] = nil }

    public func setAutoReconnect(_ enabled: Bool) {
        autoReconnect = enabled
    }

    /// `passwordChanged` is true when the user saved a password, which may be the fix for
    /// the very failure this connection is retrying.
    public func update(profile: BrokerProfile, passwordChanged: Bool = false) {
        // A changed account or profile must not reuse the old password.
        if passwordChanged || profile.username != self.profile.username || profile.id != self.profile.id {
            cachedPassword = nil
        }
        self.profile = profile
    }

    // MARK: - Lifecycle

    public func connect() async {
        reconnectTask?.cancel()
        reconnectTask = nil
        isDisconnecting = false

        await tearDownClient()
        record(.connecting)
        transition(to: .connecting)

        let configuration: MQTTClient.Configuration
        do {
            configuration = try ClientConfiguration.make(for: profile, password: resolvePassword())
        } catch {
            fail(reason: description(of: error))
            return
        }

        clientGeneration += 1
        let generation = clientGeneration
        clientsCreated += 1
        let client = MQTTClient(
            host: profile.host,
            port: profile.port,
            identifier: profile.clientID,
            eventLoopGroupProvider: .createNew,
            configuration: configuration
        )
        self.client = client
        liveClients[ObjectIdentifier(client)] = client

        do {
            let sessionPresent: Bool
            if profile.version == .v5 {
                let ack = try await client.v5.connect(cleanStart: profile.cleanStart, will: willV5())
                sessionPresent = ack.sessionPresent
            } else {
                sessionPresent = try await client.connect(cleanSession: profile.cleanStart, will: will())
            }
            // A newer attempt may have started while this one was connecting — on wake,
            // the network path change does exactly that. The stale attempt must not
            // install itself as the current connection, and must take its own client with
            // it.
            guard generation == clientGeneration else {
                await shutDown(client)
                return
            }
            attempt = 0
            record(.connected(sessionPresent: sessionPresent))
            transition(to: .connected(sessionPresent: sessionPresent))
            installCloseListener(for: client)
            installPublishListener(for: client)
            await applyProfileSubscriptions()
            // The broker may have started a clean session, so nothing Perch subscribed to
            // for replies can be assumed to still be there.
            transientFilters = []
            await restoreReplySubscriptions()
        } catch {
            await shutDown(client)
            guard generation == clientGeneration else { return }
            fail(reason: description(of: error))
        }
    }

    public func disconnect() async {
        isDisconnecting = true
        // An attempt still in flight may yet succeed; it must find itself stale and shut
        // its client down rather than mark the connection connected after a stop.
        clientGeneration += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        attempt = 0
        // A deliberate disconnect ends the session the reply subscriptions were for.
        replyTopics = []
        transientFilters = []
        await tearDownClient()
        record(.disconnected(reason: nil))
        transition(to: .disconnected)
    }

    /// Returns the filters the broker granted. A refused one is recorded as an event and
    /// left out, rather than failing the ones that were granted.
    @discardableResult
    public func subscribe(_ subscriptions: [Subscription]) async throws -> [String] {
        guard let client, client.isActive() else { throw BrokerConnectionError.notConnected }
        let active = subscriptions.filter { !$0.filter.isEmpty }
        guard !active.isEmpty else { return [] }

        for subscription in active {
            do {
                try subscription.validate()
            } catch {
                throw BrokerConnectionError.invalidSubscription(
                    filter: subscription.filter,
                    reason: description(of: error)
                )
            }
        }

        let infos = active.map { MQTTSubscribeInfo(topicFilter: $0.filter, qos: $0.qos.mqttQoS) }
        let acknowledgement = try await client.subscribe(to: infos)

        var granted: [(filter: String, qos: QoS)] = []
        for (subscription, code) in zip(active, acknowledgement.returnCodes) {
            switch code {
            case .grantedQoS0: granted.append((subscription.filter, .atMostOnce))
            case .grantedQoS1: granted.append((subscription.filter, .atLeastOnce))
            case .grantedQoS2: granted.append((subscription.filter, .exactlyOnce))
            default:
                record(.subscribeRejected(filter: subscription.filter, reason: "\(code)"))
            }
        }
        if !granted.isEmpty {
            record(.subscribed(granted: granted))
        }
        return granted.map(\.filter)
    }

    /// Tells the broker to stop sending a filter.
    ///
    /// Does not throw: unsubscribing from something the broker has already forgotten is
    /// not a failure worth surfacing, and the local list has already changed.
    public func unsubscribe(from filters: [String]) async {
        guard let client, client.isActive(), !filters.isEmpty else { return }
        do {
            try await client.unsubscribe(from: filters)
            record(.unsubscribed(filters: filters))
        } catch {
            record(.subscribeRejected(
                filter: filters.joined(separator: ", "),
                reason: "unsubscribe failed: " + description(of: error)
            ))
            return
        }
        // Unsubscribing a filter also ends a reply subscription on the same filter, and
        // stops covering reply topics beneath it. Sends still waiting must not lose their
        // replies to the user tidying up their subscriptions. The filters are ignored by
        // name because the profile update that removed or paused them may not have
        // reached this actor yet.
        transientFilters.removeAll { filters.contains($0) }
        await restoreReplySubscriptions(ignoring: Set(filters))
    }

    public func publish(_ publish: SavedPublish) async throws {
        guard let client, client.isActive() else { throw BrokerConnectionError.notConnected }

        // MQTT 3.1.1 has no properties. Dropping them silently beats refusing to send:
        // the same saved message should work against either kind of broker.
        if profile.version == .v5, !publish.properties.isEmpty {
            _ = try await client.v5.publish(
                to: publish.topic,
                payload: ByteBuffer(bytes: publish.payload),
                qos: publish.qos.mqttQoS,
                retain: publish.retain,
                properties: MQTTProperties(publish.properties)
            )
        } else {
            try await client.publish(
                to: publish.topic,
                payload: ByteBuffer(bytes: publish.payload),
                qos: publish.qos.mqttQoS,
                retain: publish.retain
            )
        }
        record(.published(topic: publish.topic, bytes: publish.payload.count))
    }

    /// Makes sure replies sent to `responseTopic` reach this connection.
    ///
    /// Subscribes only when no active saved subscription already covers the topic, and
    /// never touches the profile: the subscription lasts for the session. Throws when the
    /// broker refuses it, so the send is not shown waiting for a reply that cannot come.
    public func subscribeForReplies(on responseTopic: String) async throws {
        guard let client, client.isActive() else { throw BrokerConnectionError.notConnected }
        let isNew = !replyTopics.contains(responseTopic)
        if isNew { replyTopics.append(responseTopic) }
        do {
            try await subscribeReplyTopics([responseTopic])
        } catch {
            if isNew { replyTopics.removeAll { $0 == responseTopic } }
            throw error
        }
    }

    /// Ends reply subscriptions no recent send waits on any more.
    ///
    /// Called after every send. Without it, a command sent to hundreds of devices with a
    /// templated response topic would leave hundreds of broker subscriptions behind, all
    /// re-sent on every reconnect.
    public func releaseUnusedReplySubscriptions() async {
        let needed = replies.responseTopics()
        let stale = replyTopics.filter { !needed.contains($0) }
        guard !stale.isEmpty else { return }
        replyTopics.removeAll { stale.contains($0) }
        let unused = transientFilters.filter { stale.contains($0) }
        transientFilters.removeAll { unused.contains($0) }
        // A saved subscription on the same filter is the user's own; unsubscribing would
        // end it too.
        let toDrop = unused.filter { filter in
            !profile.subscriptions.contains { $0.isActive && $0.filter == filter }
        }
        await unsubscribe(from: toDrop)
    }

    /// Subscribes to the reply topics no reply subscription or active saved subscription
    /// delivers yet.
    private func subscribeReplyTopics(_ topics: [String], ignoring ignored: Set<String> = []) async throws {
        let missing = topics.filter { topic in
            !transientFilters.contains(topic) && !profile.subscriptions.contains {
                $0.isActive && !ignored.contains($0.filter) && TopicFilter($0.filter).matches(topic)
            }
        }
        guard !missing.isEmpty else { return }
        let granted = try await subscribe(missing.map { Subscription(filter: $0, qos: .atLeastOnce) })
        transientFilters.append(contentsOf: missing.filter(granted.contains))
        if let refused = missing.first(where: { !granted.contains($0) }) {
            throw BrokerConnectionError.replySubscriptionRefused(topic: refused)
        }
    }

    /// Restores reply subscriptions after a reconnect or an unsubscribe, so a request
    /// sent just before either still gets its answer.
    private func restoreReplySubscriptions(ignoring ignored: Set<String> = []) async {
        guard !replyTopics.isEmpty else { return }
        do {
            try await subscribeReplyTopics(replyTopics, ignoring: ignored)
        } catch BrokerConnectionError.replySubscriptionRefused {
            // Already in the event log: subscribe records every refusal.
        } catch {
            record(.subscribeRejected(filter: replyTopics.joined(separator: ", "), reason: description(of: error)))
        }
    }

    /// Re-applies the profile's subscriptions after every successful connect.
    ///
    /// Without this a reconnected connection looks healthy in the UI and delivers nothing,
    /// which is worse than showing an error: the broker restart is invisible and the user
    /// waits for messages that will never arrive.
    private func applyProfileSubscriptions() async {
        // Muted subscriptions are still sent to the broker: muting is a display choice,
        // and dropping the subscription would leave a hole in the history and require a
        // round trip to undo.
        // Paused ones are not: a paused filter is one the user asked the broker to stop
        // sending until it is resumed.
        let active = profile.subscriptions.filter(\.isActive)
        guard !active.isEmpty else { return }
        do {
            try await subscribe(active)
        } catch {
            record(.subscribeRejected(
                filter: active.map(\.filter).joined(separator: ", "),
                reason: description(of: error)
            ))
        }
    }

    /// Forgets a retained value by publishing a zero-byte retained message — the only way
    /// MQTT offers. Deliberately at QoS 1, so the broker acknowledges it: a lost clear
    /// leaves stale data that looks live to every future subscriber.
    public func clearRetained(topic: String) async throws {
        try await publish(SavedPublish(
            name: "clear retained",
            topic: topic,
            payload: Data(),
            qos: .atLeastOnce,
            retain: true
        ))
        // The broker strips the retain flag when forwarding a live publish to an existing
        // subscriber, so the copy that comes back cannot clear the flag by itself.
        store.tree.clearRetainedFlag(topic: topic)
    }

    /// Reads the password once and remembers it for this connection's lifetime.
    private func resolvePassword() -> String? {
        if let cachedPassword { return cachedPassword }
        // No username means no password can be useful, so do not ask for one.
        guard profile.username != nil else {
            cachedPassword = .some(nil)
            return nil
        }
        let password = try? secrets.secret(for: SecretKey(profileID: profile.id, kind: .password))
        cachedPassword = .some(password)
        return password
    }

    // MARK: - Network changes

    /// Called when the machine's network path changes.
    ///
    /// A restored path retries straight away rather than waiting out a backoff that may
    /// have grown to 30 seconds — the usual case is a laptop waking up, where the user is
    /// watching and expects Perch to come back at once.
    public func networkPathChanged(satisfied: Bool) {
        guard satisfied != lastKnownPathSatisfied else {
            // Wi-Fi can emit several identical satisfied paths in a row; ignore repeats so
            // retries do not stack up.
            return
        }
        lastKnownPathSatisfied = satisfied

        if satisfied {
            record(.networkRestored)
            guard autoReconnect, !isDisconnecting, !state.isConnected else { return }
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                await self?.reconnect()
            }
        } else {
            record(.networkUnavailable)
        }
    }

    // MARK: - Internals

    private func will() -> (topicName: String, payload: ByteBuffer, qos: MQTTQoS, retain: Bool)? {
        guard let lastWill = profile.lastWill else { return nil }
        return (lastWill.topic, ByteBuffer(bytes: lastWill.payload), lastWill.qos.mqttQoS, lastWill.retain)
    }

    /// MQTT 5 carries properties alongside the will.
    private func willV5() -> (topicName: String, payload: ByteBuffer, qos: MQTTQoS, retain: Bool, properties: MQTTProperties)? {
        guard let lastWill = profile.lastWill else { return nil }
        return (lastWill.topic, ByteBuffer(bytes: lastWill.payload), lastWill.qos.mqttQoS, lastWill.retain, .init())
    }

    /// Feeds received messages into the store.
    ///
    /// Deliberately not an actor hop per message: the listener runs on the NIO event loop
    /// and writes straight into the lock-guarded store, so the network path never waits on
    /// Perch's own actors or on the UI.
    private func installPublishListener(for client: MQTTClient) {
        let store = store
        let replies = replies
        client.addPublishListener(named: "perch.\(profile.id.uuidString)") { result in
            guard case let .success(publish) = result else { return }
            var buffer = publish.payload
            let payload = buffer.readData(length: buffer.readableBytes) ?? Data()
            let properties = MessageProperties(publish.properties)
            let now = Date()
            store.ingest(
                topic: publish.topicName,
                payload: payload,
                qos: QoS(rawValue: Int(publish.qos.rawValue)) ?? .atMostOnce,
                retained: publish.retain,
                properties: properties,
                at: now
            )
            // Returns at once for the many messages without correlation data.
            replies.ingest(topic: publish.topicName, payload: payload, properties: properties, at: now)
        }
    }

    /// mqtt-nio reports unexpected closes through a listener rather than the connect call.
    private func installCloseListener(for client: MQTTClient) {
        client.addCloseListener(named: "perch.\(profile.id.uuidString)") { [weak self] _ in
            Task { await self?.handleUnexpectedClose() }
        }
    }

    private func handleUnexpectedClose() async {
        guard !isDisconnecting else { return }
        record(.disconnected(reason: "connection closed by broker or network"))
        transition(to: .disconnected)
        scheduleReconnectIfEnabled()
    }

    private func fail(reason: String) {
        // A connect that was still in flight when disconnect() tore the client down
        // reports "I/O on closed channel". That is the disconnect working, not the
        // connection failing, and recording it would contradict what the user asked for.
        guard !isDisconnecting else { return }
        record(.failed(reason: reason))
        transition(to: .failed(reason: reason))
        scheduleReconnectIfEnabled()
    }

    private func scheduleReconnectIfEnabled() {
        guard autoReconnect, !isDisconnecting else { return }
        attempt += 1
        let delay = backoff.nextDelay(forAttempt: attempt)
        record(.reconnectScheduled(attempt: attempt, delay: delay))
        transition(to: .reconnecting(attempt: attempt, delay: delay))

        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.reconnect()
        }
    }

    private func reconnect() async {
        guard autoReconnect, !isDisconnecting else { return }
        let carriedAttempt = attempt
        await connect()
        // connect() resets the counter on success; restore it if we are still failing so
        // the delay keeps growing instead of restarting at one second.
        if case .failed = state { attempt = max(attempt, carriedAttempt) }
    }

    /// Shuts down every client this connection still owns.
    ///
    /// All of them, not just the current one: connect() suspends, and a reconnect running
    /// during those suspensions installs a new client while an older attempt is still in
    /// flight. Tracking only `self.client` left an older client owned by nothing but its
    /// channel pipeline, and when that pipeline closed — on wake, when the system cancels
    /// the connection — the client deallocated without shutdown and tripped mqtt-nio's
    /// precondition, killing the app.
    private func tearDownClient() async {
        self.client = nil
        for client in liveClients.values {
            await shutDown(client)
        }
    }

    /// Shuts one client down for good. Idempotent: the first caller to remove it from
    /// `liveClients` does the work, so a teardown racing a failing connect cannot shut the
    /// same client down twice, and neither can leave it unshut.
    private func shutDown(_ client: MQTTClient) async {
        guard liveClients.removeValue(forKey: ObjectIdentifier(client)) != nil else { return }
        if self.client === client { self.client = nil }
        client.removeCloseListener(named: "perch.\(profile.id.uuidString)")
        client.removePublishListener(named: "perch.\(profile.id.uuidString)")

        if client.isActive() {
            // A polite DISCONNECT, but never at the cost of the shutdown: after a sleep
            // the socket can be dead in a way that leaves this hanging, and a client that
            // is never shut down is a crash waiting for its channel to close.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { try? await client.disconnect() }
                group.addTask { try? await Task.sleep(for: .seconds(2)) }
                await group.next()
                group.cancelAll()
            }
        }
        try? await client.shutdown()
        clientsShutDown += 1
    }

    private func transition(to newState: ConnectionState) {
        state = newState
        for continuation in stateContinuations.values {
            continuation.yield(newState)
        }
    }

    private func record(_ kind: ConnectionEvent.Kind) {
        let event = ConnectionEvent(kind: kind)
        eventLog.append(event)
        for continuation in eventContinuations.values {
            continuation.yield(event)
        }
    }

    /// mqtt-nio errors stringify poorly; prefer a localized description when there is one.
    private func description(of error: any Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription { return localized }
        let described = "\(error)"
        return described.isEmpty ? "\(type(of: error))" : described
    }
}

extension MQTTProperties {
    /// Lowers the properties Perch composes into mqtt-nio's representation.
    init(_ properties: MessageProperties) {
        var list: [MQTTProperties.Property] = []
        if let contentType = properties.contentType { list.append(.contentType(contentType)) }
        if let responseTopic = properties.responseTopic { list.append(.responseTopic(responseTopic)) }
        if let correlationData = properties.correlationData {
            list.append(.correlationData(ByteBuffer(bytes: correlationData)))
        }
        for property in properties.userProperties {
            list.append(.userProperty(property.name, property.value))
        }
        self.init(list)
    }
}

extension MessageProperties {
    /// Lifts the MQTT 5 properties Perch displays out of mqtt-nio's enum.
    init(_ properties: MQTTProperties) {
        self.init()
        for property in properties {
            switch property {
            case let .contentType(value):
                contentType = value
            case let .responseTopic(value):
                responseTopic = value
            case var .correlationData(buffer):
                correlationData = buffer.readData(length: buffer.readableBytes)
            case let .userProperty(name, value):
                userProperties.append(UserProperty(name: name, value: value))
            default:
                // The rest are protocol mechanics (topic alias, subscription identifier)
                // that say nothing about the message itself.
                break
            }
        }
    }
}

extension QoS {
    var mqttQoS: MQTTQoS {
        switch self {
        case .atMostOnce: .atMostOnce
        case .atLeastOnce: .atLeastOnce
        case .exactlyOnce: .exactlyOnce
        }
    }
}
