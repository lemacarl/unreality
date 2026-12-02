import Foundation
import Observation

/// Sessions and events read for the timeline.
public typealias TimelineRecords = (sessions: [ActivitySession], events: [ActivityEvent])

/// What the timeline reads from storage: read-only, async so the UI never
/// blocks on the database.
public protocol TimelineReader: Sendable {
    /// Sessions and events overlapping `interval` (as
    /// ``ActivityRepository/sessions(overlapping:)`` and
    /// ``ActivityRepository/events(overlapping:)``).
    func records(overlapping interval: DateInterval) async throws -> TimelineRecords
}

/// The real ``TimelineReader``: reads an `ActivityRepository` off the main
/// actor. The repository is opened on the first read (and again after a
/// failed open), so showing the timeline is what opens the database.
public final class RepositoryTimelineReader: TimelineReader, @unchecked Sendable {
    private let open: @Sendable () throws -> any ActivityRepository
    private let lock = NSLock()
    /// Guarded by `lock`.
    private var repository: (any ActivityRepository)?

    public init(open: @escaping @Sendable () throws -> any ActivityRepository) {
        self.open = open
    }

    public func records(overlapping interval: DateInterval) async throws -> TimelineRecords {
        try await Task.detached(priority: .userInitiated) { [self] in
            let opened = try openedRepository()
            return (try opened.sessions(overlapping: interval), try opened.events(overlapping: interval))
        }.value
    }

    private func openedRepository() throws -> any ActivityRepository {
        try lock.withLock {
            if let repository { return repository }
            let opened = try open()
            repository = opened
            return opened
        }
    }
}

/// Test double for ``TimelineReader``: returns the stored records that
/// overlap the requested interval, or throws `error` when set.
public final class FakeTimelineReader: TimelineReader, @unchecked Sendable {
    private let lock = NSLock()
    private var storedSessions: [ActivitySession]
    private var storedEvents: [ActivityEvent]
    private var storedError: (any Error)?
    private var intervals: [DateInterval] = []

    public init(sessions: [ActivitySession] = [], events: [ActivityEvent] = []) {
        storedSessions = sessions
        storedEvents = events
    }

    public var error: (any Error)? {
        get { lock.withLock { storedError } }
        set { lock.withLock { storedError = newValue } }
    }

    public var sessions: [ActivitySession] {
        get { lock.withLock { storedSessions } }
        set { lock.withLock { storedSessions = newValue } }
    }

    /// The intervals requested so far, in order.
    public var requestedIntervals: [DateInterval] { lock.withLock { intervals } }

    public func records(overlapping interval: DateInterval) async throws -> TimelineRecords {
        try lock.withLock {
            intervals.append(interval)
            if let storedError { throw storedError }
            let sessions = storedSessions.filter {
                $0.startedAt < interval.end && ($0.endedAt ?? .distantFuture) > interval.start
            }
            let events = storedEvents.filter { $0.startedAt < interval.end && $0.endedAt > interval.start }
            return (sessions, events)
        }
    }
}

/// What the timeline is showing.
public enum TimelineLoadState: Sendable, Equatable {
    case loading
    case loaded(TimelineDay)
    /// Reading failed. Carries no error text: show a generic message.
    case failed
}

/// View model for the day timeline. Day boundaries come from the injected
/// calendar (local midnight in its time zone, daylight-saving safe) and
/// "today" from the injected clock. Each navigation returns the load task,
/// so callers (tests) can await it; a newer load supersedes an older one.
@MainActor
@Observable
public final class TimelineModel {
    /// The selected day, local midnight to local midnight.
    public private(set) var selectedDay: DateInterval
    public private(set) var state: TimelineLoadState = .loading

    @ObservationIgnored private let reader: any TimelineReader
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var generation = 0

    public init(reader: any TimelineReader, clock: any WallClock, calendar: Calendar = .autoupdatingCurrent) {
        self.reader = reader
        self.clock = clock
        self.calendar = calendar
        selectedDay = Self.day(containing: clock.now(), in: calendar)
    }

    /// Whether the selected day is the clock's current day.
    public var isToday: Bool {
        let now = clock.now()
        return selectedDay.start <= now && now < selectedDay.end
    }

    /// Days after today have nothing to show, so the timeline stops there.
    public var canShowNextDay: Bool { selectedDay.end <= clock.now() }

    @discardableResult
    public func showToday() -> Task<Void, Never> { show(dayContaining: clock.now()) }

    @discardableResult
    public func showPreviousDay() -> Task<Void, Never> {
        show(dayContaining: selectedDay.start.addingTimeInterval(-1))
    }

    @discardableResult
    public func showNextDay() -> Task<Void, Never> {
        guard canShowNextDay else { return Task {} }
        return show(dayContaining: selectedDay.end)
    }

    @discardableResult
    public func show(dayContaining date: Date) -> Task<Void, Never> {
        selectedDay = Self.day(containing: date, in: calendar)
        return reload()
    }

    /// Reads the selected day again.
    @discardableResult
    public func reload() -> Task<Void, Never> {
        generation += 1
        let current = generation
        let day = selectedDay
        state = .loading
        return Task { [reader] in
            let result: TimelineLoadState
            do {
                let records = try await reader.records(overlapping: day)
                result = .loaded(TimelineDay.build(
                    day: day, sessions: records.sessions, events: records.events, now: clock.now()
                ))
            } catch {
                result = .failed
            }
            if current == generation { state = result }
        }
    }

    /// `dateInterval(of:for:)` rather than adding 24 hours: a day can be 23
    /// or 25 hours long, or start at 01:00 where daylight saving starts at
    /// midnight.
    static func day(containing date: Date, in calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: .day, for: date) ?? DateInterval(start: date, duration: 86_400)
    }
}
