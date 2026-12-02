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
/// that reaches ``receive(_:)`` is current. Writes run in order on a private
/// serial queue (repository calls block). Before deleting everything (#43),
/// stop the scheduler, call ``stop()`` and await ``waitForPending()``;
/// `stop()` is final, so recording afterwards needs a new recorder.
@MainActor
public final class PresenceRecorder {
    /// False after ``stop()``: later samples are ignored.
    public private(set) var isActive = true

    private let repository: any PresenceRepository
    private let onError: @Sendable (any Error) -> Void
    private let queue = DispatchQueue(label: "com.lemacarl.unreality.presence-recorder", qos: .utility)
    private var pending: [Int: Task<Void, Never>] = [:]
    private var nextTaskID = 0

    /// - Parameter onError: called off the main actor when an insert fails.
    ///   Must not log anything about the sample.
    public init(repository: any PresenceRepository, onError: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.repository = repository
        self.onError = onError
    }

    /// Stores `outcome`'s sample, if it is one.
    public func receive(_ outcome: PresenceOutcome) {
        guard isActive, case let .sampled(sample) = outcome else { return }
        let id = nextTaskID
        nextTaskID += 1
        let (repository, onError) = (repository, onError)
        let write = WriteCompletion()
        // Enqueued here, synchronously, so writes run in the order received.
        queue.async {
            do { try repository.insert(sample) } catch { onError(error) }
            write.finish()
        }
        pending[id] = Task { [weak self] in
            await write.wait()
            self?.pending[id] = nil
        }
    }

    /// Ignores every later sample, for good. A write already under way
    /// finishes; await ``waitForPending()`` for it.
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

/// Signals one finished write to its single waiter, whichever comes first.
/// Supports exactly one `wait()`: a second would never be resumed.
private final class WriteCompletion: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var finished = false
    private var waiter: CheckedContinuation<Void, Never>?

    func finish() {
        let resumed = lock.withLock {
            finished = true
            defer { waiter = nil }
            return waiter
        }
        resumed?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let done = lock.withLock {
                if !finished { waiter = continuation }
                return finished
            }
            if done { continuation.resume() }
        }
    }
}
