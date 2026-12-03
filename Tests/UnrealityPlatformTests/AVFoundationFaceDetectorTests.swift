import AVFoundation
import CoreVideo
import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("AVFoundationFaceDetector")
struct AVFoundationFaceDetectorTests {
    /// Counts calls and can hold a probe open until released. Thread-safe.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var gate: CheckedContinuation<Void, Never>?
        private var started: CheckedContinuation<Void, Never>?
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }

        /// Called by a holding probe: signals it started, then waits for ``release()``.
        func hold() async {
            await withCheckedContinuation { continuation in
                let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
                    gate = continuation
                    defer { started = nil }
                    return started
                }
                waiting?.resume()
            }
        }

        func waitUntilHeld() async {
            await withCheckedContinuation { continuation in
                let held = lock.withLock {
                    if gate != nil { return true }
                    started = continuation
                    return false
                }
                if held { continuation.resume() }
            }
        }

        func release() { lock.withLock { defer { gate = nil }; return gate }?.resume() }
    }

    private final class Status: @unchecked Sendable {
        private let lock = NSLock()
        private var current: AVAuthorizationStatus
        init(_ status: AVAuthorizationStatus) { current = status }
        var value: AVAuthorizationStatus {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
    }

    private func detector(
        _ status: Status, requests: Recorder = Recorder(), probes: Recorder, clock: FakeTime = FakeTime(),
        answer: Result<Bool, FaceDetectionError> = .success(true), holding: Bool = false
    ) -> AVFoundationFaceDetector {
        AVFoundationFaceDetector(
            clock: clock,
            status: { status.value },
            request: { requests.increment(); if status.value == .notDetermined { status.value = .authorized } },
            probe: { probes.increment(); if holding { await probes.hold() }; return answer },
            exclusivity: CheckExclusivity()
        )
    }

    @Test("maps every authorization status; reading it never requests access")
    func permissionMapping() {
        let expected: [(AVAuthorizationStatus, CameraPermission)] = [
            (.authorized, .granted), (.notDetermined, .notDetermined), (.denied, .denied), (.restricted, .restricted)
        ]
        for (status, permission) in expected {
            #expect(AVFoundationFaceDetector.map(status) == permission)
        }
        let requests = Recorder()
        _ = detector(Status(.notDetermined), requests: requests, probes: Recorder()).permission()
        #expect(requests.value == 0)
    }

    @Test("requestPermission asks only when not determined and re-reads the status")
    func request() async {
        let requests = Recorder()
        let status = Status(.notDetermined)
        let subject = detector(status, requests: requests, probes: Recorder())
        #expect(await subject.requestPermission() == .granted)
        #expect(requests.value == 1)
        status.value = .denied
        #expect(await subject.requestPermission() == .denied)
        #expect(requests.value == 1)
    }

    @Test("without a grant a check throws permissionDenied, never opens the camera and never asks")
    func noPermission() async {
        for status in [AVAuthorizationStatus.notDetermined, .denied, .restricted] {
            let requests = Recorder()
            let probes = Recorder()
            let subject = detector(Status(status), requests: requests, probes: probes)
            await #expect(throws: FaceDetectionError.permissionDenied) { try await subject.detectPresence() }
            #expect(probes.value == 0)
            #expect(requests.value == 0)
        }
    }

    @Test("an already cancelled task throws cameraUnavailable without opening the camera")
    func alreadyCancelled() async {
        let probes = Recorder()
        let subject = detector(Status(.authorized), probes: probes)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await subject.detectPresence()
        }
        await #expect(throws: FaceDetectionError.cameraUnavailable) { try await task.value }
        #expect(probes.value == 0)
    }

    @Test("a check reports the probe's answer, dated at its start")
    func sample() async throws {
        let clock = FakeTime()
        let probes = Recorder()
        let present = detector(Status(.authorized), probes: probes, clock: clock, answer: .success(true))
        let sample = try await present.detectPresence()
        #expect(sample == PresenceSample(sampledAt: clock.now(), isPresent: true))
        let absent = detector(Status(.authorized), probes: probes, answer: .success(false))
        #expect(try await absent.detectPresence().isPresent == false)
        #expect(probes.value == 2)
        let failing = detector(Status(.authorized), probes: probes, answer: .failure(.noCamera))
        await #expect(throws: FaceDetectionError.noCamera) { try await failing.detectPresence() }
    }

    @Test("one check at a time: an overlapping call is refused without opening the camera")
    func overlap() async throws {
        let probes = Recorder()
        let subject = detector(Status(.authorized), probes: probes, holding: true)
        let first = Task { try await subject.detectPresence() }
        await probes.waitUntilHeld()
        await #expect(throws: FaceDetectionError.cameraUnavailable) { try await subject.detectPresence() }
        #expect(probes.value == 1)
        probes.release()
        _ = try await first.value
        let next = Task { try await subject.detectPresence() }
        await probes.waitUntilHeld()
        probes.release()
        _ = try await next.value
        #expect(probes.value == 2)
    }

    @Test("errors keep only domain and code; disconnected and busy cameras map to their cases")
    func errorMapping() {
        let notConnected = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.deviceNotConnected.rawValue)
        #expect(AVFoundationFaceDetector.map(notConnected) == .noCamera)
        let busy = NSError(
            domain: AVFoundationErrorDomain, code: AVError.Code.deviceInUseByAnotherApplication.rawValue
        )
        #expect(AVFoundationFaceDetector.map(busy) == .cameraUnavailable)
        let revoked = NSError(domain: AVFoundationErrorDomain, code: AVFoundationFaceDetector.notAuthorizedCode)
        #expect(AVFoundationFaceDetector.map(revoked) == .permissionDenied)
        let other = NSError(domain: "VNErrorDomain", code: 9, userInfo: [NSLocalizedDescriptionKey: "details"])
        #expect(AVFoundationFaceDetector.map(other) == .failed(domain: "VNErrorDomain", code: 9))
    }

    @Test("Vision finds no face in a blank frame")
    func blankFrame() async throws {
        // Vision blocks the calling thread and can wait on the cooperative
        // pool itself, so it runs on a thread of its own, as in the app
        // (the camera's frame queue). On the pool it deadlocked CI (#225).
        let result = await BlockingWork.run { () -> Result<Bool, FaceDetectionError>? in
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard status == kCVReturnSuccess, let frame = buffer else { return nil }
            CVPixelBufferLockBaseAddress(frame, [])
            if let base = CVPixelBufferGetBaseAddress(frame) {
                memset(base, 0x80, CVPixelBufferGetDataSize(frame))
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            return AVFoundationFaceDetector.containsFace(in: frame)
        }
        #expect(try #require(result, "a pixel buffer was created").get() == false)
    }

    @Test("the real probe answers a cancelled check without opening a camera")
    func probeCancelled() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await CameraFrameProbe.run(warmUpFrames: 0, timeout: 5)
        }
        #expect(await task.value == .failure(.cameraUnavailable))
    }

    @Test("camera usage: in use when any camera is in use by another app")
    func usage() {
        #expect(!AVFoundationCameraUsageSource { [] }.isCameraInUseByAnotherApplication())
        #expect(!AVFoundationCameraUsageSource { [false, false] }.isCameraInUseByAnotherApplication())
        #expect(AVFoundationCameraUsageSource { [false, true] }.isCameraInUseByAnotherApplication())
    }
}

/// Manual check (CONTRIBUTING.md, "Manual checks"): opens the real camera
/// once. `UNREALITY_CAMERA_TESTS=1` never prompts; `=prompt` asks for camera
/// access first. Prints the permission, the outcomes and the durations only.
@Suite(
    "AVFoundationFaceDetector integration (manual, UNREALITY_CAMERA_TESTS=1 or =prompt)",
    .enabled(if: ["1", "prompt"].contains(ProcessInfo.processInfo.environment["UNREALITY_CAMERA_TESTS"]))
)
struct AVFoundationFaceDetectorIntegrationTests {
    @Test("checks two frames from the built-in camera, 5 s apart, or reports why not")
    func check() async throws {
        let detector = AVFoundationFaceDetector()
        if ProcessInfo.processInfo.environment["UNREALITY_CAMERA_TESTS"] == "prompt" {
            await detector.requestPermission()
        }
        print("permission: \(detector.permission().rawValue)")
        print("camera in use by another app: \(AVFoundationCameraUsageSource().isCameraInUseByAnotherApplication())")
        // The pauses keep the process (and so any camera it held) alive, so
        // the light going off shows the detector released the camera.
        for run in 1...2 {
            let start = Date()
            do {
                let sample = try await detector.detectPresence()
                print("check \(run): face in view: \(sample.isPresent)")
            } catch {
                print("check \(run): no sample: \(error)")
            }
            print("check \(run) took \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
            print("check \(run) done; the camera light should be off for the next 5 s")
            try await Task.sleep(for: .seconds(5))
        }
    }
}
