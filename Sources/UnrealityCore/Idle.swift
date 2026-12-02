import Foundation

/// How long ago the user last touched the keyboard, mouse or trackpad.
/// The only thing idle detection reads: a number of seconds, never which
/// key or where the pointer is.
public protocol IdleSource: Sendable {
    func secondsSinceLastInput() -> TimeInterval
}

/// Test double for ``IdleSource``: input happens when ``input()`` is called,
/// timed by `clock` (usually a `FakeTime`).
public final class FakeIdleSource: IdleSource, @unchecked Sendable {
    private let clock: any WallClock
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var lastInput: Date

    /// Starts with input at the clock's current time.
    public init(clock: any WallClock) {
        self.clock = clock
        lastInput = clock.now()
    }

    /// Records input now.
    public func input() {
        let now = clock.now()
        lock.withLock { lastInput = now }
    }

    public func secondsSinceLastInput() -> TimeInterval {
        let now = clock.now()
        return lock.withLock { now.timeIntervalSince(lastInput) }
    }
}

/// A change reported by ``IdleMonitor``. Feed it to
/// `ActivityPipeline.receive(_:)`.
public enum IdleTransition: Sendable, Equatable {
    /// No input since the date (the last input), for at least the threshold.
    case started(Date)
    /// Input again; the date is the latest input seen (or the time the
    /// monitor was stopped).
    case ended(Date)
}

/// Polls an ``IdleSource`` and reports when the user becomes idle (no
/// input for the threshold in `AppSettings.idleThresholdMinutes`, re-read
/// on every poll, so a change applies without a restart) and when input
/// resumes (#18).
///
/// Transitions are dated by the input, not by the poll: idle starts at the
/// last input before it, and ends at the latest input seen by the poll that
/// notices it, so the end can be up to one poll interval late.
///
/// Thread-safe: `start`, `stop` and polls are serialised by one recursive
/// lock, and the handler is called while it is held, so transitions arrive
/// in order and none arrives after `stop()` returns. The handler runs on
/// the scheduler's thread, or on the caller's for the report from `stop()`;
/// give a main-queue scheduler and call `stop()` on the main actor for a
/// main-actor consumer. The handler may call `start` or `stop`, but must
/// not wait on another thread that calls them or `isIdle`; and while it
/// runs, those calls on other threads wait, so keep it short.
///
/// Missed polls are caught up: if the last input moved forward by at least
/// the threshold since the previous poll without a poll seeing idle (the
/// Mac slept), the gap is reported as idle (`.started` at the previous last
/// input, then `.ended`). This cannot tell sleep from a process that did not
/// run while the user worked (a debugger stop, long App Nap deferral) or a
/// forward clock step; those err towards idle. Activity reported between
/// waking and the next poll moves the idle start to it (the aggregator
/// never goes back in time), so capture wiring still needs sleep and wake
/// boundaries.
///
/// The monitor does not know about pause or exclusions. That is enforced
/// downstream: `SpanAggregator` stores no idle time for paused, stopped or
/// excluded intervals.
public final class IdleMonitor: @unchecked Sendable {
    public static let defaultPollInterval: Duration = .seconds(5)
    /// Input this close after the start of idle is jitter between the two
    /// clocks, not new input.
    static let inputTolerance: TimeInterval = 1

    private let source: any IdleSource
    private let clock: any WallClock
    private let scheduler: any Scheduler
    private let settings: any SettingsStore
    private let pollInterval: Duration
    private let lock = NSRecursiveLock()
    // Guarded by `lock`.
    private var work: ScheduledWork?
    private var handler: (@Sendable (IdleTransition) -> Void)?
    private var idleSince: Date?
    /// The last input seen by the previous poll of this run.
    private var previousInput: Date?
    /// Bumped by every `start` and `stop`, so a poll from an earlier run does nothing.
    private var generation = 0

    public init(
        source: any IdleSource,
        clock: any WallClock,
        scheduler: any Scheduler,
        settings: any SettingsStore,
        pollInterval: Duration = defaultPollInterval
    ) {
        self.source = source
        self.clock = clock
        self.scheduler = scheduler
        self.settings = settings
        self.pollInterval = pollInterval
    }

    /// Whether the last poll found the user idle.
    public var isIdle: Bool { lock.withLock { idleSince != nil } }

    /// Starts polling (first poll right away), reporting to `handler`.
    /// Calling it again stops the previous run first.
    public func start(_ handler: @escaping @Sendable (IdleTransition) -> Void) {
        lock.withLock {
            stop()
            self.handler = handler
            let run = generation
            work = scheduler.schedule(after: .zero, repeating: pollInterval) { [weak self] in self?.poll(run) }
        }
    }

    /// Stops polling. If the user was idle, reports `.ended` at the clock's
    /// time first, so a consumer is never left idle. Stop it after the
    /// capture boundary (pause or stop) so that report is ignored.
    public func stop() {
        lock.withLock {
            generation += 1
            work?.cancel()
            work = nil
            let handler = handler
            let wasIdle = idleSince != nil
            self.handler = nil
            idleSince = nil
            previousInput = nil
            if wasIdle { handler?(.ended(clock.now())) }
        }
    }

    private func poll(_ run: Int) {
        lock.withLock {
            guard run == generation, let handler else { return }
            let seconds = source.secondsSinceLastInput()
            guard seconds.isFinite else { return }
            let since = max(seconds, 0)
            let lastInput = clock.now().addingTimeInterval(-since)
            let threshold = TimeInterval(settings.value(for: AppSettings.idleThresholdMinutes) * 60)
            defer { if run == generation { previousInput = lastInput } }
            if idleSince == nil, let previousInput, lastInput.timeIntervalSince(previousInput) >= threshold {
                // No poll ran through a gap of at least the threshold: report it as an idle
                // episode, so a handler that stops the monitor on `.started` still gets `.ended`.
                idleSince = previousInput
                handler(.started(previousInput))
                guard run == generation else { return }
                idleSince = nil
                handler(.ended(lastInput))
                return
            }
            if let idleSince {
                guard lastInput.timeIntervalSince(idleSince) > Self.inputTolerance else { return }
                self.idleSince = nil
                handler(.ended(lastInput))
                return
            }
            guard since >= threshold else { return }
            idleSince = lastInput
            handler(.started(lastInput))
        }
    }
}
