import Foundation
import Testing
@testable import UnrealityCore

/// Counts arrivals; each caller blocks until `total` have arrived, or
/// 30 seconds pass.
private final class Rendezvous: @unchecked Sendable {
    private let condition = NSCondition()
    private let total: Int
    // Guarded by `condition`.
    private var arrived = 0

    init(total: Int) { self.total = total }

    /// Whether every caller arrived before the deadline.
    func arriveAndWait() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        arrived += 1
        condition.broadcast()
        let deadline = Date(timeIntervalSinceNow: 30)
        while arrived < total {
            if !condition.wait(until: deadline) { return false }
        }
        return true
    }
}

private struct Failure: Error, Equatable {}

@Suite("BlockingWork (#225)")
struct BlockingWorkTests {
    @Test("returns the work's result, computed on a thread of its own")
    func returnsResult() async {
        let name = await BlockingWork.run { Thread.current.name }
        #expect(name == "com.lemacarl.unreality.blocking-work")
        #expect(await BlockingWork.run(qos: .userInitiated) { 6 * 7 } == 42)
    }

    @Test("rethrows the work's error")
    func passesErrorsOn() async {
        await #expect(throws: Failure.self) {
            try await BlockingWork.run { () throws -> Int in throw Failure() }
        }
    }

    @Test("more blocked callers than CPU cores still all run (they never hold the cooperative pool)")
    func manyBlockedCallers() async {
        // On the cooperative pool (one thread per core) these would wait for
        // each other forever; each would block a pool thread.
        let count = ProcessInfo.processInfo.activeProcessorCount * 2 + 2
        let rendezvous = Rendezvous(total: count)
        let met = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<count {
                group.addTask { await BlockingWork.run { rendezvous.arriveAndWait() } }
            }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(met == count)
    }

    @Test("start runs the work without waiting for it")
    func startsWork() async {
        let done = Rendezvous(total: 2)
        BlockingWork.start { _ = done.arriveAndWait() }
        #expect(await BlockingWork.run { done.arriveAndWait() })
    }
}
