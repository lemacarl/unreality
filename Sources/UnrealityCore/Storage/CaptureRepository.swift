import Foundation
import GRDB

/// Reads and writes kept screenshots (#26): a thumbnail and the OCR text in
/// the database, and the full-size image as a tracked file in the
/// raw-capture folder. Calls are synchronous and thread-safe; call them off
/// the main actor. Deleting is built for retention (#27) and delete-all
/// (#43): every delete removes files first, then rows, then truncates the
/// write-ahead log, as ``ActivityRepository`` does.
public protocol CaptureRepository: Sendable {
    /// Stores `capture` and returns it as read back. Takes only a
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
    func thumbnail(ofCapture id: Int64) throws -> EncodedImage?

    /// Where the full-size image of `capture` is, or `nil` when it has none
    /// (never kept, or already deleted by retention).
    func rawCaptureURL(of capture: StoredCapture) throws -> URL?

    /// Retention hook for full-size images (#27): deletes the files taken
    /// strictly before `cutoff`, then their rows (the captures keep their
    /// thumbnail and text, with no raw capture). A file that cannot be
    /// deleted keeps its row, so a later run retries it; the first such
    /// error is thrown after the others are done.
    /// - Returns: the number of raw captures deleted.
    @discardableResult
    func deleteRawCaptures(capturedBefore cutoff: Date) throws -> Int

    /// Retention hook for thumbnails and text: deletes the captures taken
    /// strictly before `cutoff`, and their full-size images
    /// (``deleteRawCaptures(capturedBefore:)``) first.
    /// - Returns: the number of captures deleted.
    @discardableResult
    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int

    /// Deletes every file in the raw-capture folder that no `raw_captures`
    /// row tracks (left by a crash between writing a file and committing its
    /// row). Run it once per launch, before capture starts.
    /// - Returns: the number of files deleted.
    @discardableResult
    func removeUntrackedRawFiles() throws -> Int
}

/// GRDB-backed ``CaptureRepository``. Created by `DatabaseManager`.
struct GRDBCaptureRepository: CaptureRepository {
    let writer: any DatabaseWriter
    let folder: RawCaptureFolder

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
        let fileName = capture.fullSize.map { "\(UUID().uuidString).\($0.format.fileExtension)" }
        do {
            return try writer.write { database in
                var rawID: Int64?
                if let fullSize = capture.fullSize, let fileName {
                    let raw = try RawCaptureInsertRecord(id: nil, capturedAt: capture.capturedAt, fileName: fileName)
                        .inserted(database)
                    rawID = raw.id ?? database.lastInsertedRowID
                    try folder.write(fullSize.data, named: fileName)
                }
                let record = try CaptureInsertRecord(id: nil, capture: capture, rawCaptureID: rawID).inserted(database)
                return StoredCapture(
                    id: record.id ?? database.lastInsertedRowID, capturedAt: capture.capturedAt,
                    appBundleID: capture.appBundleID, text: capture.text,
                    thumbnailWidth: capture.thumbnail.pixelWidth, thumbnailHeight: capture.thumbnail.pixelHeight,
                    rawCaptureID: rawID
                )
            }
        } catch {
            // The transaction rolled back; do not leave its file behind.
            if let fileName { try? folder.remove(fileName) }
            throw error
        }
    }

    func captures(in interval: DateInterval) throws -> [StoredCapture] {
        try writer.read { database in
            try StoredCapture
                .select(Columns.id, Columns.capturedAt, Columns.appBundleID, Columns.text,
                        Columns.thumbnailWidth, Columns.thumbnailHeight, Columns.rawCaptureID)
                .filter(Columns.capturedAt >= interval.start && Columns.capturedAt < interval.end)
                .order(Columns.capturedAt, Columns.id)
                .fetchAll(database)
        }
    }

    func thumbnail(ofCapture id: Int64) throws -> EncodedImage? {
        try writer.read { database in
            let sql = "SELECT thumbnail, thumbnail_format, thumbnail_width, thumbnail_height FROM captures WHERE id = ?"
            guard let row = try Row.fetchOne(database, sql: sql, arguments: [id]) else { return nil }
            let formatName: String = row["thumbnail_format"]
            let data: Data = row["thumbnail"]
            let width: Int = row["thumbnail_width"]
            let height: Int = row["thumbnail_height"]
            guard let format = EncodedImage.Format(rawValue: formatName) else { return nil }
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
        var firstError: (any Error)?
        for raw in expired {
            do {
                try folder.remove(raw.fileName)
                removed.append(raw.id)
            } catch {
                firstError = firstError ?? error
            }
        }
        let deleted = try writer.write { database in try RawCaptureFile.deleteAll(database, keys: removed) }
        try writer.truncateWriteAheadLog()
        if let firstError { throw firstError }
        return deleted
    }

    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int {
        var rawError: (any Error)?
        do {
            _ = try deleteRawCaptures(capturedBefore: cutoff)
        } catch {
            rawError = error
        }
        let deleted = try writer.write { database in
            try StoredCapture.filter(Columns.capturedAt < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        if let rawError { throw rawError }
        return deleted
    }

    func removeUntrackedRawFiles() throws -> Int {
        // Inside a write, so no insert can be between writing a file and
        // committing its row while the folder is read.
        try writer.write { database in
            let tracked = Set(try String.fetchAll(database, sql: "SELECT file_name FROM raw_captures"))
            var removed = 0
            for name in try folder.fileNames() where !tracked.contains(name) {
                try folder.remove(name)
                removed += 1
            }
            return removed
        }
    }
}
