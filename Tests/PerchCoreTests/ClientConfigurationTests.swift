import Foundation
import MQTTNIO
import NIOSSL
import Testing
@testable import PerchCore

@Suite struct ClientConfigurationTests {
    let secrets = InMemorySecretStore()

    @Test func tcpProfileUsesNeitherSSLNorWebSockets() throws {
        let profile = BrokerProfile(name: "local", transport: .tcp, host: "localhost")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.useSSL == false)
        #expect(configuration.useWebSockets == false)
    }

    @Test func tlsProfileEnablesSSL() throws {
        let profile = BrokerProfile(name: "secure", transport: .tls, host: "mqtt.example.com")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.useSSL)
        #expect(configuration.useWebSockets == false)
    }

    @Test func webSocketProfileUsesTheMQTTPath() throws {
        let profile = BrokerProfile(name: "ws", transport: .ws, host: "mqtt.example.com")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.useSSL == false)
        #expect(configuration.useWebSockets)
        #expect(configuration.webSocketURLPath == "/mqtt")
    }

    @Test func secureWebSocketProfileEnablesBoth() throws {
        let profile = BrokerProfile(name: "wss", transport: .wss, host: "mqtt.example.com")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.useSSL)
        #expect(configuration.useWebSockets)
    }

    @Test func versionMapsBothWays() throws {
        let v5 = BrokerProfile(name: "v5", host: "localhost", version: .v5)
        let v311 = BrokerProfile(name: "v311", host: "localhost", version: .v3_1_1)

        #expect(try ClientConfiguration.make(for: v5, secrets: secrets).version == .v5_0)
        #expect(try ClientConfiguration.make(for: v311, secrets: secrets).version == .v3_1_1)
    }

    @Test func keepAliveIsCarriedThrough() throws {
        let profile = BrokerProfile(name: "keepalive", host: "localhost", keepAlive: 45)

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.keepAliveInterval == .seconds(45))
    }

    @Test func connectTimeoutIsCarriedThrough() throws {
        let profile = BrokerProfile(name: "slow link", host: "localhost", connectTimeout: 30)

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.connectTimeout == .seconds(30))
    }

    @Test func connectTimeoutDefaultsToTenSeconds() throws {
        let profile = BrokerProfile(name: "default", host: "localhost")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.connectTimeout == .seconds(10))
    }

    @Test func subSecondConnectTimeoutSurvivesTheMapping() throws {
        // Tests point at dead ports and must not wait ten seconds to find that out.
        let profile = BrokerProfile(name: "impatient", host: "localhost", connectTimeout: 0.25)

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.connectTimeout == .milliseconds(250))
    }

    @Test func credentialsComeFromTheSecretStore() throws {
        let profile = BrokerProfile(name: "auth", host: "localhost", username: "admin")
        try secrets.setSecret("hunter2", for: SecretKey(profileID: profile.id, kind: .password))

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.userName == "admin")
        #expect(configuration.password == "hunter2")
    }

    @Test func aProfileWithoutAStoredPasswordSendsNone() throws {
        let profile = BrokerProfile(name: "anonymous", host: "localhost", username: "admin")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.userName == "admin")
        #expect(configuration.password == nil)
    }
}

@Suite final class TLSMappingTests: @unchecked Sendable {
    let certificates: TestCertificates
    let secrets = InMemorySecretStore()

    init() throws {
        certificates = try TestCertificates()
    }

    deinit {
        certificates.cleanUp()
    }

    @Test func allowUntrustedDisablesCertificateVerification() throws {
        let tls = TLSConfig(allowUntrusted: true)

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls)

        #expect(configuration.certificateVerification == .none)
    }

    @Test func defaultVerificationIsFullWhenNotOverridden() throws {
        let configuration = try ClientConfiguration.tlsConfiguration(from: TLSConfig())

        #expect(configuration.certificateVerification == .fullVerification)
    }

    @Test func caCertificateBecomesTrustRoots() throws {
        let tls = TLSConfig(caCertificatePath: certificates.caCertificate.path)

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls)

        guard case let .certificates(roots) = configuration.trustRoots else {
            Issue.record("expected explicit trust roots, got \(String(describing: configuration.trustRoots))")
            return
        }
        #expect(roots.count == 1)
    }

    @Test func clientCertificateAndKeyEnableMutualTLS() throws {
        let tls = TLSConfig(
            clientCertificatePath: certificates.clientCertificate.path,
            clientKeyPath: certificates.clientKey.path
        )

        let configuration = try ClientConfiguration.tlsConfiguration(from: tls)

        #expect(configuration.certificateChain.count == 1)
        #expect(configuration.privateKey != nil)
    }

    @Test func missingCertificateFileThrowsNamingThePath() throws {
        let tls = TLSConfig(caCertificatePath: "/nonexistent/ca.pem")

        do {
            _ = try ClientConfiguration.tlsConfiguration(from: tls)
            Issue.record("expected a missing certificate file to throw")
        } catch let error as ClientConfigurationError {
            #expect(error.localizedDescription.contains("/nonexistent/ca.pem"))
        }
    }

    @Test func aCertificateWithoutItsKeyIsRejected() throws {
        // Half-configured mTLS would otherwise fail later with an opaque handshake error.
        let tls = TLSConfig(clientCertificatePath: certificates.clientCertificate.path)

        do {
            _ = try ClientConfiguration.tlsConfiguration(from: tls)
            Issue.record("expected a certificate without a key to throw")
        } catch let error as ClientConfigurationError {
            #expect(error.localizedDescription.localizedCaseInsensitiveContains("key"))
        }
    }
}
