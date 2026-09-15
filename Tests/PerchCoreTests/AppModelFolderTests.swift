import Foundation
import Testing
@testable import PerchCore

/// The real NWPathMonitor would fire during tests and trigger reconnects of its own.
private struct StubNetworkMonitor: NetworkPathMonitoring {
    func start(onChange: @escaping @Sendable (Bool) -> Void) {}
    func stop() {}
}

@Suite @MainActor final class AppModelFolderTests {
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
            networkMonitor: StubNetworkMonitor()
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func reopened() -> AppModel {
        AppModel(
            profileStore: ProfileStore(directory: directory),
            secrets: secrets,
            networkMonitor: StubNetworkMonitor()
        )
    }

    @Test func thereAreNoFoldersUntilOneIsMade() {
        #expect(model.folders.isEmpty)
        #expect(model.library.isEmpty)
    }

    @Test func aFolderSurvivesRelaunch() throws {
        let folder = model.addFolder(named: "Production")

        #expect(reopened().folders.map(\.id) == [folder.id])
    }

    @Test func filingABrokerSurvivesRelaunch() throws {
        let folder = model.addFolder(named: "Production")
        let broker = BrokerProfile(name: "fra", host: "localhost")
        try model.save(broker, password: nil)

        #expect(model.move(.profile(broker.id), into: folder.id))

        let reloaded = reopened()
        #expect(reloaded.folderID(for: broker.id) == folder.id)
        #expect(reloaded.library.profiles(in: folder.id).map(\.name) == ["fra"])
    }

    @Test func editingABrokerDoesNotUnfileIt() throws {
        let folder = model.addFolder(named: "Production")
        var broker = BrokerProfile(name: "fra", folderID: folder.id, host: "localhost")
        try model.save(broker, password: nil)

        broker.name = "mqtt-fra-1"
        try model.save(broker, password: nil)

        #expect(model.folderID(for: broker.id) == folder.id)
    }

    @Test func deletingAFolderKeepsItsBrokersAndTheirSecrets() throws {
        let folder = model.addFolder(named: "Production")
        let broker = BrokerProfile(name: "fra", folderID: folder.id, host: "localhost", username: "admin")
        try model.save(broker, password: "hunter2")

        model.deleteFolder(folder.id)

        #expect(model.folders.isEmpty)
        #expect(model.profiles.map(\.name) == ["fra"])
        #expect(try secrets.secret(for: SecretKey(profileID: broker.id, kind: .password)) == "hunter2")
    }

    @Test func deletingABrokerInAFolderLeavesTheFolderStanding() throws {
        let folder = model.addFolder(named: "Production")
        let broker = BrokerProfile(name: "fra", folderID: folder.id, host: "localhost")
        try model.save(broker, password: nil)

        try model.delete(broker.id)

        #expect(model.folders.map(\.id) == [folder.id])
        #expect(model.profiles.isEmpty)
    }

    @Test func selectionFollowsTheFirstBrokerOnScreenNotTheFirstOneAdded() throws {
        let folder = model.addFolder(named: "Production")
        let loose = BrokerProfile(name: "loose", host: "a")
        let filed = BrokerProfile(name: "filed", folderID: folder.id, host: "b")
        try model.save(loose, password: nil)
        try model.save(filed, password: nil)

        // The folder draws above the root-level brokers, so the filed one is what a fresh
        // window lands on.
        #expect(reopened().selectedProfileID == filed.id)
    }

    @Test func aRejectedMoveChangesNothing() throws {
        let production = model.addFolder(named: "Production")
        let eu = model.addFolder(named: "EU", in: production.id)

        #expect(model.move(.folder(production.id), into: eu.id) == false)

        #expect(model.library.folders(in: nil).map(\.id) == [production.id])
        #expect(model.library.folders(in: production.id).map(\.id) == [eu.id])
    }

    @Test func expansionSurvivesRelaunch() throws {
        let folder = model.addFolder(named: "Production")
        model.setFolder(folder.id, expanded: false)

        #expect(reopened().folders.first?.isExpanded == false)
    }

    @Test func renamingAFolderSurvivesRelaunch() throws {
        let folder = model.addFolder(named: "Prod")

        model.renameFolder(folder.id, to: "Production")

        #expect(reopened().folders.first?.name == "Production")
    }

    @Test func foldersAreInvisibleToConnecting() throws {
        // The whole feature is presentation. Nothing about a connection may depend on it.
        let folder = model.addFolder(named: "Production")
        let broker = BrokerProfile(
            name: "fra",
            folderID: folder.id,
            host: "localhost",
            subscriptions: [Subscription(filter: "fore/tele/#", qos: .atLeastOnce)]
        )
        try model.save(broker, password: nil)

        #expect(model.subscriptionsToApply(for: broker.id).map(\.filter) == ["fore/tele/#"])
        #expect(model.selectedProfile?.id == broker.id)
    }
}
