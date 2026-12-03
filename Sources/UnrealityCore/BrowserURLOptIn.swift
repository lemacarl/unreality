import Observation

extension AppSettings {
    /// Whether Unreality may read the active tab's URL (and so keep window
    /// titles) in `browser` (#72). Off by default for every browser: nothing
    /// is asked of a browser until the user turns it on in Settings.
    public static func browserURLsEnabled(_ browser: KnownBrowser) -> SettingKey<Bool> {
        SettingKey(namespace + "browserURLs_" + browser.id, default: false)
    }

    /// Names of the per-browser URL settings, one per ``KnownBrowser/urlReadable`` browser.
    public static var browserURLSettingNames: Set<String> {
        Set(KnownBrowser.urlReadable.map { browserURLsEnabled($0).name })
    }
}

/// `BrowserURLProvider` that asks the wrapped provider only for browsers the
/// user turned URL reading on for (#72). Any other known browser reads as
/// `.unreadable(.notOptedIn)` without an Apple Event, so its title is
/// dropped like any unreadable browser's. The setting is read on every call,
/// so a change applies from the next read.
@MainActor
public final class OptInBrowserURLProvider: BrowserURLProvider {
    private let wrapped: any BrowserURLProvider
    private let settings: any SettingsStore

    public init(wrapping wrapped: any BrowserURLProvider, settings: any SettingsStore) {
        self.wrapped = wrapped
        self.settings = settings
    }

    /// Whether `app` is a URL-readable browser the user opted in.
    public func isOptedIn(_ app: FrontmostApp) -> Bool {
        guard let browser = KnownBrowser.matching(bundleID: app.bundleID), browser.readsURLs else { return false }
        return settings.value(for: AppSettings.browserURLsEnabled(browser))
    }

    public func activeTabURL(of app: FrontmostApp, focusedWindowTitle: String?) -> BrowserURLReading {
        if let browser = KnownBrowser.matching(bundleID: app.bundleID), browser.readsURLs, !isOptedIn(app) {
            return .unreadable(.notOptedIn)
        }
        return wrapped.activeTabURL(of: app, focusedWindowTitle: focusedWindowTitle)
    }

    public func resetCachedState() {
        wrapped.resetCachedState()
    }

    public func automationPermission(for app: FrontmostApp) -> BrowserAutomationPermission {
        wrapped.automationPermission(for: app)
    }

    /// Asks only for opted-in browsers: the prompt is pointless (and a
    /// surprise) for a browser Unreality will not read.
    public func requestAutomationPermission(for app: FrontmostApp) async -> BrowserAutomationPermission {
        guard isOptedIn(app) else { return wrapped.automationPermission(for: app) }
        return await wrapped.requestAutomationPermission(for: app)
    }
}

/// Settings model for the per-browser URL opt-in (#72). Safari cannot be
/// turned on until the user has seen that its private windows cannot be
/// told apart from normal ones (``privateWindowLimit(for:)``).
@MainActor
@Observable
public final class BrowserURLOptInModel {
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private var changeHandlers: [@MainActor () -> Void] = []

    public init(settings: SettingsModel) {
        self.settings = settings
    }

    /// Browsers listed in Settings, in ``KnownBrowser/all`` order.
    public var browsers: [KnownBrowser] { KnownBrowser.urlReadable }

    public func isEnabled(_ browser: KnownBrowser) -> Bool {
        settings[AppSettings.browserURLsEnabled(browser)]
    }

    /// What the user must accept before turning `browser` on, or `nil`.
    /// Safari reports no private-window state to scripting; Chrome-family
    /// browsers report incognito windows, which are never read.
    public static func privateWindowLimit(for browser: KnownBrowser) -> String? {
        guard browser.scripting == .safari else { return nil }
        return "Safari does not tell other apps whether a window is private, so addresses and titles in "
            + "Safari's private windows are read and kept like any other (excluded sites are still dropped)."
    }

    /// Turns URL reading for `browser` on or off. Turning on a browser with a
    /// ``privateWindowLimit(for:)`` needs `acceptedLimit`; without it nothing
    /// changes and this returns false. Unsupported browsers stay off.
    @discardableResult
    public func setEnabled(_ enabled: Bool, for browser: KnownBrowser, acceptedLimit: Bool = false) -> Bool {
        guard browser.readsURLs else { return false }
        if enabled, Self.privateWindowLimit(for: browser) != nil, !acceptedLimit { return false }
        guard isEnabled(browser) != enabled else { return true }
        settings[AppSettings.browserURLsEnabled(browser)] = enabled
        changeHandlers.forEach { $0() }
        return true
    }

    /// Calls `handler` after every change, so capture can read the browser
    /// in front again (an opt-out takes effect at once, not at the next switch).
    public func onChange(_ handler: @escaping @MainActor () -> Void) {
        changeHandlers.append(handler)
    }
}
