import Foundation
import Testing
@testable import UnrealityCore

/// Logs the calls of every participant and of the erase step, in order.
@MainActor
private final class CallLog {
    var calls: [String] = []
}

@MainActor
private final class FakeParticipant: DataDeletionParticipant {
    let name: String
    let log: CallLog
    init(_ name: String, _ log: CallLog) {
        self.name = name
        self.log = log
    }
    func stopForDeletion() async { log.calls.append("stop \(name)") }
    func resumeAfterDeletion() async { log.calls.append("resume \(name)") }
}

/// Counts erase calls from any thread; can throw a chosen error.
private final class EraseProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var failure: (any Error)?
    var calls: Int { lock.withLock { count } }
    func fail(with error: (any Error)?) { lock.withLock { failure = error } }
    func erase() throws {
        let error = lock.withLock {
            count += 1
            return failure
        }
        if let error { throw error }
    }
}

@MainActor
@Suite("Delete-all model (#43)")
struct DeleteAllDataModelTests {
    private let log = CallLog()
    private let probe = EraseProbe()

    private func makeModel(finished: @escaping @MainActor () -> Void = {}) -> DeleteAllDataModel {
        let (log, probe) = (log, probe)
        return DeleteAllDataModel(
            participants: [FakeParticipant("capture", log), FakeParticipant("presence", log)],
            erase: { try probe.erase() },
            onFinished: {
                log.calls.append("finished")
                finished()
            }
        )
    }

    @Test("while blocked (an export running, #162) a request does nothing")
    func blocked() async {
        let model = makeModel()
        model.isBlocked = { true }
        await model.deleteAll()
        #expect(model.state == .idle)
        #expect(log.calls.isEmpty)
        #expect(probe.calls == 0)
    }

    @Test("stops every participant, erases, then resumes them in reverse order and reports success")
    func order() async {
        let model = makeModel()
        #expect(model.state == .idle)
        await model.deleteAll()
        #expect(probe.calls == 1)
        #expect(log.calls == ["stop capture", "stop presence", "resume presence", "resume capture", "finished"])
        #expect(model.state == .deleted(cleanupPending: false))
    }

    @Test("a pending wipe still counts as deleted, with cleanup pending")
    func wipePending() async {
        probe.fail(with: StorageError.wipePending)
        let model = makeModel()
        await model.deleteAll()
        #expect(model.state == .deleted(cleanupPending: true))
    }

    @Test("a failed erase is reported, and participants still resume")
    func failure() async {
        probe.fail(with: CocoaError(.fileWriteNoPermission))
        let model = makeModel()
        await model.deleteAll()
        #expect(model.state == .failed)
        #expect(log.calls.suffix(3) == ["resume presence", "resume capture", "finished"])
        probe.fail(with: nil)
        await model.deleteAll()
        #expect(model.state == .deleted(cleanupPending: false), "trying again works")
    }

    @Test("a second request while deleting does nothing")
    func secondRequestIgnored() async {
        let gate = GateParticipant()
        let probe = self.probe
        let model = DeleteAllDataModel(participants: [gate], erase: { try probe.erase() })
        let first = Task { await model.deleteAll() }
        while !gate.isStopping { await Task.yield() }
        #expect(model.state == .deleting)
        await model.deleteAll()
        #expect(probe.calls == 0, "returned without erasing")
        gate.release()
        await first.value
        #expect(probe.calls == 1)
        #expect(model.state == .deleted(cleanupPending: false))
    }
}

/// Holds `stopForDeletion()` until released.
@MainActor
private final class GateParticipant: DataDeletionParticipant {
    private var continuation: CheckedContinuation<Void, Never>?
    var isStopping: Bool { continuation != nil }
    func stopForDeletion() async { await withCheckedContinuation { continuation = $0 } }
    func resumeAfterDeletion() async {}
    func release() {
        continuation?.resume()
        continuation = nil
    }
}
