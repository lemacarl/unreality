import Foundation
import Testing
@testable import UnrealityCore

/// A fake screenshot whose luminance is one flat value.
private struct FlatImage: LuminanceReadable {
    let value: UInt8
    var pixelWidth: Int { 1_440 }
    var pixelHeight: Int { 900 }
    func luminance() -> GrayscaleBitmap? {
        GrayscaleBitmap(width: 16, height: 9, pixels: [UInt8](repeating: value, count: 144))
    }
}

/// Counts launch repairs; optionally fails them.
private final class RepairProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var fails = false
    var calls: Int { lock.withLock { count } }
    func repair() throws {
        let fail = lock.withLock { count += 1; return fails }
        if fail { throw CocoaError(.fileReadUnknown) }
    }
}

/// Records activity commands written by the pipeline.
private final class CommandLog: ActivityRecordWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [ActivityRecordCommand] = []
    var commands: [ActivityRecordCommand] { lock.withLock { stored } }
    func write(_ commands: [ActivityRecordCommand]) { lock.withLock { stored += commands } }
}

@MainActor
@Suite("CaptureRuntime (#108, #112)")
struct CaptureRuntimeTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let filter = PrivacyFilter()
    private let settings = InMemorySettingsStore()
    private let trust = FakeAccessibilityTrust(state: .trusted)
    private let source: FakeActivitySource
    private let capturer: FakeScreenCapturer
    private let controller: ScreenCaptureController
    private let recorder: CaptureRecorder
    private let repository: any CaptureRepository
    private let rawDirectory = TestCaptures.temporaryDirectory()
    private let encoder = FakeCaptureImageEncoder()
    private let repair = RepairProbe()
    private let commands = CommandLog()
    private let runtime: CaptureRuntime

    init() throws {
        source = FakeActivitySource(
            clock: time, frontmost: FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42),
            title: "Downloads"
        )
        capturer = FakeScreenCapturer(clock: time)
        capturer.image = FlatImage(value: 100)
        repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        controller = ScreenCaptureController(
            capturer: capturer, captureState: state, filter: filter, gate: .unblocked, scheduler: time
        )
        recorder = CaptureRecorder(
            captureState: state, filter: filter, recognizer: FrameTextRecognizer(service: FakeOCRService()),
            encoder: encoder, repository: repository
        )
        let coordinator = ActivityCoordinator(source: source, captureState: state, trust: trust, filter: filter,
                                              clock: time)
        let (time, settings, repository, repair) = (time, settings, repository, repair)
        runtime = CaptureRuntime(
            coordinator: coordinator, pipeline: ActivityPipeline(filter: filter, writer: commands),
            idleMonitor: IdleMonitor(source: FakeIdleSource(clock: time), clock: time, scheduler: time,
                                     settings: settings),
            controller: controller, recorder: recorder, captureState: state, filter: filter, settings: settings,
            repairOpenSessions: { try repair.repair() }, captures: repository,
            makeRetention: { onReport in
                RetentionJob(captures: repository, activity: nil, presence: nil, summaries: nil, settings: settings,
                             clock: time, scheduler: time, onReport: onReport)
            }
        )
    }

    /// Advances to the next capture tick and waits until its frame is stored or dropped.
    private func tick() async {
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        await recorder.waitForPending()
    }

    @Test("start repairs sessions first, then captures and stores frames of tracked activity")
    func startsInOrder() async {
        await runtime.start()
        #expect(repair.calls == 1)
        #expect(runtime.isRunning && controller.isActive && recorder.isActive && source.isRunning)
        #expect(runtime.launchFailures.isEmpty)
        await tick()
        #expect(runtime.storedCount == 1)
        #expect(runtime.lastSkipReason == nil)
        await runtime.start()
        #expect(repair.calls == 1, "starting again while running does nothing")
    }

    @Test("an unchanged screen is stored once; a new title, a boundary or a pause lets the next frame through")
    func duplicates() async {
        await runtime.start()
        await tick()
        await tick()
        #expect(runtime.storedCount == 1)
        #expect(runtime.duplicateCount == 1)
        source.setTitle("Documents")
        await tick()
        #expect(runtime.storedCount == 2)
        state.pause()
        state.resume() // a fresh snapshot follows
        await tick()
        #expect(runtime.storedCount == 3)
        source.setTitle("Documents") // unchanged: no reset
        await tick()
        #expect(runtime.storedCount == 3)
        #expect(runtime.duplicateCount == 2)
    }

    @Test("a blocklist change resets duplicate detection")
    func blocklistResets() async {
        await runtime.start()
        await tick()
        filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(domains: ["example.org"])))
        await tick()
        #expect(runtime.storedCount == 2)
    }

    @Test("Accessibility lost before a tick drops that tick's frame")
    func trustLossDropsFrame() async {
        await runtime.start()
        trust.state = .notTrusted
        await tick()
        #expect(runtime.storedCount == 0)
        #expect(runtime.lastSkipReason == .superseded)
        await tick()
        #expect(runtime.storedCount == 1, "Finder is not a browser: app-only capture continues")
    }

    @Test("skip reasons are kept for the last tick only")
    func skipReasons() async {
        capturer.permissionState = .notGranted
        await runtime.start()
        await tick()
        #expect(runtime.lastSkipReason == .permissionNotGranted)
        #expect(runtime.storedCount == 0)
    }

    @Test("a duplicate frame clears the last skip reason, so the indicator shows capture running (#162)")
    func duplicateClearsSkip() async {
        await runtime.start()
        await tick()
        capturer.permissionState = .notGranted
        await tick()
        #expect(runtime.lastSkipReason == .permissionNotGranted)
        capturer.permissionState = .granted
        await tick()
        #expect(runtime.duplicateCount == 1)
        #expect(runtime.lastSkipReason == nil)
    }

    @Test("pausing or resuming clears the last skip reason (#162)")
    func pauseClearsSkip() async {
        capturer.permissionState = .notGranted
        await runtime.start()
        await tick()
        #expect(runtime.lastSkipReason == .permissionNotGranted)
        state.pause()
        #expect(runtime.lastSkipReason == nil)
    }

    @Test("a raw-capture retention failure stops keeping full-size images until a run succeeds")
    func retentionFailures() async {
        await runtime.start()
        #expect(recorder.keepsFullSize)
        var failed = RetentionReport()
        failed.failures = [(.rawCaptures, CocoaError(.fileWriteUnknown))]
        runtime.retentionReported(failed)
        #expect(runtime.retentionFailing && !recorder.keepsFullSize)
        runtime.retentionReported(RetentionReport())
        #expect(!runtime.retentionFailing && recorder.keepsFullSize)
        var wipe = RetentionReport()
        wipe.failures = [(.wipe, CocoaError(.fileWriteUnknown))]
        runtime.retentionReported(wipe)
        #expect(runtime.retentionFailing)
    }

    @Test("untracked raw files are removed at launch, before any capture")
    func removesUntrackedFiles() async throws {
        try FileManager.default.createDirectory(at: rawDirectory, withIntermediateDirectories: true)
        let stray = rawDirectory.appending(path: UUID().uuidString + ".jpg")
        try Data([1, 2, 3]).write(to: stray)
        await runtime.start()
        #expect(!FileManager.default.fileExists(atPath: stray.path(percentEncoded: false)))
    }

    @Test("a frame the recorder drops is not a duplicate reference: the next one is stored")
    func droppedFrameResets() async {
        encoder.nextError = .failed
        await runtime.start()
        await tick()
        #expect(runtime.storedCount == 0)
        #expect(runtime.lastDropReason == .encodingFailed)
        await tick()
        #expect(runtime.storedCount == 1)
        #expect(runtime.duplicateCount == 0)
    }

    @Test("a failed launch step is reported and capture still starts")
    func launchFailure() async {
        repair.fails = true
        await runtime.start()
        #expect(runtime.launchFailures == [.repairSessions])
        #expect(runtime.isRunning)
    }

    @Test("stop ends the open activity and stops capture and recording")
    func stop() async {
        await runtime.start()
        await tick()
        runtime.stop()
        #expect(!runtime.isRunning && !controller.isActive && !recorder.isActive && !source.isRunning)
        await tick()
        #expect(runtime.storedCount == 1)
        let inserted = commands.commands.contains { command in
            if case .insert = command { return true }
            return false
        }
        #expect(inserted, "the coordinator's stop boundary completed the open span")
    }

    @Test("stopping for delete-all leaves no write under way; start works again (#43)")
    func stopForDeletion() async throws {
        await runtime.start()
        time.advance(by: .seconds(30))
        await controller.waitForCapture() // the frame is with the recorder now
        await runtime.stopAndWaitForWrites()
        #expect(!runtime.isRunning && !controller.isActive && !recorder.isActive)
        let all = DateInterval(start: .distantPast, end: .distantFuture)
        let afterStop = try repository.captures(in: all).count
        #expect(afterStop == 0, "the frame was still being read when capture stopped")
        await recorder.waitForPending()
        #expect(try repository.captures(in: all).count == afterStop, "nothing landed after the wait")
        await runtime.start()
        #expect(runtime.isRunning)
        source.setTitle("Documents")
        await tick()
        #expect(try repository.captures(in: all).count == afterStop + 1)
    }
}
