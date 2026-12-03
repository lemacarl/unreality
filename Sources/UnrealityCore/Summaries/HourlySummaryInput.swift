import Foundation

/// What one hour's summary may be built from (#35): the recorded activity
/// and OCR text of that hour, put through the current privacy rules again.
///
/// Everything here was already filtered when it was stored, but the
/// blocklist or URL setting may have changed since, so before anything can
/// leave the device it is checked again against `rules`:
/// - An app or web event is dropped when its app is excluded now (or is
///   Unreality itself, or has no bundle ID), when its site is excluded now,
///   or when its URL no longer passes; otherwise its URL is redacted again
///   with the current ``URLRedaction`` and its title kept only where the
///   filter keeps it (``PrivacyRules/filter(_:)``).
/// - A capture is dropped when its app is excluded now, and whenever an
///   event dropped above overlaps the moment it was taken (the screenshot
///   may show the excluded site; fails closed). Its text is redacted again
///   line by line with ``OCRRedaction`` and the current URL setting.
/// - Idle spans keep only their length.
///
/// Spans are clipped to the hour. Nothing else is added: the summary can
/// only be built from what was recorded. `description` and `dump` show
/// counts only.
public struct HourlySummaryInput: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// One app or web span, clipped to the hour.
    public struct Activity: Sendable, Equatable, CustomReflectable {
        public let kind: ActivityEventKind
        public let appBundleID: String
        public let windowTitle: String?
        public let url: String?
        public let start: Date
        public let end: Date

        public var duration: TimeInterval { end.timeIntervalSince(start) }
        public var customMirror: Mirror { Mirror(self, children: ["kind": kind], displayStyle: .struct) }
    }

    /// The redacted OCR lines of one kept screenshot.
    public struct Screen: Sendable, Equatable, CustomReflectable {
        public let capturedAt: Date
        public let appBundleID: String
        public let lines: [String]

        public var customMirror: Mirror { Mirror(self, children: ["lines": lines.count], displayStyle: .struct) }
    }

    public let hour: DateInterval
    /// App and web spans that passed the rules, oldest first.
    public let activities: [Activity]
    /// Seconds of the hour recorded as idle.
    public let idleSeconds: TimeInterval
    /// Screenshots that passed the rules and have text left, oldest first.
    public let screens: [Screen]

    /// Whether there is nothing to summarise (idle time alone is not sent).
    public var isEmpty: Bool { activities.isEmpty && screens.isEmpty }

    /// - Parameters:
    ///   - events: the stored events overlapping `hour`
    ///     (``ActivityRepository/events(overlapping:)``).
    ///   - captures: the stored captures taken in `hour`
    ///     (``CaptureRepository/captures(in:)``).
    ///   - rules: the privacy rules in force now.
    public init(hour: DateInterval, events: [ActivityEvent], captures: [StoredCapture], rules: PrivacyRules) {
        let exclusion = CaptureExclusion(blocklist: rules.blocklist)
        var activities: [Activity] = []
        var dropped: [DateInterval] = []
        var idle: TimeInterval = 0
        for event in events {
            let start = max(event.startedAt, hour.start)
            let end = min(event.endedAt, hour.end)
            if event.kind == .idle {
                idle += max(0, end.timeIntervalSince(start))
                continue
            }
            guard let kept = Self.refilter(event, rules: rules, exclusion: exclusion),
                  let bundleID = kept.app.bundleID else {
                dropped.append(DateInterval(start: event.startedAt, end: max(event.startedAt, event.endedAt)))
                continue
            }
            guard end > start else { continue }
            activities.append(Activity(
                kind: kept.url == nil ? .app : .web, appBundleID: bundleID,
                windowTitle: kept.windowTitle, url: kept.url, start: start, end: end
            ))
        }
        var screens: [Screen] = []
        for capture in captures where hour.contains(capture.capturedAt) && capture.capturedAt < hour.end {
            guard !exclusion.excludes(bundleID: capture.appBundleID),
                  !dropped.contains(where: { $0.contains(capture.capturedAt) }) else { continue }
            let lines = OCRRedaction.redact(
                lines: capture.text.components(separatedBy: "\n"), urls: rules.urlRedaction
            ).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            screens.append(Screen(capturedAt: capture.capturedAt, appBundleID: capture.appBundleID, lines: lines))
        }
        self.hour = hour
        self.activities = activities.sorted { $0.start < $1.start }
        idleSeconds = idle
        self.screens = screens.sorted { $0.capturedAt < $1.capturedAt }
    }

    /// `event` as a sample the current rules keep (title and URL as they
    /// would be stored now), or `nil` to drop it.
    private static func refilter(
        _ event: ActivityEvent, rules: PrivacyRules, exclusion: CaptureExclusion
    ) -> ActivitySample? {
        guard let bundleID = event.appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !exclusion.excludes(bundleID: bundleID) else { return nil }
        let sample = ActivitySample(
            timestamp: event.startedAt, trigger: .snapshot,
            app: FrontmostApp(bundleID: bundleID, name: nil, processID: 0),
            windowTitle: event.windowTitle, browserURL: event.url.map(BrowserURLReading.url)
        )
        return rules.filter(sample)
    }

    public var description: String {
        "HourlySummaryInput(\(activities.count) activities, \(screens.count) screens, idle: \(Int(idleSeconds)) s)"
    }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
