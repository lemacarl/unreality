import Foundation

/// Stores the samples ``PresenceScheduler`` reports (#33). Only `sampled`
/// outcomes are stored, and only their time and yes/no flag (all a
/// ``PresenceSample`` holds). Skipped and failed ticks store nothing, so
/// "unknown" is never written as "absent". Nothing is logged: a storage
/// failure goes to `onError` without the sample (GRDB errors leave
/// statement arguments out).
///
/// Pass ``receive(_:)`` as the scheduler's sink. The scheduler already drops
/// a result taken across a pause, stop, boundary or closed gate, so a sample
/// that reaches ``receive(_:)`` is current. Before deleting everything
/// (#43), stop the scheduler, call ``stop()`` and await
/// ``waitForPending()``.
@MainActor
public final class PresenceRecorder {
    /// False after ``stop()``: later samples are ignored.
    public private(set) var isActive = true

    private let repository: any PresenceRepository
    private let onError: @Sendable (any Error) -> Void
    private var pending: [Int: Task<Void, Never>] = [:]
    private var nextTaskID = 0

    /// - Parameter onError: called off the main actor when an insert fails.
    ///   Must not log anything about the sample.
    public init(repository: any PresenceRepository, onError: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.repository = repository
        self.onError = onError
    }

    /// Stores `outcome`'s sample, if it is one, from a detached task
    /// (repository calls block).
    public func receive(_ outcome: PresenceOutcome) {
        guard isActive, case let .sampled(sample) = outcome else { return }
        let id = nextTaskID
        nextTaskID += 1
        let insert = Task.detached(priority: .utility) { [repository, onError] in
            do { try repository.insert(sample) } catch { onError(error) }
        }
        pending[id] = Task { [weak self] in
            await insert.value
            self?.pending[id] = nil
        }
    }

    /// Ignores every later sample. A write already under way finishes; await
    /// ``waitForPending()`` for it.
    public func stop() {
        isActive = false
    }

    /// Waits until every write started so far has finished.
    public func waitForPending() async {
        while let task = pending.values.first {
            await task.value
        }
    }
}
