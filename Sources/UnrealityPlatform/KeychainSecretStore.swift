import Foundation
import Security
import UnrealityCore

/// ``SecretStore`` backed by the macOS Keychain (generic-password items).
///
/// Each secret is one item whose `kSecAttrService` is ``service`` and whose
/// `kSecAttrAccount` is the ``SecretKey``'s raw value. The service is the
/// namespace: the app uses ``defaultService`` (the bundle ID); tests pass a
/// unique service so they never read or modify the user's real items.
///
/// Items live in the login (file-based) keychain, which works for unsigned
/// `swift test` binaries and ad-hoc builds; the data-protection keychain
/// would need a keychain-access-groups entitlement and a real signing
/// identity. Items are readable only while the user is logged in and the
/// keychain is unlocked, and are not synchronised to iCloud.
///
/// Every call may block until the user answers a Keychain access prompt
/// (for example after the app's signing identity changed), so call it off
/// the main actor.
///
/// Nothing here logs. Errors carry only the key name and an `OSStatus`.
public struct KeychainSecretStore: SecretStore {
    /// Service used by the app: the bundle identifier.
    public static let defaultService = AppIdentity.bundleIdentifier

    /// Keychain service (namespace) for every item this store touches.
    public let service: String

    private let items: any KeychainItemAPI

    /// Creates a store for `service`. Pass a unique service in tests.
    public init(service: String = KeychainSecretStore.defaultService) {
        self.init(service: service, items: SystemKeychainItemAPI())
    }

    /// Creates a store over `items`, a seam for unit tests.
    init(service: String, items: any KeychainItemAPI) {
        precondition(!service.isEmpty, "Keychain service must not be empty")
        self.service = service
        self.items = items
    }

    public func secret(for key: SecretKey) throws(SecretStoreError) -> SecretValue? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = items.copyMatching(query, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let plaintext = String(data: data, encoding: .utf8),
                  let value = SecretValue(plaintext) else {
                throw .corruptItem(key)
            }
            return value
        case errSecItemNotFound:
            return nil
        default:
            throw Self.error(for: status, key: key)
        }
    }

    public func setSecret(_ value: SecretValue, for key: SecretKey) throws(SecretStoreError) {
        let data = Data(value.reveal().utf8)
        let attributes: [String: Any] = [kSecValueData as String: data]

        let updateStatus = items.update(baseQuery(for: key), attributes)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = baseQuery(for: key)
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "\(AppIdentity.displayName) (\(key.rawValue))"
            let addStatus = items.add(item)
            switch addStatus {
            case errSecSuccess:
                return
            case errSecDuplicateItem:
                // Another writer created the item between our update and
                // add (a concurrent first write): update it, once. If it is
                // gone again, report the add's duplicate-item status, which
                // says more than "not found".
                let retryStatus = items.update(baseQuery(for: key), attributes)
                switch retryStatus {
                case errSecSuccess:
                    return
                case errSecItemNotFound:
                    throw Self.error(for: addStatus, key: key)
                default:
                    throw Self.error(for: retryStatus, key: key)
                }
            default:
                throw Self.error(for: addStatus, key: key)
            }
        default:
            throw Self.error(for: updateStatus, key: key)
        }
    }

    public func removeSecret(for key: SecretKey) throws(SecretStoreError) {
        let status = items.delete(baseQuery(for: key))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.error(for: status, key: key)
        }
    }

    private func baseQuery(for key: SecretKey) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: false
        ]
    }

    private static func error(for status: OSStatus, key: SecretKey) -> SecretStoreError {
        switch status {
        case errSecAuthFailed, errSecUserCanceled:
            .accessDenied(key)
        case errSecInteractionNotAllowed:
            .interactionNotAllowed(key)
        default:
            .unexpectedStatus(status, key)
        }
    }
}

/// The Security framework item calls `KeychainSecretStore` makes, behind a
/// seam so unit tests can simulate statuses such as a concurrent first write
/// (`errSecDuplicateItem`) without touching the real Keychain.
protocol KeychainItemAPI: Sendable {
    func copyMatching(_ query: [String: Any], _ result: inout CFTypeRef?) -> OSStatus
    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus
    func add(_ attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

/// `KeychainItemAPI` calling `SecItem*` directly.
struct SystemKeychainItemAPI: KeychainItemAPI {
    func copyMatching(_ query: [String: Any], _ result: inout CFTypeRef?) -> OSStatus {
        SecItemCopyMatching(query as CFDictionary, &result)
    }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}
