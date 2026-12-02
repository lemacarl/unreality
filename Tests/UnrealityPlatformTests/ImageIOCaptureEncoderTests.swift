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

    private static func image(width: Int, height: Int, space: CGColorSpace? = nil, busy: Bool = false) throws
        -> TestImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if busy {
            // Small high-contrast cells, like dense text: the hardest case for JPEG.
            var state: UInt32 = 12_345
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            for row in stride(from: 0, to: height, by: 3) {
                for column in stride(from: 0, to: width, by: 3) {
                    state = state &* 1_103_515_245 &+ 12_345
                    if state >> 16 & 1 == 1 { context.fill(CGRect(x: column, y: row, width: 3, height: 3)) }
                }
            }
        }
        return TestImage(cgImage: try #require(context.makeImage()))
    }

    /// Decoded JPEG bytes: their type, size and image property keys.
    private struct Decoded {
        let type: String
        let width: Int
        let height: Int
        let properties: [String: Any]
        var keys: Set<String> { Set(properties.keys) }
    }

    private static func decode(_ data: Data) throws -> Decoded {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let type = try #require(CGImageSourceGetType(source)) as String
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        return Decoded(type: type, width: image.width, height: image.height, properties: properties)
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

    @Test("the full-size image keeps its size")
    func fullSize() throws {
        let encoded = try ImageIOCaptureEncoder().fullSize(of: Self.image(width: 1_440, height: 900))
        let decoded = try Self.decode(encoded.data)
        #expect(decoded.type == "public.jpeg")
        #expect(decoded.width == 1_440 && decoded.height == 900)
        #expect(encoded.pixelWidth == 1_440 && encoded.pixelHeight == 900)
    }

    @Test("neither image carries location, device, date or display metadata, even from a Display P3 source")
    func noMetadata() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let source = try Self.image(width: 1_440, height: 900, space: space)
        let encoder = ImageIOCaptureEncoder()
        for encoded in [try encoder.thumbnail(of: source, maxPixelSize: 400), try encoder.fullSize(of: source)] {
            let decoded = try Self.decode(encoded.data)
            #expect(!decoded.keys.contains(kCGImagePropertyGPSDictionary as String))
            #expect(!decoded.keys.contains(kCGImagePropertyIPTCDictionary as String))
            let tiff = decoded.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            for key in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware,
                        kCGImagePropertyTIFFDateTime] {
                #expect(tiff[key as String] == nil)
            }
            let exif = decoded.properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            for key in [kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized] {
                #expect(exif[key as String] == nil)
            }
            if let profile = decoded.properties[kCGImagePropertyProfileName as String] as? String {
                #expect(profile.contains("sRGB"))
            }
        }
    }

    @Test("a thumbnail of a busy screen stays under the stored byte limit")
    func busyThumbnail() throws {
        let encoded = try ImageIOCaptureEncoder().thumbnail(of: Self.image(width: 2_880, height: 1_800, busy: true),
                                                            maxPixelSize: 400)
        #expect(encoded.data.count <= FilteredCapture.maxThumbnailBytes)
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
