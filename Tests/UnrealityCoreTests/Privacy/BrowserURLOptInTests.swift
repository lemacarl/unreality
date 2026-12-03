import Testing
import UnrealityCore

private let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 501)
private let chrome = FrontmostApp(bundleID: "com.google.Chrome", name: "Chrome", processID: 502)
private let firefox = FrontmostApp(bundleID: "org.mozilla.firefox", name: "Firefox", processID: 503)
private let notes = FrontmostApp(bundleID: "com.example.notes", name: "Notes", processID: 504)

private func browser(_ name: String) throws -> KnownBrowser {
    try #require(KnownBrowser.all.first { $0.name == name })
}

@MainActor
@Suite("Per-browser URL opt-in (#72)")
struct BrowserURLOptInTests {
    let store = InMemorySettingsStore()
    let inner = FakeBrowserURLProvider(
        readings: [
            "com.apple.Safari": .url("https://example.com/a"), "com.google.Chrome": .url("https://example.org/")
        ],
        permissions: ["com.apple.Safari": .notDetermined, "com.google.Chrome": .notDetermined]
    )

    func makeProvider() -> OptInBrowserURLProvider {
        OptInBrowserURLProvider(wrapping: inner, settings: store)
    }

    @Test("every browser is off by default and is not asked")
    func offByDefault() {
        let provider = makeProvider()
        #expect(provider.activeTabURL(of: safari, focusedWindowTitle: "A") == .unreadable(.notOptedIn))
        #expect(provider.activeTabURL(of: chrome, focusedWindowTitle: "B") == .unreadable(.notOptedIn))
        #expect(inner.urlQueries.isEmpty)
        for browser in KnownBrowser.urlReadable {
            #expect(!store.value(for: AppSettings.browserURLsEnabled(browser)), "\(browser.name)")
        }
    }

    @Test("an opted-in browser is read; others still are not")
    func optedInIsRead() throws {
        store.setValue(true, for: AppSettings.browserURLsEnabled(try browser("Google Chrome")))
        let provider = makeProvider()
        #expect(provider.activeTabURL(of: chrome, focusedWindowTitle: "B") == .url("https://example.org/"))
        #expect(provider.activeTabURL(of: safari, focusedWindowTitle: "A") == .unreadable(.notOptedIn))
        #expect(inner.urlQueries == [chrome])
        #expect(inner.urlQueryTitles == ["B"])
    }

    @Test("turning a browser off applies from the next read")
    func optOutApplies() throws {
        let key = AppSettings.browserURLsEnabled(try browser("Google Chrome"))
        store.setValue(true, for: key)
        let provider = makeProvider()
        _ = provider.activeTabURL(of: chrome, focusedWindowTitle: "B")
        store.setValue(false, for: key)
        #expect(provider.activeTabURL(of: chrome, focusedWindowTitle: "B") == .unreadable(.notOptedIn))
        #expect(inner.urlQueries.count == 1)
    }

    @Test("browsers without URL support and other apps pass through unchanged")
    func passThrough() {
        let provider = makeProvider()
        _ = provider.activeTabURL(of: firefox, focusedWindowTitle: nil)
        _ = provider.activeTabURL(of: notes, focusedWindowTitle: nil)
        #expect(inner.urlQueries == [firefox, notes])
        #expect(!provider.isOptedIn(firefox))
    }

    @Test("the Automation prompt is shown only for opted-in browsers")
    func promptOnlyWhenOptedIn() async throws {
        let provider = makeProvider()
        #expect(await provider.requestAutomationPermission(for: safari) == .notDetermined)
        #expect(inner.permissionRequests.isEmpty)
        store.setValue(true, for: AppSettings.browserURLsEnabled(try browser("Safari")))
        #expect(await provider.requestAutomationPermission(for: safari) == .granted)
        #expect(inner.permissionRequests == [safari])
        #expect(provider.automationPermission(for: chrome) == .notDetermined)
    }

    @Test("reset is forwarded")
    func resetForwarded() {
        makeProvider().resetCachedState()
        #expect(inner.resetCount == 1)
    }
}

@MainActor
@Suite("Browser URL opt-in model (#72)")
struct BrowserURLOptInModelTests {
    let settings = SettingsModel(store: InMemorySettingsStore())

    @Test("lists only browsers whose URL can be read, with stable setting names")
    func listsReadableBrowsers() {
        let model = BrowserURLOptInModel(settings: settings)
        #expect(model.browsers.map(\.name) == ["Safari", "Google Chrome", "Chromium", "Arc", "Brave", "Microsoft Edge"])
        #expect(model.browsers.map { AppSettings.browserURLsEnabled($0).name } == [
            "settings_browserURLs_safari", "settings_browserURLs_googlechrome", "settings_browserURLs_chromium",
            "settings_browserURLs_arc", "settings_browserURLs_brave", "settings_browserURLs_microsoftedge"
        ])
    }

    @Test("Safari needs the private-window limit accepted; Chrome-family browsers do not")
    func safariNeedsAcceptance() throws {
        let model = BrowserURLOptInModel(settings: settings)
        let safariBrowser = try browser("Safari")
        let chromeBrowser = try browser("Google Chrome")
        let safariLimit = try #require(BrowserURLOptInModel.privateWindowLimit(for: safariBrowser))
        for word in ["private", "address", "title", "screenshots", "screen text"] {
            #expect(safariLimit.contains(word), "\(word)")
        }
        #expect(BrowserURLOptInModel.privateWindowLimit(for: chromeBrowser) == nil)
        // Arc, Brave and Edge get an informational note (unverified), but no acceptance is required.
        #expect(BrowserURLOptInModel.privateWindowLimit(for: try browser("Arc")) != nil)
        #expect(model.setEnabled(true, for: try browser("Arc")))
        #expect(!model.setEnabled(true, for: safariBrowser))
        #expect(!model.isEnabled(safariBrowser))
        #expect(model.setEnabled(true, for: safariBrowser, acceptedLimit: true))
        #expect(model.isEnabled(safariBrowser))
        #expect(model.setEnabled(true, for: chromeBrowser))
        #expect(model.isEnabled(chromeBrowser))
        #expect(model.setEnabled(false, for: safariBrowser))
        #expect(!model.isEnabled(safariBrowser))
    }

    @Test("changes notify observers; unchanged values and unsupported browsers do not")
    func notifiesChanges() throws {
        let model = BrowserURLOptInModel(settings: settings)
        var calls = 0
        model.onChange { calls += 1 }
        let chromeBrowser = try browser("Google Chrome")
        model.setEnabled(true, for: chromeBrowser)
        model.setEnabled(true, for: chromeBrowser)
        model.setEnabled(false, for: chromeBrowser)
        #expect(!model.setEnabled(true, for: try browser("Firefox")))
        #expect(calls == 2)
    }
}
