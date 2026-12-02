import Foundation

/// The text recognised in one screenshot, with when it was taken and the
/// bundle ID of the app that was frontmost (#25). This is what capture
/// storage (#26) keeps. No display name, window title or URL is attached,
/// matching what activity storage keeps, and the image is not part of it.
/// `description` and `dump` never show the text.
public struct FrameText: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// When the screenshot was taken.
    public var capturedAt: Date
    /// The frontmost app's bundle ID while it was taken.
    public var bundleID: String?
    /// Recognised lines, trimmed, in reading order; never empty strings.
    public var lines: [OCRLine]

    public init(capturedAt: Date, bundleID: String?, lines: [OCRLine]) {
        self.capturedAt = capturedAt
        self.bundleID = bundleID
        self.lines = lines
    }

    /// The lines joined with newlines.
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    public var description: String {
        "FrameText(capturedAt: \(capturedAt), \(lines.count) lines)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Turns a captured frame into ``FrameText`` (#25): runs the injected
/// ``OCRService`` on the frame's image and attributes the text to the
/// frame's time and the bundle ID of the sample that was frontmost while it was taken (from
/// ``ScreenCaptureOutcome/captured(_:during:)``, which already passed the
/// privacy filter). Lines are trimmed; blank lines and lines below
/// ``minimumConfidence`` are dropped. Nothing is stored or sent.
public struct FrameTextRecognizer: Sendable {
    public let service: any OCRService
    /// Lines the service is less confident about than this are dropped.
    /// 0 keeps every non-blank line. Clamped to 0...1.
    public let minimumConfidence: Double

    public init(service: any OCRService, minimumConfidence: Double = 0) {
        self.service = service
        let clamped = min(max(minimumConfidence, 0), 1)
        self.minimumConfidence = clamped.isNaN ? 0 : clamped
    }

    public func recognize(
        _ frame: CapturedFrame, during sample: ActivitySample
    ) async throws(OCRError) -> FrameText {
        let result = try await service.recognizeText(in: frame.image)
        let lines = result.lines.compactMap { line -> OCRLine? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, line.confidence >= minimumConfidence else { return nil }
            var trimmed = line
            trimmed.text = text
            return trimmed
        }
        return FrameText(
            capturedAt: frame.capturedAt, bundleID: sample.app.bundleID, lines: lines
        )
    }
}
