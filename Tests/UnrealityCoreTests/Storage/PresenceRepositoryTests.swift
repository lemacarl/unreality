import Foundation
import Testing
@testable import UnrealityCore

@Suite("PresenceRepository (GRDB, in-memory, #33)")
struct PresenceRepositoryTests {
    // Whole seconds: dates are stored with millisecond precision.
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let database: DatabaseManager
    private let repository: any PresenceRepository
    private var everything: DateInterval { DateInterval(start: base - 86_400, duration: 2 * 86_400) }

    init() throws {
        database = try DatabaseManager.inMemory()
        repository = database.presenceRepository()
    }

    private func sample(_ offset: TimeInterval, _ isPresent: Bool = true) -> PresenceSample {
        PresenceSample(sampledAt: base + offset, isPresent: isPresent)
    }

    @Test("insert round-trips the time and the flag, oldest first")
    func roundTrip() throws {
        try repository.insert(sample(300, false))
        try repository.insert(sample(0, true))
        #expect(try repository.samples(in: everything) == [sample(0, true), sample(300, false)])
    }

    @Test("samples(in:) is half-open on the sample time")
    func halfOpen() throws {
        for offset in [-1.0, 0, 299, 300] { try repository.insert(sample(offset)) }
        let window = DateInterval(start: base, end: base + 300)
        #expect(try repository.samples(in: window).map(\.sampledAt) == [base, base + 299])
    }

    @Test("deleteSamples(sampledBefore:) deletes strictly before the cutoff")
    func deletesBeforeCutoff() throws {
        for offset in [0.0, 100, 200] { try repository.insert(sample(offset)) }
        #expect(try repository.deleteSamples(sampledBefore: base + 100) == 1)
        #expect(try repository.samples(in: everything).map(\.sampledAt) == [base + 100, base + 200])
        #expect(try repository.deleteSamples(sampledBefore: .distantFuture) == 2)
        #expect(try repository.samples(in: everything).isEmpty)
    }

    @Test("the timeline read includes presence samples taken in its interval")
    func timelineRecords() throws {
        try repository.insert(sample(-10))
        try repository.insert(sample(10, false))
        let records = try database.activityRepository()
            .timelineRecords(overlapping: DateInterval(start: base, duration: 3600))
        #expect(records.presence == [sample(10, false)])
    }
}
