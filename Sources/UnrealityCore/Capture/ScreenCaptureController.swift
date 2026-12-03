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
    /// private window, no Accessibility permission, an unsupported browser
    /// such as Firefox, a failed read), so it may be showing an excluded site.
    case uncheckedSite
    /// Like ``uncheckedSite``, because Automation permission for the
    /// frontmost browser is not granted (denied or not decided yet, #142).
    case browserAutomationOff
    /// Like ``uncheckedSite``, because the user has not turned URL reading
    /// on for the frontmost browser (#72).
    case browserURLsOff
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
    /// The capture did not return within ``ScreenCaptureController/captureTimeout``;
    /// it was abandoned and its frame, if it ever returns, is discarded. Also
    /// reported, without capturing, while too many abandoned captures are
    /// still outstanding.
    case timedOut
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
///   read) is not captured (``ScreenCaptureSkipReason/uncheckedSite``, or
///   ``ScreenCaptureSkipReason/browserAutomationOff`` without Automation).
/// - Every capture leaves out all windows of excluded apps, using the
///   blocklist of the app's single ``PrivacyFilter`` at that moment, plus
///   Unreality's own windows, apps without a bundle ID and the bundle IDs
///   from `alsoExcluding` (browsers whose site reading is off, #72)
///   (``CaptureExclusion``).
/// - Screen Recording permission is checked before each capture, without
///   prompting, and published as ``permission``. A denied capture updates
///   it too. ``access`` tells a grant lost since launch (macOS 15's monthly
///   re-prompt, or the user turning it off) from one never given (#29).
///   Capture resumes at the next tick once the permission reads granted
///   again; the timer keeps running meanwhile, so no relaunch is needed.
/// - A frame is delivered only if nothing changed while it was taken (no
///   new signal, no pause, no stop, no change to the apps left out); otherwise it is
///   discarded. One capture at a time: a tick during a capture is skipped,
///   and a tick from a cancelled timer is ignored.
/// - A capture that has not returned after ``captureTimeout`` is abandoned
///   and reported as ``ScreenCaptureSkipReason/timedOut``, so a hung
///   ScreenCaptureKit call cannot leave every later tick `busy`. Its frame,
///   if it ever returns, is discarded. While ``maxAbandonedCaptures`` of them
///   are still outstanding no new capture starts (reported `timedOut`).
@MainActor
@Observable
public final class ScreenCaptureController {
    public static let defaultInterval: Duration = .seconds(30)
    /// A screenshot normally takes well under a second.
    public static let defaultCaptureTimeout: Duration = .seconds(20)
    /// Abandoned captures still outstanding before ticks stop starting new ones.
    public static let maxAbandonedCaptures = 2

    /// Latest known Screen Recording permission, updated before every
    /// capture and by ``refreshPermission()``. Never prompts.
    public private(set) var permission: ScreenCapturePermission
    /// True once ``permission`` read granted since this controller was made.
    private var wasGranted: Bool
    /// True between ``start(_:)`` and ``stop()`` (also while paused).
    public private(set) var isActive = false

    @ObservationIgnored public let interval: Duration
    @ObservationIgnored public let captureTimeout: Duration
    @ObservationIgnored private let capturer: any ScreenCapturer
    @ObservationIgnored private let captureState: CaptureStateStore
    @ObservationIgnored private let filter: PrivacyFilter
    @ObservationIgnored private let gate: CaptureGate
    @ObservationIgnored private let scheduler: any Scheduler
    @ObservationIgnored private var sink: (@MainActor (ScreenCaptureOutcome) -> Void)?
    @ObservationIgnored private var subscription: CaptureStateSubscription?
    @ObservationIgnored private var work: ScheduledWork?
    @ObservationIgnored private var inFlight: Task<Void, Never>?
    /// Identifies the capture in flight; a result or timeout for another is stale.
    @ObservationIgnored private var captureID = 0
    @ObservationIgnored private var timeoutWork: ScheduledWork?
    /// Captures that timed out and have not returned yet.
    @ObservationIgnored private var abandoned: Set<Int> = []
    /// The latest signal's sample, or `nil` after a boundary (not tracked).
    @ObservationIgnored private var latest: ActivitySample?
    /// Identifies the current timer; a tick from an older one is ignored.
    @ObservationIgnored private var timerID = 0
    /// Bumped by every signal, pause, resume, start and stop; a capture
    /// that sees a different value when it returns is discarded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let alsoExcluding: @MainActor () -> Set<String>

    /// - Parameter gate: system conditions (lock, idle, power) checked on
    ///   every tick and when a capture returns (#28).
    /// - Parameter scheduler: runs the ticks and capture timeouts. They hop
    ///   to the main actor; a main-queue scheduler (or `FakeTime` driven from
    ///   the main actor) runs them without a hop.
    /// - Parameter captureTimeout: how long a capture may take before it is
    ///   abandoned.
    /// - Parameter alsoExcluding: more bundle IDs whose windows every capture
    ///   leaves out, read at each capture: browsers whose site reading is off
    ///   (#72), so they are not captured behind another window either.
    public init(
        capturer: any ScreenCapturer,
        captureState: CaptureStateStore,
        filter: PrivacyFilter,
        gate: CaptureGate,
        scheduler: any Scheduler,
        interval: Duration = defaultInterval,
        captureTimeout: Duration = defaultCaptureTimeout,
        alsoExcluding: @escaping @MainActor () -> Set<String> = { [] }
    ) {
        self.alsoExcluding = alsoExcluding
        self.capturer = capturer
        self.captureState = captureState
        self.filter = filter
        self.gate = gate
        self.scheduler = scheduler
        self.interval = interval
        self.captureTimeout = captureTimeout
        let initial = capturer.permission()
        permission = initial
        wasGranted = initial == .granted
    }

    /// Screen Recording for the status UI: ``ScreenRecordingAccess/lost``
    /// when ``permission`` was granted earlier since launch and is not now.
    public var access: ScreenRecordingAccess {
        if permission == .granted { return .granted }
        return wasGranted ? .lost : .notGranted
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
        // A capture still running from before the last stop: time it out again.
        if inFlight != nil { scheduleTimeout(capture: captureID) }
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
        timeoutWork?.cancel()
        timeoutWork = nil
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
        update(permission: capturer.permission())
    }

    private func update(permission state: ScreenCapturePermission) {
        if state == .granted, !wasGranted { wasGranted = true }
        if state != permission { permission = state }
    }

    /// Captures that timed out and have not returned yet.
    public var abandonedCaptureCount: Int { abandoned.count }

    /// Waits for the capture in progress, if any, to finish and report. A
    /// hung capture is waited for past its timeout: tests only.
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
            Self.onMainActor { self?.tick(timer: id) }
        }
    }

    /// Runs `body` on the main actor: at once if already on the main thread,
    /// else after a hop.
    nonisolated private static func onMainActor(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            Task { @MainActor in body() }
        }
    }

    /// The latest sample if it may be captured now, else why not.
    private func capturable() -> Capturability {
        guard let latest, let sample = filter.filter(latest) else { return .skip(.noTrackedActivity) }
        if KnownBrowser.isBrowser(sample.app), sample.url == nil {
            switch sample.browserURL {
            case .unreadable(.automationDenied)?, .unreadable(.automationNotDetermined)?:
                return .skip(.browserAutomationOff)
            case .unreadable(.notOptedIn)?:
                return .skip(.browserURLsOff)
            default:
                return .skip(.uncheckedSite)
            }
        }
        return .capture(sample)
    }

    private enum Capturability {
        case capture(ActivitySample)
        case skip(ScreenCaptureSkipReason)
    }

    private func tick(timer id: Int) {
        guard id == timerID, isActive, !captureState.isPaused, let sink else { return }
        guard inFlight == nil else { return sink(.skipped(.busy)) }
        guard abandoned.count < Self.maxAbandonedCaptures else { return sink(.skipped(.timedOut)) }
        if let reason = gate.blockingReason() { return sink(.skipped(reason)) }
        let sample: ActivitySample
        switch capturable() {
        case let .capture(value): sample = value
        case let .skip(reason): return sink(.skipped(reason))
        }
        refreshPermission()
        guard permission == .granted else { return sink(.skipped(.permissionNotGranted)) }
        let started = generation
        let exclusion = currentExclusion()
        let capturer = capturer
        captureID += 1
        let capture = captureID
        inFlight = Task { [weak self] in
            let result: Result<CapturedFrame, ScreenCaptureError>
            do throws(ScreenCaptureError) {
                result = .success(try await capturer.capture(excluding: exclusion))
            } catch {
                result = .failure(error)
            }
            self?.finish(result, capture: capture, started: started, sample: sample, exclusion: exclusion)
        }
        scheduleTimeout(capture: capture)
    }

    /// The blocklist's apps, the always-excluded apps and ``alsoExcluding``.
    private func currentExclusion() -> CaptureExclusion {
        CaptureExclusion(
            blocklist: filter.rules.blocklist,
            alwaysExcludedBundleIDs: CaptureExclusion.defaultAlwaysExcluded.union(alsoExcluding())
        )
    }

    private func scheduleTimeout(capture: Int) {
        timeoutWork?.cancel()
        timeoutWork = scheduler.schedule(after: captureTimeout, repeating: nil) { [weak self] in
            Self.onMainActor { self?.timedOut(capture: capture) }
        }
    }

    /// Abandons the capture if it is still the one in flight.
    private func timedOut(capture: Int) {
        guard capture == captureID, let task = inFlight else { return }
        task.cancel()
        inFlight = nil
        timeoutWork = nil
        abandoned.insert(capture)
        guard isActive, let sink else { return }
        sink(.skipped(.timedOut))
    }

    private func finish(
        _ result: Result<CapturedFrame, ScreenCaptureError>, capture: Int, started: Int, sample: ActivitySample,
        exclusion: CaptureExclusion
    ) {
        // A capture that timed out: already reported, its frame is dropped.
        if abandoned.remove(capture) != nil { return }
        inFlight = nil
        timeoutWork?.cancel()
        timeoutWork = nil
        guard isActive, let sink else { return }
        switch result {
        case let .success(frame):
            // The screen locked, the user went idle or power dropped meanwhile.
            if let reason = gate.blockingReason() { return sink(.skipped(reason)) }
            // Discard if anything changed meanwhile, including the apps the
            // capture left out (the blocklist, browsers turned off).
            guard started == generation, !captureState.isPaused, case .capture = capturable(),
                  exclusion == currentExclusion() else {
                return sink(.skipped(.superseded))
            }
            sink(.captured(frame, during: sample))
        case .failure(.permissionDenied):
            update(permission: .notGranted)
            sink(.skipped(.permissionNotGranted))
        case .failure:
            sink(.skipped(.failed))
        }
    }
}
