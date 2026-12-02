import CoreGraphics
import Foundation
import ImageIO
import UnrealityCore

/// The real ``CaptureImageEncoder`` (#26): scales with Core Graphics and
/// writes JPEG with ImageIO, in memory. Reads only images that conform to
/// ``CGImageBacked``; any other image is `.unsupportedImage`.
///
/// No properties are passed to ImageIO, so no capture time, location,
/// device or app is written. Both images are redrawn into an opaque sRGB
/// bitmap first, so the colour profile ImageIO embeds is the generic sRGB
/// one, never the display's (whose name can identify the monitor). ImageIO
/// may still add basic image fields such as size and colour space.
public struct ImageIOCaptureEncoder: CaptureImageEncoder {
    /// JPEG quality, 0...1.
    public let thumbnailQuality: Double
    public let fullSizeQuality: Double

    public init(thumbnailQuality: Double = 0.6, fullSizeQuality: Double = 0.8) {
        self.thumbnailQuality = thumbnailQuality
        self.fullSizeQuality = fullSizeQuality
    }

    public func thumbnail(
        of image: any CapturedImage, maxPixelSize: Int
    ) throws(CaptureEncodingError) -> EncodedImage {
        let source = try Self.cgImage(of: image)
        let longest = max(source.width, source.height)
        let scale = longest > maxPixelSize && maxPixelSize > 0 ? Double(maxPixelSize) / Double(longest) : 1
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
        return try Self.jpeg(Self.redraw(source, width: width, height: height), quality: thumbnailQuality)
    }

    public func fullSize(of image: any CapturedImage) throws(CaptureEncodingError) -> EncodedImage {
        let source = try Self.cgImage(of: image)
        let srgb = try Self.redraw(source, width: source.width, height: source.height)
        return try Self.jpeg(srgb, quality: fullSizeQuality)
    }

    private static func cgImage(of image: any CapturedImage) throws(CaptureEncodingError) -> CGImage {
        guard let backed = image as? any CGImageBacked else { throw .unsupportedImage }
        return backed.cgImage
    }

    /// Draws `image` into a new opaque sRGB bitmap of the given size.
    static func redraw(_ image: CGImage, width: Int, height: Int) throws(CaptureEncodingError) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { throw .failed }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { throw .failed }
        return scaled
    }

    /// `image` as JPEG data, with only the quality option set.
    static func jpeg(_ image: CGImage, quality: Double) throws(CaptureEncodingError) -> EncodedImage {
        let data = NSMutableData()
        let type = "public.jpeg" as CFString
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type, 1, nil) else {
            throw .failed
        }
        let options = [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1)] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw .failed }
        return EncodedImage(data: data as Data, format: .jpeg, pixelWidth: image.width, pixelHeight: image.height)
    }
}
