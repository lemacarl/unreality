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

    private func sample(
        _ app: FrontmostApp = ScreenCaptureControllerTests.finder, title: String? = nil, url: BrowserURLReading? = nil
    ) -> ActivitySignal {
        .sample(ActivitySample(
            timestamp: time.now(), trigger: .appActivated, app: app, windowTitle: title, browserURL: url
        ))
    }

    private static let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 43)
    private static let chrome = FrontmostApp(bundleID: "com.google.Chrome", name: "Chrome", processID: 44)
    private static let firefox = FrontmostApp(bundleID: "org.mozilla.firefox", name: "Firefox", processID: 45)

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
}

// Browser, rule-change, restart and edge-case tests (split for type_body_length).
extension ScreenCaptureControllerTests {
    @Test("a known browser is captured only with a checked site; private windows and unread URLs fail closed")
    func browsersFailClosed() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample(Self.chrome, url: .unreadable(.privateWindow)))
        await tick(controller)
        controller.receive(sample(Self.safari, title: nil, url: nil)) // no Accessibility: URL withheld
        await tick(controller)
        controller.receive(sample(Self.firefox, url: .unreadable(.unsupportedBrowser)))
        await tick(controller)
        controller.receive(sample(Self.chrome, url: .unreadable(.automationNotDetermined)))
        await tick(controller)
        #expect(log.entries == ["uncheckedSite", "uncheckedSite", "uncheckedSite", "uncheckedSite"])
        #expect(capturer.captures.isEmpty)

        controller.receive(sample(Self.safari, title: "Example", url: .url("https://example.com/page?q=1")))
        await tick(controller)
        #expect(log.entries.last == "captured 150")
        #expect(log.apps == ["com.apple.Safari"])
    }

    @Test("an app or site excluded while frontmost stops capture at the next tick")
    func excludedWhileFrontmost() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample(Self.safari, title: "Example", url: .url("https://example.com/")))
        await tick(controller)
        filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(domains: ["example.com"])))
        await tick(controller)
        controller.receive(sample())
        await tick(controller)
        filter.rules = PrivacyRules(
            blocklist: Blocklist.defaults.union(Blocklist(bundleIDPatterns: ["com.apple.finder"]))
        )
        await tick(controller)
        #expect(log.entries == ["captured 30", "noTrackedActivity", "captured 90", "noTrackedActivity"])
        #expect(capturer.captures.count == 2)
    }

    @Test("a boundary mid-capture (an excluded site came to the front) discards the frame")
    func boundaryMidCapture() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        let next = boundary()
        capturer.whileCapturing = { await MainActor.run { controller.receive(next) } }
        await tick(controller)
        #expect(log.entries == ["superseded"])
    }

    @Test("start again replaces the sink; restart during a capture discards that capture")
    func restart() async {
        let controller = makeController()
        let first = start(controller)
        let second = start(controller)
        controller.receive(sample())
        await tick(controller)
        #expect(first.entries.isEmpty)
        #expect(second.entries == ["captured 30"])

        let third = OutcomeLog()
        let next = sample()
        capturer.whileCapturing = {
            await MainActor.run {
                controller.stop()
                controller.start { third.record($0) }
                controller.receive(next)
            }
        }
        await tick(controller)
        #expect(second.entries == ["captured 30"])
        #expect(third.entries == ["superseded"])
    }

    @Test("a tick from a cancelled timer does nothing")
    func staleTick() async {
        let scheduler = ManualScheduler()
        let controller = ScreenCaptureController(
            capturer: capturer, captureState: state, filter: filter, scheduler: scheduler
        )
        let log = start(controller)
        controller.receive(sample())
        state.pause()
        state.resume()
        controller.receive(sample())
        #expect(scheduler.actions.count == 2)
        scheduler.actions[0]()
        await controller.waitForCapture()
        #expect(log.entries.isEmpty)
        scheduler.actions[1]()
        await controller.waitForCapture()
        #expect(log.entries == ["captured 0"])
    }

    @Test("a blocklist change while a capture runs discards the frame; installed web apps are not captured")
    func blocklistChangeAndWebApps() async {
        let controller = makeController()
        let log = start(controller)
        controller.receive(sample())
        let filter = self.filter
        capturer.whileCapturing = {
            await MainActor.run {
                let background = Blocklist(bundleIDPatterns: ["com.example.bg"])
                filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(background))
            }
        }
        await tick(controller)
        #expect(log.entries == ["superseded"])

        capturer.whileCapturing = nil
        let webApp = FrontmostApp(bundleID: "com.google.Chrome.app.abcdef", name: "Docs", processID: 46)
        controller.receive(sample(webApp))
        await tick(controller)
        #expect(log.entries == ["superseded", "uncheckedSite"])
    }

    @Test("an exclusion's description and dump never show the blocklist")
    func exclusionRedacted() {
        let blocklist = Blocklist(bundleIDPatterns: ["com.secret.app"], domains: ["secret.example"])
        let exclusion = CaptureExclusion(blocklist: blocklist)
        var dumped = ""
        dump(exclusion, to: &dumped)
        for text in [exclusion.description, exclusion.debugDescription, dumped, "\(exclusion)"] {
            #expect(!text.contains("secret"))
        }
    }

    @Test("exclusion is case-insensitive for Unreality and fails closed on blank bundle IDs")
    func exclusionEdges() {
        let exclusion = CaptureExclusion(blocklist: .empty)
        #expect(exclusion.excludes(bundleID: AppIdentity.bundleIdentifier.uppercased()))
        #expect(exclusion.excludes(bundleID: ""))
        #expect(exclusion.excludes(bundleID: "  "))
        #expect(!exclusion.excludes(bundleID: "com.apple.finder"))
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
    /// Bundle ID of the sample each captured frame was taken during.
    private(set) var apps: [String?] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case let .captured(frame, during):
            entries.append("captured \(Int(frame.capturedAt.timeIntervalSinceReferenceDate))")
            apps.append(during.app.bundleID)
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}

/// Keeps scheduled actions so a test can run an old timer's tick by hand.
private final class ManualScheduler: Scheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [@Sendable () -> Void] = []
    var actions: [@Sendable () -> Void] { lock.withLock { stored } }
    func schedule(after delay: Duration, repeating interval: Duration?,
                  _ action: @escaping @Sendable () -> Void) -> ScheduledWork {
        lock.withLock { stored.append(action) }
        return ScheduledWork {}
    }
}
