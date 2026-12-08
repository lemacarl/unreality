import Foundation
import GRDB

/// Why ``ReadOnlyDatabase`` cannot serve. Carries no path or stored value:
/// the data path holds the macOS user name.
public enum ReadOnlyDatabaseError: Error, Equatable, Sendable {
    /// No database file: Unreality has not run yet, or its data folder was removed.
    case missing
    /// The file exists but this process may not read it (for example a sandboxed client).
    case notPermitted
    /// The applied migrations are not exactly the ones this build knows:
    /// Unreality must be opened (to migrate) or this build updated.
    case schemaMismatch
    /// SQLite could not open or read the file.
    case unreadable
}

/// Read-only access to Unreality's database for the MCP helper (#230,
/// ADR 0004 item 4), from a process other than the app.
///
/// Unlike ``DatabaseManager`` it never creates the folder or the file, never
/// migrates, never changes file modes or the journal mode, and hands out no
/// repository that writes. The connection is SQLite read-only
/// (`SQLITE_OPEN_READONLY`, never `immutable`, which would return rows
/// deleted only in the write-ahead log), with the app's own pragmas
/// (`secure_delete`, `temp_store = MEMORY`, statement arguments kept out of
/// errors) and a short busy timeout. SQLite may still create the `-wal` and
/// `-shm` files, with the database's owner-only mode, when the app is not
/// running.
///
/// Every ``read(_:)`` checks the schema and runs its body in one read
/// transaction (one snapshot); nothing is held between calls, so retention's
/// and delete-all's log truncation is delayed by at most one read.
public final class ReadOnlyDatabase: Sendable {
    private let queue: DatabaseQueue

    private init(queue: DatabaseQueue) {
        self.queue = queue
    }

    /// Opens `unreality.sqlite` in `directory` (the app's
    /// ``DatabaseManager/defaultDirectory()`` folder) read-only.
    public static func open(in directory: URL) throws -> ReadOnlyDatabase {
        let path = directory.appending(path: DatabaseManager.fileName).path(percentEncoded: false)
        let files = FileManager.default
        guard files.fileExists(atPath: path) else { throw ReadOnlyDatabaseError.missing }
        guard files.isReadableFile(atPath: path) else { throw ReadOnlyDatabaseError.notPermitted }
        var configuration = DatabaseManager.configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(2)
        do {
            return ReadOnlyDatabase(queue: try DatabaseQueue(path: path, configuration: configuration))
        } catch {
            throw ReadOnlyDatabaseError.unreadable
        }
    }

    /// The app's data folder, without creating it (``DatabaseManager/defaultDirectory()`` creates it).
    public static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appending(path: AppIdentity.bundleIdentifier, directoryHint: .isDirectory)
    }

    /// Runs `body` on one snapshot, after checking that the applied
    /// migrations are exactly the ones this build knows.
    /// - Throws: only ``ReadOnlyDatabaseError``; any other error, from SQLite,
    /// decoding or `body`, becomes ``ReadOnlyDatabaseError/unreadable``.
    public func read<T>(_ body: (ReadOnlySnapshot) throws -> T) throws -> T {
        do {
            return try queue.read { database in
                let migrator = Migrations.migrator
                guard try migrator.hasCompletedMigrations(database), try !migrator.hasBeenSuperseded(database) else {
                    throw ReadOnlyDatabaseError.schemaMismatch
                }
                return try body(ReadOnlySnapshot(database: database))
            }
        } catch let error as ReadOnlyDatabaseError {
            throw error
        } catch {
            // Never pass on another error: GRDB's row decoding errors print
            // the whole row (titles, URLs, screen text).
            throw ReadOnlyDatabaseError.unreadable
        }
    }
}

/// One read transaction of ``ReadOnlyDatabase``; valid only inside
/// ``ReadOnlyDatabase/read(_:)``. The queries are the repositories' own.
/// Never log what these return.
public struct ReadOnlySnapshot {
    let database: Database

    /// Like ``ActivityRepository/events(overlapping:)``.
    public func events(overlapping interval: DateInterval) throws -> [ActivityEvent] {
        try GRDBActivityRepository.events(overlapping: interval, in: database)
    }

    /// Like ``CaptureRepository/captures(in:)`` (no thumbnails).
    public func captures(in interval: DateInterval) throws -> [StoredCapture] {
        try GRDBCaptureRepository.captures(in: interval, database: database)
    }

    /// Like ``HourlySummaryRepository/records(in:)``.
    public func hourlySummaries(in interval: DateInterval) throws -> [HourlySummaryRecord] {
        try GRDBHourlySummaryRepository.records(in: interval, database: database)
    }

    /// Like ``DailySummaryRepository/records(in:)``.
    public func dailySummaries(in interval: DateInterval) throws -> [DailySummaryRecord] {
        try GRDBDailySummaryRepository.records(in: interval, database: database)
    }

    /// Like ``ProjectRepository/projects()``.
    public func projects() throws -> [Project] {
        try GRDBProjectRepository.projects(database)
    }

    /// Like ``ProjectRepository/rules()``.
    public func projectRules() throws -> [ProjectRule] {
        try GRDBProjectRepository.rules(database)
    }
}
