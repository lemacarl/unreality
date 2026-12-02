import Foundation

/// The folder holding full-size screenshot files (#26), next to the
/// database. Owner-only: the folder is 0700, and every file is created
/// exclusively with mode 0600 (`O_CREAT | O_EXCL | O_NOFOLLOW`) before any
/// image bytes are written to it. Files are named by the repository and
/// tracked in `raw_captures`.
///
/// Only names the repository can create (``isCaptureFileName(_:)``: a UUID
/// and a known image extension) are ever read, written or deleted, so a
/// wrong folder or a tampered row cannot reach any other file.
struct RawCaptureFolder: Sendable {
    /// Why a file name was refused.
    enum NameError: Error, Equatable {
        case invalidFileName
    }

    let directory: URL
    private var files: FileManager { FileManager.default }

    /// A new file name for an image in `format`: `<UUID>.<extension>`.
    static func newFileName(for format: EncodedImage.Format) -> String {
        "\(UUID().uuidString).\(format.fileExtension)"
    }

    /// Whether `name` is one ``newFileName(for:)`` could have made.
    static func isCaptureFileName(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let stem = parts.first, let suffix = parts.last else { return false }
        return UUID(uuidString: String(stem))?.uuidString == String(stem)
            && EncodedImage.Format.allCases.contains { $0.fileExtension == String(suffix) }
    }

    /// Creates the folder if needed, makes it owner-only (0700) and
    /// excludes it from backups (Time Machine).
    func prepare() throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try folder.setResourceValues(values)
    }

    /// The file's location. Refuses any name ``newFileName(for:)`` could
    /// not have made.
    func url(of fileName: String) throws -> URL {
        guard Self.isCaptureFileName(fileName) else { throw NameError.invalidFileName }
        return directory.appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Writes `data` to a new file, created exclusively with mode 0600; an
    /// existing file or link of that name is an error (`POSIXError`, with
    /// the `errno` of the failed open), never followed.
    func write(_ data: Data, named fileName: String) throws {
        let path = try url(of: fileName).path(percentEncoded: false)
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    /// Deletes the file with `unlink(2)`, which never removes a directory
    /// and removes a link rather than its target; a file that is already
    /// gone is not an error. Failures throw `POSIXError` with the `errno`.
    func remove(_ fileName: String) throws {
        let path = try url(of: fileName).path(percentEncoded: false)
        guard unlink(path) == 0 || errno == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Names of the regular files in the folder that ``isCaptureFileName(_:)``
    /// accepts (empty when the folder does not exist). Anything else is
    /// never listed, so never deleted.
    func captureFileNames() throws -> [String] {
        let path = directory.path(percentEncoded: false)
        guard files.fileExists(atPath: path) else { return [] }
        return try files.contentsOfDirectory(atPath: path).filter { name in
            guard Self.isCaptureFileName(name) else { return false }
            let item = directory.appending(path: name).path(percentEncoded: false)
            // Not following links: a link is never a capture file.
            let type = (try? files.attributesOfItem(atPath: item))?[.type] as? FileAttributeType
            return type == .typeRegular
        }
    }
}
