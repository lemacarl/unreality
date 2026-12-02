import Foundation
import Testing
@testable import UnrealityCore

/// The capture store's delete hooks under the conditions retention (#27)
/// meets: refused file names, a blocked log truncation and undeletable files.
@Suite("Capture store retention edge cases")
struct RetentionStorageTests {
    private let files = FileManager.default
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path(percentEncoded: false)) }

    private func setMode(_ mode: Int, _ url: URL) throws {
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false))
    }

    /// Every regular file under `directory` holding `marker`.
    private func holding(_ marker: String, under directory: URL) throws -> [String] {
        let all = files.enumerator(at: directory, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return try all.filter { url in
            var isDirectory: ObjCBool = false
            guard files.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
                  !isDirectory.boolValue else { return false }
            return try Data(contentsOf: url).range(of: Data(marker.utf8)) != nil
        }.map(\.lastPathComponent)
    }

    @Test("a row naming a file the folder refuses is deleted and reported; other files still go; nothing else touched")
    func refusedFileName() throws {
        let parent = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: parent) }
        let rawDirectory = parent.appending(path: "raw", directoryHint: .isDirectory)
        let manager = try DatabaseManager.inMemory()
        let repository = try manager.captureRepository(rawDirectory: rawDirectory)
        let stored = try repository.insert(TestCaptures.capture(at: start))
        let outside = parent.appending(path: "outside.jpg")
        #expect(files.createFile(atPath: outside.path(percentEncoded: false), contents: Data("keep".utf8)))
        try manager.insertRawCaptureRow(fileName: "../outside.jpg", capturedAt: start - 3600)
        let file = try #require(try repository.rawCaptureURL(of: stored))

        #expect(throws: StorageError.invalidRawFileNames(1)) {
            try repository.deleteRawCaptures(capturedBefore: start + 1)
        }
        #expect(!exists(file))
        #expect(exists(outside))
        // Both rows are gone, so the next run is clean.
        #expect(try repository.deleteRawCaptures(capturedBefore: start + 1) == 0)
    }

    @Test("a read held by another connection leaves the wipe pending; the delete is committed; a later wipe finishes")
    func wipePendingWhileAnotherConnectionReads() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let repository = try DatabaseManager.open(in: directory).captureRepository()
        let stored = try repository.insert(TestCaptures.capture(at: start))
        let other = try DatabaseManager.open(in: directory)
        let reading = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        // A dedicated thread, not a global queue: this test blocks its own
        // thread on semaphores, and under CI load (Vision models loading in
        // parallel suites) GCD did not start a global-queue block for 60 s.
        Thread {
            defer {
                reading.signal() // also when the read fails, so the test fails instead of hanging
                finished.signal()
            }
            try? other.withReadSnapshot {
                reading.signal()
                _ = release.wait(timeout: .now() + 30)
            }
        }.start()
        #expect(reading.wait(timeout: .now() + 30) == .success)

        #expect(throws: StorageError.wipePending) { try repository.deleteRawCaptures(capturedBefore: start + 1) }
        #expect(try repository.rawCaptureURL(of: stored) == nil, "the delete itself was committed")
        #expect(try repository.captures(in: DateInterval(start: start, duration: 1)).count == 1)

        release.signal()
        #expect(finished.wait(timeout: .now() + 30) == .success)
        try repository.finishPendingWipe()
        let wal = directory.appending(path: DatabaseManager.fileName + "-wal").path(percentEncoded: false)
        #expect((try files.attributesOfItem(atPath: wal)[.size] as? Int) == 0)
    }

    @Test("deleteCapture(id:) with an undeletable file: row gone, file kept and tracked, then removed by raw retention")
    func deleteCaptureWithUndeletableFile() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let repository = try DatabaseManager.open(in: directory).captureRepository()
        let rawDirectory = directory.appending(path: DatabaseManager.rawCaptureFolderName, directoryHint: .isDirectory)
        let text = "text-sentinel-\(UUID().uuidString)"
        let thumbnail = "thumbnail-sentinel-\(UUID().uuidString)"
        let fullSize = "full-size-sentinel-\(UUID().uuidString)"
        let capture = try #require(PrivacyRules().capture(
            TestCaptures.frameText(at: start, lines: [text]),
            thumbnail: TestCaptures.image(thumbnail), fullSize: TestCaptures.image(fullSize)
        ))
        let stored = try repository.insert(capture)
        let file = try #require(try repository.rawCaptureURL(of: stored))

        try setMode(0o500, rawDirectory)
        defer { try? setMode(0o700, rawDirectory) }
        #expect(throws: POSIXError(.EACCES)) { try repository.deleteCapture(id: stored.id) }
        #expect(try repository.captures(in: DateInterval(start: start, duration: 1)).isEmpty)
        #expect(try holding(text, under: directory).isEmpty)
        #expect(try holding(thumbnail, under: directory).isEmpty)
        #expect(try holding(fullSize, under: directory) == [file.lastPathComponent], "still tracked, not orphaned")
        #expect(try repository.removeUntrackedRawFiles() == 0)

        try setMode(0o700, rawDirectory)
        #expect(try repository.deleteRawCaptures(capturedBefore: start + 1) == 1)
        #expect(try holding(fullSize, under: directory).isEmpty)
    }
}
