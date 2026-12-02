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
/// last input before it and ends at the latest input seen, so the poll
/// interval only delays reporting. The handler runs on the scheduler's
/// thread; give a main-queue scheduler to a main-actor consumer.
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
    private let lock = NSLock()
    // Guarded by `lock`.
    private var work: ScheduledWork?
    private var handler: (@Sendable (IdleTransition) -> Void)?
    private var idleSince: Date?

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
        stop()
        lock.withLock { self.handler = handler }
        let work = scheduler.schedule(after: .zero, repeating: pollInterval) { [weak self] in self?.poll() }
        lock.withLock { self.work = work }
    }

    /// Stops polling. If the user was idle, reports `.ended` at the clock's
    /// time first, so a consumer is never left idle. Stop it after the
    /// capture boundary (pause or stop) so that report is ignored.
    public func stop() {
        let (work, handler, wasIdle) = lock.withLock {
            defer { self.work = nil; self.handler = nil; idleSince = nil }
            return (self.work, self.handler, idleSince != nil)
        }
        work?.cancel()
        if wasIdle { handler?(.ended(clock.now())) }
    }

    private func poll() {
        let seconds = source.secondsSinceLastInput()
        guard seconds.isFinite else { return }
        let since = max(seconds, 0)
        let lastInput = clock.now().addingTimeInterval(-since)
        let threshold = TimeInterval(settings.value(for: AppSettings.idleThresholdMinutes) * 60)
        let report: (@Sendable (IdleTransition) -> Void, IdleTransition)? = lock.withLock {
            guard let handler else { return nil }
            if let idleSince {
                guard lastInput.timeIntervalSince(idleSince) > Self.inputTolerance else { return nil }
                self.idleSince = nil
                return (handler, .ended(lastInput))
            }
            guard since >= threshold else { return nil }
            idleSince = lastInput
            return (handler, .started(lastInput))
        }
        if let report { report.0(report.1) }
    }
}
