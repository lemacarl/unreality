import Foundation
import Observation

/// Seam for the privacy filter (#20). The coordinator asks it before any
/// window title is read and runs every sample through it before the sample
/// leaves the coordinator.
@MainActor
public protocol ActivitySampleFilter: AnyObject {
    /// Whether the focused window title of `app` may be read at all. Asked
    /// before the title is read, so excluded apps' titles are never read.
    func allowsWindowTitle(for app: FrontmostApp) -> Bool
    /// The sample to pass on (possibly redacted), or `nil` to drop it.
    func filter(_ sample: ActivitySample) -> ActivitySample?
}

/// Connects an `ActivitySource` to the rest of the app and enforces the
/// rules every sample must obey before anyone sees it:
///
/// - Paused means nothing is read or emitted: the source is stopped while
///   `CaptureStateStore` is paused and restarted (with a fresh snapshot) on
///   resume; a sample that still arrives while paused is dropped.
/// - Window titles need Accessibility permission. The trust state is
///   re-checked on every sample (event driven, no polling) and published as
///   `accessibilityTrust`; without it, samples are app-only (title `nil`).
///   ``refreshAccessibilityTrust()`` (on every capture tick and app
///   activation) restarts the source whenever trust changed since it last
///   started, so after a loss a fresh, app-only snapshot follows and screen
///   capture sees that a browser's site can no longer be checked and stops
///   (fail closed, #108). As a backstop for a source that ignores the
///   policy, a known browser's title change without trust is passed on
///   app-only; other title changes without trust are dropped. The
///   coordinator never prompts.
/// - Titles are never read for a process without a bundle ID (no filter
///   could match it) or for Unreality's own processes: its own process ID,
///   or any bundle ID that ``AppIdentity/isOwnBundle(_:)`` matches (future
///   helpers, #67). Wherever a title is withheld, so is the browser URL
///   reading (#19).
/// - The filter decides which titles may be read and which samples pass
///   (for browsers: the site check and URL redaction, #19).
///   It is a required parameter with deliberately no pass-through default,
///   so nothing can wire the coordinator unfiltered.
/// - Where tracked activity stops (a sample the filter dropped, a pause, or
///   `stop`), `startSignals(_:)` delivers an anonymous `ActivityBoundary`
///   carrying only a timestamp, so span aggregation (#21) ends the previous
///   span there instead of attributing the time to it.
@MainActor
@Observable
public final class ActivityCoordinator {
    /// Latest known Accessibility trust state; updated on `start`, on every
    /// sample and on `refreshAccessibilityTrust()`.
    public private(set) var accessibilityTrust: AccessibilityTrustState
    /// True between `start` and `stop` (also while paused).
    public private(set) var isActive = false

    @ObservationIgnored private let source: any ActivitySource
    @ObservationIgnored private let captureState: CaptureStateStore
    @ObservationIgnored private let trust: any AccessibilityTrust
    @ObservationIgnored private let filter: any ActivitySampleFilter
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private var sink: (@MainActor (ActivitySignal) -> Void)?
    @ObservationIgnored private var subscription: CaptureStateSubscription?
    /// Whether trust was granted when the source last started. A restart is
    /// decided against this, not the published state, which the source's own
    /// title-policy checks update in between (#108).
    @ObservationIgnored private var sourceStartedTrusted = false
    /// Whether trust was seen different from ``sourceStartedTrusted`` since the
    /// source last started, in either direction and even if it changed back:
    /// a revoke and re-grant (or grant and revoke) between two re-checks still
    /// restarts the source, whose title tracking may have changed (#108).
    @ObservationIgnored private var trustChangedSinceSourceStart = false

    private static let ownProcessID = ProcessInfo.processInfo.processIdentifier

    public init(
        source: any ActivitySource,
        captureState: CaptureStateStore,
        trust: any AccessibilityTrust,
        filter: any ActivitySampleFilter,
        clock: any WallClock
    ) {
        self.source = source
        self.captureState = captureState
        self.trust = trust
        self.filter = filter
        self.clock = clock
        accessibilityTrust = trust.currentState()
    }

    /// Starts delivering filtered samples to `sink` (on the main actor),
    /// without boundaries. Calling it again replaces the sink (and, while
    /// running, restarts the source with a fresh snapshot).
    public func start(_ sink: @escaping @MainActor (ActivitySample) -> Void) {
        startSignals { signal in
            if case let .sample(sample) = signal { sink(sample) }
        }
    }

    /// Like `start(_:)`, also delivering an anonymous `ActivityBoundary`
    /// where tracked activity stops: at the timestamp of a sample the filter
    /// dropped (for example an excluded app became frontmost), and at the
    /// clock's time when capture is paused or `stop()` is called. Feed it to
    /// `ActivityPipeline.receive(_:)`. Calling it again while running first
    /// gives the previous sink a final boundary, as `stop()` would, so it
    /// keeps nothing open; the new sink then gets a fresh snapshot.
    public func startSignals(_ sink: @escaping @MainActor (ActivitySignal) -> Void) {
        if isActive, !captureState.isPaused, let previous = self.sink {
            previous(.boundary(ActivityBoundary(timestamp: clock.now())))
        }
        self.sink = sink
        updateTrust()
        if !isActive {
            isActive = true
            subscription = captureState.onChange { [weak self] state in self?.captureStateChanged(to: state) }
        }
        if !captureState.isPaused { startSource() }
    }

    /// Stops the source; nothing is delivered afterwards.
    public func stop() {
        guard isActive else { return }
        let lastSink = sink
        isActive = false
        subscription?.cancel()
        subscription = nil
        sink = nil
        source.stop()
        // Paused already delivered its boundary.
        if !captureState.isPaused { lastSink?(.boundary(ActivityBoundary(timestamp: clock.now()))) }
    }

    /// Re-reads the trust state, for example when the app becomes active
    /// after the user changed it in System Settings, or on every screen
    /// capture tick. Never prompts. If trust changed since the source last
    /// started (in either direction, even if it changed back) while active
    /// and running, the source is restarted (with a fresh snapshot):
    /// on a grant, titles of the app already frontmost start now rather than
    /// at the next app switch; on a loss, the snapshot is app-only, so a
    /// browser in front stops being screenshotted at once (#108).
    public func refreshAccessibilityTrust() {
        updateTrust()
        if trustChangedSinceSourceStart, isActive, !captureState.isPaused {
            startSource()
        }
    }

    /// Restarts the source for a fresh snapshot while active and running,
    /// for example after the user granted a browser Automation (#142), so
    /// the browser already in front is read again now rather than at its
    /// next title change or app switch. Never prompts.
    public func takeFreshSnapshot() {
        if isActive, !captureState.isPaused { startSource() }
    }

    /// Updates the published state only; safe to call from source callbacks.
    private func updateTrust() {
        let state = trust.currentState()
        if (state == .trusted) != sourceStartedTrusted { trustChangedSinceSourceStart = true }
        if state != accessibilityTrust { accessibilityTrust = state }
    }

    private func captureStateChanged(to state: CaptureState) {
        guard isActive else { return }
        switch state {
        case .paused:
            source.stop()
            sink?(.boundary(ActivityBoundary(timestamp: clock.now())))
        case .running: startSource()
        }
    }

    private func startSource() {
        updateTrust()
        sourceStartedTrusted = accessibilityTrust == .trusted
        trustChangedSinceSourceStart = false
        source.start(
            windowTitlePolicy: { [weak self] app in self?.mayReadTitle(of: app) ?? false },
            handler: { [weak self] sample in self?.receive(sample) }
        )
    }

    private func mayReadTitle(of app: FrontmostApp) -> Bool {
        updateTrust()
        guard accessibilityTrust == .trusted, app.bundleID != nil, app.processID != Self.ownProcessID,
              !AppIdentity.isOwnBundle(app.bundleID)
        else {
            return false
        }
        return filter.allowsWindowTitle(for: app)
    }

    private func receive(_ sample: ActivitySample) {
        guard isActive, !captureState.isPaused, let sink else { return }
        var sample = sample
        // Defence in depth: do not rely on the source honouring the policy.
        if !mayReadTitle(of: sample.app) {
            // A browser's title change without trust may be a navigation to an
            // excluded site: pass it on app-only so capture stops (fail closed).
            if sample.trigger == .titleChanged,
               accessibilityTrust == .trusted || !KnownBrowser.isBrowser(sample.app) { return }
            sample.windowTitle = nil
            sample.browserURL = nil
        }
        guard let filtered = filter.filter(sample) else {
            // Anonymous: only the time, never what was dropped.
            sink(.boundary(ActivityBoundary(timestamp: sample.timestamp)))
            return
        }
        sink(.sample(filtered))
    }
}
