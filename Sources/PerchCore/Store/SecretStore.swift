import Foundation

/// Identifies one secret belonging to one profile.
public struct SecretKey: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case password
        case keyPassphrase
    }

    public let profileID: UUID
    public let kind: Kind

    public init(profileID: UUID, kind: Kind) {
        self.profileID = profileID
        self.kind = kind
    }

    /// Account name used inside the Keychain item.
    public var account: String {
        "\(profileID.uuidString).\(kind.rawValue)"
    }
}

public enum SecretStoreError: Error, LocalizedError, Sendable {
    case keychainFailure(operation: String, status: Int32)
    case unreadableValue(account: String)

    public var errorDescription: String? {
        switch self {
        case let .keychainFailure(operation, status):
            "Keychain \(operation) failed with status \(status)"
        case let .unreadableValue(account):
            "Keychain item \(account) did not contain UTF-8 text"
        }
    }
}

/// Stores secrets outside the profile file. Injected so tests never touch the real Keychain.
public protocol SecretStore: Sendable {
    func setSecret(_ value: String?, for key: SecretKey) throws
    func secret(for key: SecretKey) throws -> String?
}

/// Test and preview double. Never used by the shipping app.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [SecretKey: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        lock.withLock { values[key] = value }
    }

    public func secret(for key: SecretKey) throws -> String? {
        lock.withLock { values[key] }
    }
}
