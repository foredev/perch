import Foundation
import Testing
@testable import PerchCore

private struct StubNetworkMonitor: NetworkPathMonitoring {
    func start(onChange: @escaping @Sendable (Bool) -> Void) {}
    func stop() {}
}

@Suite @MainActor final class AppModelPublishTests {
    let directory: URL
    let model: AppModel

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: InMemorySecretStore(),
            networkMonitor: StubNetworkMonitor()
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func eachBrokerKeepsItsOwnDraft() throws {
        let first = BrokerProfile(name: "first", host: "a")
        let second = BrokerProfile(name: "second", host: "b")
        try model.save(first, password: nil)
        try model.save(second, password: nil)

        var draft = model.draft(for: first.id)
        draft.topic = "devices/unit-7/cmd"
        model.setDraft(draft, for: first.id)

        // Switching brokers must never carry a half-written message along.
        #expect(model.draft(for: second.id).isBlank)
        #expect(model.draft(for: first.id).topic == "devices/unit-7/cmd")
    }

    @Test func deletingABrokerDropsItsDraft() throws {
        let profile = BrokerProfile(name: "gone", host: "a")
        try model.save(profile, password: nil)
        model.setDraftTopic("a/b", for: profile.id)

        try model.delete(profile.id)

        #expect(model.draft(for: profile.id).isBlank)
    }

    @Test func publishToThisTopicKeepsThePayload() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        model.setDraft(PublishDraft(topic: "old", input: PayloadInput(format: .text, text: "on")), for: profile.id)

        model.setDraftTopic("devices/unit-7/set", for: profile.id)

        #expect(model.draft(for: profile.id).topic == "devices/unit-7/set")
        #expect(model.draft(for: profile.id).input.text == "on")
    }

    @Test func publishToThisTopicDetachesALoadedCommand() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        let reboot = SavedPublish(name: "reboot", topic: "devices/{device}/cmd", payload: Data("go".utf8))
        try model.saveMessage(reboot, on: profile.id)
        model.loadCommand(reboot, for: profile.id)

        model.setDraftTopic("devices/unit-7/cmd", for: profile.id)

        // Update would otherwise overwrite the command's template with one device.
        let draft = model.draft(for: profile.id)
        #expect(draft.commandID == nil)
        #expect(draft.commandName.isEmpty)
        #expect(draft.input.text == "go")
    }

    @Test func publishToTheSameTopicKeepsTheLoadedCommand() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        let off = SavedPublish(name: "off", topic: "devices/unit-7/cmd", payload: Data("off".utf8))
        model.loadCommand(off, for: profile.id)

        model.setDraftTopic("devices/unit-7/cmd", for: profile.id)

        #expect(model.draft(for: profile.id).commandID == off.id)
    }

    @Test func onMQTT311TheResponseTopicAsksForNothing() throws {
        let profile = BrokerProfile(name: "old", host: "a", version: .v3_1_1)
        try model.save(profile, password: nil)
        var properties = MessageProperties()
        properties.responseTopic = "replies/{device}"
        let ping = SavedPublish(name: "ping", topic: "devices/unit-7/cmd", payload: Data("ping".utf8), properties: properties)
        try model.saveMessage(ping, on: profile.id)

        model.loadCommand(ping, for: profile.id)
        let draft = model.draft(for: profile.id)

        // 3.1.1 never sends the response topic, so its placeholder cannot be required.
        #expect(draft.placeholderNames.isEmpty)
        #expect(draft.validationError == nil)
        #expect(try draft.makeOutgoing().properties.responseTopic == nil)
        #expect(model.commands(fitting: "devices/unit-7", on: profile.id).map(\.command.name) == ["ping"])
        // Kept for saving, so the command still works on an MQTT 5 broker.
        #expect(draft.properties.responseTopic == "replies/{device}")
    }

    @Test func onMQTT5TheResponseTopicsPlaceholdersCount() throws {
        let profile = BrokerProfile(name: "new", host: "a", version: .v5)
        try model.save(profile, password: nil)
        var properties = MessageProperties()
        properties.responseTopic = "replies/{device}"
        let ping = SavedPublish(name: "ping", topic: "devices/unit-7/cmd", payload: Data("ping".utf8), properties: properties)
        try model.saveMessage(ping, on: profile.id)

        model.loadCommand(ping, for: profile.id)

        #expect(model.draft(for: profile.id).placeholderNames == ["device"])
        #expect(model.commands(fitting: "devices/unit-7", on: profile.id).isEmpty)
    }

    @Test func anInvalidResponseTopicDoesNotBlockA311Draft() throws {
        let profile = BrokerProfile(name: "old", host: "a", version: .v3_1_1)
        try model.save(profile, password: nil)
        var draft = PublishDraft(topic: "devices/unit-7/cmd", input: PayloadInput(format: .text, text: "go"))
        draft.properties.responseTopic = "replies/+"
        draft.commandName = "go"
        model.setDraft(draft, for: profile.id)

        // The field that could fix it is not shown on 3.1.1.
        #expect(model.draft(for: profile.id).validationError == nil)
        #expect(model.draft(for: profile.id).saveValidationError == nil)
    }

    @Test func selectingATreeTopicFillsTheDraftsPlaceholders() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        model.setDraftTopic("devices/{device}/cmd", for: profile.id)

        model.fillDraftPlaceholders(fromTopic: "devices/unit-7/status", for: profile.id)

        #expect(model.draft(for: profile.id).placeholderValues == ["device": "unit-7"])
        #expect(model.draft(for: profile.id).resolvedTopic == "devices/unit-7/cmd")
    }

    @Test func loadingACommandFillsWhatTheTopicReveals() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        let command = SavedPublish(name: "reboot", topic: "devices/{device}/cmd", payload: Data("go".utf8))

        model.loadCommand(command, fillingFrom: "devices/unit-7", for: profile.id)

        let draft = model.draft(for: profile.id)
        #expect(draft.commandID == command.id)
        #expect(draft.resolvedTopic == "devices/unit-7/cmd")
    }

    @Test func commandsThatFitATopicComeWithTheirValues() throws {
        let profile = BrokerProfile(name: "local", host: "a")
        try model.save(profile, password: nil)
        let reboot = SavedPublish(name: "reboot", topic: "devices/{device}/cmd", payload: Data("reboot".utf8))
        let dim = SavedPublish(name: "dim", topic: "devices/{device}/cmd", payload: Data(#"{"level":{level}}"#.utf8))
        let fixed = SavedPublish(name: "all off", topic: "devices/all/cmd", payload: Data("off".utf8))
        let elsewhere = SavedPublish(name: "calibrate", topic: "sensors/{sensor}/cmd", payload: Data())
        for command in [reboot, dim, fixed, elsewhere] {
            try model.saveMessage(command, on: profile.id)
        }

        let fits = model.commands(fitting: "devices/unit-7/status", on: profile.id)

        #expect(fits.map(\.command.name) == ["reboot"])
        #expect(fits.first?.values == ["device": "unit-7"])
        #expect(model.commands(fitting: "devices", on: profile.id).map(\.command.name) == ["all off"])
    }

    @Test func sendingWhileDisconnectedSaysSoAndLogsNothing() async throws {
        let profile = BrokerProfile(name: "idle", host: "a")
        try model.save(profile, password: nil)

        let error = await model.publish(PublishDraft(topic: "a", input: PayloadInput()), on: profile.id)

        #expect(error == "Not connected")
        #expect(model.recentSends(for: profile.id).isEmpty)
        #expect(model.latestSend(for: profile.id) == nil)
    }

    @Test func publishingASavedCommandWithUnfilledPlaceholdersIsRefused() async throws {
        let profile = BrokerProfile(name: "dead", host: "127.0.0.1", port: 1, connectTimeout: 0.2)
        try model.save(profile, password: nil)
        await model.connect(profile.id)
        defer { Task { await model.disconnect(profile.id) } }
        let command = SavedPublish(name: "reboot", topic: "devices/{device}/cmd", payload: Data())

        let error = await model.publishSaved(command, on: profile.id)

        // Sending `{device}` literally would reach no device and look like it worked.
        #expect(error == "Fill in {device}")
    }

    @Test func profilesWrittenBeforeCommandsExistedStillLoad() throws {
        // The shape of a saved message from the release before commands: commands are
        // the same records, so nothing about the file may have to change.
        let id = UUID()
        let json = """
        {"folders":[],"profiles":[{"id":"\(id.uuidString)","name":"old","transport":"tcp",\
        "host":"localhost","port":1883,"clientID":"perch-1","version":"3.1.1","cleanStart":true,\
        "keepAlive":60,"connectTimeout":10,"webSocketPath":"/mqtt","subscriptions":[],\
        "savedPublishes":[{"id":"\(UUID().uuidString)","name":"reboot","topic":"devices/unit-7/cmd",\
        "payload":"Z28=","qos":1,"retain":false,"properties":{"userProperties":[]}}]}]}
        """
        try Data(json.utf8).write(to: directory.appendingPathComponent("profiles.json"))

        let reloaded = AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: InMemorySecretStore(),
            networkMonitor: StubNetworkMonitor()
        )

        let command = try #require(reloaded.savedPublishes(for: id).first)
        #expect(command.payload == Data("go".utf8))
        #expect(command.values(fitting: "devices/unit-7") == [:])
    }
}
