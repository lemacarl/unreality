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
/// Raise it when the camera check is wired in (#31, #32: version 1 says the
/// camera is not used) and when AI summaries can be switched on (#39),
/// unless that switch repeats the disclosure itself. Version 2: browser
/// sites are read only for browsers turned on in Settings > Privacy (#72).
public enum OnboardingContent {
    public static let version = 2

    public static let pages: [OnboardingPage] = [welcome, activity, screenshots, camera, aiSummaries, controls]

    private static let app = AppIdentity.displayName

    static let welcome = OnboardingPage(
        id: .welcome,
        title: "Welcome to \(app)",
        summary: "\(app) keeps a private record of how you spend time on this Mac, so it can show and summarise "
            + "your day. These pages explain what it records, how long it keeps it and what can leave your Mac.",
        points: [
            "Everything is stored on this Mac, in files only your user account can open (other apps you run "
                + "can read them too, and Time Machine may back them up).",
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
            "Browser sites are off by default. For each browser you turn on in Settings > Privacy (Safari "
                + "and Chrome-family browsers), the address of the page is recorded without the part after ? or # "
                + "and without sign-in details written into it; the rest of the address is kept. Chrome's "
                + "incognito windows are not read; Safari's private windows cannot be told apart from normal ones, "
                + "so once Safari is on their addresses and titles are recorded too.",
            "For a browser that is off, only its name and time are recorded: no title or site, and its windows "
                + "are left out of every screenshot like an excluded app's.",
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
            "Windows of excluded apps and of browsers that are off are left out of every image. Other tabs and "
                + "windows of a browser that is on, and notifications, open and save panels and share sheets from "
                + "excluded apps and browsers that are off, can still appear in screenshots and screen text.",
            "No screenshot while a browser is in front unless its sites are turned on. If you turn Safari on, "
                + "its private windows are captured like any other window. With Chrome on, an incognito window is not "
                + "captured while it is in front, but can appear when it is visible behind another window.",
            "Text on screen is read on this Mac. Card numbers, one-time codes and password-like values are "
                + "removed where recognised, then the text is stored.",
            "A small thumbnail and the text are kept for 30 days by default. The full-size screenshot is kept "
                + "for 24 hours by default, then deleted at the next clean-up (every 15 minutes while \(app) "
                + "runs, otherwise at its next launch)."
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
            "Apps and sites you exclude are left out, except text they show elsewhere on screen, such as "
                + "notifications or other browser tabs.",
            "Switching summaries on is not available in this version yet."
        ],
        signals: [.aiSummaries]
    )

    static let controls = OnboardingPage(
        id: .controls,
        title: "You are in control",
        summary: "The menu-bar icon shows when \(app) is paused or stopped; its menu says exactly what is "
            + "being recorded.",
        points: [
            "Pause and resume from the menu-bar icon or with the keyboard shortcut shown there.",
            "Password managers, messaging and mail apps, webmail, and some well-known banking and payment sites "
                + "are excluded by default. Add your own bank and anything else in Settings > Exclusions.",
            "Change how long things are kept, or delete everything, in Settings > Privacy.",
            "macOS asks you before \(app) can read window titles, the screen, a browser or the camera. "
                + "You can turn each permission off again in System Settings."
        ],
        signals: []
    )
}
