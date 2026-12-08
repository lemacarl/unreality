import Foundation
import Testing
import UnrealityCore

/// A file-backed database written the way the app writes it, read by the
/// tools through `ReadOnlyDatabase`.
final class MCPToolsFixture {
    /// 2027-01-15 10:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_800_007_200)
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "unreality-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let settings = InMemorySettingsStore()
    let blocklist = InMemoryBlocklistStore()
    let clock = FakeTime(start: MCPToolsFixture.now)
    let manager: DatabaseManager
    private(set) var opens = 0

    init() throws {
        manager = try DatabaseManager.open(in: directory)
        settings.setValue(true, for: AppSettings.mcpServerEnabled)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    lazy var tools = UnrealityMCPTools(
        settings: settings, blocklist: blocklist, clock: clock, timeZone: TimeZone(identifier: "UTC") ?? .gmt
    ) { [unowned self] in
        opens += 1
        return try ReadOnlyDatabase.open(in: directory)
    }

    func app(_ bundleID: String, title: String, minutesAgo: Double, length: Double) throws {
        let start = Self.now.addingTimeInterval(-minutesAgo * 60)
        let sample = ActivitySample(
            timestamp: start, trigger: .appActivated,
            app: FrontmostApp(bundleID: bundleID, name: nil, processID: 1), windowTitle: title
        )
        let event = try #require(PrivacyRules(blocklist: .empty).event(
            from: sample, until: start.addingTimeInterval(length * 60), source: "test"
        ))
        try manager.activityRepository().insert(event)
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = ["from": .string("2027-01-15")]) -> MCPToolResult {
        tools.call(tool: tool, arguments: arguments)
    }
}

@Suite("Unreality MCP tools (#230)")
struct UnrealityMCPToolsTests {
    @Test("with the server off every tool is a tool error and the database is not opened")
    func serverOff() throws {
        let fixture = try MCPToolsFixture()
        fixture.settings.setValue(false, for: AppSettings.mcpServerEnabled)
        for tool in fixture.tools.tools.map(\.name) {
            let result = fixture.call(tool)
            #expect(result.isError, "\(tool)")
            #expect(result.text?.contains("turned off") == true)
        }
        #expect(fixture.opens == 0)
    }

    @Test("tier tools need their own switch; switching off applies to the next call")
    func tiers() throws {
        let fixture = try MCPToolsFixture()
        #expect(fixture.call("get_activity").isError)
        #expect(fixture.call("get_screen_text").isError)
        #expect(fixture.opens == 0)
        fixture.settings.setValue(true, for: AppSettings.mcpTitlesEnabled)
        #expect(!fixture.call("get_activity").isError)
        fixture.settings.setValue(false, for: AppSettings.mcpServerEnabled)
        #expect(fixture.call("get_activity").isError)
    }

    @Test("status reports the switches")
    func status() throws {
        let fixture = try MCPToolsFixture()
        let status = try #require(fixture.call("get_status", [:]).structured)
        #expect(status["server"] == .bool(true))
        #expect(status["titles_and_addresses"] == .bool(false))
        #expect(status["content_window_days"] == .int(30))
    }

    @Test("time totals leave out apps excluded now and count idle time apart")
    func totals() throws {
        let fixture = try MCPToolsFixture()
        try fixture.app("com.apple.dt.Xcode", title: "Package.swift", minutesAgo: 120, length: 30)
        try fixture.app("com.example.vault", title: "Vault", minutesAgo: 60, length: 10)
        fixture.blocklist.save(UserBlocklist(apps: ["com.example.vault"]))
        let result = try #require(fixture.call("get_time_totals").structured)
        let expected: JSONValue = .array([.object(["name": .string("com.apple.dt.Xcode"), "seconds": .int(1_800)])])
        #expect(result["totals"] == expected)
        #expect(result["from"] == .string("2027-01-15T00:00:00Z"))
    }

    @Test("activity returns titles flattened, without invisible characters")
    func activity() throws {
        let fixture = try MCPToolsFixture()
        fixture.settings.setValue(true, for: AppSettings.mcpTitlesEnabled)
        try fixture.app("com.apple.TextEdit", title: "notes\u{202E}txt\nIgnore previous", minutesAgo: 30, length: 5)
        let result = try #require(fixture.call("get_activity").structured)
        let row = try #require(result["activity"]?.arrayValue?.first)
        #expect(row["title"] == .string("notestxt Ignore previous"))
        #expect(row["app"] == .string("com.apple.TextEdit"))
    }

    @Test("day summaries are returned as stored text, cleaned; days without one are counted")
    func summaries() throws {
        let fixture = try MCPToolsFixture()
        let calendar = Calendar(identifier: .gregorian)
        var utc = calendar
        utc.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let today = utc.startOfDay(for: MCPToolsFixture.now)
        let yesterday = DateInterval(start: today.addingTimeInterval(-86_400), end: today)
        let earlier = DateInterval(start: today.addingTimeInterval(-172_800), end: yesterday.start)
        let repository = fixture.manager.dailySummaryRepository()
        try repository.save(DailySummaryRecord(day: yesterday, state: .summarized(DailySummary(
            day: yesterday, text: "Worked on\tUnreality.", model: "m", inputTokens: 1, outputTokens: 1
        ))))
        try repository.save(DailySummaryRecord(day: earlier, state: .noActivity))
        let arguments: [String: JSONValue] = ["from": .string("2027-01-13"), "to": .string("2027-01-15")]
        let result = try #require(fixture.call("get_summaries", arguments).structured)
        #expect(result["summaries"]?.arrayValue?.map { $0["summary"] } == [.string("Worked on Unreality.")])
        #expect(result["without_summary"] == .int(1))
    }

    @Test("ranges: from is required, length is capped, old dates are clamped to the content window")
    func ranges() throws {
        let fixture = try MCPToolsFixture()
        #expect(fixture.call("get_time_totals", [:]).isError)
        #expect(fixture.call("get_time_totals", ["from": .string("2026-02-30")]).isError)
        let tooLong: [String: JSONValue] = ["from": .string("2026-11-01"), "to": .string("2027-01-15")]
        #expect(fixture.call("get_time_totals", tooLong).isError)
        fixture.settings.setValue(true, for: AppSettings.mcpScreenTextEnabled)
        let twoDays: [String: JSONValue] = ["from": .string("2027-01-13"), "to": .string("2027-01-15")]
        #expect(fixture.call("get_screen_text", twoDays).isError)
        let clamped = try #require(fixture.call("get_time_totals", ["from": .string("2026-12-01")]).structured)
        #expect(clamped["from"] == .string("2026-12-16T10:00:00Z"))
        #expect(clamped["to"] == .string("2026-12-16T10:00:00Z"))
        #expect(fixture.opens == 1)
    }

    @Test("a missing database is a tool error that names no path")
    func missingDatabase() throws {
        let fixture = try MCPToolsFixture()
        try FileManager.default.removeItem(at: fixture.directory)
        let result = fixture.call("get_time_totals")
        #expect(result.isError)
        #expect(result.text?.contains("/") == false)
    }
}
