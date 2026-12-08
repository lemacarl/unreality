import Foundation
import GRDB

/// Errors raised by `ActivityRepository` and `CaptureRepository` beyond
/// SQLite's own.
public enum StorageError: Error, Equatable {
    /// No session has the given id.
    case sessionNotFound(Int64)
    /// A capture just inserted could not be read back.
    case captureNotFound(Int64)
    /// A stored thumbnail is in a format this version cannot read.
    case unknownThumbnailFormat(String)
    /// Rows were deleted and committed, but the write-ahead log could not be
    /// truncated because another connection held a read snapshot
    /// (`SQLITE_BUSY` or `SQLITE_LOCKED`), so old page images may still be
    /// in `-wal` until a later truncation succeeds. Other checkpoint errors
    /// are rethrown as they are.
    case wipePending
    /// This many `raw_captures` rows named a file the raw-capture folder
    /// refuses to touch (not a name the store creates). Their rows were
    /// deleted; any such file was left alone.
    case invalidRawFileNames(Int)
    /// An hourly summary record that cannot be stored: `.unreadable`, or a
    /// summary of another hour than its record's (#151).
    case unstorableSummaryRecord
}

/// Reads and writes recorded activity. Calls are synchronous and thread-safe;
/// call them off the main actor.
public protocol ActivityRepository: Sendable {
    /// Inserts `event` and returns the stored event with its new `id`.
    ///
    /// Takes only a ``FilteredEvent``, which only ``PrivacyFilter`` creates,
    /// so excluded or unredacted activity cannot be stored by construction.
    @discardableResult
    func insert(_ event: FilteredEvent) throws -> ActivityEvent

    /// Events overlapping `interval` (half-open: `startedAt < end` and
    /// `endedAt > start`), oldest first. A zero-length event at exactly
    /// `interval.start`, or a zero-length `interval`, matches nothing.
    func events(overlapping interval: DateInterval) throws -> [ActivityEvent]

    /// Opens a session starting at `date`.
    func startSession(at date: Date) throws -> ActivitySession

    /// Closes session `id` at `date`. Ending an already-ended session
    /// overwrites its end. Throws `StorageError.sessionNotFound` for an
    /// unknown id, and a database error when `date` is before the start.
    func endSession(id: Int64, at date: Date) throws

    /// Sessions overlapping `interval` (half-open; open sessions extend to
    /// the future), oldest first.
    func sessions(overlapping interval: DateInterval) throws -> [ActivitySession]

    /// Sessions and events (without titles or URLs) overlapping `interval`,
    /// and the presence samples taken in it, for the timeline. The default
    /// makes two reads and returns no presence; the GRDB repository reads
    /// all three in one transaction.
    func timelineRecords(overlapping interval: DateInterval) throws -> TimelineRecords

    /// Retention hook: deletes events whose end is strictly before `cutoff`
    /// (an event spanning the cutoff stays), then truncates the write-ahead
    /// log so no copy of the deleted rows stays on disk.
    /// - Returns: the number of events deleted.
    @discardableResult
    func deleteEvents(endedBefore cutoff: Date) throws -> Int

    /// Retention hook: deletes closed sessions whose end is strictly before
    /// `cutoff`, then truncates the write-ahead log. Open sessions are never
    /// deleted. Remaining events of those sessions keep their rows with no
    /// session.
    /// - Returns: the number of sessions deleted.
    @discardableResult
    func deleteSessions(endedBefore cutoff: Date) throws -> Int
}

/// GRDB-backed `ActivityRepository`. Created by `DatabaseManager`.
struct GRDBActivityRepository: ActivityRepository {
    let writer: any DatabaseWriter

    /// Columns shared by `events` and `sessions`.
    private enum Columns {
        static let id = Column("id")
        static let startedAt = Column("started_at")
        static let endedAt = Column("ended_at")
    }

    func insert(_ event: FilteredEvent) throws -> ActivityEvent {
        let record = try writer.write { database in try EventInsertRecord(event).inserted(database) }
        return ActivityEvent(event, id: record.id)
    }

    func events(overlapping interval: DateInterval) throws -> [ActivityEvent] {
        try writer.read { database in try Self.events(overlapping: interval, in: database) }
    }

    /// The query behind ``events(overlapping:)``, shared with ``ReadOnlySnapshot``.
    static func events(overlapping interval: DateInterval, in database: Database) throws -> [ActivityEvent] {
        try ActivityEvent
            .filter(Columns.startedAt < interval.end && Columns.endedAt > interval.start)
            .order(Columns.startedAt, Columns.id)
            .fetchAll(database)
    }

    func startSession(at date: Date) throws -> ActivitySession {
        try writer.write { database in try ActivitySession(startedAt: date).inserted(database) }
    }

    func endSession(id: Int64, at date: Date) throws {
        try writer.write { database in
            let changed = try ActivitySession
                .filter(key: id)
                .updateAll(database, Columns.endedAt.set(to: date))
            guard changed > 0 else { throw StorageError.sessionNotFound(id) }
        }
    }

    func sessions(overlapping interval: DateInterval) throws -> [ActivitySession] {
        try writer.read { database in
            let stillOpenAtStart = Columns.endedAt == nil || Columns.endedAt > interval.start
            return try ActivitySession
                .filter(Columns.startedAt < interval.end && stillOpenAtStart)
                .order(Columns.startedAt, Columns.id)
                .fetchAll(database)
        }
    }

    func deleteEvents(endedBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try ActivityEvent.filter(Columns.endedAt < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }

    func deleteSessions(endedBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try ActivitySession.filter(Columns.endedAt != nil && Columns.endedAt < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }

    /// Closes every open session at the end of its last event, and deletes
    /// open sessions without events. See `DatabaseManager.repairOpenSessions()`.
    func repairOpenSessions() throws -> Int {
        let repaired = try writer.write { database in
            // Dates are stored as fixed-format text, so max() orders them.
            try database.execute(sql: """
                UPDATE sessions
                SET ended_at = max(started_at, (SELECT max(ended_at) FROM events WHERE session_id = sessions.id))
                WHERE ended_at IS NULL AND EXISTS (SELECT 1 FROM events WHERE session_id = sessions.id)
                """)
            let closed = database.changesCount
            try database.execute(sql: "DELETE FROM sessions WHERE ended_at IS NULL")
            return closed + database.changesCount
        }
        if repaired > 0 { try writer.truncateWriteAheadLog() }
        return repaired
    }
}

extension DatabaseWriter {
    /// `secure_delete` zeroes deleted rows only in the main file; automatic
    /// (PASSIVE) checkpoints leave their copies in `-wal`. A TRUNCATE
    /// checkpoint copies the log back and empties it. The barrier waits for
    /// readers of this pool so the checkpoint is not blocked by them; a read
    /// snapshot held by another connection still is, and that failure is
    /// thrown as ``StorageError/wipePending``. No-op without a WAL.
    func truncateWriteAheadLog() throws {
        do {
            try barrierWriteWithoutTransaction { database in
                _ = try database.checkpoint(.truncate)
            }
        } catch let error as DatabaseError where [ResultCode.SQLITE_BUSY, .SQLITE_LOCKED].contains(error.resultCode) {
            throw StorageError.wipePending
        }
    }
}
