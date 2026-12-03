import Foundation
import Testing
@testable import UnrealityCore

/// Logs its retention calls into a `RecordingCaptureRepository`'s log, to
/// check their order, and can fail them.
private final class RecordingActivityRepository: ActivityRepository, @unchecked Sendable {
    struct Failure: Error {}

    private let lock = NSLock()
    private let log: RecordingCaptureRepository
    // Guarded by `lock`.
    private var cutoffs: [Date] = []
    private var failing = false

    init(log: RecordingCaptureRepository) { self.log = log }

    var cutoffsSeen: [Date] { lock.withLock { cutoffs } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }

    private func record(_ call: String, _ cutoff: Date, deleted: Int) throws -> Int {
        log.note(call)
        return try lock.withLock {
            cutoffs.append(cutoff)
            if failing { throw Failure() }
            return deleted
        }
    }

    func insert(_ event: FilteredEvent) throws -> ActivityEvent { throw Failure() }
    func events(overlapping interval: DateInterval) throws -> [ActivityEvent] { [] }
    func startSession(at date: Date) throws -> ActivitySession { throw Failure() }
    func endSession(id: Int64, at date: Date) throws {}
    func sessions(overlapping interval: DateInterval) throws -> [ActivitySession] { [] }
    func deleteEvents(endedBefore cutoff: Date) throws -> Int { try record("events", cutoff, deleted: 5) }
    func deleteSessions(endedBefore cutoff: Date) throws -> Int { try record("sessions", cutoff, deleted: 2) }
}

@Suite("Retention job: activity events and sessions (#130, fake clock)")
struct RetentionActivityTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    @Test("events, then sessions, are deleted with the content window's cutoff, before presence and the wipe")
    func orderAndCutoff() throws {
        let time = FakeTime(start: start)
        let captures = RecordingCaptureRepository()
        let activity = RecordingActivityRepository(log: captures)
        let presence = RecordingPresenceRepository()
        presence.onDelete { captures.note("presence") }
        let settings = InMemorySettingsStore()
        settings.setValue(7, for: AppSettings.contentRetentionDays)
        let job = RetentionJob(
            captures: captures, activity: activity, presence: presence, summaries: nil, settings: settings,
            clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(captures.calls == ["raw", "captures", "untracked", "events", "sessions", "presence", "wipe"])
        #expect(activity.cutoffsSeen == [start - 7 * day, start - 7 * day])
        #expect(report.eventsDeleted == 5)
        #expect(report.sessionsDeleted == 2)
        #expect(report.failures.isEmpty)
    }

    @Test("a failing activity step is reported with 0 deleted; the other steps still run")
    func failure() throws {
        let time = FakeTime(start: start)
        let captures = RecordingCaptureRepository()
        let activity = RecordingActivityRepository(log: captures)
        activity.fail(true)
        let job = RetentionJob(
            captures: captures, activity: activity, presence: nil, summaries: nil,
            settings: InMemorySettingsStore(), clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(report.failures.map { $0.step } == [.events, .sessions])
        #expect(report.eventsDeleted == 0 && report.sessionsDeleted == 0)
        #expect(captures.calls == ["raw", "captures", "untracked", "events", "sessions", "wipe"])
        #expect(!report.wipePending)
    }

    @Test("old events and closed sessions go; spanning and recent ones stay; an open session never goes")
    func deletesFromStorage() throws {
        let rawDirectory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let database = try DatabaseManager.inMemory()
        let activity = database.activityRepository()
        let settings = InMemorySettingsStore()
        settings.setValue(7, for: AppSettings.contentRetentionDays)
        let cutoff = start - 7 * day

        // Open since long before the window: never deleted.
        let open = try #require(try activity.startSession(at: start - 40 * day).id)
        let old = try session(activity, from: cutoff - 2 * day, to: cutoff - day)
        let spanning = try session(activity, from: cutoff - day, to: cutoff + day)
        let atCutoff = try session(activity, from: cutoff - day, to: cutoff)
        try activity.insert(TestEvents.event(.app, from: cutoff - 2 * day, to: cutoff - day, sessionID: old))
        try activity.insert(TestEvents.event(.web, from: cutoff - day, to: cutoff - 1, sessionID: spanning))
        try activity.insert(TestEvents.event(.idle, from: cutoff - 60, to: cutoff, sessionID: spanning))
        try activity.insert(TestEvents.event(.app, from: cutoff - 60, to: cutoff + 60, sessionID: spanning))
        try activity.insert(TestEvents.event(.app, from: start - 40 * day, to: start - 39 * day, sessionID: open))
        try activity.insert(TestEvents.event(.app, from: start - 60, to: start, sessionID: open))

        let time = FakeTime(start: start)
        let job = RetentionJob(
            captures: try database.captureRepository(rawDirectory: rawDirectory), activity: activity,
            presence: nil, summaries: nil, settings: settings, clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(report.failures.isEmpty)
        #expect(report.eventsDeleted == 3, "ended strictly before the cutoff, the open session's old one included")
        #expect(report.sessionsDeleted == 1)

        let everything = DateInterval(start: start - 50 * day, end: start + day)
        #expect(try activity.sessions(overlapping: everything).compactMap(\.id) == [open, spanning, atCutoff])
        let events = try activity.events(overlapping: everything)
        #expect(events.map(\.endedAt) == [cutoff, cutoff + 60, start], "an event ending at the cutoff stays")

        // Two days later the spanning session and its events have expired too.
        time.advance(by: .seconds(2 * day))
        let later = job.runNow()
        #expect(later.eventsDeleted == 2)
        #expect(later.sessionsDeleted == 2)
        #expect(try activity.sessions(overlapping: everything).compactMap(\.id) == [open])
        #expect(try activity.events(overlapping: everything).map(\.endedAt) == [start])
    }

    /// Stores a closed session and returns its id.
    private func session(_ activity: any ActivityRepository, from begin: Date, to end: Date) throws -> Int64 {
        let id = try #require(try activity.startSession(at: begin).id)
        try activity.endSession(id: id, at: end)
        return id
    }
}
