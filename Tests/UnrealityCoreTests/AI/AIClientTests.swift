import Foundation
import Testing
import UnrealityCore

@Suite("AIClient types")
struct AIClientTypesTests {
    private let secretText = "Quarterly report draft for ACME"

    @Test("request validity")
    func validity() {
        let user = AIMessage(role: .user, text: "hi")
        #expect(AIRequest(messages: [user], maxTokens: 100).isValid)
        #expect(AIRequest(system: "Be brief.", messages: [user], maxTokens: AIRequest.maxTokensLimit).isValid)
        #expect(!AIRequest(messages: [], maxTokens: 100).isValid)
        #expect(!AIRequest(messages: [AIMessage(role: .assistant, text: "hi")], maxTokens: 100).isValid)
        #expect(!AIRequest(messages: [AIMessage(role: .user, text: "")], maxTokens: 100).isValid)
        #expect(!AIRequest(messages: [AIMessage(role: .user, text: " \n\t")], maxTokens: 100).isValid)
        #expect(!AIRequest(system: "  ", messages: [user], maxTokens: 100).isValid)
        let reply = AIMessage(role: .assistant, text: "ok")
        #expect(AIRequest(messages: [user, reply, user], maxTokens: 100, effort: .low).isValid)
        #expect(!AIRequest(messages: [user, reply], maxTokens: 100).isValid)
        #expect(!AIRequest(system: "", messages: [user], maxTokens: 100).isValid)
        #expect(!AIRequest(messages: [user], maxTokens: 0).isValid)
        #expect(!AIRequest(messages: [user], maxTokens: AIRequest.maxTokensLimit + 1).isValid)
    }

    @Test("descriptions and dumps never show prompt or reply text")
    func redaction() {
        let message = AIMessage(role: .user, text: secretText)
        let request = AIRequest(system: secretText, messages: [message], maxTokens: 10)
        let response = AIResponse(text: secretText, stopReason: .endTurn, model: "m", inputTokens: 1, outputTokens: 2)
        for value in [message, request, response] as [Any] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!dumped.contains("ACME"))
            #expect(!"\(value)".contains("ACME"))
            #expect(!String(reflecting: value).contains("ACME"))
        }
    }

    @Test("retryable errors")
    func retryable() {
        #expect(AIClientError.rateLimited(retryAfter: nil).isRetryable)
        #expect(AIClientError.overloaded(retryAfter: 3).isRetryable)
        #expect(AIClientError.server(status: 500).isRetryable)
        #expect(AIClientError.network(code: URLError.Code.networkConnectionLost.rawValue).isRetryable)
        #expect(!AIClientError.network(code: URLError.Code.notConnectedToInternet.rawValue).isRetryable)
        // A timed-out reply may still be generated and billed; not retried.
        #expect(!AIClientError.network(code: URLError.Code.timedOut.rawValue).isRetryable)
        for error: AIClientError in [
            .disabled, .missingAPIKey, .invalidAPIKey, .spendLimitReached, .badRequest(errorType: nil),
            .refused, .cancelled, .invalidResponse, .requestTooLarge, .permissionDenied
        ] {
            #expect(!error.isRetryable, "\(error)")
        }
    }

    @Test("error descriptions carry codes, not content")
    func errorDescriptions() {
        #expect("\(AIClientError.rateLimited(retryAfter: 2.5))" == "Rate limited; retry after 3 s")
        #expect("\(AIClientError.badRequest(errorType: "invalid_request_error"))".contains("invalid_request_error"))
        #expect("\(AIClientError.secretStore(.accessDenied(.claudeAPIKey)))".contains("claude-api-key"))
    }

    @Test("AI summaries are off by default")
    func optIn() {
        #expect(AppSettings.aiSummariesEnabled.defaultValue == false)
        #expect(InMemorySettingsStore().value(for: AppSettings.aiSummariesEnabled) == false)
    }
}

@Suite("FakeAIClient")
struct FakeAIClientTests {
    private let request = AIRequest(messages: [AIMessage(role: .user, text: "Summarise")], maxTokens: 50)

    @Test("returns queued results in order, then the default")
    func queue() async throws {
        let reply = AIResponse(text: "One", stopReason: .endTurn, model: "m", inputTokens: 3, outputTokens: 1)
        let fake = FakeAIClient(results: [.success(reply), .failure(.rateLimited(retryAfter: 1))])
        #expect(try await fake.complete(request) == reply)
        await #expect(throws: AIClientError.rateLimited(retryAfter: 1)) { try await fake.complete(request) }
        #expect(try await fake.complete(request) == FakeAIClient.defaultResponse)
        #expect(fake.requests == [request, request, request])
    }

    @Test("rejects invalid requests without recording them")
    func invalid() async {
        let fake = FakeAIClient()
        await #expect(throws: AIClientError.invalidRequest) {
            try await fake.complete(AIRequest(messages: [], maxTokens: 1))
        }
        #expect(fake.requests.isEmpty)
    }

    @Test("enqueue adds results after construction")
    func enqueue() async {
        let fake = FakeAIClient(defaultResult: .failure(.disabled))
        fake.enqueue(.failure(.missingAPIKey))
        await #expect(throws: AIClientError.missingAPIKey) { try await fake.complete(request) }
        await #expect(throws: AIClientError.disabled) { try await fake.complete(request) }
    }
}
