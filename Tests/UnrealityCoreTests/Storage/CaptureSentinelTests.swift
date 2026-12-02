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

    @Test("text and thumbnail only in the database, full size only in its file, none left after a delete")
    func markersStayWhereExpected() throws {
        let directory = TestCaptures.temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let repository = try manager.captureRepository()
        let name = DatabaseManager.fileName
        let databaseFiles: Set = [name, name + "-wal", name + "-shm"]
        let text = "text-sentinel-\(UUID().uuidString)"
        let thumbnail = "thumbnail-sentinel-\(UUID().uuidString)"
        let fullSize = "full-size-sentinel-\(UUID().uuidString)"

        let capture = try #require(PrivacyRules().capture(
            TestCaptures.frameText(at: start, lines: ["before \(text) after"]),
            thumbnail: TestCaptures.image(thumbnail), fullSize: TestCaptures.image(fullSize)
        ))
        let stored = try repository.insert(capture)

        for marker in [text, thumbnail] {
            let found = try allFiles(under: directory).filter { try contains(marker, $0) }
            #expect(!found.isEmpty, "control: the marker is written to the database")
            for url in found {
                let file = url.lastPathComponent
                #expect(databaseFiles.contains(file), "marker outside the database: \(file)")
            }
        }
        let rawFile = try #require(try repository.rawCaptureURL(of: stored))
        let holdingFullSize = try allFiles(under: directory).filter { try contains(fullSize, $0) }
        #expect(holdingFullSize.map(\.lastPathComponent) == [rawFile.lastPathComponent])
        // Nothing a logger would print shows any of them.
        for value in [capture as Any, stored, capture.thumbnail] {
            var dumped = ""
            dump(value, to: &dumped)
            for marker in [text, thumbnail, fullSize] {
                #expect(!String(describing: value).contains(marker))
                #expect(!String(reflecting: value).contains(marker))
                #expect(!dumped.contains(marker))
            }
        }

        #expect(try repository.deleteCaptures(capturedBefore: start + 1) == 1)
        for url in allFiles(under: directory) {
            for marker in [text, thumbnail, fullSize] {
                #expect(try !contains(marker, url), "marker left after delete: \(url.lastPathComponent)")
            }
        }
    }
}
