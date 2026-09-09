import Foundation

/// TLS material for a profile. Passphrases live in the Keychain, never here.
public struct TLSConfig: Codable, Sendable, Equatable {
    /// Extra CA to trust, for brokers using a private or self-signed authority.
    public var caCertificatePath: String?
    /// Client certificate and key for mutual TLS.
    public var clientCertificatePath: String?
    public var clientKeyPath: String?
    /// Skips certificate verification entirely. Surfaced in the UI as a warning badge.
    public var allowUntrusted: Bool

    public init(
        caCertificatePath: String? = nil,
        clientCertificatePath: String? = nil,
        clientKeyPath: String? = nil,
        allowUntrusted: Bool = false
    ) {
        self.caCertificatePath = caCertificatePath
        self.clientCertificatePath = clientCertificatePath
        self.clientKeyPath = clientKeyPath
        self.allowUntrusted = allowUntrusted
    }

    public var usesMutualTLS: Bool {
        clientCertificatePath != nil && clientKeyPath != nil
    }
}
