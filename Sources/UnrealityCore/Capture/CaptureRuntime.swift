import Foundation
import Observation

/// A launch step of ``CaptureRuntime`` that failed (by name only).
public enum CaptureLaunchStep: String, Sendable, Equatable, CaseIterable {
    /// `DatabaseManager.repairOpenSessions()`.
    case repairSessions
    /// `CaptureRepository.removeUntrackedRawFiles()`.
    case removeUntrackedFiles
}

/// Runs activity tracking and screen capture together (#108): the one place
/// that starts, connects and stops the coordinator, activity pipeline, idle
/// monitor, screen capture controller, duplicate-frame detection, capture
/// recorder and raw-capture retention.
///
/// ``start()`` order: crash repair of open sessions and removal of untracked
/// raw files (off the main actor, before any capture can open a session or
/// write a file), then the retention job (its first run is the launch
/// check), the recorder, the controller (before the coordinator, so it sees
/// the first snapshot), and last the coordinator and idle monitor.
///
/// - Every coordinator signal goes to both the pipeline and the controller.
/// - On every controller outcome the coordinator re-checks Accessibility;
///   a frame is dropped if that produced a new signal (a trust change
///   restarts the source, #138), so a frame taken after a loss is never
///   stored, though it was captured into memory. Frames then go through ``DuplicateFrameDetector``
///   on the main actor (a small luminance bitmap) and, if not duplicates,
///   to ``CaptureRecorder/receive(_:)`` synchronously, in the same main-actor
///   turn, as the recorder requires.
/// - The detector is reset on a boundary, a sample whose app, title or URL
///   changed (not on every sample, so churning titles keep dedupe working),
///   pause and resume, start and stop, a frame the recorder dropped (so the
///   next one is kept), and at the next tick outcome after a blocklist
///   change (#112).
/// - Raw-capture retention reports are consumed: from the first run whose
///   `.rawCaptures` step failed, or while a wipe is pending, full-size images
///   are not kept (``retentionFailing``) until a run succeeds. The app can
///   still log reports by wrapping the handler inside `makeRetention`.
/// - Skip and drop reasons are kept in memory only (presence data,
///   PRIVACY.md); nothing here logs.
@MainActor
@Observable
public final class CaptureRuntime {
    /// True between a completed ``start()`` and ``stop()``.
    public private(set) var isRunning = false
    /// The skip reason of the last tick that did not capture, or `nil` once a
    /// frame is captured (handed to the recorder or found to be a duplicate,
    /// so the indicator shows capture running, #162), on pause or resume, and
    /// for ``ScreenCaptureSkipReason/noTrackedActivity`` when a tracked
    /// sample arrives. Memory only.
    public private(set) var lastSkipReason: ScreenCaptureSkipReason?
    /// The last recorder drop reason, or `nil` after a stored frame.
    public private(set) var lastDropReason: CaptureRecordDropReason?
    /// Frames stored and duplicates skipped since the last start (counts only).
    public private(set) var storedCount = 0
    public private(set) var duplicateCount = 0
    /// Launch steps that failed on the last start.
    public private(set) var launchFailures: [CaptureLaunchStep] = []
    /// Raw-capture retention is failing; full-size images are not kept.
    public private(set) var retentionFailing = false

    @ObservationIgnored private let coordinator: ActivityCoordinator
    @ObservationIgnored private let pipeline: ActivityPipeline
    @ObservationIgnored private let idleMonitor: IdleMonitor
    @ObservationIgnored private let controller: ScreenCaptureController
    @ObservationIgnored private let recorder: CaptureRecorder
    @ObservationIgnored private let captureState: CaptureStateStore
    @ObservationIgnored private let filter: PrivacyFilter
    @ObservationIgnored private let repairOpenSessions: @Sendable () throws -> Void
    @ObservationIgnored private let captures: any CaptureRepository
    @ObservationIgnored private var retention: RetentionJob?
    @ObservationIgnored private let makeRetention: (@escaping @Sendable (RetentionReport) -> Void) -> RetentionJob
    @ObservationIgnored private let keepsFullSize: Bool
    @ObservationIgnored private var detector: DuplicateFrameDetector
    @ObservationIgnored private var lastSampleKey: SampleKey?
    @ObservationIgnored private var lastBlocklist: Blocklist?
    @ObservationIgnored private var signalCount = 0
    @ObservationIgnored private var subscription: CaptureStateSubscription?
    /// Bumped by every start and stop; a start whose launch steps return
    /// after a stop does nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var starting = false

    /// - Parameters:
    ///   - repairOpenSessions: `DatabaseManager.repairOpenSessions` of the
    ///     app's one database; run off the main actor.
    ///   - captures: the capture repository of that database.
    ///   - makeRetention: builds the retention job, wired to the given
    ///     report handler (give it a background scheduler).
    ///   - keepsFullSize: whether full-size images are kept while retention works.
    public init(
        coordinator: ActivityCoordinator, pipeline: ActivityPipeline, idleMonitor: IdleMonitor,
        controller: ScreenCaptureController, recorder: CaptureRecorder, captureState: CaptureStateStore,
        filter: PrivacyFilter, settings: any SettingsStore,
        repairOpenSessions: @escaping @Sendable () throws -> Void, captures: any CaptureRepository,
        makeRetention: @escaping (@escaping @Sendable (RetentionReport) -> Void) -> RetentionJob,
        keepsFullSize: Bool = true
    ) {
        self.coordinator = coordinator
        self.pipeline = pipeline
        self.idleMonitor = idleMonitor
        self.controller = controller
        self.recorder = recorder
        self.captureState = captureState
        self.filter = filter
        self.repairOpenSessions = repairOpenSessions
        self.captures = captures
        self.makeRetention = makeRetention
        self.keepsFullSize = keepsFullSize
        detector = DuplicateFrameDetector(settings: settings)
    }

    /// Runs the launch steps, then starts everything in order. Does nothing
    /// while running or starting.
    public func start() async {
        guard !isRunning, !starting else { return }
        starting = true
        generation += 1
        let run = generation
        let repair = repairOpenSessions
        let captures = captures
        let failures = await Task.detached(priority: .utility) { () -> [CaptureLaunchStep] in
            var failed: [CaptureLaunchStep] = []
            do { try repair() } catch { failed.append(.repairSessions) }
            do { _ = try captures.removeUntrackedRawFiles() } catch { failed.append(.removeUntrackedFiles) }
            return failed
        }.value
        // A stop (and perhaps a newer start) came first: that one owns `starting`.
        guard run == generation else { return }
        starting = false
        launchFailures = failures
        storedCount = 0
        duplicateCount = 0
        lastSkipReason = nil
        lastDropReason = nil
        resetDetector()
        lastBlocklist = filter.rules.blocklist
        let job = retention ?? makeRetention { [weak self] report in
            Task { @MainActor in self?.retentionReported(report) }
        }
        retention = job
        job.start()
        recorder.keepsFullSize = keepsFullSize && !retentionFailing
        recorder.start { [weak self] in self?.recorded($0) }
        controller.start { [weak self] in self?.captured($0) }
        subscription = captureState.onChange { [weak self] _ in
            self?.resetDetector()
            // A reason from before a pause or resume no longer holds (#162).
            self?.lastSkipReason = nil
        }
        coordinator.startSignals { [weak self] in self?.received($0) }
        idleMonitor.start { [weak self] transition in
            Task { @MainActor in
                // The `.ended` that `stop()` sends arrives after stopping; it
                // must still clear the pipeline's idle state.
                guard let self, self.isRunning || Self.isEnd(transition) else { return }
                self.pipeline.receive(transition)
            }
        }
        isRunning = true
    }

    /// Stops everything: the coordinator first (its boundary ends the open
    /// span and blocks capture), then idle, capture, recording and retention.
    public func stop() {
        generation += 1
        starting = false
        guard isRunning else { return }
        isRunning = false
        coordinator.stop()
        idleMonitor.stop()
        controller.stop()
        recorder.stop()
        retention?.stop()
        subscription?.cancel()
        subscription = nil
        resetDetector()
    }

    /// Delete-all (#43): ``stop()``, then waits until the recorder's writes
    /// under way are stored or deleted again and a retention run under way
    /// has finished. The activity writer is the caller's to wait for (the
    /// open span is handed to it by the coordinator's stop boundary).
    /// Launch steps still running from a ``start()`` are not awaited; they
    /// only close sessions or delete untracked files.
    public func stopAndWaitForWrites() async {
        stop()
        await recorder.waitForPending()
        if let job = retention {
            await Task.detached(priority: .userInitiated) { job.stopAndWait() }.value
        }
    }

    /// Stores the open activity span up to `date` and keeps it open (#151):
    /// the hourly summary run calls it with the hour's start before reading
    /// that hour. The write is queued on the activity writer.
    public func flushActivity(through date: Date) {
        pipeline.flush(through: date)
    }

    /// Runs retention now, off the main actor (after waking from sleep).
    public func runRetentionNow() {
        guard isRunning, let job = retention else { return }
        Task.detached(priority: .utility) { job.runNow() }
    }

    /// Consumes a retention report (on the main actor).
    func retentionReported(_ report: RetentionReport) {
        let failing = report.failures.contains { $0.step == .rawCaptures } || report.wipePending
        if failing != retentionFailing { retentionFailing = failing }
        recorder.keepsFullSize = keepsFullSize && !failing
    }

    private func received(_ signal: ActivitySignal) {
        signalCount += 1
        pipeline.receive(signal)
        controller.receive(signal)
        switch signal {
        case .boundary:
            resetDetector()
        case let .sample(sample):
            // Tracked activity is in front again: it is recorded from now on,
            // so the indicator need not wait for the next tick (#162).
            if lastSkipReason == .noTrackedActivity { lastSkipReason = nil }
            let key = SampleKey(sample)
            if key != lastSampleKey {
                detector.reset()
                lastSampleKey = key
            }
        }
    }

    private func captured(_ outcome: ScreenCaptureOutcome) {
        let signalsBefore = signalCount
        coordinator.refreshAccessibilityTrust()
        let blocklist = filter.rules.blocklist
        if blocklist != lastBlocklist {
            detector.reset()
            lastBlocklist = blocklist
        }
        guard case let .captured(frame, _) = outcome else {
            if case let .skipped(reason) = outcome, lastSkipReason != reason { lastSkipReason = reason }
            return
        }
        // Trust changed and the source sent a new snapshot: the frame may show
        // a site that can no longer be checked.
        guard signalCount == signalsBefore else {
            if lastSkipReason != .superseded { lastSkipReason = .superseded }
            return
        }
        if lastSkipReason != nil { lastSkipReason = nil }
        if detector.check(frame).isDuplicate {
            duplicateCount += 1
            return
        }
        recorder.receive(outcome)
    }

    private func recorded(_ outcome: CaptureRecordOutcome) {
        switch outcome {
        case .stored:
            storedCount += 1
            lastDropReason = nil
        case let .dropped(reason):
            lastDropReason = reason
            // The dropped frame is the detector's reference; keep the next one.
            detector.reset()
        }
    }

    nonisolated private static func isEnd(_ transition: IdleTransition) -> Bool {
        if case .ended = transition { return true }
        return false
    }

    private func resetDetector() {
        detector.reset()
        lastSampleKey = nil
    }
}

/// What makes two samples the same activity for duplicate detection.
private struct SampleKey: Equatable {
    let bundleID: String?
    let title: String?
    let url: String?

    init(_ sample: ActivitySample) {
        bundleID = sample.app.bundleID
        title = sample.windowTitle
        url = sample.url
    }
}
