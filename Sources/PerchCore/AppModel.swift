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
        guard let connection = connections[id] else {
            lastError = "Not connected"
            return
        }
        do {
            try await connection.publish(publish)
        } catch {
            lastError = error.localizedDescription
        }
        await refresh(id)
    }

    /// Sends a composed draft. Returns the error text on failure so the panel can show it.
    @discardableResult
    public func publish(_ draft: PublishDraft, on id: UUID) async -> String? {
        guard let connection = connections[id] else { return "Not connected" }
        defer { Task { await refresh(id) } }
        do {
            try await connection.publish(draft.makeSavedPublish(name: "ad hoc"))
            return nil
        } catch {
            let message = error.localizedDescription
            lastError = message
            return message
        }
    }

    /// Re-fires a saved message as it was stored.
    @discardableResult
    public func publishSaved(_ message: SavedPublish, on id: UUID) async -> String? {
        guard let connection = connections[id] else { return "Not connected" }
        defer { Task { await refresh(id) } }
        do {
            try await connection.publish(message)
            return nil
        } catch {
            let text = error.localizedDescription
            lastError = text
            return text
        }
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

    private func tearDown(_ id: UUID) {
        observers[id]?.forEach { $0.cancel() }
        observers[id] = nil
        coalescers[id]?.stop()
        coalescers[id] = nil
        ingestStatistics[id] = nil
        ingestRates[id] = nil
        states[id] = nil
        eventLogs[id] = nil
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
