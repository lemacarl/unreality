import Foundation

/// A source of random numbers for jitter. Inject it so tests can fix the
/// sequence.
public protocol RandomSource: Sendable {
    /// A number in `0..<1`.
    func nextUnit() -> Double
}

/// The system's random number generator.
public struct SystemRandomSource: RandomSource {
    public init() {}
    public func nextUnit() -> Double { Double.random(in: 0..<1) }
}

/// Test double for ``RandomSource``: returns ``values`` in order, repeating
/// the last one when they run out (`0.5` if empty). Values are clamped to
/// `0..<1`.
public final class FakeRandomSource: RandomSource, @unchecked Sendable {
    private let lock = NSLock()
    // Both guarded by `lock`.
    private var queue: [Double]
    private var last = 0.5

    public init(_ values: [Double] = []) {
        queue = values
    }

    public func nextUnit() -> Double {
        lock.withLock {
            if !queue.isEmpty { last = queue.removeFirst() }
            return min(max(last, 0), 0.999_999)
        }
    }
}

/// Whether another app is using a camera right now (for example a video
/// call). Read before every presence check, never prompts and never opens
/// the camera. The AVFoundation implementation comes with #31; it must
/// report true when any camera (built-in, external or Continuity) is in use
/// by another app, and also when it cannot tell.
public protocol CameraUsageSource: Sendable {
    func isCameraInUseByAnotherApplication() -> Bool
}

/// Test double for ``CameraUsageSource``: reports ``inUse``, which a test sets.
public final class FakeCameraUsageSource: CameraUsageSource, @unchecked Sendable {
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var current: Bool

    public init(inUse: Bool = false) {
        current = inUse
    }

    public var inUse: Bool {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    public func isCameraInUseByAnotherApplication() -> Bool { inUse }
}

/// Why ``PresenceScheduler`` did not check on a tick. Carries no camera data.
public enum PresenceSkipReason: String, Sendable, Equatable, CaseIterable {
    /// No tracked activity: before the first sample, after a boundary
    /// (excluded app or site, pause, stop), or the frontmost app is now excluded.
    case noTrackedActivity
    /// A known browser is frontmost but its site could not be checked, so it
    /// may be an excluded site.
    case uncheckedSite
    /// The screen is locked, or this user's session is not on screen.
    case screenLocked
    /// No keyboard, mouse or trackpad input for the idle threshold.
    case idle
    /// Low Power Mode is on, or the Mac is on battery with a low charge.
    case lowPower
    /// Camera access is not granted. The scheduler never asks for it.
    case permissionNotGranted
    /// Another app is using a camera (for example a video call).
    case cameraInUse
    /// The previous check had not finished yet.
    case busy
    /// Capture was paused, tracked activity stopped, or a gate closed while
    /// the check ran; its result was discarded.
    case superseded
}

/// What ``PresenceScheduler`` reports on every tick. Do not log a
/// `sampled` outcome: like the detector, consumers keep presence results
/// out of logs.
public enum PresenceOutcome: Sendable, Equatable {
    case sampled(PresenceSample)
    case skipped(PresenceSkipReason)
    /// The check failed; nothing is known about presence (never "absent").
    case failed(FaceDetectionError)
}

/// Runs a presence check (#32) every few minutes, at a jittered interval,
/// only while tracked activity is in progress, so the camera light comes on
/// rarely and never while the user is away, paused or in an excluded app.
///
/// Rules, checked on every tick (and the gates again when a check returns):
/// - The next tick is ``interval`` plus or minus ``jitter`` of it, drawn
///   fresh each time (default 5 minutes ± 20%, so 4 to 6 minutes). The
///   first tick after ``start(_:)`` or a resume is one such delay away.
/// - Paused means no ticks: the timer is cancelled while `CaptureStateStore`
///   is paused and restarted on resume. Stopped means nothing at all.
/// - Only while tracked activity is in progress, as for screen capture: feed
///   it the coordinator's `ActivitySignal`s. A boundary blocks checks until
///   the next sample, the latest sample is re-run through the privacy
///   filter's current rules, and a browser sample without a checked URL is
///   skipped (fails closed).
/// - Not while ``CaptureGate`` blocks capture: screen locked, idle, Low
///   Power Mode or low battery.
/// - Not without camera permission (read without prompting; this type
///   never requests it) or while another app uses the camera.
/// - One check at a time. The gates are checked again just before the
///   detector is called. Pause, stop or a boundary cancels a check in
///   progress; its result is discarded (reported as `superseded`; after
///   stop, to nobody, or as `superseded` to the sink of a later `start`). A
///   lock, idle, low power or blocklist change during a check does not cut
///   it short, but its result is discarded too (reported with that gate's
///   reason).
@MainActor
public final class PresenceScheduler {
    public static let defaultInterval: Duration = .seconds(300)
    public static let defaultJitter = 0.2

    public let interval: Duration
    /// Fraction of ``interval`` each delay may differ by, in `0..<1`.
    public let jitter: Double
    /// True between ``start(_:)`` and ``stop()`` (also while paused).
    public private(set) var isActive = false

    private let detector: any FaceDetector
    private let cameraUsage: any CameraUsageSource
    private let captureState: CaptureStateStore
    private let filter: PrivacyFilter
    private let gate: CaptureGate
    private let scheduler: any Scheduler
    private let random: any RandomSource
    private var sink: (@MainActor (PresenceOutcome) -> Void)?
    private var subscription: CaptureStateSubscription?
    private var work: ScheduledWork?
    private var inFlight: Task<Void, Never>?
    /// The latest signal's sample, or `nil` after a boundary.
    private var latest: ActivitySample?
    /// Identifies the current timer; a tick from an older one is ignored.
    private var timerID = 0
    /// Bumped by every boundary, pause, resume, start and stop; a check that
    /// sees a different value when it returns is discarded.
    private var generation = 0

    public init(
        detector: any FaceDetector,
        cameraUsage: any CameraUsageSource,
        captureState: CaptureStateStore,
        filter: PrivacyFilter,
        gate: CaptureGate,
        scheduler: any Scheduler,
        random: any RandomSource = SystemRandomSource(),
        interval: Duration = defaultInterval,
        jitter: Double = defaultJitter
    ) {
        precondition(interval > .zero, "interval must be positive")
        self.detector = detector
        self.cameraUsage = cameraUsage
        self.captureState = captureState
        self.filter = filter
        self.gate = gate
        self.scheduler = scheduler
        self.random = random
        self.interval = interval
        self.jitter = jitter.isFinite ? min(max(jitter, 0), 0.99) : 0
    }

    /// Starts the timer (if running) and delivers every tick's outcome to
    /// `sink`. Calling it again replaces the sink.
    public func start(_ sink: @escaping @MainActor (PresenceOutcome) -> Void) {
        self.sink = sink
        guard !isActive else { return }
        isActive = true
        generation += 1
        subscription = captureState.onChange { [weak self] state in self?.captureStateChanged(to: state) }
        if !captureState.isPaused { scheduleNext() }
    }

    /// Stops the timer and cancels a check in progress; its result is never
    /// delivered (a later `start` gets at most `superseded` for it).
    public func stop() {
        guard isActive else { return }
        isActive = false
        sink = nil
        subscription?.cancel()
        subscription = nil
        endTracking()
    }

    /// Takes the coordinator's signals: the output of
    /// `ActivityCoordinator.startSignals` unchanged, boundaries included,
    /// on the main actor. Without boundaries the latest allowed sample would
    /// stay current while an excluded app is frontmost.
    public func receive(_ signal: ActivitySignal) {
        switch signal {
        case let .sample(sample): latest = sample
        case .boundary:
            latest = nil
            generation += 1
            inFlight?.cancel()
        }
    }

    /// Waits for the check in progress, if any, to finish and report.
    public func waitForCheck() async {
        await inFlight?.value
    }

    /// Draws the delay before a tick: ``interval`` scaled by a random factor
    /// in `1 - jitter ..< 1 + jitter`, to the millisecond. Each call uses up
    /// a random draw.
    public func nextDelay() -> Duration {
        let seconds = interval.timeInterval * (1 + jitter * (2 * random.nextUnit() - 1))
        return .milliseconds(Int64((seconds * 1000).rounded()))
    }

    private func captureStateChanged(to state: CaptureState) {
        guard isActive else { return }
        switch state {
        case .paused: endTracking()
        case .running:
            generation += 1
            scheduleNext()
        }
    }

    /// Forgets the latest sample, cancels the timer and any check in progress.
    private func endTracking() {
        generation += 1
        latest = nil
        timerID += 1
        work?.cancel()
        work = nil
        inFlight?.cancel()
    }

    private func scheduleNext() {
        work?.cancel()
        timerID += 1
        let id = timerID
        work = scheduler.schedule(after: nextDelay(), repeating: nil) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.tick(timer: id) }
            } else {
                Task { @MainActor in self?.tick(timer: id) }
            }
        }
    }

    /// Why a check must not run now, or `nil` if it may.
    private func blockingReason() -> PresenceSkipReason? {
        if let reason = gate.blockingReason() {
            switch reason {
            case .screenLocked: return .screenLocked
            case .idle: return .idle
            case .lowPower: return .lowPower
            // Any other gate reason still blocks (fail closed).
            default: return .lowPower
            }
        }
        guard let latest, let sample = filter.filter(latest) else { return .noTrackedActivity }
        if KnownBrowser.isBrowser(sample.app), sample.url == nil { return .uncheckedSite }
        return nil
    }

    private func tick(timer id: Int) {
        guard id == timerID, isActive, !captureState.isPaused, let sink else { return }
        scheduleNext()
        guard inFlight == nil else { return sink(.skipped(.busy)) }
        if let reason = blockingReason() { return sink(.skipped(reason)) }
        guard detector.permission() == .granted else { return sink(.skipped(.permissionNotGranted)) }
        if cameraUsage.isCameraInUseByAnotherApplication() { return sink(.skipped(.cameraInUse)) }
        let started = generation
        let detector = detector
        inFlight = Task { [weak self] in
            // The task only starts after this turn: re-check, so a pause, stop or
            // boundary in between never opens the camera.
            guard let self, !Task.isCancelled, self.mayStillCheck(started) else {
                self?.finish(.failure(.cameraUnavailable), started: started)
                return
            }
            let result: Result<PresenceSample, FaceDetectionError>
            do throws(FaceDetectionError) {
                result = .success(try await detector.detectPresence())
            } catch {
                result = .failure(error)
            }
            self?.finish(result, started: started)
        }
    }

    private func mayStillCheck(_ started: Int) -> Bool {
        started == generation && isActive && !captureState.isPaused && blockingReason() == nil
    }

    private func finish(_ result: Result<PresenceSample, FaceDetectionError>, started: Int) {
        inFlight = nil
        guard isActive, let sink else { return }
        guard started == generation, !captureState.isPaused else { return sink(.skipped(.superseded)) }
        // The screen locked, the user went idle, power dropped or the app became excluded meanwhile.
        if let reason = blockingReason() { return sink(.skipped(reason)) }
        switch result {
        case let .success(sample): sink(.sampled(sample))
        case let .failure(error): sink(.failed(error))
        }
    }
}
