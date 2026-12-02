import Foundation
import Testing
import UnrealityCore

/// Collects transitions as seconds since the fake clock's start.
private final class TransitionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [IdleTransition] = []
    var transitions: [String] {
        lock.withLock {
            recorded.map { transition in
                switch transition {
                case let .started(date): "started \(Int(date.timeIntervalSinceReferenceDate))"
                case let .ended(date): "ended \(Int(date.timeIntervalSinceReferenceDate))"
                }
            }
        }
    }
    func record(_ transition: IdleTransition) { lock.withLock { recorded.append(transition) } }
}

/// Holds scheduled work so a test can run a poll whenever it likes, for
/// example after `stop()` (a poll already in flight) or after a long gap
/// (the Mac slept).
private final class ManualScheduler: Scheduler, @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [@Sendable () -> Void] = []
    var last: (@Sendable () -> Void)? { lock.withLock { actions.last } }
    func schedule(after delay: Duration, repeating interval: Duration?,
                  _ action: @escaping @Sendable () -> Void) -> ScheduledWork {
        lock.withLock { actions.append(action) }
        return ScheduledWork {}
    }
}

private struct FixedIdleSource: IdleSource {
    let seconds: TimeInterval
    func secondsSinceLastInput() -> TimeInterval { seconds }
}

@Suite("IdleMonitor")
struct IdleMonitorTests {
    private let clock = FakeTime()
    private let settings = InMemorySettingsStore()
    private let source: FakeIdleSource
    private let recorder = TransitionRecorder()

    init() {
        source = FakeIdleSource(clock: clock)
        settings.setValue(1, for: AppSettings.idleThresholdMinutes)
    }

    private func makeMonitor(source: (any IdleSource)? = nil) -> IdleMonitor {
        IdleMonitor(source: source ?? self.source, clock: clock, scheduler: clock, settings: settings)
    }

    private func advance(_ seconds: Int) { clock.advance(by: .seconds(seconds)) }

    @Test("idle starts at the last input once the threshold passes, and ends at the next input")
    func transitions() {
        let monitor = makeMonitor()
        monitor.start(recorder.record)
        advance(55)
        #expect(recorder.transitions.isEmpty)
        advance(5) // poll at 60: one minute without input
        #expect(recorder.transitions == ["started 0"])
        #expect(monitor.isIdle)
        advance(32)
        source.input() // at 92, seen by the poll at 95
        advance(3)
        #expect(recorder.transitions == ["started 0", "ended 92"])
        #expect(!monitor.isIdle)
        advance(60) // poll at 155: idle since 92
        #expect(recorder.transitions == ["started 0", "ended 92", "started 92"])
    }

    @Test("input before the threshold keeps the user active")
    func activeInput() {
        let monitor = makeMonitor()
        monitor.start(recorder.record)
        for _ in 0..<10 {
            advance(30)
            source.input()
        }
        #expect(recorder.transitions.isEmpty)
        #expect(!monitor.isIdle)
    }

    @Test("a threshold change applies at the next poll; raising it does not end idle")
    func thresholdChange() {
        settings.setValue(5, for: AppSettings.idleThresholdMinutes)
        let monitor = makeMonitor()
        monitor.start(recorder.record)
        advance(120)
        #expect(recorder.transitions.isEmpty)
        settings.setValue(1, for: AppSettings.idleThresholdMinutes)
        advance(5)
        #expect(recorder.transitions == ["started 0"])
        settings.setValue(60, for: AppSettings.idleThresholdMinutes)
        advance(60)
        #expect(recorder.transitions == ["started 0"]) // only input ends idle
    }

    @Test("stop ends idle at the clock's time, then nothing is reported or polled")
    func stop() {
        let monitor = makeMonitor()
        monitor.start(recorder.record)
        advance(100)
        monitor.stop()
        #expect(recorder.transitions == ["started 0", "ended 100"])
        #expect(clock.pendingCount == 0)
        source.input()
        advance(300)
        monitor.stop()
        #expect(recorder.transitions == ["started 0", "ended 100"])
    }

    @Test("stop while active reports nothing; start again begins fresh")
    func restart() {
        let monitor = makeMonitor()
        monitor.start(recorder.record)
        advance(30)
        monitor.stop()
        #expect(recorder.transitions.isEmpty)
        monitor.start(recorder.record)
        advance(30) // input last at 0: idle for a minute at 60
        #expect(recorder.transitions == ["started 0"])
        #expect(clock.pendingCount == 1)
    }

    @Test("a poll from an earlier run reports nothing to the current run")
    func stalePoll() throws {
        let scheduler = ManualScheduler()
        let monitor = IdleMonitor(source: source, clock: clock, scheduler: scheduler, settings: settings)
        monitor.start(recorder.record)
        let oldPoll = try #require(scheduler.last)
        clock.advance(by: .seconds(120))
        monitor.stop()
        monitor.start(recorder.record)
        oldPoll() // was in flight when stop() ran
        #expect(recorder.transitions.isEmpty)
        #expect(!monitor.isIdle)
    }

    @Test("the handler may stop the monitor; the report arrives before stop() returns, in order")
    func reentrantStop() throws {
        let monitor = makeMonitor()
        let recorder = recorder
        monitor.start { [weak monitor] transition in
            recorder.record(transition)
            if case .started = transition { monitor?.stop() }
        }
        advance(60)
        #expect(recorder.transitions == ["started 0", "ended 60"])
        #expect(clock.pendingCount == 0)
    }

    @Test("a gap of at least the threshold between polls (sleep) is reported as idle")
    func missedPolls() throws {
        let scheduler = ManualScheduler()
        let monitor = IdleMonitor(source: source, clock: clock, scheduler: scheduler, settings: settings)
        monitor.start(recorder.record)
        let poll = try #require(scheduler.last)
        clock.advance(by: .seconds(10))
        source.input()
        poll() // at 10: input at 10
        clock.advance(by: .seconds(590)) // asleep, no polls
        source.input()
        poll() // at 600: woken by input
        #expect(recorder.transitions == ["started 10", "ended 600"])
        #expect(!monitor.isIdle)
        clock.advance(by: .seconds(5))
        poll()
        #expect(recorder.transitions == ["started 10", "ended 600"])
    }

    @Test("a handler that stops the monitor on a caught-up start still gets the end")
    func missedPollsReentrantStop() throws {
        let scheduler = ManualScheduler()
        let monitor = IdleMonitor(source: source, clock: clock, scheduler: scheduler, settings: settings)
        let recorder = recorder
        monitor.start { [weak monitor] transition in
            recorder.record(transition)
            if case .started = transition { monitor?.stop() }
        }
        let poll = try #require(scheduler.last)
        clock.advance(by: .seconds(10))
        source.input()
        poll()
        clock.advance(by: .seconds(590))
        source.input()
        poll()
        #expect(recorder.transitions == ["started 10", "ended 600"])
        #expect(!monitor.isIdle)
    }

    @Test("an unusable reading is ignored; a negative one counts as input now")
    func badReadings() {
        let nan = makeMonitor(source: FixedIdleSource(seconds: .nan))
        nan.start(recorder.record)
        advance(120)
        nan.stop()
        let negative = makeMonitor(source: FixedIdleSource(seconds: -5))
        negative.start(recorder.record)
        advance(120)
        negative.stop()
        #expect(recorder.transitions.isEmpty)
    }
}

@MainActor
@Suite("Idle detection end to end")
struct IdleEndToEndTests {
    @Test("idle while paused stores nothing for the paused time; idle time in an app is stored as idle")
    func idleAndPause() throws {
        let harness = Harness()
        let settings = InMemorySettingsStore()
        settings.setValue(1, for: AppSettings.idleThresholdMinutes)
        let input = FakeIdleSource(clock: harness.clock)
        let repository = try DatabaseManager.inMemory().activityRepository()
        let writer = RepositoryRecordWriter(repository: repository)
        let pipeline = ActivityPipeline(
            filter: PrivacyFilter(), writer: writer, source: "test", calendar: AggregationFixture.utc
        )
        let monitor = IdleMonitor(source: input, clock: harness.clock, scheduler: harness.clock, settings: settings)
        harness.coordinator.startSignals(pipeline.receive)
        monitor.start { transition in MainActor.assumeIsolated { pipeline.receive(transition) } }

        harness.clock.advance(by: .seconds(10))
        input.input()
        harness.store.pause() // t=10, by input; idle is detected at 70 while paused
        harness.clock.advance(by: .seconds(105))
        #expect(monitor.isIdle)
        input.input()
        harness.store.resume() // t=115: snapshot; the poll at 120 ends idle at 115
        harness.clock.advance(by: .seconds(65))
        // No input since 115: idle from 115, detected at 175, ended by input at 300.
        harness.clock.advance(by: .seconds(120))
        input.input()
        harness.clock.advance(by: .seconds(5))
        harness.coordinator.stop() // t=305
        monitor.stop()
        writer.waitUntilIdle()

        let events = try repository.events(overlapping: DateInterval(start: .distantPast, end: .distantFuture))
        let spans = events.map { "\($0.kind) \(Int($0.startedAt.timeIntervalSinceReferenceDate))-"
            + "\(Int($0.endedAt.timeIntervalSinceReferenceDate))" }
        #expect(spans == ["app 0-10", "idle 115-300", "app 300-305"])
    }
}
