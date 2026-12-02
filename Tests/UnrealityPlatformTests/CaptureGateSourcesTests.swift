import Foundation
import IOKit.ps
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("Capture gate sources")
struct CaptureGateSourcesTests {
    @Test("power source reads without a permission and keeps the level in range")
    func power() {
        let state = IOKitPowerSource().currentPowerState()
        if let level = state.batteryLevel {
            #expect((0...1).contains(level))
        }
    }

    private static func battery(
        _ current: Any?, _ maximum: Any?, type: String = kIOPSInternalBatteryType
    ) -> [String: Any] {
        var description: [String: Any] = [kIOPSTypeKey: type]
        description[kIOPSCurrentCapacityKey] = current
        description[kIOPSMaxCapacityKey] = maximum
        return description
    }

    @Test("power state from IOKit descriptions: providing source, internal battery level, Low Power Mode")
    func powerRule() {
        let state = IOKitPowerSource.state
        #expect(state(kIOPSBatteryPowerValue, [Self.battery(50, 100)], false)
            == PowerState(isOnBattery: true, batteryLevel: 0.5, isLowPowerModeEnabled: false))
        #expect(state(kIOPSACPowerValue, [Self.battery(50, 100)], true)
            == PowerState(isOnBattery: false, batteryLevel: 0.5, isLowPowerModeEnabled: true))
        #expect(state(nil, [], false) == .externalPower)
        #expect(state("UPS Power", [Self.battery(10, 100, type: kIOPSUPSType)], false) == .externalPower)
        let ups = Self.battery(10, 100, type: kIOPSUPSType)
        #expect(state(kIOPSBatteryPowerValue, [ups, Self.battery(80, 100)], false).batteryLevel == 0.8)
        #expect(state(kIOPSBatteryPowerValue, [Self.battery(50, nil)], false).batteryLevel == nil)
        #expect(state(kIOPSBatteryPowerValue, [Self.battery(50, 0)], false).batteryLevel == nil)
        #expect(state(kIOPSBatteryPowerValue, [Self.battery("50", 100)], false).batteryLevel == nil)
        #expect(state(kIOPSBatteryPowerValue, [Self.battery(120, 100)], false).batteryLevel == 1)
    }

    @Test("screen lock source reads without a permission")
    func lockReads() {
        _ = CGSessionScreenLockSource().isScreenLocked()
    }

    @Test("not on the console, or no readable on-console flag, counts as locked (fail closed)")
    func lockRuleOnConsole() {
        let onConsole = CGSessionScreenLockSource.onConsoleKey
        let locked = CGSessionScreenLockSource.screenIsLockedKey
        #expect(CGSessionScreenLockSource.isLocked([onConsole: true, locked: true]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: false]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: false, locked: false]))
        #expect(CGSessionScreenLockSource.isLocked([:]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: "yes"]))
    }

    @Test("on the console, a missing or unreadable lock flag reads as unlocked (macOS removes it on unlock)")
    func lockRuleMissingFlag() {
        let onConsole = CGSessionScreenLockSource.onConsoleKey
        let locked = CGSessionScreenLockSource.screenIsLockedKey
        #expect(!CGSessionScreenLockSource.isLocked([onConsole: true]))
        #expect(!CGSessionScreenLockSource.isLocked([onConsole: true, locked: false]))
        #expect(!CGSessionScreenLockSource.isLocked([onConsole: true, locked: "1"]))
    }
}

/// Opt-in: lock the screen (Control-Command-Q) and unlock it while this runs.
/// Prints only counts and power figures, never anything on screen.
@Suite(
    "Capture gate sources integration (manual, UNREALITY_GATE_TESTS=1)",
    .enabled(if: ProcessInfo.processInfo.environment["UNREALITY_GATE_TESTS"] == "1")
)
struct CaptureGateSourcesIntegrationTests {
    @Test("sees the screen lock and unlock within 30 seconds")
    func lockAndUnlock() async throws {
        let source = CGSessionScreenLockSource()
        let notifications = LockNotificationSource()
        let system = AnyScreenLockSource.system()
        var locked = 0
        var unlocked = 0
        var notified = 0
        var combined = 0
        print("Lock the screen now, then unlock it.")
        for _ in 0..<30 {
            if source.isScreenLocked() { locked += 1 } else { unlocked += 1 }
            if notifications.isScreenLocked() { notified += 1 }
            if system.isScreenLocked() { combined += 1 }
            try await Task.sleep(for: .seconds(1))
        }
        let power = IOKitPowerSource().currentPowerState()
        print("Locked readings: \(locked), unlocked readings: \(unlocked)")
        // Distributed notifications need a running main run loop, which a test runner may not have.
        print("Notification lock readings: \(notified), combined lock readings: \(combined)")
        print("On battery: \(power.isOnBattery), level: \(power.batteryLevel.map { String($0) } ?? "none"), "
            + "Low Power Mode: \(power.isLowPowerModeEnabled)")
        #expect(locked > 0)
        #expect(unlocked > 0)
    }
}
