import AppKit
import CoreGraphics
import Foundation
import UnrealityCore

/// A second lock signal, independent of the session flag read by
/// ``CGSessionScreenLockSource`` (#119): macOS's distributed
/// `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` notifications,
/// and `com.apple.screensaver.didstart` / `didstop` for a screen saver
/// (with or without a password), latched as they arrive. Notifications
/// carry no user data that is read here; only their names are observed.
///
/// Registered with `.deliverImmediately`, so the notifications arrive while
/// Unreality (a menu-bar app, rarely active) is in the background; AppKit
/// would otherwise hold them until the app is next activated.
///
/// Starts unlocked: a lock that began before this object existed is left to
/// the session flag. A missed unlock notification keeps capture stopped
/// (fail closed) until the next unlock or relaunch. `dump` shows no state.
public final class LockNotificationSource: NSObject, ScreenLockSource, CustomReflectable, @unchecked Sendable {
    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")
    static let screenSaverStartedName = Notification.Name("com.apple.screensaver.didstart")
    static let screenSaverStoppedName = Notification.Name("com.apple.screensaver.didstop")

    private let center: NotificationCenter
    private let lock = NSLock()
    // Guarded by `lock`.
    private var locked = false
    private var screenSaverRunning = false

    /// - Parameter center: the distributed notification center; tests pass
    ///   their own.
    public init(center: NotificationCenter = DistributedNotificationCenter.default()) {
        self.center = center
        super.init()
        let names = [Self.lockedName, Self.unlockedName, Self.screenSaverStartedName, Self.screenSaverStoppedName]
        for name in names {
            if let distributed = center as? DistributedNotificationCenter {
                distributed.addObserver(
                    self, selector: #selector(received(_:)), name: name, object: nil,
                    suspensionBehavior: .deliverImmediately
                )
            } else {
                center.addObserver(self, selector: #selector(received(_:)), name: name, object: nil)
            }
        }
    }

    deinit {
        center.removeObserver(self)
    }

    public func isScreenLocked() -> Bool {
        lock.withLock { locked || screenSaverRunning }
    }

    override public var description: String { "LockNotificationSource" }
    override public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }

    @objc private func received(_ notification: Notification) {
        switch notification.name {
        case Self.lockedName: set(locked: true)
        case Self.unlockedName: set(locked: false)
        case Self.screenSaverStartedName: set(screenSaver: true)
        case Self.screenSaverStoppedName: set(screenSaver: false)
        default: break
        }
    }

    private func set(locked value: Bool) {
        lock.withLock { locked = value }
    }

    private func set(screenSaver value: Bool) {
        lock.withLock { screenSaverRunning = value }
    }
}

/// Counts as locked while the main display is asleep (`CGDisplayIsAsleep`,
/// documented, no permission), including dark wake and Power Nap (#119).
public struct DisplaySleepSource: ScreenLockSource {
    private let isAsleep: @Sendable () -> Bool

    public init() {
        self.init { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    }

    init(isAsleep: @escaping @Sendable () -> Bool) {
        self.isAsleep = isAsleep
    }

    public func isScreenLocked() -> Bool { isAsleep() }
}

/// Counts as locked while the login window or the screen saver is the
/// frontmost app (#119). Reads only the frontmost app's bundle ID.
public struct FrontmostSystemUISource: ScreenLockSource {
    private let frontmostBundleID: @Sendable () -> String?

    public init() {
        self.init { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    }

    init(frontmostBundleID: @escaping @Sendable () -> String?) {
        self.frontmostBundleID = frontmostBundleID
    }

    /// Exact system UI IDs, plus anything under the screen saver's ID
    /// (third-party savers run in a differently named host).
    public func isScreenLocked() -> Bool {
        guard let bundleID = frontmostBundleID()?.lowercased() else { return false }
        if bundleID.hasPrefix("com.apple.screensaver.") { return true }
        return CaptureExclusion.systemUIBundleIDs.contains { $0.lowercased() == bundleID }
    }
}

extension AnyScreenLockSource {
    /// Every lock signal the app uses for capture gating (#28, #119): the
    /// session flags, the lock and screen-saver notifications, the display
    /// asleep, and the login window or screen saver in front. Keep the
    /// returned value for the app's lifetime: the notification source only
    /// sees notifications posted while it exists.
    public static func system() -> AnyScreenLockSource {
        AnyScreenLockSource([
            CGSessionScreenLockSource(), LockNotificationSource(), DisplaySleepSource(), FrontmostSystemUISource()
        ])
    }
}
