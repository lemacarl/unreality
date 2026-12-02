import Foundation
import Testing
import UnrealityCore

/// Accessibility lost while a browser is frontmost (#108).
@MainActor
@Suite("ActivityCoordinator Accessibility loss")
struct AccessibilityLossTests {
    private static let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 43)

    private func coordinator(_ source: UnrulySource, trust: FakeAccessibilityTrust) -> ActivityCoordinator {
        ActivityCoordinator(
            source: source, captureState: CaptureStateStore(), trust: trust, filter: AllowAllFilter(),
            clock: FakeTime()
        )
    }

    @Test("a browser's title change after trust is lost is passed on app-only, not dropped")
    func browserTitleChangeWithoutTrust() {
        let source = UnrulySource()
        let trust = FakeAccessibilityTrust(state: .trusted)
        let coordinator = coordinator(source, trust: trust)
        let recorder = Recorder()
        coordinator.start(recorder.record)
        source.send(.appActivated, app: Self.safari, title: "Example")
        trust.state = .notTrusted
        source.send(.titleChanged, app: Self.safari, title: "Bank")
        #expect(recorder.triggers == [.appActivated, .titleChanged])
        #expect(recorder.titles == ["Example", nil])
    }

    @Test("other apps' title changes without trust are still dropped")
    func otherAppsDropped() {
        let source = UnrulySource()
        let coordinator = coordinator(source, trust: FakeAccessibilityTrust(state: .notTrusted))
        let recorder = Recorder()
        coordinator.start(recorder.record)
        source.send(.titleChanged, app: editor, title: "notes")
        #expect(recorder.samples.isEmpty)
    }

    @Test("a browser sample after trust is lost stops screen capture as an unchecked site")
    func captureStops() async {
        let time = FakeTime()
        let source = UnrulySource()
        let trust = FakeAccessibilityTrust(state: .trusted)
        let state = CaptureStateStore()
        let coordinator = ActivityCoordinator(
            source: source, captureState: state, trust: trust, filter: PrivacyFilter(), clock: time
        )
        let controller = ScreenCaptureController(
            capturer: FakeScreenCapturer(clock: time), captureState: state, filter: PrivacyFilter(),
            gate: .unblocked, scheduler: time
        )
        let reasons = ReasonLog()
        controller.start { outcome in
            if case let .skipped(reason) = outcome {
                reasons.entries.append(reason.rawValue)
            } else {
                reasons.entries.append("captured")
            }
        }
        coordinator.startSignals { controller.receive($0) }
        source.handler?(ActivitySample(
            timestamp: time.now(), trigger: .appActivated, app: Self.safari, windowTitle: "Example",
            browserURL: .url("https://example.com/")
        ))
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        trust.state = .notTrusted
        source.send(.titleChanged, app: Self.safari, title: "Bank")
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        #expect(reasons.entries == ["captured", "uncheckedSite"])
    }

    @Test("losing trust while running restarts the source for an app-only snapshot")
    func refreshOnLoss() {
        let harness = Harness()
        let recorder = Recorder()
        harness.coordinator.start(recorder.record)
        harness.trust.state = .notTrusted
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2)
        #expect(recorder.triggers == [.snapshot, .snapshot])
        #expect(recorder.titles == ["Downloads", nil])
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2, "no restart without a change")
    }

    @Test("a loss the source's own title check saw first still restarts the source on the next re-check")
    func lossSeenBySourceFirst() {
        let harness = Harness()
        let recorder = Recorder()
        harness.coordinator.start(recorder.record)
        harness.trust.state = .notTrusted
        harness.source.setTitle("Bank") // the policy check updates the published state and sends nothing
        #expect(harness.coordinator.accessibilityTrust == .notTrusted)
        #expect(recorder.triggers == [.snapshot])
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2)
        #expect(recorder.titles == ["Downloads", nil])
    }

    @Test("a revoke and re-grant between re-checks still restarts the source")
    func lossAndRegrant() {
        let harness = Harness()
        let recorder = Recorder()
        harness.coordinator.start(recorder.record)
        harness.trust.state = .notTrusted
        harness.source.setTitle("Bank") // the real source stops tracking titles here
        harness.trust.state = .trusted
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2)
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2, "no restart without a change")
    }

    @Test("a grant and revoke between re-checks restarts a source started without trust")
    func grantAndRevoke() {
        let harness = Harness(trust: .notTrusted)
        let recorder = Recorder()
        harness.coordinator.start(recorder.record)
        harness.trust.state = .trusted
        harness.source.activate(editor, title: "notes.txt") // the policy says yes; titles flow
        harness.trust.state = .notTrusted
        harness.source.setTitle("other") // the real source stops tracking here
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2)
        #expect(recorder.titles == [nil, "notes.txt", nil])
        harness.coordinator.refreshAccessibilityTrust()
        #expect(harness.source.startCount == 2, "no restart without a change")
    }

    @Test("an excluded browser's title change without trust ends tracked activity with a boundary")
    func excludedBrowserWithoutTrust() {
        let source = UnrulySource()
        let trust = FakeAccessibilityTrust(state: .notTrusted)
        let coordinator = ActivityCoordinator(
            source: source, captureState: CaptureStateStore(), trust: trust, filter: StubFilter.dropping(Self.safari),
            clock: FakeTime()
        )
        let signals = ReasonLog()
        coordinator.startSignals { signal in
            if case .boundary = signal {
                signals.entries.append("boundary")
            } else {
                signals.entries.append("sample")
            }
        }
        source.send(.titleChanged, app: Self.safari, title: "Bank")
        #expect(signals.entries == ["boundary"])
    }
}

@MainActor
private final class ReasonLog {
    var entries: [String] = []
}

private extension StubFilter {
    static func dropping(_ app: FrontmostApp) -> StubFilter {
        let filter = StubFilter()
        filter.dropped = [app.bundleID ?? ""]
        return filter
    }
}
