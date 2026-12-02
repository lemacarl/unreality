import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

/// Everything runs against `StubURLProtocol`; nothing reaches the real API.
@Suite("ClaudeAIClient")
struct ClaudeAIClientTests {
    static let key = "sk-ant-test-0123456789"
    let request = AIRequest(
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

    struct Harness {
        let client: ClaudeAIClient
        let endpoint: URL?
        let sleeps: Sleeps
        let settings: InMemorySettingsStore
        var sent: [StubURLProtocol.Recorded] { StubURLProtocol.requests(for: endpoint) }
    }

    func harness(
        enabled: Bool = true,
        key: String? = ClaudeAIClientTests.key,
        _ handler: @escaping @Sendable (Int) -> StubURLProtocol.Reply
    ) -> Harness {
        let endpoint = StubURLProtocol.register(handler)
        let settings = InMemorySettingsStore()
        settings.setValue(enabled, for: AppSettings.aiSummariesEnabled)
        var secrets: [SecretKey: SecretValue] = [:]
        if let key, let value = SecretValue(key) { secrets[.claudeAPIKey] = value }
        let sleeps = Sleeps()
        let client = ClaudeAIClient(
            secrets: InMemorySecretStore(secrets), settings: settings, endpoint: endpoint,
            configuration: StubURLProtocol.configuration(), sleep: { sleeps.record($0) }
        )
        return Harness(client: client, endpoint: endpoint, sleeps: sleeps, settings: settings)
    }

    @Test("sends a text-only Messages request with the key in its header")
    func success() async throws {
        let stub = harness { _ in .http(status: 200, headers: [:], body: Self.okBody) }
        let response = try await stub.client.complete(request)
        #expect(response == AIResponse(
            text: "You edited docs.", stopReason: .endTurn, model: "claude-opus-5-5", inputTokens: 12, outputTokens: 4
        ))
        let sent = try #require(stub.sent.first)
        #expect(stub.sent.count == 1)
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.value(forHTTPHeaderField: "x-api-key") == Self.key)
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(sent.request.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(sent.request.value(forHTTPHeaderField: "Cookie") == nil)

        let json = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(Set(json.keys) == ["model", "max_tokens", "system", "messages", "fallbacks"])
        #expect(json["model"] as? String == "claude-opus-5-5")
        #expect(json["max_tokens"] as? Int == 500)
        #expect(json["system"] as? String == "Summarise.")
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        let blocks = try #require(messages[0]["content"] as? [[String: Any]])
        #expect(blocks.count == 1)
        #expect(blocks[0] as? [String: String] == ["type": "text", "text": "Edited README in Xcode"])
    }

    @Test("the body never contains image, document or binary fields")
    func textOnlyBody() throws {
        let body = ClaudeRequestBody(model: "m", request: request)
        let encoded = try #require(String(data: JSONEncoder().encode(body), encoding: .utf8))
        for word in ["image", "document", "source", "base64", "media_type", "data"] {
            #expect(!encoded.contains("\"\(word)\""), "\(word)")
        }
        let types = body.messages.flatMap(\.content).map(\.type)
        #expect(types.allSatisfy { $0 == "text" })
    }

    @Test("off by default: sends nothing and does not read the key")
    func disabled() async {
        let stub = harness(enabled: false) { _ in .http(status: 200, headers: [:], body: Self.okBody) }
        stub.settings.removeValue(for: AppSettings.aiSummariesEnabled)
        await #expect(throws: AIClientError.disabled) { try await stub.client.complete(request) }
        #expect(stub.sent.isEmpty)
    }

    @Test("no key: sends nothing")
    func missingKey() async {
        let stub = harness(key: nil) { _ in .http(status: 200, headers: [:], body: Self.okBody) }
        await #expect(throws: AIClientError.missingAPIKey) { try await stub.client.complete(request) }
        #expect(stub.sent.isEmpty)
    }

    @Test("invalid request: sends nothing")
    func invalidRequest() async {
        let stub = harness { _ in .http(status: 200, headers: [:], body: Self.okBody) }
        await #expect(throws: AIClientError.invalidRequest) {
            try await stub.client.complete(AIRequest(messages: [], maxTokens: 10))
        }
        #expect(stub.sent.isEmpty)
    }

    @Test("HTTP errors map to typed errors without retrying", arguments: [
        (400, "invalid_request_error", AIClientError.badRequest(errorType: "invalid_request_error")),
        (401, "authentication_error", .invalidAPIKey),
        (402, "billing_error", .billing),
        (403, "permission_error", .permissionDenied),
        (404, "not_found_error", .notFound),
        (413, "request_too_large", .requestTooLarge),
        (302, "", .unexpectedStatus(302))
    ])
    func statusErrors(status: Int, type: String, expected: AIClientError) async {
        let stub = harness { _ in .http(status: status, headers: [:], body: Self.errorBody(type)) }
        await #expect(throws: expected) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
        #expect(stub.sleeps.all.isEmpty)
    }

    @Test("error descriptions never contain the key, prompt or API message")
    func errorsAreSafe() async throws {
        let stub = harness { _ in .http(status: 400, headers: [:], body: Self.errorBody("invalid_request_error")) }
        do {
            _ = try await stub.client.complete(request)
            Issue.record("expected an error")
        } catch {
            for text in ["\(error)", String(reflecting: error)] {
                #expect(!text.contains(Self.key))
                #expect(!text.contains("README"))
            }
        }
    }
}
