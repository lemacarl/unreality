import Foundation
import Testing
@testable import UnrealityCore

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool { lock.withLock { stored } }
    func set() { lock.withLock { stored = true } }
}

@MainActor
@Suite("PresenceRecorder (#33)")
struct PresenceRecorderTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("only sampled outcomes are stored, in order; skipped and failed checks store nothing")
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
        #expect(presence.inserted == [seen, empty])
    }

    @Test("waitForPending() returns only after a write under way has finished")
    func waitsForWrites() async throws {
        let presence = RecordingPresenceRepository()
        presence.holdInserts()
        let recorder = PresenceRecorder(repository: presence)
        let sample = PresenceSample(sampledAt: start, isPresent: true)
        recorder.receive(.sampled(sample))
        let done = Flag()
        let waiter = Task { @MainActor in
            await recorder.waitForPending()
            done.set()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!done.value)
        presence.releaseInserts()
        await waiter.value
        #expect(done.value)
        #expect(presence.inserted == [sample])
    }

    @Test("after stop, samples are ignored; a failed insert is reported")
    func stopAndErrors() async throws {
        let presence = RecordingPresenceRepository()
        let errors = ErrorCounter()
        let recorder = PresenceRecorder(repository: presence, onError: { _ in errors.increment() })
        presence.fail(true)
        recorder.receive(.sampled(PresenceSample(sampledAt: start, isPresent: true)))
        await recorder.waitForPending()
        #expect(errors.failures == 1)

        presence.fail(false)
        recorder.stop()
        recorder.receive(.sampled(PresenceSample(sampledAt: start, isPresent: true)))
        await recorder.waitForPending()
        #expect(presence.inserted.isEmpty)
        #expect(!recorder.isActive)
    }

    @Test("end to end: recorded samples reach the timeline read; failed checks leave no row")
    func endToEnd() async throws {
        let database = try DatabaseManager.inMemory()
        let recorder = PresenceRecorder(repository: database.presenceRepository())
        recorder.receive(.sampled(PresenceSample(sampledAt: start, isPresent: false)))
        recorder.receive(.failed(.noCamera))
        recorder.receive(.sampled(PresenceSample(sampledAt: start + 300, isPresent: true)))
        await recorder.waitForPending()
        let records = try database.activityRepository()
            .timelineRecords(overlapping: DateInterval(start: start, duration: 3600))
        #expect(records.presence == [
            PresenceSample(sampledAt: start, isPresent: false),
            PresenceSample(sampledAt: start + 300, isPresent: true)
        ])
    }
}
