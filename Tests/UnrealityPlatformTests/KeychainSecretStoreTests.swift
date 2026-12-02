import Foundation
import Security
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("KeychainSecretStore configuration")
struct KeychainSecretStoreTests {
    @Test("default service is the bundle identifier")
    func defaultService() {
        #expect(KeychainSecretStore.defaultService == AppIdentity.bundleIdentifier)
        #expect(KeychainSecretStore().service == AppIdentity.bundleIdentifier)
    }

    @Test("service namespace is injectable")
    func injectedService() {
        #expect(KeychainSecretStore(service: "example.tests").service == "example.tests")
    }
}

/// Scripted `KeychainItemAPI`: returns the queued statuses in order and
/// records each call, so races the real Keychain only shows under load can
/// be reproduced deterministically.
private final class ScriptedKeychainItems: KeychainItemAPI, @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `lock`.
    enum Call: Equatable { case copy, update, add, delete }

    private let lock = NSLock()
    private var statuses: [OSStatus]
    private var log: [Call] = []
    private var updatedData: [Data] = []

    init(_ statuses: [OSStatus]) {
        self.statuses = statuses
    }

    var calls: [Call] { lock.withLock { log } }
    /// The `kSecValueData` of every update call, in order.
    var updates: [Data] { lock.withLock { updatedData } }

    private func next(_ call: Call) -> OSStatus {
        lock.withLock {
            log.append(call)
            return statuses.isEmpty ? errSecInternalError : statuses.removeFirst()
        }
    }

    func copyMatching(_ query: [String: Any], _ result: inout CFTypeRef?) -> OSStatus { next(.copy) }

    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        if let data = attributes[kSecValueData as String] as? Data {
            lock.withLock { updatedData.append(data) }
        }
        return next(.update)
    }

    func add(_ attributes: [String: Any]) -> OSStatus { next(.add) }

    func delete(_ query: [String: Any]) -> OSStatus { next(.delete) }
}

@Suite("KeychainSecretStore first-write race (scripted)")
struct KeychainSecretStoreRaceTests {
    private let key = SecretKey.claudeAPIKey
    private func secret() throws -> SecretValue {
        try #require(SecretValue("sk-test-race"))
    }

    @Test("add hitting errSecDuplicateItem retries the update once and succeeds")
    func duplicateRetriesUpdate() throws {
        let items = ScriptedKeychainItems([errSecItemNotFound, errSecDuplicateItem, errSecSuccess])
        let store = KeychainSecretStore(service: "example.tests", items: items)
        try store.setSecret(secret(), for: key)
        #expect(items.calls == [.update, .add, .update])
        #expect(items.updates == [Data("sk-test-race".utf8), Data("sk-test-race".utf8)])
    }

    @Test("the retry happens only once; an item gone again reports the duplicate")
    func retryOnlyOnce() throws {
        let value = try secret()
        let items = ScriptedKeychainItems([errSecItemNotFound, errSecDuplicateItem, errSecItemNotFound])
        let store = KeychainSecretStore(service: "example.tests", items: items)
        #expect(throws: SecretStoreError.unexpectedStatus(errSecDuplicateItem, key)) {
            try store.setSecret(value, for: key)
        }
        #expect(items.calls == [.update, .add, .update])
    }

    @Test("a first write without a race adds once")
    func plainAdd() throws {
        let items = ScriptedKeychainItems([errSecItemNotFound, errSecSuccess])
        let store = KeychainSecretStore(service: "example.tests", items: items)
        try store.setSecret(secret(), for: key)
        #expect(items.calls == [.update, .add])
    }

    @Test("other retry failures are reported as they are")
    func retryOtherFailure() throws {
        let value = try secret()
        let items = ScriptedKeychainItems([errSecItemNotFound, errSecDuplicateItem, errSecInteractionNotAllowed])
        let store = KeychainSecretStore(service: "example.tests", items: items)
        #expect(throws: SecretStoreError.interactionNotAllowed(key)) {
            try store.setSecret(value, for: key)
        }
        #expect(items.calls == [.update, .add, .update])
    }

    @Test("other add failures are not retried")
    func otherAddFailure() throws {
        let value = try secret()
        let items = ScriptedKeychainItems([errSecItemNotFound, errSecInteractionNotAllowed])
        let store = KeychainSecretStore(service: "example.tests", items: items)
        #expect(throws: SecretStoreError.interactionNotAllowed(key)) {
            try store.setSecret(value, for: key)
        }
        #expect(items.calls == [.update, .add])
    }
}

/// Environment variable that enables the real-Keychain integration tests.
/// They are skipped by default (and in CI) because they write to the login
/// keychain of whoever runs them. See CONTRIBUTING.md, "Manual checks".
private let keychainTestsEnabled = ProcessInfo.processInfo.environment["UNREALITY_KEYCHAIN_TESTS"] == "1"

/// Runs the SecretStore contract against the real Keychain, in a unique
/// throwaway service so the user's real items are never read or touched.
/// Every test removes the items it created.
@Suite(
    "KeychainSecretStore integration (manual, UNREALITY_KEYCHAIN_TESTS=1)",
    .enabled(if: keychainTestsEnabled, "Touches the login keychain; set UNREALITY_KEYCHAIN_TESTS=1 to run"),
    .serialized
)
struct KeychainSecretStoreIntegrationTests {
    let store = KeychainSecretStore(service: "com.lemacarl.unreality.tests.\(UUID().uuidString)")

    private func withKeys(
        _ names: [String],
        _ body: ([SecretKey]) throws -> Void
    ) throws {
        let keys = try names.map { try #require(SecretKey($0)) }
        defer {
            for key in keys {
                try? store.removeSecret(for: key)
            }
        }
        try body(keys)
        for key in keys {
            try store.removeSecret(for: key)
            #expect(try store.secret(for: key) == nil, "test item left behind")
        }
    }

    private func value(_ plaintext: String) throws -> SecretValue {
        try #require(SecretValue(plaintext))
    }

    @Test("missing key reads as nil")
    func missingKeyIsNil() throws {
        try withKeys(["absent"]) { keys throws in
            #expect(try store.secret(for: keys[0]) == nil)
        }
    }

    @Test("set, get, overwrite and remove round-trip")
    func roundTrip() throws {
        try withKeys(["api-key"]) { keys throws in
            let key = keys[0]
            try store.setSecret(value("sk-test-ünïcødé-1"), for: key)
            #expect(try store.secret(for: key) == value("sk-test-ünïcødé-1"))

            try store.setSecret(value("sk-test-2"), for: key)
            #expect(try store.secret(for: key) == value("sk-test-2"))

            try store.removeSecret(for: key)
            #expect(try store.secret(for: key) == nil)
            try store.removeSecret(for: key)
        }
    }

    @Test("keys and services are independent")
    func isolation() throws {
        try withKeys(["first", "second"]) { keys throws in
            try store.setSecret(value("one"), for: keys[0])
            try store.setSecret(value("two"), for: keys[1])
            try store.removeSecret(for: keys[0])
            #expect(try store.secret(for: keys[0]) == nil)
            #expect(try store.secret(for: keys[1]) == value("two"))

            let otherService = KeychainSecretStore(service: store.service + ".other")
            #expect(try otherService.secret(for: keys[1]) == nil)
        }
    }
}
