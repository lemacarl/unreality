import Testing
import UnrealityCore

@MainActor
@Suite("Browser Automation permission (#142)")
struct BrowserAutomationModelTests {
    private static let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 10)
    private static let chrome = FrontmostApp(bundleID: "com.google.Chrome", name: "Google Chrome", processID: 11)
    private static let chromeHelper = FrontmostApp(bundleID: "com.google.Chrome", name: "Google Chrome", processID: 12)
    private static let firefox = FrontmostApp(bundleID: "org.mozilla.firefox", name: "Firefox", processID: 13)
    private static let webApp = FrontmostApp(bundleID: "com.google.Chrome.app.abc", name: "Mail", processID: 14)
    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 15)
    private static let unnamedArc = FrontmostApp(bundleID: "company.thebrowser.Browser", name: nil, processID: 16)

    private let provider = FakeBrowserURLProvider(permissions: [
        "com.apple.Safari": .notDetermined,
        "com.google.Chrome": .denied,
        "company.thebrowser.Browser": .granted,
        "org.mozilla.firefox": .notDetermined
    ])

    private func model(_ apps: [FrontmostApp]) -> BrowserAutomationModel {
        BrowserAutomationModel(provider: provider, apps: FakeRunningAppsSource(apps: apps))
    }

    @Test("lists running readable browsers once each, by name, without prompting")
    func listsReadableBrowsers() {
        let model = model([Self.finder, Self.chromeHelper, Self.firefox, Self.safari, Self.webApp, Self.chrome,
                           Self.unnamedArc])
        #expect(model.browsers.isEmpty) // nothing is read before refresh
        model.refresh()
        #expect(model.browsers.map(\.name) == ["Arc", "Google Chrome", "Safari"])
        #expect(model.browsers.map(\.permission) == [.granted, .denied, .notDetermined])
        #expect(model.browsers[1].app.processID == 11) // lowest process ID per bundle
        #expect(model.browsersNeedingAccess.map(\.name) == ["Google Chrome", "Safari"])
        #expect(provider.permissionRequests.isEmpty)
        #expect(provider.urlQueries.isEmpty)
        #expect(provider.resetCount == 0)
    }

    @Test("excluded browsers are neither listed nor prompted for")
    func excludedBrowsersLeftOut() async {
        let entry = BrowserAutomationEntry(app: Self.safari, name: "Safari", permission: .notDetermined)
        let model = BrowserAutomationModel(
            provider: provider, apps: FakeRunningAppsSource(apps: [Self.safari, Self.chrome]),
            isTracked: { $0.bundleID != "com.apple.Safari" }
        )
        model.refresh()
        #expect(model.browsers.map(\.name) == ["Google Chrome"])
        await model.request(entry)
        #expect(provider.permissionRequests.isEmpty)
    }

    @Test("a request goes to the browser's current process, found by bundle ID")
    func requestFindsCurrentProcess() async {
        let apps = FakeRunningAppsSource(apps: [Self.safari])
        let model = BrowserAutomationModel(provider: provider, apps: apps)
        model.refresh()
        let relaunched = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 99)
        apps.apps = [FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 10), relaunched]
        await model.request(model.browsers[0]) // process 10 is now Finder
        #expect(provider.permissionRequests == [relaunched])
        apps.apps = []
        provider.permissions["com.apple.Safari"] = .notDetermined
        await model.request(BrowserAutomationEntry(app: relaunched, name: "Safari", permission: .notDetermined))
        #expect(provider.permissionRequests.count == 1) // quit: no prompt
        #expect(model.browsers.isEmpty)
    }

    @Test("a request prompts once for an undecided browser and shows the answer")
    func requestPromptsWhenUndecided() async {
        let model = model([Self.safari])
        model.refresh()
        #expect(await model.request(model.browsers[0]) == .granted)
        #expect(provider.permissionRequests == [Self.safari])
        #expect(model.browsers.map(\.permission) == [.granted])
        #expect(model.browsersNeedingAccess.isEmpty)
        #expect(model.requestingBundleID == nil)

        provider.userAnswer = .denied
        provider.permissions["com.apple.Safari"] = .notDetermined
        model.refresh()
        await model.request(model.browsers[0])
        #expect(model.browsers.map(\.permission) == [.denied])
    }

    @Test("no prompt for a decided browser, a browser that quit, or one whose URL cannot be read")
    func noPromptWhenDecidedOrUnreadable() async {
        let model = model([Self.chrome, Self.safari])
        model.refresh()
        await model.request(model.browsers[0]) // Chrome: denied
        provider.permissions["com.apple.Safari"] = .notRunning
        await model.request(model.browsers[1]) // Safari quit since the list was read
        await model.request(BrowserAutomationEntry(app: Self.firefox, name: "Firefox", permission: .notDetermined))
        #expect(provider.permissionRequests.isEmpty)
        #expect(model.browsers.map(\.permission) == [.denied, .notRunning])
    }

    @Test("a browser that quits leaves the list on the next refresh")
    func quitBrowserLeaves() {
        let apps = FakeRunningAppsSource(apps: [Self.safari, Self.chrome])
        let model = BrowserAutomationModel(provider: provider, apps: apps)
        model.refresh()
        apps.apps = [Self.chrome]
        model.refresh()
        #expect(model.browsers.map(\.name) == ["Google Chrome"])
    }
}
