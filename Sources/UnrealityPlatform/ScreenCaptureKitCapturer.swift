import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit
import UnrealityCore

/// A screenshot as a `CGImage`, for OCR (#25) and thumbnails (#26).
/// `CGImage` is immutable, so sharing it across threads is safe.
public struct ScreenshotImage: CapturedImage, @unchecked Sendable {
    public let cgImage: CGImage

    public init(_ cgImage: CGImage) {
        self.cgImage = cgImage
    }

    public var pixelWidth: Int { cgImage.width }
    public var pixelHeight: Int { cgImage.height }
}

/// The real ``ScreenCapturer``: one still image of the main display through
/// ScreenCaptureKit's `SCScreenshotManager` (macOS 14), without the cursor.
///
/// - Permission is read with `CGPreflightScreenCaptureAccess`, which never
///   prompts; only ``requestPermission()`` calls `CGRequestScreenCaptureAccess`.
///   ``capture(excluding:)`` checks the permission first and throws
///   `.permissionDenied` without touching ScreenCaptureKit, because asking
///   it for shareable content without a grant shows the system prompt.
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
        preflight() ? .granted : .notGranted
    }

    @discardableResult
    public func requestPermission() -> ScreenCapturePermission {
        request() ? .granted : .notGranted
    }

    public func capture(excluding exclusion: CaptureExclusion) async throws(ScreenCaptureError) -> CapturedFrame {
        guard preflight() else { throw .permissionDenied }
        let image: CGImage
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first
            else { throw ScreenCaptureError.noDisplay }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let allowed = content.windows.filter { window in
                guard let app = window.owningApplication else { return false }
                return Self.allows(bundleID: app.bundleIdentifier, processID: app.processID, ownPID: ownPID,
                                   exclusion: exclusion)
            }
            let filter = SCContentFilter(display: display, including: allowed)
            let configuration = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            configuration.width = Int((filter.contentRect.width * scale).rounded())
            configuration.height = Int((filter.contentRect.height * scale).rounded())
            configuration.showsCursor = false
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw Self.map(error)
        }
        return CapturedFrame(capturedAt: clock.now(), image: ScreenshotImage(image))
    }

    /// Whether a window of this app may be in the image.
    static func allows(bundleID: String, processID: pid_t, ownPID: pid_t, exclusion: CaptureExclusion) -> Bool {
        processID != ownPID && !exclusion.excludes(bundleID: bundleID)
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
