import Foundation
import GRDB

/// Reads and writes kept screenshots (#26): a thumbnail and the OCR text in
/// the database, and the full-size image as a tracked file in the
/// raw-capture folder. Calls are synchronous and thread-safe; call them off
/// the main actor. Deleting is built for retention (#27) and delete-all
/// (#43): a file's row is deleted only after the file, and every delete
/// ends by truncating the write-ahead log, as ``ActivityRepository`` does.
public protocol CaptureRepository: Sendable {
    /// Stores `capture` and returns the row as read back (dates at the
    /// stored millisecond precision). Takes only a
    /// ``FilteredCapture``, which only the privacy rules create. The
    /// full-size image, if any, is written to a new owner-only file and its
    /// `raw_captures` row in the same transaction as the capture row; if
    /// anything fails, nothing is kept.
    @discardableResult
    func insert(_ capture: FilteredCapture) throws -> StoredCapture

    /// Captures taken in `interval` (half-open: `start <= capturedAt < end`),
    /// oldest first, without their thumbnail bytes.
    func captures(in interval: DateInterval) throws -> [StoredCapture]

    /// The thumbnail of capture `id`, or `nil` when there is no such capture.
    /// Throws ``StorageError/unknownThumbnailFormat(_:)`` for a format this
    /// version cannot read.
    func thumbnail(ofCapture id: Int64) throws -> EncodedImage?

    /// Where the full-size image of `capture` is, or `nil` when it has none
    /// (never kept, or already deleted by retention).
    func rawCaptureURL(of capture: StoredCapture) throws -> URL?

    /// Retention hook for full-size images (#27): deletes the files taken
    /// strictly before `cutoff`, then their rows (the captures keep their
    /// thumbnail and text, with no raw capture). A file that cannot be
    /// deleted keeps its row, so a later run retries it; the first such
    /// error is thrown after the others are done. A row whose file name the
    /// folder refuses (not one the store creates) is deleted without
    /// touching any file and reported as
    /// ``StorageError/invalidRawFileNames(_:)`` when nothing else failed.
    /// When it throws, the deletes that succeeded are still committed.
    /// - Returns: the number of raw captures deleted (only when none was
    ///   refused and nothing failed).
    @discardableResult
    func deleteRawCaptures(capturedBefore cutoff: Date) throws -> Int

    /// Retention hook for thumbnails and text: deletes the captures taken
    /// strictly before `cutoff`, then every full-size image taken before it
    /// (``deleteRawCaptures(capturedBefore:)``), including one whose capture
    /// was inserted while this ran. Delete-all (#43) passes a future cutoff
    /// and must stop capture first: a capture inserted after the capture
    /// rows were deleted keeps its row.
    /// Capture rows are deleted even when a file cannot be; that error is
    /// thrown afterwards and the file stays tracked for the next run.
    /// - Returns: the number of captures deleted.
    @discardableResult
    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int

    /// Deletes one capture: its full-size file, then its rows, then
    /// truncates the write-ahead log. If the file cannot be deleted, the
    /// capture row still is, the file stays tracked for raw retention, and
    /// the error is thrown afterwards, in preference to
    /// ``StorageError/wipePending``. An unknown id is not an error.
    /// - Returns: whether a capture was deleted.
    @discardableResult
    func deleteCapture(id: Int64) throws -> Bool

    /// Deletes every capture file (`<UUID>.<image extension>`, regular
    /// files only) in the raw-capture folder that no `raw_captures` row
    /// tracks: left by a crash between writing a file and committing its
    /// row. Anything else in the folder is left alone. Safe while capture
    /// runs: the folder is listed inside a write, so no insert is between
    /// its file and its row. `RetentionJob` runs it on every run.
    /// - Returns: the number of files deleted.
    @discardableResult
    func removeUntrackedRawFiles() throws -> Int

    /// Truncates the write-ahead log, so pages deleted earlier leave `-wal`
    /// too. The deletes above do this themselves; retention calls it again
    /// at the end of every run to retry a truncation that failed
    /// (``StorageError/wipePending``).
    func finishPendingWipe() throws
}

/// GRDB-backed ``CaptureRepository``. Created by `DatabaseManager`.
struct GRDBCaptureRepository: CaptureRepository {
    let writer: any DatabaseWriter
    let folder: RawCaptureFolder
    /// Runs after the full-size file is written, inside the transaction.
    /// A test seam for the rollback path; does nothing in the app.
    var afterFileWrite: @Sendable () throws -> Void = {}
    /// Keys per `DELETE ... WHERE id IN (...)`, well under SQLite's limit
    /// of bound variables.
    static let deleteChunkSize = 500

    /// `captures` columns, and `raw_captures.captured_at`.
    private enum Columns {
        static let id = Column("id")
        static let capturedAt = Column("captured_at")
        static let appBundleID = Column("app_bundle_id")
        static let text = Column("ocr_text")
        static let thumbnailWidth = Column("thumbnail_width")
        static let thumbnailHeight = Column("thumbnail_height")
        static let rawCaptureID = Column("raw_capture_id")
    }

    func insert(_ capture: FilteredCapture) throws -> StoredCapture {
        let fileName = capture.fullSize.map { RawCaptureFolder.newFileName(for: $0.format) }
        let created = Flag()
        do {
            return try writer.write { database in
                var rawID: Int64?
                if let fullSize = capture.fullSize, let fileName {
                    let raw = try RawCaptureInsertRecord(id: nil, capturedAt: capture.capturedAt, fileName: fileName)
                        .inserted(database)
                    rawID = raw.id ?? database.lastInsertedRowID
                    created.set()
                    try folder.write(fullSize.data, named: fileName)
                    try afterFileWrite()
                }
                let record = try CaptureInsertRecord(id: nil, capture: capture, rawCaptureID: rawID).inserted(database)
                let id = record.id ?? database.lastInsertedRowID
                guard let stored = try Self.storedCaptures.filter(Columns.id == id).fetchOne(database) else {
                    throw StorageError.captureNotFound(id)
                }
                return stored
            }
        } catch {
            // The transaction rolled back; do not leave its file behind. Only
            // once the write was attempted: an open that failed because
            // something already had the name never removes that entry.
            if let fileName, created.isSet, !Self.isExistingEntry(error) { try? folder.remove(fileName) }
            throw error
        }
    }

    /// Every column but the thumbnail bytes.
    private static var storedCaptures: QueryInterfaceRequest<StoredCapture> {
        StoredCapture.select(Columns.id, Columns.capturedAt, Columns.appBundleID, Columns.text,
                             Columns.thumbnailWidth, Columns.thumbnailHeight, Columns.rawCaptureID)
    }

    func captures(in interval: DateInterval) throws -> [StoredCapture] {
        try writer.read { database in try Self.captures(in: interval, database: database) }
    }

    /// The query behind ``captures(in:)``, shared with ``ReadOnlySnapshot``.
    static func captures(in interval: DateInterval, database: Database) throws -> [StoredCapture] {
        try storedCaptures
            .filter(Columns.capturedAt >= interval.start && Columns.capturedAt < interval.end)
            .order(Columns.capturedAt, Columns.id)
            .fetchAll(database)
    }

    func thumbnail(ofCapture id: Int64) throws -> EncodedImage? {
        try writer.read { database in
            let sql = "SELECT thumbnail, thumbnail_format, thumbnail_width, thumbnail_height FROM captures WHERE id = ?"
            guard let row = try Row.fetchOne(database, sql: sql, arguments: [id]) else { return nil }
            let formatName: String = row["thumbnail_format"]
            let data: Data = row["thumbnail"]
            let width: Int = row["thumbnail_width"]
            let height: Int = row["thumbnail_height"]
            guard let format = EncodedImage.Format(rawValue: formatName) else {
                throw StorageError.unknownThumbnailFormat(formatName)
            }
            return EncodedImage(data: data, format: format, pixelWidth: width, pixelHeight: height)
        }
    }

    func rawCaptureURL(of capture: StoredCapture) throws -> URL? {
        guard let rawID = capture.rawCaptureID,
              let raw = try writer.read({ try RawCaptureFile.fetchOne($0, key: rawID) }) else { return nil }
        return try folder.url(of: raw.fileName)
    }

    func deleteRawCaptures(capturedBefore cutoff: Date) throws -> Int {
        let expired = try writer.read { database in
            try RawCaptureFile.filter(Columns.capturedAt < cutoff).fetchAll(database)
        }
        guard !expired.isEmpty else { return 0 }
        var removed: [Int64] = []
        var refused = 0
        var firstError: (any Error)?
        for raw in expired {
            do {
                try folder.remove(raw.fileName)
                removed.append(raw.id)
            } catch RawCaptureFolder.NameError.invalidFileName {
                // The folder never touches such a name, so no later run
                // could delete a file for it: drop the row, keep the run going.
                removed.append(raw.id)
                refused += 1
            } catch {
                firstError = firstError ?? error
            }
        }
        let deleted = try writer.write { database in
            var count = 0
            for start in stride(from: 0, to: removed.count, by: Self.deleteChunkSize) {
                let chunk = removed[start..<min(start + Self.deleteChunkSize, removed.count)]
                count += try RawCaptureFile.deleteAll(database, keys: Array(chunk))
            }
            return count
        }
        do { try writer.truncateWriteAheadLog() } catch { firstError = firstError ?? error }
        if let firstError { throw firstError }
        if refused > 0 { throw StorageError.invalidRawFileNames(refused) }
        return deleted
    }

    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try StoredCapture.filter(Columns.capturedAt < cutoff).deleteAll(database)
        }
        // After the rows, so a raw capture whose row was inserted meanwhile
        // (and just deleted) is caught too. The log is truncated whatever
        // the raw step does.
        do {
            _ = try deleteRawCaptures(capturedBefore: cutoff)
        } catch {
            try? writer.truncateWriteAheadLog() // keep the first error
            throw error
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }

    func deleteCapture(id: Int64) throws -> Bool {
        let raw = try writer.read { database -> RawCaptureFile? in
            let sql = "SELECT raw_capture_id FROM captures WHERE id = ?"
            guard let rawID = try Int64.fetchOne(database, sql: sql, arguments: [id]) else { return nil }
            return try RawCaptureFile.fetchOne(database, key: rawID)
        }
        // As in `deleteCaptures`: the capture row goes even when its file
        // cannot; the file then stays tracked for raw retention.
        var fileError: (any Error)?
        if let raw {
            do { try folder.remove(raw.fileName) } catch { fileError = error }
        }
        let deleted = try writer.write { database in
            let deleted = try StoredCapture.deleteOne(database, key: id)
            if let raw, fileError == nil { _ = try RawCaptureFile.deleteOne(database, key: raw.id) }
            return deleted
        }
        do { try writer.truncateWriteAheadLog() } catch { fileError = fileError ?? error }
        if let fileError { throw fileError }
        return deleted
    }

    func removeUntrackedRawFiles() throws -> Int {
        // Inside a write, so no insert can be between writing a file and
        // committing its row while the folder is read.
        try writer.write { database in
            let tracked = Set(try String.fetchAll(database, sql: "SELECT file_name FROM raw_captures"))
            var removed = 0
            for name in try folder.captureFileNames() where !tracked.contains(name) {
                try folder.remove(name)
                removed += 1
            }
            return removed
        }
    }

    func finishPendingWipe() throws {
        try writer.truncateWriteAheadLog()
    }

    /// Whether `error` is the exclusive open finding an entry already there.
    private static func isExistingEntry(_ error: any Error) -> Bool {
        guard let posix = error as? POSIXError else { return false }
        return posix.code == .EEXIST || posix.code == .ELOOP
    }
}

/// A thread-safe flag, set inside a write transaction and read after it.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
