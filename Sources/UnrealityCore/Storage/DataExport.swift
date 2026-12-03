import Foundation
import GRDB

/// File formats for ``DatabaseManager/exportData(as:to:exportedAt:)`` (#162).
public enum DataExportFormat: String, Sendable, Equatable, CaseIterable {
    /// One JSON file holding every table.
    case json
    /// A new folder holding one CSV file per table.
    case csv
}

/// What an export wrote. Counts only.
public struct DataExportResult: Sendable, Equatable {
    public var tables = 0
    public var rows = 0

    public init(tables: Int = 0, rows: Int = 0) {
        self.tables = tables
        self.rows = rows
    }
}

/// Export (#162): writes everything Unreality stored to a file the user chose.
extension DatabaseManager {
    /// Writes every table delete-all empties (so a table added by a later
    /// migration is exported without a code change) and the user's projects
    /// and rules (``configurationTables``; only `grdb_migrations` is left
    /// out) to `destination`, read in one snapshot, so the export
    /// is consistent while capture keeps writing. Every row is written as
    /// stored, including individual presence checks, except that columns
    /// declared `BLOB` (thumbnails) are left out: images are never exported,
    /// and full-size capture files are not read. Dates are written as ISO
    /// 8601 in UTC and booleans as `true`/`false`.
    ///
    /// - `.json`: one file. An existing file at `destination` is replaced
    ///   (the save panel asked first), atomically: the export is written to
    ///   a new file (mode 0600) in a private temporary folder on the same
    ///   volume (`itemReplacementDirectory`), then renamed over it.
    /// - `.csv`: a new folder at `destination` (mode 0700; an existing item
    ///   there is an error, never replaced) with `<table>.csv` per table
    ///   (mode 0600). A text value starting with `=`, `+`, `-`, `@`, tab,
    ///   carriage return or line feed gets a leading `'`, so a spreadsheet does not run a
    ///   window title as a formula.
    ///
    /// A destination in the database's own folder (or inside it) is refused
    /// with `CocoaError(.fileWriteNoPermission)`, so an export can never
    /// replace the database or land among raw captures.
    ///
    /// On a thrown error nothing it created is left behind (after a crash, a
    /// partial JSON file can stay in the temporary folder until the system
    /// cleans it; a partial CSV folder stays). The read is held for the
    /// whole export, so a retention or delete-all truncation of the
    /// write-ahead log waits until it ends. CSV skips tables whose names
    /// are unsafe as file names. Blocks: call it off the main actor. Logs
    /// nothing.
    @discardableResult
    public func exportData(as format: DataExportFormat, to destination: URL, exportedAt: Date) throws
        -> DataExportResult {
        if let directory, Self.isInside(destination, directory) { throw CocoaError(.fileWriteNoPermission) }
        return switch format {
        case .json: try exportJSON(to: destination, exportedAt: exportedAt)
        case .csv: try exportCSV(to: destination)
        }
    }

    /// Whether `url` is `folder` or inside it, symbolic links resolved (the
    /// last component may not exist yet, so its parent is resolved).
    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let path = parent.appending(path: url.lastPathComponent).pathComponents
        let base = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return path.starts(with: base)
    }

    private func exportJSON(to destination: URL, exportedAt: Date) throws -> DataExportResult {
        // Written in a private folder on the destination's volume (not
        // synced, not visible, cleaned up by the system after a crash), then
        // renamed into place, so no partial export sits beside the destination.
        let staging = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true
        )
        defer { try? FileManager.default.removeItem(at: staging) }
        let temporary = staging.appending(path: "export.json")
        do {
            let result = try writer.read { database in
                let file = try ExportFile(creating: temporary)
                let result = try ExportJSONEncoder(file: file, exportedAt: exportedAt)
                    .write(Self.exportTables(database), database)
                try file.close()
                return result
            }
            guard rename(temporary.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return result
        } catch {
            unlink(temporary.path(percentEncoded: false))
            throw error
        }
    }

    private func exportCSV(to destination: URL) throws -> DataExportResult {
        let path = destination.path(percentEncoded: false)
        guard mkdir(path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            return try writer.read { database in
                var result = DataExportResult()
                var created: [URL] = []
                do {
                    // A table name becomes a file name: skip any that could leave
                    // the folder or be hidden (the schema has none; a tampered
                    // database could). JSON keys can hold any name.
                    for table in try Self.exportTables(database) where isSafeFileName(table.name) {
                        let url = destination.appending(path: "\(table.name).csv")
                        let file = try ExportFile(creating: url)
                        created.append(url)
                        result.rows += try ExportCSVEncoder(file: file).write(table, database)
                        try file.close()
                        result.tables += 1
                    }
                } catch {
                    for url in created { unlink(url.path(percentEncoded: false)) }
                    throw error
                }
                return result
            }
        } catch {
            rmdir(path)
            throw error
        }
    }

    /// The tables to export, with the columns written, in name order.
    static func exportTables(_ database: Database) throws -> [ExportTable] {
        try exportedTables(database).map { name in
            let columns = try database.columns(in: name)
                .filter { ExportColumn.Kind($0.type) != .blob }
                .map { ExportColumn(name: $0.name, kind: .init($0.type)) }
            return ExportTable(name: name, columns: columns)
        }
    }
}

extension DatabaseManager {
    /// Names of the tables exported, in name order: ``dataTables(_:)`` and
    /// the ``configurationTables`` that exist.
    static func exportedTables(_ database: Database) throws -> [String] {
        let configuration = try configurationTables.filter { try database.tableExists($0) }
        return (try dataTables(database) + configuration).sorted()
    }
}

/// Whether a table name is safe as a file name inside the export folder.
func isSafeFileName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0") && name.utf8.count <= 200
}

/// A table being exported and the columns written.
struct ExportTable {
    let name: String
    let columns: [ExportColumn]

    /// Rows ordered by the first exported column (the primary key in every
    /// table of the schema).
    func rows(_ database: Database) throws -> RowCursor {
        let list = columns.map(\.name.quotedDatabaseIdentifier).joined(separator: ", ")
        let order = columns.first?.name.quotedDatabaseIdentifier ?? "1"
        let sql = "SELECT \(list.isEmpty ? "NULL" : list) FROM \(name.quotedDatabaseIdentifier) ORDER BY \(order)"
        return try Row.fetchCursor(database, sql: sql)
    }
}

/// A column being exported, with how its values are written.
struct ExportColumn {
    enum Kind: Equatable {
        case date, boolean, blob, other

        /// From the declared type, as GRDB writes it (`DATETIME`, `BOOLEAN`, `BLOB`).
        init(_ declared: String) {
            switch declared.uppercased() {
            case "DATETIME", "DATE": self = .date
            case "BOOLEAN": self = .boolean
            case "BLOB": self = .blob
            default: self = .other
            }
        }
    }

    let name: String
    let kind: Kind

    /// The value to write: ISO 8601 UTC text for a stored date, a boolean
    /// for a column declared `BOOLEAN`. A BLOB in a column not declared
    /// `BLOB`, and an infinite REAL, are written as NULL.
    func value(_ value: DatabaseValue) -> ExportValue {
        switch value.storage {
        case .null, .blob: .null
        case let .int64(number):
            if kind == .boolean { .boolean(number != 0) } else { .integer(number) }
        case let .double(number):
            // JSON has no infinity (SQLite can store one; NaN is stored as NULL).
            if number.isFinite { .real(number) } else { .null }
        case let .string(text):
            if kind == .date { .text(Self.isoDate(text)) } else { .text(text) }
        }
    }

    /// `YYYY-MM-DD HH:MM:SS.SSS` (GRDB's UTC date text) as
    /// `YYYY-MM-DDTHH:MM:SS.SSSZ`; other text is kept as it is.
    static func isoDate(_ text: String) -> String {
        let characters = Array(text)
        guard characters.count >= 19, characters[10] == " ", characters[13] == ":" else { return text }
        return String(characters[..<10]) + "T" + String(characters[11...]) + "Z"
    }
}

/// One exported value.
enum ExportValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case boolean(Bool)
    case text(String)

    /// For `JSONSerialization`.
    var jsonObject: Any {
        switch self {
        case .null: NSNull()
        case let .integer(number): NSNumber(value: number)
        case let .real(number): NSNumber(value: number)
        case let .boolean(flag): NSNumber(value: flag)
        case let .text(text): text
        }
    }
}
