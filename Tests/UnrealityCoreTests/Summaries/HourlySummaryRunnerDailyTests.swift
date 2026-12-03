import Foundation
import Testing
@testable import UnrealityCore

extension RunnerRig {
    /// 2026-12-01 and 2026-11-30 in UTC: the days before `now`'s day.
    static let yesterday = DateInterval(
        start: SummaryFixtures.hourStart.addingTimeInterval(-34 * 3_600), duration: 86_400
    )
    static let dayBefore = DateInterval(start: yesterday.start.addingTimeInterval(-86_400), duration: 86_400)

    func dayRecords() throws -> [DateInterval: DailySummaryRecord.State] {
        Dictionary(uniqueKeysWithValues: try days.records(in: Self.everything).map { ($0.day, $0.state) })
    }
}

@Suite("Hourly summary runner: daily rollup (#179)", .timeLimit(.minutes(1)))
struct HourlySummaryRunnerDailyTests {
    private typealias Rig = RunnerRig

    @Test("after the hours, the previous days are rolled up once, oldest first")
    func rollsUpOnce() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: 0)
        try rig.activity(inHour: -11) // 23:00 yesterday
        await rig.runner.runOnce()

        #expect(client.requests.count == 3, "two hours, then one day; the day before had nothing to send")
        #expect(try rig.dayRecords() == [
            Rig.dayBefore: .noActivity,
            Rig.yesterday: .summarized(DailySummary(
                day: Rig.yesterday, text: "Fake summary.", model: "fake-model", inputTokens: 0, outputTokens: 0
            ))
        ])
        #expect(rig.statuses.value == [.summarizing, .idle])

        await rig.runner.runOnce()
        #expect(client.requests.count == 3, "stored days are never sent again")
    }

    @Test("a deferred hour holds the day back until it is final")
    func waitsForHours() async throws {
        let client = FakeAIClient(results: [.failure(.overloaded(retryAfter: nil))])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(client.requests.count == 1)
        #expect(try rig.dayRecords().isEmpty, "the run ends at the deferred hour")

        await rig.runner.runOnce()
        #expect(client.requests.count == 3)
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("a transient error leaves the day pending until the next run; given up after 3 attempts")
    func transient() async throws {
        let overloaded = AIClientError.overloaded(retryAfter: nil)
        let client = FakeAIClient(results: [.success(FakeAIClient.defaultResponse)]
            + Array(repeating: .failure(overloaded), count: 3))
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)

        await rig.runner.runOnce()
        #expect(try rig.dayRecords()[Rig.yesterday] == .pending(attempts: 1))
        #expect(rig.statuses.value.last == .retrying(overloaded))
        await rig.runner.runOnce()
        #expect(try rig.dayRecords()[Rig.yesterday] == .pending(attempts: 2))
        await rig.runner.runOnce()
        #expect(try rig.dayRecords()[Rig.yesterday] == .noSummary(.gaveUp))
        #expect(rig.statuses.value.last == .idle)
        await rig.runner.runOnce()
        #expect(client.requests.count == 4, "one hour, three day attempts, nothing more")
    }

    @Test("a refused day is stored as no summary")
    func refused() async throws {
        let client = FakeAIClient(results: [.success(FakeAIClient.defaultResponse), .failure(.refused)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(try rig.dayRecords()[Rig.yesterday] == .noSummary(.refused))
    }

    @Test("an account error pauses the day too, uncounted, until resume()")
    func accountError() async throws {
        let client = FakeAIClient(results: [.success(FakeAIClient.defaultResponse), .failure(.billing)])
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(rig.statuses.value.last == .paused(.billing))
        #expect(try rig.dayRecords()[Rig.yesterday] == nil)
        await rig.runner.runOnce()
        #expect(client.requests.count == 2, "nothing is sent while paused")

        rig.runner.resume()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 3)
        if case .summarized? = try rig.dayRecords()[Rig.yesterday] {} else { Issue.record("day not summarised") }
    }

    @Test("days that started before the content window are not rolled up")
    func contentWindow() async throws {
        let client = FakeAIClient()
        let rig = try Rig(client: client)
        rig.settings.setValue(1, for: AppSettings.contentRetentionDays)
        try rig.activity(inHour: -11)
        await rig.runner.runOnce()
        #expect(client.requests.count == 1, "the hour only")
        #expect(try rig.dayRecords().isEmpty)
        #expect(rig.statuses.value.last == .idle)
    }

    @Test("stop during the day's call stores nothing for the day")
    func stopDuringDay() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        rig.runner.trigger()
        await client.waitForCalls(1)
        client.release()
        await client.waitForCalls(2)
        rig.runner.stop()
        await rig.runner.waitUntilIdle()
        #expect(client.requests.count == 2)
        #expect(try rig.dayRecords() == [Rig.dayBefore: .noActivity])
        #expect(client.maxConcurrent == 1, "one call at a time on the shared client")
    }

    @Test("switched off during the day's call: the reply is not stored")
    func offDuringDay() async throws {
        let client = GatedAIClient()
        let rig = try Rig(client: client)
        try rig.activity(inHour: -11)
        rig.runner.trigger()
        await client.waitForCalls(1)
        client.release()
        await client.waitForCalls(2)
        rig.settings.setValue(false, for: AppSettings.aiSummariesEnabled)
        client.release()
        await rig.runner.waitUntilIdle()
        #expect(try rig.dayRecords()[Rig.yesterday] == nil)
        #expect(rig.statuses.value.last == .off)
    }

    @Test("previous days are local days, 25 hours long across a daylight saving change")
    func previousDays() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let now = Date(timeIntervalSince1970: 1_793_638_800) // 2026-11-02 12:00 EST
        let days = HourlySummaryRunner.previousDays(before: now, in: zone)
        #expect(days == [
            DateInterval(start: Date(timeIntervalSince1970: 1_793_419_200), duration: 86_400), // Oct 31, EDT
            DateInterval(start: Date(timeIntervalSince1970: 1_793_505_600), duration: 90_000) // Nov 1, 25 hours
        ])
    }
}
