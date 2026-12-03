import Foundation
import Testing
@testable import UnrealityCore

@Suite("Data export (#162)")
struct DataExportTests {
    private let files = FileManager.default
    private let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00:00 UTC
    private let exportedAt = Date(timeIntervalSince1970: 1_800_003_600.5)
    static let title = "Budget, \"Q1\"\nnotes"
    static let formula = "=SUM(1,2)"

    /// Activity in a session (a title with a comma, quotes and a line
    /// break, and one that looks like a formula), a capture with a
    /// full-size file, two presence checks, a summary marker and a table a
    /// later migration could add.
    private func fill(_ manager: DatabaseManager, marker: String) throws {
        let activity = manager.activityRepository()
        let session = try activity.startSession(at: start)
        try activity.insert(TestEvents.event(
            .app, title: Self.title, from: start, to: start + 60, sessionID: session.id
        ))
        try activity.insert(TestEvents.event(.web, title: Self.formula, url: "https://example.com/a",
                                             from: start + 60, to: start + 90, sessionID: session.id))
        try activity.endSession(id: try #require(session.id), at: start + 90)
        let capture = try #require(PrivacyRules().capture(
            TestCaptures.frameText(at: start, lines: ["screen text"]),
            thumbnail: TestCaptures.image("thumb \(marker)"), fullSize: TestCaptures.image("full \(marker)")
        ))
        try manager.captureRepository().insert(capture)
        try manager.presenceRepository().insert(PresenceSample(sampledAt: start, isPresent: true))
        try manager.presenceRepository().insert(PresenceSample(sampledAt: start + 300, isPresent: false))
        try manager.insertSummaryRow(hour: DateInterval(start: start, duration: 3600), status: "no_activity")
        try manager.createTableWithOneRow(named: "later_table")
    }

    /// A filled database in `directory/data`; `marker` is in its images.
    private struct Fixture {
        let directory: URL
        let manager: DatabaseManager
        let marker: String
    }

    private func setUp() throws -> Fixture {
        let directory = TestCaptures.temporaryDirectory()
        let manager = try DatabaseManager.open(in: directory.appending(path: "data"))
        let marker = "export-image-\(UUID().uuidString)"
        try fill(manager, marker: marker)
        return Fixture(directory: directory, manager: manager, marker: marker)
    }

    private func contains(_ marker: String, _ url: URL) throws -> Bool {
        try Data(contentsOf: url).range(of: Data(marker.utf8)) != nil
    }

    @Test("JSON holds every table and row as stored, without images, dates in ISO 8601 UTC")
    func json() throws {
        let fixture = try setUp()
        let directory = fixture.directory, manager = fixture.manager, marker = fixture.marker
        defer { try? files.removeItem(at: directory) }
        let destination = directory.appending(path: "export.json")

        let result = try manager.exportData(as: .json, to: destination, exportedAt: exportedAt)

        #expect(try TestCaptures.mode(destination) == 0o600)
        #expect(try files.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
            == ["data", "export.json"], "no partial file left")
        #expect(try !contains(marker, destination), "no thumbnail bytes")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        #expect(root["format"] as? String == "unreality-export")
        #expect(root["version"] as? Int == 1)
        #expect(root["exportedAt"] as? String == "2027-01-15T09:00:00.500Z")
        let tables = try #require(root["tables"] as? [String: [[String: Any]]])
        #expect(Set(tables.keys) == Set(try manager.exportedTableNames()))
        #expect(result == DataExportResult(tables: tables.count, rows: 9))

        let events = try #require(tables["events"])
        #expect(events.map { $0["window_title"] as? String } == [Self.title, Self.formula], "JSON keeps text as is")
        #expect(events[0]["started_at"] as? String == "2027-01-15T08:00:00.000Z")
        #expect(events[0]["url"] is NSNull)
        #expect(events[1]["url"] as? String == "https://example.com/a")
        #expect(events[1]["session_id"] as? Int == 1)
        let presence = try #require(tables["presence_samples"])
        #expect(presence.map { $0["is_present"] as? Bool } == [true, false], "individual checks, as booleans")
        let text = try String(contentsOf: destination, encoding: .utf8)
        #expect(text.contains("\"is_present\":true") && text.contains("\"is_present\":false"), "JSON booleans")
        let capture = try #require(tables["captures"]?.first)
        #expect(capture["thumbnail"] == nil, "BLOB columns are left out")
        #expect(capture["ocr_text"] as? String == "screen text")
        #expect(capture["thumbnail_width"] as? Int == 4)
        #expect(tables["hourly_summaries"]?.first?["status"] as? String == "no_activity")
        #expect(tables["later_table"]?.first?["text"] as? String == "later-table", "later tables are covered")
        #expect(tables["grdb_migrations"] == nil)
    }

    @Test("JSON replaces an existing file at the destination")
    func jsonReplaces() throws {
        let fixture = try setUp()
        let directory = fixture.directory, manager = fixture.manager
        defer { try? files.removeItem(at: directory) }
        let destination = directory.appending(path: "export.json")
        try Data("old".utf8).write(to: destination)

        try manager.exportData(as: .json, to: destination, exportedAt: exportedAt)

        #expect(try JSONSerialization.jsonObject(with: Data(contentsOf: destination)) is [String: Any])
        #expect(try TestCaptures.mode(destination) == 0o600)
    }

    @Test("a JSON export that cannot be written leaves nothing behind")
    func jsonFailure() throws {
        let fixture = try setUp()
        let directory = fixture.directory, manager = fixture.manager
        defer { try? files.removeItem(at: directory) }
        let destination = directory.appending(path: "missing/export.json")

        #expect(throws: (any Error).self) {
            try manager.exportData(as: .json, to: destination, exportedAt: exportedAt)
        }
        // A folder in the way of the rename: the partial file is removed.
        let blocked = directory.appending(path: "folder.json")
        try files.createDirectory(at: blocked, withIntermediateDirectories: false)
        try Data().write(to: blocked.appending(path: "inside"))
        #expect(throws: (any Error).self) {
            try manager.exportData(as: .json, to: blocked, exportedAt: exportedAt)
        }
        #expect(try files.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).sorted()
            == ["data", "folder.json"])
    }

    @Test("CSV writes a new owner-only folder with one escaped file per table")
    func csv() throws {
        let fixture = try setUp()
        let directory = fixture.directory, manager = fixture.manager, marker = fixture.marker
        defer { try? files.removeItem(at: directory) }
        let destination = directory.appending(path: "Unreality Export")

        let result = try manager.exportData(as: .csv, to: destination, exportedAt: exportedAt)

        let names = try manager.exportedTableNames()
        #expect(result == DataExportResult(tables: names.count, rows: 9))
        #expect(try TestCaptures.mode(destination) == 0o700)
        let written = try files.contentsOfDirectory(atPath: destination.path(percentEncoded: false)).sorted()
        #expect(written == names.map { "\($0).csv" }.sorted())
        for name in written {
            let url = destination.appending(path: name)
            #expect(try TestCaptures.mode(url) == 0o600)
            #expect(try !contains(marker, url), "no thumbnail bytes")
        }
        let events = try String(contentsOf: destination.appending(path: "events.csv"), encoding: .utf8)
        let lines = events.components(separatedBy: "\r\n")
        #expect(lines[0] == "id,kind,app_bundle_id,window_title,url,started_at,ended_at,source,session_id")
        #expect(events.contains(",\"Budget, \"\"Q1\"\"\nnotes\","), "quoted, quotes doubled")
        #expect(events.contains(",\"'=SUM(1,2)\","), "formula neutralised")
        #expect(events.contains(",2027-01-15T08:00:00.000Z,"))
        let presence = try String(contentsOf: destination.appending(path: "presence_samples.csv"), encoding: .utf8)
        #expect(presence == "id,sampled_at,is_present\r\n1,2027-01-15T08:00:00.000Z,true\r\n"
            + "2,2027-01-15T08:05:00.000Z,false\r\n")
        let captures = try String(contentsOf: destination.appending(path: "captures.csv"), encoding: .utf8)
        #expect(!captures.contains("thumbnail,"), "BLOB columns are left out")
    }

    @Test("CSV never writes into an existing item at the destination")
    func csvRefusesExisting() throws {
        let fixture = try setUp()
        let directory = fixture.directory, manager = fixture.manager
        defer { try? files.removeItem(at: directory) }
        let destination = directory.appending(path: "existing")
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        let mine = destination.appending(path: "mine.txt")
        try Data("mine".utf8).write(to: mine)

        #expect(throws: POSIXError.self) {
            try manager.exportData(as: .csv, to: destination, exportedAt: exportedAt)
        }
        #expect(try files.contentsOfDirectory(atPath: destination.path(percentEncoded: false)) == ["mine.txt"])
    }

    @Test("a destination in the database's folder is refused, for both formats")
    func refusesDataFolder() throws {
        let fixture = try setUp()
        defer { try? files.removeItem(at: fixture.directory) }
        let data = fixture.directory.appending(path: "data")
        let before = try files.contentsOfDirectory(atPath: data.path(percentEncoded: false)).sorted()
        for destination in [data.appending(path: DatabaseManager.fileName), data.appending(path: "x.json"),
                            data.appending(path: DatabaseManager.rawCaptureFolderName).appending(path: "x")] {
            for format in DataExportFormat.allCases {
                #expect(throws: CocoaError.self) {
                    try fixture.manager.exportData(as: format, to: destination, exportedAt: exportedAt)
                }
            }
        }
        #expect(try files.contentsOfDirectory(atPath: data.path(percentEncoded: false)).sorted() == before)
    }

    @Test("an empty database exports every table with no rows")
    func empty() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory.appending(path: "data"))

        let result = try manager.exportData(as: .json, to: directory.appending(path: "e.json"), exportedAt: start)

        #expect(result == DataExportResult(tables: try manager.exportedTableNames().count, rows: 0))
    }
}

@Suite("Data export values (#162)")
struct DataExportValueTests {
    @Test("CSV fields", arguments: [
        (ExportValue.null, ""), (.integer(-3), "-3"), (.boolean(true), "true"), (.text("plain"), "plain"),
        (.text("a,b"), "\"a,b\""), (.text("say \"hi\""), "\"say \"\"hi\"\"\""), (.text("a\r\nb"), "\"a\r\nb\""),
        (.text("-1"), "'-1"), (.text("+x"), "'+x"), (.text("@x"), "'@x"), (.text("\tx"), "'\tx"),
        (.text("=1,2"), "\"'=1,2\""), (.text("\rx"), "\"'\rx\""), (.text("\nx"), "\"'\nx\""),
        (.real(1.5), "1.5"), (.text("\r\n=x"), "\"'\r\n=x\""),
        (.text("a\"\u{301},=1"), "\"a\"\"\u{301},=1\"")
    ])
    func field(value: ExportValue, expected: String) {
        #expect(ExportCSVEncoder.field(value) == expected)
    }

    @Test("unsafe table names are not used as file names")
    func fileNames() {
        #expect(isSafeFileName("events"))
        for name in ["", ".hidden", "../x", "a/b", "nul\0"] { #expect(!isSafeFileName(name)) }
    }

    @Test("stored dates become ISO 8601 UTC; other text is kept")
    func dates() {
        #expect(ExportColumn.isoDate("2027-01-15 08:00:00.000") == "2027-01-15T08:00:00.000Z")
        #expect(ExportColumn.isoDate("not a date") == "not a date")
    }
}
