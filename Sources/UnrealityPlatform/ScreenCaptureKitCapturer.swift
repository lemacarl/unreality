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
/// - Every window of every app the ``CaptureExclusion`` excludes is left out
///   by the content filter (`SCContentFilter(display:excludingApplications:
///   exceptingWindows:)`), so it is not in the image even when visible behind
///   another window. The app list includes apps whose windows are off
///   screen, so a window that appears just before the capture is covered; an
///   app launched between listing the apps and the capture is not.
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
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first
            else { throw ScreenCaptureError.noDisplay }
            let excluded = content.applications.filter { exclusion.excludes(bundleID: $0.bundleIdentifier) }
            let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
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
