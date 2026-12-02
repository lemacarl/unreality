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
}
