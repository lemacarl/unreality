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
/// Starts unlocked: a lock that began before this object existed is left to
/// the session flag. A missed unlock notification keeps capture stopped
/// (fail closed) until the next unlock or relaunch.
public final class LockNotificationSource: ScreenLockSource, @unchecked Sendable {
    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")
    static let screenSaverStartedName = Notification.Name("com.apple.screensaver.didstart")
    static let screenSaverStoppedName = Notification.Name("com.apple.screensaver.didstop")

    private let center: NotificationCenter
    private let lock = NSLock()
    // Guarded by `lock`.
    private var locked = false
    private var screenSaverRunning = false
    private var observers: [any NSObjectProtocol] = []

    /// - Parameter center: the distributed notification center; tests pass
    ///   their own.
    public init(center: NotificationCenter = DistributedNotificationCenter.default()) {
        self.center = center
        let updates: [(Notification.Name, @Sendable (LockNotificationSource) -> Void)] = [
            (Self.lockedName, { $0.set(locked: true) }),
            (Self.unlockedName, { $0.set(locked: false) }),
            (Self.screenSaverStartedName, { $0.set(screenSaver: true) }),
            (Self.screenSaverStoppedName, { $0.set(screenSaver: false) })
        ]
        let tokens = updates.map { name, update in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                if let self { update(self) }
            }
        }
        lock.withLock { observers = tokens }
    }

    deinit {
        for observer in observers { center.removeObserver(observer) }
    }

    public func isScreenLocked() -> Bool {
        lock.withLock { locked || screenSaverRunning }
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

    public func isScreenLocked() -> Bool {
        guard let bundleID = frontmostBundleID()?.lowercased() else { return false }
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
