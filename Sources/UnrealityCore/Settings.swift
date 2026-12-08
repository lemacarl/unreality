import Foundation
import Observation

/// A value a ``SettingsStore`` can hold: a property-list primitive.
///
/// Only plain, non-secret types conform. ``SecretValue`` deliberately does
/// not, so a secret cannot be written to settings by mistake; secrets belong
/// in a ``SecretStore``.
public protocol SettingValue: Sendable, Equatable {
    /// Decodes a stored property-list object; `nil` if it has the wrong type.
    init?(propertyListValue: Any)
    /// The property-list object to store.
    var propertyListValue: Any { get }
}

extension Int: SettingValue {
    public init?(propertyListValue: Any) {
        // NSNumber bridging would also turn a stored Bool ("c") or a
        // floating-point number ("f", "d") into an Int; reject those.
        guard let number = propertyListValue as? NSNumber,
              !["c", "f", "d"].contains(String(cString: number.objCType))
        else { return nil }
        self = number.intValue
    }

    public var propertyListValue: Any { NSNumber(value: self) }
}

extension Bool: SettingValue {
    public init?(propertyListValue: Any) {
        guard let number = propertyListValue as? NSNumber, String(cString: number.objCType) == "c" else {
            return nil
        }
        self = number.boolValue
    }

    public var propertyListValue: Any { NSNumber(value: self) }
}

/// Names one setting, its type, default and valid range.
///
/// The `name` is the storage key (for the UserDefaults implementation, the
/// defaults key). App settings are named under ``AppSettings/namespace`` so
/// they cannot collide with keys macOS or frameworks write into the same
/// defaults domain. Shipped names are never renamed; a rename loses the
/// user's value.
public struct SettingKey<Value: SettingValue>: Sendable {
    public let name: String
    public let defaultValue: Value
    private let sanitizer: @Sendable (Value) -> Value
    /// Set by the integer initialiser that clamps to a range.
    private let intRange: ClosedRange<Int>?

    /// - Parameter sanitize: maps an out-of-range stored or written value to
    ///   a valid one (for example by clamping). Defaults to identity.
    public init(_ name: String, default defaultValue: Value, sanitize: @escaping @Sendable (Value) -> Value = { $0 }) {
        self.name = name
        self.defaultValue = defaultValue
        sanitizer = sanitize
        intRange = nil
    }

    private init(
        _ name: String,
        default defaultValue: Value,
        intRange: ClosedRange<Int>,
        sanitize: @escaping @Sendable (Value) -> Value
    ) {
        self.name = name
        self.defaultValue = defaultValue
        sanitizer = sanitize
        self.intRange = intRange
    }

    /// `value` made valid for this setting.
    public func sanitize(_ value: Value) -> Value {
        sanitizer(value)
    }

    /// The effective value for a stored property-list object (or `nil` when
    /// nothing is stored): the default when missing or of the wrong type,
    /// otherwise the sanitised value.
    public func resolve(storedObject: Any?) -> Value {
        guard let storedObject, let value = Value(propertyListValue: storedObject) else { return defaultValue }
        return sanitize(value)
    }
}

extension SettingKey where Value == Int {
    /// An integer setting clamped to `range`. `defaultValue` must lie in it.
    public init(_ name: String, default defaultValue: Int, range: ClosedRange<Int>) {
        precondition(range.contains(defaultValue), "Default for \(name) must lie in \(range)")
        self.init(name, default: defaultValue, intRange: range) { min(max($0, range.lowerBound), range.upperBound) }
    }

    /// The range values are clamped to, if the key was made with one; UI
    /// controls such as steppers use it as their bounds.
    public var range: ClosedRange<Int>? { intRange }
}

/// User settings that exist so far. Everything here is non-secret,
/// non-captured configuration. Values are placeholders until the features
/// that read them land; see docs/ARCHITECTURE.md, "Settings".
public enum AppSettings {
    /// Prefix of every app setting's storage name. No dot: KVO and
    /// `@AppStorage` would read a dot as a key path.
    public static let namespace = "settings_"

    /// Minutes without input after which the user counts as idle. Read by
    /// `IdleMonitor` on every poll (#18).
    public static let idleThresholdMinutes = SettingKey<Int>(
        namespace + "idleThresholdMinutes", default: 5, range: idleThresholdRange
    )
    public static let idleThresholdRange = 1...60

    /// Hours full-size screenshots are kept before deletion. Default 24
    /// hours, the most allowed. Read by `RetentionJob` (#27) on every run.
    public static let rawCaptureRetentionHours = SettingKey<Int>(
        namespace + "rawCaptureRetentionHours", default: 24, range: rawCaptureRetentionRange
    )
    public static let rawCaptureRetentionRange = 1...24

    /// Days thumbnails, OCR text, activity events and sessions, presence
    /// samples and hourly summaries are kept. Default 30 days (set in #26).
    /// `RetentionJob` (#27, #130) applies it on every run.
    public static let contentRetentionDays = SettingKey<Int>(
        namespace + "contentRetentionDays", default: 30, range: contentRetentionRange
    )
    public static let contentRetentionRange = 1...365

    /// Thousandths of the screen (cells of `FrameFingerprint`'s grid) that
    /// may change between two screenshots for the second to count as a
    /// duplicate and be skipped (#24). 0 skips only screens in which no grid
    /// cell changed noticeably (its mean luminance moved by more than
    /// `DuplicateFrameDetector.defaultCellTolerance`). Read
    /// by `DuplicateFrameDetector` on every check.
    public static let duplicateFrameTolerancePermille = SettingKey<Int>(
        namespace + "duplicateFrameTolerancePermille", default: 5, range: duplicateFrameToleranceRange
    )
    public static let duplicateFrameToleranceRange = 0...50

    /// Whether Unreality may send summarisation text to the Claude API
    /// (#34). Off by default: nothing leaves the device until the user turns
    /// it on and stores an API key. Read by `ClaudeAIClient` before every
    /// request; the AI settings tab (#39) shows it.
    public static let aiSummariesEnabled = SettingKey<Bool>(namespace + "aiSummariesEnabled", default: false)

    /// The ``OnboardingContent/version`` the user last finished (#40); 0
    /// means never. Capture starts only once it is at least the current
    /// version, so a later version that explains something new is shown
    /// again. Written by `OnboardingModel.finish()`.
    public static let onboardingCompletedVersion = SettingKey<Int>(
        namespace + "onboardingCompletedVersion", default: 0, range: onboardingVersionRange
    )
    public static let onboardingVersionRange = 0...1_000

    /// The pause shortcut the user last confirmed with a test press in
    /// Settings (#59), as ``PauseHotkeyCheck/storedID(for:)``; 0 means never.
    /// Written and read by `PauseHotkeyCheck` only.
    public static let pauseHotkeyVerifiedID = SettingKey<Int>(
        namespace + "pauseHotkeyVerifiedID", default: 0, range: pauseHotkeyVerifiedRange
    )
    public static let pauseHotkeyVerifiedRange = 0...65_536

    /// Names of every setting, for stores that must tell settings apart from
    /// other data in the same namespace.
    public static let allNames: Set<String> = Set<String>([
        idleThresholdMinutes.name,
        rawCaptureRetentionHours.name,
        contentRetentionDays.name,
        duplicateFrameTolerancePermille.name,
        aiSummariesEnabled.name,
        onboardingCompletedVersion.name,
        pauseHotkeyVerifiedID.name
    ]).union(browserURLSettingNames).union(mcpSettingNames)
}

/// Persists user settings (non-secret configuration only).
///
/// The real implementation is `UserDefaultsSettingsStore` in
/// UnrealityCore (Foundation only, so the MCP helper can use it, #230); tests
/// and previews use ``InMemorySettingsStore``.
/// Secrets never go here: use ``SecretStore``.
///
/// Contract, checked by `SettingsStoreContractTests` (fake) and
/// `UserDefaultsSettingsStoreTests` (real):
/// - ``value(for:)`` returns the key's default when nothing (or a value of
///   the wrong type) is stored.
/// - ``setValue(_:for:)`` stores the sanitised value; reads return it.
/// - ``removeValue(for:)`` restores the default; removing twice succeeds.
/// - Keys are independent of each other.
public protocol SettingsStore: Sendable {
    func value<Value>(for key: SettingKey<Value>) -> Value
    func setValue<Value>(_ value: Value, for key: SettingKey<Value>)
    func removeValue<Value>(for key: SettingKey<Value>)
}

/// In-memory ``SettingsStore`` for tests and previews. Nothing is persisted.
public final class InMemorySettingsStore: SettingsStore, @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `lock`. Values are
    // property-list objects (NSNumber), which are immutable.
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    public init() {}

    /// Stores a raw property-list object, bypassing type checks, to simulate
    /// what another app version (or a user editing defaults) left behind.
    public func setRawObject(_ object: Any?, forName name: String) {
        lock.withLock { storage[name] = object }
    }

    public func value<Value>(for key: SettingKey<Value>) -> Value {
        key.resolve(storedObject: lock.withLock { storage[key.name] })
    }

    public func setValue<Value>(_ value: Value, for key: SettingKey<Value>) {
        let object = key.sanitize(value).propertyListValue
        lock.withLock { storage[key.name] = object }
    }

    public func removeValue<Value>(for key: SettingKey<Value>) {
        _ = lock.withLock { storage.removeValue(forKey: key.name) }
    }
}

/// Observable view of a ``SettingsStore`` for SwiftUI. Reads come from a
/// cache filled from the store; writes are sanitised, cached and written
/// through to the store at once.
@MainActor
@Observable
public final class SettingsModel {
    @ObservationIgnored private let store: any SettingsStore
    private var cache: [String: any SettingValue] = [:]

    public init(store: any SettingsStore) {
        self.store = store
    }

    public subscript<Value>(key: SettingKey<Value>) -> Value {
        get {
            if let cached = cache[key.name] as? Value { return cached }
            return store.value(for: key)
        }
        set {
            let value = key.sanitize(newValue)
            store.setValue(value, for: key)
            // Skip same-value writes so observers are not invalidated needlessly.
            guard cache[key.name] as? Value != value else { return }
            cache[key.name] = value
        }
    }

    /// Reads `key` from the store again, for a value another process may have
    /// changed (the MCP switches can be set with `defaults write`, #230).
    public func reload<Value>(_ key: SettingKey<Value>) {
        let stored = store.value(for: key)
        guard cache[key.name] as? Value != stored else { return }
        cache[key.name] = stored
    }

    /// Restores `key`'s default.
    public func reset<Value>(_ key: SettingKey<Value>) {
        store.removeValue(for: key)
        cache[key.name] = nil
    }
}
