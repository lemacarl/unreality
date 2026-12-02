import Foundation
import GRDB

/// One kept screenshot as read from the `captures` table (#26), without its
/// thumbnail bytes (``CaptureRepository/thumbnail(ofCapture:)`` reads those).
/// The read model: storage accepts only a ``FilteredCapture``.
/// `description` and `dump` never show the OCR text.
public struct StoredCapture: Sendable, Equatable, Identifiable, Decodable, FetchableRecord, TableRecord,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static let databaseTableName = "captures"

    public var id: Int64
    public var capturedAt: Date
    public var appBundleID: String
    /// The OCR text; empty when none was recognised.
    public var text: String
    public var thumbnailWidth: Int
    public var thumbnailHeight: Int
    /// The full-size image's ``RawCaptureFile``, `nil` once retention deleted it.
    public var rawCaptureID: Int64?

    public init(
        id: Int64, capturedAt: Date, appBundleID: String, text: String, thumbnailWidth: Int, thumbnailHeight: Int,
        rawCaptureID: Int64?
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.appBundleID = appBundleID
        self.text = text
        self.thumbnailWidth = thumbnailWidth
        self.thumbnailHeight = thumbnailHeight
        self.rawCaptureID = rawCaptureID
    }

    enum CodingKeys: String, CodingKey {
        case id, capturedAt = "captured_at", appBundleID = "app_bundle_id", text = "ocr_text"
        case thumbnailWidth = "thumbnail_width", thumbnailHeight = "thumbnail_height"
        case rawCaptureID = "raw_capture_id"
    }

    public var description: String {
        "StoredCapture(id: \(id), capturedAt: \(capturedAt), app: \(appBundleID), \(text.count) text characters, "
            + "thumbnail: \(thumbnailWidth)x\(thumbnailHeight), raw: \(rawCaptureID.map(String.init) ?? "nil"))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A full-size screenshot file in the raw-capture folder, as tracked in the
/// `raw_captures` table so it can be deleted (#26, retention #27).
public struct RawCaptureFile: Sendable, Equatable, Identifiable, Codable, FetchableRecord, TableRecord {
    public static let databaseTableName = "raw_captures"

    public var id: Int64
    public var capturedAt: Date
    /// The file's name inside the raw-capture folder: a random UUID and the
    /// format's extension, so it says nothing about what it shows.
    public var fileName: String

    public init(id: Int64, capturedAt: Date, fileName: String) {
        self.id = id
        self.capturedAt = capturedAt
        self.fileName = fileName
    }

    enum CodingKeys: String, CodingKey {
        case id, capturedAt = "captured_at", fileName = "file_name"
    }
}

/// The `raw_captures` row written before its file. Internal.
struct RawCaptureInsertRecord: Encodable, MutablePersistableRecord {
    static let databaseTableName = RawCaptureFile.databaseTableName

    var id: Int64?
    let capturedAt: Date
    let fileName: String

    enum CodingKeys: String, CodingKey {
        case id, capturedAt = "captured_at", fileName = "file_name"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

/// The `captures` row written for a ``FilteredCapture``. Internal; the
/// repository's insert is its only user.
struct CaptureInsertRecord: Encodable, MutablePersistableRecord {
    static let databaseTableName = StoredCapture.databaseTableName

    var id: Int64?
    let capture: FilteredCapture
    let rawCaptureID: Int64?

    enum CodingKeys: String, CodingKey {
        case id, capturedAt = "captured_at", appBundleID = "app_bundle_id", text = "ocr_text", thumbnail
        case thumbnailFormat = "thumbnail_format", thumbnailWidth = "thumbnail_width"
        case thumbnailHeight = "thumbnail_height", rawCaptureID = "raw_capture_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(capture.capturedAt, forKey: .capturedAt)
        try container.encode(capture.appBundleID, forKey: .appBundleID)
        try container.encode(capture.text, forKey: .text)
        try container.encode(capture.thumbnail.data, forKey: .thumbnail)
        try container.encode(capture.thumbnail.format.rawValue, forKey: .thumbnailFormat)
        try container.encode(capture.thumbnail.pixelWidth, forKey: .thumbnailWidth)
        try container.encode(capture.thumbnail.pixelHeight, forKey: .thumbnailHeight)
        try container.encode(rawCaptureID, forKey: .rawCaptureID)
    }

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}
