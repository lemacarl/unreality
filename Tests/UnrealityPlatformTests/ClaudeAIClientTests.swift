import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("ClaudeAIClient")
struct ClaudeAIClientTests {
    private let request = ClaudeTestSupport.request
    private let key = ClaudeTestSupport.key
    private let okBody = ClaudeTestSupport.okBody
    private func errorBody(_ type: String) -> Data { ClaudeTestSupport.errorBody(type) }

    @Test("sends a text-only Messages request with the key in its header")
    func success() async throws {
        let stub = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: okBody) }
        let response = try await stub.client.complete(request)
        #expect(response == AIResponse(
            text: "You edited docs.", stopReason: .endTurn, model: "claude-opus-5-5", inputTokens: 12, outputTokens: 4
        ))
        let sent = try #require(stub.sent.first)
        #expect(stub.sent.count == 1)
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.value(forHTTPHeaderField: "x-api-key") == key)
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(sent.request.value(forHTTPHeaderField: "anthropic-beta") == nil)
        #expect(sent.request.value(forHTTPHeaderField: "user-agent") == "Unreality")
        #expect(sent.request.value(forHTTPHeaderField: "accept-language") == "en")
        #expect(sent.request.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(sent.request.value(forHTTPHeaderField: "Cookie") == nil)

        let json = try #require(try JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(Set(json.keys) == ["model", "max_tokens", "system", "messages"])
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
        let stub = ClaudeTestSupport.harness(enabled: false) { _ in .http(status: 200, headers: [:], body: okBody) }
        stub.settings.removeValue(for: AppSettings.aiSummariesEnabled)
        await #expect(throws: AIClientError.disabled) { try await stub.client.complete(request) }
        #expect(stub.sent.isEmpty)
        #expect(stub.secrets.reads == 0)
    }

    @Test("effort is sent as output_config.effort")
    func effort() async throws {
        let stub = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: okBody) }
        let low = AIRequest(messages: request.messages, maxTokens: 300, effort: .low)
        _ = try await stub.client.complete(low)
        let body = try #require(stub.sent.first?.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["output_config"] as? [String: String] == ["effort": "low"])
    }

    @Test("no key: sends nothing")
    func missingKey() async {
        let stub = ClaudeTestSupport.harness(key: nil) { _ in .http(status: 200, headers: [:], body: okBody) }
        await #expect(throws: AIClientError.missingAPIKey) { try await stub.client.complete(request) }
        #expect(stub.sent.isEmpty)
    }

    @Test("a Keychain failure is reported and nothing is sent")
    func keychainFailure() async {
        let stub = ClaudeTestSupport.harness(keychainFailure: .interactionNotAllowed(.claudeAPIKey)) { _ in
            .http(status: 200, headers: [:], body: okBody)
        }
        await #expect(throws: AIClientError.secretStore(.interactionNotAllowed(.claudeAPIKey))) {
            try await stub.client.complete(request)
        }
        #expect(stub.sent.isEmpty)
    }

    @Test("invalid request: sends nothing")
    func invalidRequest() async {
        let stub = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: okBody) }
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
        let stub = ClaudeTestSupport.harness { _ in .http(status: status, headers: [:], body: errorBody(type)) }
        await #expect(throws: expected) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
        #expect(stub.sleeps.all.isEmpty)
    }

    @Test("error descriptions never contain the key, prompt or API message")
    func errorsAreSafe() async throws {
        let body = errorBody("invalid_request_error")
        let stub = ClaudeTestSupport.harness { _ in .http(status: 400, headers: [:], body: body) }
        do {
            _ = try await stub.client.complete(request)
            Issue.record("expected an error")
        } catch {
            for text in ["\(error)", String(reflecting: error)] {
                #expect(!text.contains(key))
                #expect(!text.contains("README"))
            }
        }
    }
}
