import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("Blocklist settings model")
struct BlocklistSettingsModelTests {
    let store = InMemoryBlocklistStore()
    let filter = PrivacyFilter()

    private func makeModel() -> BlocklistSettingsModel {
        BlocklistSettingsModel(store: store, filter: filter)
    }

    private func app(_ bundleID: String) -> FrontmostApp {
        FrontmostApp(bundleID: bundleID, name: nil, processID: 42)
    }

    @Test("applies the stored blocklist to the filter when created")
    func appliesOnLoad() {
        store.setRawObject([
            "apps": ["com.example.vault"],
            "sites": ["example.com"],
            "disabledDefaultSites": ["chase.com"]
        ])
        let model = makeModel()
        #expect(model.blocklist.apps == ["com.example.vault"])
        #expect(!filter.allowsWindowTitle(for: app("com.example.vault")))
        #expect(filter.rules.blocklist.excludes(host: "www.example.com"))
        #expect(!filter.rules.blocklist.excludes(host: "chase.com"))
        #expect(filter.rules.blocklist.excludes(host: "paypal.com"))
        #expect(store.saveCount == 0)
    }

    @Test("an added app applies at once and persists")
    func addApp() {
        let model = makeModel()
        #expect(filter.allowsWindowTitle(for: app("com.example.vault")))
        #expect(model.addApp(" com.example.vault ") == .success("com.example.vault"))
        #expect(!filter.allowsWindowTitle(for: app("com.example.vault")))
        #expect(store.load().apps == ["com.example.vault"])
        #expect(makeModel().blocklist.apps == ["com.example.vault"])
    }

    @Test("an added site is stored canonical, applies at once and persists")
    func addSite() {
        let model = makeModel()
        #expect(model.addSite("https://www.Bücher.de/konto") == .success("www.xn--bcher-kva.de"))
        #expect(filter.rules.blocklist.excludes(host: "www.bücher.de"))
        #expect(!filter.rules.blocklist.excludes(host: "bücher.de"))
        #expect(store.load().sites == ["www.xn--bcher-kva.de"])
    }

    @Test("invalid entries are refused visibly and change nothing")
    func invalidEntries() {
        let model = makeModel()
        #expect(model.addSite("chase.com：443") == .failure(.invalidSite))
        #expect(model.addSite("  ") == .failure(.empty))
        #expect(model.addApp("Safari") == .failure(.invalidApp))
        #expect(model.blocklist == .empty)
        #expect(store.saveCount == 0)
        #expect(filter.rules.blocklist == .defaults)
    }

    @Test("entries already covered are refused, naming the entry that covers them")
    func alreadyExcluded() {
        let model = makeModel()
        #expect(model.addSite("www.chase.com") == .failure(.alreadyExcluded(by: "chase.com")))
        #expect(model.addApp("COM.APPLE.MAIL") == .failure(.alreadyExcluded(by: "com.apple.mail")))
        #expect(model.addApp("com.1password.mac") == .failure(.alreadyExcluded(by: "com.1password.*")))
        #expect(model.addApp("com.1password.beta.*") == .failure(.alreadyExcluded(by: "com.1password.*")))
        model.addSite("example.com")
        #expect(model.addSite("Example.com") == .failure(.alreadyExcluded(by: "example.com")))
        // An exact entry does not cover a prefix pattern.
        #expect(model.addApp("com.apple.mail.*") == .success("com.apple.mail.*"))
        #expect(store.saveCount == 2)
    }

    @Test("removing an entry applies at once and persists")
    func remove() {
        let model = makeModel()
        model.addApp("com.example.vault")
        model.addSite("example.com")
        model.removeApp("com.example.vault")
        model.removeSite("example.com")
        #expect(filter.allowsWindowTitle(for: app("com.example.vault")))
        #expect(!filter.rules.blocklist.excludes(host: "example.com"))
        #expect(store.load() == .empty)
        #expect(filter.rules.blocklist == .defaults)
    }

    @Test("defaults can be switched off and back on, and persist")
    func toggleDefaults() {
        let model = makeModel()
        #expect(model.isDefaultSiteExcluded("chase.com"))
        model.setDefaultSite("chase.com", excluded: false)
        model.setDefaultApp("com.apple.mail", excluded: false)
        #expect(!model.isDefaultSiteExcluded("chase.com"))
        #expect(model.hasDisabledDefaults)
        #expect(!filter.rules.blocklist.excludes(host: "chase.com"))
        #expect(filter.allowsWindowTitle(for: app("com.apple.mail")))
        #expect(store.load().disabledDefaultSites == ["chase.com"])
        #expect(store.load().disabledDefaultApps == ["com.apple.mail"])

        model.setDefaultSite("chase.com", excluded: true)
        #expect(filter.rules.blocklist.excludes(host: "chase.com"))
        model.restoreDefaults()
        #expect(!model.hasDisabledDefaults)
        #expect(filter.rules.blocklist == .defaults)
        #expect(store.load() == .empty)
    }

    @Test("switching off something that is not a default does nothing")
    func toggleUnknown() {
        let model = makeModel()
        model.setDefaultSite("example.com", excluded: false)
        model.setDefaultApp("com.example.app", excluded: false)
        #expect(model.blocklist == .empty)
        #expect(store.saveCount == 0)
    }

    @Test("typing a switched-off default switches it back on")
    func reAddDefault() {
        let model = makeModel()
        model.setDefaultSite("chase.com", excluded: false)
        model.setDefaultApp("com.apple.Passwords", excluded: false)
        #expect(model.addSite("https://CHASE.com/") == .success("chase.com"))
        #expect(model.addApp("com.apple.passwords") == .success("com.apple.Passwords"))
        #expect(!model.hasDisabledDefaults)
        #expect(model.blocklist.sites.isEmpty && model.blocklist.apps.isEmpty)
        #expect(filter.rules.blocklist == .defaults)
    }

    @Test("a full list refuses new entries")
    func tooMany() {
        store.setRawObject(["apps": (0..<UserBlocklist.maxEntries).map { "com.example.a\($0)" }])
        let model = makeModel()
        #expect(model.addApp("com.example.more") == .failure(.tooMany))
        #expect(store.saveCount == 0)
    }

    @Test("changing the blocklist keeps the filter's URL redaction")
    func keepsRedaction() {
        filter.rules.urlRedaction = .hostOnly
        let model = makeModel()
        model.addSite("example.com")
        #expect(filter.rules.urlRedaction == .hostOnly)
    }
}
