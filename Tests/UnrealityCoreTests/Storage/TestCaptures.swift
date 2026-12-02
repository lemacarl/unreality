import Foundation
import Testing
import UnrealityCore

/// Builds ``FilteredCapture`` values for storage tests the only way the
/// app can: through the privacy rules.
enum TestCaptures {
    static let box = OCRBox(minX: 0, minY: 0, width: 1, height: 0.1)

    static func image(_ bytes: String, width: Int = 4, height: Int = 3) -> EncodedImage {
        EncodedImage(data: Data(bytes.utf8), format: .jpeg, pixelWidth: width, pixelHeight: height)
    }

    static func frameText(at date: Date, app: String? = "com.apple.finder", lines: [String] = ["Hello"]) -> FrameText {
        FrameText(capturedAt: date, bundleID: app,
                  lines: lines.map { OCRLine(text: $0, confidence: 1, boundingBox: box) })
    }

    static func capture(
        at date: Date, app: String = "com.apple.finder", lines: [String] = ["Hello"], fullSize: Bool = true
    ) throws -> FilteredCapture {
        try #require(PrivacyRules().capture(
            frameText(at: date, app: app, lines: lines),
            thumbnail: image("thumb", width: 320, height: 200),
            fullSize: fullSize ? image("full-size", width: 1440, height: 900) : nil
        ))
    }

    static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "unreality-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    static func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
    }
}
