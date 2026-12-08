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
    /// Too little recorded to summarise; nothing was sent
    /// (``HourlySummaryGap/insufficientData``, #38).
    case insufficientData
    /// The reply repeated a redaction marker, named a site, file or ticket
    /// that was not sent, or claimed too many minutes
    /// (``HourlySummaryGap/ungrounded(_:)``, #38). The reply is not kept.
    case ungroundedMarker, ungroundedName, ungroundedMinutes

    /// The reason to store for `gap`. The error of a rejection is not kept.
    public init(_ gap: HourlySummaryGap) {
        switch gap {
        case .refused: self = .refused
        case .incomplete: self = .incomplete
        case .rejected: self = .rejected
        case .insufficientData: self = .insufficientData
        case .ungrounded(.redactionMarker): self = .ungroundedMarker
        case .ungrounded(.unknownName): self = .ungroundedName
        case .ungrounded(.tooManyMinutes): self = .ungroundedMinutes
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
        /// A row this version cannot read (written by a newer build, or
        /// damaged). Final, so the hour is never sent again because of it.
        case unreadable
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
        case .unreadable: "HourlySummaryRecord(\(hour.start), unreadable)"
        }
    }
    public var customMirror: Mirror { Mirror(self, children: ["hour": hour], displayStyle: .struct) }
}

/// Stores hourly summaries and "no summary" markers (#151), one row per
/// hour keyed by its start. Calls are synchronous and thread-safe; call them
/// off the main actor.
///
/// Never log what this returns, nor the errors its reads throw (a decoding
/// error from a damaged row can quote the row): summary text describes what
/// the user did.
public protocol HourlySummaryRepository: Sendable {
    /// Stores `record`, replacing any record of the hour with the same start.
    /// A `.summarized` record's summary must be of the record's hour; an
    /// `.unreadable` record is not stored (`StorageError.unstorableSummaryRecord`).
    func save(_ record: HourlySummaryRecord) throws

    /// Records of the hours starting in `interval` (half-open), oldest first.
    /// A row this version cannot read comes back as `.unreadable`, which is
    /// final, rather than being dropped or failing the read.
    func records(in interval: DateInterval) throws -> [HourlySummaryRecord]

    /// Retention and delete-all hook: deletes the records of hours that
    /// started strictly before `cutoff` (an hour is deleted as soon as any
    /// of it is older than the cutoff), and the day summaries
    /// (``DailySummaryRepository``, #179) of days that started before it, in
    /// the same write, then truncates the write-ahead log
    /// as ``ActivityRepository`` does. To delete everything, pass
    /// `Date.distantFuture` (rows written while the clock was ahead can
    /// start in the future) after stopping the hourly run.
    /// - Returns: the number of hourly and daily records deleted.
    @discardableResult
    func deleteRecords(hourStartedBefore cutoff: Date) throws -> Int
}

/// One `hourly_summaries` row. Internal: the rest of the app sees only
/// ``HourlySummaryRecord``.
struct HourlySummaryRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "hourly_summaries"

    enum Status: String {
        case summarized, noSummary = "no_summary", noActivity = "no_activity", pending
    }

    var hourStart: Date
    var hourEnd: Date
    /// Read as text so an unknown value (a newer build) is not a decode error.
    var status: String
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

    init(_ record: HourlySummaryRecord) throws {
        hourStart = record.hour.start
        hourEnd = record.hour.end
        attempts = 0
        switch record.state {
        case let .summarized(summary):
            guard summary.hour == record.hour else { throw StorageError.unstorableSummaryRecord }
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

    /// The record; `.unreadable` for a row this version cannot read (an
    /// unknown status or gap reason, or a summary without its text).
    var record: HourlySummaryRecord {
        let hour = DateInterval(start: hourStart, end: max(hourStart, hourEnd))
        return HourlySummaryRecord(hour: hour, state: state(of: hour) ?? .unreadable)
    }

    private func state(of hour: DateInterval) -> HourlySummaryRecord.State? {
        guard hourEnd > hourStart, let status = Status(rawValue: status) else { return nil }
        switch status {
        case .summarized:
            guard let text, let model else { return nil }
            return .summarized(HourlySummary(
                hour: hour, text: text, model: model, inputTokens: inputTokens ?? 0, outputTokens: outputTokens ?? 0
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
        try writer.read { database in try Self.records(in: interval, database: database) }
    }

    /// The query behind ``records(in:)``, shared with ``ReadOnlySnapshot``.
    static func records(in interval: DateInterval, database: Database) throws -> [HourlySummaryRecord] {
        try HourlySummaryRow
            .filter(HourlySummaryRow.Columns.hourStart >= interval.start
                && HourlySummaryRow.Columns.hourStart < interval.end)
            .order(HourlySummaryRow.Columns.hourStart)
            .fetchAll(database)
            .map(\.record)
    }

    func deleteRecords(hourStartedBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try HourlySummaryRow.filter(HourlySummaryRow.Columns.hourStart < cutoff).deleteAll(database)
                + DailySummaryRow.filter(DailySummaryRow.Columns.dayStart < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }
}
