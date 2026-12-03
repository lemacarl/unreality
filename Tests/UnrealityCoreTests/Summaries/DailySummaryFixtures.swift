import Foundation
import UnrealityCore

/// Stored hourly records for the daily rollup tests (#36), in an in-memory
/// database.
struct DailySummaryFixtures {
    /// 2026-12-02 00:00 UTC.
    static let dayStart = Date(timeIntervalSince1970: 1_796_169_600)
    static let day = DateInterval(start: dayStart, duration: 86_400)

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

    let database: DatabaseManager
    let summaries: any HourlySummaryRepository

    init(_ records: [HourlySummaryRecord] = typicalDay) throws {
        database = try DatabaseManager.inMemory()
        summaries = database.hourlySummaryRepository()
        for record in records { try summaries.save(record) }
    }
}
