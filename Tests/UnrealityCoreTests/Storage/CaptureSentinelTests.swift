import Foundation
import Testing
import UnrealityCore

@Suite("Capture storage on disk (sentinel)")
struct CaptureSentinelTests {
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

    @Test("OCR text reaches only the database, and a delete leaves no copy of it on disk")
    func textOnlyInDatabase() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let rawDirectory = directory.appending(path: DatabaseManager.rawCaptureFolderName)
        let repository = try manager.captureRepository(rawDirectory: rawDirectory)
        let name = DatabaseManager.fileName
        let databaseFiles: Set = [name, name + "-wal", name + "-shm"]
        let marker = "unreality-sentinel-\(UUID().uuidString)"

        let capture = try TestCaptures.capture(at: start, lines: ["before \(marker) after"])
        let stored = try repository.insert(capture)

        let onDisk = try allFiles(under: directory).filter { try contains(marker, $0) }
        #expect(!onDisk.isEmpty, "control: the marker is written to the database")
        for url in onDisk {
            let file = url.lastPathComponent
            #expect(databaseFiles.contains(file), "marker outside the database: \(file)")
        }
        #expect(allFiles(under: rawDirectory).count == 1)
        // Nothing a logger would print shows it either.
        for value in [capture as Any, stored] {
            #expect(!String(describing: value).contains(marker))
            #expect(!String(reflecting: value).contains(marker))
        }

        #expect(try repository.deleteCaptures(capturedBefore: start + 1) == 1)
        for url in allFiles(under: directory) {
            #expect(try !contains(marker, url), "marker left on disk after delete: \(url.lastPathComponent)")
        }
        #expect(allFiles(under: rawDirectory).isEmpty)
    }
}
