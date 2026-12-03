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
        #expect(model.addApp(" com.example.vault ") == .success(BlocklistAddition(entry: "com.example.vault")))
        #expect(!filter.allowsWindowTitle(for: app("com.example.vault")))
        #expect(store.load().apps == ["com.example.vault"])
        #expect(makeModel().blocklist.apps == ["com.example.vault"])
    }

    @Test("an added site is stored canonical, applies at once and persists")
    func addSite() {
        let model = makeModel()
        let added = model.addSite("https://www.Bücher.de/konto")
        #expect(added == .success(BlocklistAddition(entry: "www.xn--bcher-kva.de")))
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

    @Test("an entry already listed is refused, naming it")
    func alreadyListed() {
        let model = makeModel()
        #expect(model.addSite("https://CHASE.com/x") == .failure(.alreadyExcluded("chase.com")))
        #expect(model.addApp("COM.APPLE.MAIL") == .failure(.alreadyExcluded("com.apple.mail")))
        #expect(model.addApp("com.1password.*") == .failure(.alreadyExcluded("com.1password.*")))
        _ = model.addSite("example.com")
        _ = model.addApp("com.example.vault")
        #expect(model.addSite("Example.com") == .failure(.alreadyExcluded("example.com")))
        #expect(model.addApp("COM.example.Vault", isChosenApp: true) == .failure(.alreadyExcluded("com.example.vault")))
        #expect(store.saveCount == 2)
    }

    @Test("an entry a broader one covers is still stored, so it outlives that entry")
    func coveredEntriesAreStored() {
        let model = makeModel()
        let site = model.addSite("www.chase.com")
        #expect(site == .success(BlocklistAddition(entry: "www.chase.com", alsoCoveredBy: "chase.com")))
        let appAdded = model.addApp("com.1password.mac")
        #expect(appAdded == .success(BlocklistAddition(entry: "com.1password.mac", alsoCoveredBy: "com.1password.*")))
        let pattern = model.addApp("com.1password.beta.*")
        #expect(pattern == .success(BlocklistAddition(entry: "com.1password.beta.*", alsoCoveredBy: "com.1password.*")))
        // An exact entry does not cover a prefix pattern.
        #expect(model.addApp("com.apple.mail.*") == .success(BlocklistAddition(entry: "com.apple.mail.*")))

        model.setDefaultSite("chase.com", excluded: false)
        model.setDefaultApp("com.1password.*", excluded: false)
        #expect(filter.rules.blocklist.excludes(host: "www.chase.com"))
        #expect(!filter.rules.blocklist.excludes(host: "chase.com"))
        #expect(!filter.allowsWindowTitle(for: app("com.1password.mac")))
        #expect(!filter.allowsWindowTitle(for: app("com.1password.beta.x")))
        #expect(filter.allowsWindowTitle(for: app("com.1password.other")))
    }

    @Test("a chosen app's bundle ID is accepted as Blocklist reads it")
    func chosenApp() {
        let model = makeModel()
        #expect(model.addApp("unity.Some Studio.Game") == .failure(.invalidApp))
        let added = model.addApp("unity.Some Studio.Game", isChosenApp: true)
        #expect(added == .success(BlocklistAddition(entry: "unity.Some Studio.Game")))
        #expect(!filter.allowsWindowTitle(for: app("unity.some studio.game")))
        #expect(model.addApp("Solo", isChosenApp: true) == .success(BlocklistAddition(entry: "Solo")))
        #expect(model.addApp("com.example.*", isChosenApp: true) == .failure(.invalidApp))
        #expect(BlocklistEntryValidation.isValidApp("unity.Some Studio.Game"))
    }

    @Test("removing an entry applies at once and persists")
    func remove() {
        let model = makeModel()
        _ = model.addApp("com.example.vault")
        _ = model.addSite("example.com")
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
        #expect(model.isDefaultSiteEnabled("chase.com"))
        model.setDefaultSite("chase.com", excluded: false)
        model.setDefaultApp("com.apple.mail", excluded: false)
        #expect(!model.isDefaultSiteEnabled("chase.com"))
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
        #expect(model.addSite("https://CHASE.com/") == .success(BlocklistAddition(entry: "chase.com")))
        #expect(model.addApp("com.apple.passwords") == .success(BlocklistAddition(entry: "com.apple.Passwords")))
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
        _ = model.addSite("example.com")
        #expect(filter.rules.urlRedaction == .hostOnly)
    }

    @Test("no-op changes do not save")
    func noOpChanges() {
        let model = makeModel()
        model.removeApp("com.example.none")
        model.removeSite("none.example")
        model.setDefaultSite("chase.com", excluded: true)
        model.setDefaultApp("com.apple.mail", excluded: true)
        model.restoreDefaults()
        #expect(store.saveCount == 0)
    }

    @Test("the filter has the change before the store saves it")
    func appliesBeforeSaving() {
        let spy = OrderSpyStore(filter: filter)
        let model = BlocklistSettingsModel(store: spy, filter: filter)
        _ = model.addSite("example.com")
        #expect(spy.filterHadSavedList == [true])
    }
}

/// Records, at each save, whether the filter already applied the saved list.
@MainActor
private final class OrderSpyStore: BlocklistStore, @unchecked Sendable {
    // @unchecked: used on the main actor only, from one test.
    let filter: PrivacyFilter
    var filterHadSavedList: [Bool] = []

    init(filter: PrivacyFilter) { self.filter = filter }

    nonisolated func load() -> UserBlocklist { .empty }

    nonisolated func save(_ blocklist: UserBlocklist) {
        MainActor.assumeIsolated {
            filterHadSavedList.append(filter.rules.blocklist == blocklist.effectiveBlocklist)
        }
    }
}
