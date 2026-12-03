import Foundation

/// Runs blocking work (SQLite, file I/O, waits on other threads, prompts)
/// on a thread of its own, never on Swift concurrency's cooperative pool
/// (#225).
///
/// The pool has one thread per CPU core (three on a CI runner). Work that
/// blocks a pool thread, as `Task.detached { blockingCall() }` does, takes
/// that thread away from every task in the process; once all of them are
/// blocked, nothing else runs, including Vision's text recognition, which
/// waits on the pool internally. In CI that deadlocked the whole test run.
/// A dedicated `Thread` per call costs a little more to start but never
/// takes a pool thread. GCD's global queues are no better here: Vision can
/// starve them too (#131).
///
/// Unlike `Task.detached(...).value`, the thread is not raised to the
/// awaiting task's priority: pass the QoS the work needs. Calls are not
/// limited; each one blocked (on a busy database writer, say) holds a
/// thread until it returns.
public enum BlockingWork {
    /// Runs `work` on a new thread and returns its result. Cancelling the
    /// calling task does not stop `work`, as with `Task.detached`.
    public static func run<Value: Sendable>(
        qos: QualityOfService = .utility,
        _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            start(qos: qos) { continuation.resume(returning: work()) }
        }
    }

    /// Runs throwing `work` on a new thread; rethrows its error.
    public static func run<Value: Sendable>(
        qos: QualityOfService = .utility,
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await run(qos: qos) { Result { try work() } }.get()
    }

    /// Starts `work` on a new thread without waiting for it.
    public static func start(qos: QualityOfService = .utility, _ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        thread.name = "com.lemacarl.unreality.blocking-work"
        thread.qualityOfService = qos
        thread.start()
    }
}
