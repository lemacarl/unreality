import Foundation

/// Whether macOS lets this app record the screen (System Settings > Privacy
/// & Security > Screen Recording). macOS does not say whether the user was
/// never asked or said no, so both read as `notGranted`.
public enum ScreenCapturePermission: String, Sendable, Equatable, CaseIterable {
    case granted
    case notGranted
}

/// Screen Recording as the app shows it (#29). macOS 15 and later ask about
/// once a month whether an app may keep recording the screen, so a grant can
/// go away while Unreality runs; that is told apart from never having it.
public enum ScreenRecordingAccess: String, Sendable, Equatable, CaseIterable {
    case granted
    /// Not granted, and not granted at any point since launch.
    case notGranted
    /// Granted earlier since launch, and now off: screenshots are paused
    /// until it is turned back on.
    case lost
}

/// Why a capture failed. Carries no image data or window names, so it is
/// safe to log.
public enum ScreenCaptureError: Error, Sendable, Equatable {
    /// Screen Recording is not granted (or was revoked). Nothing was captured.
    case permissionDenied
    /// No display to capture.
    case noDisplay
    /// Any other failure, by the error's domain and code only.
    case failed(domain: String, code: Int)
}

/// Which apps' windows a capture must leave out (#23). Evaluated by the
/// capturer for every running app, so an excluded app's windows are left
/// out of the image even when they are visible behind another window.
///
/// Fails closed: an app without a bundle ID cannot be matched against the
/// blocklist and is always left out, as are Unreality itself (its Timeline
/// and Settings windows), the login window and the screen saver.
public struct CaptureExclusion: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var blocklist: Blocklist
    /// Always left out, whatever the blocklist says.
    public var alwaysExcludedBundleIDs: Set<String>

    /// The login window (the lock screen and its shield) and the screen
    /// saver: never captured, so a lock the gate missed cannot be drawn into
    /// an image (#119).
    public static let systemUIBundleIDs: Set<String> = [
        "com.apple.loginwindow", "com.apple.ScreenSaver.Engine", "com.apple.ScreenSaver.Engine.legacyScreenSaver"
    ]

    public init(
        blocklist: Blocklist,
        alwaysExcludedBundleIDs: Set<String> = systemUIBundleIDs.union([AppIdentity.bundleIdentifier])
    ) {
        self.blocklist = blocklist
        self.alwaysExcludedBundleIDs = alwaysExcludedBundleIDs
    }

    /// Whether every window of the app with this bundle ID (`nil` or empty
    /// for none) must be left out of the capture. Whitespace around it is
    /// ignored; a blank ID counts as none.
    public func excludes(bundleID: String?) -> Bool {
        guard let bundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !bundleID.isEmpty else {
            return true
        }
        let lowered = bundleID.lowercased()
        if alwaysExcludedBundleIDs.contains(where: { $0.lowercased() == lowered }) { return true }
        return blocklist.excludes(bundleID: bundleID)
    }

    /// The user's blocklist is private too; only its size is shown.
    public var description: String {
        "CaptureExclusion(\(blocklist.bundleIDs.count + blocklist.bundleIDPrefixes.count) app entries)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A captured screen image. The platform layer wraps its native image type;
/// the core only needs its size. Duplicate-frame detection (#24) and OCR
/// (#25) add what they need to read.
public protocol CapturedImage: Sendable {
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
}

/// One screenshot, held in memory only. It can show anything on screen
/// that is not excluded, so it must never be logged; `description` and
/// `dump` show only the time and size.
public struct CapturedFrame: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public let capturedAt: Date
    public let image: any CapturedImage

    public init(capturedAt: Date, image: any CapturedImage) {
        self.capturedAt = capturedAt
        self.image = image
    }

    public var description: String {
        "CapturedFrame(capturedAt: \(capturedAt), \(image.pixelWidth)x\(image.pixelHeight))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Takes screenshots (#23). The real implementation uses ScreenCaptureKit
/// in UnrealityPlatform; ``FakeScreenCapturer`` is the test double.
///
/// Contract:
/// - ``permission()`` never shows a prompt. ``requestPermission()`` may, so
///   call it only from an explicit user action.
/// - ``capture(excluding:)`` never prompts: without permission it throws
///   ``ScreenCaptureError/permissionDenied`` and captures nothing. It leaves
///   out every window of every app the exclusion excludes.
/// - Frames are returned, never written anywhere.
public protocol ScreenCapturer: Sendable {
    /// The current Screen Recording permission. Never prompts.
    func permission() -> ScreenCapturePermission
    /// Asks macOS for Screen Recording permission (the system prompt, or
    /// nothing if the user already decided). Explicit user action only.
    @discardableResult
    func requestPermission() -> ScreenCapturePermission
    /// Trusts ``permission()`` again after a refusal, without prompting (#29).
    /// Explicit user action only, such as opening System Settings to turn
    /// Screen Recording back on: the next capture may then ask macOS again.
    func resetRefusal()
    /// Captures the screen without the windows of excluded apps.
    func capture(excluding exclusion: CaptureExclusion) async throws(ScreenCaptureError) -> CapturedFrame
}

/// Test double for ``ScreenCapturer``. Returns ``FakeImage`` frames dated
/// by `clock`, or throws ``nextError`` (once). Thread-safe.
public final class FakeScreenCapturer: ScreenCapturer, @unchecked Sendable {
    /// A blank image of a given size.
    public struct FakeImage: CapturedImage {
        public let pixelWidth: Int
        public let pixelHeight: Int

        public init(pixelWidth: Int, pixelHeight: Int) {
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
        }
    }

    private let clock: any WallClock
    private let lock = NSLock()
    // Guarded by `lock`.
    private var storedPermission: ScreenCapturePermission
    private var error: ScreenCaptureError?
    private var exclusionsSeen: [CaptureExclusion] = []
    private var requests = 0
    private var resets = 0
    private var during: (@Sendable () async -> Void)?
    private var storedImage: any CapturedImage = FakeImage(pixelWidth: 1440, pixelHeight: 900)

    public init(clock: any WallClock, permission: ScreenCapturePermission = .granted) {
        self.clock = clock
        storedPermission = permission
    }

    /// The permission state ``permission()`` reports, and whether captures succeed.
    public var permissionState: ScreenCapturePermission {
        get { lock.withLock { storedPermission } }
        set { lock.withLock { storedPermission = newValue } }
    }

    /// Thrown by the next capture instead of returning a frame.
    public var nextError: ScreenCaptureError? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    /// Runs inside every capture, before it returns, so a test can change
    /// state while a capture is in progress.
    public var whileCapturing: (@Sendable () async -> Void)? {
        get { lock.withLock { during } }
        set { lock.withLock { during = newValue } }
    }

    /// The image every successful capture returns (default a blank 1440x900 ``FakeImage``).
    public var image: any CapturedImage {
        get { lock.withLock { storedImage } }
        set { lock.withLock { storedImage = newValue } }
    }

    /// The exclusion passed to each capture call, in order.
    public var captures: [CaptureExclusion] { lock.withLock { exclusionsSeen } }
    /// How many times ``requestPermission()`` was called.
    public var permissionRequests: Int { lock.withLock { requests } }
    /// How many times ``resetRefusal()`` was called.
    public var refusalResets: Int { lock.withLock { resets } }

    public func permission() -> ScreenCapturePermission { permissionState }

    @discardableResult
    public func requestPermission() -> ScreenCapturePermission {
        lock.withLock {
            requests += 1
            return storedPermission
        }
    }

    public func resetRefusal() {
        lock.withLock { resets += 1 }
    }

    public func capture(excluding exclusion: CaptureExclusion) async throws(ScreenCaptureError) -> CapturedFrame {
        let (granted, error, during, image) = lock.withLock {
            exclusionsSeen.append(exclusion)
            defer { self.error = nil }
            return (storedPermission == .granted, self.error, self.during, storedImage)
        }
        await during?()
        guard granted else { throw .permissionDenied }
        if let error { throw error }
        return CapturedFrame(capturedAt: clock.now(), image: image)
    }
}
