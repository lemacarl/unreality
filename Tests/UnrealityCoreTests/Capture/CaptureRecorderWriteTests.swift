import Foundation
import Testing
@testable import UnrealityCore

/// A repository whose inserts wait until ``release()`` once they have
/// written, so a test can change state while a capture is being stored.
private final class GatedInsertRepository: CaptureRepository, @unchecked Sendable {
    private let base: any CaptureRepository
    private let proceed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    // Guarded by `lock`.
    private var inserted = 0

    init(_ base: any CaptureRepository) { self.base = base }

    var insertsWritten: Int { lock.withLock { inserted } }
    func release() { proceed.signal() }

    func insert(_ capture: FilteredCapture) throws -> StoredCapture {
        let stored = try base.insert(capture)
        lock.withLock { inserted += 1 }
        proceed.wait()
        return stored
    }

    func captures(in interval: DateInterval) throws -> [StoredCapture] { try base.captures(in: interval) }
    func thumbnail(ofCapture id: Int64) throws -> EncodedImage? { try base.thumbnail(ofCapture: id) }
    func rawCaptureURL(of capture: StoredCapture) throws -> URL? { try base.rawCaptureURL(of: capture) }
    func deleteRawCaptures(capturedBefore cutoff: Date) throws -> Int {
        try base.deleteRawCaptures(capturedBefore: cutoff)
    }
    func deleteCaptures(capturedBefore cutoff: Date) throws -> Int { try base.deleteCaptures(capturedBefore: cutoff) }
    func deleteCapture(id: Int64) throws -> Bool { try base.deleteCapture(id: id) }
    func removeUntrackedRawFiles() throws -> Int { try base.removeUntrackedRawFiles() }
    func finishPendingWipe() throws { try base.finishPendingWipe() }
}

@MainActor
private final class WriteOutcomes {
    var values: [CaptureRecordOutcome] = []
}

@Suite("CaptureRecorder while storing")
@MainActor
struct CaptureRecorderWriteTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let rawDirectory = TestCaptures.temporaryDirectory()

    private func frame() -> ScreenCaptureOutcome {
        let app = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)
        return .captured(
            CapturedFrame(capturedAt: base, image: FakeScreenCapturer.FakeImage(pixelWidth: 1_440, pixelHeight: 900)),
            during: ActivitySample(timestamp: base - 5, trigger: .appActivated, app: app, windowTitle: nil)
        )
    }

    @Test("a pause while the capture is written deletes it again, file included")
    func pauseDuringWrite() async throws {
        defer { try? FileManager.default.removeItem(at: rawDirectory) }
        let repository = GatedInsertRepository(
            try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
        )
        let captureState = CaptureStateStore()
        let box = OCRBox(minX: 0, minY: 0, width: 1, height: 0.1)
        let service = FakeOCRService(result: OCRResult(lines: [OCRLine(text: "Hi", confidence: 1, boundingBox: box)]))
        let recorder = CaptureRecorder(
            captureState: captureState, filter: PrivacyFilter(), recognizer: FrameTextRecognizer(service: service),
            encoder: FakeCaptureImageEncoder(), repository: repository
        )
        let outcomes = WriteOutcomes()
        recorder.start { [outcomes] in outcomes.values.append($0) }

        recorder.receive(frame())
        for _ in 0..<2_000 where repository.insertsWritten == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(repository.insertsWritten == 1)
        captureState.pause()
        repository.release()
        await recorder.waitForPending()

        #expect(outcomes.values == [.dropped(.superseded)])
        #expect(try repository.captures(in: DateInterval(start: base - 60, duration: 120)).isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: rawDirectory.path(percentEncoded: false))
        #expect(files.isEmpty)
    }
}
