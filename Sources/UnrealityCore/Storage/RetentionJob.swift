import Foundation

/// One step of a ``RetentionJob`` run, named in its report.
public enum RetentionStep: String, Sendable, CaseIterable {
    /// Full-size screenshot files older than the raw-capture window.
    case rawCaptures
    /// Thumbnails and OCR text older than the content window.
    case captures
    /// Capture files left untracked by a crash.
    case untrackedFiles
    /// Activity events (window titles, URLs) that ended before the content
    /// window (#130).
    case events
    /// Closed sessions that ended before the content window (#130).
    case sessions
    /// Presence samples older than the content window (#33).
    case presence
    /// Hourly and day summaries of hours or days that started before the
    /// content window (#151, #179).
    case summaries
    /// Truncating the write-ahead log after the deletes.
    case wipe
}

/// What one ``RetentionJob`` run did. Holds counts and errors only, never
/// stored content, so it is safe to log.
public struct RetentionReport: Sendable {
    public var rawCapturesDeleted = 0
    public var capturesDeleted = 0
    public var untrackedFilesDeleted = 0
    public var eventsDeleted = 0
    public var sessionsDeleted = 0
    public var presenceSamplesDeleted = 0
    /// Hourly and day summary rows together.
    public var summariesDeleted = 0
    /// Steps that threw, with their error. The other steps still ran. A
    /// step that threw counts 0 here even if some of its deletes committed.
    public var failures: [(step: RetentionStep, error: any Error)] = []

    /// Whether deleted pages may still be in the write-ahead log: the final
    /// truncation failed. The next run retries it.
    public var wipePending: Bool { failures.contains { $0.step == .wipe } }
}

/// Deletes expired captures (#27): full-size screenshot files after the
/// raw-capture window (``AppSettings/rawCaptureRetentionHours``, default 24
/// hours), and thumbnails with their OCR text, activity events and closed
/// sessions (#130, by their end; an open session never), presence samples
/// (#33) and hourly and day summaries (#151, #179, by the hour's or day's
/// start) after the content
/// window (``AppSettings/contentRetentionDays``, default 30 days). Both
/// windows are read at the start of every run, so a changed setting applies
/// on the next run; a stored value outside the setting's
/// range is clamped, so the raw window is never over 24 hours. Every run
/// also deletes untracked capture files and ends by truncating the
/// write-ahead log, retrying one that failed before.
///
/// ``start()`` runs immediately (the launch check) and then every
/// ``interval``. Runs are serialised and synchronous on the scheduler's
/// thread: give it a background scheduler, never the main actor, since
/// repository calls block. A step that throws is reported and does not stop
/// the others.
public final class RetentionJob: @unchecked Sendable {
    /// How often a run starts after the first. A full-size image is kept
    /// at most the window plus this (and the run's own time), while awake.
    public static let interval: Duration = .seconds(15 * 60)

    private let captures: any CaptureRepository
    private let activity: (any ActivityRepository)?
    private let presence: (any PresenceRepository)?
    private let summaries: (any HourlySummaryRepository)?
    private let settings: any SettingsStore
    private let clock: any WallClock
    private let scheduler: any Scheduler
    private let onReport: @Sendable (RetentionReport) -> Void
    // `runLock` serialises runs; `lock` guards `work`.
    private let runLock = NSLock()
    private let lock = NSLock()
    private var work: ScheduledWork?

    public init(
        captures: any CaptureRepository,
        // Required so wiring decides: without it activity is never purged (#130).
        activity: (any ActivityRepository)?,
        // Required so wiring decides: without it presence is never purged.
        presence: (any PresenceRepository)?,
        // Required too: without it summaries are never purged (#151).
        summaries: (any HourlySummaryRepository)?,
        settings: any SettingsStore,
        clock: any WallClock,
        scheduler: any Scheduler,
        // Wiring must consume reports: repeated `.rawCaptures` failures mean
        // full-size images outlive the window (#108).
        onReport: @escaping @Sendable (RetentionReport) -> Void = { _ in }
    ) {
        self.captures = captures
        self.activity = activity
        self.presence = presence
        self.summaries = summaries
        self.settings = settings
        self.clock = clock
        self.scheduler = scheduler
        self.onReport = onReport
    }

    deinit { stop() }

    /// Schedules a run now and then every ``interval``. Calling it again
    /// while started does nothing.
    public func start() {
        lock.withLock {
            guard work == nil else { return }
            work = scheduler.schedule(after: .zero, repeating: Self.interval) { [weak self] in
                self?.runNow()
            }
        }
    }

    /// Cancels the scheduled runs. A run already under way finishes.
    public func stop() {
        let current = lock.withLock {
            defer { work = nil }
            return work
        }
        current?.cancel()
    }

    /// ``stop()``, then waits until a run holding the run lock has finished
    /// (delete-all, #43). Blocks: call it off the main actor. A run already
    /// dispatched but not yet holding the lock, or a later ``runNow()``,
    /// can still run afterwards; runs only delete and share the database's
    /// single writer, so that cannot store anything.
    public func stopAndWait() {
        stop()
        runLock.withLock {}
    }

    /// Runs every step once, now, on the caller's thread (never the main
    /// actor). Waits for a run already under way, then runs again.
    @discardableResult
    public func runNow() -> RetentionReport {
        let report = runLock.withLock {
            let now = clock.now()
            let rawHours = settings.value(for: AppSettings.rawCaptureRetentionHours)
            let contentDays = settings.value(for: AppSettings.contentRetentionDays)
            let rawCutoff = now.addingTimeInterval(-TimeInterval(rawHours) * 3600)
            let contentCutoff = now.addingTimeInterval(-TimeInterval(contentDays) * 86_400)

            var failures: [(step: RetentionStep, error: any Error)] = []
            func attempt<Value>(_ step: RetentionStep, _ body: () throws -> Value) -> Value? {
                do { return try body() } catch {
                    failures.append((step, error))
                    return nil
                }
            }
            var report = RetentionReport()
            report.rawCapturesDeleted = attempt(.rawCaptures) {
                try captures.deleteRawCaptures(capturedBefore: rawCutoff)
            } ?? 0
            report.capturesDeleted = attempt(.captures) {
                try captures.deleteCaptures(capturedBefore: contentCutoff)
            } ?? 0
            report.untrackedFilesDeleted = attempt(.untrackedFiles) { try captures.removeUntrackedRawFiles() } ?? 0
            if let activity {
                // Events first: a session's events end by its end.
                report.eventsDeleted = attempt(.events) { try activity.deleteEvents(endedBefore: contentCutoff) } ?? 0
                report.sessionsDeleted = attempt(.sessions) {
                    try activity.deleteSessions(endedBefore: contentCutoff)
                } ?? 0
            }
            if let presence {
                report.presenceSamplesDeleted = attempt(.presence) {
                    try presence.deleteSamples(sampledBefore: contentCutoff)
                } ?? 0
            }
            if let summaries {
                report.summariesDeleted = attempt(.summaries) {
                    try summaries.deleteRecords(hourStartedBefore: contentCutoff)
                } ?? 0
            }
            _ = attempt(.wipe) { try captures.finishPendingWipe() }
            report.failures = failures
            return report
        }
        // Outside the lock, so a callback may call back into the job.
        onReport(report)
        return report
    }
}
