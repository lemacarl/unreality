import Foundation

/// Whether macOS lets this app use the camera (System Settings > Privacy &
/// Security > Camera). Unlike Screen Recording, macOS reports whether the
/// user was asked yet.
public enum CameraPermission: String, Sendable, Equatable, CaseIterable {
    /// Never asked. Only ``FaceDetector/requestPermission()`` asks.
    case notDetermined
    case granted
    /// The user said no. macOS does not ask again; the user must allow it
    /// in System Settings.
    case denied
    /// Blocked by a device policy (for example a configuration profile or
    /// Screen Time); the user cannot allow it.
    case restricted
}

/// Why a presence check failed. Carries no image data, so it is safe to log.
public enum FaceDetectionError: Error, Sendable, Equatable {
    /// Camera access is not granted (or was revoked). The camera was not
    /// opened.
    case permissionDenied
    /// No camera is connected (for example a Mac mini without one, or a
    /// laptop with its lid closed on an external display).
    case noCamera
    /// A camera exists but could not be opened (for example another app
    /// holds it exclusively, a check is already running, or no usable frame
    /// arrived in time).
    case cameraUnavailable
    /// Any other failure, by the underlying error's `domain` and `code`
    /// only (never its message or user info).
    case failed(domain: String, code: Int)
}

/// The result of one presence check (#30): whether at least one face was
/// in view, and when. This is everything a presence check yields and
/// everything that may be stored: no image, face position, size, landmarks,
/// count or identity. A face is not necessarily the user's.
///
/// A failed check produces no sample: "unknown" is the absence of a sample,
/// never `isPresent == false`.
public struct PresenceSample: Sendable, Hashable {
    /// When the check started (the detector's clock when it was asked), not
    /// when the analysed frame arrived, which is at most a few seconds later.
    public let sampledAt: Date
    /// Whether at least one face was detected in the analysed frame.
    public let isPresent: Bool

    public init(sampledAt: Date, isPresent: Bool) {
        self.sampledAt = sampledAt
        self.isPresent = isPresent
    }
}

/// Checks whether someone is in front of the Mac (#30). The real
/// implementation (#31, AVFoundation and Vision in UnrealityPlatform)
/// analyses a single camera frame per call; ``FakeFaceDetector`` is the test double.
/// When to check is the presence scheduler's job (#32).
///
/// Contract:
/// - ``permission()`` never shows a prompt. ``requestPermission()`` may, so
///   call it only from an explicit user action.
/// - ``detectPresence()`` never prompts: without permission it throws
///   ``FaceDetectionError/permissionDenied`` and does not open the camera.
/// - Each call opens the camera, drops the frames delivered while it warms
///   up unread, runs face detection on this Mac on at most one frame, and
///   releases the camera before returning, whether it succeeds, fails or
///   its task is cancelled. The camera is never kept open between calls.
/// - A call is bounded in time: if no usable frame arrives within a few
///   seconds, the camera is released and the call throws
///   ``FaceDetectionError/cameraUnavailable``.
/// - One call at a time: a call made while another is running throws
///   ``FaceDetectionError/cameraUnavailable`` without opening the camera
///   (or waits for it), so the camera is never opened twice at once.
/// - The frame, and anything derived from it other than the yes/no flag
///   (face count, positions, sizes, confidences, landmarks, image
///   quality), never leaves the implementation: it is never returned,
///   written to disk, logged or sent anywhere, and is discarded as soon as
///   detection finishes. The only output is a ``PresenceSample``. The
///   detector does not log a check's result either; errors are logged by
///   domain and code only.
/// - Errors carry no image data and nothing derived from the frame.
/// - If the calling task is already cancelled when the call starts, it
///   throws ``FaceDetectionError/cameraUnavailable`` without opening the
///   camera. ``FakeFaceDetector`` ignores cancellation, so callers' own
///   checks stay visible in tests.
/// - If the calling task is cancelled, the implementation should release
///   the camera promptly and throw ``FaceDetectionError/cameraUnavailable``.
///   Either way, a caller that paused or stopped meanwhile must drop any
///   result.
public protocol FaceDetector: Sendable {
    /// The current camera permission. Never prompts.
    func permission() -> CameraPermission
    /// Asks macOS for camera access (the system prompt if the user was never
    /// asked, otherwise nothing). Explicit user action only.
    @discardableResult
    func requestPermission() async -> CameraPermission
    /// Checks one camera frame (after warm-up frames are dropped), reports
    /// whether a face was in it, and discards the frame.
    func detectPresence() async throws(FaceDetectionError) -> PresenceSample
}

/// Test double for ``FaceDetector``. Reports ``isPresent`` dated by `clock`
/// at the start of each check, or throws ``nextError`` (once). Refuses a
/// check while another runs, like the real one. Ignores cancellation.
/// Thread-safe.
public final class FakeFaceDetector: FaceDetector, @unchecked Sendable {
    private let clock: any WallClock
    private let lock = NSLock()
    // Guarded by `lock`.
    private var storedPermission: CameraPermission
    private var onRequest: CameraPermission
    private var present: Bool
    private var error: FaceDetectionError?
    private var during: (@Sendable () async -> Void)?
    private var opened: [Date] = []
    private var openNow = 0
    private var requests = 0

    /// - Parameters:
    ///   - permission: the starting permission state.
    ///   - permissionOnRequest: what a request turns `notDetermined` into
    ///     (the user's answer to the prompt).
    ///   - isPresent: what each successful check reports.
    public init(
        clock: any WallClock,
        permission: CameraPermission = .granted,
        permissionOnRequest: CameraPermission = .granted,
        isPresent: Bool = true
    ) {
        self.clock = clock
        storedPermission = permission
        onRequest = permissionOnRequest
        present = isPresent
    }

    /// The permission state ``permission()`` reports; checks succeed only
    /// when it is `granted`.
    public var permissionState: CameraPermission {
        get { lock.withLock { storedPermission } }
        set { lock.withLock { storedPermission = newValue } }
    }

    /// What ``requestPermission()`` turns `notDetermined` into. `denied`
    /// and `restricted` never change on request, as on macOS.
    public var permissionOnRequest: CameraPermission {
        get { lock.withLock { onRequest } }
        set { lock.withLock { onRequest = newValue } }
    }

    /// Reported by every successful check.
    public var isPresent: Bool {
        get { lock.withLock { present } }
        set { lock.withLock { present = newValue } }
    }

    /// Thrown by the next check that passes the permission gate, instead of
    /// returning a sample. That check is still listed in ``cameraOpenings``.
    /// A check refused for missing permission or overlap leaves it set.
    public var nextError: FaceDetectionError? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    /// Runs inside every check while the camera counts as open, so a test
    /// can change state while a check is in progress.
    public var whileDetecting: (@Sendable () async -> Void)? {
        get { lock.withLock { during } }
        set { lock.withLock { during = newValue } }
    }

    /// The clock time of each check that tried to open the camera (passed
    /// the permission gate and did not overlap another), in order, whether
    /// or not it then failed. Checks refused for missing permission or
    /// overlap are not listed.
    public var cameraOpenings: [Date] { lock.withLock { opened } }
    /// Whether a check holds the camera right now.
    public var isCameraOpen: Bool { lock.withLock { openNow > 0 } }
    /// How many times ``requestPermission()`` was called.
    public var permissionRequests: Int { lock.withLock { requests } }

    public func permission() -> CameraPermission { permissionState }

    @discardableResult
    public func requestPermission() async -> CameraPermission {
        lock.withLock {
            requests += 1
            if storedPermission == .notDetermined { storedPermission = onRequest }
            return storedPermission
        }
    }

    public func detectPresence() async throws(FaceDetectionError) -> PresenceSample {
        let now = clock.now()
        let refusal: FaceDetectionError? = lock.withLock {
            guard storedPermission == .granted else { return .permissionDenied }
            guard openNow == 0 else { return .cameraUnavailable }
            opened.append(now)
            openNow += 1
            return nil
        }
        if let refusal { throw refusal }
        let during = lock.withLock { self.during }
        await during?()
        let (error, present) = lock.withLock {
            openNow -= 1
            defer { self.error = nil }
            return (self.error, self.present)
        }
        if let error { throw error }
        return PresenceSample(sampledAt: now, isPresent: present)
    }
}
