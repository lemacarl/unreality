import Foundation
import Testing
@testable import UnrealityCore

/// Records export calls from any thread; can fail them or hold them until
/// released.
private final class ExportProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var seen: [DataExportFormat] = []
    private var failure: (any Error)?
    private var holding = false

    var calls: [DataExportFormat] { lock.withLock { seen } }
    func fail(with error: (any Error)?) { lock.withLock { failure = error } }
    func hold() { lock.withLock { holding = true } }
    func release() { gate.signal() }

    func export(_ format: DataExportFormat, _ destination: URL) throws -> DataExportResult {
        let (error, waits) = lock.withLock { () -> ((any Error)?, Bool) in
            seen.append(format)
            return (failure, holding)
        }
        if waits { gate.wait() }
        if let error { throw error }
        return DataExportResult(tables: 2, rows: 5)
    }
}

@MainActor
@Suite("Data export model (#162)")
struct DataExportModelTests {
    private let probe = ExportProbe()
    private let destination = URL(filePath: "/tmp/unreality-export-test.json")

    private func model() -> DataExportModel {
        let probe = probe
        return DataExportModel { try probe.export($0, $1) }
    }

    @Test("an export reports its counts")
    func exports() async {
        let model = model()
        #expect(model.state == .idle)
        await model.export(.csv, to: destination)
        #expect(model.state == .exported(DataExportResult(tables: 2, rows: 5)))
        #expect(probe.calls == [.csv])
    }

    @Test("an existing CSV destination is reported apart from other failures")
    func failures() async {
        let model = model()
        probe.fail(with: POSIXError(.EEXIST))
        await model.export(.csv, to: destination)
        #expect(model.state == .destinationExists)
        probe.fail(with: POSIXError(.EACCES))
        await model.export(.json, to: destination)
        #expect(model.state == .failed)
        probe.fail(with: nil)
        await model.export(.json, to: destination)
        #expect(model.state == .exported(DataExportResult(tables: 2, rows: 5)), "a later export works")
    }

    @Test("a request while exporting is ignored")
    func ignoresWhileExporting() async {
        let model = model()
        probe.hold()
        let first = Task { await model.export(.json, to: destination) }
        while probe.calls.isEmpty { await Task.yield() }
        #expect(model.state == .exporting)
        await model.export(.csv, to: destination)
        probe.release()
        await first.value
        #expect(probe.calls == [.json])
        #expect(model.state == .exported(DataExportResult(tables: 2, rows: 5)))
    }
}
