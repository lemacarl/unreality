import Foundation
import Testing
import UnrealityCore

/// Screen Recording lost while running, and getting it back without a
/// relaunch (#29). Fake clock and capturer; nothing prompts.
@MainActor
@Suite("ScreenCaptureController permission")
struct ScreenCaptureControllerPermissionTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let capturer: FakeScreenCapturer

    init() {
        capturer = FakeScreenCapturer(clock: time)
    }

    private func makeController() -> ScreenCaptureController {
        ScreenCaptureController(
            capturer: capturer, captureState: state, filter: PrivacyFilter(), gate: .unblocked, scheduler: time
        )
    }

    /// Starts `controller` with a tracked app in front; returns the outcome log.
    private func start(_ controller: ScreenCaptureController) -> Outcomes {
        let outcomes = Outcomes()
        controller.start { outcomes.record($0) }
        controller.receive(.sample(ActivitySample(
            timestamp: time.now(), trigger: .appActivated,
            app: FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42),
            windowTitle: nil, browserURL: nil
        )))
        return outcomes
    }

    private func tick(_ controller: ScreenCaptureController) async {
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
    }

    @Test("never granted reads notGranted, not lost")
    func neverGranted() async {
        capturer.permissionState = .notGranted
        let controller = makeController()
        let outcomes = start(controller)
        #expect(controller.access == .notGranted)
        await tick(controller)
        controller.refreshPermission()
        #expect(controller.access == .notGranted)
        #expect(outcomes.entries == ["permissionNotGranted"])
    }

    @Test("a grant revoked while running reads lost; capture pauses and resumes on its own once granted again")
    func revokedThenRegranted() async {
        let controller = makeController()
        let outcomes = start(controller)
        #expect(controller.access == .granted)
        await tick(controller)

        capturer.permissionState = .notGranted
        await tick(controller)
        #expect(controller.access == .lost)
        await tick(controller)
        #expect(controller.access == .lost)

        capturer.permissionState = .granted
        await tick(controller)
        #expect(controller.access == .granted)
        #expect(outcomes.entries == ["captured", "permissionNotGranted", "permissionNotGranted", "captured"])
        #expect(capturer.permissionRequests == 0)
    }

    @Test("a capture macOS refuses reads lost, also when the permission check still says granted")
    func refusedCapture() async {
        let controller = makeController()
        let outcomes = start(controller)
        capturer.nextError = .permissionDenied
        await tick(controller)
        #expect(controller.permission == .notGranted)
        #expect(controller.access == .lost)
        #expect(outcomes.entries == ["permissionNotGranted"])
        // The fake has no refusal latch, so it reads granted again at the next
        // check; ScreenCaptureKitCapturerTests covers the real capturer's latch.
    }

    @Test("granted after launch, then lost, reads lost")
    func grantedAfterLaunch() {
        capturer.permissionState = .notGranted
        let controller = makeController()
        capturer.permissionState = .granted
        controller.refreshPermission()
        #expect(controller.access == .granted)
        capturer.permissionState = .notGranted
        controller.refreshPermission()
        #expect(controller.access == .lost)
    }

    @Test("lost stays lost across stop and start, until granted again")
    func lostAcrossRestart() {
        let controller = makeController()
        capturer.permissionState = .notGranted
        controller.refreshPermission()
        controller.stop()
        _ = start(controller)
        #expect(controller.access == .lost)
        capturer.permissionState = .granted
        controller.refreshPermission()
        #expect(controller.access == .granted)
    }
}

/// Outcome names only.
@MainActor
private final class Outcomes {
    private(set) var entries: [String] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case .captured: entries.append("captured")
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}
