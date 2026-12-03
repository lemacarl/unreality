import Foundation
import Testing
import UnrealityCore

/// Honesty guardrails (#38): sparse hours never reach the model, and a
/// reply that names or claims more than was sent is not stored.
@Suite("Summary honesty guardrails")
struct SummaryGuardrailTests {
    private static func reply(_ text: String) -> Result<AIResponse, AIClientError> {
        .success(AIResponse(text: text, stopReason: .endTurn, model: "fake-model", inputTokens: 1, outputTokens: 1))
    }

    private func summarize(
        _ results: [Result<AIResponse, AIClientError>] = [],
        store: (SummaryFixtures) throws -> Void = { try $0.storeTypicalHour() }
    ) async throws -> (HourlySummaryOutcome, FakeAIClient) {
        let fixtures = try SummaryFixtures()
        try store(fixtures)
        let client = FakeAIClient(results: results)
        let summarizer = HourlySummarizer(
            client: client, activity: fixtures.activity, captures: fixtures.captures, timeZone: SummaryFixtures.utc
        )
        return (try await summarizer.summarize(hour: SummaryFixtures.hour, rules: PrivacyRules()), client)
    }

    // MARK: Sparse hours

    enum SparseHour: String, CaseIterable, Sendable {
        case oneMinuteInNotes, shortSpanWithScreenText, shortSpansAfterIdle

        func store(_ fixtures: SummaryFixtures) throws {
            switch self {
            case .oneMinuteInNotes:
                try fixtures.event("com.apple.Notes", title: "Untitled", from: 10, to: 11)
            case .shortSpanWithScreenText:
                try fixtures.event("com.apple.dt.Xcode", title: "Report.swift", from: 5, to: 6.5)
                try fixtures.capture("com.apple.dt.Xcode", at: 6, lines: ["func quarterlyReport()", "Revenue up 20%"])
            case .shortSpansAfterIdle:
                try fixtures.idle(from: 0, to: 49)
                try fixtures.event("com.apple.Safari", title: "News", url: "https://news.example/", from: 50, to: 50.5)
                try fixtures.event("com.apple.Mail", title: "Inbox", from: 51, to: 52)
            }
        }
    }

    @Test("an hour with under two minutes of app time is not sent and gets no summary", arguments: SparseHour.allCases)
    func sparseHourNotSent(hour: SparseHour) async throws {
        let (outcome, client) = try await summarize([Self.reply("Wrote the quarterly report.")], store: hour.store)
        #expect(outcome == .noSummary(.insufficientData))
        #expect(client.requests.isEmpty)
    }

    @Test("idle time alone is no activity; two minutes of app time are sent")
    func thresholds() async throws {
        let (idle, idleClient) = try await summarize(store: { try $0.idle(from: 0, to: 60) })
        #expect(idle == .noActivity)
        #expect(idleClient.requests.isEmpty)
        let (enough, client) = try await summarize([Self.reply("Used Notes briefly.")]) {
            try $0.event("com.apple.Notes", title: "Plan", from: 10, to: 12)
        }
        #expect(client.requests.count == 1)
        guard case .summarized = enough else {
            Issue.record("expected a summary, got \(enough)")
            return
        }
    }

    // MARK: Fabricated replies

    static let fabricated: [(String, SummaryGrounding.Problem)] = [
        ("Reviewed pull requests on github.com, then worked in Xcode.", .unknownName),
        ("Edited Package.swift and HourlySummarizer.swift in Xcode.", .unknownName),
        ("Spent 90 minutes in Xcode on the summarizer.", .tooManyMinutes),
        ("Worked in Xcode for 2 hours.", .tooManyMinutes),
        ("Logged in with the password [secret] in Xcode.", .redactionMarker)
    ]

    @Test("a reply naming or claiming more than was sent is not stored", arguments: fabricated)
    func fabricatedReply(text: String, problem: SummaryGrounding.Problem) async throws {
        let (outcome, client) = try await summarize([Self.reply(text)])
        #expect(outcome == .noSummary(.ungrounded(problem)))
        #expect(client.requests.count == 1)
    }

    @Test("a reply naming only what was sent is stored")
    func groundedReply() async throws {
        let text = "Worked on HourlySummarizer.swift in Xcode for about 30 minutes, read about typed throws on "
            + "developer.apple.com, then used Terminal."
        let (outcome, _) = try await summarize([Self.reply(text)])
        guard case let .summarized(summary) = outcome else {
            Issue.record("expected a summary, got \(outcome)")
            return
        }
        #expect(summary.text == text)
    }

    @Test("a day summary naming a site no hour mentions is not stored")
    func dailyUnknownName() async throws {
        let fixtures = try DailySummaryFixtures()
        let client = FakeAIClient(results: [Self.reply("Planned the rollup, then reviewed tickets on jira.example.")])
        let summarizer = DailySummarizer(
            client: client, summaries: fixtures.summaries, timeZone: DailySummaryFixtures.utc
        )
        let outcome = try await summarizer.summarize(day: DailySummaryFixtures.day, now: DailySummaryFixtures.later)
        #expect(outcome == .noSummary(.ungrounded(.unknownName)))
    }

    // MARK: The checks themselves

    @Test("dotted names: sites and files count; abbreviations, numbers and versions do not")
    func dottedNames() {
        let sent = "url: https://developer.apple.com/documentation | title: Main.swift"
        for text in ["e.g. a note", "version 3.5", "v1.2 shipped", "Read developer.apple.com.", "Opened main.swift"] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, recordedMinutes: nil) == nil, "\(text)")
        }
        for text in ["Opened example.org", "Edited Notes.txt", "Used com.example.secretapp"] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, recordedMinutes: nil) == .unknownName, "\(text)")
        }
    }

    @Test("durations in digits are read in minutes, with two minutes of slack")
    func durations() {
        #expect(SummaryGrounding.problem(in: "for 42 minutes", sent: "", recordedMinutes: 40) == nil)
        #expect(SummaryGrounding.problem(in: "for 43 min", sent: "", recordedMinutes: 40) == .tooManyMinutes)
        #expect(SummaryGrounding.problem(in: "for 1.5 hours", sent: "", recordedMinutes: 60) == .tooManyMinutes)
        #expect(SummaryGrounding.problem(in: "for 1 hour", sent: "", recordedMinutes: 60) == nil)
        #expect(SummaryGrounding.problem(in: "for 2h", sent: "", recordedMinutes: nil) == nil)
        #expect(SummaryGrounding.problem(in: "at 10:30 for 5 mins", sent: "", recordedMinutes: 5) == nil)
    }
}
