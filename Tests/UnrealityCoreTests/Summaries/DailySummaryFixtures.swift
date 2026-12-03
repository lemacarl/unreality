import Foundation
import UnrealityCore

/// Stored hourly records for the daily rollup tests (#36), in an in-memory
/// database.
struct DailySummaryFixtures {
    /// 2026-12-02 00:00 UTC.
    static let dayStart = Date(timeIntervalSince1970: 1_796_169_600)
    static let day = DateInterval(start: dayStart, duration: 86_400)
    static let utc = TimeZone(identifier: "UTC") ?? .gmt
    /// Two days after the day: every hour is past the hourly run's lookback.
    static let later = day.end.addingTimeInterval(2 * 86_400)
    /// Just after the hourly run following the day's end.
    static let justAfter = day.end.addingTimeInterval(60)

    static func hour(_ index: Int) -> DateInterval {
        DateInterval(start: dayStart.addingTimeInterval(Double(index) * 3_600), duration: 3_600)
    }

    static func summarized(_ index: Int, _ text: String) -> HourlySummaryRecord {
        let hour = hour(index)
        let summary = HourlySummary(hour: hour, text: text, model: "fake-model", inputTokens: 1, outputTokens: 1)
        return HourlySummaryRecord(hour: hour, state: .summarized(summary))
    }

    static func record(_ index: Int, _ state: HourlySummaryRecord.State) -> HourlySummaryRecord {
        HourlySummaryRecord(hour: hour(index), state: state)
    }

    /// A day with three summaries, a gap and an hour with no activity, plus
    /// hours of the days before and after.
    static let typicalDay: [HourlySummaryRecord] = [
        summarized(-1, "Late work on the previous day."),
        summarized(9, "Planned the daily rollup in Xcode."),
        record(10, .noActivity),
        summarized(11, "  Wrote tests for the rollup\nand read the Swift docs. "),
        record(13, .noSummary(.refused)),
        summarized(15, "Reviewed a pull request in Safari."),
        summarized(24, "Work on the next day.")
    ]

    /// The input of the fixture day in UTC.
    static func input(_ records: [HourlySummaryRecord] = typicalDay, now: Date = later) -> DailySummaryInput {
        DailySummaryInput(day: day, timeZone: utc, records: records, now: now)
    }

    /// Final "no activity" records for every hour of the day but `except`.
    static func allHoursFinal(except: Set<Int> = []) -> [HourlySummaryRecord] {
        (0..<24).filter { !except.contains($0) }.map { record($0, .noActivity) }
    }

    let database: DatabaseManager
    let summaries: any HourlySummaryRepository

    init(_ records: [HourlySummaryRecord] = typicalDay) throws {
        database = try DatabaseManager.inMemory()
        summaries = database.hourlySummaryRepository()
        for record in records { try summaries.save(record) }
    }
}
