import Foundation

/// Why capture is not fully recording although the user has not paused it
/// (#162). Names no app, window or site.
public enum CaptureBlockReason: String, Sendable, Equatable, CaseIterable {
    /// The database could not be opened, so nothing is recorded.
    case unavailable
    /// Capture is starting, or stopped (for example during delete-all).
    case notStarted
    /// An excluded app or site, or no app, is in front: nothing is recorded
    /// for it.
    case excluded
    /// Screen Recording is not granted: no screenshots.
    case screenRecordingOff
    /// The screen is locked or asleep, or this session is not on screen:
    /// no screenshots.
    case screenLocked
    /// No keyboard, mouse or trackpad input for the idle threshold: no
    /// screenshots; the time is recorded as idle.
    case idle
    /// Low Power Mode is on, or the battery is low: no screenshots.
    case lowPower
    /// A browser is in front whose site could not be checked (private
    /// window, no Accessibility or Automation, unsupported browser): no
    /// screenshots; its app time is still recorded.
    case siteUnchecked
    /// A browser is in front whose URL reading the user has not turned on
    /// (#72): no screenshots, and no title or URL; its app time is still
    /// recorded.
    case browserURLsOff
    /// The last screenshot failed or timed out.
    case screenshotsFailing

    /// The user has to do something (grant a permission, fix the
    /// database); the other reasons clear by themselves.
    public var needsAction: Bool {
        self == .unavailable || self == .screenRecordingOff
    }

    /// Only screenshots stop; activity (app time, and titles and URLs where
    /// allowed) is still recorded. `false` when nothing is recorded.
    public var recordsActivity: Bool {
        switch self {
        case .unavailable, .notStarted, .excluded: false
        case .screenRecordingOff, .screenLocked, .idle, .lowPower, .siteUnchecked, .browserURLsOff,
             .screenshotsFailing: true
        }
    }

    /// The block a screenshot skip shows, or `nil` for a skip that does not
    /// mean capture is held back (a busy or superseded capture). A Screen
    /// Recording skip is left to the live permission.
    init?(_ skip: ScreenCaptureSkipReason) {
        switch skip {
        case .noTrackedActivity: self = .excluded
        case .screenLocked: self = .screenLocked
        case .idle: self = .idle
        case .lowPower: self = .lowPower
        case .uncheckedSite, .browserAutomationOff: self = .siteUnchecked
        case .browserURLsOff: self = .browserURLsOff
        case .failed, .timedOut: self = .screenshotsFailing
        case .permissionNotGranted, .busy, .superseded: return nil
        }
    }
}

/// What the menu-bar indicator shows (#162): capture is running, paused by
/// the user, or blocked (fully, or screenshots only; see
/// ``CaptureBlockReason/recordsActivity``). Memory only; derived from live
/// state on every read.
public enum CaptureIndicator: Sendable, Equatable {
    case running
    case paused
    case blocked(CaptureBlockReason)

    /// - Parameters:
    ///   - state: the user's choice (`CaptureStateStore.state`); paused wins.
    ///   - isAvailable: capture exists (the database could be opened).
    ///   - isRunning: `CaptureRuntime.isRunning`.
    ///   - screenRecording: `ScreenCaptureController.permission`.
    ///   - lastSkipReason: `CaptureRuntime.lastSkipReason`, the last tick's
    ///     skip (`nil` once a frame was captured).
    public init(
        state: CaptureState, isAvailable: Bool, isRunning: Bool,
        screenRecording: ScreenCapturePermission, lastSkipReason: ScreenCaptureSkipReason?
    ) {
        if state == .paused {
            self = .paused
        } else if !isAvailable {
            self = .blocked(.unavailable)
        } else if !isRunning {
            self = .blocked(.notStarted)
        } else if screenRecording == .notGranted {
            self = .blocked(.screenRecordingOff)
        } else if let skip = lastSkipReason, let reason = CaptureBlockReason(skip) {
            self = .blocked(reason)
        } else {
            self = .running
        }
    }
}
