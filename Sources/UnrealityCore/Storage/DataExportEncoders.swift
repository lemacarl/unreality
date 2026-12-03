import Foundation
import GRDB

/// A new export file: created exclusively (`O_CREAT | O_EXCL | O_NOFOLLOW`)
/// with mode 0600, written through a buffer.
final class ExportFile {
    private let handle: FileHandle
    private var buffer = Data()
    private static let bufferLimit = 64 * 1024

    init(creating url: URL) throws {
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let descriptor = open(url.path(percentEncoded: false), flags, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func write(_ data: Data) throws {
        buffer.append(data)
        if buffer.count >= Self.bufferLimit { try flush() }
    }

    func write(_ text: String) throws { try write(Data(text.utf8)) }

    /// Writes what is buffered, flushes it to disk and closes the file.
    func close() throws {
        try flush()
        try handle.synchronize()
        try handle.close()
    }

    private func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Writes the JSON export: `{"exportedAt": …, "format": "unreality-export",
/// "tables": {"<table>": [{"<column>": value, …}, …], …}, "version": 1}`,
/// one row object at a time, keys sorted.
struct ExportJSONEncoder {
    static let formatName = "unreality-export"
    static let version = 1

    let file: ExportFile
    let exportedAt: Date

    func write(_ tables: [ExportTable], _ database: Database) throws -> DataExportResult {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.string(from: exportedAt)
        try file.write("{\"exportedAt\":\(try encode(date)),\"format\":\(try encode(Self.formatName)),\"tables\":{")
        var result = DataExportResult()
        for (index, table) in tables.enumerated() {
            try file.write((index == 0 ? "" : ",") + "\(try encode(table.name)):[")
            var first = true
            let rows = try table.rows(database)
            while let row = try rows.next() {
                var object: [String: Any] = [:]
                for (position, column) in table.columns.enumerated() {
                    object[column.name] = column.value(row[position] as DatabaseValue).jsonObject
                }
                try file.write(first ? Data() : Data(",".utf8))
                let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
                try file.write(JSONSerialization.data(withJSONObject: object, options: options))
                first = false
                result.rows += 1
            }
            try file.write("]")
            result.tables += 1
        }
        try file.write("},\"version\":\(Self.version)}\n")
        return result
    }

    private func encode(_ text: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed])
        return String(bytes: data, encoding: .utf8) ?? "\"\""
    }
}

/// Writes one table as CSV (RFC 4180): a header row of column names, then
/// one line per row, CRLF line ends, fields quoted when they hold a comma,
/// quote or line break. Text starting with a formula character gets a
/// leading `'`.
struct ExportCSVEncoder {
    let file: ExportFile

    /// - Returns: the number of rows written (without the header).
    func write(_ table: ExportTable, _ database: Database) throws -> Int {
        try file.write(table.columns.map { Self.field(.text($0.name)) }.joined(separator: ",") + "\r\n")
        var count = 0
        let rows = try table.rows(database)
        while let row = try rows.next() {
            let fields = table.columns.enumerated().map { position, column in
                Self.field(column.value(row[position] as DatabaseValue))
            }
            try file.write(fields.joined(separator: ",") + "\r\n")
            count += 1
        }
        return count
    }

    static func field(_ value: ExportValue) -> String {
        switch value {
        case .null: ""
        case let .integer(number): String(number)
        case let .real(number): String(number)
        case let .boolean(flag): flag ? "true" : "false"
        case let .text(text): quoted(neutralised(text))
        }
    }

    /// Characters that make a spreadsheet read a cell as a formula.
    /// Unicode scalars, not Characters: `"\r\n"` is one Character that
    /// equals neither `"\r"` nor `"\n"`.
    private static let formulaStarts: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\t", "\r", "\n"]

    static func neutralised(_ text: String) -> String {
        guard let first = text.unicodeScalars.first, formulaStarts.contains(first) else { return text }
        return "'" + text
    }

    static func quoted(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return text
        }
        // Doubled per scalar: a quote followed by a combining mark is one
        // Character, which a Character-level replace would miss.
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\"" { scalars.append("\"") }
            scalars.append(scalar)
        }
        return "\"" + String(scalars) + "\""
    }
}
