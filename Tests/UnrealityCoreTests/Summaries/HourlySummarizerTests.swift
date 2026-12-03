import Foundation
import Testing
import UnrealityCore

@Suite("Hourly summarizer")
struct HourlySummarizerTests {
    private static func reply(_ text: String, stop: AIStopReason = .endTurn) -> Result<AIResponse, AIClientError> {
        .success(AIResponse(text: text, stopReason: stop, model: "fake-model", inputTokens: 120, outputTokens: 40))
    }

    private func summarize(
        _ results: [Result<AIResponse, AIClientError>], rules: PrivacyRules = PrivacyRules(),
        store: (SummaryFixtures) throws -> Void = { try $0.storeTypicalHour() }
    ) async throws -> (HourlySummaryOutcome, FakeAIClient) {
        let fixtures = try SummaryFixtures()
        try store(fixtures)
        let client = FakeAIClient(results: results)
        let summarizer = HourlySummarizer(
            client: client, activity: fixtures.activity, captures: fixtures.captures, timeZone: SummaryFixtures.utc
        )
        return (try await summarizer.summarize(hour: SummaryFixtures.hour, rules: rules), client)
    }

    @Test("a complete reply becomes the hour's summary, from one batched request")
    func summarized() async throws {
        let (outcome, client) = try await summarize([Self.reply("  Worked on the hourly summarizer in Xcode.\n")])
        let expected = HourlySummary(
            hour: SummaryFixtures.hour, text: "Worked on the hourly summarizer in Xcode.", model: "fake-model",
            inputTokens: 120, outputTokens: 40
        )
        #expect(outcome == .summarized(expected))
        let fixtures = try SummaryFixtures()
        try fixtures.storeTypicalHour()
        let input = try fixtures.input()
        let request = try #require(HourlySummaryPrompt.request(for: input, timeZone: SummaryFixtures.utc))
        #expect(client.requests == [request])
    }

    @Test("a cut-off, empty or otherwise stopped reply is no summary")
    func incomplete() async throws {
        for result in [Self.reply("Worked on", stop: .maxTokens), Self.reply(" \n"), Self.reply("x", stop: .other)] {
            let (outcome, _) = try await summarize([result])
            #expect(outcome == .noSummary(.incomplete))
        }
    }

    @Test("a refusal, an invalid or a too-large request is final for the hour")
    func finalOutcomes() async throws {
        #expect(try await summarize([.failure(.refused)]).0 == .noSummary(.refused))
        for error in [AIClientError.invalidRequest, .requestTooLarge] {
            #expect(try await summarize([.failure(error)]).0 == .noSummary(.rejected(error)))
        }
    }

    @Test("settings, account and transient failures defer the hour to a later run")
    func deferred() async throws {
        let errors: [AIClientError] = [
            .disabled, .missingAPIKey, .invalidAPIKey, .billing, .permissionDenied, .notFound, .spendLimitReached,
            .rateLimited(retryAfter: 30), .overloaded(retryAfter: nil), .server(status: 500), .network(code: -1009),
            .invalidResponse, .unexpectedStatus(302), .cancelled,
            // A 400 can come from parameters the app controls, not the hour's text.
            .badRequest(errorType: "invalid_request_error")
        ]
        for error in errors {
            let (outcome, client) = try await summarize([.failure(error)])
            #expect(outcome == .deferred(error))
            #expect(client.requests.count == 1)
        }
    }

    @Test("an hour with nothing to send makes no call")
    func noActivity() async throws {
        let rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.example.vault"]))
        let (outcome, client) = try await summarize([], rules: rules) { fixtures in
            try fixtures.idle(from: 0, to: 60)
            try fixtures.event("com.example.vault", title: "Vault", from: 0, to: 10)
        }
        #expect(outcome == .noActivity)
        #expect(client.requests.isEmpty)
    }

    @Test("excluded data never reaches the client")
    func excludedNeverSent() async throws {
        let rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.apple.Terminal"], domains: ["apple.com"]))
        let (_, client) = try await summarize([Self.reply("Summary.")], rules: rules)
        let sent = client.requests.flatMap(\.messages).map(\.text).joined()
        #expect(!sent.isEmpty)
        #expect(!sent.contains("Terminal"))
        #expect(!sent.contains("zsh"))
        #expect(!sent.contains("apple.com"))
        #expect(!sent.contains("Typed throws"))
        #expect(sent.contains("com.apple.dt.Xcode"))
    }

    @Test("descriptions never show the summary text")
    func redacted() {
        let summary = HourlySummary(
            hour: SummaryFixtures.hour, text: "Drafted the ACME contract", model: "m", inputTokens: 1, outputTokens: 2
        )
        var dumped = ""
        dump(summary, to: &dumped)
        for shown in ["\(summary)", String(reflecting: summary), dumped] {
            #expect(!shown.contains("ACME"))
        }
    }
}
