import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import UnrealityCore

/// A screenshot as a `CGImage`, for OCR (#25), thumbnails (#26) and
/// duplicate-frame luminance (#24). `CGImage` is immutable, so sharing it
/// across threads is safe. Its description shows only its size: the image's
/// colour space can name the display.
public struct ScreenshotImage: CapturedImage, @unchecked Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let cgImage: CGImage

    public init(_ cgImage: CGImage) {
        self.cgImage = cgImage
    }

    public var pixelWidth: Int { cgImage.width }
    public var pixelHeight: Int { cgImage.height }

    public var description: String { "ScreenshotImage(\(pixelWidth)x\(pixelHeight))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The real ``ScreenCapturer``: one still image of the main display through
/// ScreenCaptureKit's `SCScreenshotManager` (macOS 14), without the cursor;
/// if the main display is not available it captures nothing (`.noDisplay`).
///
/// - Permission is read with `CGPreflightScreenCaptureAccess`, which never
///   prompts; only ``requestPermission()`` calls `CGRequestScreenCaptureAccess`.
///   ``capture(excluding:)`` checks the permission first and throws
///   `.permissionDenied` without touching ScreenCaptureKit, because asking
///   it for shareable content without a grant shows the system prompt. Once
///   ScreenCaptureKit refuses a capture, the permission reads `notGranted`
///   and nothing is asked again until ``requestPermission()``,
///   ``resetRefusal()`` (both explicit user actions) or relaunch, because
///   macOS can keep reporting a revoked grant as present.
/// - Fresh shareable content is fetched for every capture, and the content
///   filter is an include-list (`SCContentFilter(display:including:)`) of
///   the on-screen windows whose owning app is allowed: every window of an
///   app the ``CaptureExclusion`` excludes, of Unreality's own process
///   (also when run without its bundle ID), and every window without an
///   owning app is left out, even when visible behind another window. A
///   window that opens after the list was fetched is not in the image
///   either (fail closed); the desktop wallpaper is not captured.
/// - The image is the display's full pixel size. It is returned, never
///   written anywhere.
public struct ScreenCaptureKitCapturer: ScreenCapturer {
    private let clock: any WallClock
    private let preflight: @Sendable () -> Bool
    private let request: @Sendable () -> Bool
    /// Set when ScreenCaptureKit refused a capture although the preflight
    /// said granted (macOS can report a revoked grant until relaunch). From
    /// then on the preflight is not trusted and ScreenCaptureKit is not asked
    /// again (that request could prompt) until ``requestPermission()``.
    let refused = RefusalLatch()

    public init(clock: any WallClock = SystemClock()) {
        self.init(
            clock: clock,
            preflight: { CGPreflightScreenCaptureAccess() },
            request: { CGRequestScreenCaptureAccess() }
        )
    }

    init(clock: any WallClock, preflight: @escaping @Sendable () -> Bool, request: @escaping @Sendable () -> Bool) {
        self.clock = clock
        self.preflight = preflight
        self.request = request
    }

    public func permission() -> ScreenCapturePermission {
        !refused.isSet && preflight() ? .granted : .notGranted
    }

    @discardableResult
    public func requestPermission() -> ScreenCapturePermission {
        refused.clear()
        return request() ? .granted : .notGranted
    }

    /// Trusts the preflight again without prompting (#29), for when the user
    /// goes to System Settings to turn Screen Recording back on. If the grant
    /// is still off but the preflight says granted, the next capture asks
    /// ScreenCaptureKit, is refused, and sets the latch again.
    public func resetRefusal() {
        refused.clear()
    }

    public func capture(excluding exclusion: CaptureExclusion) async throws(ScreenCaptureError) -> CapturedFrame {
        guard permission() == .granted else { throw .permissionDenied }
        let image: CGImage
        let capturedAt: Date
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            // The main display only; never fall back to another one.
            guard let display = content.displays.first(where: { $0.displayID == mainID }) else {
                throw ScreenCaptureError.noDisplay
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let allowed = content.windows.filter { window in
                let app = window.owningApplication
                return Self.allows(bundleID: app?.bundleIdentifier, processID: app?.processID, ownPID: ownPID,
                                   exclusion: exclusion)
            }
            let filter = SCContentFilter(display: display, including: allowed)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int((filter.contentRect.width * scale).rounded())
            configuration.height = Int((filter.contentRect.height * scale).rounded())
            configuration.showsCursor = false
            capturedAt = clock.now()
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            let mapped = Self.map(error)
            if mapped == .permissionDenied { refused.set() }
            throw mapped
        }
        return CapturedFrame(capturedAt: capturedAt, image: ScreenshotImage(image))
    }

    /// Whether a window of this app may be in the image. A window without an
    /// owning app (`nil` process ID) never is.
    static func allows(bundleID: String?, processID: pid_t?, ownPID: pid_t, exclusion: CaptureExclusion) -> Bool {
        guard let processID else { return false }
        return processID != ownPID && !exclusion.excludes(bundleID: bundleID)
    }

    /// Maps a ScreenCaptureKit error to its domain and code only (no
    /// localised text). A refused or revoked grant is `.permissionDenied`.
    static func map(_ error: any Error) -> ScreenCaptureError {
        if let error = error as? ScreenCaptureError { return error }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
            return .permissionDenied
        }
        return .failed(domain: nsError.domain, code: nsError.code)
    }
}

/// A thread-safe flag.
final class RefusalLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    func clear() { lock.withLock { value = false } }
}
