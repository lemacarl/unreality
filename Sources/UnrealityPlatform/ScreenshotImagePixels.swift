import CoreGraphics
import Foundation
import UnrealityCore

/// The ScreenCaptureKit screenshot hands its `CGImage` to Vision (#25) and
/// the JPEG encoder (#26), and its luminance to duplicate-frame detection
/// (#24). Without these conformances every real frame would be refused as
/// unsupported (#110) and never compared (#111).
extension ScreenshotImage: CGImageBacked, LuminanceReadable {}

extension LuminanceReadable where Self: CGImageBacked {
    /// The image's own pixels (which already leave out excluded apps)
    /// rendered straight into a small DeviceGray bitmap, at most
    /// ``LuminanceRendering/maxWidth`` x ``LuminanceRendering/maxHeight``,
    /// keeping the aspect ratio and never enlarging. Fresh on every call,
    /// never cached: it can show large text.
    public func luminance() -> GrayscaleBitmap? {
        LuminanceRendering.render(cgImage)
    }
}

/// Renders a `CGImage` into a small 8-bit grayscale bitmap for
/// ``DuplicateFrameDetector`` (#24, #111). Reads only the image passed in,
/// never the display; holds nothing between calls.
public enum LuminanceRendering {
    /// About 4x ``FrameFingerprint``'s 128x72 grid on each side.
    public static let maxWidth = 512
    public static let maxHeight = 288

    /// The bitmap's size for an image of the given size: scaled down to fit
    /// `maxWidth` x `maxHeight` keeping the aspect ratio, at least 1x1, never
    /// enlarged. `nil` for an empty size.
    public static func size(
        width: Int, height: Int, maxWidth: Int = LuminanceRendering.maxWidth,
        maxHeight: Int = LuminanceRendering.maxHeight
    ) -> (width: Int, height: Int)? {
        guard width > 0, height > 0, maxWidth > 0, maxHeight > 0 else { return nil }
        let scale = min(1, Double(maxWidth) / Double(width), Double(maxHeight) / Double(height))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// `image` as luminance, row-major from the top-left pixel, or `nil` if
    /// it cannot be drawn. Never larger than ``maxWidth`` x ``maxHeight``.
    public static func render(_ image: CGImage) -> GrayscaleBitmap? {
        render(image, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// Smaller limits only: larger ones are clamped to ``maxWidth`` x ``maxHeight``.
    static func render(_ image: CGImage, maxWidth: Int, maxHeight: Int) -> GrayscaleBitmap? {
        guard let dimensions = size(
            width: image.width, height: image.height, maxWidth: min(maxWidth, Self.maxWidth),
            maxHeight: min(maxHeight, Self.maxHeight)
        ) else { return nil }
        let (width, height) = dimensions
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return GrayscaleBitmap(width: width, height: height, pixels: pixels)
    }
}
