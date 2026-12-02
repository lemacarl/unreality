import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("ClaudeAIClient retries and responses")
struct ClaudeAIClientRetryTests {
    private let request = ClaudeTestSupport.request

    @Test("retries 5xx with exponential backoff, then succeeds")
    func retriesServerErrors() async throws {
        let stub = ClaudeTestSupport.harness { attempt in
            attempt < 2
                ? .http(status: 500, headers: [:], body: ClaudeTestSupport.errorBody("api_error"))
                : .http(status: 200, headers: [:], body: ClaudeTestSupport.okBody)
        }
        let response = try await stub.client.complete(request)
        #expect(response.text == "You edited docs.")
        #expect(stub.sent.count == 3)
        #expect(stub.sleeps.all == [.seconds(1), .seconds(2)])
    }

    @Test("gives up after the retry limit")
    func retryLimit() async {
        let stub = ClaudeTestSupport.harness { _ in
            .http(status: 529, headers: [:], body: ClaudeTestSupport.errorBody("overloaded_error"))
        }
        await #expect(throws: AIClientError.overloaded(retryAfter: nil)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 3)
        #expect(stub.sleeps.all.count == 2)
    }

    @Test("rate limits wait for retry-after")
    func retryAfter() async throws {
        let limited = ClaudeTestSupport.errorBody("rate_limit_error")
        let stub = ClaudeTestSupport.harness { attempt in
            attempt == 0
                ? .http(status: 429, headers: ["retry-after": "7"], body: limited)
                : .http(status: 200, headers: [:], body: ClaudeTestSupport.okBody)
        }
        _ = try await stub.client.complete(request)
        #expect(stub.sleeps.all == [.seconds(7)])
    }

    @Test("a retry-after beyond the maximum wait is thrown, not waited out")
    func longRetryAfter() async {
        let limited = ClaudeTestSupport.errorBody("rate_limit_error")
        let stub = ClaudeTestSupport.harness { _ in .http(status: 429, headers: ["retry-after": "600"], body: limited) }
        await #expect(throws: AIClientError.rateLimited(retryAfter: 600)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
        #expect(stub.sleeps.all.isEmpty)
    }

    @Test("a spend-limit 429 is not retried")
    func spendLimit() async {
        let body = ClaudeTestSupport.errorBody("rate_limit_error", code: "enforced_spend_limit_reached")
        let stub = ClaudeTestSupport.harness { _ in .http(status: 429, headers: [:], body: body) }
        await #expect(throws: AIClientError.spendLimitReached) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
    }

    @Test("x-should-retry: false stops retries")
    func shouldRetryHeader() async {
        let failed = ClaudeTestSupport.errorBody("api_error")
        let stub = ClaudeTestSupport.harness { _ in
            .http(status: 503, headers: ["x-should-retry": "false"], body: failed)
        }
        await #expect(throws: AIClientError.server(status: 503)) { try await stub.client.complete(request) }
        #expect(stub.sent.count == 1)
    }

    @Test("turning summaries off or deleting the key during a retry wait stops the retry")
    func regatesRetries() async throws {
        let failing = ClaudeTestSupport.errorBody("api_error")
        let turnOff: ClaudeTestSupport.SleepHook = { _, settings, _ in
            settings.setValue(false, for: AppSettings.aiSummariesEnabled)
        }
        let fail: @Sendable (Int) -> StubURLProtocol.Reply = { _ in .http(status: 500, headers: [:], body: failing) }
        let off = ClaudeTestSupport.harness(sleep: turnOff, fail)
        await #expect(throws: AIClientError.disabled) { try await off.client.complete(request) }
        #expect(off.sent.count == 1)
        #expect(off.secrets.reads == 1)

        let deleteKey: ClaudeTestSupport.SleepHook = { _, _, secrets in
            try secrets.removeSecret(for: .claudeAPIKey)
        }
        let deleted = ClaudeTestSupport.harness(sleep: deleteKey, fail)
        await #expect(throws: AIClientError.missingAPIKey) { try await deleted.client.complete(request) }
        #expect(deleted.sent.count == 1)
        #expect(deleted.secrets.reads == 2)
    }

    @Test("cancellation is not retried")
    func cancellation() async {
        let failing = ClaudeTestSupport.errorBody("api_error")
        let cancel: ClaudeTestSupport.SleepHook = { _, _, _ in throw CancellationError() }
        let fail: @Sendable (Int) -> StubURLProtocol.Reply = { _ in .http(status: 500, headers: [:], body: failing) }
        let waiting = ClaudeTestSupport.harness(sleep: cancel, fail)
        await #expect(throws: AIClientError.cancelled) { try await waiting.client.complete(request) }
        #expect(waiting.sent.count == 1)

        let cancelled = ClaudeTestSupport.harness { _ in .failure(.cancelled) }
        await #expect(throws: AIClientError.cancelled) { try await cancelled.client.complete(request) }
        #expect(cancelled.sent.count == 1)
        #expect(cancelled.sleeps.all.isEmpty)
    }

    @Test("retry-after values that are not finite or are over a day are ignored", arguments: [
        "inf", "nan", "1e20", "-5", "86401", "soon"
    ])
    func hostileRetryAfter(value: String) async {
        let limited = ClaudeTestSupport.errorBody("rate_limit_error")
        let stub = ClaudeTestSupport.harness { _ in .http(status: 429, headers: ["retry-after": value], body: limited) }
        await #expect(throws: AIClientError.rateLimited(retryAfter: nil)) { try await stub.client.complete(request) }
        #expect(stub.sleeps.all == [.seconds(1), .seconds(2)])
        #expect(ClaudeAIClient.retryAfterSeconds(value) == nil)
    }

    @Test("the retry policy clamps retries and waits")
    func policyClamp() {
        let policy = ClaudeAIClient.RetryPolicy(maxRetries: 10, baseDelay: .seconds(600), maxDelay: .seconds(3600))
        #expect(policy == ClaudeAIClient.RetryPolicy(maxRetries: 2, baseDelay: .seconds(30), maxDelay: .seconds(30)))
        #expect(ClaudeAIClient.RetryPolicy(maxRetries: -1).maxRetries == 0)
        #expect("\(AIClientError.rateLimited(retryAfter: .infinity))" == "Rate limited")
    }

    @Test("only identifier-like API error types are kept")
    func errorTypeFilter() {
        #expect(ClaudeAIClient.safeErrorType("invalid_request_error") == "invalid_request_error")
        #expect(ClaudeAIClient.safeErrorType("Edited README in Xcode") == nil)
        #expect(ClaudeAIClient.safeErrorType("") == nil)
        #expect(ClaudeAIClient.safeErrorType(String(repeating: "a", count: 65)) == nil)
    }

    @Test("a dropped connection is retried; no connection or a timeout is not")
    func transport() async {
        let lost = ClaudeTestSupport.harness { _ in .failure(.networkConnectionLost) }
        await #expect(throws: AIClientError.network(code: URLError.Code.networkConnectionLost.rawValue)) {
            try await lost.client.complete(request)
        }
        #expect(lost.sent.count == 3)

        let offline = ClaudeTestSupport.harness { _ in .failure(.notConnectedToInternet) }
        await #expect(throws: AIClientError.network(code: URLError.Code.notConnectedToInternet.rawValue)) {
            try await offline.client.complete(request)
        }
        #expect(offline.sent.count == 1)

        let slow = ClaudeTestSupport.harness { _ in .failure(.timedOut) }
        await #expect(throws: AIClientError.network(code: URLError.Code.timedOut.rawValue)) {
            try await slow.client.complete(request)
        }
        #expect(slow.sent.count == 1)
    }

    @Test("refusal, truncation and unreadable bodies")
    func responses() async throws {
        let refusal = Data(#"""
        {"model":"m","content":[],"stop_reason":"refusal","usage":{"input_tokens":1,"output_tokens":0}}
        """#.utf8)
        let refused = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: refusal) }
        await #expect(throws: AIClientError.refused) { try await refused.client.complete(request) }

        let truncated = Data(#"""
        {"model":"m","content":[{"type":"text","text":"Part"}],"stop_reason":"max_tokens",
         "usage":{"input_tokens":1,"output_tokens":500}}
        """#.utf8)
        let cut = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: truncated) }
        #expect(try await cut.client.complete(request).stopReason == .maxTokens)

        let garbage = ClaudeTestSupport.harness { _ in .http(status: 200, headers: [:], body: Data("not json".utf8)) }
        await #expect(throws: AIClientError.invalidResponse) { try await garbage.client.complete(request) }
        #expect(garbage.sent.count == 1)
    }

    @Test("a real redirect is not followed, so the key never reaches the other host")
    func redirectEndToEnd() async throws {
        let other = StubURLProtocol.register { _ in .http(status: 200, headers: [:], body: ClaudeTestSupport.okBody) }
        let target = try #require(other)
        let stub = ClaudeTestSupport.harness { _ in .redirect(status: 307, location: target) }
        do {
            _ = try await stub.client.complete(request)
            Issue.record("a redirect must not succeed")
        } catch {
            #expect(error == .unexpectedStatus(307))
        }
        #expect(StubURLProtocol.requests(for: other).isEmpty)
        #expect(stub.sent.count == 1)
    }

    @Test("the redirect delegate refuses every redirect")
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
        #expect(config.timeoutIntervalForRequest == 600)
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
