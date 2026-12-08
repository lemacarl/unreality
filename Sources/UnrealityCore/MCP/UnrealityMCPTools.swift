import Foundation

/// Unreality's read-only MCP tools (#230, ADR 0004 items 5 to 9).
///
/// Every call reads the switches first (``MCPAccess``): with the server off,
/// or the tool's tier off, it returns a tool error and reads nothing. It then
/// rebuilds the privacy rules from the stores, clamps the requested range to
/// the content window, opens the database read-only, reads one snapshot and
/// lets the database go again. Stored text is flattened and capped
/// (``MCPText``); errors name no path or stored value. Never log arguments
/// or results.
public final class UnrealityMCPTools: MCPToolProvider {
    public let tools = MCPToolCatalog.all

    let settings: any SettingsStore
    let blocklist: any BlocklistStore
    let clock: any WallClock
    let calendar: Calendar
    let openDatabase: () throws -> ReadOnlyDatabase
    let formatter = ISO8601DateFormatter()

    /// - Parameters:
    ///   - openDatabase: opens the database for one call; the helper passes
    ///     `ReadOnlyDatabase.open(in:)` on the app's data folder.
    public init(
        settings: any SettingsStore, blocklist: any BlocklistStore, clock: any WallClock, timeZone: TimeZone,
        openDatabase: @escaping () throws -> ReadOnlyDatabase
    ) {
        self.settings = settings
        self.blocklist = blocklist
        self.clock = clock
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        self.openDatabase = openDatabase
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
    }

    public func call(tool name: String, arguments: [String: JSONValue]) -> MCPToolResult {
        let access = MCPAccess(settings: settings)
        guard access.serverEnabled else { return .failure(MCPMessages.serverOff) }
        switch name {
        case MCPToolCatalog.status:
            return .success(status(access))
        case MCPToolCatalog.summaries:
            return run(arguments, maxDays: 31) { try self.summaries($0, $1, arguments) }
        case MCPToolCatalog.totals:
            return run(arguments, maxDays: 31) { try self.totals($0, $1, arguments) }
        case MCPToolCatalog.activity:
            guard access.titles else { return .failure(MCPMessages.titlesOff) }
            return run(arguments, maxDays: 31) { try self.activity($0, $1) }
        case MCPToolCatalog.screenText:
            guard access.screenText else { return .failure(MCPMessages.screenTextOff) }
            return run(arguments, maxDays: 1) { try self.screenText($0, $1) }
        default:
            return .failure(MCPMessages.unknownTool)
        }
    }

    /// An error text when `granularity` or `group_by` is given but not one
    /// of its values (each is listed only by the tool that takes it).
    static func choiceProblem(_ arguments: [String: JSONValue]) -> String? {
        func isOneOf(_ value: JSONValue?, _ allowed: [String]) -> Bool {
            guard let value else { return true }
            return value.stringValue.map(allowed.contains) ?? false
        }
        if !isOneOf(arguments["granularity"], ["hour", "day"]) { return MCPMessages.badGranularity }
        if !isOneOf(arguments["group_by"], ["app", "site", "project"]) { return MCPMessages.badGroupBy }
        return nil
    }

    /// Parses and clamps the range, then runs `body` on one snapshot.
    private func run(
        _ arguments: [String: JSONValue], maxDays: Int,
        _ body: (ReadOnlySnapshot, DateInterval) throws -> [String: JSONValue]
    ) -> MCPToolResult {
        if let problem = Self.choiceProblem(arguments) { return .failure(problem) }
        let interval: DateInterval
        switch MCPRange.parse(arguments, calendar: calendar, maxDays: maxDays) {
        case .success(let parsed):
            interval = clampToContentWindow(parsed)
        case .failure(let problem):
            return .failure(problem.message)
        }
        do {
            let database = try openDatabase()
            var result = try database.read { try body($0, interval) }
            result["from"] = .string(format(interval.start))
            result["to"] = .string(format(interval.end))
            return .success(result)
        } catch let error as ReadOnlyDatabaseError {
            return .failure(MCPMessages.message(for: error))
        } catch {
            return .failure(MCPMessages.unreadable)
        }
    }

    /// Nothing older than the content window, even if retention is late.
    func clampToContentWindow(_ interval: DateInterval) -> DateInterval {
        let days = settings.value(for: AppSettings.contentRetentionDays)
        let cutoff = clock.now().addingTimeInterval(-Double(days) * 86_400)
        let start = max(interval.start, cutoff)
        return DateInterval(start: start, end: max(start, interval.end))
    }

    private func status(_ access: MCPAccess) -> [String: JSONValue] {
        [
            "server": .bool(access.serverEnabled),
            "titles_and_addresses": .bool(access.titles),
            "screen_text": .bool(access.screenText),
            "content_window_days": .int(settings.value(for: AppSettings.contentRetentionDays)),
            "now": .string(format(clock.now()))
        ]
    }

    /// ISO 8601 with the user's UTC offset, to the second.
    func format(_ date: Date) -> String {
        formatter.string(from: date)
    }
}

/// Tool error texts. None names a path, a stored value or the client.
enum MCPMessages {
    static let serverOff = "The Unreality MCP server is turned off. Turn it on in Unreality's Settings."
    static let titlesOff = "Window titles and site addresses are turned off for MCP in Unreality's Settings."
    static let screenTextOff = "Screen text is turned off for MCP in Unreality's Settings."
    static let unknownTool = "Unknown tool."
    static let badGranularity = "\"granularity\" must be \"hour\" or \"day\"."
    static let badGroupBy = "\"group_by\" must be \"app\", \"site\" or \"project\"."
    static let unreadable = "Unreality's data could not be read right now. Try again."

    static func message(for error: ReadOnlyDatabaseError) -> String {
        switch error {
        case .missing: "Unreality has no data yet. Open Unreality first."
        case .notPermitted: "This process may not read Unreality's data."
        case .schemaMismatch:
            "Unreality's data and this server are different versions. Open Unreality (or update it) and try again."
        case .unreadable: unreadable
        }
    }
}
