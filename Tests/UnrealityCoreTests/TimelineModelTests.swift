import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("Timeline view model")
struct TimelineModelTests {
    private struct ReadFailure: Error {}

    /// New York: 2026-03-08 is 23 hours long, 2026-11-01 is 25.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        let components = DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
        return try #require(Self.calendar.date(from: components))
    }

    private func app(_ bundleID: String?, _ start: Date, _ end: Date, session: Int64?) -> TimelineEvent {
        TimelineEvent(appBundleID: bundleID, startedAt: start, endedAt: end, sessionID: session)
    }

    private func model(
        now: Date, _ reader: FakeTimelineReader, blocklist: Blocklist = .empty, calendar: Calendar = Self.calendar
    ) -> TimelineModel {
        let filter = PrivacyFilter(rules: PrivacyRules(blocklist: blocklist))
        return TimelineModel(reader: reader, clock: FakeTime(start: now), privacyFilter: filter, calendar: calendar)
    }

    private func loadedDay(_ model: TimelineModel) throws -> TimelineDay {
        guard case let .loaded(day) = model.state else {
            Issue.record("expected loaded, got \(model.state)")
            throw ReadFailure()
        }
        return day
    }

    @Test("starts on the clock's local day, loading until the read completes")
    func loadsToday() async throws {
        let reader = FakeTimelineReader()
        let model = model(now: try date(6, 10, 1), reader)
        #expect(model.selectedDay == DateInterval(start: try date(6, 10, 0), end: try date(6, 11, 0)))
        #expect(model.isToday)
        #expect(!model.canShowNextDay)
        let task = model.showToday()
        #expect(model.state == .loading)
        await task.value
        #expect(try loadedDay(model).isEmpty)
        #expect(reader.requestedIntervals == [model.selectedDay])
    }

    @Test("sessions are clipped to the selected day, with gaps between them")
    func clipsAndGaps() async throws {
        let reader = FakeTimelineReader(sessions: [
            ActivitySession(id: 1, startedAt: try date(6, 9, 23), endedAt: try date(6, 10, 1)),
            ActivitySession(id: 2, startedAt: try date(6, 10, 9), endedAt: try date(6, 10, 11)),
            ActivitySession(id: 3, startedAt: try date(6, 10, 23), endedAt: try date(6, 11, 2))
        ])
        let model = model(now: try date(6, 12, 12), reader)
        await model.show(dayContaining: try date(6, 10, 12)).value
        let day = try loadedDay(model)
        #expect(day.entries.map(\.interval) == [
            DateInterval(start: try date(6, 10, 0), end: try date(6, 10, 1)),
            DateInterval(start: try date(6, 10, 1), end: try date(6, 10, 9)),
            DateInterval(start: try date(6, 10, 9), end: try date(6, 10, 11)),
            DateInterval(start: try date(6, 10, 11), end: try date(6, 10, 23)),
            DateInterval(start: try date(6, 10, 23), end: try date(6, 11, 0))
        ])
        if case .gap = day.entries[1] {} else { Issue.record("expected a gap") }
        let sessions = day.sessions
        #expect(sessions.map(\.continuesFromPreviousDay) == [true, false, false])
        #expect(sessions.map(\.continuesToNextDay) == [false, false, true])
        #expect(day.trackedDuration == 4 * 3600)
    }

    @Test("an open session extends to now, and nothing after now is shown")
    func openSessionStopsAtNow() async throws {
        let reader = FakeTimelineReader(sessions: [ActivitySession(id: 1, startedAt: try date(6, 10, 8))])
        let model = model(now: try date(6, 10, 10, 30), reader)
        await model.showToday().value
        let session = try #require(try loadedDay(model).sessions.first)
        #expect(session.interval == DateInterval(start: try date(6, 10, 8), end: try date(6, 10, 10, 30)))
        #expect(session.isOpen)
        #expect(!session.continuesToNextDay)
    }

    @Test("app time is summed per session, longest first; idle and other sessions' events are left out")
    func appUsage() async throws {
        let reader = FakeTimelineReader(
            sessions: [ActivitySession(id: 7, startedAt: try date(6, 9, 23), endedAt: try date(6, 10, 2))],
            events: [
                app("com.example.editor", try date(6, 9, 23), try date(6, 10, 0, 30), session: 7),
                app("com.example.browser", try date(6, 10, 0, 30), try date(6, 10, 1), session: 7),
                app("com.example.browser", try date(6, 10, 1), try date(6, 10, 2), session: 7),
                app("com.example.other", try date(6, 10, 1), try date(6, 10, 2), session: 8),
                app(nil, try date(6, 10, 1), try date(6, 10, 2), session: nil)
            ]
        )
        let model = model(now: try date(6, 11, 0), reader)
        await model.show(dayContaining: try date(6, 10, 5)).value
        let apps = try #require(try loadedDay(model).sessions.first).apps
        #expect(apps == [
            TimelineAppUsage(bundleID: "com.example.browser", duration: 5400),
            TimelineAppUsage(bundleID: "com.example.editor", duration: 1800)
        ])
    }

    @Test("a failed read shows the error state, and a retry recovers")
    func failureAndRetry() async throws {
        let reader = FakeTimelineReader()
        reader.error = ReadFailure()
        let model = model(now: try date(6, 10, 12), reader)
        await model.reload().value
        #expect(model.state == .failed)
        reader.error = nil
        await model.reload().value
        #expect(try loadedDay(model).isEmpty)
    }

    @Test("previous and next day navigate by local day and stop at today")
    func navigation() async throws {
        let reader = FakeTimelineReader()
        let model = model(now: try date(6, 10, 12), reader)
        await model.showPreviousDay().value
        #expect(model.selectedDay.start == (try date(6, 9, 0)))
        #expect(!model.isToday)
        #expect(model.canShowNextDay)
        await model.showNextDay().value
        #expect(model.isToday)
        await model.showNextDay().value
        #expect(model.selectedDay.start == (try date(6, 10, 0)))
        #expect(reader.requestedIntervals.count == 2)
    }

    @Test("day boundaries follow daylight-saving changes in the calendar's time zone")
    func daylightSaving() async throws {
        let reader = FakeTimelineReader()
        let model = model(now: try date(11, 3, 12), reader)
        await model.showPreviousDay().value
        await model.showPreviousDay().value
        #expect(model.selectedDay == DateInterval(start: try date(11, 1, 0), end: try date(11, 2, 0)))
        #expect(model.selectedDay.duration == 25 * 3600)
        await model.show(dayContaining: try date(3, 8, 12)).value
        #expect(model.selectedDay.duration == 23 * 3600)
        await model.showNextDay().value
        #expect(model.selectedDay.start == (try date(3, 9, 0)))
    }

    @Test("the repository reader returns stored sessions and events")
    func repositoryReader() async throws {
        let repository = try DatabaseManager.inMemory().activityRepository()
        let session = try repository.startSession(at: try date(6, 10, 9))
        try repository.insert(
            try TestEvents.event(.app, from: try date(6, 10, 9), to: try date(6, 10, 10), sessionID: session.id)
        )
        try repository.endSession(id: try #require(session.id), at: try date(6, 10, 10))
        let reader = RepositoryTimelineReader { repository }
        let model = TimelineModel(
            reader: reader, clock: FakeTime(start: try date(6, 10, 12)),
            privacyFilter: PrivacyFilter(), calendar: Self.calendar
        )
        await model.showToday().value
        let shown = try #require(try loadedDay(model).sessions.first)
        #expect(shown.interval.duration == 3600)
        #expect(shown.apps == [TimelineAppUsage(bundleID: "com.example.editor", duration: 3600)])
    }

    @Test("apps excluded now are hidden from earlier sessions, their time shown as a gap")
    func excludedAppsHidden() async throws {
        let reader = FakeTimelineReader(
            sessions: [ActivitySession(id: 1, startedAt: try date(6, 10, 9), endedAt: try date(6, 10, 12))],
            events: [
                app("com.example.editor", try date(6, 10, 9), try date(6, 10, 10), session: 1),
                app("com.example.secret", try date(6, 10, 10), try date(6, 10, 11), session: 1),
                app("com.example.editor", try date(6, 10, 11), try date(6, 10, 12), session: 1)
            ]
        )
        let blocklist = Blocklist(bundleIDPatterns: ["com.example.secret"])
        let model = model(now: try date(6, 10, 13), reader, blocklist: blocklist)
        await model.showToday().value
        let day = try loadedDay(model)
        #expect(day.entries.map(\.interval.start) == [try date(6, 10, 9), try date(6, 10, 10), try date(6, 10, 11)])
        if case .gap = day.entries[1] {} else { Issue.record("expected the excluded hour as a gap") }
        #expect(day.sessions.flatMap(\.apps).map(\.bundleID) == ["com.example.editor", "com.example.editor"])
        #expect(day.trackedDuration == 2 * 3600)
    }

    @Test("a day that starts at 01:00 (America/Santiago, 2026-09-06) and a session ending at midnight")
    func midnightDaylightSavingStart() async throws {
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let dayStart = try #require(santiago.date(from: DateComponents(year: 2026, month: 9, day: 6, hour: 12)))
            .addingTimeInterval(-11 * 3600)
        let reader = FakeTimelineReader(sessions: [
            ActivitySession(id: 1, startedAt: dayStart.addingTimeInterval(-3600), endedAt: dayStart)
        ])
        let model = model(now: dayStart.addingTimeInterval(36 * 3600), reader, calendar: santiago)
        await model.showPreviousDay().value
        #expect(model.selectedDay.start == dayStart)
        #expect(santiago.component(.hour, from: dayStart) == 1)
        #expect(model.selectedDay.duration == 23 * 3600)
        #expect(try loadedDay(model).isEmpty)
        await model.showPreviousDay().value
        let session = try #require(try loadedDay(model).sessions.first)
        #expect(session.interval.end == dayStart)
        #expect(!session.continuesToNextDay)
    }

    @Test("a newer load wins over an older one that finishes later")
    func staleLoadIgnored() async throws {
        let reader = FakeTimelineReader(sessions: [
            ActivitySession(id: 1, startedAt: try date(6, 9, 9), endedAt: try date(6, 9, 10))
        ])
        reader.holdsReads = true
        let model = model(now: try date(6, 10, 12), reader)
        let older = model.showPreviousDay()
        while reader.heldReadCount < 1 { await Task.yield() }
        let newer = model.showToday()
        while reader.heldReadCount < 2 { await Task.yield() }
        reader.releaseHeldRead(at: 1)
        await newer.value
        reader.releaseHeldRead(at: 0)
        await older.value
        #expect(model.isToday)
        #expect(try loadedDay(model).isEmpty)
    }

    @Test("after midnight, a timeline showing today moves to the new today")
    func dayChange() async throws {
        let time = FakeTime(start: try date(6, 10, 23))
        let filter = PrivacyFilter(rules: PrivacyRules(blocklist: .empty))
        let model = TimelineModel(
            reader: FakeTimelineReader(), clock: time, privacyFilter: filter, calendar: Self.calendar
        )
        await model.showToday().value
        time.advance(by: .seconds(2 * 3600))
        #expect(!model.isToday)
        await model.clockDidChange().value
        #expect(model.selectedDay.start == (try date(6, 11, 0)))
        await model.showPreviousDay().value
        time.advance(by: .seconds(24 * 3600))
        await model.clockDidChange().value
        #expect(model.selectedDay.start == (try date(6, 10, 0)))
    }
}
