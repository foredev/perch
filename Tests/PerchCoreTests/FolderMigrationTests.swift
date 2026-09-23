import Foundation
import Testing
@testable import PerchCore

/// Folders changed the shape of profiles.json from a bare array to an object. An existing
/// installation must open with every broker it had, so these tests hold the old shape.
@Suite final class FolderMigrationTests: Sendable {
    let directory: URL
    let store: ProfileStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ProfileStore(directory: directory)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Exactly what a pre-folders Perch wrote: a top-level array.
    private let legacyFile = """
    [
      {
        "cleanStart" : true,
        "clientID" : "perch-abc123def456",
        "connectTimeout" : 10,
        "host" : "mqtt.example.com",
        "id" : "3FB9A8B2-0E6A-4E84-9B4A-6E6A1F8C4A11",
        "keepAlive" : 60,
        "name" : "Fore prod",
        "port" : 8883,
        "savedPublishes" : [],
        "subscriptions" : [
          { "filter" : "fore/tele/#", "id" : "5C2E0C48-1C4D-4E5C-9E0B-4F2C7A1B3D22", "isMuted" : false, "qos" : 1 }
        ],
        "transport" : "tls",
        "username" : "fore",
        "version" : "5.0",
        "webSocketPath" : "/mqtt"
      }
    ]
    """

    @Test func aPreFoldersFileStillLoadsEveryBroker() throws {
        try Data(legacyFile.utf8).write(to: store.fileURL)

        let library = try store.loadLibrary()

        #expect(library.profiles.map(\.name) == ["Fore prod"])
        #expect(library.profiles.first?.host == "mqtt.example.com")
        #expect(library.profiles.first?.subscriptions.map(\.filter) == ["fore/tele/#"])
        // Nothing was filed, so everything is at the root.
        #expect(library.folders.isEmpty)
        #expect(library.profiles.first?.folderID == nil)
    }

    @Test func thePreFoldersFileIsRewrittenInTheNewerShapeOnTheNextSave() throws {
        try Data(legacyFile.utf8).write(to: store.fileURL)

        var library = try store.loadLibrary()
        let folder = library.addFolder(named: "Production")
        let broker = try #require(library.profiles.first)
        let moved = library.move(.profile(broker.id), into: folder.id)
        #expect(moved)
        try store.save(library)

        let reloaded = try store.loadLibrary()
        #expect(reloaded.folders.map(\.name) == ["Production"])
        #expect(reloaded.profiles(in: folder.id).map(\.name) == ["Fore prod"])
    }

    @Test func aFileWithNeitherShapeIsStillReportedRatherThanEmptied() throws {
        try Data("{ not json".utf8).write(to: store.fileURL)

        do {
            _ = try store.loadLibrary()
            Issue.record("expected a corrupt profiles.json to throw")
        } catch let error as ProfileStoreError {
            #expect(error.localizedDescription.contains("profiles.json"))
        }
    }

    @Test func anObjectMissingEitherKeyLoadsAsFarAsItGoes() throws {
        try Data("{ \"folders\": [] }".utf8).write(to: store.fileURL)

        #expect(try store.loadLibrary().isEmpty)
    }

    @Test func aRootOnlyLibraryWritesNoFolderKeysAtAll() throws {
        try store.save(ConnectionLibrary(profiles: [BrokerProfile(name: "local", host: "localhost")]))

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)

        // Grouping is opt-in all the way down to the file: a user who never makes a folder
        // gets the same profile records they had before, just inside the wrapper.
        #expect(!text.contains("folderID"))
        #expect(!text.contains("parentID"))
    }

    @Test func theFileStaysHumanReadable() throws {
        var library = ConnectionLibrary()
        let folder = library.addFolder(named: "Production")
        library.upsert(BrokerProfile(name: "fra", folderID: folder.id, host: "localhost"))
        try store.save(library)

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)

        #expect(text.contains("\n"))
        let folders = try #require(text.range(of: "\"folders\""))
        let profiles = try #require(text.range(of: "\"profiles\""))
        #expect(folders.lowerBound < profiles.lowerBound)
    }
}
