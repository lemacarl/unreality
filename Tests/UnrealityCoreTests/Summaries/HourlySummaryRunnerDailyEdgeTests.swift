import Foundation
import Testing
@testable import UnrealityCore

@Suite("Hourly summary runner: daily rollup edges (#179)", .timeLimit(.minutes(1)))
struct HourlySummaryRunnerDailyEdgeTests {
    private typealias Rig = RunnerRig

    /// 2026-12-02 00:00:10 UTC: hour 23 of yesterday is complete, but the
    /// day is not due until 00:00:30.
    private static let justAfterMidnight = Rig.yesterday.end.addingTimeInterval(10)

    @Test("the day's readiness uses the clock's time at the day's call")
    func nowFromClock() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client, now: Self.justAfterMidnight)
        try rig.activity(inHour: -11) // 23:00 yesterday
        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "the hour only: the day is not due yet")
        #expect(try rig.dayRecords()[Rig.yesterday] == nil, "a day not ready stores nothing")

        rig.time.advance(by: .seconds(21))
        await rig.runner.runOnce()
        #expect(client.requests.count == 2)
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("the time read for the day comes after the hours' calls, not from the run's start")
    func nowAfterHours() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client, now: Self.justAfterMidnight)
        try rig.activity(inHour: -11)
        rig.runner.trigger()
        await client.waitForCalls(1)
        rig.time.advance(by: .seconds(21)) // while the hour's call is under way
        client.release()
        await client.waitForCalls(2)
        client.release()
        await rig.runner.waitUntilIdle()
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("days are rolled up oldest first")
    func oldestFirst() async throws {
        let client = FakeAIClient(results: [.success(FakeAIClient.defaultResponse), .failure(.refused)])
        let rig = try Rig(client: client)
        let hour = DateInterval(start: Rig.dayBefore.start.addingTimeInterval(12 * 3_600), duration: 3_600)
        try rig.summaries.save(HourlySummaryRecord(hour: hour, state: .summarized(HourlySummary(
            hour: hour, text: "Older work.", model: "fake-model", inputTokens: 1, outputTokens: 1
        ))))
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(client.requests.count == 3)
        #expect(try rig.dayRecords()[Rig.dayBefore] == .noSummary(.refused), "the older day got the second reply")
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("with a 2-day content window yesterday is rolled up and the day before is not")
    func twoDayWindow() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client)
        rig.settings.setValue(2, for: AppSettings.contentRetentionDays)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(client.requests.count == 2)
        #expect(try rig.dayRecords().keys.sorted { $0.start < $1.start } == [Rig.yesterday])
    }

    @Test("no key ends the run without counting the day")
    func missingKey() async throws {
        let client = FakeAIClient(results: [.success(FakeAIClient.defaultResponse), .failure(.missingAPIKey)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(rig.statuses.value.last == .missingAPIKey)
        #expect(try rig.dayRecords()[Rig.yesterday] == nil)
        await rig.runner.runOnce()
        #expect(client.requests.count == 3)
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("an hour given up ends the run before any day is sent")
    func hourGivenUp() async throws {
        let overloaded = AIClientError.overloaded(retryAfter: nil)
        let client = FakeAIClient(results: [.failure(overloaded)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        try rig.summaries.save(HourlySummaryRecord(
            hour: Rig.hour(-11), state: .pending(attempts: HourlySummaryRunner.maxAttempts - 1)
        ))
        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "the hour's last try only, no day request in the same run")
        #expect(try rig.dayRecords().isEmpty)
        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "the day had no summarised hour")
        #expect(try rig.dayRecords()[Rig.yesterday] == .noActivity)
    }

    @Test("after an eastward time zone change, a day mostly not covered by a stored day is still rolled up")
    func zoneChange() async throws {
        // 2026-12-03 00:30 UTC, 09:30 in Tokyo (UTC+9).
        let rig = try Rig(client: FakeAIClient(), now: Rig.yesterday.start.addingTimeInterval(48.5 * 3_600))
        for day in [Rig.dayBefore, Rig.yesterday] {
            try rig.days.save(DailySummaryRecord(day: day, state: .noActivity))
        }
        rig.zone.value = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
        await rig.runner.runOnce()
        let tokyoDec1 = DateInterval(start: Rig.yesterday.start.addingTimeInterval(-9 * 3_600), duration: 86_400)
        let tokyoDec2 = DateInterval(start: Rig.yesterday.start.addingTimeInterval(15 * 3_600), duration: 86_400)
        let records = try rig.dayRecords()
        #expect(records[tokyoDec1] == nil, "15 of its hours are in the stored UTC Dec 1")
        #expect(records[tokyoDec2] == .noActivity, "only 9 of its hours are")
    }
}
