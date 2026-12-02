@preconcurrency import AVFoundation
import Foundation
import UnrealityCore

/// One presence check on the built-in camera (#31): opens it, drops the
/// warm-up frames unread, asks Vision about the next frame inside the
/// capture callback and releases the camera before answering. Only the
/// yes/no answer leaves the callback; the frame is never kept.
///
/// The first of these ends a check, once: the analysed frame, the timeout,
/// task cancellation, a capture error. The camera is released (session
/// stopped, input and output removed) on the session queue before the
/// caller is resumed, so a check never returns with the camera on.
final class CameraFrameProbe: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    typealias Answer = Result<Bool, FaceDetectionError>

    /// Created in ``open()`` once the gates pass, so a check that ends early
    /// never touches AVFoundation's capture stack. Only used on `sessionQueue`.
    private var session: AVCaptureSession?
    private let sessionQueue = DispatchQueue(label: "com.lemacarl.unreality.camera.session")
    private let frameQueue = DispatchQueue(label: "com.lemacarl.unreality.camera.frames")
    private let warmUpFrames: Int
    private let lock = NSLock()
    // Guarded by `lock`.
    private var answer: Answer?
    private var continuation: CheckedContinuation<Answer, Never>?
    private var framesSeen = 0
    private var analysing = false
    private var errorObserver: (any NSObjectProtocol)?

    private init(warmUpFrames: Int) {
        self.warmUpFrames = max(0, warmUpFrames)
    }

    static func run(warmUpFrames: Int, timeout: TimeInterval) async -> Answer {
        let probe = CameraFrameProbe(warmUpFrames: warmUpFrames)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                probe.start(continuation, timeout: timeout)
            }
        } onCancel: {
            probe.finish(.failure(.cameraUnavailable))
        }
    }

    private func start(_ continuation: CheckedContinuation<Answer, Never>, timeout: TimeInterval) {
        // Cancelled before the continuation existed: answer without opening the camera.
        let early: Answer? = lock.withLock {
            if let answer { return answer }
            self.continuation = continuation
            return nil
        }
        if let early {
            continuation.resume(returning: early)
            return
        }
        // A timeout that fires while `startRunning()` is still blocking the
        // session queue releases the camera as soon as it returns.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(.failure(.cameraUnavailable))
        }
        sessionQueue.async { [self] in open() }
    }

    /// Runs on the session queue.
    private func open() {
        guard !isFinished else { return }
        // Defence in depth: the detector checked already, and a device input
        // created without a grant would prompt.
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            return finish(.failure(.permissionDenied))
        }
        guard let device = Self.builtInCamera() else { return finish(.failure(.noCamera)) }
        let session = AVCaptureSession()
        self.session = session
        do {
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            // The same pixel format on every Mac.
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: frameQueue)
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                return finish(.failure(.cameraUnavailable))
            }
            session.addInput(input)
            session.addOutput(output)
            // Small frames are enough for a face near the screen.
            if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
            session.commitConfiguration()
        } catch {
            return finish(.failure(AVFoundationFaceDetector.map(error)))
        }
        let observer = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
        ) { [self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            finish(.failure(error.map(AVFoundationFaceDetector.map) ?? .cameraUnavailable))
        }
        lock.withLock { errorObserver = observer }
        guard !isFinished else { return }
        session.startRunning()
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        // Warm-up frames are counted and dropped before their image is touched.
        let pastWarmUp: Bool = lock.withLock {
            guard answer == nil, !analysing else { return false }
            framesSeen += 1
            return framesSeen > warmUpFrames
        }
        guard pastWarmUp, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let analyse: Bool = lock.withLock {
            guard answer == nil, !analysing else { return false }
            analysing = true
            return true
        }
        guard analyse else { return }
        finish(AVFoundationFaceDetector.containsFace(in: pixelBuffer))
    }

    private var isFinished: Bool { lock.withLock { answer != nil } }

    /// Records the first answer, releases the camera, then resumes the caller.
    private func finish(_ result: Answer) {
        let first: Bool = lock.withLock {
            guard answer == nil else { return false }
            answer = result
            return true
        }
        guard first else { return }
        sessionQueue.async { [self] in
            if let session {
                session.stopRunning()
                for case let output as AVCaptureVideoDataOutput in session.outputs {
                    output.setSampleBufferDelegate(nil, queue: nil)
                }
                session.inputs.forEach(session.removeInput)
                session.outputs.forEach(session.removeOutput)
                self.session = nil
            }
            let (observer, waiting) = lock.withLock {
                defer { errorObserver = nil; continuation = nil }
                return (errorObserver, continuation)
            }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            waiting?.resume(returning: result)
        }
    }

    /// The Mac's own camera: never Continuity, external or virtual cameras.
    static func builtInCamera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices.first { $0.isConnected && !$0.isContinuityCamera }
    }
}
