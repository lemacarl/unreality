import Foundation
import Testing
import UnrealityCore

@MainActor
@Suite("Timeline presence markers (#33)")
struct TimelinePresenceTests {
    private struct NotLoaded: Error {}
    private let midnight = Date(timeIntervalSince1970: 1_799_971_200) // a UTC midnight
    private let hour: TimeInterval = 3600

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func at(_ hours: Double) -> Date { midnight + hours * hour }
    private func sample(_ hours: Double, _ isPresent: Bool) -> PresenceSample {
        PresenceSample(sampledAt: at(hours), isPresent: isPresent)
    }

    private func load(
        _ reader: FakeTimelineReader, now hours: Double, blocklist: Blocklist = .empty
    ) async throws -> TimelineDay {
        let filter = PrivacyFilter(rules: PrivacyRules(blocklist: blocklist))
        let model = TimelineModel(
            reader: reader, clock: FakeTime(start: at(hours)), privacyFilter: filter, calendar: Self.calendar
        )
        await model.showToday().value
        guard case let .loaded(day) = model.state else { throw NotLoaded() }
        return day
    }

    @Test("each sample is shown in the session it was taken in; samples in gaps or after now are not")
    func samplesGoToTheirSession() async throws {
        let reader = FakeTimelineReader(
            sessions: [
                ActivitySession(id: 1, startedAt: at(9), endedAt: at(10)),
                ActivitySession(id: 2, startedAt: at(11))
            ],
            presence: [
                sample(9.5, false), sample(9, true), // unsorted on purpose
                sample(10, true),                    // the first session's end: in the gap
                sample(10.5, true),                  // in the gap
                sample(11.25, true),
                sample(12.5, true)                   // after now
            ]
        )
        let day = try await load(reader, now: 12)
        let sessions = day.sessions
        #expect(sessions.map(\.presence) == [[sample(9, true), sample(9.5, false)], [sample(11.25, true)]])
        #expect(sessions.map(\.presentCount) == [1, 1])
    }

    @Test("samples taken in an app excluded now are hidden with that app's time")
    func hiddenTimeHidesSamples() async throws {
        let excluded = "com.example.secret"
        let reader = FakeTimelineReader(
            sessions: [ActivitySession(id: 1, startedAt: at(9), endedAt: at(12))],
            events: [
                TimelineEvent(appBundleID: "com.example.editor", startedAt: at(9), endedAt: at(10), sessionID: 1),
                TimelineEvent(appBundleID: excluded, startedAt: at(10), endedAt: at(11), sessionID: 1),
                TimelineEvent(appBundleID: "com.example.editor", startedAt: at(11), endedAt: at(12), sessionID: 1)
            ],
            presence: [sample(9.5, true), sample(10.5, true), sample(11.5, false)]
        )
        let day = try await load(reader, now: 13, blocklist: Blocklist(bundleIDPatterns: [excluded]))
        #expect(day.sessions.map(\.presence) == [[sample(9.5, true)], [sample(11.5, false)]])
    }

    @Test("a session crossing midnight shows only today's samples; a sample at now or at a start is placed half-open")
    func edges() async throws {
        let reader = FakeTimelineReader(
            sessions: [
                ActivitySession(id: 1, startedAt: at(-1), endedAt: at(1)),
                ActivitySession(id: 2, startedAt: at(1), endedAt: at(2)),
                ActivitySession(id: 3, startedAt: at(3))
            ],
            presence: [sample(-0.5, true), sample(0, false), sample(1, true), sample(4, true)]
        )
        let sessions = try await load(reader, now: 4).sessions
        // Before midnight: the previous day. At 1: the second session's start. At now: not shown.
        #expect(sessions.map(\.presence) == [[sample(0, false)], [sample(1, true)], []])
    }

    @Test("build drops samples outside the day, even when a session crosses midnight")
    func buildClipsToTheDay() {
        let day = TimelineDay.build(
            day: DateInterval(start: at(0), end: at(24)),
            sessions: [ActivitySession(id: 1, startedAt: at(-1), endedAt: at(1))],
            events: [],
            presence: [sample(-0.5, true), sample(0.5, false)],
            now: at(30)
        )
        #expect(day.sessions.map(\.presence) == [[sample(0.5, false)]])
    }

    @Test("no samples means no markers, not absence")
    func noSamples() async throws {
        let reader = FakeTimelineReader(sessions: [ActivitySession(id: 1, startedAt: at(9), endedAt: at(10))])
        let session = try #require(try await load(reader, now: 12).sessions.first)
        #expect(session.presence.isEmpty)
        #expect(session.presentCount == 0)
    }
}
