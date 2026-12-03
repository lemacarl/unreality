import Foundation
import GRDB

/// Delete-all (#43): empties the database and the raw-capture folder.
extension DatabaseManager {
    /// The user's own configuration kept in the database: projects and
    /// their grouping rules (#37). Delete-all keeps them like the settings;
    /// the export includes them (it belongs to the owner).
    static let configurationTables: Set<String> = ["projects", "project_rules"]

    private static let keptCounters = " WHERE name NOT IN ("
        + configurationTables.sorted().map { "'\($0)'" }.joined(separator: ", ") + ")"

    /// Tables delete-all keeps: GRDB's record of applied migrations, which
    /// holds no captured data, and ``configurationTables``. Every other table, including ones added by
    /// later migrations (hourly summaries, #151), is emptied, so a new table
    /// is covered without changing this code. A later table that holds
    /// state rather than recorded data must be added here.
    static let tablesKeptByDeleteAll: Set<String> = configurationTables.union(["grdb_migrations"])

    /// Deletes everything Unreality recorded: every row of every table but
    /// ``tablesKeptByDeleteAll`` (activity, sessions, captures with their thumbnails and text, raw
    /// capture rows, presence checks, and any table a later migration adds)
    /// and every capture file in the raw-capture folder, then truncates the
    /// write-ahead log, compacts the database (`VACUUM`, best effort) and
    /// truncates the log again. `secure_delete` zeroes the deleted pages.
    ///
    /// Stop every writer first and wait for writes under way (capture,
    /// recorder, retention, presence, summaries): a row written after the
    /// delete stays. Rows and files are deleted inside one write, so an
    /// insert cannot land between them. Only names the store creates are
    /// deleted from the folder; anything else in it is left alone. Settings
    /// and exclusions (UserDefaults) and the projects and grouping rules
    /// (``configurationTables``) are not touched.
    ///
    /// The rows are deleted even when a file cannot be; that file's error is
    /// thrown afterwards (it is untracked by then, so the next launch or
    /// retention run deletes it). When a truncation is blocked because
    /// another connection holds a read, throws ``StorageError/wipePending``
    /// (and skips `VACUUM`): everything is deleted and zeroed, but old page
    /// images may stay in `-wal` until a later `finishPendingWipe()`. A file
    /// error wins over `wipePending`, as in `deleteRawCaptures`.
    ///
    /// IDs of the emptied tables start again at 1 afterwards (their counters
    /// are reset), so an ID held in memory from before the delete may name a
    /// new row; project ids continue.
    /// - Returns: the number of rows and the number of files deleted.
    @discardableResult
    public func deleteAllData() throws -> DeleteAllResult {
        let folder = directory.map { RawCaptureFolder(directory: $0.appending(path: Self.rawCaptureFolderName)) }
        return try deleteAllData(folder: folder)
    }

    /// As ``deleteAllData()``, with the raw-capture folder given (tests;
    /// `nil` for none). `compacts: false` skips `VACUUM`, so tests can show
    /// that zeroing alone leaves nothing behind.
    func deleteAllData(folder: RawCaptureFolder?, compacts: Bool = true) throws -> DeleteAllResult {
        let (result, fileError) = try writer.write { database -> (DeleteAllResult, (any Error)?) in
            var result = DeleteAllResult()
            for table in try Self.dataTables(database) {
                try database.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
                result.rowsDeleted += database.changesCount
            }
            // Autoincrement counters would show how many rows there were;
            // index statistics (`ANALYZE`) can hold sampled keys.
            // The counters of ``configurationTables`` stay, so a project id is
            // never given again to a new project.
            for table in ["sqlite_sequence", "sqlite_stat1", "sqlite_stat4"] where try database.tableExists(table) {
                let filter = table == "sqlite_sequence" ? Self.keptCounters : ""
                try database.execute(sql: "DELETE FROM \(table)" + filter)
            }
            guard let folder else { return (result, nil) }
            var fileError: (any Error)?
            do {
                for name in try folder.captureFileNames() {
                    do {
                        try folder.remove(name)
                        result.filesDeleted += 1
                    } catch {
                        fileError = fileError ?? error
                    }
                }
            } catch {
                fileError = fileError ?? error
            }
            return (result, fileError)
        }
        var wipeError: (any Error)?
        do {
            try writer.truncateWriteAheadLog()
            // Only compaction: the deleted pages are zeroed already, so a
            // failed VACUUM (another connection writing) is not an error.
            if compacts { try? writer.vacuum() }
            try writer.truncateWriteAheadLog()
        } catch {
            wipeError = error
        }
        if let error = fileError ?? wipeError { throw error }
        return result
    }

    /// Names of the tables delete-all empties: ordinary and virtual tables
    /// of the main schema. Shadow tables (an FTS index's storage) are left
    /// out, because emptying a virtual table empties them and deleting from
    /// them directly corrupts the index; SQLite's own tables are emptied
    /// separately.
    static func dataTables(_ database: Database) throws -> [String] {
        try String.fetchAll(database, sql: """
            SELECT name FROM pragma_table_list
            WHERE schema = 'main' AND type IN ('table', 'virtual') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
            ORDER BY name
            """).filter { !tablesKeptByDeleteAll.contains($0) }
    }
}

/// What ``DatabaseManager/deleteAllData()`` deleted. Counts only.
public struct DeleteAllResult: Sendable, Equatable {
    public var rowsDeleted = 0
    public var filesDeleted = 0

    public init(rowsDeleted: Int = 0, filesDeleted: Int = 0) {
        self.rowsDeleted = rowsDeleted
        self.filesDeleted = filesDeleted
    }
}
