import Foundation
import UnrealityCore

/// `BlocklistStore` backed by `UserDefaults`: one dictionary of string
/// arrays under `UserBlocklist.storageName` (`settings_blocklist`). The app
/// uses `.standard`; tests inject a throwaway suite. Non-secret: bundle IDs
/// and domains the user chose to exclude.
public final class UserDefaultsBlocklistStore: BlocklistStore, @unchecked Sendable {
    // @unchecked: `UserDefaults` is documented as thread-safe but not
    // annotated `Sendable` in the SDK. This type holds no other state.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> UserBlocklist {
        UserBlocklist(propertyList: defaults.object(forKey: UserBlocklist.storageName))
    }

    public func save(_ blocklist: UserBlocklist) {
        defaults.set(blocklist.propertyList, forKey: UserBlocklist.storageName)
    }
}
