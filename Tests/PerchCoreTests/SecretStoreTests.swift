import Foundation
import Testing
@testable import PerchCore

@Suite struct InMemorySecretStoreTests {
    let profileID = UUID()

    @Test func storedSecretIsReadBack() throws {
        let store = InMemorySecretStore()
        let key = SecretKey(profileID: profileID, kind: .password)

        try store.setSecret("hunter2", for: key)

        #expect(try store.secret(for: key) == "hunter2")
    }

    @Test func missingSecretReturnsNil() throws {
        let store = InMemorySecretStore()

        let secret = try store.secret(for: SecretKey(profileID: profileID, kind: .password))

        #expect(secret == nil)
    }

    @Test func settingNilDeletesSecret() throws {
        let store = InMemorySecretStore()
        let key = SecretKey(profileID: profileID, kind: .password)
        try store.setSecret("hunter2", for: key)

        try store.setSecret(nil, for: key)

        #expect(try store.secret(for: key) == nil)
    }

    @Test func secretsAreScopedPerProfileAndKind() throws {
        let store = InMemorySecretStore()
        let password = SecretKey(profileID: profileID, kind: .password)
        let passphrase = SecretKey(profileID: profileID, kind: .keyPassphrase)
        let otherProfile = SecretKey(profileID: UUID(), kind: .password)

        try store.setSecret("pw", for: password)
        try store.setSecret("pp", for: passphrase)
        try store.setSecret("other", for: otherProfile)

        #expect(try store.secret(for: password) == "pw")
        #expect(try store.secret(for: passphrase) == "pp")
        #expect(try store.secret(for: otherProfile) == "other")
    }

    @Test func overwritingReplacesTheValue() throws {
        let store = InMemorySecretStore()
        let key = SecretKey(profileID: profileID, kind: .password)

        try store.setSecret("old", for: key)
        try store.setSecret("new", for: key)

        #expect(try store.secret(for: key) == "new")
    }
}

/// The load-bearing guarantee of the whole design: profiles are safe to read and share.
@Suite final class SecretsNeverReachDiskTests: Sendable {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func profileJSONNeverContainsSecrets() throws {
        let profileStore = ProfileStore(directory: directory)
        let secretStore = InMemorySecretStore()
        let profile = BrokerProfile(
            name: "Fore prod",
            transport: .tls,
            host: "mqtt.example.com",
            username: "admin",
            tls: TLSConfig(clientCertificatePath: "/tmp/client.pem", clientKeyPath: "/tmp/client.key")
        )
        try secretStore.setSecret("hunter2", for: SecretKey(profileID: profile.id, kind: .password))
        try secretStore.setSecret("keyphrase-s3cret", for: SecretKey(profileID: profile.id, kind: .keyPassphrase))

        try profileStore.save([profile])

        let text = try String(contentsOf: profileStore.fileURL, encoding: .utf8)
        #expect(!text.contains("hunter2"))
        #expect(!text.contains("keyphrase-s3cret"))
        // The non-secret parts are expected to be there.
        #expect(text.contains("admin"))
        #expect(text.contains("mqtt.example.com"))
    }
}

/// The App Store build and dev builds share one Mac, so they must never share passwords.
@Suite struct KeychainServiceTests {
    @Test func theStoreBuildKeepsTheServiceExistingPasswordsLiveUnder() {
        #expect(KeychainSecretStore.defaultService(forBundleIdentifier: "dev.fore.perch") == "dev.fore.Perch")
    }

    @Test func theDevBuildUsesItsOwnService() {
        #expect(KeychainSecretStore.defaultService(forBundleIdentifier: "dev.fore.perch.dev") == "dev.fore.Perch.dev")
    }

    @Test func anUnbundledRunCountsAsADevBuild() {
        // `make run` has no bundle, so Bundle.main.bundleIdentifier is nil.
        #expect(KeychainSecretStore.defaultService(forBundleIdentifier: nil) == "dev.fore.Perch.dev")
    }

    @Test(arguments: ["dev.fore.perch.bundletest", "dev.fore.Perch", "DEV.FORE.PERCH", "dev.fore.perch ", ""])
    func anyOtherBundleIDCountsAsADevBuild(_ bundleID: String) {
        #expect(KeychainSecretStore.defaultService(forBundleIdentifier: bundleID) == "dev.fore.Perch.dev")
    }

    @Test func theTwoServicesDiffer() {
        #expect(KeychainSecretStore.storeService != KeychainSecretStore.developmentService)
    }

    @Test func theDefaultFollowsThisProcess() {
        // The test runner is not the App Store bundle, so it must never get the store service.
        #expect(KeychainSecretStore().service == "dev.fore.Perch.dev")
    }
}

@Suite struct KeychainSecretStoreTests {
    /// Uses a dedicated service name so a failing test can never touch real credentials.
    let store = KeychainSecretStore(service: "dev.fore.Perch.tests")

    @Test func keychainRoundTripsAndDeletes() throws {
        let key = SecretKey(profileID: UUID(), kind: .password)
        defer { try? store.setSecret(nil, for: key) }

        do {
            try store.setSecret("hunter2", for: key)
        } catch let error as SecretStoreError {
            // Sandboxed or headless environments have no usable Keychain; that is not a failure.
            withKnownIssue("Keychain unavailable: \(error)") { Issue.record("skipped") }
            return
        }

        #expect(try store.secret(for: key) == "hunter2")

        try store.setSecret(nil, for: key)
        #expect(try store.secret(for: key) == nil)
    }
}
