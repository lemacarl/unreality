import Foundation

/// What the hourly summary run is doing, for the UI and logs. Holds error
/// cases only, never summary text or activity.
public enum HourlySummaryRunStatus: Sendable, Equatable {
    /// AI summaries are turned off: nothing is read or sent.
    case off
    /// The run ended with nothing left to try in it; waiting for the next hour.
    case idle
    /// A run is under way.
    case summarizing
    /// No Claude API key is stored, or the Keychain could not be read.
    case missingAPIKey
    /// The API account needs attention (key rejected, billing, permission,
    /// model not found, spend limit). Nothing is sent until
    /// ``HourlySummaryRunner/resume()`` (key saved) or ``HourlySummaryRunner/start()``
    /// (summaries switched on).
    case paused(AIClientError)
    /// The hour or day was deferred (counted); it is tried again in the next run.
    case retrying(AIClientError)
    /// Reading or writing the database failed; the next run tries again.
    case storageFailed
}

/// Summarises each completed hour once (#151): after every hour it stores
/// activity open across the boundary, then summarises the completed hours
/// of the last ``lookback`` that have no final record yet, newest first,
/// one call at a time, and stores each outcome in the
/// ``HourlySummaryRepository``.
///
/// - Summaries off (``AppSettings/aiSummariesEnabled``, read at the start
///   of every run, before every hour and before storing a reply): nothing
///   is read, sent or stored. The app also calls ``stop()`` when summaries
///   are switched off, so a call in flight is cancelled.
/// - Each hour is tried at most once per run (rebuilt at most
///   ``maxRebuilds`` times when the privacy rules change during its call,
///   then deferred and counted), and a deferral ends the run, so a deferred
///   hour is retried no sooner than the next run. Deferrals that may have
///   reached the API (a `.cancelled` call too, unless the run was stopped)
///   count against ``maxAttempts``, after which the hour is stored as
///   "no summary" (``HourlySummaryGapReason/gaveUp``).
/// - An hour counts as done when any final record overlaps it, so a time
///   zone change does not resend it.
/// - Account errors pause the runner until ``resume()`` (see
///   ``HourlySummaryRunStatus/paused(_:)``).
/// - The privacy rules are read just before each call; ``rulesChanged()``
///   cancels a call in flight and the hour is rebuilt with the new rules.
///   So the bound per hour is 3 counted attempts, each up to 3 requests
///   (rebuilds; the cap counts cancellations, not requests sent) of up to
///   3 HTTP requests (client retries), unless the user stops, switches off
///   or resumes, which end a call without counting it.
/// - The time zone is read at the start of every run; hours are local hours.
/// - A run that went through every hour without ending early then rolls up
///   the previous local days (#179, ``rollUpDays(in:)``) that are ready
///   (``DailySummaryInput/isReady``) into the ``DailySummaryRepository``,
///   with the same switch, stop, pause and attempt rules.
///
/// Runs never overlap, and after ``stop()`` none starts until ``start()``.
/// Repository calls block, so runs happen on the cooperative pool, never
/// the main actor.
public final class HourlySummaryRunner: @unchecked Sendable {
    /// How far back a run looks for hours to summarise.
    public static let lookback: TimeInterval = 24 * 3600
    /// Deferrals of one hour before it is given up.
    public static let maxAttempts = 3
    /// Rebuilds of one hour's request after rule changes during one call;
    /// one more change cancels the call and counts it as a deferral.
    public static let maxRebuilds = 2
    /// How long after an hour ends its run starts.
    public static let delayAfterHour: Duration = .seconds(30)

    let client: any AIClient
    let activity: any ActivityRepository
    let captures: any CaptureRepository
    let summaries: any HourlySummaryRepository
    let dailySummaries: any DailySummaryRepository
    let settings: any SettingsStore
    let clock: any WallClock
    let scheduler: any Scheduler
    let timeZone: @Sendable () -> TimeZone
    let rules: @Sendable () async -> PrivacyRules
    let flushActivity: @Sendable (Date) async -> Void
    let onStatus: @Sendable (HourlySummaryRunStatus) -> Void

    // All mutable state is guarded by `lock`.
    let lock = NSLock()
    var work: ScheduledWork?
    var tickToken: SummaryTickToken?
    var running: Task<Void, Never>?
    var rerunRequested = false
    var inFlight: Task<HourlySummaryOutcome, any Error>?
    var rulesGeneration = 0
    var pausedError: AIClientError?
    /// Bumped by ``resume()``: an account error from a call that started
    /// before it does not pause again.
    var pauseGeneration = 0
    /// Set by ``stop()``, cleared by ``start()``: while set nothing runs.
    var stopped = false

    /// - Parameters:
    ///   - timeZone: read at the start of every run (the user may travel).
    ///   - rules: the live rules of the app's single `PrivacyFilter`, read
    ///     just before each call; never a stored copy.
    ///   - flushActivity: stores activity still open at the given hour
    ///     boundary (`ActivityPipeline.flush(through:)`) and returns once
    ///     it is written.
    ///   - onStatus: called on any thread whenever the status may change.
    public init(
        client: any AIClient, activity: any ActivityRepository, captures: any CaptureRepository,
        summaries: any HourlySummaryRepository, dailySummaries: any DailySummaryRepository,
        settings: any SettingsStore, clock: any WallClock,
        scheduler: any Scheduler, timeZone: @escaping @Sendable () -> TimeZone = { .current },
        rules: @escaping @Sendable () async -> PrivacyRules,
        flushActivity: @escaping @Sendable (Date) async -> Void,
        onStatus: @escaping @Sendable (HourlySummaryRunStatus) -> Void = { _ in }
    ) {
        self.client = client
        self.activity = activity
        self.captures = captures
        self.summaries = summaries
        self.dailySummaries = dailySummaries
        self.settings = settings
        self.clock = clock
        self.scheduler = scheduler
        self.timeZone = timeZone
        self.rules = rules
        self.flushActivity = flushActivity
        self.onStatus = onStatus
    }

    deinit { work?.cancel() }

    /// The completed local hours of the lookback before `now`, newest first.
    static func completedHours(before now: Date, in zone: TimeZone) -> [DateInterval] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard var hour = calendar.dateInterval(of: .hour, for: now) else { return [] }
        let earliest = now.addingTimeInterval(-lookback)
        var hours: [DateInterval] = []
        while let previous = calendar.dateInterval(of: .hour, for: hour.start.addingTimeInterval(-1)),
              previous.start >= earliest {
            hours.append(previous)
            hour = previous
        }
        return hours
    }

    /// One run: flush, then every completed hour without a final record.
    /// Internal: the app goes through ``trigger()``, which keeps runs from
    /// overlapping.
    func runOnce() async {
        // Stopped before it began: no flush, read or call.
        guard !Task.isCancelled else { return }
        guard settings.value(for: AppSettings.aiSummariesEnabled) else {
            lock.withLock { pausedError = nil }
            return onStatus(.off)
        }
        if let paused = lock.withLock({ pausedError }) { return onStatus(.paused(paused)) }
        onStatus(.summarizing)
        let now = clock.now()
        let zone = timeZone()
        let hours = Self.completedHours(before: now, in: zone)
        guard let newest = hours.first, let oldest = hours.last, !Task.isCancelled else {
            return onStatus(.idle)
        }
        await flushActivity(newest.end)
        let summarizer = HourlySummarizer(client: client, activity: activity, captures: captures, timeZone: zone)
        do {
            // From an hour earlier, so rows stored under another time zone's
            // hours (offsets of :30 or :45) that overlap the oldest hour count.
            let stored = try summaries.records(in: DateInterval(
                start: oldest.start.addingTimeInterval(-3600), end: newest.end
            ))
            // Days only after a pass that went through every hour: not
            // after one that ended early (a deferral, a give-up, a stale
            // account error, a stop), so a run sends one request on a
            // counted failure.
            if let status = try await summarizeHours(hours, stored: stored, with: summarizer) {
                return onStatus(status)
            }
            onStatus(try await rollUpDays(in: zone))
        } catch {
            onStatus(.storageFailed)
        }
    }

    /// Summarises each of `hours` that no final record in `stored`
    /// overlaps. Returns the status that ends the run early, or `nil` once
    /// every hour was gone through.
    private func summarizeHours(
        _ hours: [DateInterval], stored: [HourlySummaryRecord], with summarizer: HourlySummarizer
    ) async throws -> HourlySummaryRunStatus? {
        for hour in hours {
            let overlapping = stored.filter { Self.overlaps($0.hour, hour) }
            if overlapping.contains(where: \.isFinal) { continue }
            guard !Task.isCancelled else { return .idle }
            guard settings.value(for: AppSettings.aiSummariesEnabled) else { return .off }
            let tries = overlapping.map { record -> Int in
                if case let .pending(count) = record.state { return count }
                return 0
            }.max() ?? 0
            if let status = try await summarize(hour, after: tries, with: summarizer) { return status }
        }
        return nil
    }

    /// Whether a stored record covers part of `hour`. Matching by overlap,
    /// not only by start, keeps a time zone change from resending hours
    /// that are already final or resetting their attempt count.
    static func overlaps(_ stored: DateInterval, _ hour: DateInterval) -> Bool {
        stored.start == hour.start || (stored.start < hour.end && stored.end > hour.start)
    }

    /// Summarises and stores one hour. Returns the status that ends the
    /// run, or `nil` to go on with the next hour.
    private func summarize(
        _ hour: DateInterval, after tries: Int, with summarizer: HourlySummarizer
    ) async throws -> HourlySummaryRunStatus? {
        guard tries < Self.maxAttempts else {
            try summaries.save(HourlySummaryRecord(hour: hour, state: .noSummary(.gaveUp)))
            return nil
        }
        let pauses = lock.withLock { pauseGeneration }
        let outcome = try await outcome(of: hour, with: summarizer)
        // Stopped (also for delete-all): store nothing, not even a reply that arrived.
        guard !Task.isCancelled else { return .idle }
        // Switched off during the call: nothing more is stored.
        guard settings.value(for: AppSettings.aiSummariesEnabled) else { return .off }
        let state: HourlySummaryRecord.State
        switch outcome {
        case let .summarized(summary): state = .summarized(summary)
        case .noActivity: state = .noActivity
        case let .noSummary(gap): state = .noSummary(HourlySummaryGapReason(gap))
        case let .deferred(error):
            return try handleDeferral(of: hour, after: tries, because: error, pauses: pauses)
        }
        try summaries.save(HourlySummaryRecord(hour: hour, state: state))
        return nil
    }

    /// Handles a deferral of `hour`. Returns the status that ends the run.
    private func handleDeferral(
        of hour: DateInterval, after tries: Int, because error: AIClientError, pauses: Int
    ) throws -> HourlySummaryRunStatus {
        if let status = endingStatus(for: error, pauses: pauses) { return status }
        // The request may have reached the API (and been billed).
        let count = tries + 1
        let gaveUp = count >= Self.maxAttempts
        try summaries.save(HourlySummaryRecord(
            hour: hour, state: gaveUp ? .noSummary(.gaveUp) : .pending(attempts: count)
        ))
        // Any counted deferral ends the run, so a failure that hits
        // every hour sends one request per run, not one per hour.
        return gaveUp ? .idle : .retrying(error)
    }

    /// The status that ends the run for a deferral that is not counted
    /// (switched off, no key, account error: pauses unless ``resume()``
    /// came after `pauses` was read), or `nil` for one to count.
    func endingStatus(for error: AIClientError, pauses: Int) -> HourlySummaryRunStatus? {
        switch error {
        case .disabled: return .off
        case .missingAPIKey, .secretStore: return .missingAPIKey
        case .invalidAPIKey, .billing, .permissionDenied, .notFound, .spendLimitReached:
            // A call that started before resume() (the old key) does not pause again.
            let current = lock.withLock {
                guard pauseGeneration == pauses else { return false }
                pausedError = error
                return true
            }
            return current ? .paused(error) : .idle
        default:
            return nil
        }
    }

    /// Calls the summarizer with the rules read now; when the rules change
    /// during the call (``rulesChanged()`` cancels it), builds and sends the
    /// hour again with the new rules, at most ``maxRebuilds`` times; after
    /// that the hour is deferred (counted) until the next run. Throws
    /// storage errors only.
    private func outcome(of hour: DateInterval, with summarizer: HourlySummarizer) async throws
        -> HourlySummaryOutcome {
        var rebuilds = 0
        while true {
            let generation = lock.withLock { rulesGeneration }
            let current = await rules()
            let call = Task { try await summarizer.summarize(hour: hour, rules: current) }
            let changed = lock.withLock {
                inFlight = call
                return rulesGeneration != generation
            }
            if changed { call.cancel() }
            let outcome = try await withTaskCancellationHandler { try await call.value } onCancel: { call.cancel() }
            let rebuild = lock.withLock {
                inFlight = nil
                return rulesGeneration != generation
            }
            guard rebuild, !Task.isCancelled else { return outcome }
            // The cancelled call may have reached the API: bound the resends.
            guard rebuilds < Self.maxRebuilds else { return .deferred(.cancelled) }
            rebuilds += 1
        }
    }
}
