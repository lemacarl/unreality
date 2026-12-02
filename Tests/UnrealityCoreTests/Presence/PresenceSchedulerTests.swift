import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("PresenceScheduler")
struct PresenceSchedulerTests {
    private let time = FakeTime()
    private let state = CaptureStateStore()
    private let filter = PrivacyFilter()
    private let lock = FakeScreenLockSource()
    private let cameraUsage = FakeCameraUsageSource()
    private let power = FakePowerSource()
    private let detector: FakeFaceDetector
    private let idle: FakeIdleSource
    private let settings = InMemorySettingsStore()

    init() {
        detector = FakeFaceDetector(clock: time)
        idle = FakeIdleSource(clock: time)
    }

    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)
    private static let safari = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari", processID: 43)

    private func makeScheduler(random: [Double] = []) -> PresenceScheduler {
        let gate = CaptureGate(power: power, lock: lock, idle: idle, settings: settings)
        return PresenceScheduler(
            detector: detector, cameraUsage: cameraUsage, captureState: state, filter: filter, gate: gate,
            scheduler: time, random: FakeRandomSource(random)
        )
    }

    private func sample(_ app: FrontmostApp = PresenceSchedulerTests.finder) -> ActivitySignal {
        .sample(ActivitySample(timestamp: time.now(), trigger: .appActivated, app: app, windowTitle: nil))
    }

    private func boundary() -> ActivitySignal {
        .boundary(ActivityBoundary(timestamp: time.now()))
    }

    private func start(_ scheduler: PresenceScheduler) -> PresenceLog {
        let log = PresenceLog()
        scheduler.start { log.record($0) }
        return log
    }

    /// Advances by `seconds` (input happens just before, so idle never
    /// trips unless a test wants it) and waits for a check to report.
    private func tick(_ scheduler: PresenceScheduler, by seconds: Int = 300, input: Bool = true) async {
        if input {
            time.advance(by: .seconds(seconds - 1))
            idle.input()
            time.advance(by: .seconds(1))
        } else {
            time.advance(by: .seconds(seconds))
        }
        await scheduler.waitForCheck()
    }

    private func at(_ seconds: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(seconds)) }

    @Test("default cadence is 5 minutes plus or minus 20%")
    func defaults() {
        #expect(PresenceScheduler.defaultInterval == .seconds(300))
        #expect(PresenceScheduler.defaultJitter == 0.2)
        let scheduler = makeScheduler(random: [0, 0.5, 0.99])
        #expect(scheduler.nextDelay() == .seconds(240))
        #expect(scheduler.nextDelay() == .seconds(300))
        #expect(scheduler.nextDelay() == .milliseconds(358_800))
    }

    @Test("checks at jittered intervals while tracked activity is in progress")
    func cadence() async {
        let scheduler = makeScheduler(random: [0, 0.75, 0.5])
        let log = start(scheduler)
        scheduler.receive(sample())
        await tick(scheduler, by: 239)
        #expect(detector.cameraOpenings.isEmpty)
        await tick(scheduler, by: 1)
        await tick(scheduler, by: 330)
        await tick(scheduler, by: 300)
        #expect(detector.cameraOpenings == [at(240), at(570), at(870)])
        #expect(log.entries == ["present 240", "present 570", "present 870"])
        #expect(detector.permissionRequests == 0)
    }

    @Test("no check before the first sample, after a boundary or for an excluded or unchecked frontmost app")
    func trackedActivityOnly() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        await tick(scheduler)
        scheduler.receive(sample())
        scheduler.receive(boundary())
        await tick(scheduler)
        scheduler.receive(sample(Self.safari))
        await tick(scheduler)
        scheduler.receive(sample())
        filter.rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.apple.finder"]))
        await tick(scheduler)
        #expect(detector.cameraOpenings.isEmpty)
        #expect(log.entries == ["noTrackedActivity", "noTrackedActivity", "uncheckedSite", "noTrackedActivity"])
    }

    @Test("no check while locked, idle, without permission or while another app uses the camera")
    func gates() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        lock.isLocked = true
        await tick(scheduler)
        lock.isLocked = false
        await tick(scheduler, input: false)
        detector.permissionState = .notDetermined
        await tick(scheduler)
        detector.permissionState = .granted
        cameraUsage.inUse = true
        await tick(scheduler)
        cameraUsage.inUse = false
        power.state = PowerState(isOnBattery: false, batteryLevel: nil, isLowPowerModeEnabled: true)
        await tick(scheduler)
        power.state = .externalPower
        await tick(scheduler)
        #expect(log.entries == [
            "screenLocked", "idle", "permissionNotGranted", "cameraInUse", "lowPower", "present 1800",
        ])
        #expect(detector.cameraOpenings == [at(1800)])
        #expect(detector.permissionRequests == 0)
    }

    @Test("nothing runs while paused; resume restarts the timer and needs a new sample")
    func pause() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        state.pause()
        #expect(time.pendingCount == 0)
        await tick(scheduler, by: 900)
        state.resume()
        await tick(scheduler)
        scheduler.receive(sample())
        await tick(scheduler)
        #expect(log.entries == ["noTrackedActivity", "present 1500"])
    }

    @Test("a pause or boundary during a check discards its result")
    func supersededDuringCheck() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        detector.whileDetecting = { [state] in await MainActor.run { state.pause() } }
        await tick(scheduler)
        detector.whileDetecting = nil
        state.resume()
        scheduler.receive(sample())
        detector.whileDetecting = { [time] in
            await MainActor.run { scheduler.receive(.boundary(ActivityBoundary(timestamp: time.now()))) }
        }
        await tick(scheduler)
        detector.whileDetecting = { [lock] in lock.isLocked = true }
        scheduler.receive(sample())
        await tick(scheduler)
        #expect(log.entries == ["superseded", "superseded", "screenLocked"])
        #expect(detector.cameraOpenings.count == 3)
    }

    @Test("a pause, stop or boundary right after the tick never opens the camera")
    func noOpeningAfterTickBeforeCheck() async {
        for change in 0..<3 {
            let detector = FakeFaceDetector(clock: time)
            let gate = CaptureGate(power: FakePowerSource(), lock: lock, idle: idle, settings: settings)
            let scheduler = PresenceScheduler(
                detector: detector, cameraUsage: cameraUsage, captureState: state, filter: filter, gate: gate,
                scheduler: time, random: FakeRandomSource()
            )
            state.resume()
            let log = start(scheduler)
            scheduler.receive(sample())
            time.advance(by: .seconds(299))
            idle.input()
            time.advance(by: .seconds(1))
            switch change {
            case 0: state.pause()
            case 1: scheduler.stop()
            default: scheduler.receive(boundary())
            }
            await scheduler.waitForCheck()
            #expect(detector.cameraOpenings.isEmpty)
            #expect(log.entries == (change == 1 ? [] : ["superseded"]))
            scheduler.stop()
        }
    }

    @Test("stop during a check delivers nothing and cancels the timer")
    func stopDuringCheck() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        detector.whileDetecting = { await MainActor.run { scheduler.stop() } }
        await tick(scheduler)
        #expect(log.entries.isEmpty)
        #expect(time.pendingCount == 0)
        #expect(!scheduler.isActive)
    }

    @Test("a tick during a check is skipped as busy, never a second camera opening")
    func busy() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        detector.whileDetecting = { [time, idle] in
            await MainActor.run { time.advance(by: .seconds(300)) }
            idle.input()
        }
        await tick(scheduler)
        #expect(log.entries == ["busy", "present 300"])
        #expect(detector.cameraOpenings == [at(300)])
    }

    @Test("a failed check is reported and the next one still runs")
    func failure() async {
        let scheduler = makeScheduler()
        let log = start(scheduler)
        scheduler.receive(sample())
        detector.nextError = .noCamera
        await tick(scheduler)
        detector.isPresent = false
        await tick(scheduler)
        #expect(log.entries == ["failed noCamera", "absent 600"])
    }
}

@MainActor
private final class PresenceLog {
    private(set) var entries: [String] = []

    func record(_ outcome: PresenceOutcome) {
        switch outcome {
        case let .sampled(sample):
            let seconds = Int(sample.sampledAt.timeIntervalSinceReferenceDate)
            entries.append("\(sample.isPresent ? "present" : "absent") \(seconds)")
        case let .skipped(reason): entries.append(reason.rawValue)
        case let .failed(error): entries.append("failed \(error)")
        }
    }
}
