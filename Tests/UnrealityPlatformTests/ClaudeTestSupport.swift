import Foundation
import UnrealityCore
@testable import UnrealityPlatform

/// Fixtures and a stubbed client shared by the `ClaudeAIClient` suites.
/// Everything runs against `StubURLProtocol`; nothing reaches the real API.
enum ClaudeTestSupport {
    /// Runs in place of each retry wait, with the client's stores.
    typealias SleepHook = @Sendable (Duration, InMemorySettingsStore, CountingSecrets) async throws -> Void

    static let key = "test-api-key-not-a-secret"
    static let request = AIRequest(
        system: "Summarise.", messages: [AIMessage(role: .user, text: "Edited README in Xcode")], maxTokens: 500
    )

    static let okBody = Data("""
    {"id":"msg_1","type":"message","role":"assistant","model":"claude-opus-5-5",
     "content":[{"type":"thinking","thinking":""},{"type":"text","text":"You edited "},{"type":"text","text":"docs."}],
     "stop_reason":"end_turn","usage":{"input_tokens":12,"output_tokens":4}}
    """.utf8)

    static func errorBody(_ type: String, code: String? = nil) -> Data {
        let details = code.map { #","details":{"error_code":"\#($0)"}"# } ?? ""
        return Data(#"{"type":"error","error":{"type":"\#(type)","message":"echo: Edited README"\#(details)}}"#.utf8)
    }

    final class Sleeps: @unchecked Sendable {
        // @unchecked: guarded by `lock`.
        private let lock = NSLock()
        private var values: [Duration] = []
        var all: [Duration] { lock.withLock { values } }
        func record(_ value: Duration) { lock.withLock { values.append(value) } }
    }

    /// Counts reads, to prove when the Keychain is (not) touched.
    final class CountingSecrets: SecretStore, @unchecked Sendable {
        // @unchecked: guarded by `lock`.
        private let lock = NSLock()
        private let inner: InMemorySecretStore
        private var count = 0
        var reads: Int { lock.withLock { count } }

        private let failure: SecretStoreError?

        init(_ inner: InMemorySecretStore, failure: SecretStoreError? = nil) {
            self.inner = inner
            self.failure = failure
        }

        func secret(for key: SecretKey) throws(SecretStoreError) -> SecretValue? {
            lock.withLock { count += 1 }
            if let failure { throw failure }
            return try inner.secret(for: key)
        }

        func setSecret(_ value: SecretValue, for key: SecretKey) throws(SecretStoreError) {
            try inner.setSecret(value, for: key)
        }

        func removeSecret(for key: SecretKey) throws(SecretStoreError) {
            try inner.removeSecret(for: key)
        }
    }

    struct Harness {
        let client: ClaudeAIClient
        let endpoint: URL?
        let sleeps: Sleeps
        let settings: InMemorySettingsStore
        let secrets: CountingSecrets
        var sent: [StubURLProtocol.Recorded] { StubURLProtocol.requests(for: endpoint) }
    }

    static func harness(
        enabled: Bool = true,
        key: String? = ClaudeTestSupport.key,
        keychainFailure: SecretStoreError? = nil,
        sleep: SleepHook? = nil,
        _ handler: @escaping @Sendable (Int) -> StubURLProtocol.Reply
    ) -> Harness {
        let endpoint = StubURLProtocol.register(handler)
        let settings = InMemorySettingsStore()
        settings.setValue(enabled, for: AppSettings.aiSummariesEnabled)
        var secrets: [SecretKey: SecretValue] = [:]
        if let key, let value = SecretValue(key) { secrets[.claudeAPIKey] = value }
        let sleeps = Sleeps()
        let store = CountingSecrets(InMemorySecretStore(secrets), failure: keychainFailure)
        let client = ClaudeAIClient(
            secrets: store, settings: settings, endpoint: endpoint,
            configuration: StubURLProtocol.configuration(), sleep: { duration in
                sleeps.record(duration)
                try await sleep?(duration, settings, store)
            }
        )
        return Harness(client: client, endpoint: endpoint, sleeps: sleeps, settings: settings, secrets: store)
    }
}
