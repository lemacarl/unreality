import Foundation
import Testing
import UnrealityCore

@Suite("DatabaseManager.repairOpenSessions")
struct SessionRepairTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let everything = DateInterval(start: .distantPast, end: .distantFuture)

    @Test("a session left open by a crash ends at its last stored event; one without events is deleted")
    func repairs() throws {
        let database = try DatabaseManager.inMemory()
        let repository = database.activityRepository()
        let closed = try #require(repository.startSession(at: base).id)
        try repository.insert(TestEvents.event(.app, from: base, to: base + 10, sessionID: closed))
        try repository.endSession(id: closed, at: base + 10)
        let crashed = try #require(repository.startSession(at: base + 100).id)
        try repository.insert(TestEvents.event(.app, from: base + 100, to: base + 160, sessionID: crashed))
        try repository.insert(TestEvents.event(.app, from: base + 160, to: base + 190, sessionID: crashed))
        try repository.insert(TestEvents.event(.idle, from: base + 190, to: base + 900)) // no session
        // An event ending before its session's start (not written by the pipeline): ends at the start.
        let early = try #require(repository.startSession(at: base + 2_000).id)
        try repository.insert(TestEvents.event(.app, from: base + 1_900, to: base + 1_950, sessionID: early))
        let empty = try #require(repository.startSession(at: base + 1_000).id)

        #expect(try database.repairOpenSessions() == 3)
        let sessions = try repository.sessions(overlapping: everything)
        #expect(sessions == [
            ActivitySession(id: closed, startedAt: base, endedAt: base + 10),
            ActivitySession(id: crashed, startedAt: base + 100, endedAt: base + 190),
            ActivitySession(id: early, startedAt: base + 2_000, endedAt: base + 2_000)
        ])
        #expect(!sessions.contains { $0.id == empty })
        #expect(try repository.events(overlapping: everything).count == 5)
        #expect(try database.repairOpenSessions() == 0) // nothing left to repair
    }
}
