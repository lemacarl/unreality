import CoreGraphics
import Foundation
import UnrealityCore
import Vision

/// A captured image that can hand Vision its `CGImage`. The ScreenCaptureKit
/// capturer's image type conforms to it, so ``VisionOCRService`` can read
/// its frames; any other `CapturedImage` is rejected as unsupported.
public protocol CGImageBacked: CapturedImage {
    var cgImage: CGImage { get }
}

/// ``OCRService`` backed by Apple's Vision framework (#25),
/// `VNRecognizeTextRequest`. This code makes no network request and keeps
/// the image and text in memory, returning them to the caller. Apple
/// documents Vision's text recognition as on device; the manual offline and
/// firewall check in CONTRIBUTING verifies it.
///
/// Defaults to the fast recognition level with language correction off,
/// which is cheap enough to run on every screenshot; screen text is mostly
/// clean, rendered type. Recognition runs on one shared serial background
/// queue, never on the caller's actor, so calls cannot pile up Vision jobs
/// in parallel. A started recognition is not cancellable; it runs to the
/// end and the caller drops the result if it is no longer wanted.
/// `VNRecognizeTextRequest.revision` is not pinned, so results can change
/// between macOS versions.
public struct VisionOCRService: OCRService {
    /// Vision's speed/accuracy trade-off.
    public enum RecognitionLevel: String, Sendable, CaseIterable {
        case fast
        case accurate
    }

    private static let queue = DispatchQueue(label: "com.lemacarl.unreality.ocr", qos: .utility)

    public let recognitionLevel: RecognitionLevel
    public let usesLanguageCorrection: Bool

    public init(recognitionLevel: RecognitionLevel = .fast, usesLanguageCorrection: Bool = false) {
        self.recognitionLevel = recognitionLevel
        self.usesLanguageCorrection = usesLanguageCorrection
    }

    public func recognizeText(in image: any CapturedImage) async throws(OCRError) -> OCRResult {
        guard let backed = image as? any CGImageBacked else { throw .unsupportedImage }
        let level = recognitionLevel
        let correction = usesLanguageCorrection
        let outcome: Result<OCRResult, OCRError> = await withCheckedContinuation { continuation in
            Self.queue.async {
                continuation.resume(returning: Self.recognize(backed.cgImage, level: level, correction: correction))
            }
        }
        return try outcome.get()
    }

    /// Runs one synchronous Vision request. Errors keep only their domain
    /// and code.
    static func recognize(
        _ image: CGImage, level: RecognitionLevel, correction: Bool
    ) -> Result<OCRResult, OCRError> {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level == .fast ? .fast : .accurate
        request.usesLanguageCorrection = correction
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            let nsError = error as NSError
            return .failure(.failed(domain: nsError.domain, code: nsError.code))
        }
        let lines = (request.results ?? []).compactMap { observation -> OCRLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return OCRLine(
                text: candidate.string,
                confidence: Double(candidate.confidence),
                boundingBox: OCRBox(
                    minX: Double(box.origin.x), minY: Double(box.origin.y),
                    width: Double(box.size.width), height: Double(box.size.height)
                )
            )
        }
        return .success(OCRResult(lines: lines))
    }
}
