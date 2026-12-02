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

/// Records presence deletes; can fail them.
private final class RecordingPresenceRepository: PresenceRepository, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private var cutoffs: [Date] = []
    private var stored: [PresenceSample] = []
    private var failing = false

    var cutoffsSeen: [Date] { lock.withLock { cutoffs } }
    var inserted: [PresenceSample] { lock.withLock { stored } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }

    func insert(_ sample: PresenceSample) throws {
        try lock.withLock {
            if failing { throw Failure() }
            stored.append(sample)
        }
    }

    func samples(in interval: DateInterval) throws -> [PresenceSample] { inserted }

    func deleteSamples(sampledBefore cutoff: Date) throws -> Int {
        try lock.withLock {
            cutoffs.append(cutoff)
            if failing { throw Failure() }
            return 4
        }
    }
}

private final class ErrorCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

@Suite("Presence retention and recording (#33)")
struct PresenceRecordingTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("retention deletes samples older than the content window, before the final wipe")
    func retention() throws {
        let time = FakeTime(start: start)
        let presence = RecordingPresenceRepository()
        let settings = InMemorySettingsStore()
        settings.setValue(7, for: AppSettings.contentRetentionDays)
        let rawDirectory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let job = RetentionJob(
            captures: try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory),
            presence: presence, settings: settings, clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(presence.cutoffsSeen == [start - 7 * 86_400])
        #expect(report.presenceSamplesDeleted == 4)

        presence.fail(true)
        let failed = job.runNow()
        #expect(failed.failures.map { $0.step } == [.presence])
        #expect(failed.presenceSamplesDeleted == 0)
    }

    @Test("only sampled outcomes are stored; skipped and failed checks store nothing")
    @MainActor
    func storesSamplesOnly() async throws {
        let presence = RecordingPresenceRepository()
        let recorder = PresenceRecorder(repository: presence)
        let seen = PresenceSample(sampledAt: start, isPresent: true)
        let empty = PresenceSample(sampledAt: start + 300, isPresent: false)
        recorder.receive(.skipped(.idle))
        recorder.receive(.failed(.cameraUnavailable))
        recorder.receive(.failed(.permissionDenied))
        recorder.receive(.sampled(seen))
        recorder.receive(.sampled(empty))
        await recorder.waitForPending()
        #expect(Set(presence.inserted) == [seen, empty])
    }

    @Test("after stop, samples are ignored; a failed insert is reported")
    @MainActor
    func stopAndErrors() async throws {
        let presence = RecordingPresenceRepository()
        let errors = ErrorCount()
        let recorder = PresenceRecorder(repository: presence, onError: { _ in errors.increment() })
        presence.fail(true)
        recorder.receive(.sampled(PresenceSample(sampledAt: start, isPresent: true)))
        await recorder.waitForPending()
        #expect(errors.value == 1)

        presence.fail(false)
        recorder.stop()
        recorder.receive(.sampled(PresenceSample(sampledAt: start, isPresent: true)))
        await recorder.waitForPending()
        #expect(presence.inserted.isEmpty)
        #expect(!recorder.isActive)
    }
}
