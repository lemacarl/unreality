import Foundation

/// Time spent in one app within a timeline session.
public struct TimelineAppUsage: Sendable, Equatable {
    public let bundleID: String
    public let duration: TimeInterval

    public init(bundleID: String, duration: TimeInterval) {
        self.bundleID = bundleID
        self.duration = duration
    }
}

/// One row of the day timeline: a stored session clipped to the day, or
/// the untracked gap between two sessions.
public enum TimelineEntry: Sendable, Equatable {
    case session(TimelineSession)
    case gap(DateInterval)

    public var interval: DateInterval {
        switch self {
        case let .session(session): session.interval
        case let .gap(interval): interval
        }
    }
}

/// A stored session as shown on one day.
public struct TimelineSession: Sendable, Equatable {
    /// The session's time clipped to the day (and, while open, to now).
    public let interval: DateInterval
    /// The session started before this day.
    public let continuesFromPreviousDay: Bool
    /// The session ends after this day.
    public let continuesToNextDay: Bool
    /// The session is still open (it extends to now).
    public let isOpen: Bool
    /// Time per app within `interval`, longest first.
    public let apps: [TimelineAppUsage]
    /// Presence checks taken within `interval` (#33), oldest first. A face
    /// in view is not necessarily the user's, and time without a check is
    /// unknown, not absent.
    public let presence: [PresenceSample]

    public init(
        interval: DateInterval,
        continuesFromPreviousDay: Bool,
        continuesToNextDay: Bool,
        isOpen: Bool,
        apps: [TimelineAppUsage],
        presence: [PresenceSample] = []
    ) {
        self.interval = interval
        self.continuesFromPreviousDay = continuesFromPreviousDay
        self.continuesToNextDay = continuesToNextDay
        self.isOpen = isOpen
        self.apps = apps
        self.presence = presence
    }

    /// Checks that saw at least one face.
    public var presentCount: Int { presence.count(where: \.isPresent) }
}

/// The stored sessions of one local day, ready to display. Built only from
/// what storage returns: it adds nothing and reads nothing else.
public struct TimelineDay: Sendable, Equatable {
    /// The day, from local midnight to the next (23 or 25 hours across a
    /// daylight-saving change).
    public let interval: DateInterval
    /// Sessions and the gaps between them, oldest first.
    public let entries: [TimelineEntry]

    public init(interval: DateInterval, entries: [TimelineEntry]) {
        self.interval = interval
        self.entries = entries
    }

    public var isEmpty: Bool { entries.isEmpty }

    public var sessions: [TimelineSession] {
        entries.compactMap { entry in
            if case let .session(session) = entry { return session }
            return nil
        }
    }

    /// Total time in sessions on this day. Sessions never overlap
    /// (aggregation writes one at a time), so their durations add up.
    public var trackedDuration: TimeInterval {
        sessions.reduce(0) { $0 + $1.interval.duration }
    }

    /// Clips `sessions` to `day` and lists the gaps between them. An open
    /// session extends to `now`; sessions or parts of them after `now` are
    /// not shown. App usage comes from activity `events` of each session
    /// (idle events have no session and no app), clipped the same way.
    /// Time in apps that `excludes` matches now (an app excluded after its
    /// activity was stored) is cut out of its session and shown as a gap.
    /// Each `presence` sample goes to the shown session piece it was taken
    /// in (half-open); samples outside every piece (in a gap, in hidden
    /// time, after now) are not shown.
    public static func build(
        day: DateInterval,
        sessions: [ActivitySession],
        events: [TimelineEvent],
        presence: [PresenceSample] = [],
        now: Date,
        excludes: (String) -> Bool = { _ in false }
    ) -> TimelineDay {
        let visibleEnd = min(day.end, now)
        var entries: [TimelineEntry] = []
        var coveredUntil: Date?
        for session in sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            let end = session.endedAt ?? now
            let start = max(session.startedAt, day.start)
            let clippedEnd = min(end, visibleEnd)
            guard clippedEnd > start else { continue }
            let own = events.filter { $0.sessionID != nil && $0.sessionID == session.id }
            let hidden = own.filter { $0.appBundleID.map(excludes) ?? false }
            let shown = own.filter { !($0.appBundleID.map(excludes) ?? false) }
            let pieces = subtracting(
                hidden.map { ($0.startedAt, $0.endedAt) }, from: DateInterval(start: start, end: clippedEnd)
            )
            for piece in pieces {
                if let coveredUntil, piece.start > coveredUntil {
                    entries.append(.gap(DateInterval(start: coveredUntil, end: piece.start)))
                }
                coveredUntil = max(coveredUntil ?? piece.end, piece.end)
                let isLast = piece.end == clippedEnd
                entries.append(.session(TimelineSession(
                    interval: piece,
                    continuesFromPreviousDay: piece.start == start && session.startedAt < day.start,
                    continuesToNextDay: isLast && end > day.end,
                    isOpen: isLast && session.endedAt == nil,
                    apps: usage(of: shown, within: piece),
                    presence: presence
                        .filter { $0.sampledAt >= piece.start && $0.sampledAt < piece.end }
                        .sorted { $0.sampledAt < $1.sampledAt }
                )))
            }
        }
        return TimelineDay(interval: day, entries: entries)
    }

    /// `interval` minus the `hidden` spans, as the remaining pieces in order.
    private static func subtracting(_ hidden: [(Date, Date)], from interval: DateInterval) -> [DateInterval] {
        var pieces: [DateInterval] = []
        var cursor = interval.start
        for (start, end) in hidden.sorted(by: { $0.0 < $1.0 }) where end > cursor && start < interval.end {
            if start > cursor { pieces.append(DateInterval(start: cursor, end: start)) }
            cursor = end
        }
        if cursor < interval.end { pieces.append(DateInterval(start: cursor, end: interval.end)) }
        return pieces
    }

    private static func usage(of events: [TimelineEvent], within interval: DateInterval) -> [TimelineAppUsage] {
        var totals: [String: TimeInterval] = [:]
        for event in events {
            guard let bundleID = event.appBundleID else { continue }
            let overlap = min(event.endedAt, interval.end).timeIntervalSince(max(event.startedAt, interval.start))
            if overlap > 0 { totals[bundleID, default: 0] += overlap }
        }
        return totals
            .map { TimelineAppUsage(bundleID: $0.key, duration: $0.value) }
            .sorted { ($0.duration, $1.bundleID) > ($1.duration, $0.bundleID) }
    }
}
