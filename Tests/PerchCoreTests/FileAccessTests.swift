import Foundation
import NIOSSL
import Testing
@testable import PerchCore

/// Stands in for the sandbox: every read fails with the error it is given.
private struct FailingReader: FileReading {
    let error: any Error & Sendable

    func contents(of reference: FileReference) throws -> Data {
        throw error
    }
}

/// Serves fixed bytes per path, or a given error for a path, and records what it was asked
/// for, to prove the bookmark reaches the reader.
private final class RecordingReader: FileReading, @unchecked Sendable {
    private let lock = NSLock()
    private let files: [String: Data]
    private let errors: [String: any Error & Sendable]
    private var seen: [FileReference] = []
    var requests: [FileReference] { lock.withLock { seen } }

    init(files: [String: Data], errors: [String: any Error & Sendable] = [:]) {
        self.files = files
        self.errors = errors
    }

    func contents(of reference: FileReference) throws -> Data {
        lock.withLock { seen.append(reference) }
        if let error = errors[reference.path] { throw error }
        guard let data = files[reference.path] else { throw FileAccessError.notFound(path: reference.path) }
        return data
    }
}

@Suite struct TLSConfigBookmarkTests {
    @Test func profilesJSONWithoutBookmarksStillDecodes() throws {
        // The shape every profiles.json had before the sandbox. It must open unchanged.
        let json = Data("""
        {
          "id": "5B8E1F9C-0000-4000-8000-000000000001",
          "name": "legacy",
          "host": "mqtt.example.com",
          "transport": "tls",
          "tls": {
            "caCertificatePath": "/certs/ca.pem",
            "clientCertificatePath": "/certs/client.pem",
            "clientKeyPath": "/certs/client.key",
            "allowUntrusted": false
          }
        }
        """.utf8)

        let profile = try JSONDecoder().decode(BrokerProfile.self, from: json)

        #expect(profile.tls?.caCertificatePath == "/certs/ca.pem")
        #expect(profile.tls?.caCertificateBookmark == nil)
        #expect(profile.tls?.clientCertificateBookmark == nil)
        #expect(profile.tls?.clientKeyBookmark == nil)
        #expect(profile.tls?.usesMutualTLS == true)
    }

    @Test func aTLSBlockWithoutAllowUntrustedDecodesAsVerified() throws {
        let json = Data(#"{ "caCertificatePath": "/certs/ca.pem" }"#.utf8)

        let tls = try JSONDecoder().decode(TLSConfig.self, from: json)

        #expect(tls.allowUntrusted == false)
        #expect(tls.caCertificatePath == "/certs/ca.pem")
    }

    @Test func bookmarksRoundTripThroughJSON() throws {
        let profile = BrokerProfile(
            name: "sandboxed",
            transport: .tls,
            host: "mqtt.example.com",
            tls: TLSConfig(
                caCertificatePath: "/certs/ca.pem",
                caCertificateBookmark: Data([1, 2, 3]),
                clientCertificatePath: "/certs/client.pem",
                clientCertificateBookmark: Data([4, 5]),
                clientKeyPath: "/certs/client.key",
                clientKeyBookmark: Data([6])
            )
        )

        let decoded = try JSONDecoder().decode(BrokerProfile.self, from: try JSONEncoder().encode(profile))

        #expect(decoded == profile)
        #expect(decoded.tls?[.clientKey] == FileReference(path: "/certs/client.key", bookmark: Data([6])))
    }

    @Test func aProfileWithoutBookmarksWritesNoBookmarkKeys() throws {
        // Unsandboxed builds should keep producing the JSON they always did.
        let tls = TLSConfig(caCertificatePath: "/certs/ca.pem")

        let json = String(decoding: try JSONEncoder().encode(tls), as: UTF8.self)

        #expect(!json.contains("Bookmark"))
    }

    @Test func settingAFileSetsPathAndBookmarkTogether() {
        var tls = TLSConfig()

        tls[.clientCertificate] = FileReference(path: "/certs/client.pem", bookmark: Data([9]))

        #expect(tls.clientCertificatePath == "/certs/client.pem")
        #expect(tls.clientCertificateBookmark == Data([9]))
        #expect(tls.caCertificatePath == nil)
    }

    @Test func clearingAFileDropsItsBookmarkToo() {
        var tls = TLSConfig(caCertificatePath: "/certs/ca.pem", caCertificateBookmark: Data([1]))

        tls[.caCertificate] = nil

        #expect(tls.caCertificatePath == nil)
        #expect(tls.caCertificateBookmark == nil)
        #expect(tls.isEmpty)
    }

    @Test func anEmptyPathClearsTheFile() {
        var tls = TLSConfig(caCertificatePath: "/certs/ca.pem", caCertificateBookmark: Data([1]))

        tls[.caCertificate] = FileReference(path: "", bookmark: Data([1]))

        #expect(tls[.caCertificate] == nil)
        #expect(tls.caCertificateBookmark == nil)
    }

    @Test func aPathWithoutABookmarkNeedsChoosingAgain() {
        // Profiles saved before the sandbox: the editor flags these files.
        let tls = TLSConfig(caCertificatePath: "/certs/ca.pem", caCertificateBookmark: Data([1]),
                            clientKeyPath: "/certs/client.key")

        #expect(tls[.caCertificate]?.needsBookmark == false)
        #expect(tls[.clientKey]?.needsBookmark == true)
        #expect(tls[.clientCertificate] == nil)
    }

    @Test func isEmptyReflectsFilesAndVerification() {
        #expect(TLSConfig().isEmpty)
        #expect(!TLSConfig(allowUntrusted: true).isEmpty)
        #expect(!TLSConfig(clientKeyPath: "/k").isEmpty)
    }
}

@Suite struct FileAccessErrorTests {
    @Test func cocoaNoPermissionIsAPermissionError() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)

        #expect(FileAccessError.classify(error, path: "/c/ca.pem") == .permissionDenied(path: "/c/ca.pem"))
    }

    @Test func posixEPERMAndEACCESArePermissionErrors() {
        for code in [EPERM, EACCES] {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            #expect(FileAccessError.isPermissionDenied(error))
        }
    }

    @Test func aWrappedPOSIXErrorIsFound() {
        // Foundation often reports a generic Cocoa error with the POSIX cause underneath.
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: posix])

        #expect(FileAccessError.isPermissionDenied(wrapped))
    }

    @Test func aMissingFileIsNotAPermissionError() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)

        #expect(!FileAccessError.isPermissionDenied(error))
        #expect(FileAccessError.classify(error, path: "/x") == .notFound(path: "/x"))
    }

    @Test func somethingElseIsUnreadable() {
        let error = NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)

        guard case .unreadable(path: "/x", reason: _) = FileAccessError.classify(error, path: "/x") else {
            Issue.record("expected an unreadable classification")
            return
        }
    }
}

@Suite final class SecurityScopedFileReaderTests: @unchecked Sendable {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PerchFileAccess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func readsThePlainPathWhenThereIsNoBookmark() throws {
        let url = directory.appendingPathComponent("plain.pem")
        try Data("hello".utf8).write(to: url)

        let data = try SecurityScopedFileReader().contents(of: FileReference(path: url.path))

        #expect(data == Data("hello".utf8))
    }

    @Test func readsThroughABookmark() throws {
        let url = directory.appendingPathComponent("chosen.pem")
        try Data("chosen".utf8).write(to: url)
        let reference = FileReference.chosen(url)

        #expect(reference.path == url.path)
        #expect(reference.bookmark != nil)
        #expect(try SecurityScopedFileReader().contents(of: reference) == Data("chosen".utf8))
    }

    @Test func theBookmarkIsWhatFindsTheFile() throws {
        // A bookmark follows its file when it moves, and the old path then leads nowhere.
        // So the only way this read succeeds is through the bookmark: with the path
        // fallback alone it would fail as missing.
        let original = directory.appendingPathComponent("before.pem")
        try Data("moved".utf8).write(to: original)
        let reference = FileReference.chosen(original)
        try #require(reference.bookmark != nil)

        try FileManager.default.moveItem(at: original, to: directory.appendingPathComponent("after.pem"))
        #expect(!FileManager.default.fileExists(atPath: original.path))

        let stored = FileReference(path: original.path, bookmark: reference.bookmark)
        #expect(try SecurityScopedFileReader().contents(of: stored) == Data("moved".utf8))
    }

    @Test func aBookmarkThatDoesNotResolveFallsBackToThePath() throws {
        // Outside the sandbox the path still works, so a broken bookmark is no reason to fail.
        let url = directory.appendingPathComponent("fallback.pem")
        try Data("fallback".utf8).write(to: url)
        let reference = FileReference(path: url.path, bookmark: Data("not a bookmark".utf8))

        #expect(try SecurityScopedFileReader().contents(of: reference) == Data("fallback".utf8))
    }

    @Test func aMissingFileIsReportedAsMissing() {
        let path = directory.appendingPathComponent("gone.pem").path

        #expect(throws: FileAccessError.notFound(path: path)) {
            try SecurityScopedFileReader().contents(of: FileReference(path: path))
        }
    }

    // Root reads a file whatever its mode, so these permission tests mean nothing there.
    @Test(.enabled(if: getuid() != 0, "chmod 000 does not stop root from reading"))
    func anUnreadableFileIsReportedAsAPermissionError() throws {
        // A file with no read permission fails the same way the sandbox does, which lets
        // the classification be tested without a sandbox.
        let url = directory.appendingPathComponent("locked.pem")
        try Data("secret".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }

        #expect(throws: FileAccessError.permissionDenied(path: url.path)) {
            try SecurityScopedFileReader().contents(of: FileReference(path: url.path))
        }
    }

    @Test func aBookmarkCannotBeMadeForANonexistentFile() {
        // The helper must return nil rather than throw or crash.
        let url = directory.appendingPathComponent("never-existed.pem")

        #expect(FileReference.securityScopedBookmark(for: url) == nil)
        #expect(FileReference.chosen(url).needsBookmark)
    }

    @Test func displayNameIsTheFileName() {
        #expect(FileReference(path: "/Users/me/certs/ca.pem").displayName == "ca.pem")
    }
}

@Suite final class TLSFileAccessTests: @unchecked Sendable {
    let certificates: TestCertificates

    init() throws {
        certificates = try TestCertificates()
    }

    deinit {
        certificates.cleanUp()
    }

    @Test func aPermissionErrorAsksForTheFileToBeChosenAgain() {
        let tls = TLSConfig(caCertificatePath: "/Users/me/certs/ca.pem")
        let reader = FailingReader(error: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError))

        do {
            _ = try ClientConfiguration.tlsConfiguration(from: tls, files: reader)
            Issue.record("expected a permission failure")
        } catch let error as ClientConfigurationError {
            #expect(error == .needsPermission(path: "/Users/me/certs/ca.pem"))
            #expect(error.localizedDescription
                == "Perch needs permission to read ca.pem. Edit the broker and choose the file again.")
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func aPOSIXPermissionErrorOnTheKeyIsTheSameFailure() throws {
        // The certificate reads fine, so the failure must come from the key's own read.
        let certificate = try Data(contentsOf: certificates.clientCertificate)
        let tls = TLSConfig(clientCertificatePath: "/c/client.pem", clientKeyPath: "/c/client.key")
        let reader = RecordingReader(
            files: ["/c/client.pem": certificate],
            errors: ["/c/client.key": NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))]
        )

        #expect(throws: ClientConfigurationError.needsPermission(path: "/c/client.key")) {
            try ClientConfiguration.tlsConfiguration(from: tls, files: reader)
        }
    }

    @Test func aMissingFileIsDistinctFromAPermissionError() {
        let tls = TLSConfig(caCertificatePath: "/c/ca.pem")
        let reader = FailingReader(error: NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError))

        #expect(throws: ClientConfigurationError.missingFile(path: "/c/ca.pem")) {
            try ClientConfiguration.tlsConfiguration(from: tls, files: reader)
        }
    }

    @Test func aFileThatIsNotPEMIsReportedAsInvalid() {
        let tls = TLSConfig(caCertificatePath: "/c/ca.pem")
        let reader = RecordingReader(files: ["/c/ca.pem": Data("not a certificate".utf8)])

        do {
            _ = try ClientConfiguration.tlsConfiguration(from: tls, files: reader)
            Issue.record("expected an invalid certificate")
        } catch let error as ClientConfigurationError {
            guard case .invalidCertificate(path: "/c/ca.pem", underlying: _) = error else {
                Issue.record("expected invalidCertificate, got \(error)")
                return
            }
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func aKeyThatIsNotPEMIsReportedAsInvalid() throws {
        let certificate = try Data(contentsOf: certificates.clientCertificate)
        let tls = TLSConfig(clientCertificatePath: "/c/client.pem", clientKeyPath: "/c/client.key")
        let reader = RecordingReader(files: ["/c/client.pem": certificate, "/c/client.key": Data("nope".utf8)])

        do {
            _ = try ClientConfiguration.tlsConfiguration(from: tls, files: reader)
            Issue.record("expected an invalid key")
        } catch let error as ClientConfigurationError {
            guard case .invalidKey(path: "/c/client.key", underlying: _) = error else {
                Issue.record("expected invalidKey, got \(error)")
                return
            }
        }
    }

    @Test func bookmarksAreHandedToTheReader() throws {
        let ca = try Data(contentsOf: certificates.caCertificate)
        let tls = TLSConfig(caCertificatePath: "/c/ca.pem", caCertificateBookmark: Data([7]))
        let reader = RecordingReader(files: ["/c/ca.pem": ca])

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls, files: reader)

        #expect(reader.requests == [FileReference(path: "/c/ca.pem", bookmark: Data([7]))])
        guard case let .certificates(roots) = configuration.trustRoots else {
            Issue.record("expected explicit trust roots")
            return
        }
        #expect(roots.count == 1)
    }

    @Test func realPEMFilesStillLoadByPath() throws {
        // No bookmarks: the path fallback that unsandboxed builds and old profiles rely on.
        let tls = TLSConfig(
            caCertificatePath: certificates.caCertificate.path,
            clientCertificatePath: certificates.clientCertificate.path,
            clientKeyPath: certificates.clientKey.path
        )

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls)

        #expect(configuration.certificateChain.count == 1)
        #expect(configuration.privateKey != nil)
    }

    @Test func realPEMFilesLoadThroughBookmarks() throws {
        var tls = TLSConfig()
        tls[.caCertificate] = .chosen(certificates.caCertificate)
        tls[.clientCertificate] = .chosen(certificates.clientCertificate)
        tls[.clientKey] = .chosen(certificates.clientKey)
        #expect(TLSFile.allCases.allSatisfy { tls[$0]?.needsBookmark == false })

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls)

        #expect(configuration.certificateChain.count == 1)
        #expect(configuration.privateKey != nil)
    }

    @Test func thePermissionErrorReachesTheProfileConfiguration() {
        // The connection turns whatever `make` throws into its failure reason, so the
        // message must survive the whole path.
        let profile = BrokerProfile(
            name: "sandboxed",
            transport: .tls,
            host: "mqtt.example.com",
            tls: TLSConfig(caCertificatePath: "/c/ca.pem")
        )
        let reader = FailingReader(error: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)))

        #expect(throws: ClientConfigurationError.needsPermission(path: "/c/ca.pem")) {
            try ClientConfiguration.make(for: profile, password: nil, files: reader)
        }
    }
}
