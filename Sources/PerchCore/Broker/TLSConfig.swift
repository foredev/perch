import Foundation

/// The three files a TLS configuration can point at, so the editor and the connection
/// can treat them uniformly.
public enum TLSFile: String, Sendable, CaseIterable, Equatable {
    case caCertificate
    case clientCertificate
    case clientKey

    public var label: String {
        switch self {
        case .caCertificate: "CA certificate"
        case .clientCertificate: "Client certificate"
        case .clientKey: "Client key"
        }
    }
}

/// TLS material for a profile. Passphrases live in the Keychain, never here.
///
/// Each file is stored as a path plus an optional security-scoped bookmark. The path is
/// what the user sees; the bookmark is what lets the sandboxed app open the file again
/// on a later launch. See `FileReference`.
public struct TLSConfig: Codable, Sendable, Equatable {
    /// Extra CA to trust, for brokers using a private or self-signed authority.
    public var caCertificatePath: String?
    public var caCertificateBookmark: Data?
    /// Client certificate and key for mutual TLS.
    public var clientCertificatePath: String?
    public var clientCertificateBookmark: Data?
    public var clientKeyPath: String?
    public var clientKeyBookmark: Data?
    /// Skips certificate verification entirely. Surfaced in the UI as a warning badge.
    public var allowUntrusted: Bool

    public init(
        caCertificatePath: String? = nil,
        caCertificateBookmark: Data? = nil,
        clientCertificatePath: String? = nil,
        clientCertificateBookmark: Data? = nil,
        clientKeyPath: String? = nil,
        clientKeyBookmark: Data? = nil,
        allowUntrusted: Bool = false
    ) {
        self.caCertificatePath = caCertificatePath
        self.caCertificateBookmark = caCertificateBookmark
        self.clientCertificatePath = clientCertificatePath
        self.clientCertificateBookmark = clientCertificateBookmark
        self.clientKeyPath = clientKeyPath
        self.clientKeyBookmark = clientKeyBookmark
        self.allowUntrusted = allowUntrusted
    }

    public var usesMutualTLS: Bool {
        clientCertificatePath != nil && clientKeyPath != nil
    }

    /// True when no file is set and verification is on, so the profile needs no TLS block.
    public var isEmpty: Bool {
        TLSFile.allCases.allSatisfy { self[$0] == nil } && !allowUntrusted
    }

    /// One file's path and bookmark together. Setting `nil` clears both, so a bookmark
    /// never outlives the path it belongs to.
    public subscript(file: TLSFile) -> FileReference? {
        get {
            let path: String?
            let bookmark: Data?
            switch file {
            case .caCertificate: (path, bookmark) = (caCertificatePath, caCertificateBookmark)
            case .clientCertificate: (path, bookmark) = (clientCertificatePath, clientCertificateBookmark)
            case .clientKey: (path, bookmark) = (clientKeyPath, clientKeyBookmark)
            }
            return path.map { FileReference(path: $0, bookmark: bookmark) }
        }
        set {
            // An empty path means no file, never a file called "", so it clears the
            // bookmark too.
            let reference = newValue?.path.isEmpty == false ? newValue : nil
            switch file {
            case .caCertificate:
                (caCertificatePath, caCertificateBookmark) = (reference?.path, reference?.bookmark)
            case .clientCertificate:
                (clientCertificatePath, clientCertificateBookmark) = (reference?.path, reference?.bookmark)
            case .clientKey:
                (clientKeyPath, clientKeyBookmark) = (reference?.path, reference?.bookmark)
            }
        }
    }
}

// Hand-written decoding so profiles.json written before bookmarks existed still loads.
// Encoding stays synthesized, which omits nil bookmarks, so an unsandboxed profile writes
// the JSON it always did.
extension TLSConfig {
    private enum CodingKeys: String, CodingKey {
        case caCertificatePath, caCertificateBookmark
        case clientCertificatePath, clientCertificateBookmark
        case clientKeyPath, clientKeyBookmark
        case allowUntrusted
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            caCertificatePath: try container.decodeIfPresent(String.self, forKey: .caCertificatePath),
            caCertificateBookmark: try container.decodeIfPresent(Data.self, forKey: .caCertificateBookmark),
            clientCertificatePath: try container.decodeIfPresent(String.self, forKey: .clientCertificatePath),
            clientCertificateBookmark: try container.decodeIfPresent(Data.self, forKey: .clientCertificateBookmark),
            clientKeyPath: try container.decodeIfPresent(String.self, forKey: .clientKeyPath),
            clientKeyBookmark: try container.decodeIfPresent(Data.self, forKey: .clientKeyBookmark),
            allowUntrusted: try container.decodeIfPresent(Bool.self, forKey: .allowUntrusted) ?? false
        )
    }
}
