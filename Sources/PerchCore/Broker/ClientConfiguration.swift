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
    public static func make(
        for profile: BrokerProfile,
        secrets: any SecretStore
    ) throws -> MQTTClient.Configuration {
        let password = try secrets.secret(for: SecretKey(profileID: profile.id, kind: .password))
        let tls = try profile.tls.map { try tlsConfiguration(from: $0) }

        return MQTTClient.Configuration(
            version: profile.version == .v5 ? .v5_0 : .v3_1_1,
            keepAliveInterval: .seconds(Int64(profile.keepAlive)),
            connectTimeout: .milliseconds(Int64(profile.connectTimeout * 1000)),
            userName: profile.username,
            password: password,
            useSSL: profile.transport.isEncrypted,
            useWebSockets: profile.transport == .ws || profile.transport == .wss,
            tlsConfiguration: tls.map { .niossl($0) },
            webSocketURLPath: "/mqtt"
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
