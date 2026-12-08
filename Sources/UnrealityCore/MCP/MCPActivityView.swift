import Foundation

/// Stored activity of one interval as the MCP helper may return it (#230,
/// ADR 0004 item 6): checked again against the rules in force now, with the
/// same transforms as the hourly summaries.
///
/// - Spans and screenshots go through ``HourlySummaryInput``'s re-filtering
///   (apps and sites excluded now, Unreality itself and apps without a
///   bundle ID dropped; URLs redacted again; titles kept only where the
///   privacy filter keeps them; screen text only where a kept span of the
///   frontmost app vouches for it, redacted again with ``OCRRedaction``).
/// - Lines that are only a redaction marker are dropped, as the hourly
///   prompt drops them.
/// - Browsers whose URL switch (#72) is off now go further than summaries,
///   since the helper reaches the whole content window: their spans keep
///   only the browser and the time (no URL, host or title), and their
///   screenshots are dropped.
///
/// Which tier may see titles, URLs and screen text is the tools' decision;
/// this type only decides what may be seen at all. `description` and `dump`
/// show counts only.
public struct MCPActivityView: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public struct Span: Sendable, Equatable, CustomReflectable {
        public let appBundleID: String
        /// Lowercased host of ``url``; `nil` for app spans and URLs without one.
        public let host: String?
        public let windowTitle: String?
        public let url: String?
        public let start: Date
        public let end: Date

        public var duration: TimeInterval { end.timeIntervalSince(start) }
        public var customMirror: Mirror { Mirror(self, children: ["app": appBundleID], displayStyle: .struct) }
    }

    public struct Screen: Sendable, Equatable, CustomReflectable {
        public let capturedAt: Date
        public let appBundleID: String
        public let lines: [String]

        public var customMirror: Mirror { Mirror(self, children: ["lines": lines.count], displayStyle: .struct) }
    }

    public let interval: DateInterval
    /// App and web spans clipped to the interval, oldest first.
    public let spans: [Span]
    public let idleSeconds: TimeInterval
    /// Screenshots with text left, oldest first.
    public let screens: [Screen]

    /// - Parameters:
    ///   - events: stored events overlapping `interval`.
    ///   - captures: stored captures taken in `interval`.
    ///   - rules: the privacy rules in force now (``PrivacyRules/current(blocklist:)``).
    ///   - browserURLsEnabled: whether a browser's URL switch is on now.
    public init(
        interval: DateInterval, events: [ActivityEvent], captures: [StoredCapture], rules: PrivacyRules,
        browserURLsEnabled: (KnownBrowser) -> Bool
    ) {
        let input = HourlySummaryInput(hour: interval, events: events, captures: captures, rules: rules)
        func urlsAllowed(_ bundleID: String) -> Bool {
            guard let browser = KnownBrowser.matching(bundleID: bundleID) else { return true }
            return browser.readsURLs && browserURLsEnabled(browser)
        }
        self.interval = interval
        spans = input.activities.map { activity in
            guard urlsAllowed(activity.appBundleID) else {
                return Span(
                    appBundleID: activity.appBundleID, host: nil, windowTitle: nil, url: nil,
                    start: activity.start, end: activity.end
                )
            }
            return Span(
                appBundleID: activity.appBundleID, host: activity.url.flatMap(Self.host),
                windowTitle: activity.windowTitle, url: activity.url, start: activity.start, end: activity.end
            )
        }
        idleSeconds = input.idleSeconds
        screens = input.screens.compactMap { screen in
            guard urlsAllowed(screen.appBundleID) else { return nil }
            let lines = screen.lines.filter { !HourlySummaryPrompt.markers.contains($0) }
            guard !lines.isEmpty else { return nil }
            return Screen(capturedAt: screen.capturedAt, appBundleID: screen.appBundleID, lines: lines)
        }
    }

    static func host(_ url: String) -> String? {
        guard let host = URLComponents(string: url)?.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    public var description: String {
        "MCPActivityView(\(spans.count) spans, \(screens.count) screens, idle: \(Int(idleSeconds)) s)"
    }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
