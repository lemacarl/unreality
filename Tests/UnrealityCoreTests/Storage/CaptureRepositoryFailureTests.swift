import Foundation
import Testing
@testable import UnrealityCore

/// Failure paths and folder safety of the capture store (#26).
@Suite("CaptureRepository failures and folder safety")
struct CaptureRepositoryFailureTests {
    private struct Injected: Error {}

    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let rawDirectory = TestCaptures.temporaryDirectory()
    private let files = FileManager.default
    private var everything: DateInterval { DateInterval(start: base - 86_400, duration: 2 * 86_400) }

    private func rawFiles() throws -> [String] {
        try files.contentsOfDirectory(atPath: rawDirectory.path(percentEncoded: false)).sorted()
    }

    private func setMode(_ mode: Int) throws {
        try files.setAttributes([.posixPermissions: mode], ofItemAtPath: rawDirectory.path(percentEncoded: false))
    }

    @Test("a failure after the file is written rolls back the rows and removes the file")
    func rollbackRemovesFile() throws {
        defer { try? files.removeItem(at: rawDirectory) }
        let manager = try DatabaseManager.inMemory()
        let folder = RawCaptureFolder(directory: rawDirectory)
        try folder.prepare()
        let failing = GRDBCaptureRepository(
            writer: manager.writer, folder: folder, afterFileWrite: { [rawDirectory] in
                // The file exists when the later step fails.
                let path = rawDirectory.path(percentEncoded: false)
                let written = try FileManager.default.contentsOfDirectory(atPath: path)
                guard written.count == 1 else { throw CocoaError(.fileNoSuchFile) }
                throw Injected()
            }
        )
        #expect(throws: Injected.self) { try failing.insert(TestCaptures.capture(at: base)) }
        #expect(try rawFiles().isEmpty)
        let repository = try manager.captureRepository(rawDirectory: rawDirectory)
        #expect(try repository.captures(in: everything).isEmpty)
        #expect(try repository.removeUntrackedRawFiles() == 0)
    }

    @Test("a file that cannot be deleted keeps its row; capture rows are deleted anyway; a later run cleans up")
    func partialDeleteFailure() throws {
        defer {
            try? setMode(0o700)
            try? files.removeItem(at: rawDirectory)
        }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let stored = try repository.insert(TestCaptures.capture(at: base))
        try setMode(0o500)

        #expect(throws: (any Error).self) { try repository.deleteRawCaptures(capturedBefore: base + 1) }
        #expect(try repository.rawCaptureURL(of: stored) != nil)
        #expect(throws: (any Error).self) { try repository.deleteCaptures(capturedBefore: base + 1) }
        #expect(try repository.captures(in: everything).isEmpty)
        #expect(try rawFiles().count == 1)

        try setMode(0o700)
        #expect(try repository.deleteRawCaptures(capturedBefore: base + 1) == 1)
        #expect(try rawFiles().isEmpty)
    }

    @Test("only untracked capture files are removed: other files, links and folders survive")
    func untrackedCleanupIsNarrow() throws {
        defer { try? files.removeItem(at: rawDirectory) }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let survivors = [DatabaseManager.fileName, "notes.txt", "\(UUID().uuidString.lowercased()).jpg",
                         "\(UUID().uuidString).png", "\(UUID().uuidString)"]
        for name in survivors {
            #expect(files.createFile(atPath: rawDirectory.appending(path: name).path(percentEncoded: false),
                                     contents: Data("keep".utf8)))
        }
        let folderName = "\(UUID().uuidString).jpg"
        try files.createDirectory(at: rawDirectory.appending(path: folderName), withIntermediateDirectories: false)
        let linkName = "\(UUID().uuidString).jpg"
        try files.createSymbolicLink(at: rawDirectory.appending(path: linkName),
                                     withDestinationURL: rawDirectory.appending(path: "notes.txt"))
        let stray = "\(UUID().uuidString).jpg"
        #expect(files.createFile(atPath: rawDirectory.appending(path: stray).path(percentEncoded: false),
                                 contents: Data("left over".utf8)))

        #expect(try repository.removeUntrackedRawFiles() == 1)
        #expect(try rawFiles() == (survivors + [folderName, linkName]).sorted())
    }

    @Test("the raw folder cannot be the database's own folder; the default sits next to it")
    func folderPlacement() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        #expect(throws: (any Error).self) { try manager.captureRepository(rawDirectory: directory) }
        #expect(throws: (any Error).self) {
            try manager.captureRepository(rawDirectory: directory.deletingLastPathComponent())
        }
        #expect(throws: (any Error).self) { try DatabaseManager.inMemory().captureRepository() }

        let stored = try manager.captureRepository().insert(TestCaptures.capture(at: base))
        let url = try #require(try manager.captureRepository().rawCaptureURL(of: stored))
        #expect(url.deletingLastPathComponent().lastPathComponent == DatabaseManager.rawCaptureFolderName)
        #expect(DatabaseManager.rawCaptureFolderName.hasSuffix(".noindex"))
    }

    @Test("deleting one capture removes its file and rows only")
    func deleteOne() throws {
        defer { try? files.removeItem(at: rawDirectory) }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let gone = try repository.insert(TestCaptures.capture(at: base))
        let kept = try repository.insert(TestCaptures.capture(at: base + 1))

        #expect(try repository.deleteCapture(id: gone.id))
        #expect(try !repository.deleteCapture(id: gone.id))
        #expect(try repository.captures(in: everything) == [kept])
        #expect(try repository.thumbnail(ofCapture: gone.id) == nil)
        #expect(try rawFiles().count == 1)
        #expect(try repository.deleteRawCaptures(capturedBefore: base + 1) == 0)
    }

    @Test("insert returns the row as stored, at millisecond precision")
    func readBack() throws {
        defer { try? files.removeItem(at: rawDirectory) }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let stored = try repository.insert(TestCaptures.capture(at: base + 0.123_456, fullSize: false))
        #expect(try repository.captures(in: everything) == [stored])
        #expect(abs(stored.capturedAt.timeIntervalSince(base) - 0.123) < 0.000_5)
    }

    @Test("raw retention past one delete chunk deletes every file and row")
    func manyRawCaptures() throws {
        defer { try? files.removeItem(at: rawDirectory) }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let count = GRDBCaptureRepository.deleteChunkSize + 1
        for offset in 0..<count {
            try repository.insert(TestCaptures.capture(at: base + Double(offset)))
        }
        #expect(try repository.deleteRawCaptures(capturedBefore: base + Double(count)) == count)
        #expect(try rawFiles().isEmpty)
        #expect(try repository.captures(in: everything).allSatisfy { $0.rawCaptureID == nil })
    }
}
