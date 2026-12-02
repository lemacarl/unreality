import Foundation
import Observation

/// What the timeline reads from storage: read-only, async so the UI never
/// blocks on the database.
public protocol TimelineReader: Sendable {
    /// Sessions and events overlapping `interval`, as
    /// ``ActivityRepository/timelineRecords(overlapping:)``.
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
            try openedRepository().timelineRecords(overlapping: interval)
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
/// overlap the requested interval (presence samples taken in it), or
/// throws `error` when set. With `holdsReads`, each read waits until
/// ``releaseHeldRead(at:)``.
public final class FakeTimelineReader: TimelineReader, @unchecked Sendable {
    private let lock = NSLock()
    private let storedSessions: [ActivitySession]
    private let storedEvents: [TimelineEvent]
    private let storedPresence: [PresenceSample]
    private var storedError: (any Error)?
    private var intervals: [DateInterval] = []
    private var holding = false
    private var held: [CheckedContinuation<Void, Never>] = []

    public init(sessions: [ActivitySession] = [], events: [TimelineEvent] = [], presence: [PresenceSample] = []) {
        storedSessions = sessions
        storedEvents = events
        storedPresence = presence
    }

    public var error: (any Error)? {
        get { lock.withLock { storedError } }
        set { lock.withLock { storedError = newValue } }
    }

    public var holdsReads: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }

    /// Reads waiting for ``releaseHeldRead(at:)``, oldest first.
    public var heldReadCount: Int { lock.withLock { held.count } }

    public func releaseHeldRead(at index: Int) {
        lock.withLock { held.remove(at: index) }.resume()
    }

    /// The intervals requested so far, in order.
    public var requestedIntervals: [DateInterval] { lock.withLock { intervals } }

    public func records(overlapping interval: DateInterval) async throws -> TimelineRecords {
        if lock.withLock({ intervals.append(interval); return holding }) {
            await withCheckedContinuation { continuation in lock.withLock { held.append(continuation) } }
        }
        return try lock.withLock {
            if let storedError { throw storedError }
            return TimelineRecords(
                sessions: storedSessions.filter {
                    $0.startedAt < interval.end && ($0.endedAt ?? .distantFuture) > interval.start
                },
                events: storedEvents.filter { $0.startedAt < interval.end && $0.endedAt > interval.start },
                presence: storedPresence.filter { $0.sampledAt >= interval.start && $0.sampledAt < interval.end }
            )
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
/// Apps the privacy filter excludes now are hidden (shown as gaps), even
/// if their activity was stored before they were excluded.
@MainActor
@Observable
public final class TimelineModel {
    /// The selected day, local midnight to local midnight.
    public private(set) var selectedDay: DateInterval
    public private(set) var state: TimelineLoadState = .loading

    @ObservationIgnored private let reader: any TimelineReader
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let privacyFilter: PrivacyFilter
    @ObservationIgnored private var generation = 0
    /// Whether the selection was today, so a day change moves to the new today.
    @ObservationIgnored private var followsToday = true

    /// - Parameter privacyFilter: the app's single filter; its rules at
    ///   each load decide which apps are hidden.
    public init(
        reader: any TimelineReader,
        clock: any WallClock,
        privacyFilter: PrivacyFilter,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.reader = reader
        self.clock = clock
        self.privacyFilter = privacyFilter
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
        followsToday = isToday
        return reload()
    }

    /// Call when the calendar day or the time zone changed: a timeline
    /// showing today moves to the new today; another day is recomputed in
    /// the current time zone.
    @discardableResult
    public func clockDidChange() -> Task<Void, Never> {
        followsToday ? showToday() : show(dayContaining: selectedDay.start.addingTimeInterval(selectedDay.duration / 2))
    }

    /// Reads the selected day again.
    @discardableResult
    public func reload() -> Task<Void, Never> {
        generation += 1
        let current = generation
        let day = selectedDay
        let blocklist = privacyFilter.rules.blocklist
        state = .loading
        return Task { [reader] in
            let result: TimelineLoadState
            do {
                let records = try await reader.records(overlapping: day)
                result = .loaded(TimelineDay.build(
                    day: day, sessions: records.sessions, events: records.events, presence: records.presence,
                    now: clock.now(), excludes: { blocklist.excludes(bundleID: $0) }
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
