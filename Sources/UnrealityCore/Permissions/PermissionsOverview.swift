import Foundation

/// A macOS privacy permission Unreality uses (#41).
public enum AppPermission: String, Sendable, Equatable, CaseIterable, Identifiable {
    case screenRecording
    case accessibility
    case automation
    case camera

    public var id: String { rawValue }

    /// The permission's name. In System Settings > Privacy & Security,
    /// macOS 15 and later call Screen Recording "Screen & System Audio
    /// Recording"; ``settingsURL`` opens the right page either way.
    public var title: String {
        switch self {
        case .screenRecording: "Screen Recording"
        case .accessibility: "Accessibility"
        case .automation: "Automation"
        case .camera: "Camera"
        }
    }

    /// What Unreality uses it for, in one sentence.
    public var purpose: String {
        switch self {
        case .screenRecording:
            "Takes a screenshot of the screen now and then and reads its text on this Mac."
        case .accessibility:
            "Reads the title of the window in front, and lets the site in a browser be checked."
        case .automation:
            "Reads the address of the page in front in the browsers you turn on in Settings > Privacy, to record "
                + "the site and to keep excluded sites out. macOS asks once per browser."
        case .camera:
            "For presence checks: whether someone is in front of the Mac. Camera images are never stored or sent."
        }
    }

    /// The System Settings page where the user turns it on or off. Opening
    /// it asks macOS nothing and shows no prompt.
    public var settingsURL: URL {
        let anchor = switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .accessibility: "Privacy_Accessibility"
        case .automation: "Privacy_Automation"
        case .camera: "Privacy_Camera"
        }
        // A constant, well-formed URL; the fallback is never reached.
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app")
    }
}

/// A permission's state, as shown to the user.
public enum PermissionStatus: String, Sendable, Equatable, CaseIterable {
    /// Granted (for Automation: every running supported browser).
    case granted
    /// Not granted and, as far as macOS tells, never answered.
    case off
    /// The user said no; only System Settings can change it.
    case denied
    /// Granted earlier since launch and off now (Screen Recording, #29).
    case lost
    /// Automation: not every running browser is granted, and they are not
    /// all undecided or all denied (or macOS did not report one's state).
    case partial
    /// Automation: no browser with site reading on (#72) is running, so
    /// there is nothing to ask macOS about.
    case noBrowserRunning
    /// Blocked by a device policy; the user cannot allow it.
    case restricted
    /// This version does not use it, so it is never asked for.
    case notUsed

    /// Short status text.
    public var label: String {
        switch self {
        case .granted: "On"
        case .off: "Off"
        case .denied: "Denied"
        case .lost: "Turned off"
        case .partial: "Off for some browsers"
        case .noBrowserRunning: "No running browser has site reading on"
        case .restricted: "Blocked by a device policy"
        case .notUsed: "Not used in this version (never asked for)"
        }
    }

    /// Whether the feature it enables works fully.
    public var isSatisfied: Bool {
        switch self {
        case .granted, .noBrowserRunning, .notUsed: true
        case .off, .denied, .lost, .partial, .restricted: false
        }
    }
}

/// What the user can do about a permission from the app.
public enum PermissionAction: String, Sendable, Equatable, CaseIterable {
    /// Ask macOS, which may show its prompt. Only from a button the user pressed.
    case request
    /// Ask macOS again after a lost grant (Screen Recording, #29). May show
    /// the macOS prompt, so only from a button the user pressed.
    case checkAgain
    /// Open the permission's page in System Settings (``AppPermission/settingsURL``).
    case openSettings
}

/// One permission in the overview: its state, what works without it, and
/// what the user can do.
public struct PermissionRow: Sendable, Equatable, Identifiable {
    public let permission: AppPermission
    public let status: PermissionStatus
    /// What Unreality does without it, or `nil` when nothing is missing.
    public let effect: String?
    public let actions: [PermissionAction]
    /// Automation only: the running supported browsers and their states.
    public let browsers: [BrowserAutomationEntry]

    public var id: AppPermission { permission }

    public init(
        permission: AppPermission, status: PermissionStatus, effect: String?, actions: [PermissionAction],
        browsers: [BrowserAutomationEntry] = []
    ) {
        self.permission = permission
        self.status = status
        self.effect = effect
        self.actions = actions
        self.browsers = browsers
    }
}

/// Every permission's state for the Permissions settings tab (#41), built
/// from states the app already reads without prompting. Pure: it reads and
/// asks nothing itself, so each state and its degraded mode is testable.
public enum PermissionsOverview {
    /// - Parameters:
    ///   - screenRecording: `ScreenCaptureController.access`.
    ///   - accessibility: `ActivityCoordinator.accessibilityTrust`.
    ///   - browsers: `BrowserAutomationModel.browsers` (running, readable,
    ///     not excluded).
    ///   - camera: the camera permission, or `nil` while the app does not
    ///     use the camera (it is then neither read nor asked for).
    public static func rows(
        screenRecording: ScreenRecordingAccess, accessibility: AccessibilityTrustState,
        browsers: [BrowserAutomationEntry], camera: CameraPermission?
    ) -> [PermissionRow] {
        [
            screenRecordingRow(screenRecording), accessibilityRow(accessibility), automationRow(browsers),
            cameraRow(camera)
        ].map(withSettingsLink)
    }

    /// Every row the user can change in System Settings links there, also
    /// when granted (to review or revoke it); not a permission the app does
    /// not use, nor one a device policy blocks.
    static func withSettingsLink(_ row: PermissionRow) -> PermissionRow {
        guard row.status != .notUsed, row.status != .restricted, !row.actions.contains(.openSettings) else {
            return row
        }
        return PermissionRow(
            permission: row.permission, status: row.status, effect: row.effect,
            actions: row.actions + [.openSettings], browsers: row.browsers
        )
    }

    static func screenRecordingRow(_ access: ScreenRecordingAccess) -> PermissionRow {
        switch access {
        case .granted:
            PermissionRow(permission: .screenRecording, status: .granted, effect: nil, actions: [])
        case .notGranted:
            PermissionRow(
                permission: .screenRecording, status: .off,
                effect: "No screenshots or screen text are recorded. " + screenRecordingContinues,
                actions: [.request, .openSettings]
            )
        case .lost:
            PermissionRow(
                permission: .screenRecording, status: .lost,
                effect: "Screenshots are paused until it is on again (macOS 15 and later ask about once a month). "
                    + screenRecordingContinues,
                actions: [.openSettings, .checkAgain]
            )
        }
    }

    static let screenRecordingContinues = "Apps and idle time are still recorded, and window titles and sites "
        + "where their permissions allow."
    static let accessibilityOffEffect = "Window titles and browser sites are not read, so activity is recorded "
        + "by app name only, and no screenshots are taken while a browser is in front. Other apps' screenshots "
        + "and screen text are still recorded."
    static let automationOffEffect = "Sites in browsers without it are not checked, so no screenshots are taken "
        + "while those browsers are in front. Their time is still recorded, without titles or sites."
    static let cameraOffEffect = "No presence checks are made, so the timeline shows no presence markers."

    static func accessibilityRow(_ trust: AccessibilityTrustState) -> PermissionRow {
        switch trust {
        case .trusted:
            PermissionRow(permission: .accessibility, status: .granted, effect: nil, actions: [])
        case .notTrusted:
            PermissionRow(
                permission: .accessibility, status: .off,
                effect: accessibilityOffEffect,
                actions: [.request, .openSettings]
            )
        }
    }

    static func automationRow(_ entries: [BrowserAutomationEntry]) -> PermissionRow {
        // A browser that quit while the list was read (`notRunning`), or one
        // that cannot be read (`notApplicable`), needs nothing; the popover
        // leaves them out too.
        let browsers = entries.filter { $0.permission != .notRunning && $0.permission != .notApplicable }
        let granted = browsers.filter { $0.permission == .granted }
        let undecided = browsers.filter { $0.permission == .notDetermined }
        let denied = browsers.filter { $0.permission == .denied }
        let status: PermissionStatus
        if browsers.isEmpty {
            status = .noBrowserRunning
        } else if granted.count == browsers.count {
            status = .granted
        } else if undecided.count == browsers.count {
            status = .off
        } else if denied.count == browsers.count {
            status = .denied
        } else {
            // Mixed, or a state macOS did not report (`unknown`).
            status = .partial
        }
        // Per-browser "Allow" buttons come from `browsers`; macOS asks only
        // undecided ones, so a refused one is changed in System Settings.
        var actions: [PermissionAction] = []
        if !undecided.isEmpty { actions.append(.request) }
        if browsers.count > granted.count + undecided.count { actions.append(.openSettings) }
        let effect: String? = status.isSatisfied
            ? nil
            : automationOffEffect
        return PermissionRow(
            permission: .automation, status: status, effect: effect, actions: actions, browsers: browsers
        )
    }

    static func cameraRow(_ camera: CameraPermission?) -> PermissionRow {
        guard let camera else {
            return PermissionRow(permission: .camera, status: .notUsed, effect: nil, actions: [])
        }
        let noChecks = cameraOffEffect
        return switch camera {
        case .granted:
            PermissionRow(permission: .camera, status: .granted, effect: nil, actions: [])
        case .notDetermined:
            PermissionRow(permission: .camera, status: .off, effect: noChecks, actions: [.request])
        case .denied:
            PermissionRow(permission: .camera, status: .denied, effect: noChecks, actions: [.openSettings])
        case .restricted:
            PermissionRow(permission: .camera, status: .restricted, effect: noChecks, actions: [])
        }
    }
}
