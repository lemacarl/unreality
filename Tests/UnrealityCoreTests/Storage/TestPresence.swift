import Foundation
@testable import UnrealityCore

/// Counts errors reported from any thread.
final class ErrorCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var failures: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

/// Records presence inserts and deletes; can fail them, hold inserts until
/// released, and run a hook on each delete.
final class RecordingPresenceRepository: PresenceRepository, @unchecked Sendable {
    struct Failure: Error {}
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    // Guarded by `lock`.
    private var cutoffs: [Date] = []
    private var stored: [PresenceSample] = []
    private var failing = false
    private var holding = false
    private var deleteHook: @Sendable () -> Void = {}

    var cutoffsSeen: [Date] { lock.withLock { cutoffs } }
    var inserted: [PresenceSample] { lock.withLock { stored } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }
    func onDelete(_ hook: @escaping @Sendable () -> Void) { lock.withLock { deleteHook = hook } }
    /// Inserts wait until ``releaseInserts()``.
    func holdInserts() { lock.withLock { holding = true } }
    func releaseInserts() {
        lock.withLock { holding = false }
        gate.signal()
    }

    func insert(_ sample: PresenceSample) throws {
        if lock.withLock({ holding }) { gate.wait() }
        try lock.withLock {
            if failing { throw Failure() }
            stored.append(sample)
        }
    }

    func samples(in interval: DateInterval) throws -> [PresenceSample] { inserted }

    func deleteSamples(sampledBefore cutoff: Date) throws -> Int {
        let hook = lock.withLock {
            cutoffs.append(cutoff)
            return deleteHook
        }
        hook()
        return try lock.withLock {
            if failing { throw Failure() }
            return 4
        }
    }
}
