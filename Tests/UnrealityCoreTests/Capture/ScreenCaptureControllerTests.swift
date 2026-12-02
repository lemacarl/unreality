import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("ScreenCaptureController")
struct ScreenCaptureControllerTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let filter = PrivacyFilter()
    private let capturer: FakeScreenCapturer

    init() {
        capturer = FakeScreenCapturer(clock: time)
    }

    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)

    private func makeController(interval: Duration = .seconds(30)) -> ScreenCaptureController {
        ScreenCaptureController(
            capturer: capturer, captureState: state, filter: filter, scheduler: time, interval: interval
        )
    }

    private func sample() -> ActivitySignal {
        .sample(ActivitySample(timestamp: time.now(), trigger: .appActivated, app: Self.finder, windowTitle: nil))
    }

    private func boundary() -> ActivitySignal {
        .boundary(ActivityBoundary(timestamp: time.now()))
    }

    /// Starts `controller`, recording outcomes into a shared box.
    private func start(_ controller: ScreenCaptureController) -> OutcomeLog {
        let log = OutcomeLog()
        controller.start { log.record($0) }
        return log
    }

    /// Advances to the next tick and waits for its capture to report.
    private func tick(_ controller: ScreenCaptureController, by seconds: Int = 30) async {
        time.advance(by: .seconds(seconds))
        await controller.waitForCapture()
    }

    @Test("captures on every interval only while tracked activity is in progress")
    func capturesWhileTracked() async {
        let controller = makeController()
        let log = start(controller)
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity"])
        #expect(capturer.captures.isEmpty)

        controller.receive(sample())
        await tick(controller, by: 29)
        #expect(log.entries == ["noTrackedActivity"])
        await tick(controller, by: 1)
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity", "captured 60", "captured 90"])
        #expect(capturer.captures.count == 2)
    }

    @Test("a boundary (excluded app or site, pause, stop) blocks capture until the next sample")
    func boundaryBlocks() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        controller.receive(boundary())
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity"])
        #expect(capturer.captures.isEmpty)
        controller.receive(sample())
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity", "captured 60"])
    }

    @Test("nothing runs while paused; resume restarts the timer and needs a new sample")
    func pause() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        state.pause()
        #expect(time.pendingCount == 0)
        await tick(controller, by: 300)
        #expect(log.entries.isEmpty)

        state.resume()
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity"])
        controller.receive(sample())
        await tick(controller)
        #expect(log.entries == ["noTrackedActivity", "captured 360"])
        #expect(capturer.captures.count == 1)
    }

    @Test("starting while paused captures nothing until resumed")
    func startPaused() async {
        state.pause()
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        #expect(time.pendingCount == 0)
        await tick(controller, by: 120)
        #expect(log.entries.isEmpty)
        #expect(controller.isActive)
    }

    @Test("every capture excludes the filter's current blocklist, Unreality and apps without a bundle ID")
    func exclusion() async {
        let controller = makeController()
        _ = start(controller)
        controller.receive(sample())
        await tick(controller)
        filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(bundleIDPatterns: ["com.example.*"])))
        await tick(controller)

        let seen = capturer.captures
        #expect(seen.count == 2)
        #expect(seen[0].blocklist == .defaults)
        #expect(seen[0].excludes(bundleID: "com.1password.1password"))
        #expect(!seen[0].excludes(bundleID: "com.example.notes"))
        #expect(seen[1].excludes(bundleID: "com.example.notes"))
        for exclusion in seen {
            #expect(exclusion.excludes(bundleID: AppIdentity.bundleIdentifier))
            #expect(exclusion.excludes(bundleID: nil))
            #expect(!exclusion.excludes(bundleID: "com.apple.finder"))
        }
    }

    @Test("without Screen Recording permission nothing is captured and nobody is prompted")
    func permissionNotGranted() async {
        capturer.permissionState = .notGranted
        let controller = makeController()
        #expect(controller.permission == .notGranted)
        let log = start(controller)
        controller.receive(sample())
        await tick(controller)
        #expect(log.entries == ["permissionNotGranted"])
        #expect(capturer.captures.isEmpty)

        capturer.permissionState = .granted
        controller.refreshPermission()
        #expect(controller.permission == .granted)
        await tick(controller)
        #expect(log.entries == ["permissionNotGranted", "captured 60"])
        #expect(capturer.permissionRequests == 0)
    }

    @Test("a capture denied by macOS publishes the lost permission")
    func permissionRevoked() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        capturer.nextError = .permissionDenied
        await tick(controller)
        #expect(log.entries == ["permissionNotGranted"])
        #expect(controller.permission == .notGranted)
    }

    @Test("other capture failures are reported without data and capture continues")
    func failure() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        capturer.nextError = .failed(domain: "SCStreamErrorDomain", code: -3802)
        await tick(controller)
        await tick(controller)
        #expect(log.entries == ["failed", "captured 60"])
    }

    @Test("a frame is discarded when activity changes, or capture pauses, while it is taken")
    func superseded() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        let next = sample()
        capturer.whileCapturing = { await MainActor.run { controller.receive(next) } }
        await tick(controller)
        #expect(log.entries == ["superseded"])

        let state = self.state
        capturer.whileCapturing = { await MainActor.run { state.pause() } }
        await tick(controller)
        #expect(log.entries == ["superseded", "superseded"])
    }

    @Test("a tick during a capture is skipped, not queued")
    func busy() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        let time = self.time
        capturer.whileCapturing = { await MainActor.run { time.advance(by: .seconds(30)) } }
        await tick(controller)
        #expect(log.entries == ["busy", "captured 60"])
        #expect(capturer.captures.count == 1)
    }

    @Test("after stop nothing is captured or delivered, and a capture in progress is discarded")
    func stop() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        capturer.whileCapturing = { await MainActor.run { controller.stop() } }
        await tick(controller)
        #expect(log.entries.isEmpty)
        #expect(!controller.isActive)
        #expect(time.pendingCount == 0)
        controller.receive(sample())
        await tick(controller)
        #expect(log.entries.isEmpty)
        #expect(capturer.captures.count == 1)
    }

    @Test("a frame's description shows only its time and size")
    func frameDescription() {
        let frame = CapturedFrame(
            capturedAt: Date(timeIntervalSinceReferenceDate: 0),
            image: FakeScreenCapturer.FakeImage(pixelWidth: 2, pixelHeight: 3)
        )
        #expect(frame.description.hasSuffix("2x3)"))
        var dumped = ""
        dump(frame, to: &dumped)
        #expect(!dumped.contains("FakeImage"))
    }
}

/// Outcomes as strings: `captured <seconds since start>` or the skip reason.
@MainActor
private final class OutcomeLog {
    private(set) var entries: [String] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case let .captured(frame): entries.append("captured \(Int(frame.capturedAt.timeIntervalSinceReferenceDate))")
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}
