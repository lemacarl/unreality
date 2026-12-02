import Foundation

/// A screenshot, or a thumbnail of one, encoded for storage (#26). It can
/// show anything that was on screen, so `description` and `dump` show only
/// the format, size and byte count.
public struct EncodedImage: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// The encoding of ``data``.
    public enum Format: String, Sendable, Equatable, CaseIterable {
        case jpeg

        /// File name extension for a file holding this format. Never remove
        /// a format while files of it can exist: raw-capture deletion only
        /// touches names with a known extension, so its files would be kept.
        public var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            }
        }
    }

    public let data: Data
    public let format: Format
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(data: Data, format: Format, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var description: String {
        "EncodedImage(\(format.rawValue), \(pixelWidth)x\(pixelHeight), \(data.count) bytes)"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
