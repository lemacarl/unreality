import Foundation

/// The app's settings and exclusions as the MCP helper reads them (#230,
/// ADR 0004 items 2 and 5): only what is stored in Unreality's own defaults
/// domain, `com.lemacarl.unreality`, read again on every lookup.
///
/// Not a `UserDefaults` suite: a suite also searches the argument domain
/// (built from the process's launch arguments, which a client's MCP
/// configuration sets), the helper's own domain and the global domain, so
/// `-settings_blocklist '{}'` in a config, or `defaults write -g`, could
/// clear exclusions or turn tiers on. `persistentDomain(forName:)` returns
/// that one domain's stored dictionary and nothing else; a key it lacks
/// takes the setting's default, which is off for every MCP switch.
///
/// Read-only: the helper never writes settings, so `setValue`,
/// `removeValue` and `save` do nothing.
public final class AppDomainSnapshot: SettingsStore, BlocklistStore, @unchecked Sendable {
    // @unchecked: holds only an immutable closure.
    private let storedValues: @Sendable () -> [String: Any]?

    /// Reads `domain` (the app's own by default) through `UserDefaults.standard`.
    public convenience init(domain: String = AppIdentity.bundleIdentifier) {
        self.init { UserDefaults.standard.persistentDomain(forName: domain) }
    }

    /// For tests: `storedValues` stands in for the stored domain.
    init(storedValues: @escaping @Sendable () -> [String: Any]?) {
        self.storedValues = storedValues
    }

    public func value<Value>(for key: SettingKey<Value>) -> Value {
        key.resolve(storedObject: storedValues()?[key.name])
    }

    public func setValue<Value>(_ value: Value, for key: SettingKey<Value>) {}

    public func removeValue<Value>(for key: SettingKey<Value>) {}

    public func load() -> UserBlocklist {
        UserBlocklist(propertyList: storedValues()?[UserBlocklist.storageName])
    }

    public func save(_ blocklist: UserBlocklist) {}
}
