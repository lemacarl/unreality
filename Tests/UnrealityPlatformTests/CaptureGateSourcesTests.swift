import Foundation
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
        #expect(state.isLowPowerModeEnabled == ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    @Test("screen lock source reads without a permission")
    func lockReads() {
        _ = CGSessionScreenLockSource().isScreenLocked()
    }

    @Test("locked unless the session is on the console and not locked (fail closed)")
    func lockRule() {
        let onConsole = CGSessionScreenLockSource.onConsoleKey
        let locked = CGSessionScreenLockSource.screenIsLockedKey
        #expect(!CGSessionScreenLockSource.isLocked([onConsole: true]))
        #expect(!CGSessionScreenLockSource.isLocked([onConsole: true, locked: false]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: true, locked: true]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: false]))
        #expect(CGSessionScreenLockSource.isLocked([:]))
        #expect(CGSessionScreenLockSource.isLocked([onConsole: "yes"]))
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
        var locked = 0
        var unlocked = 0
        print("Lock the screen now, then unlock it.")
        for _ in 0..<30 {
            if source.isScreenLocked() { locked += 1 } else { unlocked += 1 }
            try await Task.sleep(for: .seconds(1))
        }
        let power = IOKitPowerSource().currentPowerState()
        print("Locked readings: \(locked), unlocked readings: \(unlocked)")
        print("On battery: \(power.isOnBattery), level: \(power.batteryLevel.map { String($0) } ?? "none"), "
            + "Low Power Mode: \(power.isLowPowerModeEnabled)")
        #expect(locked > 0)
        #expect(unlocked > 0)
    }
}
