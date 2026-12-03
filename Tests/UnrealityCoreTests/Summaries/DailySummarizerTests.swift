import Foundation
import Testing
import UnrealityCore

@Suite("Daily summarizer")
struct DailySummarizerTests {
    private static let utc = DailySummaryFixtures.utc

    private static func reply(_ text: String, stop: AIStopReason = .endTurn) -> Result<AIResponse, AIClientError> {
        .success(AIResponse(text: text, stopReason: stop, model: "fake-model", inputTokens: 300, outputTokens: 60))
    }

    private func summarize(
        _ results: [Result<AIResponse, AIClientError>],
        records: [HourlySummaryRecord] = DailySummaryFixtures.typicalDay, now: Date = DailySummaryFixtures.later
    ) async throws -> (DailySummaryOutcome, FakeAIClient) {
        let fixtures = try DailySummaryFixtures(records)
        let client = FakeAIClient(results: results)
        let summarizer = DailySummarizer(client: client, summaries: fixtures.summaries, timeZone: Self.utc)
        return (try await summarizer.summarize(day: DailySummaryFixtures.day, now: now), client)
    }

    @Test("a complete reply becomes the day's summary, from one request built from the stored hours")
    func summarized() async throws {
        let (outcome, client) = try await summarize([Self.reply(" Built the daily rollup and its tests.\n")])
        let expected = DailySummary(
            day: DailySummaryFixtures.day, text: "Built the daily rollup and its tests.", model: "fake-model",
            inputTokens: 300, outputTokens: 60
        )
        #expect(outcome == .summarized(expected))
        let request = try #require(DailySummaryPrompt.request(for: DailySummaryFixtures.input()))
        #expect(client.requests == [request])
        // Hours of the neighbouring days are not sent.
        let sent = client.requests.flatMap(\.messages).map(\.text).joined()
        #expect(!sent.contains("previous day") && !sent.contains("next day"))
    }

    @Test("a day the hourly run may still add to is not ready and makes no call")
    func notReady() async throws {
        let pending = DailySummaryFixtures.allHoursFinal(except: [16]) + [
            DailySummaryFixtures.record(16, .pending(attempts: 2)), DailySummaryFixtures.summarized(9, "Worked.")
        ]
        let justAfter = DailySummaryFixtures.justAfter
        for (records, now) in [
            (pending, justAfter),
            (DailySummaryFixtures.allHoursFinal(except: [23]), justAfter),
            (DailySummaryFixtures.allHoursFinal(), DailySummaryFixtures.day.end)
        ] {
            let (outcome, client) = try await summarize([], records: records, now: now)
            #expect(outcome == .notReady)
            #expect(client.requests.isEmpty)
        }
    }

    @Test("a day without hourly summaries makes no call")
    func noActivity() async throws {
        let records = [
            DailySummaryFixtures.record(3, .noActivity), DailySummaryFixtures.record(4, .noSummary(.gaveUp)),
            DailySummaryFixtures.summarized(24, "Next day.")
        ]
        for stored in [[], records] {
            let (outcome, client) = try await summarize([], records: stored)
            #expect(outcome == .noActivity)
            #expect(client.requests.isEmpty)
        }
    }

    @Test("a cut-off, empty or otherwise stopped reply is no summary")
    func incomplete() async throws {
        for result in [Self.reply("Built", stop: .maxTokens), Self.reply(" \n"), Self.reply("x", stop: .other)] {
            #expect(try await summarize([result]).0 == .noSummary(.incomplete))
        }
    }

    @Test("a refusal, an invalid or a too-large request is final")
    func finalOutcomes() async throws {
        #expect(try await summarize([.failure(.refused)]).0 == .noSummary(.refused))
        for error in [AIClientError.invalidRequest, .requestTooLarge] {
            #expect(try await summarize([.failure(error)]).0 == .noSummary(.rejected(error)))
        }
    }

    @Test("settings, account and transient failures defer the day")
    func deferred() async throws {
        let errors: [AIClientError] = [
            .disabled, .missingAPIKey, .invalidAPIKey, .billing, .spendLimitReached, .rateLimited(retryAfter: 30),
            .server(status: 500), .network(code: -1009), .cancelled, .badRequest(errorType: "invalid_request_error")
        ]
        for error in errors {
            let (outcome, client) = try await summarize([.failure(error)])
            #expect(outcome == .deferred(error))
            #expect(client.requests.count == 1)
        }
    }

    @Test("a cancelled task sends nothing")
    func cancelled() async throws {
        let fixtures = try DailySummaryFixtures()
        let client = FakeAIClient()
        let summarizer = DailySummarizer(client: client, summaries: fixtures.summaries, timeZone: Self.utc)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await summarizer.summarize(day: DailySummaryFixtures.day, now: DailySummaryFixtures.later)
        }
        #expect(try await task.value == .deferred(.cancelled))
        #expect(client.requests.isEmpty)
    }

    @Test("a reply that arrives after cancellation is not a summary")
    func cancelledDuringCall() async throws {
        let fixtures = try DailySummaryFixtures()
        let client = CancellingClient()
        let summarizer = DailySummarizer(client: client, summaries: fixtures.summaries, timeZone: Self.utc)
        let outcome = try await Task {
            try await summarizer.summarize(day: DailySummaryFixtures.day, now: DailySummaryFixtures.later)
        }.value
        #expect(outcome == .deferred(.cancelled))
    }

    @Test("the day is taken in the summarizer's time zone")
    func dayContaining() throws {
        let fixtures = try DailySummaryFixtures([])
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let summarizer = DailySummarizer(client: FakeAIClient(), summaries: fixtures.summaries, timeZone: tokyo)
        // 2026-12-02 20:00 UTC is 2026-12-03 05:00 in Tokyo, whose day starts 2026-12-02 15:00 UTC.
        let day = summarizer.day(containing: DailySummaryFixtures.hour(20).start)
        #expect(day == DateInterval(start: DailySummaryFixtures.hour(15).start, duration: 86_400))
    }

    @Test("descriptions never show the summary text")
    func redacted() {
        let summary = DailySummary(
            day: DailySummaryFixtures.day, text: "Drafted the ACME contract", model: "m", inputTokens: 1,
            outputTokens: 2
        )
        var dumped = ""
        dump(summary, to: &dumped)
        let outcome = DailySummaryOutcome.summarized(summary)
        dump(outcome, to: &dumped)
        for shown in ["\(summary)", String(reflecting: summary), "\(outcome)", String(reflecting: outcome), dumped] {
            #expect(!shown.contains("ACME"))
        }
    }
}

/// Cancels the calling task while "in flight", then replies as if the API
/// answered anyway.
private struct CancellingClient: AIClient {
    func complete(_ request: AIRequest) async throws(AIClientError) -> AIResponse {
        withUnsafeCurrentTask { $0?.cancel() }
        return FakeAIClient.defaultResponse
    }
}
