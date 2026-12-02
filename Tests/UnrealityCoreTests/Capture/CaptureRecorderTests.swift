import Foundation
import Testing
@testable import UnrealityCore

/// An OCR service that holds every call until ``release()``, so a test can
/// change state while recognition is in progress.
private final class GatedOCRService: OCRService, @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var calls = 0
    private let box = OCRBox(minX: 0, minY: 0, width: 1, height: 0.1)

    var started: Int { lock.withLock { calls } }

    func recognizeText(in image: any CapturedImage) async throws(OCRError) -> OCRResult {
        await withCheckedContinuation { continuation in
            lock.withLock {
                waiters.append(continuation)
                calls += 1
            }
        }
        return OCRResult(lines: [OCRLine(text: "Gated", confidence: 1, boundingBox: box)])
    }

    func release() {
        let waiting = lock.withLock {
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }
}

@MainActor
private final class Outcomes {
    var values: [CaptureRecordOutcome] = []
}

@Suite("CaptureRecorder")
@MainActor
struct CaptureRecorderTests {
    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let rawDirectory = TestCaptures.temporaryDirectory()
    private let repository: any CaptureRepository
    private let captureState = CaptureStateStore()
    private let filter = PrivacyFilter()
    private let encoder = FakeCaptureImageEncoder()
    private let outcomes = Outcomes()
    private var everything: DateInterval { DateInterval(start: base - 60, duration: 120) }

    init() throws {
        repository = try DatabaseManager.inMemory().captureRepository(rawDirectory: rawDirectory)
    }

    private func recorder(_ service: any OCRService, keepsFullSize: Bool = true) -> CaptureRecorder {
        let recorder = CaptureRecorder(
            captureState: captureState, filter: filter, recognizer: FrameTextRecognizer(service: service),
            encoder: encoder, repository: repository, keepsFullSize: keepsFullSize
        )
        recorder.start { [outcomes] in outcomes.values.append($0) }
        return recorder
    }

    private func captured(_ app: FrontmostApp = finder) -> ScreenCaptureOutcome {
        .captured(
            CapturedFrame(capturedAt: base, image: FakeScreenCapturer.FakeImage(pixelWidth: 1_440, pixelHeight: 900)),
            during: ActivitySample(timestamp: base - 5, trigger: .appActivated, app: app, windowTitle: nil)
        )
    }

    private func text(_ lines: String...) -> FakeOCRService {
        let box = OCRBox(minX: 0, minY: 0, width: 1, height: 0.1)
        let result = OCRResult(lines: lines.map { OCRLine(text: $0, confidence: 1, boundingBox: box) })
        return FakeOCRService(result: result)
    }

    private func waitUntilStarted(_ service: GatedOCRService) async throws {
        for _ in 0..<10_000 where service.started == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(service.started == 1)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: rawDirectory)
    }

    @Test("a captured frame is stored with its text, a thumbnail and the full-size image")
    func stores() async throws {
        defer { cleanUp() }
        let recorder = recorder(text("Invoice", "Total 42"))
        recorder.receive(captured())
        await recorder.waitForPending()

        let stored = try repository.captures(in: everything)
        #expect(outcomes.values == stored.map(CaptureRecordOutcome.stored))
        let capture = try #require(stored.first)
        #expect(capture.text == "Invoice\nTotal 42")
        #expect(capture.appBundleID == "com.apple.finder")
        #expect(capture.thumbnailWidth == 400 && capture.thumbnailHeight == 250)
        #expect(try repository.rawCaptureURL(of: capture) != nil)
    }

    @Test("without keepsFullSize no full-size image is kept")
    func thumbnailOnly() async throws {
        defer { cleanUp() }
        let recorder = recorder(text("Hello"), keepsFullSize: false)
        recorder.receive(captured())
        await recorder.waitForPending()
        let capture = try #require(try repository.captures(in: everything).first)
        #expect(capture.rawCaptureID == nil)
        #expect(encoder.callCount == 1)
    }

    @Test("skipped ticks, frames handed over while paused and frames after stop are ignored")
    func ignores() async throws {
        defer { cleanUp() }
        let recorder = recorder(text("Hello"))
        recorder.receive(.skipped(.busy))
        captureState.pause()
        recorder.receive(captured())
        captureState.resume()
        recorder.stop()
        recorder.receive(captured())
        await recorder.waitForPending()
        #expect(outcomes.values.isEmpty)
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("a pause and resume while the text is read drops the result")
    func pauseDuringRecognition() async throws {
        defer { cleanUp() }
        let gate = GatedOCRService()
        let recorder = recorder(gate)
        recorder.receive(captured())
        try await waitUntilStarted(gate)
        captureState.pause()
        captureState.resume()
        gate.release()
        await recorder.waitForPending()
        #expect(outcomes.values == [.dropped(.superseded)])
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("a stop while the text is read drops the result without reporting it, even after a restart")
    func stopDuringRecognition() async throws {
        defer { cleanUp() }
        let gate = GatedOCRService()
        let recorder = recorder(gate)
        recorder.receive(captured())
        try await waitUntilStarted(gate)
        recorder.stop()
        recorder.start { [outcomes] in outcomes.values.append($0) }
        gate.release()
        await recorder.waitForPending()
        #expect(outcomes.values.isEmpty)
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("a blocklist change while the text is read drops the result, even for another app")
    func blocklistChangeDuringRecognition() async throws {
        defer { cleanUp() }
        let gate = GatedOCRService()
        let recorder = recorder(gate)
        recorder.receive(captured())
        try await waitUntilStarted(gate)
        filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(bundleIDPatterns: ["com.example.*"])))
        gate.release()
        await recorder.waitForPending()
        #expect(outcomes.values == [.dropped(.superseded)])
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("a site added to the blocklist while the text is read drops the result")
    func siteBlockedDuringRecognition() async throws {
        defer { cleanUp() }
        let gate = GatedOCRService()
        let recorder = recorder(gate)
        recorder.receive(captured())
        try await waitUntilStarted(gate)
        filter.rules = PrivacyRules(blocklist: Blocklist.defaults.union(Blocklist(domains: ["example.com"])))
        gate.release()
        await recorder.waitForPending()
        #expect(outcomes.values == [.dropped(.superseded)])
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("an app excluded by the current rules, or without a bundle ID, is not stored")
    func excluded() async throws {
        defer { cleanUp() }
        filter.rules = PrivacyRules(blocklist: Blocklist(bundleIDPatterns: ["com.apple.finder"]))
        let recorder = recorder(text("Hello"))
        recorder.receive(captured())
        recorder.receive(captured(FrontmostApp(bundleID: nil, name: "Tool", processID: 7)))
        await recorder.waitForPending()
        #expect(outcomes.values == [.dropped(.excludedApp), .dropped(.excludedApp)])
        #expect(try repository.captures(in: everything).isEmpty)
    }

    @Test("recognition and encoding failures, and an oversized thumbnail, store nothing")
    func failures() async throws {
        defer { cleanUp() }
        let service = text("Hello")
        let recorder = recorder(service)
        service.nextError = .failed(domain: "test", code: 1)
        recorder.receive(captured())
        await recorder.waitForPending()
        encoder.nextError = .failed
        recorder.receive(captured())
        await recorder.waitForPending()
        let limit = FilteredCapture.maxThumbnailPixelSize
        encoder.nextThumbnail = EncodedImage(
            data: Data("big".utf8), format: .jpeg, pixelWidth: limit + 1, pixelHeight: 10
        )
        recorder.receive(captured())
        await recorder.waitForPending()
        #expect(outcomes.values == [.dropped(.recognitionFailed), .dropped(.encodingFailed), .dropped(.encodingFailed)])
        #expect(try repository.captures(in: everything).isEmpty)
    }
}
