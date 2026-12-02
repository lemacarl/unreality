@preconcurrency import AVFoundation
import Foundation
import UnrealityCore
import Vision

/// The real ``FaceDetector`` (#31): one frame from the built-in camera
/// through AVFoundation, checked for faces with Vision's
/// `VNDetectFaceRectanglesRequest` on this Mac, then discarded.
///
/// - Permission is read with `AVCaptureDevice.authorizationStatus(for:)`,
///   which never prompts; only ``requestPermission()`` calls
///   `requestAccess(for:)`. ``detectPresence()`` checks the permission
///   before the probe and its capture session exist, and the probe checks
///   it again before creating the device input (creating one while the
///   status is `notDetermined` would show the prompt).
/// - Camera: the built-in camera only (`builtInWideAngleCamera`, never a
///   Continuity Camera iPhone, an external webcam or a virtual camera, which
///   can feed screen content). Without one, a check throws `noCamera`.
/// - Each check opens the camera, drops ``defaultWarmUpFrames`` frames
///   unread while exposure settles, runs Vision on the next frame only and
///   releases the camera before returning. It gives up after
///   ``defaultTimeout`` seconds (`cameraUnavailable`), or as soon as
///   AVFoundation finishes starting the camera if that takes longer.
///   Cancelling the calling task releases the camera the same way; a task
///   already cancelled never opens it.
/// - One check at a time, process-wide: an overlapping call throws
///   `cameraUnavailable` without opening the camera.
/// - The frame stays inside the capture callback: only the yes/no answer
///   leaves it. Nothing is logged, written or sent; errors keep only their
///   domain and code. `VNDetectFaceRectanglesRequest.revision` is not
///   pinned, so results can change between macOS versions.
public struct AVFoundationFaceDetector: FaceDetector {
    /// Runs one check after the permission gate: the yes/no answer or why it failed.
    typealias Probe = @Sendable () async -> Result<Bool, FaceDetectionError>

    /// Frames dropped while the camera warms up (about half a second at 30 fps).
    public static let defaultWarmUpFrames = 15
    /// How long a check may take before the camera is released.
    public static let defaultTimeout: TimeInterval = 5

    private let clock: any WallClock
    private let status: @Sendable () -> AVAuthorizationStatus
    private let request: @Sendable () async -> Void
    private let probe: Probe
    private let exclusivity: CheckExclusivity

    public init(
        clock: any WallClock = SystemClock(),
        warmUpFrames: Int = Self.defaultWarmUpFrames,
        timeout: TimeInterval = Self.defaultTimeout
    ) {
        self.init(
            clock: clock,
            status: { AVCaptureDevice.authorizationStatus(for: .video) },
            request: { _ = await AVCaptureDevice.requestAccess(for: .video) },
            probe: { await CameraFrameProbe.run(warmUpFrames: warmUpFrames, timeout: timeout) },
            exclusivity: .shared
        )
    }

    init(
        clock: any WallClock,
        status: @escaping @Sendable () -> AVAuthorizationStatus,
        request: @escaping @Sendable () async -> Void,
        probe: @escaping Probe,
        exclusivity: CheckExclusivity
    ) {
        self.clock = clock
        self.status = status
        self.request = request
        self.probe = probe
        self.exclusivity = exclusivity
    }

    public func permission() -> CameraPermission { Self.map(status()) }

    @discardableResult
    public func requestPermission() async -> CameraPermission {
        if permission() == .notDetermined { await request() }
        // `requestAccess` answers with a Bool; re-read the full state.
        return permission()
    }

    public func detectPresence() async throws(FaceDetectionError) -> PresenceSample {
        let startedAt = clock.now()
        guard !Task.isCancelled else { throw .cameraUnavailable }
        guard permission() == .granted else { throw .permissionDenied }
        guard exclusivity.begin() else { throw .cameraUnavailable }
        defer { exclusivity.end() }
        let present = try await probe().get()
        return PresenceSample(sampledAt: startedAt, isPresent: present)
    }

    static func map(_ status: AVAuthorizationStatus) -> CameraPermission {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }

    /// `AVErrorApplicationIsNotAuthorizedToUseDevice` (macOS): access was
    /// revoked after the permission check.
    static let notAuthorizedCode = -11_852

    /// Maps an AVFoundation or Vision error to its domain and code only (no
    /// localised text).
    static func map(_ error: any Error) -> FaceDetectionError {
        let nsError = error as NSError
        if nsError.domain == AVFoundationErrorDomain {
            switch nsError.code {
            case notAuthorizedCode: return .permissionDenied
            case AVError.Code.deviceNotConnected.rawValue: return .noCamera
            case AVError.Code.deviceInUseByAnotherApplication.rawValue: return .cameraUnavailable
            default: break
            }
        }
        return .failed(domain: nsError.domain, code: nsError.code)
    }

    /// Whether Vision finds at least one face in the frame. The frame is not
    /// kept; only the answer is returned.
    static func containsFace(in pixelBuffer: CVPixelBuffer) -> Result<Bool, FaceDetectionError> {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return .failure(map(error))
        }
        return .success(!(request.results ?? []).isEmpty)
    }
}

/// Lets one presence check run at a time. Thread-safe.
final class CheckExclusivity: @unchecked Sendable {
    /// Shared by every real detector in the process.
    static let shared = CheckExclusivity()
    private let lock = NSLock()
    private var running = false

    /// Claims the camera; false while another check holds it.
    func begin() -> Bool {
        lock.withLock {
            guard !running else { return false }
            running = true
            return true
        }
    }

    func end() { lock.withLock { running = false } }
}

/// The real ``CameraUsageSource`` (#31): whether **any** camera (built-in,
/// external, Continuity or Desk View) is in use by another app, read from
/// `AVCaptureDevice.isInUseByAnotherApplication`. It never opens a camera
/// and never prompts. AVFoundation reports a plain Bool per device with no
/// "unknown" state, so there is no cannot-tell case to fail closed on; a
/// camera macOS does not list (none connected) cannot be in use.
public struct AVFoundationCameraUsageSource: CameraUsageSource {
    private let readings: @Sendable () -> [Bool]

    public init() {
        self.init {
            AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
                mediaType: .video, position: .unspecified
            ).devices.map(\.isInUseByAnotherApplication)
        }
    }

    init(readings: @escaping @Sendable () -> [Bool]) {
        self.readings = readings
    }

    public func isCameraInUseByAnotherApplication() -> Bool {
        readings().contains(true)
    }
}
