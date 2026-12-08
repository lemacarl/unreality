import Foundation
import GRDB

/// One local day's stored rollup state (#179). `description` and `dump`
/// never show the summary text.
public struct DailySummaryRecord: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public enum State: Sendable, Equatable {
        /// The day summary, with the model that wrote it.
        case summarized(DailySummary)
        /// Final "no summary" marker: the day is not sent again.
        case noSummary(HourlySummaryGapReason)
        /// The day had no hourly summary to roll up; nothing was sent.
        case noActivity
        /// Not rolled up yet; deferred `attempts` times so far.
        case pending(attempts: Int)
        /// A row this version cannot read (a newer build, or damaged).
        /// Final, so the day is never sent again because of it.
        case unreadable
    }

    /// The local day, midnight to midnight.
    public let day: DateInterval
    public let state: State

    public init(day: DateInterval, state: State) {
        self.day = day
        self.state = state
    }

    /// Whether the daily run is done with the day (anything but pending).
    public var isFinal: Bool {
        if case .pending = state { return false }
        return true
    }

    public var description: String {
        switch state {
        case let .summarized(summary): "DailySummaryRecord(\(summary))"
        case let .noSummary(reason): "DailySummaryRecord(\(day.start), noSummary: \(reason.rawValue))"
        case .noActivity: "DailySummaryRecord(\(day.start), noActivity)"
        case let .pending(attempts): "DailySummaryRecord(\(day.start), pending: \(attempts))"
        case .unreadable: "DailySummaryRecord(\(day.start), unreadable)"
        }
    }
    public var customMirror: Mirror { Mirror(self, children: ["day": day], displayStyle: .struct) }
}

/// Stores day summaries and their markers (#179), one row per local day
/// keyed by its start. Calls are synchronous and thread-safe; call them off
/// the main actor. Retention and delete-all go through
/// ``HourlySummaryRepository/deleteRecords(hourStartedBefore:)``, which
/// deletes day rows too, so a day with no row may have been rolled up
/// already: callers must not roll up a day that started before the content
/// window again.
///
/// Never log what this returns, nor the errors its reads throw: summary
/// text describes what the user did.
public protocol DailySummaryRepository: Sendable {
    /// Stores `record`, replacing any record of the day with the same start.
    /// A `.summarized` record's summary must be of the record's day; an
    /// `.unreadable` record is not stored (`StorageError.unstorableSummaryRecord`).
    func save(_ record: DailySummaryRecord) throws

    /// Records of the days starting in `interval` (half-open), oldest first.
    /// A row this version cannot read comes back as `.unreadable` (final).
    func records(in interval: DateInterval) throws -> [DailySummaryRecord]
}

/// One `daily_summaries` row. Internal: the rest of the app sees only
/// ``DailySummaryRecord``.
struct DailySummaryRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "daily_summaries"

    var dayStart: Date
    var dayEnd: Date
    /// Read as text so an unknown value (a newer build) is not a decode error.
    var status: String
    var text: String?
    var model: String?
    var inputTokens: Int?
    var outputTokens: Int?
    var gapReason: String?
    var attempts: Int

    enum CodingKeys: String, CodingKey {
        case dayStart = "day_start", dayEnd = "day_end", status, text, model
        case inputTokens = "input_tokens", outputTokens = "output_tokens", gapReason = "gap_reason", attempts
    }

    enum Columns {
        static let dayStart = Column(CodingKeys.dayStart)
    }

    typealias Status = HourlySummaryRow.Status

    init(_ record: DailySummaryRecord) throws {
        dayStart = record.day.start
        dayEnd = record.day.end
        attempts = 0
        switch record.state {
        case let .summarized(summary):
            guard summary.day == record.day else { throw StorageError.unstorableSummaryRecord }
            status = Status.summarized.rawValue
            text = summary.text
            model = summary.model
            inputTokens = summary.inputTokens
            outputTokens = summary.outputTokens
        case let .noSummary(reason):
            status = Status.noSummary.rawValue
            gapReason = reason.rawValue
        case .noActivity:
            status = Status.noActivity.rawValue
        case let .pending(count):
            status = Status.pending.rawValue
            attempts = max(0, count)
        case .unreadable:
            throw StorageError.unstorableSummaryRecord
        }
    }

    /// The record; `.unreadable` for a row this version cannot read.
    var record: DailySummaryRecord {
        let day = DateInterval(start: dayStart, end: max(dayStart, dayEnd))
        return DailySummaryRecord(day: day, state: state(of: day) ?? .unreadable)
    }

    private func state(of day: DateInterval) -> DailySummaryRecord.State? {
        guard dayEnd > dayStart, let status = Status(rawValue: status) else { return nil }
        switch status {
        case .summarized:
            guard let text, let model else { return nil }
            return .summarized(DailySummary(
                day: day, text: text, model: model, inputTokens: inputTokens ?? 0, outputTokens: outputTokens ?? 0
            ))
        case .noSummary:
            return gapReason.flatMap(HourlySummaryGapReason.init(rawValue:)).map { .noSummary($0) }
        case .noActivity:
            return .noActivity
        case .pending:
            return .pending(attempts: max(0, attempts))
        }
    }
}

/// GRDB-backed ``DailySummaryRepository``. Created by `DatabaseManager`.
struct GRDBDailySummaryRepository: DailySummaryRepository {
    let writer: any DatabaseWriter

    func save(_ record: DailySummaryRecord) throws {
        try writer.write { database in
            // Replaces the day's row (unique `day_start`), so a summary
            // overwrites a pending marker and the text is never stored twice.
            try DailySummaryRow(record).insert(database, onConflict: .replace)
        }
    }

    func records(in interval: DateInterval) throws -> [DailySummaryRecord] {
        try writer.read { database in try Self.records(in: interval, database: database) }
    }

    /// The query behind ``records(in:)``, shared with ``ReadOnlySnapshot``.
    static func records(in interval: DateInterval, database: Database) throws -> [DailySummaryRecord] {
        try DailySummaryRow
            .filter(DailySummaryRow.Columns.dayStart >= interval.start
                && DailySummaryRow.Columns.dayStart < interval.end)
            .order(DailySummaryRow.Columns.dayStart)
            .fetchAll(database)
            .map(\.record)
    }
}
