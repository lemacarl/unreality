import Foundation

/// Why capture is not recording although the user has not paused it (#162).
/// Names no app, window or site.
public enum CaptureBlockReason: String, Sendable, Equatable, CaseIterable {
    /// The database could not be opened, so capture never runs.
    case unavailable
    /// Capture is starting, or stopped (for example during delete-all).
    case notStarted
    /// Screen Recording is not granted: no screenshots (activity is still
    /// recorded).
    case screenRecordingOff
    /// The screen is locked or asleep, or this session is not on screen.
    case screenLocked
    /// No keyboard, mouse or trackpad input for the idle threshold.
    case idle
    /// Low Power Mode is on, or the battery is low.
    case lowPower
    /// Nothing tracked is in front: an excluded app or site, a browser
    /// site that could not be checked, or no app.
    case nothingTracked

    /// The user has to do something (grant a permission, fix the
    /// database); the other reasons clear by themselves.
    public var needsAction: Bool {
        self == .unavailable || self == .screenRecordingOff
    }

    /// The block a screenshot skip shows, or `nil` for a skip that does not
    /// mean capture is held back (a busy, failed, timed-out or superseded
    /// capture). A Screen Recording skip is left to the live permission.
    init?(_ skip: ScreenCaptureSkipReason) {
        switch skip {
        case .screenLocked: self = .screenLocked
        case .idle: self = .idle
        case .lowPower: self = .lowPower
        case .noTrackedActivity, .uncheckedSite, .browserAutomationOff: self = .nothingTracked
        case .permissionNotGranted, .busy, .superseded, .failed, .timedOut: return nil
        }
    }
}

/// What the menu-bar indicator shows (#162): capture is running, paused by
/// the user, or blocked. Memory only; derived from live state on every read.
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
