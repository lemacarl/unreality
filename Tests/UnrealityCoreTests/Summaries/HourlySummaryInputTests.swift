import Foundation
import Testing
import UnrealityCore

@Suite("Hourly summary input")
struct HourlySummaryInputTests {
    private func text(_ input: HourlySummaryInput) throws -> String {
        try #require(HourlySummaryPrompt.request(for: input, timeZone: SummaryFixtures.utc)?.messages.first?.text)
    }

    @Test("an app excluded since recording is dropped with its screen text")
    func excludedApp() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.example.vault", title: "Vault — bank PIN", from: 0, to: 10)
        try fixtures.capture("com.example.vault", at: 5, lines: ["Recovery words"])
        try fixtures.event("com.apple.Notes", title: "Groceries", from: 10, to: 20)
        let rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.example.vault"]))
        let input = try fixtures.input(rules: rules)
        #expect(input.activities.map(\.appBundleID) == ["com.apple.Notes"])
        #expect(input.screens.isEmpty)
        let sent = try text(input)
        #expect(!sent.contains("vault"))
        #expect(!sent.contains("Recovery"))
    }

    @Test("a site excluded since recording drops the span and screenshots taken during it")
    func excludedSite() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event(
            "com.apple.Safari", title: "Statement", url: "https://bank.example/statements", from: 0, to: 10
        )
        try fixtures.capture("com.apple.Safari", at: 4, lines: ["Balance 1,234.00"])
        try fixtures.event("com.apple.Safari", title: "News", url: "https://news.example/", from: 10, to: 20)
        try fixtures.capture("com.apple.Safari", at: 15, lines: ["Headline"])
        let rules = PrivacyRules(blocklist: Blocklist(domains: ["bank.example"]))
        let input = try fixtures.input(rules: rules)
        #expect(input.activities.map(\.url) == ["https://news.example/"])
        #expect(input.screens.map(\.lines) == [["Headline"]])
        let sent = try text(input)
        #expect(!sent.contains("bank"))
        #expect(!sent.contains("Statement"))
        #expect(!sent.contains("Balance"))
    }

    @Test("Unreality's own activity and apps without a bundle ID are never sent")
    func ownAppAndUnknownApps() throws {
        // Screenshots of Unreality itself cannot be stored at all (FilteredCapture).
        let fixtures = try SummaryFixtures()
        try fixtures.event(AppIdentity.bundleIdentifier, title: "Settings", from: 0, to: 10)
        try fixtures.event(nil, title: nil, from: 10, to: 20)
        try fixtures.event("com.apple.Notes", title: nil, from: 20, to: 30)
        let input = try fixtures.input(rules: PrivacyRules(blocklist: .empty))
        #expect(input.activities.map(\.appBundleID) == ["com.apple.Notes"])
        #expect(input.screens.isEmpty)
    }

    @Test("host-only URLs apply to stored URLs and to URLs in screen text")
    func hostOnly() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Safari", title: "Reset", url: "https://example.com/reset/abc123", from: 0, to: 10)
        try fixtures.capture("com.apple.Safari", at: 5, lines: ["Open https://example.com/reset/abc123 now"])
        let input = try fixtures.input(rules: PrivacyRules(urlRedaction: .hostOnly))
        #expect(input.activities.map(\.url) == ["https://example.com/"])
        let sent = try text(input)
        #expect(!sent.contains("abc123"))
        #expect(sent.contains("Open https://example.com/ now"))
    }

    @Test("spans are clipped to the hour and idle time is counted, not described")
    func clipping() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Notes", title: "Plan", from: -30, to: 15)
        try fixtures.idle(from: 15, to: 25)
        try fixtures.event("com.apple.Notes", title: "Plan", from: 50, to: 90)
        try fixtures.event("com.apple.Notes", title: "Earlier", from: -60, to: -1)
        try fixtures.capture("com.apple.Notes", at: 60, lines: ["Next hour"])
        let input = try fixtures.input()
        #expect(input.activities.map(\.start) == [SummaryFixtures.at(0), SummaryFixtures.at(50)])
        #expect(input.activities.map(\.end) == [SummaryFixtures.at(15), SummaryFixtures.at(60)])
        #expect(input.idleSeconds == 600)
        #expect(input.screens.isEmpty)
    }

    @Test("screen text is redacted again and blank screenshots are skipped")
    func screenText() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Terminal", title: "zsh", from: 0, to: 10)
        try fixtures.capture("com.apple.Terminal", at: 1, lines: ["export API_KEY=abc", "  "])
        try fixtures.capture("com.apple.Terminal", at: 2, lines: ["   "])
        let input = try fixtures.input()
        #expect(input.screens.map(\.lines) == [["export API_KEY: [secret]"]])
    }

    @Test("a site span excluded since, started in the previous hour, drops this hour's screenshots in it")
    func crossHourSpan() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event(
            "com.apple.Safari", title: "Statement", url: "https://bank.example/statements", from: -20, to: 10
        )
        try fixtures.capture("com.apple.Safari", at: 5, lines: ["Balance 1,234.00"])
        let input = try fixtures.input(rules: PrivacyRules(blocklist: Blocklist(domains: ["bank.example"])))
        #expect(input.isEmpty)
    }

    @Test("lines that are only a redaction marker are not sent")
    func markerLines() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Notes", title: nil, from: 0, to: 10)
        try fixtures.capture("com.apple.Notes", at: 5, lines: [String(repeating: "z ", count: 600), "Plan"])
        let sent = try text(try fixtures.input())
        #expect(!sent.contains(OCRRedaction.longLine))
        #expect(sent.contains("\nPlan\n"))
    }

    @Test("screenshots no kept span vouches for are not sent")
    func uncoveredScreenshots() throws {
        let fixtures = try SummaryFixtures()
        // A site blocklisted while its span was open: the span was never
        // stored, but its screenshots were.
        try fixtures.capture("com.apple.Safari", at: 5, lines: ["Balance 1,234.00"])
        // A browser span without a URL cannot vouch for what the page was.
        try fixtures.event("com.apple.Safari", title: nil, from: 10, to: 20)
        try fixtures.capture("com.apple.Safari", at: 15, lines: ["Unknown page"])
        // Another app's span does not vouch for a screenshot of Notes.
        try fixtures.event("com.apple.Terminal", title: "zsh", from: 20, to: 30)
        try fixtures.capture("com.apple.Notes", at: 25, lines: ["Diary"])
        // The last span of the hour, still open when summarised: not stored yet.
        try fixtures.capture("com.apple.Terminal", at: 45, lines: ["make test"])
        // Covered by a kept span of the same app: sent.
        try fixtures.capture("com.apple.Terminal", at: 22, lines: ["swift build"])
        let input = try fixtures.input()
        #expect(input.screens.map(\.lines) == [["swift build"]])
    }

    @Test("titles of about: and data: pages are not sent")
    func hostlessPages() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Safari", title: "Opened by bank.example", url: "about:blank", from: 0, to: 10)
        let input = try fixtures.input()
        #expect(input.activities.count == 1)
        #expect(input.activities.first?.windowTitle == nil)
        #expect(try !text(input).contains("bank"))
    }

    @Test("description and dump show counts, not recorded text")
    func redactedDescription() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.storeTypicalHour()
        let input = try fixtures.input()
        var dumped = ""
        dump(input, to: &dumped)
        let parts = ["\(input.activities)", "\(input.screens)", String(reflecting: input.activities)]
        for shown in ["\(input)", String(reflecting: input), dumped] + parts {
            #expect(!shown.contains("HourlySummarizer"))
            #expect(!shown.contains("summarize"))
            #expect(!shown.contains("developer.apple.com"))
            #expect(!shown.contains("password"))
        }
    }
}
