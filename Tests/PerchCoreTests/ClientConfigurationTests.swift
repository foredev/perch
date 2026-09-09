import Foundation
import MQTTNIO
import NIOSSL
import Testing
@testable import PerchCore

/// Counts reads, to prove a Keychain lookup does not happen when it cannot be useful.
private final class CountingSecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var readCount: Int { lock.withLock { reads } }

    func setSecret(_ value: String?, for key: SecretKey) throws {}

    func secret(for key: SecretKey) throws -> String? {
        lock.withLock { reads += 1 }
        return nil
    }
}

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

    @Test func anIPHostGetsAPlaceholderSNIAndKeepsChainVerification() throws {
        // NIOSSL refuses to put an IP literal in SNI (RFC 6066), and mqtt-nio passes the
        // host straight through, so TLS to an IP address failed outright. The fix sends a
        // placeholder SNI and drops *hostname* verification only — the certificate chain
        // is still checked against the trust roots.
        let profile = BrokerProfile(
            name: "by ip",
            transport: .tls,
            host: "192.168.1.50",
            tls: TLSConfig(caCertificatePath: "/dev/null")
        )

        #expect(ClientConfiguration.isIPLiteral(profile.host))
        let verification = ClientConfiguration.verification(for: profile.host, allowUntrusted: false)
        #expect(verification == .noHostnameVerification)
    }

    @Test func anIPv6HostIsRecognisedToo() {
        #expect(ClientConfiguration.isIPLiteral("::1"))
        #expect(ClientConfiguration.isIPLiteral("fe80::1"))
        #expect(ClientConfiguration.isIPLiteral("127.0.0.1"))
    }

    @Test func aDNSHostKeepsFullVerification() throws {
        #expect(!ClientConfiguration.isIPLiteral("mqtt.example.com"))
        #expect(!ClientConfiguration.isIPLiteral("localhost"))
        #expect(ClientConfiguration.verification(for: "mqtt.example.com", allowUntrusted: false) == .fullVerification)
    }

    @Test func allowUntrustedStillWinsOverEverything() {
        #expect(ClientConfiguration.verification(for: "192.168.1.50", allowUntrusted: true) == .none)
        #expect(ClientConfiguration.verification(for: "mqtt.example.com", allowUntrusted: true) == .none)
    }

    @Test func aDNSHostSendsItsOwnNameAsSNI() throws {
        let profile = BrokerProfile(name: "dns", transport: .tls, host: "mqtt.example.com")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        // nil means mqtt-nio uses the host, which is what we want for a real name.
        #expect(configuration.sniServerName == nil)
    }

    @Test func anIPHostSendsThePlaceholderAsSNI() throws {
        let profile = BrokerProfile(name: "ip", transport: .tls, host: "10.0.0.5")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.sniServerName == ClientConfiguration.placeholderSNI)
    }

    @Test func anIPHostOverPlainTCPNeedsNoPlaceholder() throws {
        let profile = BrokerProfile(name: "ip tcp", transport: .tcp, host: "10.0.0.5")

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        // SNI only exists in TLS; setting it for a plain connection would change the
        // WebSocket Host header for no reason.
        #expect(configuration.sniServerName == nil)
    }

    @Test func credentialsComeFromTheSecretStore() throws {
        let profile = BrokerProfile(name: "auth", host: "localhost", username: "admin")
        try secrets.setSecret("hunter2", for: SecretKey(profileID: profile.id, kind: .password))

        let configuration = try ClientConfiguration.make(for: profile, secrets: secrets)

        #expect(configuration.userName == "admin")
        #expect(configuration.password == "hunter2")
    }

    @Test func aProfileWithoutAUsernameNeverReadsTheKeychain() throws {
        // Reading a secret we could not use costs the user a Keychain prompt for nothing.
        // Ad-hoc signing means that prompt returns after every rebuild.
        let counting = CountingSecretStore()
        let profile = BrokerProfile(name: "anonymous", host: "localhost")

        _ = try ClientConfiguration.make(for: profile, secrets: counting)

        #expect(counting.readCount == 0)
    }

    @Test func aProfileWithAUsernameDoesReadTheKeychain() throws {
        let counting = CountingSecretStore()
        let profile = BrokerProfile(name: "authenticated", host: "localhost", username: "robert")

        _ = try ClientConfiguration.make(for: profile, secrets: counting)

        #expect(counting.readCount == 1)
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
