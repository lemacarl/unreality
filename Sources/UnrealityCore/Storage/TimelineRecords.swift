import Foundation
import GRDB

/// The columns of an event the timeline uses: no window title or URL.
public struct TimelineEvent: Sendable, Equatable, Decodable, FetchableRecord {
    /// `nil` for idle events.
    public var appBundleID: String?
    public var startedAt: Date
    public var endedAt: Date
    public var sessionID: Int64?

    public init(appBundleID: String?, startedAt: Date, endedAt: Date, sessionID: Int64?) {
        self.appBundleID = appBundleID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.sessionID = sessionID
    }

    enum CodingKeys: String, CodingKey {
        case appBundleID = "app_bundle_id", startedAt = "started_at", endedAt = "ended_at", sessionID = "session_id"
    }
}

/// Sessions and events overlapping one interval, read for the timeline.
public struct TimelineRecords: Sendable, Equatable {
    public var sessions: [ActivitySession]
    public var events: [TimelineEvent]

    public init(sessions: [ActivitySession], events: [TimelineEvent]) {
        self.sessions = sessions
        self.events = events
    }
}

extension ActivityRepository {
    /// Two separate reads; repositories that can should read one snapshot.
    public func timelineRecords(overlapping interval: DateInterval) throws -> TimelineRecords {
        TimelineRecords(
            sessions: try sessions(overlapping: interval),
            events: try events(overlapping: interval).map {
                TimelineEvent(
                    appBundleID: $0.appBundleID, startedAt: $0.startedAt, endedAt: $0.endedAt, sessionID: $0.sessionID
                )
            }
        )
    }
}

extension GRDBActivityRepository {
    /// Both reads in one transaction (one snapshot); titles and URLs are not loaded.
    func timelineRecords(overlapping interval: DateInterval) throws -> TimelineRecords {
        try writer.read { database in
            let start = Column("started_at"), end = Column("ended_at")
            let sessions = try ActivitySession
                .filter(start < interval.end && (end == nil || end > interval.start))
                .order(start, Column("id"))
                .fetchAll(database)
            let events = try ActivityEvent
                .select(Column("app_bundle_id"), start, end, Column("session_id"))
                .filter(start < interval.end && end > interval.start)
                .order(start, Column("id"))
                .asRequest(of: TimelineEvent.self)
                .fetchAll(database)
            return TimelineRecords(sessions: sessions, events: events)
        }
    }
}
