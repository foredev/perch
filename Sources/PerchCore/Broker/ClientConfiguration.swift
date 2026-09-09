import Foundation
import MQTTNIO
import NIOCore
import NIOSSL

public enum ClientConfigurationError: Error, LocalizedError, Sendable {
    case unreadableCertificate(path: String, underlying: String)
    case unreadableKey(path: String, underlying: String)
    case certificateWithoutKey(certificatePath: String)
    case keyWithoutCertificate(keyPath: String)

    public var errorDescription: String? {
        switch self {
        case let .unreadableCertificate(path, underlying):
            "Could not read certificate at \(path): \(underlying)"
        case let .unreadableKey(path, underlying):
            "Could not read private key at \(path): \(underlying)"
        case let .certificateWithoutKey(path):
            "Client certificate \(path) has no private key configured; mutual TLS needs both"
        case let .keyWithoutCertificate(path):
            "Private key \(path) has no client certificate configured; mutual TLS needs both"
        }
    }
}

/// Translates a `BrokerProfile` into what mqtt-nio needs. Pure: creates no client and
/// opens no socket, so every branch is unit-testable.
public enum ClientConfiguration {
    /// Sent as SNI when connecting to an IP address.
    ///
    /// RFC 6066 forbids IP literals in SNI and NIOSSL enforces it, while mqtt-nio passes
    /// the host through unchanged — so TLS to an IP address failed before the handshake
    /// began. A placeholder gets past that; brokers ignore an unrecognised SNI value.
    public static let placeholderSNI = "mqtt.invalid"

    /// True for IPv4 and IPv6 literals.
    public static func isIPLiteral(_ host: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return true }
        var v6 = in6_addr()
        // Strip the brackets IPv6 URLs are sometimes written with.
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return inet_pton(AF_INET6, bare, &v6) == 1
    }

    /// How strictly to verify the broker's certificate.
    ///
    /// Connecting by IP cannot verify a hostname — there is no name to check — so
    /// hostname verification is dropped while the certificate chain is still validated
    /// against the trust roots. That is a real reduction and is stated in the UI, but it
    /// is the difference between a working connection and none.
    public static func verification(
        for host: String,
        allowUntrusted: Bool
    ) -> CertificateVerification {
        if allowUntrusted { return .none }
        return isIPLiteral(host) ? .noHostnameVerification : .fullVerification
    }

    public static func make(
        for profile: BrokerProfile,
        secrets: any SecretStore
    ) throws -> MQTTClient.Configuration {
        // Only look for a password when there is a username to pair it with. An
        // unnecessary read costs a Keychain prompt, and with an ad-hoc signature that
        // prompt comes back after every rebuild because the app's code identity changes.
        let password = profile.username == nil
            ? nil
            : try secrets.secret(for: SecretKey(profileID: profile.id, kind: .password))
        return try make(for: profile, password: password)
    }

    /// Builds the configuration from an already-resolved password, so a caller that
    /// reconnects repeatedly can read the Keychain once rather than once per attempt.
    public static func make(
        for profile: BrokerProfile,
        password: String?
    ) throws -> MQTTClient.Configuration {
        var tls = try profile.tls.map { try tlsConfiguration(from: $0) }

        // An encrypted connection to an IP address needs both halves of the workaround:
        // a placeholder SNI, and hostname verification off since the placeholder will not
        // match the certificate.
        let needsPlaceholder = profile.transport.isEncrypted && isIPLiteral(profile.host)
        if needsPlaceholder {
            if tls == nil { tls = TLSConfiguration.makeClientConfiguration() }
            tls?.certificateVerification = verification(
                for: profile.host,
                allowUntrusted: profile.tls?.allowUntrusted ?? false
            )
        }

        return MQTTClient.Configuration(
            version: profile.version == .v5 ? .v5_0 : .v3_1_1,
            keepAliveInterval: .seconds(Int64(profile.keepAlive)),
            connectTimeout: .milliseconds(Int64(profile.connectTimeout * 1000)),
            userName: profile.username,
            password: password,
            useSSL: profile.transport.isEncrypted,
            useWebSockets: profile.transport == .ws || profile.transport == .wss,
            tlsConfiguration: tls.map { .niossl($0) },
            sniServerName: needsPlaceholder ? placeholderSNI : nil,
            webSocketURLPath: profile.webSocketPath
        )
    }

    /// Builds NIOSSL TLS material from a profile's paths.
    ///
    /// Half-configured mutual TLS is rejected here rather than at handshake time, where it
    /// surfaces as an opaque protocol error that is hard to trace back to a missing file.
    public static func tlsConfiguration(from config: TLSConfig) throws -> TLSConfiguration {
        var tls = TLSConfiguration.makeClientConfiguration()

        if let caPath = config.caCertificatePath {
            do {
                tls.trustRoots = .certificates(try NIOSSLCertificate.fromPEMFile(caPath))
            } catch {
                throw ClientConfigurationError.unreadableCertificate(path: caPath, underlying: "\(error)")
            }
        }

        switch (config.clientCertificatePath, config.clientKeyPath) {
        case let (certificatePath?, keyPath?):
            do {
                tls.certificateChain = try NIOSSLCertificate.fromPEMFile(certificatePath).map { .certificate($0) }
            } catch {
                throw ClientConfigurationError.unreadableCertificate(path: certificatePath, underlying: "\(error)")
            }
            do {
                tls.privateKey = .privateKey(try NIOSSLPrivateKey(file: keyPath, format: .pem))
            } catch {
                throw ClientConfigurationError.unreadableKey(path: keyPath, underlying: "\(error)")
            }
        case let (certificatePath?, nil):
            throw ClientConfigurationError.certificateWithoutKey(certificatePath: certificatePath)
        case let (nil, keyPath?):
            throw ClientConfigurationError.keyWithoutCertificate(keyPath: keyPath)
        case (nil, nil):
            break
        }

        if config.allowUntrusted {
            tls.certificateVerification = .none
        }

        return tls
    }
}
