import Foundation

/// The folder holding full-size screenshot files (#26), next to the
/// database. Owner-only: the folder is 0700 and every file is created 0600
/// before any image bytes are written to it. Files are named by the
/// repository (a random UUID plus extension) and tracked in `raw_captures`.
struct RawCaptureFolder: Sendable {
    /// Why a file name was refused.
    enum NameError: Error, Equatable {
        case invalidFileName
    }

    let directory: URL
    private var files: FileManager { FileManager.default }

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

    /// The file's location. Refuses anything but a plain name inside the
    /// folder, so a stored name can never point elsewhere.
    func url(of fileName: String) throws -> URL {
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw NameError.invalidFileName
        }
        return directory.appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Writes `data` to a new 0600 file. The empty file is created with
    /// that mode first, so the bytes never sit in a file others could read.
    func write(_ data: Data, named fileName: String) throws {
        let url = try url(of: fileName)
        let path = url.path(percentEncoded: false)
        guard files.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    /// Deletes the file; a file that is already gone is not an error.
    func remove(_ fileName: String) throws {
        let url = try url(of: fileName)
        do {
            try files.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
    }

    /// Names of everything in the folder (empty when it does not exist).
    func fileNames() throws -> [String] {
        let path = directory.path(percentEncoded: false)
        guard files.fileExists(atPath: path) else { return [] }
        return try files.contentsOfDirectory(atPath: path)
    }
}
