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
                try fixtures.event("com.apple.Terminal", title: "zsh", from: 51, to: 52)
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
        let text = "Worked on HourlySummarizer.swift in Xcode for about 20 minutes, read about typed throws on "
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

    @Test("just under the threshold is not sent")
    func justUnderThreshold() async throws {
        let (outcome, client) = try await summarize([Self.reply("Used Notes.")]) {
            try $0.event("com.apple.Notes", title: "Plan", from: 10, to: 11.99)
        }
        #expect(outcome == .noSummary(.insufficientData))
        #expect(client.requests.isEmpty)
    }

    @Test("minutes are capped by app time; the idle figure may be repeated")
    func idleDoesNotRaiseTheCap() async throws {
        let store: (SummaryFixtures) throws -> Void = {
            try $0.event("com.apple.Notes", title: "Report", from: 0, to: 3)
            try $0.idle(from: 3, to: 60)
        }
        let (padded, _) = try await summarize([Self.reply("Worked 45 minutes on the report in Notes.")], store: store)
        #expect(padded == .noSummary(.ungrounded(.tooManyMinutes)))
        let padding = ["Spent the last 45 minutes on the report in Notes.", "Finished the report in 45 minutes."]
        for padded in padding {
            let (outcome, _) = try await summarize([Self.reply(padded)], store: store)
            #expect(outcome == .noSummary(.ungrounded(.tooManyMinutes)), "\(padded)")
        }
        let (idle, _) = try await summarize(
            [Self.reply("Opened the report in Notes, then was idle for 57 minutes.")], store: store
        )
        guard case .summarized = idle else {
            Issue.record("expected a summary, got \(idle)")
            return
        }
    }

    // MARK: The checks themselves

    @Test("honest names pass: reversed bundle IDs, parent domains, units and times")
    func honestNames() {
        let sent = "us.zoom.xos | md.obsidian | com.apple.Terminal | url: https://developer.apple.com/x | "
            + "title: Last 24 hours, PR #42"
        for text in [
            "Joined a call in zoom.us.", "Wrote notes in obsidian.md.", "Read apple.com docs.",
            "Downloaded 2.5GB at 10.30am.", "Checked the last 24 hours of metrics.", "Reviewed PR #42.",
            "Opened Terminal.app."
        ] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, limit: Self.hourLimit) == nil, "\(text)")
        }
    }

    @Test("invented names fail: partial files, partial hosts and ticket numbers")
    func inventedNames() {
        let sent = "title: HourlySummarizer.swift | url: https://github.com/x | PR #42"
        for text in ["Edited Summarizer.swift.", "Browsed hub.com.", "Closed ticket #43."] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, limit: nil) == .unknownName, "\(text)")
        }
    }

    private static let hourLimit = SummaryGrounding.DurationLimit(activeMinutes: 27, idleMinutes: 40)

    @Test("dotted names: sites and files count; abbreviations, numbers and versions do not")
    func dottedNames() {
        let sent = "url: https://developer.apple.com/documentation | title: Main.swift"
        for text in ["e.g. a note", "version 3.5", "v1.2 shipped", "Read developer.apple.com.", "Opened main.swift"] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, limit: nil) == nil, "\(text)")
        }
        for text in ["Opened example.org", "Edited Notes.txt", "Used com.example.secretapp"] {
            #expect(SummaryGrounding.problem(in: text, sent: sent, limit: nil) == .unknownName, "\(text)")
        }
    }

    @Test("durations: app minutes rounded up to 5 plus 2 of slack, or the idle figure")
    func durations() {
        func check(_ text: String) -> SummaryGrounding.Problem? {
            SummaryGrounding.problem(in: text, sent: "", limit: Self.hourLimit)
        }
        #expect(check("for about 30 minutes") == nil)
        #expect(check("for 32 min") == nil)
        #expect(check("for 33 min") == .tooManyMinutes)
        #expect(check("for 1.5 hours") == .tooManyMinutes)
        #expect(check("idle for 41 minutes") == nil)
        #expect(check("at 10:30 for 5 mins") == nil)
        #expect(check("in the next 2 hours") == nil)
        #expect(check("over the past 2 hours") == .tooManyMinutes)
        #expect(SummaryGrounding.problem(in: "for 2h", sent: "", limit: nil) == nil)
    }
}
