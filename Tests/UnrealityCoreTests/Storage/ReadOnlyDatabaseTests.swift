import Foundation
import Testing
import UnrealityCore

@Suite("Read-only database for the MCP helper (#230)")
struct ReadOnlyDatabaseTests {
    private let files = FileManager.default
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func temporaryDirectory() -> URL {
        files.temporaryDirectory
            .appending(path: "unreality-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func path(_ directory: URL) -> String {
        directory.appending(path: DatabaseManager.fileName).path(percentEncoded: false)
    }

    @Test("a missing folder or file is reported and nothing is created")
    func missing() throws {
        let directory = temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        #expect(throws: ReadOnlyDatabaseError.missing) { try ReadOnlyDatabase.open(in: directory) }
        #expect(!files.fileExists(atPath: directory.path(percentEncoded: false)))
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: ReadOnlyDatabaseError.missing) { try ReadOnlyDatabase.open(in: directory) }
        #expect(!files.fileExists(atPath: path(directory)))
    }

    @Test("a database the app has not migrated is refused, and stays unmigrated")
    func notMigrated() throws {
        let directory = temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        // An empty file is a valid, empty SQLite database.
        #expect(files.createFile(atPath: path(directory), contents: nil, attributes: [.posixPermissions: 0o600]))
        let database = try ReadOnlyDatabase.open(in: directory)
        #expect(throws: ReadOnlyDatabaseError.schemaMismatch) { try database.read { try $0.projects() } }
        let size = try files.attributesOfItem(atPath: path(directory))[.size] as? Int
        #expect(size == 0)
    }

    @Test("reads what the app stored, in one snapshot, without changing file modes")
    func reads() throws {
        let directory = temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let hour = DateInterval(start: start, duration: 3_600)
        do {
            let manager = try DatabaseManager.open(in: directory)
            try manager.activityRepository().insert(TestEvents.event(.app, from: start, to: start + 60))
            try manager.hourlySummaryRepository().save(HourlySummaryRecord(hour: hour, state: .summarized(
                HourlySummary(hour: hour, text: "Wrote tests.", model: "m", inputTokens: 1, outputTokens: 1)
            )))
            _ = try manager.projectRepository().addProject(named: "Unreality")
        }
        let database = try ReadOnlyDatabase.open(in: directory)
        let (events, summaries, projects) = try database.read { snapshot in
            (
                try snapshot.events(overlapping: hour), try snapshot.hourlySummaries(in: hour),
                try snapshot.projects()
            )
        }
        #expect(events.count == 1)
        #expect(summaries.count == 1)
        #expect(projects.map(\.name) == ["Unreality"])
        #expect(try database.read { try $0.captures(in: hour) }.isEmpty)
        #expect(try database.read { try $0.dailySummaries(in: hour) }.isEmpty)
        #expect(try database.read { try $0.projectRules() }.isEmpty)
        let mode = try files.attributesOfItem(atPath: path(directory))[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test("the app keeps writing while the helper has the file open")
    func appStillWrites() throws {
        let directory = temporaryDirectory()
        defer { try? files.removeItem(at: directory) }
        let manager = try DatabaseManager.open(in: directory)
        let database = try ReadOnlyDatabase.open(in: directory)
        let hour = DateInterval(start: start, duration: 3_600)
        #expect(try database.read { try $0.events(overlapping: hour) }.isEmpty)
        try manager.activityRepository().insert(TestEvents.event(.app, from: start, to: start + 60))
        #expect(try database.read { try $0.events(overlapping: hour) }.count == 1)
    }
}
