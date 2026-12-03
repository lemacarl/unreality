import Foundation
import GRDB

/// Why a stored hour has no summary. Final: that hour is not sent again.
public enum HourlySummaryGapReason: String, Sendable, Equatable, CaseIterable {
    /// The model declined the request (``HourlySummaryGap/refused``).
    case refused
    /// The reply was cut off, empty or stopped for another reason
    /// (``HourlySummaryGap/incomplete``).
    case incomplete
    /// The request was invalid or too large (``HourlySummaryGap/rejected(_:)``).
    case rejected
    /// Deferred too many times; the hourly run gave up on it (#151).
    case gaveUp

    /// The reason to store for `gap`. The error of a rejection is not kept.
    public init(_ gap: HourlySummaryGap) {
        switch gap {
        case .refused: self = .refused
        case .incomplete: self = .incomplete
        case .rejected: self = .rejected
        }
    }
}

/// One hour's stored summary state (#151). `description` and `dump` never
/// show the summary text.
public struct HourlySummaryRecord: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public enum State: Sendable, Equatable {
        /// The summary, with the model that wrote it.
        case summarized(HourlySummary)
        /// Final "no summary" marker: the same text is never sent again.
        case noSummary(HourlySummaryGapReason)
        /// Nothing in the hour passed the privacy rules; nothing was sent.
        case noActivity
        /// Not summarised yet; deferred `attempts` times so far.
        case pending(attempts: Int)
    }

    public let hour: DateInterval
    public let state: State

    public init(hour: DateInterval, state: State) {
        self.hour = hour
        self.state = state
    }

    /// Whether the hourly run is done with the hour (anything but pending).
    public var isFinal: Bool {
        if case .pending = state { return false }
        return true
    }

    public var description: String {
        switch state {
        case let .summarized(summary): "HourlySummaryRecord(\(summary))"
        case let .noSummary(reason): "HourlySummaryRecord(\(hour.start), noSummary: \(reason.rawValue))"
        case .noActivity: "HourlySummaryRecord(\(hour.start), noActivity)"
        case let .pending(attempts): "HourlySummaryRecord(\(hour.start), pending: \(attempts))"
        }
    }
    public var customMirror: Mirror { Mirror(self, children: ["hour": hour], displayStyle: .struct) }
}

/// Stores hourly summaries and "no summary" markers (#151), one row per
/// hour keyed by its start. Calls are synchronous and thread-safe; call them
/// off the main actor.
///
/// Never log what this returns: summary text describes what the user did.
public protocol HourlySummaryRepository: Sendable {
    /// Stores `record`, replacing any record of the hour with the same start.
    func save(_ record: HourlySummaryRecord) throws

    /// Records of the hours starting in `interval` (half-open), oldest first.
    func records(in interval: DateInterval) throws -> [HourlySummaryRecord]

    /// Retention and delete-all hook: deletes the records of hours that
    /// started strictly before `cutoff` (an hour is deleted as soon as any
    /// of it is older than the cutoff), then truncates the write-ahead log
    /// as ``ActivityRepository`` does. Delete-all (#43) passes a future
    /// cutoff after stopping the hourly run.
    /// - Returns: the number of records deleted.
    @discardableResult
    func deleteRecords(hourStartedBefore cutoff: Date) throws -> Int
}

/// One `hourly_summaries` row. Internal: the rest of the app sees only
/// ``HourlySummaryRecord``.
struct HourlySummaryRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "hourly_summaries"

    enum Status: String, Codable {
        case summarized, noSummary = "no_summary", noActivity = "no_activity", pending
    }

    var hourStart: Date
    var hourEnd: Date
    var status: Status
    var text: String?
    var model: String?
    var inputTokens: Int?
    var outputTokens: Int?
    var gapReason: String?
    var attempts: Int

    enum CodingKeys: String, CodingKey {
        case hourStart = "hour_start", hourEnd = "hour_end", status, text, model
        case inputTokens = "input_tokens", outputTokens = "output_tokens", gapReason = "gap_reason", attempts
    }

    enum Columns {
        static let hourStart = Column(CodingKeys.hourStart)
    }

    init(_ record: HourlySummaryRecord) {
        hourStart = record.hour.start
        hourEnd = record.hour.end
        attempts = 0
        switch record.state {
        case let .summarized(summary):
            status = .summarized
            text = summary.text
            model = summary.model
            inputTokens = summary.inputTokens
            outputTokens = summary.outputTokens
        case let .noSummary(reason):
            status = .noSummary
            gapReason = reason.rawValue
        case .noActivity:
            status = .noActivity
        case let .pending(count):
            status = .pending
            attempts = count
        }
    }

    /// The record, or `nil` for a row this version cannot read (an unknown
    /// gap reason or a summary without its text), which is then skipped.
    var record: HourlySummaryRecord? {
        guard hourEnd > hourStart else { return nil }
        let hour = DateInterval(start: hourStart, end: hourEnd)
        let state: HourlySummaryRecord.State
        switch status {
        case .summarized:
            guard let text, let model else { return nil }
            state = .summarized(HourlySummary(
                hour: hour, text: text, model: model, inputTokens: inputTokens ?? 0, outputTokens: outputTokens ?? 0
            ))
        case .noSummary:
            guard let reason = gapReason.flatMap(HourlySummaryGapReason.init(rawValue:)) else { return nil }
            state = .noSummary(reason)
        case .noActivity:
            state = .noActivity
        case .pending:
            state = .pending(attempts: attempts)
        }
        return HourlySummaryRecord(hour: hour, state: state)
    }
}

/// GRDB-backed ``HourlySummaryRepository``. Created by `DatabaseManager`.
struct GRDBHourlySummaryRepository: HourlySummaryRepository {
    let writer: any DatabaseWriter

    func save(_ record: HourlySummaryRecord) throws {
        try writer.write { database in
            // Replaces the hour's row (unique `hour_start`), so a summary
            // overwrites a pending marker and the text is never stored twice.
            try HourlySummaryRow(record).insert(database, onConflict: .replace)
        }
    }

    func records(in interval: DateInterval) throws -> [HourlySummaryRecord] {
        try writer.read { database in
            try HourlySummaryRow
                .filter(HourlySummaryRow.Columns.hourStart >= interval.start
                    && HourlySummaryRow.Columns.hourStart < interval.end)
                .order(HourlySummaryRow.Columns.hourStart)
                .fetchAll(database)
                .compactMap(\.record)
        }
    }

    func deleteRecords(hourStartedBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try HourlySummaryRow.filter(HourlySummaryRow.Columns.hourStart < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }
}
