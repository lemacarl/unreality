import Foundation

/// A screenshot's thumbnail, OCR text and (optionally) full-size image that
/// passed the privacy rules at store time (#26). Only
/// ``PrivacyRules/capture(_:thumbnail:fullSize:)`` creates one: the
/// initialiser is private to this file and the type is not `Decodable`.
/// Capture storage accepts nothing else (``CaptureRepository/insert(_:)``),
/// the same pattern as ``FilteredEvent``.
///
/// It carries the frontmost app's bundle ID only: never a window title, URL,
/// app display name or process ID. `description` and `dump` never show the
/// text or image bytes.
public struct FilteredCapture: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// The largest thumbnail side, in pixels, that may be stored.
    public static let maxThumbnailPixelSize = 400
    /// The largest thumbnail, in bytes, that may be stored. A 400-pixel
    /// JPEG is far smaller; a full-size screenshot is far larger.
    public static let maxThumbnailBytes = 200_000

    /// When the screenshot was taken.
    public let capturedAt: Date
    /// The frontmost app's bundle ID while it was taken; never empty.
    public let appBundleID: String
    /// The recognised lines, each redacted by ``OCRRedaction`` (#109), joined
    /// with newlines; empty when none.
    public let text: String
    public let thumbnail: EncodedImage
    /// The full-size image, kept only for the raw-capture window (#27).
    public let fullSize: EncodedImage?

    fileprivate init(
        capturedAt: Date, appBundleID: String, text: String, thumbnail: EncodedImage, fullSize: EncodedImage?
    ) {
        self.capturedAt = capturedAt
        self.appBundleID = appBundleID
        self.text = text
        self.thumbnail = thumbnail
        self.fullSize = fullSize
    }

    public var description: String {
        "FilteredCapture(capturedAt: \(capturedAt), app: \(appBundleID), \(text.count) text characters, "
            + "thumbnail: \(thumbnail), fullSize: \(fullSize.map(String.init(describing:)) ?? "nil"))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

extension PrivacyRules {
    /// `text` and its images as they may be stored, or `nil` when they must
    /// be dropped. The bundle ID is checked against these rules (the current
    /// ones, when called through ``PrivacyFilter``), not the ones in force
    /// when the screenshot was taken: dropped when the app is now excluded,
    /// when it is Unreality itself, and when there is no bundle ID (no rule
    /// could match it; fails closed). See ``CaptureExclusion/excludes(bundleID:)``.
    /// Also dropped when the thumbnail is stated to be larger than
    /// ``FilteredCapture/maxThumbnailPixelSize`` on either side, or its
    /// bytes exceed ``FilteredCapture/maxThumbnailBytes``, so a full-size
    /// image is not kept for the thumbnails' longer retention by mistake.
    /// The stated size is the encoder's; the bytes are not decoded.
    /// The text is redacted line by line with ``OCRRedaction`` (#109), so
    /// storage never receives the unredacted text.
    ///
    /// Only the bundle ID is checked here: ``FrameText`` has no site. A
    /// site rule that changed since the screenshot was taken is covered by
    /// the caller dropping results after any blocklist change.
    public func capture(
        _ text: FrameText, thumbnail: EncodedImage, fullSize: EncodedImage?
    ) -> FilteredCapture? {
        let limit = FilteredCapture.maxThumbnailPixelSize
        guard thumbnail.pixelWidth <= limit, thumbnail.pixelHeight <= limit,
              thumbnail.data.count <= FilteredCapture.maxThumbnailBytes,
              !CaptureExclusion(blocklist: blocklist).excludes(bundleID: text.bundleID),
              let bundleID = text.bundleID?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return FilteredCapture(
            capturedAt: text.capturedAt, appBundleID: bundleID,
            text: OCRRedaction.redact(lines: text.lines.map(\.text), urls: urlRedaction).joined(separator: "\n"),
            thumbnail: thumbnail,
            fullSize: fullSize
        )
    }
}

extension PrivacyFilter {
    /// ``PrivacyRules/capture(_:thumbnail:fullSize:)`` with the current rules.
    public func capture(
        _ text: FrameText, thumbnail: EncodedImage, fullSize: EncodedImage?
    ) -> FilteredCapture? {
        rules.capture(text, thumbnail: thumbnail, fullSize: fullSize)
    }
}
