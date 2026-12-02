import Foundation
import Observation

/// Why ``ScreenCaptureController`` did not deliver a frame on a tick.
/// Carries no captured data.
public enum ScreenCaptureSkipReason: String, Sendable, Equatable, CaseIterable {
    /// No tracked activity: before the first sample, after a boundary (an
    /// excluded app or site became frontmost, capture paused or stopped), or
    /// the frontmost app is now excluded by the current rules.
    case noTrackedActivity
    /// A known browser is frontmost but its site could not be checked (a
    /// private window, no Automation or Accessibility permission, an
    /// unsupported browser such as Firefox, a failed read), so it may be
    /// showing an excluded site.
    case uncheckedSite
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
    /// The screen is locked, or this user's session is not on screen (#28).
    case screenLocked
    /// No keyboard, mouse or trackpad input for the idle threshold (#28).
    case idle
    /// Low Power Mode is on, or the Mac is on battery with a low charge (#28).
    case lowPower
}

/// What ``ScreenCaptureController`` reports on every tick.
public enum ScreenCaptureOutcome: Sendable {
    /// A frame, with the (filtered) sample that was frontmost while it was
    /// taken, so storage (#26) can attribute it.
    case captured(CapturedFrame, during: ActivitySample)
    case skipped(ScreenCaptureSkipReason)
}

/// Takes a screenshot every ``interval`` while capture is running and the
/// frontmost activity is tracked (#23).
///
/// Rules, checked on every tick and again when the capture returns:
/// - Paused means nothing is captured: the timer is cancelled while
///   `CaptureStateStore` is paused and restarted on resume.
/// - Nothing is captured while ``CaptureGate`` blocks it: screen locked or
///   session not on screen, the user idle, Low Power Mode or a low battery
///   (#28). The timer keeps running, so capture resumes at the first tick
///   after the condition clears. A frame that returns while the gate blocks
///   is discarded and reported with the gate's reason.
/// - Only while tracked activity is in progress. Feed it the same
///   `ActivitySignal`s as the pipeline (``receive(_:)``): a sample (which
///   already passed the privacy filter) allows capture, a boundary (an
///   excluded app or site became frontmost, a pause, a stop) blocks it until
///   the next sample. It starts blocked, so nothing is captured before the
///   first sample: start it before the coordinator, so it sees the
///   coordinator's first snapshot. At every tick the latest sample is run
///   through the filter's current rules again, so an app or site excluded
///   while frontmost stops capture at once.
/// - Fails closed for browsers: a known browser sample without a checked
///   URL (private window, missing permission, unsupported browser, failed
///   read) is not captured (``ScreenCaptureSkipReason/uncheckedSite``).
/// - Every capture leaves out all windows of excluded apps, using the
///   blocklist of the app's single ``PrivacyFilter`` at that moment, plus
///   Unreality's own windows and apps without a bundle ID
///   (``CaptureExclusion``).
/// - Screen Recording permission is checked before each capture, without
///   prompting, and published as ``permission``. A denied capture updates
///   it too.
/// - A frame is delivered only if nothing changed while it was taken (no
///   new signal, no pause, no stop, no blocklist change); otherwise it is
///   discarded. One capture at a time: a tick during a capture is skipped,
///   and a tick from a cancelled timer is ignored.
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
    @ObservationIgnored private let gate: CaptureGate
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var sink: (@MainActor (ScreenCaptureOutcome) -> Void)?
    @ObservationIgnored private var subscription: CaptureStateSubscription?
    @ObservationIgnored private var work: ScheduledWork?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    /// The latest signal's sample, or `nil` after a boundary (not tracked).
    @ObservationIgnored private var latest: ActivitySample?
    /// Identifies the current timer; a tick from an older one is ignored.
    @ObservationIgnored private var timerID = 0
    /// Bumped by every signal, pause, resume, start and stop; a capture
    /// that sees a different value when it returns is discarded.
    @ObservationIgnored private var generation = 0

    /// - Parameter gate: system conditions (lock, idle, power) checked on
    ///   every tick and when a capture returns (#28).
    /// - Parameter scheduler: runs the ticks. Ticks hop to the main actor;
    ///   a main-queue scheduler (or `FakeTime` driven from the main actor)
    ///   runs them without a hop.
    public init(
        capturer: any ScreenCapturer,
        captureState: CaptureStateStore,
        filter: PrivacyFilter,
        gate: CaptureGate,
        scheduler: any Scheduler,
        interval: Duration = defaultInterval
    ) {
        self.capturer = capturer
        self.captureState = captureState
        self.filter = filter
        self.gate = gate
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
        latest = nil
        timerID += 1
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
        case let .sample(sample): latest = sample
        case .boundary: latest = nil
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
            latest = nil
            work?.cancel()
            work = nil
        case .running:
            startTimer()
        }
    }

    private func startTimer() {
        work?.cancel()
        timerID += 1
        let id = timerID
        work = scheduler.schedule(after: interval, repeating: interval) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.tick(timer: id) }
            } else {
                Task { @MainActor in self?.tick(timer: id) }
            }
        }
    }

    /// The latest sample if it may be captured now, else why not.
    private func capturable() -> Capturability {
        guard let latest, let sample = filter.filter(latest) else { return .skip(.noTrackedActivity) }
        if KnownBrowser.isBrowser(sample.app), sample.url == nil { return .skip(.uncheckedSite) }
        return .capture(sample)
    }

    private enum Capturability {
        case capture(ActivitySample)
        case skip(ScreenCaptureSkipReason)
    }

    private func tick(timer id: Int) {
        guard id == timerID, isActive, !captureState.isPaused, let sink else { return }
        guard inFlight == nil else { return sink(.skipped(.busy)) }
        if let reason = gate.blockingReason() { return sink(.skipped(reason)) }
        let sample: ActivitySample
        switch capturable() {
        case let .capture(value): sample = value
        case let .skip(reason): return sink(.skipped(reason))
        }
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
            self?.finish(result, started: started, sample: sample, exclusion: exclusion)
        }
    }

    private func finish(
        _ result: Result<CapturedFrame, ScreenCaptureError>, started: Int, sample: ActivitySample,
        exclusion: CaptureExclusion
    ) {
        inFlight = nil
        guard isActive, let sink else { return }
        switch result {
        case let .success(frame):
            // The screen locked, the user went idle or power dropped meanwhile.
            if let reason = gate.blockingReason() { return sink(.skipped(reason)) }
            // Discard if anything changed meanwhile, including the blocklist the
            // capture left apps out by.
            guard started == generation, !captureState.isPaused, case .capture = capturable(),
                  exclusion.blocklist == filter.rules.blocklist else {
                return sink(.skipped(.superseded))
            }
            sink(.captured(frame, during: sample))
        case .failure(.permissionDenied):
            if permission != .notGranted { permission = .notGranted }
            sink(.skipped(.permissionNotGranted))
        case .failure:
            sink(.skipped(.failed))
        }
    }
}
