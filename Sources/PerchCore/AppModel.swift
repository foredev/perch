import Foundation
import Observation

/// UI-facing state: the profile list, which one is selected, and the live connections.
///
/// Main-actor bound and `@Observable` so SwiftUI reads it directly, while the connections
/// themselves stay actors doing their work off the main thread.
@MainActor
@Observable
public final class AppModel {
    /// Folders and profiles together, because the grouping is part of what is persisted.
    public private(set) var library = ConnectionLibrary()
    public var selectedProfileID: UUID?
    /// Surfaced so the UI can show a load or save problem instead of failing silently.
    public private(set) var lastError: String?

    private let profileStore: ProfileStore
    private let secrets: any SecretStore
    private let backoff: BackoffPolicy
    private var connections: [UUID: BrokerConnection] = [:]
    private var states: [UUID: ConnectionState] = [:]
    private var eventLogs: [UUID: EventLog] = [:]
    private var observers: [UUID: [Task<Void, Never>]] = [:]
    private var coalescers: [UUID: Coalescer] = [:]
    private var ingestStatistics: [UUID: IngestStatistics] = [:]
    private var ingestRates: [UUID: Double] = [:]
    /// The message being composed for each broker. Kept per profile so switching brokers
    /// swaps the draft with it: a half-written message never moves to another broker.
    /// In memory only.
    private var drafts: [UUID: PublishDraft] = [:]
    /// Mirrors of each connection's reply tracker, refreshed when a send or reply lands.
    private var recentSendLogs: [UUID: RecentSends] = [:]
    private let networkMonitor: any NetworkPathMonitoring

    public init(
        profileStore: ProfileStore = ProfileStore(),
        secrets: any SecretStore = KeychainSecretStore(),
        backoff: BackoffPolicy = .default,
        networkMonitor: any NetworkPathMonitoring = NetworkMonitor()
    ) {
        self.profileStore = profileStore
        self.secrets = secrets
        self.backoff = backoff
        self.networkMonitor = networkMonitor
        reload()
        startWatchingNetwork()
    }

    public var connectionCount: Int { connections.count }

    public var profiles: [BrokerProfile] { library.profiles }
    public var folders: [Folder] { library.folders }

    public var selectedProfile: BrokerProfile? {
        profiles.first { $0.id == selectedProfileID }
    }

    // MARK: - Profiles

    public func reload() {
        do {
            library = try profileStore.loadLibrary()
            // Never leave the UI empty-handed when there is something to show, but do not
            // steal a selection the user has already made.
            if selectedProfileID == nil || !profiles.contains(where: { $0.id == selectedProfileID }) {
                selectedProfileID = profiles.first?.id
            }
            lastError = nil
        } catch {
            // Keep whatever is in memory and tell the user; discarding profiles because one
            // file is malformed would be worse than showing the error.
            lastError = error.localizedDescription
        }
    }

    /// Saves a new or edited profile. The password goes to the secret store, never the file.
    public func save(_ profile: BrokerProfile, password: String?) throws {
        library.upsert(profile)
        selectedProfileID = profile.id

        if let password {
            try secrets.setSecret(
                password.isEmpty ? nil : password,
                for: SecretKey(profileID: profile.id, kind: .password)
            )
        }
        try profileStore.save(library)

        if let connection = connections[profile.id] {
            // A broker retrying with a wrong password must pick up the corrected one.
            let passwordChanged = password != nil
            Task { await connection.update(profile: profile, passwordChanged: passwordChanged) }
        }
    }

    public func delete(_ id: UUID) throws {
        library.removeProfile(id)
        if selectedProfileID == id {
            selectedProfileID = profiles.first?.id
        }

        // Leaving secrets behind would orphan Keychain items for profiles that no longer exist.
        for kind in SecretKey.Kind.allCases {
            try? secrets.setSecret(nil, for: SecretKey(profileID: id, kind: kind))
        }
        tearDown(id)
        try profileStore.save(library)
    }

    public func password(for id: UUID) -> String? {
        try? secrets.secret(for: SecretKey(profileID: id, kind: .password))
    }

    // MARK: - Folders

    /// Folders are optional grouping, so none of this throws the way saving a broker does.
    /// A failed write is reported through `lastError` rather than interrupting a drag or a
    /// disclosure click with an error the user cannot act on mid-gesture.

    @discardableResult
    public func addFolder(named name: String = Folder.untitled, in parent: UUID? = nil) -> Folder {
        let folder = library.addFolder(named: name, in: parent)
        persist()
        return folder
    }

    public func renameFolder(_ id: UUID, to name: String) {
        library.renameFolder(id, to: name)
        persist()
    }

    /// Deletes the folder and nothing else: its contents move up to its parent.
    public func deleteFolder(_ id: UUID) {
        library.removeFolder(id)
        persist()
    }

    public func setFolder(_ id: UUID, expanded: Bool) {
        guard library.folder(id)?.isExpanded != expanded else { return }
        library.setFolder(id, expanded: expanded)
        persist()
    }

    public func folderID(for profileID: UUID) -> UUID? {
        library.profile(profileID)?.folderID
    }

    /// Moves a folder or a profile. Returns false for a move the library refuses, so the
    /// UI can leave the row where it was rather than animating a change that did not happen.
    @discardableResult
    public func move(_ item: SidebarItem, into parent: UUID?, before sibling: SidebarItem? = nil) -> Bool {
        let previous = library
        guard library.move(item, into: parent, before: sibling) else { return false }
        if library != previous { persist() }
        return true
    }

    private func persist() {
        do {
            try profileStore.save(library)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Connections

    /// Traffic figures for a connection, or nil if it has never been connected.
    public func statistics(for id: UUID) -> IngestStatistics? {
        ingestStatistics[id]
    }

    public func messagesPerSecond(for id: UUID) -> Double? {
        ingestRates[id]
    }

    /// Pausing freezes what the UI shows; the network keeps filling the ring, so nothing
    /// is missed while the user reads.
    public func isPaused(_ id: UUID) -> Bool {
        connections[id]?.store.isPaused ?? false
    }

    public func togglePause(_ id: UUID) {
        guard let store = connections[id]?.store else { return }
        store.isPaused.toggle()
        if !store.isPaused {
            // Show what arrived while paused without waiting for the next message.
            if let update = store.drain() {
                ingestStatistics[id] = update.statistics
                ingestRates[id] = update.messagesPerSecond
            }
        }
    }

    /// Discards received messages for one connection, leaving the connection itself alone.
    public func clearHistory(_ id: UUID) {
        guard let store = connections[id]?.store else { return }
        store.clear()
        ingestStatistics[id] = store.statistics
        ingestRates[id] = 0
    }

    /// The live store, for views that read history directly (the stream and tree panes).
    public func store(for id: UUID) -> MessageStore? {
        connections[id]?.store
    }

    public func state(for id: UUID) -> ConnectionState {
        states[id] ?? .disconnected
    }

    public func events(for id: UUID) -> [ConnectionEvent] {
        eventLogs[id]?.events ?? []
    }

    public func droppedEventCount(for id: UUID) -> Int {
        eventLogs[id]?.droppedCount ?? 0
    }

    public func connect(_ id: UUID) async {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }

        let connection: BrokerConnection
        if let existing = connections[id] {
            connection = existing
        } else {
            connection = BrokerConnection(profile: profile, secrets: secrets, backoff: backoff)
            connections[id] = connection
            eventLogs[id] = EventLog()
            observe(connection, id: id)
            startCoalescing(connection, id: id)
            watchReplies(connection, id: id)
            await connection.setAutoReconnect(true)
        }
        await connection.connect()
        await refresh(id)
    }

    /// Connect or disconnect, whichever the current state calls for.
    ///
    /// No explicit subscribe here: the connection applies the profile's subscriptions
    /// itself after every successful connect, including reconnects. Asking again would
    /// double every entry in the event log and misrepresent what happened.
    public func toggleConnection(_ id: UUID) async {
        switch state(for: id).connectAction {
        case .connect: await connect(id)
        case .disconnect, .stopConnecting: await disconnect(id)
        }
    }

    public func disconnect(_ id: UUID) async {
        guard let connection = connections[id] else { return }
        await connection.disconnect()
        await refresh(id)
    }

    /// The subscriptions to send to the broker for a profile.
    ///
    /// Muted ones are included: muting hides traffic from the stream, it does not
    /// unsubscribe. Leaving them out meant a muted filter was silently dropped on the
    /// next connect, so unmuting needed a round trip and history had a hole in it.
    public func subscriptionsToApply(for id: UUID) -> [Subscription] {
        profiles.first { $0.id == id }?.subscriptions.filter(\.isActive) ?? []
    }

    /// Manual resubscribe, for the Connection ▸ Resubscribe command. Normal connects do
    /// not need it.
    public func subscribe(_ id: UUID) async {
        guard let connection = connections[id],
              let profile = profiles.first(where: { $0.id == id })
        else { return }
        do {
            try await connection.subscribe(subscriptionsToApply(for: id))
        } catch {
            lastError = error.localizedDescription
        }
        await refresh(id)
    }

    public func publish(_ publish: SavedPublish, on id: UUID) async {
        if let error = await send(publish, on: id) {
            lastError = error
        }
    }

    /// Sends a composed draft, placeholders filled. Returns the error text on failure so
    /// the panel can show it; on success `latestSend(for:)` describes what went out.
    @discardableResult
    public func publish(_ draft: PublishDraft, on id: UUID) async -> String? {
        guard connections[id] != nil else { return "Not connected" }
        var draft = draft
        draft.responseTopicApplies = isV5(id)
        do {
            return await send(try draft.makeOutgoing(), on: id)
        } catch {
            return error.localizedDescription
        }
    }

    /// Re-fires a saved command. Placeholders must be filled by the caller: a command
    /// that needs values is sent through `sendCommand(_:values:on:)` or loaded instead.
    @discardableResult
    public func publishSaved(_ message: SavedPublish, on id: UUID) async -> String? {
        await publish(PublishDraft(message), on: id)
    }

    /// Sends a command with placeholder values, as from the topic tree's Send menu.
    @discardableResult
    public func sendCommand(_ command: SavedPublish, values: [String: String], on id: UUID) async -> String? {
        await publish(PublishDraft(command, values: values), on: id)
    }

    /// Sends a received message again, to the same broker: same topic, payload and QoS,
    /// never retained.
    @discardableResult
    public func resend(_ message: Message, on id: UUID) async -> String? {
        guard let topic = connections[id]?.store.topicIndex.topic(for: message.topicID) else {
            return "Not connected"
        }
        return await send(SavedPublish.resend(of: message, topic: topic), on: id)
    }

    /// Resend from the stream's row menu, which holds a `MessageDetail` rather than a
    /// `Message`.
    @discardableResult
    public func resend(_ detail: MessageDetail, on id: UUID) async -> String? {
        await send(SavedPublish.resend(of: detail), on: id)
    }

    /// Every send goes through here, so each one lands in the recent-sends log.
    ///
    /// On MQTT 5 a response topic turns the send into a request: it gets correlation data
    /// if it has none, the connection subscribes to the response topic, and the send is
    /// recorded before it goes out, so even an instant reply finds it.
    private func send(_ message: SavedPublish, on id: UUID) async -> String? {
        guard let connection = connections[id] else { return "Not connected" }
        defer { Task { await refresh(id) } }

        var message = message
        let isRequest = isV5(id) && !(message.properties.responseTopic ?? "").isEmpty
        if !isRequest {
            // 3.1.1 has no properties; an empty response topic is no response topic.
            if message.properties.responseTopic?.isEmpty == true { message.properties.responseTopic = nil }
        }
        if isRequest, message.properties.correlationData == nil {
            message.properties.correlationData = ReplyTracker.makeCorrelationData()
        }

        // Without MQTT 5 nothing can pair a reply, so the log must not claim to wait
        // for one.
        let sent = SentMessage(
            topic: message.topic,
            byteCount: message.payload.count,
            qos: message.qos,
            retain: message.retain,
            responseTopic: isRequest ? message.properties.responseTopic : nil,
            correlationData: isRequest ? message.properties.correlationData : nil
        )
        // Recorded before subscribing as well as before publishing: a send finishing
        // meanwhile releases reply subscriptions no logged send needs, and this one's
        // must not be among them.
        connection.replies.record(sent)
        do {
            if isRequest, let responseTopic = message.properties.responseTopic {
                try await connection.subscribeForReplies(on: responseTopic)
            }
            try await connection.publish(message)
            recentSendLogs[id] = connection.replies.snapshot()
            await connection.releaseUnusedReplySubscriptions()
            return nil
        } catch {
            connection.replies.remove(sent.id)
            recentSendLogs[id] = connection.replies.snapshot()
            let text = error.localizedDescription
            lastError = text
            return text
        }
    }

    // MARK: - Composer

    /// The draft for a broker. A broker nobody has composed for gets an empty one.
    public func draft(for id: UUID) -> PublishDraft {
        var draft = drafts[id] ?? PublishDraft()
        // Set on every read rather than stored, so a broker edited from MQTT 5 to 3.1.1
        // stops asking for a response topic it can no longer send.
        draft.responseTopicApplies = isV5(id)
        return draft
    }

    private func isV5(_ id: UUID) -> Bool {
        profiles.first { $0.id == id }?.version == .v5
    }

    public func setDraft(_ draft: PublishDraft, for id: UUID) {
        drafts[id] = draft
    }

    /// Fills the draft's placeholders from a topic, as when a tree node is selected.
    /// Does nothing when the draft's topic does not fit it.
    public func fillDraftPlaceholders(fromTopic topic: String, for id: UUID) {
        var draft = draft(for: id)
        if draft.fillPlaceholders(fromTopic: topic) {
            drafts[id] = draft
        }
    }

    /// Publish to This Topic: points the draft at a topic and keeps the rest of it.
    ///
    /// A loaded command stops being that command once its topic is replaced: otherwise
    /// Update would overwrite the command's template with one node's concrete topic.
    public func setDraftTopic(_ topic: String, for id: UUID) {
        var draft = draft(for: id)
        if draft.topic != topic {
            draft.commandID = nil
            draft.commandName = ""
        }
        draft.topic = topic
        drafts[id] = draft
    }

    /// Loads a command into the draft, filling what `topic` reveals of its placeholders.
    public func loadCommand(_ command: SavedPublish, fillingFrom topic: String? = nil, for id: UUID) {
        var draft = PublishDraft(command)
        if let topic { draft.fillPlaceholders(fromTopic: topic) }
        drafts[id] = draft
    }

    /// Edit and Resend: a received message as a new draft for the same broker.
    public func loadResend(_ message: Message, for id: UUID) {
        guard let topic = connections[id]?.store.topicIndex.topic(for: message.topicID) else { return }
        drafts[id] = PublishDraft(resending: message, topic: topic)
    }

    public func loadResend(_ detail: MessageDetail, for id: UUID) {
        drafts[id] = PublishDraft(resending: detail)
    }

    /// The commands that can be sent for `topic` without asking for anything, with the
    /// placeholder values the topic supplies.
    public func commands(fitting topic: String, on id: UUID) -> [CommandMatch] {
        let includingResponseTopic = isV5(id)
        return savedPublishes(for: id).compactMap { command in
            command.values(fitting: topic, includingResponseTopic: includingResponseTopic)
                .map { CommandMatch(command: command, values: $0) }
        }
    }

    // MARK: - Recent sends

    /// Recent sends on a broker, newest first, with any replies paired to them.
    public func recentSends(for id: UUID) -> [SentMessage] {
        recentSendLogs[id]?.sends ?? []
    }

    public func latestSend(for id: UUID) -> SentMessage? {
        recentSendLogs[id]?.latest
    }

    // MARK: - Subscriptions

    /// Adds a subscription to a profile, and subscribes immediately if connected.
    ///
    /// The filter is validated here rather than at the broker: an invalid wildcard makes
    /// most brokers close the connection, which is a confusing way to learn about a typo.
    public func addSubscription(filter: String, qos: QoS, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }) else { return }
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let subscription = Subscription(filter: trimmed, qos: qos)
        try subscription.validate()

        if let index = profile.subscriptions.firstIndex(where: { $0.filter == trimmed }) {
            // Subscribing twice to the same filter means the broker sends everything twice.
            profile.subscriptions[index].qos = qos
            profile.subscriptions[index].isMuted = false
            profile.subscriptions[index].isPaused = false
        } else {
            profile.subscriptions.append(subscription)
        }
        try save(profile, password: nil)
        applySubscriptions(on: id)
    }

    /// Changes a subscription's filter or QoS.
    ///
    /// A changed filter is unsubscribed at the broker before the new one is sent:
    /// subscribing to the new filter alone would leave the old one delivering.
    public func updateSubscription(_ subscription: Subscription, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }) else { return }
        var updated = subscription
        updated.filter = subscription.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        try updated.validate()

        guard let index = profile.subscriptions.firstIndex(where: { $0.id == updated.id }) else { return }
        if profile.subscriptions.contains(where: { $0.id != updated.id && $0.filter == updated.filter }) {
            // Two entries for one filter would make the broker deliver everything twice.
            throw SubscriptionError.duplicateFilter
        }
        let previousFilter = profile.subscriptions[index].filter
        profile.subscriptions[index] = updated
        try save(profile, password: nil)

        guard let connection = connections[id], state(for: id).isConnected else { return }
        Task {
            if previousFilter != updated.filter {
                await connection.unsubscribe(from: [previousFilter])
            }
            await subscribe(id)
        }
    }

    /// Removes a subscription and tells the broker to stop sending it.
    public func deleteSubscription(_ subscriptionID: UUID, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }),
              let subscription = profile.subscriptions.first(where: { $0.id == subscriptionID })
        else { return }

        profile.subscriptions.removeAll { $0.id == subscriptionID }
        try save(profile, password: nil)

        if let connection = connections[id] {
            Task {
                await connection.unsubscribe(from: [subscription.filter])
                await refresh(id)
            }
        }
    }

    /// Muting hides a filter's messages without unsubscribing, so nothing is missed while
    /// it is quiet — and unmuting needs no round trip to the broker.
    public func setSubscriptionMuted(_ muted: Bool, id subscriptionID: UUID, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }),
              let index = profile.subscriptions.firstIndex(where: { $0.id == subscriptionID })
        else { return }

        profile.subscriptions[index].isMuted = muted
        try save(profile, password: nil)
    }

    /// Pausing unsubscribes at the broker but keeps the filter, so it can be resumed with
    /// one click instead of being typed again. Unlike muting, nothing arrives while paused.
    public func setSubscriptionPaused(_ paused: Bool, id subscriptionID: UUID, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }),
              let index = profile.subscriptions.firstIndex(where: { $0.id == subscriptionID })
        else { return }

        profile.subscriptions[index].isPaused = paused
        let subscription = profile.subscriptions[index]
        try save(profile, password: nil)

        guard let connection = connections[id], state(for: id).isConnected else { return }
        Task {
            if paused {
                await connection.unsubscribe(from: [subscription.filter])
            } else {
                do {
                    try await connection.subscribe([subscription])
                } catch {
                    lastError = error.localizedDescription
                }
            }
            await refresh(id)
        }
    }

    /// Re-applies a profile's subscriptions to its live connection, if any.
    private func applySubscriptions(on id: UUID) {
        guard connections[id] != nil, state(for: id).isConnected else { return }
        Task { await subscribe(id) }
    }

    // MARK: - Saved messages

    public func savedPublishes(for id: UUID) -> [SavedPublish] {
        profiles.first { $0.id == id }?.savedPublishes ?? []
    }

    /// Adds or replaces a named message on a profile, persisting it with the profile.
    public func saveMessage(_ message: SavedPublish, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }) else { return }
        if let index = profile.savedPublishes.firstIndex(where: { $0.id == message.id }) {
            profile.savedPublishes[index] = message
        } else {
            profile.savedPublishes.append(message)
        }
        try save(profile, password: nil)
    }

    public func deleteMessage(_ messageID: UUID, on id: UUID) throws {
        guard var profile = profiles.first(where: { $0.id == id }) else { return }
        profile.savedPublishes.removeAll { $0.id == messageID }
        try save(profile, password: nil)
    }

    /// Clears a retained value. Changes broker state, so the UI confirms before calling.
    public func clearRetained(topic: String, on id: UUID) async {
        guard let connection = connections[id] else {
            lastError = "Not connected"
            return
        }
        do {
            try await connection.clearRetained(topic: topic)
        } catch {
            lastError = error.localizedDescription
        }
        await refresh(id)
    }

    // MARK: - Internals

    /// Watches a connection for changes.
    ///
    /// The stream items are treated as triggers, not as the data: each one causes a
    /// re-read of the actor's own state and event log. Mirroring the stream instead meant
    /// losing everything emitted before the subscribing Task had registered — which is
    /// every event of the connect that started it, so the UI showed an idle broker that
    /// was in fact connected. Re-reading is also idempotent, so a trigger arriving during
    /// a refresh cannot duplicate an event.
    private func observe(_ connection: BrokerConnection, id: UUID) {
        let stateTask = Task { [weak self] in
            for await _ in await connection.states() {
                await self?.refresh(id)
            }
        }
        let eventTask = Task { [weak self] in
            for await _ in await connection.events() {
                await self?.refresh(id)
            }
        }
        observers[id] = [stateTask, eventTask]
    }

    /// Copies a connection's authoritative state and event log into the model.
    private func refresh(_ id: UUID) async {
        guard let connection = connections[id] else { return }
        let state = await connection.state
        let log = await connection.eventLog
        states[id] = state
        eventLogs[id] = log
    }

    /// Carries store updates to the UI at most once per frame, however fast messages
    /// arrive.
    private func startCoalescing(_ connection: BrokerConnection, id: UUID) {
        let coalescer = Coalescer(store: connection.store) { [weak self] update in
            Task { @MainActor in
                self?.ingestStatistics[id] = update.statistics
                self?.ingestRates[id] = update.messagesPerSecond
            }
        }
        coalescers[id] = coalescer
        coalescer.start()
        // Show zeroes immediately rather than an empty space until the first message.
        ingestStatistics[id] = connection.store.statistics
        ingestRates[id] = 0
    }

    /// Replies are few, so each batch hops to the main actor directly rather than
    /// waiting for the frame drain, which skips its work while the stream is paused.
    private func watchReplies(_ connection: BrokerConnection, id: UUID) {
        let replies = connection.replies
        replies.setOnChange { [weak self, weak replies] in
            Task { @MainActor in
                guard let replies else { return }
                self?.recentSendLogs[id] = replies.snapshot()
            }
        }
    }

    private func tearDown(_ id: UUID) {
        observers[id]?.forEach { $0.cancel() }
        observers[id] = nil
        coalescers[id]?.stop()
        coalescers[id] = nil
        ingestStatistics[id] = nil
        ingestRates[id] = nil
        states[id] = nil
        eventLogs[id] = nil
        drafts[id] = nil
        recentSendLogs[id] = nil
        if let connection = connections.removeValue(forKey: id) {
            Task { await connection.disconnect() }
        }
    }

    private func startWatchingNetwork() {
        networkMonitor.start { [weak self] satisfied in
            Task { @MainActor in
                guard let self else { return }
                for connection in self.connections.values {
                    await connection.networkPathChanged(satisfied: satisfied)
                }
            }
        }
    }
}
