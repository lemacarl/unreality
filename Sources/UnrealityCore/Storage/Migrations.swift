import GRDB

/// Schema migrations, applied in order by `DatabaseManager`.
///
/// Never edit or reorder a migration that has shipped: add a new one. The
/// schema is documented in docs/ARCHITECTURE.md, "Storage". Delete-all
/// (#43) empties every new table unless it is listed in
/// `DatabaseManager.tablesKeptByDeleteAll`.
enum Migrations {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_events_sessions", migrate: createEventsAndSessions)
        migrator.registerMigration("v2_captures", migrate: createCaptures)
        migrator.registerMigration("v3_presence", migrate: createPresence)
        return migrator
    }

    private static func createEventsAndSessions(_ database: Database) throws {
        try database.create(table: "sessions") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("started_at", .datetime).notNull().indexed()
            table.column("ended_at", .datetime)
            table.check(sql: "ended_at IS NULL OR ended_at >= started_at")
        }
        // `kind` is validated by the Swift enum rather than a CHECK, so new
        // kinds do not need a table rebuild.
        try database.create(table: "events") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("kind", .text).notNull()
            table.column("app_bundle_id", .text)
            table.column("window_title", .text)
            table.column("url", .text)
            table.column("started_at", .datetime).notNull().indexed()
            table.column("ended_at", .datetime).notNull().indexed()
            table.column("source", .text).notNull()
            table.column("session_id", .integer)
                .references("sessions", onDelete: .setNull)
                .indexed()
            table.check(sql: "ended_at >= started_at")
        }
    }

    /// Screenshots kept (#26): `raw_captures` tracks each full-size image
    /// file in the raw-capture folder so retention (#27) can delete it;
    /// `captures` holds the thumbnail and OCR text. No full-text index yet.
    private static func createCaptures(_ database: Database) throws {
        try database.create(table: "raw_captures") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("captured_at", .datetime).notNull().indexed()
            table.column("file_name", .text).notNull().unique()
        }
        try database.create(table: "captures") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("captured_at", .datetime).notNull().indexed()
            table.column("app_bundle_id", .text).notNull()
            table.column("ocr_text", .text).notNull()
            table.column("thumbnail", .blob).notNull()
            table.column("thumbnail_format", .text).notNull()
            table.column("thumbnail_width", .integer).notNull()
            table.column("thumbnail_height", .integer).notNull()
            table.column("raw_capture_id", .integer)
                .references("raw_captures", onDelete: .setNull)
                .indexed()
        }
    }

    /// Presence checks (#33): the time and the yes/no flag only. Failed
    /// checks are not stored.
    private static func createPresence(_ database: Database) throws {
        try database.create(table: "presence_samples") { table in
            table.autoIncrementedPrimaryKey("id")
            table.column("sampled_at", .datetime).notNull().indexed()
            table.column("is_present", .boolean).notNull()
        }
    }
}
