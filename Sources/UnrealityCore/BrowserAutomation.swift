import Foundation
import Observation

/// Lists the apps that are running now. Seam over `NSWorkspace`, so
/// ``BrowserAutomationModel`` is testable without real browsers.
@MainActor
public protocol RunningAppsSource: AnyObject {
    /// The running apps, in any order. Names and bundle IDs only; nothing
    /// is read from their windows.
    func runningApps() -> [FrontmostApp]
}

/// Test double for `RunningAppsSource`.
@MainActor
public final class FakeRunningAppsSource: RunningAppsSource {
    public var apps: [FrontmostApp]

    public init(apps: [FrontmostApp] = []) {
        self.apps = apps
    }

    public func runningApps() -> [FrontmostApp] { apps }
}

/// One running browser whose site can be read, and its Automation state.
public struct BrowserAutomationEntry: Sendable, Equatable, Identifiable {
    /// The process asked for the state (and prompted for, on request).
    public let app: FrontmostApp
    /// The app's own name, or the known browser's name.
    public let name: String
    public let permission: BrowserAutomationPermission

    public init(app: FrontmostApp, name: String, permission: BrowserAutomationPermission) {
        self.app = app
        self.name = name
        self.permission = permission
    }

    /// Automation is granted per bundle ID, so one entry per bundle ID.
    public var id: String { app.bundleID ?? "" }
}

/// Automation (Apple Events) permission for the browsers whose sites
/// Unreality can read (#142): without it a browser's URL is unreadable, so
/// its site cannot be checked and it is never captured (fail closed).
///
/// Lists the running browsers with a supported scripting dictionary (Safari
/// and the Chrome family; Firefox and web apps cannot be read, so they are
/// left out) that the user has not excluded (no Automation is asked for a
/// browser that is never read) and their state, read without prompting. The system prompt
/// appears only from ``request(_:)``, which the app calls only from a
/// button the user pressed, and only for a browser whose state is
/// `.notDetermined`: macOS never asks again after an answer, so a denial is
/// changed in System Settings. Memory-only; nothing here is stored.
@MainActor
@Observable
public final class BrowserAutomationModel {
    /// Running readable browsers, by name; refreshed by ``refresh()``.
    public private(set) var browsers: [BrowserAutomationEntry] = []
    /// The bundle ID whose prompt is showing, if any. One prompt at a time.
    public private(set) var requestingBundleID: String?

    @ObservationIgnored private let provider: any BrowserURLProvider
    @ObservationIgnored private let apps: any RunningAppsSource
    @ObservationIgnored private let isTracked: (FrontmostApp) -> Bool

    /// - Parameter isTracked: whether the app may be read at all; in the app
    ///   `PrivacyFilter.allowsWindowTitle(for:)`, so excluded browsers are
    ///   neither listed nor prompted for.
    public init(
        provider: any BrowserURLProvider, apps: any RunningAppsSource,
        isTracked: @escaping (FrontmostApp) -> Bool = { _ in true }
    ) {
        self.provider = provider
        self.apps = apps
        self.isTracked = isTracked
    }

    /// Browsers that need the user: not decided yet, or denied.
    public var browsersNeedingAccess: [BrowserAutomationEntry] {
        browsers.filter { $0.permission == .notDetermined || $0.permission == .denied }
    }

    /// Re-reads the running browsers and their states. Never prompts.
    public func refresh() {
        var seen = Set<String>()
        var entries: [BrowserAutomationEntry] = []
        for app in apps.runningApps().sorted(by: { $0.processID < $1.processID }) {
            guard let bundleID = app.bundleID?.lowercased(), let browser = Self.readableBrowser(app), isTracked(app),
                  seen.insert(bundleID).inserted else { continue }
            let name = app.name.flatMap { $0.isEmpty ? nil : $0 } ?? browser.name
            entries.append(BrowserAutomationEntry(
                app: app, name: name, permission: provider.automationPermission(for: app)
            ))
        }
        browsers = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Shows the system Automation prompt for `entry`'s browser, for an
    /// explicit user action only. The process is looked up again by bundle
    /// ID (the listed process may have quit and its ID been reused). Does
    /// nothing unless that browser is still running, readable and tracked,
    /// its state, re-read without prompting, is `.notDetermined`, and no
    /// other prompt is showing. Refreshes the list afterwards.
    /// - Returns: the browser's state after the request, or `nil` if no
    ///   prompt was shown.
    @discardableResult
    public func request(_ entry: BrowserAutomationEntry) async -> BrowserAutomationPermission? {
        guard requestingBundleID == nil else { return nil }
        let bundleID = entry.app.bundleID?.lowercased()
        let current = apps.runningApps()
            .filter { $0.bundleID?.lowercased() == bundleID && Self.readableBrowser($0) != nil && isTracked($0) }
            .min { $0.processID < $1.processID }
        guard let app = current, provider.automationPermission(for: app) == .notDetermined else {
            refresh()
            return nil
        }
        requestingBundleID = entry.id
        defer { requestingBundleID = nil }
        let answer = await provider.requestAutomationPermission(for: app)
        refresh()
        return answer
    }

    /// The known browser for `app` if its URL can be read, else `nil`.
    static func readableBrowser(_ app: FrontmostApp) -> KnownBrowser? {
        guard let browser = KnownBrowser.matching(bundleID: app.bundleID),
              browser.scripting != .unsupported else { return nil }
        return browser
    }
}
