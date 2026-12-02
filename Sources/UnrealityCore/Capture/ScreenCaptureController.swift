import Foundation
import Observation

/// Why ``ScreenCaptureController`` did not deliver a frame on a tick.
/// Carries no captured data.
public enum ScreenCaptureSkipReason: String, Sendable, Equatable, CaseIterable {
    /// No tracked activity: before the first sample, or after a boundary
    /// (an excluded app or site became frontmost, capture paused or stopped).
    case noTrackedActivity
    /// Screen Recording is not granted.
    case permissionNotGranted
    /// The previous capture had not finished yet.
    case busy
    /// Activity changed, or capture was paused or stopped, while the capture
    /// ran, so the frame may show something it was not taken for; it was
    /// discarded.
    case superseded
    /// The capturer failed for another reason.
    case failed
}

/// What ``ScreenCaptureController`` reports on every tick.
public enum ScreenCaptureOutcome: Sendable {
    case captured(CapturedFrame)
    case skipped(ScreenCaptureSkipReason)
}

/// Takes a screenshot every ``interval`` while capture is running and the
/// frontmost activity is tracked (#23).
///
/// Rules, checked on every tick and again when the capture returns:
/// - Paused means nothing is captured: the timer is cancelled while
///   `CaptureStateStore` is paused and restarted on resume.
/// - Only while tracked activity is in progress. Feed it the same
///   `ActivitySignal`s as the pipeline (``receive(_:)``): a sample (which
///   already passed the privacy filter) allows capture, a boundary (an
///   excluded app or site became frontmost, a pause, a stop) blocks it until
///   the next sample. It starts blocked, so nothing is captured before the
///   first sample.
/// - Every capture leaves out all windows of excluded apps, using the
///   blocklist of the app's single ``PrivacyFilter`` at that moment, plus
///   Unreality's own windows and apps without a bundle ID
///   (``CaptureExclusion``).
/// - Screen Recording permission is checked before each capture, without
///   prompting, and published as ``permission``. A denied capture updates
///   it too.
/// - A frame is delivered only if nothing changed while it was taken (no
///   new signal, no pause, no stop); otherwise it is discarded. One capture
///   at a time: a tick during a capture is skipped.
@MainActor
@Observable
public final class ScreenCaptureController {
    public static let defaultInterval: Duration = .seconds(30)

    /// Latest known Screen Recording permission, updated before every
    /// capture and by ``refreshPermission()``. Never prompts.
    public private(set) var permission: ScreenCapturePermission
    /// True between ``start(_:)`` and ``stop()`` (also while paused).
    public private(set) var isActive = false

    @ObservationIgnored public let interval: Duration
    @ObservationIgnored private let capturer: any ScreenCapturer
    @ObservationIgnored private let captureState: CaptureStateStore
    @ObservationIgnored private let filter: PrivacyFilter
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var sink: (@MainActor (ScreenCaptureOutcome) -> Void)?
    @ObservationIgnored private var subscription: CaptureStateSubscription?
    @ObservationIgnored private var work: ScheduledWork?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    /// Whether the latest signal was a sample (tracked activity).
    @ObservationIgnored private var tracked = false
    /// Bumped by every signal, pause, resume, start and stop; a capture
    /// that sees a different value when it returns is discarded.
    @ObservationIgnored private var generation = 0

    /// - Parameter scheduler: runs the ticks. Ticks hop to the main actor;
    ///   a main-queue scheduler (or `FakeTime` driven from the main actor)
    ///   runs them without a hop.
    public init(
        capturer: any ScreenCapturer,
        captureState: CaptureStateStore,
        filter: PrivacyFilter,
        scheduler: any Scheduler,
        interval: Duration = defaultInterval
    ) {
        self.capturer = capturer
        self.captureState = captureState
        self.filter = filter
        self.scheduler = scheduler
        self.interval = interval
        permission = capturer.permission()
    }

    /// Starts the timer (if running) and delivers every tick's outcome to
    /// `sink`. Calling it again replaces the sink.
    public func start(_ sink: @escaping @MainActor (ScreenCaptureOutcome) -> Void) {
        self.sink = sink
        refreshPermission()
        guard !isActive else { return }
        isActive = true
        generation += 1
        subscription = captureState.onChange { [weak self] state in self?.captureStateChanged(to: state) }
        if !captureState.isPaused { startTimer() }
    }

    /// Stops the timer. A capture in progress is discarded; nothing is
    /// delivered afterwards.
    public func stop() {
        guard isActive else { return }
        isActive = false
        generation += 1
        tracked = false
        subscription?.cancel()
        subscription = nil
        work?.cancel()
        work = nil
        sink = nil
    }

    /// Takes the coordinator's signals (`ActivityCoordinator.startSignals`).
    public func receive(_ signal: ActivitySignal) {
        generation += 1
        switch signal {
        case .sample: tracked = true
        case .boundary: tracked = false
        }
    }

    /// Re-reads the permission, for example when the app becomes active
    /// after the user changed it in System Settings. Never prompts.
    public func refreshPermission() {
        let state = capturer.permission()
        if state != permission { permission = state }
    }

    /// Waits for the capture in progress, if any, to finish and report.
    public func waitForCapture() async {
        await inFlight?.value
    }

    private func captureStateChanged(to state: CaptureState) {
        guard isActive else { return }
        generation += 1
        switch state {
        case .paused:
            tracked = false
            work?.cancel()
            work = nil
        case .running:
            startTimer()
        }
    }

    private func startTimer() {
        work?.cancel()
        work = scheduler.schedule(after: interval, repeating: interval) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.tick() }
            } else {
                Task { @MainActor in self?.tick() }
            }
        }
    }

    private func tick() {
        guard isActive, !captureState.isPaused, let sink else { return }
        guard inFlight == nil else { return sink(.skipped(.busy)) }
        guard tracked else { return sink(.skipped(.noTrackedActivity)) }
        refreshPermission()
        guard permission == .granted else { return sink(.skipped(.permissionNotGranted)) }
        let started = generation
        let exclusion = CaptureExclusion(blocklist: filter.rules.blocklist)
        let capturer = capturer
        inFlight = Task { [weak self] in
            let result: Result<CapturedFrame, ScreenCaptureError>
            do throws(ScreenCaptureError) {
                result = .success(try await capturer.capture(excluding: exclusion))
            } catch {
                result = .failure(error)
            }
            self?.finish(result, started: started)
        }
    }

    private func finish(_ result: Result<CapturedFrame, ScreenCaptureError>, started: Int) {
        inFlight = nil
        guard isActive, let sink else { return }
        switch result {
        case let .success(frame):
            guard started == generation, tracked, !captureState.isPaused else { return sink(.skipped(.superseded)) }
            sink(.captured(frame))
        case .failure(.permissionDenied):
            permission = .notGranted
            sink(.skipped(.permissionNotGranted))
        case .failure:
            sink(.skipped(.failed))
        }
    }
}
