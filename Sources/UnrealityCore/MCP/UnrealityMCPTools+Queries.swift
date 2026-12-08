import Foundation

/// The queries behind each tool. Each runs inside one snapshot.
extension UnrealityMCPTools {
    static let maxRows = 500
    static let maxCharacters = 200_000

    /// Captures are read only for screen text; other tools pass none.
    func activityView(
        _ snapshot: ReadOnlySnapshot, _ interval: DateInterval, screens: Bool = false
    ) throws -> MCPActivityView {
        let captures = try screens ? snapshot.captures(in: interval) : []
        return MCPActivityView(
            interval: interval, events: try snapshot.events(overlapping: interval),
            captures: captures,
            rules: PrivacyRules.current(blocklist: blocklist),
            browserURLsEnabled: { self.settings.value(for: AppSettings.browserURLsEnabled($0)) }
        )
    }

    /// Stored summaries with text; hours or days without one are counted.
    func summaries(
        _ snapshot: ReadOnlySnapshot, _ interval: DateInterval, _ arguments: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        let hourly = arguments["granularity"]?.stringValue == "hour"
        var entries: [(period: DateInterval, text: String?)] = []
        if hourly {
            for record in try snapshot.hourlySummaries(in: interval) {
                if case .pending = record.state { continue }
                if case .summarized(let summary) = record.state {
                    entries.append((record.hour, summary.text))
                } else {
                    entries.append((record.hour, nil))
                }
            }
        } else {
            for record in try snapshot.dailySummaries(in: interval) {
                if case .pending = record.state { continue }
                if case .summarized(let summary) = record.state {
                    entries.append((record.day, summary.text))
                } else {
                    entries.append((record.day, nil))
                }
            }
        }
        var budget = Self.maxCharacters
        var rows: [JSONValue] = []
        var truncated = false
        for (period, text) in entries {
            guard let text else { continue }
            let clean = MCPText.clean(text, limit: MCPText.summaryLimit)
            guard rows.count < Self.maxRows, clean.count <= budget else {
                truncated = true
                break
            }
            budget -= clean.count
            rows.append(.object([
                "start": .string(format(period.start)), "end": .string(format(period.end)), "summary": .string(clean)
            ]))
        }
        return [
            "granularity": .string(hourly ? "hour" : "day"), "summaries": .array(rows),
            "without_summary": .int(entries.count(where: { $0.text == nil })), "truncated": .bool(truncated)
        ]
    }

    func totals(
        _ snapshot: ReadOnlySnapshot, _ interval: DateInterval, _ arguments: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        let groupBy = arguments["group_by"]?.stringValue ?? "app"
        let view = try activityView(snapshot, interval)
        var seconds: [String: TimeInterval] = [:]
        switch groupBy {
        case "site":
            for span in view.spans { if let host = span.host { seconds[host, default: 0] += span.duration } }
        case "project":
            let names = Dictionary(try snapshot.projects().map { ($0.id, $0.name) }) { first, _ in first }
            let rules = ProjectRuleSet(try snapshot.projectRules())
            let events = view.spans.map { span in
                ActivityEvent(
                    kind: span.url == nil ? .app : .web, appBundleID: span.appBundleID, windowTitle: span.windowTitle,
                    url: span.url, startedAt: span.start, endedAt: span.end, source: "mcp"
                )
            }
            for time in ProjectTotals.compute(events: events, rules: rules, in: interval) {
                let name: String
                switch time.bucket {
                case .project(let id): name = names[id] ?? "Unassigned"
                case .unassigned: name = "Unassigned"
                }
                seconds[MCPText.clean(name, limit: MCPText.titleLimit), default: 0] += time.seconds
            }
        default:
            for span in view.spans { seconds[span.appBundleID, default: 0] += span.duration }
        }
        let rows = seconds.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(Self.maxRows)
            .map { JSONValue.object(["name": .string($0.key), "seconds": .int(Int($0.value.rounded()))]) }
        return [
            "group_by": .string(["site", "project"].contains(groupBy) ? groupBy : "app"),
            "totals": .array(rows), "idle_seconds": .int(Int(view.idleSeconds.rounded())),
            "truncated": .bool(seconds.count > Self.maxRows)
        ]
    }

    func activity(_ snapshot: ReadOnlySnapshot, _ interval: DateInterval) throws -> [String: JSONValue] {
        var budget = Self.maxCharacters
        var rows: [JSONValue] = []
        var truncated = false
        for span in try activityView(snapshot, interval).spans {
            let title = span.windowTitle.map { MCPText.clean($0, limit: MCPText.titleLimit) }
            let url = span.url.map { MCPText.clean($0, limit: MCPText.urlLimit) }
            let size = (title?.count ?? 0) + (url?.count ?? 0)
            guard rows.count < Self.maxRows, size <= budget else {
                truncated = true
                break
            }
            budget -= size
            var row: [String: JSONValue] = [
                "app": .string(span.appBundleID), "start": .string(format(span.start)), "end": .string(format(span.end))
            ]
            if let title { row["title"] = .string(title) }
            if let url { row["url"] = .string(url) }
            rows.append(.object(row))
        }
        return ["activity": .array(rows), "truncated": .bool(truncated)]
    }

    func screenText(_ snapshot: ReadOnlySnapshot, _ interval: DateInterval) throws -> [String: JSONValue] {
        var budget = Self.maxCharacters
        var rows: [JSONValue] = []
        var truncated = false
        for screen in try activityView(snapshot, interval, screens: true).screens {
            let text = MCPText.clean(screen.lines.joined(separator: " / "), limit: MCPText.screenLimit)
            guard rows.count < Self.maxRows, text.count <= budget else {
                truncated = true
                break
            }
            budget -= text.count
            rows.append(.object([
                "captured_at": .string(format(screen.capturedAt)), "app": .string(screen.appBundleID),
                "text": .string(text)
            ]))
        }
        return ["screens": .array(rows), "truncated": .bool(truncated)]
    }
}
