import Foundation
import Testing
@testable import UnrealityCore

@Suite("Daily summary storage (#179)")
struct DailySummaryRepositoryTests {
    /// 2026-12-02 00:00 UTC.
    private static let start = Date(timeIntervalSince1970: 1_796_169_600)

    private static func day(_ index: Int) -> DateInterval {
        DateInterval(start: start.addingTimeInterval(TimeInterval(index) * 86_400), duration: 86_400)
    }

    private static func summary(_ index: Int, text: String = "Built the daily rollup.") -> DailySummaryRecord {
        DailySummaryRecord(day: day(index), state: .summarized(DailySummary(
            day: day(index), text: text, model: "fake-model", inputTokens: 300, outputTokens: 60
        )))
    }

    private static let everything = DateInterval(start: start.addingTimeInterval(-40 * 86_400), duration: 80 * 86_400)

    @Test("summaries, markers and pending days round-trip, oldest first, one row per day")
    func roundTrip() throws {
        let repository = try DatabaseManager.inMemory().dailySummaryRepository()
        let records = [
            Self.summary(0),
            DailySummaryRecord(day: Self.day(1), state: .noSummary(.incomplete)),
            DailySummaryRecord(day: Self.day(2), state: .noActivity),
            DailySummaryRecord(day: Self.day(3), state: .pending(attempts: 2))
        ]
        for record in records.reversed() { try repository.save(record) }
        #expect(try repository.records(in: Self.everything) == records)
        #expect(try repository.records(in: DateInterval(start: Self.day(1).start, end: Self.day(3).start))
            == Array(records[1...2]), "half-open on the day's start")
        // Saving the day again replaces its row: a summary overwrites the pending marker.
        try repository.save(Self.summary(3, text: "Later."))
        #expect(try repository.records(in: Self.day(3)) == [Self.summary(3, text: "Later.")])
        for reason in HourlySummaryGapReason.allCases {
            try repository.save(DailySummaryRecord(day: Self.day(1), state: .noSummary(reason)))
            #expect(try repository.records(in: Self.day(1)).map(\.state) == [.noSummary(reason)])
        }
    }

    @Test("a row this version cannot read comes back as final")
    func unreadable() throws {
        let database = try DatabaseManager.inMemory()
        let repository = database.dailySummaryRepository()
        try repository.save(Self.summary(0))
        try database.insertDailySummaryRow(day: Self.day(1), status: "rewritten_by_a_newer_build")
        try database.insertDailySummaryRow(day: Self.day(2), status: "no_summary", gapReason: "a_newer_reason")
        try database.insertDailySummaryRow(day: Self.day(3), status: "summarized") // no text
        let records = try repository.records(in: Self.everything)
        #expect(records.dropFirst().map(\.state) == [.unreadable, .unreadable, .unreadable])
        #expect(records.first == Self.summary(0))
        let allFinal = records.allSatisfy(\.isFinal)
        #expect(allFinal)
    }

    @Test("an unreadable record, or a summary of another day, is refused")
    func refused() throws {
        let repository = try DatabaseManager.inMemory().dailySummaryRepository()
        #expect(throws: StorageError.unstorableSummaryRecord) {
            try repository.save(DailySummaryRecord(day: Self.day(0), state: .unreadable))
        }
        let other = DailySummary(day: Self.day(1), text: "x", model: "m", inputTokens: 1, outputTokens: 1)
        #expect(throws: StorageError.unstorableSummaryRecord) {
            try repository.save(DailySummaryRecord(day: Self.day(0), state: .summarized(other)))
        }
        #expect(try repository.records(in: Self.everything).isEmpty)
    }

    @Test("description and dump never show the summary text")
    func redacted() {
        let record = Self.summary(0, text: "Drafted the ACME contract")
        var dumped = ""
        dump(record, to: &dumped)
        for shown in ["\(record)", String(reflecting: record), dumped] {
            #expect(!shown.contains("ACME"))
        }
    }

    @Test("retention deletes day summaries with the hourly ones, by the day's start")
    func retention() throws {
        let database = try DatabaseManager.inMemory()
        let rawDirectory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let days = database.dailySummaryRepository()
        for index in [-3, -2, -1, 0] { try days.save(Self.summary(index)) }
        let settings = InMemorySettingsStore()
        settings.setValue(2, for: AppSettings.contentRetentionDays)
        // Noon on day 0: the cutoff is noon on day -2, which day -2 started before.
        let time = FakeTime(start: Self.start.addingTimeInterval(12 * 3_600))
        let job = RetentionJob(
            captures: try database.captureRepository(rawDirectory: rawDirectory), activity: nil, presence: nil,
            summaries: database.hourlySummaryRepository(), settings: settings, clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(report.failures.isEmpty)
        #expect(report.summariesDeleted == 2)
        #expect(try days.records(in: Self.everything).map(\.day) == [Self.day(-1), Self.day(0)])
    }

    @Test("deleting by start counts hourly and day rows together; a day starting at the cutoff stays")
    func deleteByStart() throws {
        let database = try DatabaseManager.inMemory()
        let days = database.dailySummaryRepository()
        let hours = database.hourlySummaryRepository()
        for index in [-2, -1, 0] { try days.save(Self.summary(index)) }
        for offset in [-2, -1, 0, 1] {
            let hour = DateInterval(start: Self.start.addingTimeInterval(TimeInterval(offset) * 3_600), duration: 3_600)
            try hours.save(HourlySummaryRecord(hour: hour, state: .noActivity))
        }
        #expect(try hours.deleteRecords(hourStartedBefore: Self.start) == 4, "two hours and two days")
        #expect(try days.records(in: Self.everything).map(\.day) == [Self.day(0)])
        #expect(try hours.records(in: Self.everything).count == 2)
        #expect(try hours.deleteRecords(hourStartedBefore: .distantFuture) == 3)
        #expect(try days.records(in: Self.everything).isEmpty)
    }

    @Test("delete-all empties the day summaries")
    func deleteAll() throws {
        let database = try DatabaseManager.inMemory()
        try database.dailySummaryRepository().save(Self.summary(0))
        #expect(try database.deleteAllData() == DeleteAllResult(rowsDeleted: 1, filesDeleted: 0))
        #expect(try database.dailySummaryRepository().records(in: Self.everything).isEmpty)
    }
}
