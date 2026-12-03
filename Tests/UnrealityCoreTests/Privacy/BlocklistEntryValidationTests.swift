import Foundation
import Testing
import UnrealityCore

@Suite("Blocklist entry validation")
struct BlocklistEntryValidationTests {
    @Test("bundle IDs and prefix patterns are accepted, trimmed")
    func validApps() {
        #expect(BlocklistEntryValidation.app("com.example.app") == .success("com.example.app"))
        #expect(BlocklistEntryValidation.app("  com.Example.App\n") == .success("com.Example.App"))
        #expect(BlocklistEntryValidation.app("com.example.*") == .success("com.example.*"))
        #expect(BlocklistEntryValidation.app("org.my-app.beta_2") == .success("org.my-app.beta_2"))
    }

    @Test("anything Blocklist would not read as a bundle ID is refused")
    func invalidApps() {
        #expect(BlocklistEntryValidation.app("   ") == .failure(.empty))
        for text in [
            "Safari", "com", "*", "com.*", "com.*.app", "com.example.*.*", "com..app", ".com.app", "com.app.",
            "com.example app", "com.exämple.app", "com．example．app", "com.example/app"
        ] {
            #expect(BlocklistEntryValidation.app(text) == .failure(.invalidApp), "\(text)")
        }
        let long = "com." + String(repeating: "a", count: UserBlocklist.maxEntryLength)
        #expect(BlocklistEntryValidation.app(long) == .failure(.tooLong))
    }

    @Test("sites are stored in the canonical form Blocklist compares")
    func validSites() {
        #expect(BlocklistEntryValidation.site("Example.COM") == .success("example.com"))
        let url = "https://user@www.example.com:443/login?x=1"
        #expect(BlocklistEntryValidation.site(url) == .success("www.example.com"))
        #expect(BlocklistEntryValidation.site("*.example.com") == .success("example.com"))
        #expect(BlocklistEntryValidation.site("bücher.de") == .success("xn--bcher-kva.de"))
        #expect(BlocklistEntryValidation.site("chase。com") == .success("chase.com"))
        #expect(BlocklistEntryValidation.site("[::1]") == .success("[::1]"))
        let redirect = "mybank.com/login?next=https://example.com/"
        #expect(BlocklistEntryValidation.site(redirect) == .success("mybank.com"), "#212")
    }

    @Test("entries Blocklist would silently ignore are refused (#94)")
    func invalidSites() {
        #expect(BlocklistEntryValidation.site("") == .failure(.empty))
        for text in [
            "com", "localhost", "*.com", "a.*.b", "*", "chase.com：443", "https：／／chase.com",
            "chase.com＠evil.com", "ch%2561se.com", "[chase.com]", "chase .com"
        ] {
            #expect(BlocklistEntryValidation.site(text) == .failure(.invalidSite), "\(text)")
            #expect(!BlocklistEntryValidation.isValidSite(text))
        }
        let long = String(repeating: "a", count: UserBlocklist.maxEntryLength) + ".com"
        #expect(BlocklistEntryValidation.site(long) == .failure(.tooLong))
        let pasted = "https://chase.com/statement?" + String(repeating: "x", count: 500)
        #expect(BlocklistEntryValidation.site(pasted) == .success("chase.com"))
    }

    @Test("an accepted entry is one Blocklist applies")
    func acceptedEntriesApply() throws {
        let app = try BlocklistEntryValidation.app("com.example.*").get()
        #expect(Blocklist(bundleIDPatterns: [app]).excludes(bundleID: "com.example.helper"))
        let site = try BlocklistEntryValidation.site("https://bücher.de/x").get()
        #expect(Blocklist(domains: [site]).excludes(host: "www.bücher.de"))
    }

    @Test("default categories list every default exactly once")
    func categoriesCoverDefaults() {
        let apps = DefaultExclusions.categories.flatMap(\.apps)
        let sites = DefaultExclusions.categories.flatMap(\.sites)
        #expect(apps.sorted() == DefaultExclusions.allBundleIDPatterns.sorted())
        #expect(sites.sorted() == DefaultExclusions.allDomains.sorted())
        #expect(Set(apps).count == apps.count && Set(sites).count == sites.count)
    }
}

@Suite("UserBlocklist storage form")
struct UserBlocklistStorageTests {
    @Test("round-trips through its property list form")
    func roundTrip() {
        let list = UserBlocklist(
            apps: ["com.example.app", "org.vault.*"], sites: ["example.com"],
            disabledDefaultApps: ["com.apple.mail"], disabledDefaultSites: ["chase.com", "paypal.com"]
        )
        #expect(UserBlocklist(propertyList: list.propertyList) == list)
    }

    @Test("missing or malformed data reads as empty")
    func malformed() {
        #expect(UserBlocklist(propertyList: nil) == .empty)
        #expect(UserBlocklist(propertyList: "apps") == .empty)
        #expect(UserBlocklist(propertyList: ["apps": "com.example.app", "sites": 3]) == .empty)
    }

    @Test("drops non-strings, empty, over-long and duplicate entries, and caps each list")
    func lenientRead() {
        let long = String(repeating: "a", count: UserBlocklist.maxEntryLength + 1)
        let many = (0...UserBlocklist.maxEntries).map { "com.example.a\($0)" }
        let read = UserBlocklist(propertyList: [
            "apps": ["com.example.app", 7, "", long, "COM.EXAMPLE.APP"] as [Any],
            "sites": many
        ])
        #expect(read.apps == ["com.example.app"])
        #expect(read.sites == Array(many.prefix(UserBlocklist.maxEntries)))
    }

    @Test("a newer format keeps user entries but switches no default off")
    func newerFormat() {
        let read = UserBlocklist(propertyList: [
            "version": UserBlocklist.formatVersion + 1,
            "apps": ["com.example.vault"],
            "disabledDefaultApps": ["com.apple.mail"],
            "disabledDefaultSites": ["chase.com"]
        ] as [String: Any])
        #expect(read == UserBlocklist(apps: ["com.example.vault"]))
    }

    @Test("stored entries Blocklist cannot read are kept and flagged, not dropped silently")
    func invalidStoredEntriesFlagged() {
        let read = UserBlocklist(propertyList: ["apps": ["com.*.x"], "sites": ["com", "chase.com：443"]])
        #expect(read.apps == ["com.*.x"])
        #expect(read.sites == ["com", "chase.com：443"])
        #expect(!read.apps.contains(where: BlocklistEntryValidation.isValidApp))
        // A pattern the typed form refuses but Blocklist applies is not flagged.
        #expect(BlocklistEntryValidation.isValidApp("foo.*"))
        #expect(Blocklist(bundleIDPatterns: ["foo.*"]).excludes(bundleID: "foo.bar"))
        #expect(!BlocklistEntryValidation.isValidApp("*") && !BlocklistEntryValidation.isValidApp(".*"))
        #expect(!read.sites.contains(where: BlocklistEntryValidation.isValidSite))
    }

    @Test("descriptions show counts only, never entries")
    func redacted() {
        let list = UserBlocklist(
            apps: ["com.mybank.app"], sites: ["mybank.example"], disabledDefaultSites: ["chase.com"]
        )
        for text in [String(describing: list), String(reflecting: list), "\(list)", dumped(list)] {
            #expect(!text.contains("mybank") && !text.contains("chase"), "\(text)")
        }
    }

    private func dumped(_ value: some Any) -> String {
        var text = ""
        dump(value, to: &text)
        return text
    }

    @Test("a switched-off default that is no longer a default is forgotten")
    func unknownDisabledDefaults() {
        let read = UserBlocklist(propertyList: [
            "disabledDefaultApps": ["com.apple.mail", "com.gone.app"],
            "disabledDefaultSites": ["chase.com", "gone.example"]
        ])
        #expect(read.disabledDefaultApps == ["com.apple.mail"])
        #expect(read.disabledDefaultSites == ["chase.com"])
    }

    @Test("the effective blocklist is the defaults still on plus the user's entries")
    func effective() {
        let list = UserBlocklist(
            apps: ["com.example.app"], sites: ["example.com"],
            disabledDefaultApps: ["com.apple.mail"], disabledDefaultSites: ["chase.com"]
        ).effectiveBlocklist
        #expect(list.excludes(bundleID: "com.example.app"))
        #expect(list.excludes(host: "www.example.com"))
        #expect(!list.excludes(bundleID: "com.apple.mail"))
        #expect(!list.excludes(host: "chase.com"))
        #expect(list.excludes(bundleID: "com.apple.MobileSMS"))
        #expect(list.excludes(host: "paypal.com"))
        #expect(UserBlocklist.empty.effectiveBlocklist == .defaults)
    }

    @Test("is stored under the settings namespace")
    func storageName() {
        #expect(UserBlocklist.storageName == "settings_blocklist")
        #expect(!AppSettings.allNames.contains(UserBlocklist.storageName))
    }
}
