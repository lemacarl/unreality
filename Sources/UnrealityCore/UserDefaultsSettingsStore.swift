import Foundation

/// `SettingsStore` backed by `UserDefaults`, so settings persist across
/// launches. The app uses `.standard` (the `com.lemacarl.unreality` domain,
/// `~/Library/Preferences/com.lemacarl.unreality.plist`); the MCP helper
/// (#230) reads the same domain with ``appDomain()``; tests inject a
/// throwaway suite. In the core (Foundation only) so the helper need not
/// link `UnrealityPlatform`.
///
/// Holds non-secret configuration only: `SettingValue` admits property-list
/// primitives, and secrets go to `KeychainSecretStore`.
public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    // @unchecked: `UserDefaults` is documented as thread-safe but not
    // annotated `Sendable` in the SDK. This type holds no other state.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The app's defaults domain, for another process such as the MCP
    /// helper; `nil` if the domain cannot be opened.
    public static func appDomain() -> UserDefaults? {
        UserDefaults(suiteName: AppIdentity.bundleIdentifier)
    }

    public func value<Value>(for key: SettingKey<Value>) -> Value {
        key.resolve(storedObject: defaults.object(forKey: key.name))
    }

    public func setValue<Value>(_ value: Value, for key: SettingKey<Value>) {
        defaults.set(key.sanitize(value).propertyListValue, forKey: key.name)
    }

    public func removeValue<Value>(for key: SettingKey<Value>) {
        defaults.removeObject(forKey: key.name)
    }
}
