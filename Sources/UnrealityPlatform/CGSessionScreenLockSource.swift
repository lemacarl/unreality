import CoreGraphics
import Foundation
import UnrealityCore

/// The real ``ScreenLockSource``: the current login session's state from
/// `CGSessionCopyCurrentDictionary`. Locked when the screen is locked
/// (`CGSSessionScreenIsLocked`, an undocumented but long-standing key), or
/// when the session is not on the console (fast user switching to another
/// user, or the login window). Fails closed: no session dictionary, or no
/// on-console value, counts as locked. Reads only session flags; needs no
/// permission. A screen saver without a lock is not a lock; idle gating
/// covers it once the idle threshold passes.
public struct CGSessionScreenLockSource: ScreenLockSource {
    /// `kCGSessionOnConsoleKey` (a `CFSTR` macro, not imported into Swift).
    static let onConsoleKey = "kCGSSessionOnConsoleKey"
    static let screenIsLockedKey = "CGSSessionScreenIsLocked"

    public init() {}

    public func isScreenLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return Self.isLocked(session)
    }

    /// The rule, separated for tests.
    static func isLocked(_ session: [String: Any]) -> Bool {
        guard session[onConsoleKey] as? Bool == true else { return true }
        return session[screenIsLockedKey] as? Bool ?? false
    }
}
