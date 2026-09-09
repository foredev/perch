import Foundation
import Testing
@testable import PerchCore

/// One throwaway directory per test: Swift Testing builds a fresh suite instance for each.
@Suite final class ProfileStoreTests: Sendable {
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

    @Test func savingThenLoadingReturnsSameProfiles() throws {
        let profiles = [
            BrokerProfile(name: "local mosquitto", host: "localhost"),
            BrokerProfile(name: "Fore prod", transport: .wss, host: "mqtt.example.com"),
        ]

        try store.save(profiles)
        let loaded = try store.load()

        #expect(loaded == profiles)
    }

    @Test func loadingFromEmptyDirectoryReturnsNoProfiles() throws {
        let loaded = try store.load()

        #expect(loaded.isEmpty)
    }

    @Test func loadingCorruptJSONThrowsErrorNamingTheFile() throws {
        try Data("{ not json".utf8).write(to: store.fileURL)

        // A corrupt file must be reported, never silently replaced with an empty list.
        do {
            _ = try store.load()
            Issue.record("expected a corrupt profiles.json to throw")
        } catch let error as ProfileStoreError {
            #expect(error.localizedDescription.contains("profiles.json"))
        }
    }

    @Test func savingCreatesMissingDirectory() throws {
        let nested = directory.appendingPathComponent("Application Support/Perch", isDirectory: true)
        let nestedStore = ProfileStore(directory: nested)

        try nestedStore.save([BrokerProfile(name: "local", host: "localhost")])

        #expect(FileManager.default.fileExists(atPath: nestedStore.fileURL.path))
    }

    @Test func savingReplacesPreviousContentsEntirely() throws {
        try store.save([
            BrokerProfile(name: "first", host: "a.example.com"),
            BrokerProfile(name: "second", host: "b.example.com"),
        ])

        try store.save([BrokerProfile(name: "only", host: "c.example.com")])

        let loaded = try store.load()
        #expect(loaded.count == 1)
        #expect(loaded.first?.name == "only")
    }

    @Test func savedFileIsHumanReadable() throws {
        try store.save([BrokerProfile(name: "readable", host: "localhost")])

        let text = try String(contentsOf: store.fileURL, encoding: .utf8)

        // Pretty-printed and key-sorted, so the file diffs cleanly in git.
        #expect(text.contains("\n"))
        let hostKey = try #require(text.range(of: "\"host\""))
        let nameKey = try #require(text.range(of: "\"name\""))
        #expect(hostKey.lowerBound < nameKey.lowerBound)
    }

    @Test func defaultDirectoryIsApplicationSupportPerch() {
        let defaultStore = ProfileStore()

        #expect(defaultStore.directory.path.hasSuffix("Application Support/Perch"))
        #expect(defaultStore.fileURL.lastPathComponent == "profiles.json")
    }
}
