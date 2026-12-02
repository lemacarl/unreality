import Foundation
import Testing
import UnrealityCore

extension CaptureGate {
    /// A gate that never blocks: unlocked, on external power, never idle.
    static let unblocked = CaptureGate(
        power: FakePowerSource(), lock: FakeScreenLockSource(), idle: NeverIdle(), settings: InMemorySettingsStore()
    )
}

/// An ``IdleSource`` that always reports input just now.
struct NeverIdle: IdleSource {
    func secondsSinceLastInput() -> TimeInterval { 0 }
}

/// An ``IdleSource`` that reports a fixed reading.
struct FixedIdle: IdleSource {
    let seconds: TimeInterval
    func secondsSinceLastInput() -> TimeInterval { seconds }
}

@Suite("CaptureGate")
struct CaptureGateTests {
    private let power = FakePowerSource()
    private let lock = FakeScreenLockSource()
    private let settings = InMemorySettingsStore()

    private func gate(idle: any IdleSource = NeverIdle()) -> CaptureGate {
        CaptureGate(power: power, lock: lock, idle: idle, settings: settings)
    }

    @Test("allows capture when unlocked, active and on external power")
    func allows() {
        #expect(gate().blockingReason() == nil)
        power.state = PowerState(isOnBattery: false, batteryLevel: 0.05, isLowPowerModeEnabled: false)
        #expect(gate().blockingReason() == nil)
    }

    @Test("a locked screen or a session that is not on screen blocks capture")
    func locked() {
        lock.isLocked = true
        #expect(gate().blockingReason() == .screenLocked)
        lock.isLocked = false
        #expect(gate().blockingReason() == nil)
    }

    @Test("idle from the idle threshold setting, re-read on every check")
    func idle() {
        #expect(gate(idle: FixedIdle(seconds: 299)).blockingReason() == nil)
        #expect(gate(idle: FixedIdle(seconds: 300)).blockingReason() == .idle)
        settings.setValue(10, for: AppSettings.idleThresholdMinutes)
        #expect(gate(idle: FixedIdle(seconds: 300)).blockingReason() == nil)
        #expect(gate(idle: FixedIdle(seconds: 600)).blockingReason() == .idle)
    }

    @Test("an idle reading that is not a finite number counts as idle")
    func idleNotFinite() {
        #expect(gate(idle: FixedIdle(seconds: .nan)).blockingReason() == .idle)
        #expect(gate(idle: FixedIdle(seconds: .infinity)).blockingReason() == .idle)
    }

    @Test("Low Power Mode, or on battery at or below the threshold, blocks capture")
    func lowPower() {
        power.state = PowerState(isOnBattery: false, batteryLevel: 1, isLowPowerModeEnabled: true)
        #expect(gate().blockingReason() == .lowPower)
        power.state = PowerState(isOnBattery: true, batteryLevel: 0.21, isLowPowerModeEnabled: false)
        #expect(gate().blockingReason() == nil)
        power.state = PowerState(isOnBattery: true, batteryLevel: 0.2, isLowPowerModeEnabled: false)
        #expect(gate().blockingReason() == .lowPower)
        power.state = PowerState(isOnBattery: true, batteryLevel: nil, isLowPowerModeEnabled: false)
        #expect(gate().blockingReason() == nil)
        let custom = CaptureGate(power: power, lock: lock, idle: NeverIdle(), settings: settings, lowBatteryLevel: 0.5)
        power.state = PowerState(isOnBattery: true, batteryLevel: 0.4, isLowPowerModeEnabled: false)
        #expect(custom.blockingReason() == .lowPower)
    }

    @Test("a lock is reported before idle, and idle before low power")
    func order() {
        lock.isLocked = true
        power.state = PowerState(isOnBattery: true, batteryLevel: 0.01, isLowPowerModeEnabled: true)
        let idle = FixedIdle(seconds: 3600)
        #expect(gate(idle: idle).blockingReason() == .screenLocked)
        lock.isLocked = false
        #expect(gate(idle: idle).blockingReason() == .idle)
        #expect(gate().blockingReason() == .lowPower)
    }
}

@MainActor
@Suite("ScreenCaptureController gating")
struct ScreenCaptureControllerGatingTests {
    private let time = FakeTime()
    private let power = FakePowerSource()
    private let lock = FakeScreenLockSource()
    private let settings = InMemorySettingsStore()
    private let capturer: FakeScreenCapturer
    private let idle: FakeIdleSource
    private let log = GateLog()

    init() {
        capturer = FakeScreenCapturer(clock: time)
        idle = FakeIdleSource(clock: time)
        settings.setValue(1, for: AppSettings.idleThresholdMinutes)
    }

    private func makeController(idle: (any IdleSource)? = nil) -> ScreenCaptureController {
        let controller = ScreenCaptureController(
            capturer: capturer, captureState: CaptureStateStore(), filter: PrivacyFilter(),
            gate: CaptureGate(power: power, lock: lock, idle: idle ?? self.idle, settings: settings), scheduler: time
        )
        let log = log
        controller.start { log.record($0) }
        controller.receive(.sample(ActivitySample(
            timestamp: time.now(), trigger: .appActivated,
            app: FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42), windowTitle: nil
        )))
        return controller
    }

    private func tick(_ controller: ScreenCaptureController) async {
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
    }

    @Test("nothing is captured while locked, idle or on low power; capture resumes when it clears")
    func gated() async {
        let controller = makeController()
        lock.isLocked = true
        await tick(controller)
        lock.isLocked = false
        idle.input()
        await tick(controller)
        await tick(controller)
        idle.input()
        power.state = PowerState(isOnBattery: true, batteryLevel: 0.1, isLowPowerModeEnabled: false)
        await tick(controller)
        power.state = .externalPower
        idle.input()
        await tick(controller)
        #expect(log.entries == ["screenLocked", "captured 60", "idle", "lowPower", "captured 150"])
        #expect(capturer.captures.count == 2)
        #expect(capturer.permissionRequests == 0)
    }

    @Test("a gated tick takes no screenshot and is reported before a missing permission")
    func gatedTickTouchesNothing() async {
        capturer.permissionState = .notGranted
        let controller = makeController()
        lock.isLocked = true
        await tick(controller)
        #expect(log.entries == ["screenLocked"])
        #expect(capturer.captures.isEmpty)
    }

    @Test("a frame is discarded, with the gate's reason, when the gate closes while it is taken")
    func gateClosesMidCapture() async {
        let idle = SettableIdle()
        let controller = makeController(idle: idle)
        let lock = lock
        let power = power
        capturer.whileCapturing = { lock.isLocked = true }
        await tick(controller)
        lock.isLocked = false
        capturer.whileCapturing = { power.state.isLowPowerModeEnabled = true }
        await tick(controller)
        power.state = .externalPower
        capturer.whileCapturing = { idle.seconds = 3600 }
        await tick(controller)
        #expect(log.entries == ["screenLocked", "lowPower", "idle"])
        #expect(capturer.captures.count == 3)
    }
}

@MainActor
private final class GateLog {
    var entries: [String] = []

    func record(_ outcome: ScreenCaptureOutcome) {
        switch outcome {
        case let .captured(frame, _): entries.append("captured \(Int(frame.capturedAt.timeIntervalSinceReferenceDate))")
        case let .skipped(reason): entries.append(reason.rawValue)
        }
    }
}

/// An ``IdleSource`` whose reading a test sets, also from a capture in flight.
private final class SettableIdle: IdleSource, @unchecked Sendable {
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var value: TimeInterval = 0

    var seconds: TimeInterval {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    func secondsSinceLastInput() -> TimeInterval { seconds }
}
