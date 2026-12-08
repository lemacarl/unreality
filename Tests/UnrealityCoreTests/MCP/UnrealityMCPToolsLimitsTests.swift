import Foundation
import Testing
import UnrealityCore

@Suite("Unreality MCP tools: projects, hours, screen text and limits (#230)")
struct UnrealityMCPToolsLimitsTests {
    @Test("project totals use the stored rules and return names, never rule text")
    func projectTotals() throws {
        let fixture = try MCPToolsFixture()
        let projects = fixture.manager.projectRepository()
        let client = try projects.addProject(named: "Client A")
        try projects.replaceRules([ProjectRule(projectID: client.id, titleContains: "Invoice")])
        try fixture.app("com.apple.TextEdit", title: "Invoice 12", minutesAgo: 120, length: 20)
        try fixture.app("com.apple.TextEdit", title: "Shopping", minutesAgo: 60, length: 10)
        let result = try #require(fixture.call("get_time_totals", [
            "from": .string("2027-01-15"), "group_by": .string("project")
        ]).structured)
        let expected: JSONValue = .array([.object(["name": .string("Client A"), "seconds": .int(1_200)])])
        #expect(result["totals"] == expected)
        #expect(result["unassigned_seconds"] == .int(600))
        #expect(result["group_by"] == .string("project"))
        #expect(try JSONValue.object(result).encodedLine().contains("Invoice") == false)
    }

    @Test("site totals use hosts; unknown group_by and granularity values are errors")
    func sitesAndArguments() throws {
        let fixture = try MCPToolsFixture()
        let start = MCPToolsFixture.now.addingTimeInterval(-3_600)
        let sample = ActivitySample(
            timestamp: start, trigger: .appActivated,
            app: FrontmostApp(bundleID: "com.apple.Safari", name: nil, processID: 1), windowTitle: "Docs"
        )
        let event = try #require(PrivacyRules(blocklist: .empty).event(
            from: sample, until: start.addingTimeInterval(300), url: "https://developer.apple.com/documentation",
            source: "test"
        ))
        try fixture.manager.activityRepository().insert(event)
        let safari = try #require(KnownBrowser.matching(bundleID: "com.apple.Safari"))
        fixture.settings.setValue(true, for: AppSettings.browserURLsEnabled(safari))
        let sites = try #require(fixture.call("get_time_totals", [
            "from": .string("2027-01-15"), "group_by": .string("site")
        ]).structured)
        let expected: JSONValue = .array([.object(["name": .string("developer.apple.com"), "seconds": .int(300)])])
        #expect(sites["totals"] == expected)
        #expect(fixture.call("get_time_totals", ["from": .string("2027-01-15"), "group_by": .string("x")]).isError)
        #expect(fixture.call("get_summaries", ["from": .string("2027-01-15"), "granularity": .int(1)]).isError)
    }

    @Test("hourly summaries: pending hours are left out, markers are counted")
    func hourly() throws {
        let fixture = try MCPToolsFixture()
        let repository = fixture.manager.hourlySummaryRepository()
        func hour(_ hoursAgo: Double) -> DateInterval {
            DateInterval(start: MCPToolsFixture.now.addingTimeInterval(-hoursAgo * 3_600), duration: 3_600)
        }
        try repository.save(HourlySummaryRecord(hour: hour(3), state: .summarized(HourlySummary(
            hour: hour(3), text: "Wrote tests.", model: "m", inputTokens: 1, outputTokens: 1
        ))))
        try repository.save(HourlySummaryRecord(hour: hour(2), state: .noActivity))
        try repository.save(HourlySummaryRecord(hour: hour(1), state: .pending(attempts: 1)))
        let result = try #require(fixture.call("get_summaries", [
            "from": .string("2027-01-15"), "granularity": .string("hour")
        ]).structured)
        #expect(result["summaries"]?.arrayValue?.map { $0["summary"] } == [.string("Wrote tests.")])
        #expect(result["without_summary"] == .int(1))
    }

    @Test("screen text is returned for a kept span of the frontmost app, and not for an excluded one")
    func screenText() throws {
        let fixture = try MCPToolsFixture()
        fixture.settings.setValue(true, for: AppSettings.mcpScreenTextEnabled)
        try fixture.app("com.apple.TextEdit", title: "Notes", minutesAgo: 30, length: 10)
        try fixture.app("com.example.vault", title: "Vault", minutesAgo: 15, length: 10)
        let captures = try fixture.manager.captureRepository()
        for (bundleID, minutesAgo, line) in [
            ("com.apple.TextEdit", 25.0, "Shopping list"), ("com.example.vault", 10.0, "Recovery words")
        ] {
            let text = FrameText(
                capturedAt: MCPToolsFixture.now.addingTimeInterval(-minutesAgo * 60), bundleID: bundleID,
                lines: [OCRLine(text: line, confidence: 1, boundingBox: TestCaptures.box)]
            )
            let capture = try #require(PrivacyRules(blocklist: .empty).capture(
                text, thumbnail: TestCaptures.image("thumb", width: 320, height: 200), fullSize: nil
            ))
            _ = try captures.insert(capture)
        }
        fixture.blocklist.save(UserBlocklist(apps: ["com.example.vault"]))
        let result = try #require(fixture.call("get_screen_text").structured)
        let rows = try #require(result["screens"]?.arrayValue)
        #expect(rows.map { $0["text"] } == [.string("Shopping list")])
        #expect(rows.first?["app"] == .string("com.apple.TextEdit"))
    }

    @Test("activity stops at 200,000 characters of text and says it was cut")
    func activityCap() throws {
        let fixture = try MCPToolsFixture()
        fixture.settings.setValue(true, for: AppSettings.mcpTitlesEnabled)
        let filler = String(repeating: "x", count: 600)
        for index in 0..<420 {
            try fixture.app(
                "com.apple.TextEdit", title: "\(index) \(filler)", minutesAgo: Double(index + 1), length: 1
            )
        }
        let result = try #require(fixture.call("get_activity").structured)
        let rows = try #require(result["activity"]?.arrayValue)
        #expect(result["truncated"] == .bool(true))
        let titles = rows.compactMap { $0["title"]?.stringValue }
        let characters = titles.reduce(0) { $0 + $1.count }
        #expect(rows.count < 420)
        #expect(characters <= 200_000)
        // Stopped only because the next title would not fit.
        #expect(characters + (titles.first?.count ?? 0) > 200_000)
    }

    @Test("each call opens the database once and does not keep it")
    func opensPerCall() throws {
        let fixture = try MCPToolsFixture()
        _ = fixture.call("get_time_totals")
        _ = fixture.call("get_summaries")
        #expect(fixture.opens == 2)
    }
}
