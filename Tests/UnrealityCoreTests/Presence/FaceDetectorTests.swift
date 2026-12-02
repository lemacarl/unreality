import Foundation
import Testing
import UnrealityCore

@Suite("Face detector and presence samples")
struct FaceDetectorTests {
    private static let start = Date(timeIntervalSince1970: 1_000)

    // MARK: No image data

    @Test("a presence sample holds only a time and a yes/no flag")
    func sampleHoldsNoImageData() {
        let sample = PresenceSample(sampledAt: Self.start, isPresent: true)
        let children = Mirror(reflecting: sample).children
        #expect(children.map(\.label) == ["sampledAt", "isPresent"])
        let types = children.map { ObjectIdentifier(type(of: $0.value)) }
        #expect(types == [ObjectIdentifier(Date.self), ObjectIdentifier(Bool.self)])
        #expect(!(sample as Any is any CapturedImage))
    }

    /// The payload types of each error case. The switch has no `default`, so
    /// a new case does not compile until it is listed here.
    private static func payloadTypes(of error: FaceDetectionError) -> [Any.Type] {
        switch error {
        case .permissionDenied, .noCamera, .cameraUnavailable:
            return []
        case let .failed(domain, code):
            return [type(of: domain), type(of: code)]
        }
    }

    @Test("errors carry at most an error domain and code")
    func errorsHoldNoImageData() {
        let errors: [FaceDetectionError] = [
            .permissionDenied, .noCamera, .cameraUnavailable, .failed(domain: "AVFoundationErrorDomain", code: -11_814)
        ]
        for error in errors {
            let allowed: Set = [ObjectIdentifier(String.self), ObjectIdentifier(Int.self)]
            let types = Self.payloadTypes(of: error).map(ObjectIdentifier.init)
            #expect(types.allSatisfy(allowed.contains))
            #expect(types.count <= 2)
        }
        #expect(Mirror(reflecting: FaceDetectionError.noCamera).children.isEmpty)
    }

    @Test("the protocol's only result is a presence sample")
    func protocolResult() async throws {
        let detector: any FaceDetector = FakeFaceDetector(clock: FakeTime(start: Self.start), isPresent: false)
        let sample: PresenceSample = try await detector.detectPresence()
        #expect(sample == PresenceSample(sampledAt: Self.start, isPresent: false))
    }

    @Test("permission states have stable raw values")
    func permissionRawValues() {
        #expect(CameraPermission.allCases.map(\.rawValue) == ["notDetermined", "granted", "denied", "restricted"])
    }

    // MARK: Fake

    @Test("the fake reports presence dated by the clock and opens the camera once per check")
    func fakeReportsPresence() async throws {
        let time = FakeTime(start: Self.start)
        let fake = FakeFaceDetector(clock: time)
        #expect(try await fake.detectPresence() == PresenceSample(sampledAt: Self.start, isPresent: true))
        time.advance(by: .seconds(300))
        fake.isPresent = false
        let later = Self.start.addingTimeInterval(300)
        #expect(try await fake.detectPresence() == PresenceSample(sampledAt: later, isPresent: false))
        #expect(fake.cameraOpenings == [Self.start, later])
        #expect(!fake.isCameraOpen)
    }

    @Test("without permission a check throws and never opens the camera", arguments: [
        CameraPermission.notDetermined, .denied, .restricted
    ])
    func fakeWithoutPermission(_ permission: CameraPermission) async {
        let fake = FakeFaceDetector(clock: FakeTime(start: Self.start), permission: permission)
        fake.nextError = .noCamera
        await #expect(throws: FaceDetectionError.permissionDenied) { try await fake.detectPresence() }
        #expect(fake.cameraOpenings.isEmpty)
        #expect(fake.permissionRequests == 0)
        #expect(fake.permission() == permission)
        #expect(fake.nextError == .noCamera)
    }

    @Test("the next error is thrown once, after the camera was opened and released")
    func fakeNextError() async throws {
        let fake = FakeFaceDetector(clock: FakeTime(start: Self.start))
        fake.nextError = .failed(domain: "test", code: 7)
        await #expect(throws: FaceDetectionError.failed(domain: "test", code: 7)) { try await fake.detectPresence() }
        #expect(!fake.isCameraOpen)
        #expect(try await fake.detectPresence().isPresent)
        #expect(fake.cameraOpenings.count == 2)
    }

    @Test("a request answers an unasked permission and leaves a decided one", arguments: [
        (CameraPermission.notDetermined, CameraPermission.granted, CameraPermission.granted),
        (.notDetermined, .denied, .denied),
        (.denied, .granted, .denied),
        (.restricted, .granted, .restricted),
        (.granted, .denied, .granted)
    ])
    func fakeRequestPermission(
        _ initial: CameraPermission, _ answer: CameraPermission, _ expected: CameraPermission
    ) async {
        let fake = FakeFaceDetector(clock: FakeTime(), permission: initial, permissionOnRequest: answer)
        #expect(await fake.requestPermission() == expected)
        #expect(fake.permission() == expected)
        #expect(fake.permissionRequests == 1)
    }

    @Test("after the user allows the camera, a check succeeds")
    func fakeRequestThenDetect() async throws {
        let fake = FakeFaceDetector(clock: FakeTime(start: Self.start), permission: .notDetermined)
        await #expect(throws: FaceDetectionError.permissionDenied) { try await fake.detectPresence() }
        #expect(await fake.requestPermission() == .granted)
        #expect(try await fake.detectPresence() == PresenceSample(sampledAt: Self.start, isPresent: true))
    }

    @Test("reading the permission never requests it")
    func permissionReadDoesNotRequest() {
        let fake = FakeFaceDetector(clock: FakeTime(), permission: .notDetermined)
        #expect(fake.permission() == .notDetermined)
        #expect(fake.permissionRequests == 0)
    }

    @Test("the camera counts as open only while a check runs, and the sample keeps the check's start time")
    func fakeWhileDetecting() async throws {
        let time = FakeTime(start: Self.start)
        let fake = FakeFaceDetector(clock: time)
        fake.whileDetecting = { [fake] in
            #expect(fake.isCameraOpen)
            time.advance(by: .seconds(2))
        }
        #expect(!fake.isCameraOpen)
        let sample = try await fake.detectPresence()
        #expect(sample.sampledAt == Self.start)
        #expect(!fake.isCameraOpen)
        #expect(time.now() == Self.start.addingTimeInterval(2))
    }

    @Test("a check while another runs is refused without opening the camera")
    func fakeRefusesOverlap() async throws {
        let fake = FakeFaceDetector(clock: FakeTime(start: Self.start))
        fake.nextError = .noCamera
        fake.whileDetecting = { [fake] in
            await #expect(throws: FaceDetectionError.cameraUnavailable) { try await fake.detectPresence() }
        }
        await #expect(throws: FaceDetectionError.noCamera) { try await fake.detectPresence() }
        #expect(fake.cameraOpenings == [Self.start])
        #expect(!fake.isCameraOpen)
    }
}
