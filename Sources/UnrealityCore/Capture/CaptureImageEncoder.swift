import Foundation

/// Why encoding a screenshot failed. Carries no image data.
public enum CaptureEncodingError: Error, Sendable, Equatable {
    /// The image is not one this encoder can read (for example a
    /// ``FakeScreenCapturer/FakeImage`` passed to the ImageIO encoder).
    case unsupportedImage
    /// Scaling or encoding failed.
    case failed
}

/// Encodes a captured screenshot for the capture store (#26): a small
/// thumbnail, kept with the OCR text, and the full-size image, kept only for
/// the raw-capture window. The real implementation uses ImageIO in
/// UnrealityPlatform; ``FakeCaptureImageEncoder`` is the test double.
///
/// Contract: encoding runs in memory and returns the bytes; it never writes
/// anything to disk (the repository does) or sends anything anywhere, and
/// writes no capture time, location, device, display or app metadata.
public protocol CaptureImageEncoder: Sendable {
    /// The image scaled so its longer side is at most `maxPixelSize` pixels
    /// (never enlarged), encoded.
    func thumbnail(of image: any CapturedImage, maxPixelSize: Int) throws(CaptureEncodingError) -> EncodedImage
    /// The image at its full size, encoded.
    func fullSize(of image: any CapturedImage) throws(CaptureEncodingError) -> EncodedImage
}

/// Test double for ``CaptureImageEncoder``. Returns fixed bytes with the
/// sizes a real encoder would report, or throws ``nextError`` (once).
/// Thread-safe.
public final class FakeCaptureImageEncoder: CaptureImageEncoder, @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var error: CaptureEncodingError?
    private var thumbnailOverride: EncodedImage?
    private var calls = 0

    public init() {}

    /// Thrown by the next call instead of returning an image.
    public var nextError: CaptureEncodingError? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    /// Returned by the next ``thumbnail(of:maxPixelSize:)`` call instead of
    /// the scaled size, for example to report an oversized thumbnail.
    public var nextThumbnail: EncodedImage? {
        get { lock.withLock { thumbnailOverride } }
        set { lock.withLock { thumbnailOverride = newValue } }
    }

    /// How many images were encoded or refused.
    public var callCount: Int { lock.withLock { calls } }

    public func thumbnail(
        of image: any CapturedImage, maxPixelSize: Int
    ) throws(CaptureEncodingError) -> EncodedImage {
        try next()
        if let override = lock.withLock({ defer { thumbnailOverride = nil }; return thumbnailOverride }) {
            return override
        }
        let longest = max(image.pixelWidth, image.pixelHeight, 1)
        let scale = min(1, Double(max(maxPixelSize, 1)) / Double(longest))
        return EncodedImage(
            data: Data("fake-thumbnail".utf8), format: .jpeg,
            pixelWidth: max(1, Int((Double(image.pixelWidth) * scale).rounded())),
            pixelHeight: max(1, Int((Double(image.pixelHeight) * scale).rounded()))
        )
    }

    public func fullSize(of image: any CapturedImage) throws(CaptureEncodingError) -> EncodedImage {
        try next()
        return EncodedImage(
            data: Data("fake-full-size".utf8), format: .jpeg, pixelWidth: image.pixelWidth,
            pixelHeight: image.pixelHeight
        )
    }

    private func next() throws(CaptureEncodingError) {
        let error = lock.withLock {
            calls += 1
            defer { self.error = nil }
            return self.error
        }
        if let error { throw error }
    }
}
