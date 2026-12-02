import Foundation
import Testing
import UnrealityCore

@Suite("AnyScreenLockSource (#119)")
struct AnyScreenLockSourceTests {
    @Test("locked when any source is locked, so one missing signal cannot unlock")
    func anyLocked() {
        let session = FakeScreenLockSource()
        let notifications = FakeScreenLockSource()
        let combined = AnyScreenLockSource([session, notifications])
        #expect(!combined.isScreenLocked())
        notifications.isLocked = true // the session flag was dropped by macOS
        #expect(combined.isScreenLocked())
        notifications.isLocked = false
        session.isLocked = true
        #expect(combined.isScreenLocked())
        #expect(!AnyScreenLockSource([]).isScreenLocked())
    }

    @Test("the gate skips with screenLocked when only the second signal reports a lock")
    func gateUsesSecondSignal() {
        let second = FakeScreenLockSource(locked: true)
        let gate = CaptureGate(
            power: FakePowerSource(), lock: AnyScreenLockSource([FakeScreenLockSource(), second]),
            idle: FakeIdleSource(clock: FakeTime()), settings: InMemorySettingsStore()
        )
        #expect(gate.blockingReason() == .screenLocked)
        second.isLocked = false
        #expect(gate.blockingReason() == nil)
    }

    @Test("the login window and the screen saver are never captured")
    func systemUIExcluded() {
        let exclusion = CaptureExclusion(blocklist: .empty)
        #expect(exclusion.excludes(bundleID: "com.apple.loginwindow"))
        #expect(exclusion.excludes(bundleID: "com.apple.ScreenSaver.Engine"))
        #expect(exclusion.excludes(bundleID: AppIdentity.bundleIdentifier))
        #expect(!exclusion.excludes(bundleID: "com.apple.finder"))
    }
}
