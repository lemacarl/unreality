import Foundation
import GRDB

/// Stores presence checks (#33): only each ``PresenceSample``'s time and
/// yes/no flag, never anything else from the camera. A failed check is not
/// stored at all ("unknown" is no row, never `isPresent == false`). Calls
/// are synchronous and thread-safe; call them off the main actor.
///
/// Never log what this returns or stores: a sample shows when someone was,
/// or was not, at the Mac.
public protocol PresenceRepository: Sendable {
    /// Stores `sample` (its date at millisecond precision).
    func insert(_ sample: PresenceSample) throws

    /// Samples taken in `interval` (half-open: `start <= sampledAt < end`),
    /// oldest first.
    func samples(in interval: DateInterval) throws -> [PresenceSample]

    /// Retention and delete-all hook: deletes the samples taken strictly
    /// before `cutoff`, then truncates the write-ahead log as
    /// ``ActivityRepository`` does. Delete-all (#43) passes a future cutoff
    /// after stopping the scheduler and ``PresenceRecorder``.
    /// - Returns: the number of samples deleted.
    @discardableResult
    func deleteSamples(sampledBefore cutoff: Date) throws -> Int
}

/// One `presence_samples` row. Internal: the rest of the app sees only
/// ``PresenceSample``.
struct PresenceRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "presence_samples"

    var sampledAt: Date
    var isPresent: Bool

    enum CodingKeys: String, CodingKey {
        case sampledAt = "sampled_at", isPresent = "is_present"
    }

    enum Columns {
        static let sampledAt = Column(CodingKeys.sampledAt)
    }

    init(_ sample: PresenceSample) {
        sampledAt = sample.sampledAt
        isPresent = sample.isPresent
    }

    var sample: PresenceSample { PresenceSample(sampledAt: sampledAt, isPresent: isPresent) }

    /// Rows in `interval`, half-open on `sampled_at`, oldest first.
    static func samples(in interval: DateInterval, _ database: Database) throws -> [PresenceSample] {
        try PresenceRow
            .filter(Columns.sampledAt >= interval.start && Columns.sampledAt < interval.end)
            .order(Columns.sampledAt, Column("id"))
            .fetchAll(database)
            .map(\.sample)
    }
}

/// GRDB-backed ``PresenceRepository``. Created by `DatabaseManager`.
struct GRDBPresenceRepository: PresenceRepository {
    let writer: any DatabaseWriter

    func insert(_ sample: PresenceSample) throws {
        try writer.write { database in try PresenceRow(sample).insert(database) }
    }

    func samples(in interval: DateInterval) throws -> [PresenceSample] {
        try writer.read { database in try PresenceRow.samples(in: interval, database) }
    }

    func deleteSamples(sampledBefore cutoff: Date) throws -> Int {
        let deleted = try writer.write { database in
            try PresenceRow.filter(PresenceRow.Columns.sampledAt < cutoff).deleteAll(database)
        }
        try writer.truncateWriteAheadLog()
        return deleted
    }
}
