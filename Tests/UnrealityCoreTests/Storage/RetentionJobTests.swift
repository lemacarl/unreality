import Foundation
import Testing
@testable import UnrealityCore

/// Records the retention calls it gets; can fail chosen steps. Shared with
/// `RetentionActivityTests`.
final class RecordingCaptureRepository: CaptureRepository, @unchecked Sendable {
    struct Failure: Error {}

    private let lock = NSLock()
    // Guarded by `lock`.
    private var log: [String] = []
    private var rawCutoffs: [Date] = []
    private var contentCutoffs: [Date] = []
    private var failingSteps: Set<String> = []

    var calls: [String] { lock.withLock { log } }
    var rawCutoffsSeen: [Date] { lock.withLock { rawCutoffs } }
    var contentCutoffsSeen: [Date] { lock.withLock { contentCutoffs } }
    func fail(_ steps: Set<String>) { lock.withLock { failingSteps = steps } }
    /// Logs a call made to another repository, to check the order.
    func note(_ call: String) { lock.withLock { log.append(call) } }

    private func record(_ call: String) throws {
        let fails = lock.withLock {
            log.append(call)
            return failingSteps.contains(call)
        }
        if fails { throw Failure() }
    }

    func insert(_ capture: FilteredCapture) throws -> StoredCapture { throw Failure() }
    func captures(in interval: DateInterval) throws -> [StoredCapture] { [] }
    func thumbnail(ofCapture id: Int64) throws -> EncodedImage? { nil }
    func rawCaptureURL(of capture: StoredCapture) throws -> URL? { nil }
    func deleteCapture(id: Int64) throws -> Bool { false }

    func deleteRawCaptures(capturedBefore cutoff: Date) throws -> Int {
        lock.withLock { rawCutoffs.append(cutoff) }
        try record("raw")
        return 2
    }

    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int {
        lock.withLock { contentCutoffs.append(cutoff) }
        try record("captures")
        return 3
    }

    func removeUntrackedRawFiles() throws -> Int {
        try record("untracked")
        return 1
    }

    func finishPendingWipe() throws { try record("wipe") }
}

@Suite("Retention job (#27, fake clock)")
struct RetentionJobTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    private func makeJob(
        _ repository: any CaptureRepository, time: FakeTime, settings: InMemorySettingsStore = InMemorySettingsStore()
    ) -> RetentionJob {
        RetentionJob(
            captures: repository, activity: nil, presence: nil, summaries: nil, settings: settings, clock: time,
            scheduler: time
        )
    }

    @Test("presence samples older than the content window are deleted before the final wipe (#33)")
    func deletesPresence() throws {
        let time = FakeTime(start: start)
        let repository = RecordingCaptureRepository()
        let presence = RecordingPresenceRepository()
        presence.onDelete { repository.note("presence") }
        let settings = InMemorySettingsStore()
        settings.setValue(7, for: AppSettings.contentRetentionDays)
        let job = RetentionJob(
            captures: repository, activity: nil, presence: presence, summaries: nil, settings: settings, clock: time,
            scheduler: time
        )
        let report = job.runNow()
        #expect(repository.calls == ["raw", "captures", "untracked", "presence", "wipe"])
        #expect(presence.cutoffsSeen == [start - 7 * 24 * hour])
        #expect(report.presenceSamplesDeleted == 4)

        presence.fail(true)
        let failed = job.runNow()
        #expect(failed.failures.map { $0.step } == [.presence])
        #expect(failed.presenceSamplesDeleted == 0)
    }

    @Test("runs at start, then every 15 minutes, with cutoffs from the current settings")
    func schedule() throws {
        let time = FakeTime(start: start)
        let repository = RecordingCaptureRepository()
        let settings = InMemorySettingsStore()
        let job = makeJob(repository, time: time, settings: settings)
        job.start()
        job.start() // a second start does not add a schedule
        #expect(time.pendingCount == 1)
        time.advance(by: .zero)
        #expect(repository.calls == ["raw", "captures", "untracked", "wipe"])
        #expect(repository.rawCutoffsSeen == [start - 24 * hour])
        #expect(repository.contentCutoffsSeen == [start - 30 * 24 * hour])

        settings.setValue(2, for: AppSettings.rawCaptureRetentionHours)
        settings.setValue(7, for: AppSettings.contentRetentionDays)
        time.advance(by: .seconds(15 * 60 - 1))
        #expect(repository.rawCutoffsSeen.count == 1)
        time.advance(by: .seconds(1))
        let now = start + 15 * 60
        #expect(repository.rawCutoffsSeen.last == now - 2 * hour)
        #expect(repository.contentCutoffsSeen.last == now - 7 * 24 * hour)

        job.stop()
        #expect(time.pendingCount == 0)
        time.advance(by: .seconds(3600))
        #expect(repository.rawCutoffsSeen.count == 2)
    }

    @Test("a stored raw window over 24 hours is clamped: files are never kept longer than 24 hours")
    func rawWindowIsCapped() throws {
        let time = FakeTime(start: start)
        let repository = RecordingCaptureRepository()
        let settings = InMemorySettingsStore()
        settings.setRawObject(1000, forName: AppSettings.rawCaptureRetentionHours.name)
        makeJob(repository, time: time, settings: settings).runNow()
        #expect(repository.rawCutoffsSeen == [start - 24 * hour])
    }

    @Test("a report callback may call back into the job")
    func reportCallbackMayReenter() throws {
        let time = FakeTime(start: start)
        let repository = RecordingCaptureRepository()
        let reports = Reports()
        let box = JobBox()
        let job = RetentionJob(captures: repository, activity: nil, presence: nil, summaries: nil,
                               settings: InMemorySettingsStore(), clock: time,
                               scheduler: time,
                               onReport: { report in
                                   reports.append(report)
                                   if reports.values.count == 1 { box.job?.runNow() }
                               })
        box.job = job
        job.runNow()
        #expect(reports.values.count == 2)
    }

    @Test("a failing step is reported and the others still run; a failed wipe is retried next run")
    func failuresDoNotStopTheRun() throws {
        let time = FakeTime(start: start)
        let repository = RecordingCaptureRepository()
        repository.fail(["raw", "wipe"])
        let job = makeJob(repository, time: time)

        let first = job.runNow()
        #expect(repository.calls == ["raw", "captures", "untracked", "wipe"])
        #expect(first.failures.map { $0.step } == [.rawCaptures, .wipe])
        #expect(first.wipePending)
        #expect(first.rawCapturesDeleted == 0)
        #expect(first.capturesDeleted == 3)
        #expect(first.untrackedFilesDeleted == 1)

        repository.fail([])
        let second = job.runNow()
        #expect(second.failures.isEmpty)
        #expect(!second.wipePending)
        #expect(second.rawCapturesDeleted == 2)
        #expect(repository.calls.suffix(1) == ["wipe"])
    }

    @Test("full-size files older than the window are deleted at launch; thumbnails and text stay")
    func deletesExpiredRawFiles() throws {
        let rawDirectory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        let old = try repository.insert(TestCaptures.capture(at: start - 25 * hour))
        let young = try repository.insert(TestCaptures.capture(at: start - 23 * hour))
        try repository.insert(TestCaptures.capture(at: start - 31 * 24 * hour))
        let oldFile = try #require(try repository.rawCaptureURL(of: old))
        let youngFile = try #require(try repository.rawCaptureURL(of: young))
        let time = FakeTime(start: start)
        let reports = Reports()
        let job = RetentionJob(captures: repository, activity: nil, presence: nil, summaries: nil,
                               settings: InMemorySettingsStore(), clock: time,
                               scheduler: time,
                               onReport: { reports.append($0) })

        job.start()
        time.advance(by: .zero)
        let everything = DateInterval(start: start - 40 * 24 * hour, end: start + hour)
        let kept = try repository.captures(in: everything)
        #expect(kept.map(\.id) == [old.id, young.id], "content older than 30 days goes too")
        #expect(kept.first?.rawCaptureID == nil, "thumbnail and text stay, the full-size image goes")
        #expect(!FileManager.default.fileExists(atPath: oldFile.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: youngFile.path(percentEncoded: false)))
        #expect(reports.values.first?.rawCapturesDeleted == 2) // old, and ancient's before its capture row went
        #expect(reports.values.first?.capturesDeleted == 1)

        // Exactly 24 hours old is not yet expired (strictly before the cutoff).
        time.advance(by: .seconds(3600))
        #expect(FileManager.default.fileExists(atPath: youngFile.path(percentEncoded: false)))
        time.advance(by: .seconds(15 * 60))
        #expect(!FileManager.default.fileExists(atPath: youngFile.path(percentEncoded: false)))
        #expect(try repository.captures(in: everything).allSatisfy { $0.rawCaptureID == nil })
        #expect(reports.values.allSatisfy { $0.failures.isEmpty })
    }
}

private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [RetentionReport] = []
    var values: [RetentionReport] { lock.withLock { stored } }
    func append(_ report: RetentionReport) { lock.withLock { stored.append(report) } }
}

private final class JobBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var stored: RetentionJob?
    var job: RetentionJob? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite("Retention job stop for delete-all (#43)")
struct RetentionJobStopTests {
    @Test("stopAndWait waits for a run under way and cancels later runs")
    func stopAndWaitWaitsForRun() {
        let time = FakeTime(start: Date(timeIntervalSince1970: 1_800_000_000))
        let presence = RecordingPresenceRepository()
        let inRun = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        presence.onDelete {
            inRun.signal()
            _ = release.wait(timeout: .now() + 30)
        }
        let job = RetentionJob(
            captures: RecordingCaptureRepository(), activity: nil, presence: presence, summaries: nil,
            settings: InMemorySettingsStore(), clock: time, scheduler: time
        )
        let stopped = Flag()
        let done = DispatchSemaphore(value: 0)
        // Dedicated threads, not global queues (CI lesson from #131).
        Thread { _ = job.runNow() }.start()
        #expect(inRun.wait(timeout: .now() + 30) == .success)
        Thread {
            job.stopAndWait()
            stopped.set()
            done.signal()
        }.start()
        #expect(done.wait(timeout: .now() + 0.3) == .timedOut, "still waiting for the run")
        #expect(!stopped.isSet)
        presence.onDelete {}
        release.signal()
        #expect(done.wait(timeout: .now() + 30) == .success)
        job.start()
        job.stopAndWait()
        #expect(time.pendingCount == 0)
        time.advance(by: RetentionJob.interval * 2)
        #expect(presence.cutoffsSeen.count == 1, "only the held run")
    }
}

/// A thread-safe flag.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
