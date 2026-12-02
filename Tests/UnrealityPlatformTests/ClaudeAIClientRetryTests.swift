import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("ClaudeAIClient retries and responses")
struct ClaudeAIClientRetryTests {
    private let base = ClaudeAIClientTests()
    private var request: AIRequest { base.request }

    @Test("retries 5xx with exponential backoff, then succeeds")
    func retriesServerErrors() async throws {
        let stub = base.harness { attempt in
            attempt < 2
                ? .http(status: 500, headers: [:], body: ClaudeAIClientTests.errorBody("api_error"))
                : .http(status: 200, headers: [:], body: ClaudeAIClientTests.okBody)
        }
        let response = try await stub.client.complete(request)
        #expect(response.text == "You edited docs.")
        #expect(stub.sent.count == 3)
        #expect(stub.sleeps.all == [.seconds(1), .seconds(2)])
    }

    @Test("gives up after the retry limit")
    func retryLimit() async {
        let stub = base.harness { _ in
            .http(status: 529, headers: [:], body: ClaudeAIClientTests.errorBody("overloaded_error"))
        }
        await #expect(throws: AIClientError.overloaded(retryAfter: nil)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 3)
        #expect(stub.sleeps.all.count == 2)
    }

    @Test("rate limits wait for retry-after")
    func retryAfter() async throws {
        let limited = ClaudeAIClientTests.errorBody("rate_limit_error")
        let stub = base.harness { attempt in
            attempt == 0
                ? .http(status: 429, headers: ["retry-after": "7"], body: limited)
                : .http(status: 200, headers: [:], body: ClaudeAIClientTests.okBody)
        }
        _ = try await stub.client.complete(request)
        #expect(stub.sleeps.all == [.seconds(7)])
    }

    @Test("a retry-after beyond the maximum wait is thrown, not waited out")
    func longRetryAfter() async {
        let limited = ClaudeAIClientTests.errorBody("rate_limit_error")
        let stub = base.harness { _ in .http(status: 429, headers: ["retry-after": "600"], body: limited) }
        await #expect(throws: AIClientError.rateLimited(retryAfter: 600)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
        #expect(stub.sleeps.all.isEmpty)
    }

    @Test("a spend-limit 429 is not retried")
    func spendLimit() async {
        let body = ClaudeAIClientTests.errorBody("rate_limit_error", code: "enforced_spend_limit_reached")
        let stub = base.harness { _ in .http(status: 429, headers: [:], body: body) }
        await #expect(throws: AIClientError.spendLimitReached) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
    }

    @Test("x-should-retry: false stops retries")
    func shouldRetryHeader() async {
        let failed = ClaudeAIClientTests.errorBody("api_error")
        let stub = base.harness { _ in .http(status: 503, headers: ["x-should-retry": "false"], body: failed) }
        await #expect(throws: AIClientError.server(status: 503)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
    }

    @Test("a dropped connection is retried; no connection is not")
    func transport() async {
        let lost = base.harness { _ in .failure(.networkConnectionLost) }
        await #expect(throws: AIClientError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await lost.client.complete(request)
        }
        #expect(lost.sent.count == 3)

        let offline = base.harness { _ in .failure(.notConnectedToInternet) }
        await #expect(throws: AIClientError.network(code: URLError.Code.notConnectedToInternet.rawValue)) {
            try await offline.client.complete(request)
        }
        #expect(offline.sent.count == 1)
    }

    @Test("refusal, truncation and unreadable bodies")
    func responses() async throws {
        let refusal = Data(#"""
        {"model":"m","content":[],"stop_reason":"refusal","usage":{"input_tokens":1,"output_tokens":0}}
        """#.utf8)
        let refused = base.harness { _ in .http(status: 200, headers: [:], body: refusal) }
        await #expect(throws: AIClientError.refused) { try await refused.client.complete(request) }

        let truncated = Data(#"""
        {"model":"m","content":[{"type":"text","text":"Part"}],"stop_reason":"max_tokens",
         "usage":{"input_tokens":1,"output_tokens":500}}
        """#.utf8)
        let cut = base.harness { _ in .http(status: 200, headers: [:], body: truncated) }
        #expect(try await cut.client.complete(request).stopReason == .maxTokens)

        let garbage = base.harness { _ in .http(status: 200, headers: [:], body: Data("not json".utf8)) }
        await #expect(throws: AIClientError.invalidResponse) { try await garbage.client.complete(request) }
        #expect(garbage.sent.count == 1)
    }

    @Test("redirects are refused, so the key never follows one")
    func noRedirects() async throws {
        let url = try #require(URL(string: "https://api.anthropic.com/v1/messages"))
        let other = URLRequest(url: try #require(URL(string: "https://example.com/")))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let next = await NoRedirects().urlSession(
            session, task: task, willPerformHTTPRedirection: response, newRequest: other
        )
        #expect(next == nil)
    }

    @Test("the session keeps no cookies, cache or credentials")
    func hardened() {
        let config = ClaudeAIClient.harden(StubURLProtocol.configuration())
        #expect(config.httpCookieStorage == nil)
        #expect(!config.httpShouldSetCookies)
        #expect(config.urlCache == nil)
        #expect(config.urlCredentialStorage == nil)
        let stub = ObjectIdentifier(StubURLProtocol.self)
        #expect(config.protocolClasses?.contains { ObjectIdentifier($0) == stub } == true)
    }

    @Test("defaults: current Opus model and the public HTTPS endpoint")
    func defaults() {
        #expect(ClaudeAIClient.defaultModel == "claude-opus-5-5")
        #expect(ClaudeAIClient.endpoint?.absoluteString == "https://api.anthropic.com/v1/messages")
    }
}
