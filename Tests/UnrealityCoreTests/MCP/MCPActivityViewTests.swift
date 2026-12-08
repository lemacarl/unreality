import Foundation
import Testing
import UnrealityCore

@Suite("MCP activity view (#230)")
struct MCPActivityViewTests {
    private func makeView(
        _ fixtures: SummaryFixtures, rules: PrivacyRules = PrivacyRules(), browsersOn: Bool
    ) throws -> MCPActivityView {
        MCPActivityView(
            interval: SummaryFixtures.hour,
            events: try fixtures.activity.events(overlapping: SummaryFixtures.hour),
            captures: try fixtures.captures.captures(in: SummaryFixtures.hour),
            rules: rules, browserURLsEnabled: { _ in browsersOn }
        )
    }

    @Test("apps excluded now are dropped with their screen text; idle time is kept")
    func excludedNow() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.example.vault", title: "Vault", from: 0, to: 10)
        try fixtures.capture("com.example.vault", at: 5, lines: ["Recovery words"])
        try fixtures.event("com.apple.Notes", title: "Groceries", from: 10, to: 20)
        try fixtures.idle(from: 20, to: 30)
        let rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.example.vault"]))
        let view = try makeView(fixtures, rules: rules, browsersOn: true)
        #expect(view.spans.map(\.appBundleID) == ["com.apple.Notes"])
        #expect(view.spans.first?.windowTitle == "Groceries")
        #expect(view.screens.isEmpty)
        #expect(view.idleSeconds == 600)
        #expect(!String(describing: view).contains("Groceries"))
    }

    @Test("a browser whose URL switch is on keeps its URL, host and title")
    func browserOn() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event(
            "com.apple.Safari", title: "Typed throws", url: "https://Developer.Apple.com/documentation?x=1",
            from: 0, to: 10
        )
        try fixtures.capture("com.apple.Safari", at: 5, lines: ["Typed throws"])
        let span = try #require(try makeView(fixtures, browsersOn: true).spans.first)
        #expect(span.host == "developer.apple.com")
        #expect(span.url?.contains("?x=1") == false)
        #expect(span.windowTitle == "Typed throws")
        #expect(try makeView(fixtures, browsersOn: true).screens.count == 1)
    }

    @Test("a browser whose URL switch is off now keeps only its time")
    func browserOff() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event(
            "com.apple.Safari", title: "Typed throws", url: "https://developer.apple.com/documentation",
            from: 0, to: 10
        )
        try fixtures.capture("com.apple.Safari", at: 5, lines: ["Typed throws"])
        let view = try makeView(fixtures, browsersOn: false)
        let span = try #require(view.spans.first)
        #expect(span.appBundleID == "com.apple.Safari")
        #expect(span.url == nil)
        #expect(span.host == nil)
        #expect(span.windowTitle == nil)
        #expect(span.duration == 600)
        #expect(view.screens.isEmpty)
    }

    @Test("screen lines that are only a redaction marker are dropped")
    func markers() throws {
        let fixtures = try SummaryFixtures()
        try fixtures.event("com.apple.Notes", title: "Notes", from: 0, to: 10)
        try fixtures.capture("com.apple.Notes", at: 2, lines: ["-----BEGIN RSA PRIVATE KEY-----", "Shopping list"])
        try fixtures.capture("com.apple.Notes", at: 4, lines: ["-----BEGIN RSA PRIVATE KEY-----"])
        let view = try makeView(fixtures, browsersOn: true)
        #expect(view.screens.count == 1)
        let lines = try #require(view.screens.first?.lines)
        #expect(lines == ["Shopping list"])
    }
}
