import Foundation
import Testing
@testable import UnrealityCore

@Suite("Delete-all storage (#43)")
struct DataWipeTests {
    private let files = FileManager.default
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Every regular file under `directory`, recursively.
    private func allFiles(under directory: URL) -> [URL] {
        let enumerator = files.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        return (enumerator?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private func contains(_ marker: String, _ url: URL) throws -> Bool {
        try Data(contentsOf: url).range(of: Data(marker.utf8)) != nil
    }

    /// Stores activity, a session, a capture with a full-size file and a
    /// presence check and a day summary, each carrying `marker`.
    private func fill(_ manager: DatabaseManager, marker: String) throws {
        let activity = manager.activityRepository()
        let session = try activity.startSession(at: start)
        try activity.insert(TestEvents.event(
            .web, title: "title \(marker)", url: "https://example.com/\(marker)",
            from: start, to: start + 60, sessionID: session.id
        ))
        try activity.endSession(id: try #require(session.id), at: start + 60)
        let capture = try #require(PrivacyRules().capture(
            TestCaptures.frameText(at: start, lines: ["text \(marker)"]),
            thumbnail: TestCaptures.image("thumb \(marker)"), fullSize: TestCaptures.image("full \(marker)")
        ))
        try manager.captureRepository().insert(capture)
        try manager.presenceRepository().insert(PresenceSample(sampledAt: start, isPresent: true))
        let day = DateInterval(start: start, duration: 86_400)
        try manager.dailySummaryRepository().save(DailySummaryRecord(day: day, state: .summarized(DailySummary(
            day: day, text: "day \(marker)", model: "fake-model", inputTokens: 1, outputTokens: 1
        ))))
    }

    /// `compacts: false` skips VACUUM: zeroing alone must leave nothing.
    @Test("every table and capture file is deleted; no file in the folder holds the data", arguments: [true, false])
    func deletesEverything(compacts: Bool) throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let marker = "delete-all-sentinel-\(UUID().uuidString)"
        try fill(manager, marker: marker)
        try manager.createTableWithOneRow(named: "later_summaries")
        let raw = directory.appending(path: DatabaseManager.rawCaptureFolderName)
        let other = raw.appending(path: "notes.txt")
        try Data("not ours".utf8).write(to: other)
        #expect(allFiles(under: directory).contains { (try? contains(marker, $0)) == true }, "control")
        let migrations = try manager.appliedMigrations()

        let result = try manager.deleteAllData(folder: RawCaptureFolder(directory: raw), compacts: compacts)

        #expect(result.filesDeleted == 1)
        #expect(result.rowsDeleted == 7) // session, event, raw capture, capture, presence, day summary, later table
        let tables = try manager.dataTableNames()
        let expected: Set = [
            "events", "sessions", "captures", "raw_captures", "presence_samples", "hourly_summaries",
            "daily_summaries", "later_summaries"
        ]
        #expect(expected.isSubset(of: Set(tables)))
        #expect(!tables.contains("grdb_migrations"))
        for table in tables { #expect(try manager.rowCount(of: table) == 0, "\(table) not emptied") }
        #expect(try manager.rowCount(of: "sqlite_sequence") == 0, "row counters reset")
        #expect(try manager.appliedMigrations() == migrations, "the schema stays")
        #expect(try RawCaptureFolder(directory: raw).captureFileNames().isEmpty)
        #expect(files.fileExists(atPath: other.path(percentEncoded: false)), "files the store did not make stay")
        for url in allFiles(under: directory) {
            #expect(try !contains(marker, url), "data left in \(url.lastPathComponent)")
            #expect(try !contains("later-table", url), "later table's data left in \(url.lastPathComponent)")
        }
        // Still usable: capture starts again on the same database.
        try fill(manager, marker: "after")
        #expect(try manager.rowCount(of: "captures") == 1)
    }

    @Test("an in-memory database (no folder) is emptied too")
    func inMemory() throws {
        let manager = try DatabaseManager.inMemory()
        try manager.presenceRepository().insert(PresenceSample(sampledAt: start, isPresent: false))
        #expect(try manager.deleteAllData() == DeleteAllResult(rowsDeleted: 1, filesDeleted: 0))
        #expect(try manager.rowCount(of: "presence_samples") == 0)
    }

    @Test("a read held by another connection leaves the wipe pending; the rows are deleted anyway")
    func wipePending() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let marker = "pending-sentinel-\(UUID().uuidString)"
        try fill(manager, marker: marker)
        let other = try DatabaseManager.open(in: directory)
        let reading = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        // A dedicated thread, not a global queue (see RetentionStorageTests).
        Thread {
            defer {
                reading.signal()
                finished.signal()
            }
            try? other.withReadSnapshot {
                reading.signal()
                _ = release.wait(timeout: .now() + 30)
            }
        }.start()
        #expect(reading.wait(timeout: .now() + 30) == .success)

        #expect(throws: StorageError.wipePending) { try manager.deleteAllData() }
        for table in try manager.dataTableNames() { #expect(try manager.rowCount(of: table) == 0) }

        release.signal()
        #expect(finished.wait(timeout: .now() + 30) == .success)
        try manager.captureRepository().finishPendingWipe()
        for url in allFiles(under: directory) {
            #expect(try !contains(marker, url), "data left in \(url.lastPathComponent)")
        }
    }
}
