import CoreGraphics
import CoreText
import Foundation
import Testing
import UnrealityCore
@testable import UnrealityPlatform

@Suite("ScreenshotImage pixels (#110, #111)")
struct ScreenshotImagePixelsTests {
    /// An opaque RGB image: `top` over the upper half, `bottom` over the
    /// lower half (gray levels 0...1), with optional black text.
    private static func screenshot(
        width: Int, height: Int, top: CGFloat = 1, bottom: CGFloat = 1, text: String? = nil
    ) throws -> ScreenshotImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // Core Graphics puts y = 0 at the bottom.
        context.setFillColor(CGColor(gray: bottom, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        context.setFillColor(CGColor(gray: top, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        if let text {
            let font = CTFontCreateWithName("Helvetica" as CFString, 80, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]
            let string = NSAttributedString(string: text, attributes: attributes) as CFAttributedString
            context.textPosition = CGPoint(x: 40, y: 110)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        return ScreenshotImage(try #require(context.makeImage()))
    }

    private static func frame(_ image: ScreenshotImage) -> CapturedFrame {
        CapturedFrame(capturedAt: Date(timeIntervalSince1970: 0), image: image)
    }

    @Test("Vision reads a ScreenshotImage instead of refusing it as unsupported")
    func ocrAcceptsScreenshot() async throws {
        let image = try Self.screenshot(width: 1_400, height: 300, text: "Unreality OCR 2026")
        let result = try await VisionOCRService().recognizeText(in: image)
        #expect(result.text.lowercased().contains("unreality"))
    }

    @Test("the encoder makes a thumbnail and a full-size JPEG from a ScreenshotImage")
    func encoderAcceptsScreenshot() throws {
        let image = try Self.screenshot(width: 2_880, height: 1_800)
        let encoder = ImageIOCaptureEncoder()
        let thumbnail = try encoder.thumbnail(of: image, maxPixelSize: CaptureRecorder.thumbnailMaxPixelSize)
        #expect(max(thumbnail.pixelWidth, thumbnail.pixelHeight) == CaptureRecorder.thumbnailMaxPixelSize)
        #expect(thumbnail.data.count <= FilteredCapture.maxThumbnailBytes)
        let fullSize = try encoder.fullSize(of: image)
        #expect(fullSize.pixelWidth == 2_880 && fullSize.pixelHeight == 1_800)
        #expect(fullSize.format == .jpeg)
    }

    struct SizeCase: Sendable, CustomTestStringConvertible {
        let width: Int, height: Int, expectedWidth: Int, expectedHeight: Int
        var testDescription: String { "\(width)x\(height)" }
    }

    @Test("luminance is rendered small, keeping the aspect ratio", arguments: [
        SizeCase(width: 2_880, height: 1_800, expectedWidth: 461, expectedHeight: 288),
        SizeCase(width: 3_840, height: 2_160, expectedWidth: 512, expectedHeight: 288),
        SizeCase(width: 1_024, height: 576, expectedWidth: 512, expectedHeight: 288),
        SizeCase(width: 300, height: 100, expectedWidth: 300, expectedHeight: 100),
        SizeCase(width: 5_120, height: 1_440, expectedWidth: 512, expectedHeight: 144),
        SizeCase(width: 1, height: 1, expectedWidth: 1, expectedHeight: 1)
    ])
    func luminanceSize(_ size: SizeCase) throws {
        let bitmap = try #require(Self.screenshot(width: size.width, height: size.height).luminance())
        #expect(bitmap.width == size.expectedWidth && bitmap.height == size.expectedHeight)
        #expect(bitmap.width <= LuminanceRendering.maxWidth && bitmap.height <= LuminanceRendering.maxHeight)
        #expect(bitmap.pixels.count == bitmap.bytesPerRow * bitmap.height)
    }

    @Test("an empty size has no bitmap size")
    func emptySize() {
        #expect(LuminanceRendering.size(width: 0, height: 10) == nil)
        #expect(LuminanceRendering.size(width: 10, height: 0) == nil)
    }

    @Test("luminance rows run from the top of the image, black to white")
    func luminanceOrientation() throws {
        let image = try Self.screenshot(width: 1_024, height: 576, top: 1, bottom: 0)
        let bitmap = try #require(image.luminance())
        let first = bitmap.pixels[0]
        let last = bitmap.pixels[(bitmap.height - 1) * bitmap.bytesPerRow + bitmap.width - 1]
        #expect(first >= 250)
        #expect(last <= 5)
    }

    @Test("renders are deterministic, and a mid gray lands between black and white")
    func luminanceDeterministic() throws {
        let image = try Self.screenshot(width: 640, height: 360, top: 0.5, bottom: 0.5)
        let first = try #require(image.luminance())
        let second = try #require(image.luminance())
        #expect(first.pixels == second.pixels)
        // Colour management shifts the exact level; only the order matters to the detector.
        #expect((64...192).contains(Int(first.pixels[first.pixels.count / 2])))
    }

    @Test("larger limits are clamped, so the bitmap never exceeds 512x288")
    func limitsClamped() throws {
        let image = try Self.screenshot(width: 2_880, height: 1_800)
        let bitmap = try #require(LuminanceRendering.render(image.cgImage, maxWidth: 2_880, maxHeight: 1_800))
        #expect(bitmap.width <= LuminanceRendering.maxWidth && bitmap.height <= LuminanceRendering.maxHeight)
    }

    @Test("a screenshot's description shows only its size")
    func screenshotRedacted() throws {
        let image = try Self.screenshot(width: 64, height: 32)
        var dumped = ""
        dump(image, to: &dumped)
        #expect(image.description == "ScreenshotImage(64x32)")
        #expect(!dumped.contains("CGImage") && !dumped.contains("RGB"))
    }

    @Test("duplicate-frame detection compares ScreenshotImage frames")
    func detectorComparesScreenshots() throws {
        var detector = DuplicateFrameDetector(settings: InMemorySettingsStore())
        let white = try Self.screenshot(width: 1_440, height: 900)
        let same = try Self.screenshot(width: 1_440, height: 900)
        let changed = try Self.screenshot(width: 1_440, height: 900, top: 1, bottom: 0)
        #expect(detector.check(Self.frame(white)) == .keep(.first))
        #expect(detector.check(Self.frame(same)) == .duplicate)
        #expect(detector.check(Self.frame(changed)) == .keep(.changed))
        let fingerprint = try #require(FrameFingerprint(frame: Self.frame(white)))
        #expect(fingerprint.pixelWidth == 1_440 && fingerprint.pixelHeight == 900)
    }
}
