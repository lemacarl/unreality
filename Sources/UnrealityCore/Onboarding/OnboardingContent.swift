import Foundation

/// A kind of data Unreality records or can send. First-run onboarding (#40)
/// explains each one before capture starts; `OnboardingTests` fails if a
/// case is added without a page covering it.
public enum OnboardingSignal: String, CaseIterable, Sendable {
    case appsAndWindowTitles
    case browserURLs
    case idleTime
    case screenshots
    case screenText
    case cameraPresence
    case aiSummaries
}

/// Identifies a page of the onboarding flow.
public enum OnboardingPageID: String, CaseIterable, Sendable {
    case welcome
    case activity
    case screenshots
    case camera
    case aiSummaries
    case controls
}

/// One page of the onboarding flow: plain text the app shows as it is.
public struct OnboardingPage: Sendable, Equatable, Identifiable {
    public let id: OnboardingPageID
    public let title: String
    public let summary: String
    public let points: [String]
    /// The signals this page explains; empty for the welcome and controls
    /// pages.
    public let signals: [OnboardingSignal]

    public init(id: OnboardingPageID, title: String, summary: String, points: [String], signals: [OnboardingSignal]) {
        self.id = id
        self.title = title
        self.summary = summary
        self.points = points
        self.signals = signals
    }
}

/// The onboarding text (#40). It states shipped behaviour and defaults; keep
/// it in step with docs/PRIVACY.md. Raise ``version`` only when a change
/// should be shown again to people who finished an earlier version (a new
/// signal, or data leaving the Mac in a new way), not for wording fixes.
public enum OnboardingContent {
    public static let version = 1

    public static let pages: [OnboardingPage] = [welcome, activity, screenshots, camera, aiSummaries, controls]

    private static let app = AppIdentity.displayName

    static let welcome = OnboardingPage(
        id: .welcome,
        title: "Welcome to \(app)",
        summary: "\(app) keeps a private record of how you spend time on this Mac, so it can show and summarise "
            + "your day. These pages explain what it records, how long it keeps it and what can leave your Mac.",
        points: [
            "Everything is stored on this Mac, in a database only your user account can open.",
            "Nothing is sent anywhere unless you switch on AI summaries.",
            "Capture starts only when you finish this overview."
        ],
        signals: []
    )

    static let activity = OnboardingPage(
        id: .activity,
        title: "Apps, windows and websites",
        summary: "\(app) records which app is in front and for how long.",
        points: [
            "The window title of the app in front, once you allow Accessibility.",
            "The address of the page in Safari and Chrome-family browsers you allow, without the part after "
                + "? or # and without any password in it. Chrome's incognito windows are not read; Safari's "
                + "private windows cannot be told apart from normal ones, so their addresses are read too.",
            "Idle time: when there is no keyboard, mouse or trackpad input for 5 minutes (change it in Settings).",
            "Kept for 30 days by default (Settings > Privacy)."
        ],
        signals: [.appsAndWindowTitles, .browserURLs, .idleTime]
    )

    static let screenshots = OnboardingPage(
        id: .screenshots,
        title: "Screenshots and screen text",
        summary: "Once you allow Screen Recording, \(app) takes a screenshot about every 30 seconds.",
        points: [
            "No screenshot while an excluded app or site is in front, the screen is locked, you are idle, "
                + "or in Low Power Mode or on low battery. One that shows nothing new is not kept.",
            "Windows of excluded apps are left out of every image.",
            "Text on screen is read on this Mac. Card numbers, one-time codes and password-like values are "
                + "removed where recognised, then the text is stored.",
            "A small thumbnail and the text are kept for 30 days by default. The full-size screenshot is "
                + "deleted within 24 hours (at the next launch if \(app) was not running)."
        ],
        signals: [.screenshots, .screenText]
    )

    static let camera = OnboardingPage(
        id: .camera,
        title: "Camera presence",
        summary: "\(app) is designed to check now and then whether someone is in front of the camera, "
            + "to tell time at your desk from time away.",
        points: [
            "This version does not use the camera yet.",
            "When it does, camera images are never stored or sent: only the time and a yes or no are kept.",
            "macOS asks you before the camera is used for the first time."
        ],
        signals: [.cameraPresence]
    )

    static let aiSummaries = OnboardingPage(
        id: .aiSummaries,
        title: "AI summaries",
        summary: "Off by default. Nothing leaves your Mac until you switch them on and add your own Claude API key.",
        points: [
            "When on, text from your record (which apps you used, window titles, web addresses and screen text) "
                + "is sent to Anthropic's Claude API to write a summary of each hour.",
            "Screenshots and camera images are never sent.",
            "Apps and sites you exclude are left out.",
            "Switching summaries on is not available in this version yet."
        ],
        signals: [.aiSummaries]
    )

    static let controls = OnboardingPage(
        id: .controls,
        title: "You are in control",
        summary: "The menu-bar icon always shows whether \(app) is recording.",
        points: [
            "Pause and resume from the menu-bar icon or with the keyboard shortcut shown there.",
            "Password managers, messaging and mail apps, and webmail and banking sites are excluded by default. "
                + "Add your own in Settings > Exclusions.",
            "Change how long things are kept, or delete everything, in Settings > Privacy.",
            "macOS asks you before \(app) can read window titles, the screen, a browser or the camera. "
                + "You can turn each permission off again in System Settings."
        ],
        signals: []
    )
}
