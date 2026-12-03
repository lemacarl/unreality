import Foundation
import Testing
import UnrealityCore
import UnrealityPlatform

@Suite("UserDefaultsBlocklistStore")
struct UserDefaultsBlocklistStoreTests {
    let suite = DefaultsSuite()

    @Test("reads as empty when nothing is stored")
    func emptyByDefault() throws {
        let store = UserDefaultsBlocklistStore(defaults: try suite.makeDefaults())
        #expect(store.load() == .empty)
    }

    @Test("persists across store instances")
    func persists() throws {
        let list = UserBlocklist(
            apps: ["com.example.vault"], sites: ["example.com"],
            disabledDefaultApps: ["com.apple.mail"], disabledDefaultSites: ["chase.com"]
        )
        UserDefaultsBlocklistStore(defaults: try suite.makeDefaults()).save(list)
        #expect(UserDefaultsBlocklistStore(defaults: try suite.makeDefaults()).load() == list)
    }

    @Test("writes one settings_blocklist key: string lists and a format version")
    func writesOneKey() throws {
        let defaults = try suite.makeDefaults()
        UserDefaultsBlocklistStore(defaults: defaults).save(UserBlocklist(apps: ["com.example.vault"]))
        let domain = try #require(defaults.persistentDomain(forName: suite.name))
        #expect(Set(domain.keys) == ["settings_blocklist"])
        let stored = try #require(domain["settings_blocklist"] as? [String: Any])
        #expect(stored["apps"] as? [String] == ["com.example.vault"])
        #expect(stored["sites"] as? [String] == [])
        #expect(stored["version"] as? Int == UserBlocklist.formatVersion)
    }

    @Test("a hand-edited value of the wrong type reads as empty")
    func wrongType() throws {
        let defaults = try suite.makeDefaults()
        defaults.set("com.example.vault", forKey: UserBlocklist.storageName)
        #expect(UserDefaultsBlocklistStore(defaults: defaults).load() == .empty)
    }
}
