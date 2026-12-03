import Foundation
import GRDB

/// Delete-all (#43): empties the database and the raw-capture folder.
extension DatabaseManager {
    /// Tables delete-all keeps: GRDB's record of applied migrations, which
    /// holds no captured data. Every other table, including ones added by
    /// later migrations (hourly summaries, #151), is emptied, so a new table
    /// is covered without changing this code.
    static let tablesKeptByDeleteAll: Set<String> = ["grdb_migrations"]

    /// Deletes everything Unreality recorded: every row of every table
    /// (activity, sessions, captures with their thumbnails and text, raw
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
    /// and exclusions (UserDefaults) are not touched.
    ///
    /// The rows are deleted even when a file cannot be; that file's error is
    /// thrown afterwards (it is untracked by then, so the next launch or
    /// retention run deletes it). When only the final truncation fails
    /// because another connection holds a read, throws
    /// ``StorageError/wipePending``: everything is deleted, but old page
    /// images may stay in `-wal` until retention's next
    /// `finishPendingWipe()`.
    /// - Returns: the number of rows and the number of files deleted.
    @discardableResult
    public func deleteAllData() throws -> DeleteAllResult {
        let folder = directory.map { RawCaptureFolder(directory: $0.appending(path: Self.rawCaptureFolderName)) }
        return try deleteAllData(folder: folder)
    }

    /// As ``deleteAllData()``, with the raw-capture folder given (tests;
    /// `nil` for none).
    func deleteAllData(folder: RawCaptureFolder?) throws -> DeleteAllResult {
        let (result, fileError) = try writer.write { database -> (DeleteAllResult, (any Error)?) in
            var result = DeleteAllResult()
            for table in try Self.dataTables(database) {
                try database.execute(sql: "DELETE FROM \(table.quotedDatabaseIdentifier)")
                result.rowsDeleted += database.changesCount
            }
            // Autoincrement counters would show how many rows there were.
            if try database.tableExists("sqlite_sequence") {
                try database.execute(sql: "DELETE FROM sqlite_sequence")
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
            try? writer.vacuum()
            try writer.truncateWriteAheadLog()
        } catch {
            wipeError = error
        }
        if let error = fileError ?? wipeError { throw error }
        return result
    }

    /// Names of the tables delete-all empties.
    static func dataTables(_ database: Database) throws -> [String] {
        try String.fetchAll(database, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name
            """).filter { !tablesKeptByDeleteAll.contains($0) }
    }

    /// Names of the tables delete-all empties (for tests).
    func dataTableNames() throws -> [String] {
        try writer.read { try Self.dataTables($0) }
    }

    /// Rows in `table` (for tests).
    func rowCount(of table: String) throws -> Int {
        try writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \(table.quotedDatabaseIdentifier)") ?? 0 }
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
