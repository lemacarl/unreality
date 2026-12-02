import Foundation

/// What the Mac's power supply reports. Holds no captured data.
public struct PowerState: Sendable, Equatable {
    /// Running on battery rather than an external power adapter.
    public var isOnBattery: Bool
    /// Internal battery charge from 0 to 1, or `nil` without a battery or
    /// when it cannot be read.
    public var batteryLevel: Double?
    /// macOS Low Power Mode is on.
    public var isLowPowerModeEnabled: Bool

    public init(isOnBattery: Bool, batteryLevel: Double?, isLowPowerModeEnabled: Bool) {
        self.isOnBattery = isOnBattery
        self.batteryLevel = batteryLevel
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
    }

    /// On external power, no battery reading, Low Power Mode off.
    public static let externalPower = PowerState(isOnBattery: false, batteryLevel: nil, isLowPowerModeEnabled: false)
}

/// Reads the current ``PowerState``. Must be cheap: it is read on every
/// capture tick.
public protocol PowerSource: Sendable {
    func currentPowerState() -> PowerState
}

/// Whether the screen is locked or this user's session is not the one on
/// screen (another user is logged in through fast user switching, or the
/// login window is showing). Read on every capture tick.
public protocol ScreenLockSource: Sendable {
    func isScreenLocked() -> Bool
}

/// Locked when any of its sources says so (#119): independent lock signals
/// are ORed, so a signal that a macOS release drops or renames cannot alone
/// let a locked screen through. Also used for conditions that block capture
/// like a lock: the display asleep, a screen saver running.
public struct AnyScreenLockSource: ScreenLockSource {
    private let sources: [any ScreenLockSource]

    public init(_ sources: [any ScreenLockSource]) {
        self.sources = sources
    }

    /// Asks every source in order and stops at the first that reports locked.
    public func isScreenLocked() -> Bool {
        sources.contains { $0.isScreenLocked() }
    }
}

/// Decides, on every tick of ``ScreenCaptureController``, whether the
/// system state allows a screenshot at all (#28). Checked before the
/// activity rules and again when a capture returns. In order:
/// 1. Screen locked or session not on screen (in the app also the display
///    asleep or a screen saver running, through ``AnyScreenLockSource``):
///    ``ScreenCaptureSkipReason/screenLocked``.
/// 2. No keyboard, mouse or trackpad input for the idle threshold
///    (`AppSettings.idleThresholdMinutes`, read on every tick, the same
///    threshold as idle detection): ``ScreenCaptureSkipReason/idle``. A
///    reading that is not a finite number counts as idle.
/// 3. Low Power Mode on, or on battery at or below ``lowBatteryLevel``:
///    ``ScreenCaptureSkipReason/lowPower``. On battery with an unknown level
///    does not block.
///
/// Every read is a fresh poll; nothing is cached, so capture stops at the
/// first tick after the state changes and resumes at the first tick after
/// it clears.
public struct CaptureGate: Sendable {
    /// Battery charge at or below which capture stops while on battery.
    public static let defaultLowBatteryLevel = 0.2

    private let power: any PowerSource
    private let lock: any ScreenLockSource
    private let idle: any IdleSource
    private let settings: any SettingsStore
    public let lowBatteryLevel: Double

    public init(
        power: any PowerSource,
        lock: any ScreenLockSource,
        idle: any IdleSource,
        settings: any SettingsStore,
        lowBatteryLevel: Double = defaultLowBatteryLevel
    ) {
        self.power = power
        self.lock = lock
        self.idle = idle
        self.settings = settings
        self.lowBatteryLevel = lowBatteryLevel
    }

    /// Why capture must not run now, or `nil` if the system state allows it.
    public func blockingReason() -> ScreenCaptureSkipReason? {
        if lock.isScreenLocked() { return .screenLocked }
        let threshold = TimeInterval(settings.value(for: AppSettings.idleThresholdMinutes) * 60)
        let seconds = idle.secondsSinceLastInput()
        if !seconds.isFinite || seconds >= threshold { return .idle }
        let state = power.currentPowerState()
        if state.isLowPowerModeEnabled { return .lowPower }
        if state.isOnBattery, let level = state.batteryLevel, level <= lowBatteryLevel { return .lowPower }
        return nil
    }
}

/// Test double for ``PowerSource``: reports ``state``, which a test sets.
public final class FakePowerSource: PowerSource, @unchecked Sendable {
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var current: PowerState

    public init(_ state: PowerState = .externalPower) {
        current = state
    }

    public var state: PowerState {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    public func currentPowerState() -> PowerState { state }
}

/// Test double for ``ScreenLockSource``: reports ``isLocked``, which a test sets.
public final class FakeScreenLockSource: ScreenLockSource, @unchecked Sendable {
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var locked: Bool

    public init(locked: Bool = false) {
        self.locked = locked
    }

    public var isLocked: Bool {
        get { lock.withLock { locked } }
        set { lock.withLock { locked = newValue } }
    }

    public func isScreenLocked() -> Bool { isLocked }
}
