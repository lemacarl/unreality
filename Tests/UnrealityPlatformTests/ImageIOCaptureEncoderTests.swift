import CoreGraphics
import Foundation
import ImageIO
import Testing
import UnrealityCore
import UnrealityPlatform

@Suite("ImageIOCaptureEncoder")
struct ImageIOCaptureEncoderTests {
    /// A test image. `CGImage` is immutable, so sharing it is safe.
    private struct TestImage: CGImageBacked, @unchecked Sendable {
        let cgImage: CGImage
        var pixelWidth: Int { cgImage.width }
        var pixelHeight: Int { cgImage.height }
    }

    private static func image(width: Int, height: Int) throws -> TestImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return TestImage(cgImage: try #require(context.makeImage()))
    }

    /// Decoded JPEG bytes: their type, size and image property keys.
    private struct Decoded {
        let type: String
        let width: Int
        let height: Int
        let keys: Set<String>
    }

    private static func decode(_ data: Data) throws -> Decoded {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let type = try #require(CGImageSourceGetType(source)) as String
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        return Decoded(type: type, width: image.width, height: image.height, keys: Set(properties.keys))
    }

    @Test("a thumbnail is a JPEG whose longer side is at most the limit, keeping the aspect ratio")
    func thumbnail() throws {
        let encoded = try ImageIOCaptureEncoder().thumbnail(of: Self.image(width: 2_880, height: 1_800),
                                                            maxPixelSize: 400)
        #expect(encoded.format == .jpeg)
        #expect(encoded.pixelWidth == 400 && encoded.pixelHeight == 250)
        let decoded = try Self.decode(encoded.data)
        #expect(decoded.type == "public.jpeg")
        #expect(decoded.width == 400 && decoded.height == 250)
        #expect(encoded.data.count < 50_000)
    }

    @Test("a small image is not enlarged")
    func noUpscale() throws {
        let encoded = try ImageIOCaptureEncoder().thumbnail(of: Self.image(width: 300, height: 120), maxPixelSize: 400)
        #expect(encoded.pixelWidth == 300 && encoded.pixelHeight == 120)
    }

    @Test("the full-size image keeps its size and carries no location metadata")
    func fullSize() throws {
        let encoded = try ImageIOCaptureEncoder().fullSize(of: Self.image(width: 1_440, height: 900))
        let decoded = try Self.decode(encoded.data)
        #expect(decoded.type == "public.jpeg")
        #expect(decoded.width == 1_440 && decoded.height == 900)
        #expect(!decoded.keys.contains(kCGImagePropertyGPSDictionary as String))
    }

    @Test("images without a CGImage are refused")
    func unsupported() {
        let fake = FakeScreenCapturer.FakeImage(pixelWidth: 10, pixelHeight: 10)
        #expect(throws: CaptureEncodingError.unsupportedImage) {
            try ImageIOCaptureEncoder().thumbnail(of: fake, maxPixelSize: 400)
        }
        #expect(throws: CaptureEncodingError.unsupportedImage) {
            try ImageIOCaptureEncoder().fullSize(of: fake)
        }
    }
}
