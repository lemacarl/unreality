import Foundation

/// An 8-bit grayscale (luminance) bitmap, row-major from the top-left
/// pixel. The platform renders a captured image into one so the core can
/// compare frames (#24). It shows the screen, so it is held in memory only
/// and `description`/`dump` show only its size.
public struct GrayscaleBitmap: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public let width: Int
    public let height: Int
    /// Bytes from the start of one row to the next (at least `width`).
    public let bytesPerRow: Int
    /// `bytesPerRow * height` luminance values, 0 (black) to 255 (white).
    public let pixels: [UInt8]

    /// `nil` unless the sizes are positive and `pixels` holds every row.
    public init?(width: Int, height: Int, bytesPerRow: Int? = nil, pixels: [UInt8]) {
        let stride = bytesPerRow ?? width
        let size = stride.multipliedReportingOverflow(by: height)
        guard width > 0, height > 0, stride >= width, !size.overflow, size.partialValue == pixels.count else {
            return nil
        }
        self.width = width
        self.height = height
        self.bytesPerRow = stride
        self.pixels = pixels
    }

    public var description: String { "GrayscaleBitmap(\(width)x\(height))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A ``CapturedImage`` whose pixels the core may read for duplicate-frame
/// detection. The platform's screenshot type conforms; an image that does
/// not is never treated as a duplicate.
///
/// Contract for conformers:
/// - The luminance must be computed from this image's own pixels, which
///   already leave out excluded apps; never re-read the display or any
///   other source.
/// - Return a fresh bitmap and do not cache or retain it: it can be full
///   resolution, with readable text. ``FrameFingerprint`` averages it and
///   drops it at once.
public protocol LuminanceReadable: CapturedImage {
    /// The image as luminance, in memory only, or `nil` if its pixels
    /// cannot be read. Conformers should render it straight into a small
    /// bitmap (about 4x the grid, such as 512x288) rather than at full
    /// resolution: ``FrameFingerprint`` averages it into a much coarser grid
    /// anyway, and a small bitmap bounds both the work per check and the
    /// legible text held in memory.
    func luminance() -> GrayscaleBitmap?
}

/// A coarse luminance thumbnail of a frame: the mean luminance of each cell
/// of a fixed ``columns`` x ``rows`` grid laid over the whole image, plus
/// the image's pixel size. Two frames are compared cell by cell.
///
/// Low resolution as it is, it still shows the layout of the screen, so it
/// is held in memory only, never stored or logged; `description` and `dump`
/// show only the size.
public struct FrameFingerprint: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    public static let columns = 128
    public static let rows = 72

    public let pixelWidth: Int
    public let pixelHeight: Int
    /// `columns * rows` mean luminance values, row-major.
    let cells: [UInt8]

    /// Averages `bitmap` into the grid. `pixelWidth`/`pixelHeight` are the
    /// captured image's size (the bitmap may be downscaled); frames of
    /// different sizes always count as changed.
    public init(bitmap: GrayscaleBitmap, pixelWidth: Int, pixelHeight: Int) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        cells = Self.average(bitmap)
    }

    /// The fingerprint of a captured frame, or `nil` if its image is not
    /// ``LuminanceReadable`` or its pixels could not be read.
    public init?(frame: CapturedFrame) {
        guard let image = frame.image as? any LuminanceReadable, let bitmap = image.luminance() else {
            return nil
        }
        self.init(bitmap: bitmap, pixelWidth: image.pixelWidth, pixelHeight: image.pixelHeight)
    }

    /// Number of grid cells whose mean luminance differs from `other`'s by
    /// more than `cellTolerance`, or ``cellCount`` if the frame sizes differ.
    public func changedCells(comparedTo other: FrameFingerprint, cellTolerance: Int) -> Int {
        guard pixelWidth == other.pixelWidth, pixelHeight == other.pixelHeight else { return Self.cellCount }
        var changed = 0
        for index in cells.indices where abs(Int(cells[index]) - Int(other.cells[index])) > cellTolerance {
            changed += 1
        }
        return changed
    }

    public static var cellCount: Int { columns * rows }

    /// Area average: each cell covers pixels `[c * w / columns, (c + 1) * w / columns)`
    /// (at least one pixel, so images smaller than the grid repeat pixels).
    private static func average(_ bitmap: GrayscaleBitmap) -> [UInt8] {
        let xBounds = bounds(count: columns, length: bitmap.width)
        let yBounds = bounds(count: rows, length: bitmap.height)
        var result = [UInt8](repeating: 0, count: cellCount)
        bitmap.pixels.withUnsafeBufferPointer { pixels in
            for row in 0..<rows {
                let (top, bottom) = yBounds[row]
                for column in 0..<columns {
                    let (left, right) = xBounds[column]
                    var sum = 0
                    for line in top..<bottom {
                        let start = line * bitmap.bytesPerRow
                        for offset in left..<right { sum += Int(pixels[start + offset]) }
                    }
                    let area = (bottom - top) * (right - left)
                    result[row * columns + column] = UInt8((sum + area / 2) / area)
                }
            }
        }
        return result
    }

    private static func bounds(count: Int, length: Int) -> [(Int, Int)] {
        (0..<count).map { index in
            let lower = min(index * length / count, length - 1)
            return (lower, max(lower + 1, (index + 1) * length / count))
        }
    }

    public var description: String { "FrameFingerprint(\(pixelWidth)x\(pixelHeight))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// What ``DuplicateFrameDetector`` decided about a frame.
public enum DuplicateFrameDecision: Sendable, Equatable {
    /// Keep the frame; it becomes the reference for the next one.
    case keep(KeepReason)
    /// The screen has not changed (beyond the tolerance) since the last kept
    /// frame: skip this one.
    case duplicate

    public enum KeepReason: String, Sendable, Equatable, CaseIterable {
        /// No reference yet: the first frame, or the first after ``DuplicateFrameDetector/reset()``.
        case first
        /// More of the screen changed than the tolerance allows.
        case changed
        /// The frame's size differs from the reference (display or resolution changed).
        case sizeChanged
        /// The frame's pixels could not be read, so it cannot be compared (fail
        /// towards keeping: the reference is cleared).
        case unreadable
    }

    public var isDuplicate: Bool { self == .duplicate }
}

/// Skips screenshots of a screen that has not changed (#24).
///
/// Each frame is reduced to a ``FrameFingerprint`` and compared with the
/// last frame that was **kept** (not merely the previous one), so slow
/// changes add up until a frame is kept. A grid cell counts as changed when
/// its mean luminance moved by more than ``cellTolerance``; the frame is a
/// duplicate when at most `settings_duplicateFrameTolerancePermille`
/// thousandths of the cells changed (re-read from settings on every check;
/// 0 skips only frames in which no cell changed noticeably). The default tolerance lets a
/// blinking cursor or a ticking menu-bar clock through as a duplicate.
///
/// Pure logic: no capture, no I/O, not actor bound. Only the last kept
/// fingerprint is held, in memory. Capture wiring must call ``reset()``
/// wherever capture loses continuity (a signal, a pause, a stop, a
/// blocklist change), so a frame of a new activity is always kept.
public struct DuplicateFrameDetector: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// Default luminance change (0–255) a cell may show and still count as unchanged.
    public static let defaultCellTolerance = 3

    public let cellTolerance: Int
    private let settings: any SettingsStore
    private var reference: FrameFingerprint?

    public init(settings: any SettingsStore, cellTolerance: Int = defaultCellTolerance) {
        self.settings = settings
        self.cellTolerance = max(0, cellTolerance)
    }

    /// Whether a reference frame is held.
    public var hasReference: Bool { reference != nil }

    /// Decides whether `frame` repeats the last kept frame.
    public mutating func check(_ frame: CapturedFrame) -> DuplicateFrameDecision {
        check(FrameFingerprint(frame: frame))
    }

    /// Decides for a precomputed fingerprint (`nil`: the frame was unreadable).
    public mutating func check(_ fingerprint: FrameFingerprint?) -> DuplicateFrameDecision {
        guard let fingerprint else {
            reference = nil
            return .keep(.unreadable)
        }
        guard let reference else { return keep(fingerprint, .first) }
        guard fingerprint.pixelWidth == reference.pixelWidth, fingerprint.pixelHeight == reference.pixelHeight else {
            return keep(fingerprint, .sizeChanged)
        }
        let changed = fingerprint.changedCells(comparedTo: reference, cellTolerance: cellTolerance)
        let permille = settings.value(for: AppSettings.duplicateFrameTolerancePermille)
        if changed * 1000 <= permille * FrameFingerprint.cellCount { return .duplicate }
        return keep(fingerprint, .changed)
    }

    /// Forgets the reference, so the next frame is kept.
    public mutating func reset() {
        reference = nil
    }

    /// The reference shows the screen's layout; only whether one is held is shown.
    public var description: String { "DuplicateFrameDetector(hasReference: \(hasReference))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }

    private mutating func keep(_ fingerprint: FrameFingerprint, _ reason: DuplicateFrameDecision.KeepReason)
        -> DuplicateFrameDecision {
        reference = fingerprint
        return .keep(reason)
    }
}
