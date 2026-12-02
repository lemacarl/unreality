import Foundation
import Testing
@testable import UnrealityCore

@Suite("CaptureRepository (GRDB, in-memory database, temporary raw folder)")
struct CaptureRepositoryTests {
    // Whole seconds: dates are stored with millisecond precision.
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let rawDirectory = TestCaptures.temporaryDirectory()
    private let repository: any CaptureRepository
    private let files = FileManager.default
    private var everything: DateInterval { DateInterval(start: base - 86_400, duration: 2 * 86_400) }

    init() throws {
        repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
    }

    private func rawFiles() throws -> [String] {
        try files.contentsOfDirectory(atPath: rawDirectory.path(percentEncoded: false)).sorted()
    }

    private func cleanUp() {
        try? files.removeItem(at: rawDirectory)
    }

    @Test("insert stores text, thumbnail and an owner-only full-size file, and reads them back")
    func insertRoundTrip() throws {
        defer { cleanUp() }
        let capture = try TestCaptures.capture(at: base, lines: ["Invoice", "Total 42"])
        let stored = try repository.insert(capture)

        #expect(stored.capturedAt == base)
        #expect(stored.appBundleID == "com.apple.finder")
        #expect(stored.text == "Invoice\nTotal 42")
        #expect(stored.thumbnailWidth == 320 && stored.thumbnailHeight == 200)
        #expect(try repository.captures(in: everything) == [stored])
        #expect(try repository.thumbnail(ofCapture: stored.id) == capture.thumbnail)
        #expect(try repository.thumbnail(ofCapture: stored.id + 1) == nil)

        let url = try #require(try repository.rawCaptureURL(of: stored))
        #expect(url.deletingLastPathComponent().standardizedFileURL == rawDirectory.standardizedFileURL)
        #expect(url.pathExtension == "jpg")
        #expect(try Data(contentsOf: url) == Data("full-size".utf8))
        #expect(try TestCaptures.mode(url) == 0o600)
        #expect(try TestCaptures.mode(rawDirectory) == 0o700)
        // The file name says nothing about what it shows.
        #expect(UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil)
    }

    @Test("a capture without a full-size image has no raw file")
    func withoutFullSize() throws {
        defer { cleanUp() }
        let stored = try repository.insert(TestCaptures.capture(at: base, fullSize: false))
        #expect(stored.rawCaptureID == nil)
        #expect(try repository.rawCaptureURL(of: stored) == nil)
        #expect(try rawFiles().isEmpty)
    }

    @Test("captures(in:) is half-open and oldest first")
    func intervalQuery() throws {
        defer { cleanUp() }
        let late = try repository.insert(TestCaptures.capture(at: base + 100, fullSize: false))
        let early = try repository.insert(TestCaptures.capture(at: base, fullSize: false))
        try repository.insert(TestCaptures.capture(at: base + 200, fullSize: false))
        let found = try repository.captures(in: DateInterval(start: base, end: base + 200))
        #expect(found == [early, late])
    }

    @Test("a failed file write keeps nothing: no row, no file")
    func failedWriteRollsBack() throws {
        defer { cleanUp() }
        // A plain file where the folder should be makes the write fail.
        try files.removeItem(at: rawDirectory)
        #expect(files.createFile(atPath: rawDirectory.path(percentEncoded: false), contents: Data()))
        #expect(throws: (any Error).self) { try repository.insert(TestCaptures.capture(at: base)) }
        #expect(try repository.captures(in: everything).isEmpty)
        #expect(try repository.deleteRawCaptures(capturedBefore: base + 1) == 0)
    }

    @Test("raw retention deletes old files and rows; captures keep their thumbnail and text")
    func rawRetention() throws {
        defer { cleanUp() }
        let old = try repository.insert(TestCaptures.capture(at: base))
        let atCutoff = try repository.insert(TestCaptures.capture(at: base + 60))
        let oldURL = try #require(try repository.rawCaptureURL(of: old))

        #expect(try repository.deleteRawCaptures(capturedBefore: base + 60) == 1)
        #expect(!files.fileExists(atPath: oldURL.path(percentEncoded: false)))
        let remaining = try repository.captures(in: everything)
        #expect(remaining.map(\.id) == [old.id, atCutoff.id])
        #expect(remaining.first?.rawCaptureID == nil)
        #expect(remaining.first?.text == "Hello")
        #expect(try repository.thumbnail(ofCapture: old.id) != nil)
        #expect(try repository.rawCaptureURL(of: atCutoff) != nil)
        #expect(try rawFiles().count == 1)
        #expect(try repository.deleteRawCaptures(capturedBefore: base + 60) == 0)
    }

    @Test("a file already deleted by hand still has its row removed")
    func missingFile() throws {
        defer { cleanUp() }
        let stored = try repository.insert(TestCaptures.capture(at: base))
        try files.removeItem(at: try #require(try repository.rawCaptureURL(of: stored)))
        #expect(try repository.deleteRawCaptures(capturedBefore: base + 1) == 1)
    }

    @Test("content retention deletes old captures and their full-size files")
    func contentRetention() throws {
        defer { cleanUp() }
        let old = try repository.insert(TestCaptures.capture(at: base))
        let kept = try repository.insert(TestCaptures.capture(at: base + 60))

        #expect(try repository.deleteCaptures(capturedBefore: base + 60) == 1)
        #expect(try repository.captures(in: everything) == [kept])
        #expect(try repository.thumbnail(ofCapture: old.id) == nil)
        #expect(try rawFiles().count == 1)
        #expect(try repository.rawCaptureURL(of: kept) != nil)
    }

    @Test("files no row tracks are removed; tracked files stay")
    func untrackedFiles() throws {
        defer { cleanUp() }
        let stored = try repository.insert(TestCaptures.capture(at: base))
        let stray = rawDirectory.appending(path: "\(UUID().uuidString).jpg")
        #expect(files.createFile(atPath: stray.path(percentEncoded: false), contents: Data("left over".utf8)))

        #expect(try repository.removeUntrackedRawFiles() == 1)
        #expect(!files.fileExists(atPath: stray.path(percentEncoded: false)))
        let tracked = try #require(try repository.rawCaptureURL(of: stored))
        #expect(files.fileExists(atPath: tracked.path(percentEncoded: false)))
        #expect(try repository.removeUntrackedRawFiles() == 0)
    }

    @Test("an existing raw folder is tightened to 0700 and excluded from backups")
    func tightensFolder() throws {
        defer { cleanUp() }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rawDirectory.path(percentEncoded: false))
        _ = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        #expect(try TestCaptures.mode(rawDirectory) == 0o700)
        let values = try URL(filePath: rawDirectory.path(percentEncoded: false))
            .resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test("stored captures never show their text in descriptions or dumps")
    func redaction() throws {
        defer { cleanUp() }
        let capture = try TestCaptures.capture(at: base, lines: ["hunter2 secret"])
        let stored = try repository.insert(capture)
        for value in [capture as Any, stored, capture.thumbnail] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!String(describing: value).contains("hunter2"))
            #expect(!String(reflecting: value).contains("hunter2"))
            #expect(!dumped.contains("hunter2"))
        }
    }
}
