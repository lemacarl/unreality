import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("System lock signals (#119)")
struct SystemLockSignalsTests {
    @Test("lock and unlock notifications latch the lock, independently of the session flag")
    func lockNotifications() {
        let center = NotificationCenter()
        let source = LockNotificationSource(center: center)
        #expect(!source.isScreenLocked())
        center.post(name: LockNotificationSource.lockedName, object: nil)
        #expect(source.isScreenLocked())
        center.post(name: LockNotificationSource.lockedName, object: nil)
        #expect(source.isScreenLocked())
        center.post(name: LockNotificationSource.unlockedName, object: nil)
        #expect(!source.isScreenLocked())
    }

    @Test("a running screen saver counts as locked until it stops, with or without a lock")
    func screenSaverNotifications() {
        let center = NotificationCenter()
        let source = LockNotificationSource(center: center)
        center.post(name: LockNotificationSource.screenSaverStartedName, object: nil)
        #expect(source.isScreenLocked())
        center.post(name: LockNotificationSource.lockedName, object: nil)
        center.post(name: LockNotificationSource.screenSaverStoppedName, object: nil)
        #expect(source.isScreenLocked(), "still locked after the screen saver stops")
        center.post(name: LockNotificationSource.unlockedName, object: nil)
        #expect(!source.isScreenLocked())
    }

    @Test("other notifications change nothing, and a released source stops observing")
    func otherNotifications() {
        let center = NotificationCenter()
        var source: LockNotificationSource? = LockNotificationSource(center: center)
        center.post(name: Notification.Name("com.example.other"), object: nil)
        #expect(source?.isScreenLocked() == false)
        source = nil
        center.post(name: LockNotificationSource.lockedName, object: nil) // must not crash
        #expect(source == nil)
    }

    @Test("the description shows no lock state")
    func redacted() {
        let center = NotificationCenter()
        let source = LockNotificationSource(center: center)
        center.post(name: LockNotificationSource.lockedName, object: nil)
        #expect(source.description == "LockNotificationSource")
        var dumped = ""
        dump(source, to: &dumped)
        #expect(!dumped.contains("true"))
    }

    @Test("the real distributed source reads without a permission")
    func realSources() {
        _ = LockNotificationSource().isScreenLocked()
        _ = DisplaySleepSource().isScreenLocked()
        _ = FrontmostSystemUISource().isScreenLocked()
        _ = AnyScreenLockSource.system().isScreenLocked()
    }

    @Test("a sleeping display counts as locked")
    func displaySleep() {
        #expect(DisplaySleepSource { true }.isScreenLocked())
        #expect(!DisplaySleepSource { false }.isScreenLocked())
    }

    @Test("the login window or screen saver in front counts as locked; other apps and none do not")
    func frontmostSystemUI() {
        #expect(FrontmostSystemUISource { "com.apple.loginwindow" }.isScreenLocked())
        #expect(FrontmostSystemUISource { "com.apple.ScreenSaver.Engine" }.isScreenLocked())
        #expect(FrontmostSystemUISource { "COM.APPLE.LOGINWINDOW" }.isScreenLocked())
        #expect(FrontmostSystemUISource { "com.apple.ScreenSaver.Engine.legacyScreenSaver" }.isScreenLocked())
        #expect(!FrontmostSystemUISource { "com.apple.finder" }.isScreenLocked())
        #expect(!FrontmostSystemUISource { nil }.isScreenLocked())
    }
}
