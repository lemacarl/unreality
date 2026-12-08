import Foundation
import Testing
import UnrealityCore

@Suite("Unreality MCP tools: projects and limits (#230)")
struct UnrealityMCPToolsLimitsTests {
    @Test("project totals use the stored rules and return names, never rule text")
    func projectTotals() throws {
        let fixture = try MCPToolsFixture()
        let projects = try fixture.manager.projectRepository()
        let client = try projects.addProject(named: "Client A")
        try projects.replaceRules([ProjectRule(projectID: client.id, titleContains: "Invoice")])
        try fixture.app("com.apple.TextEdit", title: "Invoice 12", minutesAgo: 120, length: 20)
        try fixture.app("com.apple.TextEdit", title: "Shopping", minutesAgo: 60, length: 10)
        let result = try #require(fixture.call("get_time_totals", [
            "from": .string("2027-01-15"), "group_by": .string("project")
        ]).structured)
        let expected: JSONValue = .array([
            .object(["name": .string("Client A"), "seconds": .int(1_200)]),
            .object(["name": .string("Unassigned"), "seconds": .int(600)])
        ])
        #expect(result["totals"] == expected)
        #expect(result["group_by"] == .string("project"))
        #expect(try JSONValue.object(result).encodedLine().contains("Invoice") == false)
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
