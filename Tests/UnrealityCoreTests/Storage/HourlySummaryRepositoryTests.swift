import Foundation
import Testing
@testable import UnrealityCore

@Suite("Hourly summary storage (#151)")
struct HourlySummaryRepositoryTests {
    /// 2026-12-02 10:00 UTC.
    private static let start = Date(timeIntervalSince1970: 1_796_205_600)

    private static func hour(_ index: Int) -> DateInterval {
        DateInterval(start: start.addingTimeInterval(TimeInterval(index) * 3600), duration: 3600)
    }

    private static func summary(_ index: Int, text: String = "Worked on storage.") -> HourlySummaryRecord {
        HourlySummaryRecord(hour: hour(index), state: .summarized(HourlySummary(
            hour: hour(index), text: text, model: "fake-model", inputTokens: 120, outputTokens: 40
        )))
    }

    private static let everything = DateInterval(start: start.addingTimeInterval(-4 * 86_400), duration: 6 * 86_400)

    @Test("summaries, markers and pending hours round-trip, oldest first")
    func roundTrip() throws {
        let repository = try DatabaseManager.inMemory().hourlySummaryRepository()
        let records = [
            Self.summary(0),
            HourlySummaryRecord(hour: Self.hour(1), state: .noSummary(.refused)),
            HourlySummaryRecord(hour: Self.hour(2), state: .noActivity),
            HourlySummaryRecord(hour: Self.hour(3), state: .pending(attempts: 2))
        ]
        for record in records.reversed() { try repository.save(record) }
        #expect(try repository.records(in: Self.everything) == records)
        #expect(try repository.records(in: DateInterval(start: Self.hour(1).start, end: Self.hour(3).start))
            == Array(records[1...2]), "half-open on the hour's start")
        for reason in HourlySummaryGapReason.allCases {
            try repository.save(HourlySummaryRecord(hour: Self.hour(1), state: .noSummary(reason)))
            #expect(try repository.records(in: Self.hour(1)) == [HourlySummaryRecord(
                hour: Self.hour(1), state: .noSummary(reason)
            )])
        }
    }

    @Test("saving an hour again replaces its record: one row per hour")
    func replaces() throws {
        let repository = try DatabaseManager.inMemory().hourlySummaryRepository()
        try repository.save(HourlySummaryRecord(hour: Self.hour(0), state: .pending(attempts: 1)))
        try repository.save(HourlySummaryRecord(hour: Self.hour(0), state: .pending(attempts: 2)))
        #expect(try repository.records(in: Self.everything).map(\.state) == [.pending(attempts: 2)])
        try repository.save(Self.summary(0))
        #expect(try repository.records(in: Self.everything) == [Self.summary(0)])
        #expect(try repository.records(in: Self.everything).allSatisfy(\.isFinal))
    }

    @Test("a row this version cannot read comes back as final, and the other rows still do")
    func unreadable() throws {
        let database = try DatabaseManager.inMemory()
        let repository = database.hourlySummaryRepository()
        try repository.save(Self.summary(0))
        try database.insertSummaryRow(hour: Self.hour(1), status: "rewritten_by_a_newer_build")
        try database.insertSummaryRow(hour: Self.hour(2), status: "no_summary", gapReason: "a_newer_reason")
        try database.insertSummaryRow(hour: Self.hour(3), status: "summarized") // no text
        let records = try repository.records(in: Self.everything)
        #expect(records.map(\.state) == [
            records[0].state, .unreadable, .unreadable, .unreadable
        ])
        #expect(records.first == Self.summary(0))
        #expect(records.allSatisfy { $0.isFinal })
    }

    @Test("an unreadable record, or a summary of another hour, is refused")
    func refusesUnstorable() throws {
        let repository = try DatabaseManager.inMemory().hourlySummaryRepository()
        #expect(throws: StorageError.unstorableSummaryRecord) {
            try repository.save(HourlySummaryRecord(hour: Self.hour(0), state: .unreadable))
        }
        #expect(throws: StorageError.unstorableSummaryRecord) {
            try repository.save(HourlySummaryRecord(hour: Self.hour(1), state: Self.summary(0).state))
        }
        #expect(try repository.records(in: Self.everything).isEmpty)
    }

    @Test("a gap maps to its stored reason; a rejection does not keep its error")
    func gapReasons() {
        #expect(HourlySummaryGapReason(.refused) == .refused)
        #expect(HourlySummaryGapReason(.incomplete) == .incomplete)
        #expect(HourlySummaryGapReason(.rejected(.requestTooLarge)) == .rejected)
        #expect(HourlySummaryGapReason(.insufficientData) == .insufficientData)
        #expect(HourlySummaryGapReason(.ungrounded(.redactionMarker)) == .ungroundedMarker)
        #expect(HourlySummaryGapReason(.ungrounded(.unknownName)) == .ungroundedName)
        #expect(HourlySummaryGapReason(.ungrounded(.tooManyMinutes)) == .ungroundedMinutes)
    }

    @Test("description and dump never show the summary text")
    func redacted() {
        let record = Self.summary(0, text: "Secret project roadmap")
        var dumped = ""
        dump(record, to: &dumped)
        #expect(!"\(record)".contains("Secret"))
        #expect(!String(reflecting: record).contains("Secret"))
        #expect(!dumped.contains("Secret"))
    }

    @Test("deleting removes hours that started before the cutoff, also one that spans it")
    func deletes() throws {
        let repository = try DatabaseManager.inMemory().hourlySummaryRepository()
        for index in 0..<3 { try repository.save(Self.summary(index)) }
        let cutoff = Self.hour(1).start.addingTimeInterval(1800)
        #expect(try repository.deleteRecords(hourStartedBefore: cutoff) == 2)
        #expect(try repository.records(in: Self.everything) == [Self.summary(2)])
        #expect(try repository.deleteRecords(hourStartedBefore: Self.hour(2).start) == 0, "exactly at the cutoff stays")
    }

    @Test("retention deletes summaries older than the content window")
    func retention() throws {
        let database = try DatabaseManager.inMemory()
        let rawDirectory = TestCaptures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let summaries = database.hourlySummaryRepository()
        for index in [-50, -49, -48, -47, 0] { try summaries.save(Self.summary(index)) }
        let settings = InMemorySettingsStore()
        settings.setValue(2, for: AppSettings.contentRetentionDays)
        // Two days after hour 0 starts, plus half an hour: hour -48 spans the cutoff.
        let time = FakeTime(start: Self.start.addingTimeInterval(1800))
        let job = RetentionJob(
            captures: try database.captureRepository(rawDirectory: rawDirectory), activity: nil, presence: nil,
            summaries: summaries, settings: settings, clock: time, scheduler: time
        )
        let report = job.runNow()
        #expect(report.failures.isEmpty)
        #expect(report.summariesDeleted == 3)
        #expect(try summaries.records(in: Self.everything).map(\.hour) == [Self.hour(-47), Self.hour(0)])
    }
}
