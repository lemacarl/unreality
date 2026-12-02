import Foundation
import Testing
import UnrealityCore

// Fixture screens are drawn in code (no real screenshots in a public repo):
// a 1280x720 "desktop" whose fingerprint cells are exactly 10x10 pixels.

/// A synthetic grayscale screen that tests draw on.
private struct Screen {
    var width = 1280
    var height = 720
    var pixels: [UInt8]

    init(width: Int = 1280, height: Int = 720) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height)
        // A vertical gradient background, a light window and lines of "text".
        for line in 0..<height {
            for column in 0..<width { pixels[line * width + column] = UInt8(40 + line * 60 / height) }
        }
        fill(left: 100, top: 80, width: 700, height: 500, value: 235)
        for row in 0..<12 { drawText(left: 130, top: 120 + row * 30, width: 600) }
    }

    mutating func fill(left: Int, top: Int, width: Int, height: Int, value: UInt8) {
        for line in top..<min(top + height, self.height) {
            for column in left..<min(left + width, self.width) { pixels[line * self.width + column] = value }
        }
    }

    /// 14-pixel-high "glyphs": dark 3-pixel strokes every 6 pixels.
    mutating func drawText(left: Int, top: Int, width: Int) {
        for line in top..<(top + 14) {
            for column in left..<(left + width) where (column - left) % 6 < 3 {
                pixels[line * self.width + column] = 30
            }
        }
    }

    /// Inverts whole 10x10 fingerprint cells, in reading order from the top-left.
    mutating func invertCells(_ count: Int) {
        for cell in 0..<count {
            let left = (cell % FrameFingerprint.columns) * 10
            let top = (cell / FrameFingerprint.columns) * 10
            for line in top..<(top + 10) {
                for column in left..<(left + 10) {
                    pixels[line * width + column] = 255 - pixels[line * width + column]
                }
            }
        }
    }

    var bitmap: GrayscaleBitmap {
        guard let bitmap = GrayscaleBitmap(width: width, height: height, pixels: pixels) else {
            preconditionFailure("fixture bitmap is valid")
        }
        return bitmap
    }

    var frame: CapturedFrame {
        CapturedFrame(capturedAt: Date(timeIntervalSince1970: 0), image: FixtureImage(screen: self))
    }
}

/// A readable captured image, optionally reporting a different pixel size
/// than its bitmap (a downscaled rendering) or failing to read.
private struct FixtureImage: LuminanceReadable {
    let pixelWidth: Int
    let pixelHeight: Int
    let bitmap: GrayscaleBitmap?

    init(screen: Screen) {
        pixelWidth = screen.width
        pixelHeight = screen.height
        bitmap = screen.bitmap
    }

    init(pixelWidth: Int, pixelHeight: Int, bitmap: GrayscaleBitmap?) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.bitmap = bitmap
    }

    func luminance() -> GrayscaleBitmap? { bitmap }
}

private func frame(_ image: any CapturedImage) -> CapturedFrame {
    CapturedFrame(capturedAt: Date(timeIntervalSince1970: 0), image: image)
}

@Suite("Duplicate-frame detection (#24)")
struct DuplicateFrameDetectorTests {
    let settings = InMemorySettingsStore()
    private let base = Screen()

    func makeDetector() -> DuplicateFrameDetector { DuplicateFrameDetector(settings: settings) }

    @Test("the first frame is kept and an identical one is skipped")
    func identical() {
        var detector = makeDetector()
        #expect(detector.check(base.frame) == .keep(.first))
        #expect(detector.hasReference)
        #expect(detector.check(base.frame) == .duplicate)
        #expect(detector.check(base.frame).isDuplicate)
    }

    @Test("a blinking cursor and a ticking menu-bar clock are skipped by default")
    func smallChangesSkipped() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        var cursor = base
        cursor.fill(left: 404, top: 118, width: 2, height: 18, value: 0)
        #expect(detector.check(cursor.frame) == .duplicate)
        var clock = base
        clock.fill(left: 1200, top: 3, width: 60, height: 14, value: 250)
        #expect(detector.check(clock.frame) == .duplicate)
    }

    @Test("a new window or a scrolled page is kept")
    func realChangesKept() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        var window = base
        window.fill(left: 600, top: 200, width: 400, height: 300, value: 200)
        #expect(detector.check(window.frame) == .keep(.changed))
        // Scrolling moves every text line in the window.
        var scrolled = Screen()
        scrolled.fill(left: 100, top: 80, width: 700, height: 500, value: 235)
        for row in 0..<12 { scrolled.drawText(left: 130, top: 105 + row * 30, width: 600) }
        #expect(detector.check(scrolled.frame) == .keep(.changed))
    }

    @Test("slow changes add up against the last kept frame, which then becomes the reference")
    func changesAccumulate() {
        var detector = makeDetector()
        var screen = base
        _ = detector.check(screen.frame)
        // Type word by word on an empty line: each frame alone is a duplicate
        // of the previous one, but the total eventually is not.
        var decisions: [DuplicateFrameDecision] = []
        for word in 0..<20 {
            screen.drawText(left: 130 + word * 30, top: 480, width: 24)
            decisions.append(detector.check(screen.frame))
            if decisions.last != .duplicate { break }
        }
        #expect(decisions.first == .duplicate)
        #expect(decisions.last == .keep(.changed))
        #expect(decisions.count == 8) // 6 cells per word: 7 x 6 = 42 <= 46, 48 > 46
        screen.drawText(left: 700, top: 520, width: 24)
        #expect(detector.check(screen.frame) == .duplicate)
    }

    @Test("the tolerance boundary is inclusive: 46 of 9216 cells at 0.5% is a duplicate, 47 is not")
    func boundary() {
        #expect(FrameFingerprint.cellCount == 9216)
        var detector = makeDetector()
        _ = detector.check(base.frame)
        var atLimit = base
        atLimit.invertCells(46)
        #expect(detector.check(atLimit.frame) == .duplicate)
        var over = base
        over.invertCells(47)
        #expect(detector.check(over.frame) == .keep(.changed))
    }

    @Test("the threshold comes from settings and is re-read on every check")
    func thresholdFromSettings() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        var cursor = base
        cursor.fill(left: 404, top: 118, width: 2, height: 18, value: 0)
        settings.setValue(0, for: AppSettings.duplicateFrameTolerancePermille)
        #expect(detector.check(cursor.frame) == .keep(.changed))
        #expect(detector.check(cursor.frame) == .duplicate)

        var bigger = cursor
        bigger.invertCells(400) // about 4.3%
        #expect(detector.check(bigger.frame) == .keep(.changed))
        settings.setValue(50, for: AppSettings.duplicateFrameTolerancePermille)
        var back = bigger
        back.invertCells(400)
        #expect(detector.check(back.frame) == .duplicate)
        settings.setValue(500, for: AppSettings.duplicateFrameTolerancePermille)
        #expect(settings.value(for: AppSettings.duplicateFrameTolerancePermille) == 50)
    }

    @Test("luminance noise within the cell tolerance is no change, even at a threshold of 0")
    func noise() {
        settings.setValue(0, for: AppSettings.duplicateFrameTolerancePermille)
        var detector = makeDetector()
        _ = detector.check(base.frame)
        var noisy = base
        noisy.pixels = noisy.pixels.map { $0 &+ ($0 < 250 ? 2 : 0) }
        #expect(detector.check(noisy.frame) == .duplicate)
        var strict = DuplicateFrameDetector(settings: settings, cellTolerance: 0)
        _ = strict.check(base.frame)
        #expect(strict.check(noisy.frame) == .keep(.changed))
        #expect(DuplicateFrameDetector(settings: settings, cellTolerance: -4).cellTolerance == 0)
    }

    @Test("a different frame size is always kept")
    func sizeChange() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        let wider = FixtureImage(pixelWidth: 2560, pixelHeight: 1440, bitmap: base.bitmap)
        #expect(detector.check(frame(wider)) == .keep(.sizeChanged))
        #expect(detector.check(frame(wider)) == .duplicate)
    }

    @Test("unreadable frames are kept and clear the reference")
    func unreadable() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        let opaque = FakeScreenCapturer.FakeImage(pixelWidth: 1280, pixelHeight: 720)
        #expect(detector.check(frame(opaque)) == .keep(.unreadable))
        #expect(!detector.hasReference)
        #expect(detector.check(base.frame) == .keep(.first))
        let failed = FixtureImage(pixelWidth: 1280, pixelHeight: 720, bitmap: nil)
        #expect(detector.check(frame(failed)) == .keep(.unreadable))
        #expect(detector.check(nil) == .keep(.unreadable))
    }

    @Test("reset makes the next frame a first frame")
    func reset() {
        var detector = makeDetector()
        _ = detector.check(base.frame)
        detector.reset()
        #expect(!detector.hasReference)
        #expect(detector.check(base.frame) == .keep(.first))
    }

    @Test("a downscaled rendering of the same screen matches the full-size one")
    func downscaledRendering() throws {
        var half = [UInt8](repeating: 0, count: 640 * 360)
        for line in 0..<360 {
            for column in 0..<640 {
                let corner = line * 2 * 1280 + column * 2
                let sum = Int(base.pixels[corner]) + Int(base.pixels[corner + 1])
                    + Int(base.pixels[corner + 1280]) + Int(base.pixels[corner + 1281])
                half[line * 640 + column] = UInt8((sum + 2) / 4)
            }
        }
        let small = try #require(GrayscaleBitmap(width: 640, height: 360, pixels: half))
        let full = FrameFingerprint(bitmap: base.bitmap, pixelWidth: 1280, pixelHeight: 720)
        let scaled = FrameFingerprint(bitmap: small, pixelWidth: 1280, pixelHeight: 720)
        #expect(scaled.changedCells(comparedTo: full, cellTolerance: 1) == 0)
    }

    @Test("odd sizes, padded rows and images smaller than the grid are averaged without gaps")
    func oddSizes() throws {
        let tiny = try #require(GrayscaleBitmap(width: 3, height: 2, pixels: [0, 100, 200, 50, 150, 250]))
        let tinyPrint = FrameFingerprint(bitmap: tiny, pixelWidth: 3, pixelHeight: 2)
        #expect(tinyPrint.changedCells(comparedTo: tinyPrint, cellTolerance: 0) == 0)
        // A padded row stride: padding bytes must not be read.
        let padded = try #require(
            GrayscaleBitmap(width: 2, height: 2, bytesPerRow: 4, pixels: [9, 9, 255, 255, 9, 9, 255, 255])
        )
        let plain = try #require(GrayscaleBitmap(width: 2, height: 2, pixels: [9, 9, 9, 9]))
        let fromPadded = FrameFingerprint(bitmap: padded, pixelWidth: 2, pixelHeight: 2)
        let fromPlain = FrameFingerprint(bitmap: plain, pixelWidth: 2, pixelHeight: 2)
        #expect(fromPadded == fromPlain)
        let odd = Screen(width: 1283, height: 721)
        var detector = makeDetector()
        #expect(detector.check(odd.frame) == .keep(.first))
        #expect(detector.check(odd.frame) == .duplicate)
    }

    @Test("bitmaps with a wrong size or pixel count are rejected")
    func invalidBitmaps() {
        #expect(GrayscaleBitmap(width: 0, height: 1, pixels: []) == nil)
        #expect(GrayscaleBitmap(width: 2, height: 2, pixels: [1, 2, 3]) == nil)
        #expect(GrayscaleBitmap(width: 2, height: 1, bytesPerRow: 1, pixels: [1, 2]) == nil)
        #expect(GrayscaleBitmap(width: 2, height: Int.max, bytesPerRow: 4, pixels: [1]) == nil)
        #expect(GrayscaleBitmap(width: 2, height: 1, bytesPerRow: 3, pixels: [1, 2, 3]) != nil)
    }

    @Test("bitmaps and fingerprints never show pixel data in descriptions or dumps")
    func redaction() {
        let bitmap = base.bitmap
        let fingerprint = FrameFingerprint(bitmap: bitmap, pixelWidth: 1280, pixelHeight: 720)
        #expect(String(describing: bitmap) == "GrayscaleBitmap(1280x720)")
        #expect(String(reflecting: bitmap) == "GrayscaleBitmap(1280x720)")
        #expect(String(describing: fingerprint) == "FrameFingerprint(1280x720)")
        #expect(String(reflecting: fingerprint) == "FrameFingerprint(1280x720)")
        var dumped = ""
        dump(bitmap, to: &dumped)
        dump(fingerprint, to: &dumped)
        var detector = makeDetector()
        _ = detector.check(base.frame)
        #expect(String(describing: detector) == "DuplicateFrameDetector(hasReference: true)")
        #expect(String(reflecting: detector) == "DuplicateFrameDetector(hasReference: true)")
        dump(detector, to: &dumped)
        #expect(!dumped.contains("235"))
        #expect(!dumped.contains("pixels"))
        #expect(!dumped.contains("cells"))
    }
}
