import Foundation

/// Why text recognition failed. Carries no image data or recognised text,
/// so it is safe to log.
public enum OCRError: Error, Sendable, Equatable {
    /// The image is not one this service can read (for example a
    /// ``FakeScreenCapturer/FakeImage`` passed to the Vision service).
    case unsupportedImage
    /// The recognition request failed, by the error's domain and code only.
    case failed(domain: String, code: Int)
}

/// Where a line sits in the image, normalised to 0...1 with the origin at
/// the bottom left (Vision's convention).
public struct OCRBox: Sendable, Equatable {
    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double

    public init(minX: Double, minY: Double, width: Double, height: Double) {
        self.minX = minX
        self.minY = minY
        self.width = width
        self.height = height
    }
}

/// One recognised line of text. It can hold anything that was on screen,
/// so `description` and `dump` never show the text.
public struct OCRLine: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var text: String
    /// The recogniser's confidence, 0...1.
    public var confidence: Double
    public var boundingBox: OCRBox

    public init(text: String, confidence: Double, boundingBox: OCRBox) {
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
    }

    public var description: String { "OCRLine(\(text.count) characters, confidence: \(confidence))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The text recognised in one image, in the recogniser's reading order.
/// `description` and `dump` show only counts.
public struct OCRResult: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public var lines: [OCRLine]

    public init(lines: [OCRLine]) {
        self.lines = lines
    }

    /// The lines joined with newlines.
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    public var description: String { "OCRResult(\(lines.count) lines)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Recognises text in a captured screenshot (#25). The real implementation
/// uses Apple's Vision framework in UnrealityPlatform; ``FakeOCRService``
/// is the test double.
///
/// Contract:
/// - Recognition runs on this Mac only. An implementation must never send
///   the image or its text anywhere, and never write either to disk.
/// - It returns the text; storing it is the caller's job (#26).
/// - Errors carry no image data or text.
/// - Recognition is not cancellable. A caller that paused, stopped or
///   changed the blocklist meanwhile must drop the result.
public protocol OCRService: Sendable {
    func recognizeText(in image: any CapturedImage) async throws(OCRError) -> OCRResult
}

/// Test double for ``OCRService``. Returns ``result`` for every image, or
/// throws ``nextError`` (once). Thread-safe.
public final class FakeOCRService: OCRService, @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private var stored: OCRResult
    private var error: OCRError?
    private var sizes: [OCRImageSize] = []

    /// The pixel size of an image passed to the fake.
    public struct OCRImageSize: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public init(result: OCRResult = OCRResult(lines: [])) {
        stored = result
    }

    /// Returned by every successful call.
    public var result: OCRResult {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// Thrown by the next call instead of returning ``result``.
    public var nextError: OCRError? {
        get { lock.withLock { error } }
        set { lock.withLock { error = newValue } }
    }

    /// The size of each image passed in, in order.
    public var requests: [OCRImageSize] { lock.withLock { sizes } }

    public func recognizeText(in image: any CapturedImage) async throws(OCRError) -> OCRResult {
        let (result, error) = lock.withLock {
            sizes.append(OCRImageSize(width: image.pixelWidth, height: image.pixelHeight))
            defer { self.error = nil }
            return (stored, self.error)
        }
        if let error { throw error }
        return result
    }
}
