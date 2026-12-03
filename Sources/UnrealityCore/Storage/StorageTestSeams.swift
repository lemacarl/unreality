import Foundation
import GRDB

/// Internal hooks for the core's tests, which may not use GRDB directly
/// (CONTRIBUTING, "Lint rules"). Nothing in the app calls them.
extension DatabaseManager {
    /// Inserts a `raw_captures` row naming `fileName`, as a tampered or
    /// older database could hold.
    func insertRawCaptureRow(fileName: String, capturedAt: Date) throws {
        try writer.write { database in
            try database.execute(
                sql: "INSERT INTO raw_captures (captured_at, file_name) VALUES (?, ?)",
                arguments: [capturedAt, fileName]
            )
        }
    }

    /// Inserts an `hourly_summaries` row with any status and gap reason,
    /// as a newer build or a damaged database could hold.
    func insertSummaryRow(hour: DateInterval, status: String, gapReason: String? = nil) throws {
        try writer.write { database in
            try database.execute(
                sql: "INSERT INTO hourly_summaries (hour_start, hour_end, status, gap_reason) VALUES (?, ?, ?, ?)",
                arguments: [hour.start, hour.end, status, gapReason]
            )
        }
    }

    /// Inserts a `daily_summaries` row with any status, as a newer build or
    /// a damaged database could hold (#179).
    func insertDailySummaryRow(day: DateInterval, status: String, gapReason: String? = nil) throws {
        try writer.write { database in
            try database.execute(
                sql: "INSERT INTO daily_summaries (day_start, day_end, status, gap_reason) VALUES (?, ?, ?, ?)",
                arguments: [day.start, day.end, status, gapReason]
            )
        }
    }

    /// Runs `body` inside a read transaction that has already taken its
    /// snapshot. Called on a second `DatabaseManager`, it acts as another
    /// connection (another process) holding a read, which blocks the WAL
    /// truncation of the first; readers in the same pool do not.
    func withReadSnapshot(_ body: @Sendable () throws -> Void) throws {
        try writer.read { database in
            _ = try Int.fetchOne(database, sql: "SELECT count(*) FROM sqlite_master")
            try body()
        }
    }

    /// Creates a table holding one row, as a later migration (hourly
    /// summaries, #151) would add, for the delete-all tests.
    func createTableWithOneRow(named name: String) throws {
        let table = name.quotedDatabaseIdentifier
        try writer.write { database in
            try database.execute(sql: "CREATE TABLE \(table) (id INTEGER PRIMARY KEY, text TEXT)")
            try database.execute(sql: "INSERT INTO \(table) (text) VALUES ('later-table')")
        }
    }

    /// Names of the tables delete-all empties.
    func dataTableNames() throws -> [String] {
        try writer.read { try Self.dataTables($0) }
    }

    func exportedTableNames() throws -> [String] {
        try writer.read { try Self.exportedTables($0) }
    }

    /// Rows in `table`.
    func rowCount(of table: String) throws -> Int {
        try writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \(table.quotedDatabaseIdentifier)") ?? 0 }
    }
}
