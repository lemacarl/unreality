import CoreGraphics
import CoreText
import Foundation
import Testing
import UnrealityCore
import UnrealityPlatform

@Suite("VisionOCRService")
struct VisionOCRServiceTests {
    /// A test image. `CGImage` is immutable, so sharing it is safe.
    private struct TestImage: CGImageBacked, @unchecked Sendable {
        let cgImage: CGImage
        var pixelWidth: Int { cgImage.width }
        var pixelHeight: Int { cgImage.height }
    }

    /// Black text on a white background, drawn with Core Text.
    private static func render(_ text: String?, width: Int = 1_400, height: Int = 300) throws -> TestImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let text {
            let font = CTFontCreateWithName("Helvetica" as CFString, 80, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]
            let string = NSAttributedString(string: text, attributes: attributes) as CFAttributedString
            let line = CTLineCreateWithAttributedString(string)
            context.textPosition = CGPoint(x: 40, y: 110)
            CTLineDraw(line, context)
        }
        return TestImage(cgImage: try #require(context.makeImage()))
    }

    @Test("defaults to the fast level without language correction")
    func defaults() {
        let service = VisionOCRService()
        #expect(service.recognitionLevel == .fast)
        #expect(!service.usesLanguageCorrection)
    }

    @Test(
        "recognises rendered text on device, with a normalised bounding box",
        arguments: VisionOCRService.RecognitionLevel.allCases
    )
    func recognises(level: VisionOCRService.RecognitionLevel) async throws {
        let image = try Self.render("Unreality OCR 2026")
        let result = try await VisionOCRService(recognitionLevel: level).recognizeText(in: image)
        #expect(result.text.lowercased().contains("unreality"))
        let line = try #require(result.lines.first)
        #expect((0...1).contains(line.confidence))
        let box = line.boundingBox
        for value in [box.minX, box.minY, box.width, box.height] {
            #expect((0...1).contains(value))
        }
    }

    @Test("a blank image has no lines")
    func blank() async throws {
        let image = try Self.render(nil)
        let result = try await VisionOCRService().recognizeText(in: image)
        #expect(result.lines.isEmpty)
    }

    @Test("an image without a CGImage is rejected without running Vision")
    func unsupported() async {
        await #expect(throws: OCRError.unsupportedImage) {
            let image = FakeScreenCapturer.FakeImage(pixelWidth: 10, pixelHeight: 10)
            return try await VisionOCRService().recognizeText(in: image)
        }
    }
}
