import Foundation
import Security

/// Keychain-backed secret storage: the only place Perch keeps passwords.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    /// The bundle ID of the App Store build.
    public static let storeBundleIdentifier = "dev.fore.perch"

    /// The service the App Store build keeps passwords under. The capital P is deliberate.
    /// The bundle ID became `dev.fore.perch` to match the App Store registration, but
    /// passwords already saved live under this service name, and changing it would make
    /// every existing install forget them.
    public static let storeService = "dev.fore.Perch"

    /// The service every other build uses: Perch Dev (`dev.fore.perch.dev`), test copies
    /// of the bundle and the unbundled `make run`. Keeping it apart means a dev build never
    /// reads, overwrites or deletes the passwords of the App Store build on the same Mac.
    public static let developmentService = "dev.fore.Perch.dev"

    /// The Keychain service for a build with this bundle ID. Only the App Store bundle
    /// gets the store service; anything else, including no bundle ID at all, is a
    /// development build.
    public static func defaultService(forBundleIdentifier bundleIdentifier: String?) -> String {
        bundleIdentifier == storeBundleIdentifier ? storeService : developmentService
    }

    public init(service: String = KeychainSecretStore.defaultService(forBundleIdentifier: Bundle.main.bundleIdentifier)) {
        self.service = service
    }

    private func baseQuery(for key: SecretKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.account,
        ]
    }

    public func setSecret(_ value: String?, for key: SecretKey) throws {
        guard let value else {
            let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SecretStoreError.keychainFailure(operation: "delete", status: status)
            }
            return
        }

        let data = Data(value.utf8)
        let updateStatus = SecItemUpdate(
            baseQuery(for: key) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(operation: "update", status: updateStatus)
        }

        var attributes = baseQuery(for: key)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychainFailure(operation: "add", status: addStatus)
        }
    }

    public func secret(for key: SecretKey) throws -> String? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
                throw SecretStoreError.unreadableValue(account: key.account)
            }
            return text
        case errSecItemNotFound:
            return nil
        default:
            throw SecretStoreError.keychainFailure(operation: "read", status: status)
        }
    }
}
