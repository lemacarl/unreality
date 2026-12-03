import Foundation
import Observation

/// Something that writes recorded data and must be stopped before
/// delete-all (#43): capture (activity, screenshots, retention, and the
/// hourly summary run, #151), and once wired, presence checks (#33).
@MainActor
public protocol DataDeletionParticipant: AnyObject {
    /// Stops writing and waits until every write under way has finished,
    /// so nothing is stored after the delete.
    func stopForDeletion() async
    /// Starts again after the delete, only if it was running when
    /// ``stopForDeletion()`` was called. Called after a failed delete too.
    func resumeAfterDeletion() async
}

/// Where delete-all is. Holds no recorded data.
public enum DeleteAllDataState: Sendable, Equatable {
    case idle
    case deleting
    /// Everything was deleted. `cleanupPending`: the final write-ahead-log
    /// truncation failed (``StorageError/wipePending``), so old page images
    /// may stay in `-wal` until retention's next run truncates it.
    case deleted(cleanupPending: Bool)
    /// The delete failed or was incomplete; some data may remain.
    case failed
}

/// Delete-all (#43), for the Settings window: stops every
/// ``DataDeletionParticipant`` in order and waits for their writes, deletes
/// everything off the main actor, then resumes the participants in reverse
/// order and calls `onFinished` (for example to reload the timeline). Logs
/// nothing.
@MainActor
@Observable
public final class DeleteAllDataModel {
    public private(set) var state: DeleteAllDataState = .idle

    /// Returns true while something else must finish first (an export,
    /// #162, which reads a snapshot the delete would leave behind). A
    /// request then does nothing. Set by the app.
    @ObservationIgnored public var isBlocked: @MainActor () -> Bool = { false }

    @ObservationIgnored private let participants: [any DataDeletionParticipant]
    @ObservationIgnored private let erase: @Sendable () throws -> Void
    @ObservationIgnored private let onFinished: @MainActor () -> Void

    /// - Parameters:
    ///   - participants: everything that writes recorded data.
    ///   - erase: the delete itself, run off the main actor; the app passes
    ///     `DatabaseManager.deleteAllData()`.
    public init(
        participants: [any DataDeletionParticipant], erase: @escaping @Sendable () throws -> Void,
        onFinished: @escaping @MainActor () -> Void = {}
    ) {
        self.participants = participants
        self.erase = erase
        self.onFinished = onFinished
    }

    /// Deletes everything. Does nothing while a delete is under way or
    /// ``isBlocked`` returns true.
    public func deleteAll() async {
        guard state != .deleting, !isBlocked() else { return }
        state = .deleting
        for participant in participants { await participant.stopForDeletion() }
        let erase = erase
        let result = await Task.detached(priority: .userInitiated) { Result { try erase() } }.value
        for participant in participants.reversed() { await participant.resumeAfterDeletion() }
        switch result {
        case .success:
            state = .deleted(cleanupPending: false)
        case let .failure(error) where error as? StorageError == .wipePending:
            state = .deleted(cleanupPending: true)
        case .failure:
            state = .failed
        }
        onFinished()
    }
}
