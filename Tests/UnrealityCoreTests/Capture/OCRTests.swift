import Foundation
import Testing
import UnrealityCore

@Suite("OCR service and frame text")
struct OCRTests {
    private static let box = OCRBox(minX: 0.1, minY: 0.8, width: 0.5, height: 0.05)
    private static let finder = FrontmostApp(bundleID: "com.apple.finder", name: "Finder", processID: 42)

    private static func line(_ text: String, confidence: Double = 1) -> OCRLine {
        OCRLine(text: text, confidence: confidence, boundingBox: box)
    }

    private static func frame(at seconds: TimeInterval = 1_000) -> CapturedFrame {
        CapturedFrame(
            capturedAt: Date(timeIntervalSince1970: seconds),
            image: FakeScreenCapturer.FakeImage(pixelWidth: 800, pixelHeight: 600)
        )
    }

    private static func sample(_ app: FrontmostApp = finder) -> ActivitySample {
        ActivitySample(timestamp: Date(timeIntervalSince1970: 990), trigger: .appActivated, app: app, windowTitle: nil)
    }

    @Test("the fake returns its result, records image sizes and throws its next error once")
    func fake() async throws {
        let fake = FakeOCRService(result: OCRResult(lines: [Self.line("Hello")]))
        let image = FakeScreenCapturer.FakeImage(pixelWidth: 10, pixelHeight: 20)
        #expect(try await fake.recognizeText(in: image).text == "Hello")
        fake.nextError = .failed(domain: "test", code: 7)
        await #expect(throws: OCRError.failed(domain: "test", code: 7)) {
            try await fake.recognizeText(in: image)
        }
        #expect(try await fake.recognizeText(in: image).lines.count == 1)
        #expect(fake.requests == Array(repeating: .init(width: 10, height: 20), count: 3))
    }

    @Test("recognised text never shows in descriptions or dumps")
    func redaction() {
        let secret = "hunter2 secret"
        let line = Self.line(secret)
        let result = OCRResult(lines: [line])
        let text = FrameText(capturedAt: Date(), bundleID: "com.apple.finder", lines: [line])
        for value in [line as Any, result, text] {
            var dumped = ""
            dump(value, to: &dumped)
            #expect(!String(describing: value).contains("hunter2"))
            #expect(!String(reflecting: value).contains("hunter2"))
            #expect(!dumped.contains("hunter2"))
        }
        #expect(result.text == secret)
    }

    @Test("frame text carries the capture time and the frontmost app")
    func attribution() async throws {
        let fake = FakeOCRService(result: OCRResult(lines: [Self.line("Invoice"), Self.line("Total 42")]))
        let text = try await FrameTextRecognizer(service: fake).recognize(Self.frame(), during: Self.sample())
        #expect(text.capturedAt == Date(timeIntervalSince1970: 1_000))
        #expect(text.bundleID == "com.apple.finder")
        #expect(text.text == "Invoice\nTotal 42")
        #expect(fake.requests == [.init(width: 800, height: 600)])
    }

    @Test("lines are trimmed; blank and low-confidence lines are dropped")
    func cleaning() async throws {
        let fake = FakeOCRService(result: OCRResult(lines: [
            Self.line("  kept  "), Self.line("   "), Self.line(""), Self.line("unsure", confidence: 0.2),
            Self.line("edge", confidence: 0.5)
        ]))
        let recognizer = FrameTextRecognizer(service: fake, minimumConfidence: 0.5)
        let text = try await recognizer.recognize(Self.frame(), during: Self.sample())
        #expect(text.lines.map(\.text) == ["kept", "edge"])
        let everything = try await FrameTextRecognizer(service: fake).recognize(Self.frame(), during: Self.sample())
        #expect(everything.lines.map(\.text) == ["kept", "unsure", "edge"])
        #expect(FrameTextRecognizer(service: fake, minimumConfidence: 3).minimumConfidence == 1)
        #expect(FrameTextRecognizer(service: fake, minimumConfidence: -1).minimumConfidence == 0)
        #expect(FrameTextRecognizer(service: fake, minimumConfidence: .nan).minimumConfidence == 0)
    }

    @Test("errors pass through and no text is produced")
    func failure() async {
        let fake = FakeOCRService()
        fake.nextError = .unsupportedImage
        await #expect(throws: OCRError.unsupportedImage) {
            try await FrameTextRecognizer(service: fake).recognize(Self.frame(), during: Self.sample())
        }
    }
}

/// Fake capturer -> capture controller -> recognizer, as capture wiring will
/// connect them.
@MainActor
@Suite("OCR pipeline")
struct OCRPipelineTests {
    @MainActor
    private final class Outcomes {
        var all: [ScreenCaptureOutcome] = []
    }

    @Test("a captured frame becomes text attributed to its time and app")
    func pipeline() async throws {
        let time = FakeTime()
        let capturer = FakeScreenCapturer(clock: time)
        let controller = ScreenCaptureController(
            capturer: capturer, captureState: CaptureStateStore(), filter: PrivacyFilter(), gate: .unblocked,
            scheduler: time
        )
        let outcomes = Outcomes()
        controller.start { outcomes.all.append($0) }
        let app = FrontmostApp(bundleID: "com.apple.TextEdit", name: "TextEdit", processID: 7)
        controller.receive(.sample(ActivitySample(
            timestamp: time.now(), trigger: .appActivated, app: app, windowTitle: nil
        )))
        time.advance(by: .seconds(30))
        await controller.waitForCapture()
        controller.stop()

        guard case let .captured(frame, during: sample)? = outcomes.all.last else {
            Issue.record("expected a captured frame, got \(outcomes.all.count) outcomes")
            return
        }
        let box = OCRBox(minX: 0, minY: 0, width: 1, height: 0.1)
        let fake = FakeOCRService(result: OCRResult(lines: [
            OCRLine(text: "Meeting notes", confidence: 0.9, boundingBox: box)
        ]))
        let text = try await FrameTextRecognizer(service: fake).recognize(frame, during: sample)
        #expect(text.capturedAt == frame.capturedAt)
        #expect(text.capturedAt == time.now())
        #expect(text.bundleID == "com.apple.TextEdit")
        #expect(text.text == "Meeting notes")
        #expect(fake.requests == [.init(width: 1440, height: 900)])
    }
}
