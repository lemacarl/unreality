import Foundation
import GRDB

/// Owns the SQLite connection and applies migrations on open.
///
/// File-backed databases use a GRDB `DatabasePool` (WAL: concurrent reads,
/// serialised writes); in-memory databases (tests) use a `DatabaseQueue`.
/// Both are thread-safe, so the manager is `Sendable` and can be shared
/// across actors. See docs/ARCHITECTURE.md, "Storage".
public final class DatabaseManager: Sendable {
    /// File name of the database inside its directory.
    public static let fileName = "unreality.sqlite"

    let writer: any DatabaseWriter
    /// The folder `open(in:)` opened; `nil` in memory.
    let directory: URL?

    private init(writer: any DatabaseWriter, directory: URL?) throws {
        self.writer = writer
        self.directory = directory
        try Migrations.migrator.migrate(writer)
    }

    /// Opens (creating if needed) the database file in `directory`.
    ///
    /// On every open the directory is made owner-only (0700) and the
    /// database, `-wal` and `-shm` files owner read/write (0600). The main
    /// file is created 0600 before SQLite opens it, and SQLite gives the
    /// `-wal` and `-shm` files it creates the main file's mode.
    /// - Parameter directory: injectable for tests; the app passes
    ///   `defaultDirectory()`.
    public static func open(in directory: URL) throws -> DatabaseManager {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        let path = directory.appending(path: fileName).path(percentEncoded: false)
        if !files.fileExists(atPath: path) {
            // An empty file is a valid empty SQLite database.
            files.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let pool = try DatabasePool(path: path, configuration: configuration())
        let manager = try DatabaseManager(writer: pool, directory: directory)
        for file in [path, path + "-wal", path + "-shm"] where files.fileExists(atPath: file) {
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        }
        return manager
    }

    /// A fresh, private in-memory database, migrated to the latest schema.
    public static func inMemory() throws -> DatabaseManager {
        try DatabaseManager(writer: DatabaseQueue(configuration: configuration()), directory: nil)
    }

    /// `~/Library/Application Support/<bundle identifier>`.
    public static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appending(path: AppIdentity.bundleIdentifier, directoryHint: .isDirectory)
    }

    /// Identifiers of the migrations applied to this database, in order.
    public func appliedMigrations() throws -> [String] {
        try writer.read { try Migrations.migrator.appliedMigrations($0) }
    }

    /// Repairs sessions left open by a crash (or by a close that never
    /// succeeded): each is closed at the end of its last stored event, and
    /// one without events is deleted. Otherwise the timeline would stretch
    /// it to now on every later day. Run it once per launch, before capture
    /// opens a session, because it also closes a session that is still in
    /// use.
    /// - Returns: the number of sessions closed or deleted.
    @discardableResult
    public func repairOpenSessions() throws -> Int {
        try GRDBActivityRepository(writer: writer).repairOpenSessions()
    }

    /// Repository over this database.
    public func activityRepository() -> any ActivityRepository {
        GRDBActivityRepository(writer: writer)
    }

    /// Presence repository over this database (#33).
    public func presenceRepository() -> any PresenceRepository {
        GRDBPresenceRepository(writer: writer)
    }

    /// Hourly summary repository over this database (#151).
    public func hourlySummaryRepository() -> any HourlySummaryRepository {
        GRDBHourlySummaryRepository(writer: writer)
    }

    /// Day summary repository over this database (#179).
    public func dailySummaryRepository() -> any DailySummaryRepository {
        GRDBDailySummaryRepository(writer: writer)
    }

    /// Project and grouping rule repository over this database (#37).
    public func projectRepository() -> any ProjectRepository {
        GRDBProjectRepository(writer: writer)
    }

    /// Name of the raw-capture folder inside the database's directory. The
    /// `.noindex` suffix keeps Spotlight from indexing its images.
    public static let rawCaptureFolderName = "RawCaptures.noindex"

    /// Capture repository over this file-backed database (#26), keeping
    /// full-size images in ``rawCaptureFolderName`` next to it. Throws
    /// `CocoaError(.fileNoSuchFile)` for an in-memory database, which has no
    /// folder (tests use the internal `captureRepository(rawDirectory:)`).
    public func captureRepository() throws -> any CaptureRepository {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        return try captureRepository(rawDirectory: directory.appending(path: Self.rawCaptureFolderName))
    }

    /// Capture repository keeping full-size images in `rawDirectory`, which
    /// is created if needed, made owner-only (0700) and excluded from
    /// backups. Internal: for tests (in-memory databases, temporary
    /// folders). It refuses the database's own folder and any folder that
    /// contains it (`CocoaError(.fileWriteNoPermission)`).
    func captureRepository(rawDirectory: URL) throws -> any CaptureRepository {
        if let directory {
            let database = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let raw = rawDirectory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if database.starts(with: raw) { throw CocoaError(.fileWriteNoPermission) }
        }
        let folder = RawCaptureFolder(directory: rawDirectory)
        try folder.prepare()
        return GRDBCaptureRepository(writer: writer, folder: folder)
    }

    private static func configuration() -> Configuration {
        var config = Configuration()
        config.label = AppIdentity.displayName
        // Keep statement arguments (window titles, URLs) out of GRDB error
        // messages and trace descriptions, which may end up in logs. This is
        // GRDB's default; it is set explicitly so it is never turned on.
        config.publicStatementArguments = false
        config.prepareDatabase { database in
            // Overwrite deleted content (retention, user deletes) with zeros.
            try database.execute(sql: "PRAGMA secure_delete = ON")
            // Keep SQLite's temporary files (statement journals, sorts) in
            // memory, never in `$TMPDIR`, outside the data folder (#43).
            try database.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        return config
    }
}
