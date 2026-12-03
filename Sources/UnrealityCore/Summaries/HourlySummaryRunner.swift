import Foundation

/// What the hourly summary run is doing, for the UI and logs. Holds error
/// cases only, never summary text or activity.
public enum HourlySummaryRunStatus: Sendable, Equatable {
    /// AI summaries are turned off: nothing is read or sent.
    case off
    /// Up to date; waiting for the next hour.
    case idle
    /// A run is under way.
    case summarizing
    /// No Claude API key is stored, or the Keychain could not be read.
    case missingAPIKey
    /// The API account needs attention (key rejected, billing, permission,
    /// model not found, spend limit). Nothing is sent until the user turns
    /// summaries off and on again.
    case paused(AIClientError)
    /// A transient failure; the hour is tried again in the next run.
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
///   of every run and before every hour): nothing is read or sent.
/// - Each hour is tried at most once per run (twice when the privacy rules
///   change during its call), so a deferred hour is retried no sooner than
///   the next run. Deferrals that may have reached the API count against
///   ``maxAttempts``, after which the hour is stored as "no summary"
///   (``HourlySummaryGapReason/gaveUp``); a transient error also ends the run.
/// - Account errors pause the runner (see ``HourlySummaryRunStatus/paused(_:)``).
/// - The privacy rules are read just before each call.
/// - The time zone is read at the start of every run; hours are local hours.
///
/// Scheduling, keeping runs from overlapping and cancelling a call when the
/// rules change follow in the next step of #151; until then callers must
/// not start a run while one is under way. Repository calls block: never
/// run it on the main actor.
public final class HourlySummaryRunner: @unchecked Sendable {
    /// How far back a run looks for hours to summarise.
    public static let lookback: TimeInterval = 24 * 3600
    /// Deferrals of one hour before it is given up.
    public static let maxAttempts = 3

    let client: any AIClient
    let activity: any ActivityRepository
    let captures: any CaptureRepository
    let summaries: any HourlySummaryRepository
    let settings: any SettingsStore
    let clock: any WallClock
    let timeZone: @Sendable () -> TimeZone
    let rules: @Sendable () async -> PrivacyRules
    let flushActivity: @Sendable (Date) async -> Void
    let onStatus: @Sendable (HourlySummaryRunStatus) -> Void

    // All mutable state is guarded by `lock`.
    let lock = NSLock()
    var pausedError: AIClientError?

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
        summaries: any HourlySummaryRepository, settings: any SettingsStore, clock: any WallClock,
        timeZone: @escaping @Sendable () -> TimeZone = { .current },
        rules: @escaping @Sendable () async -> PrivacyRules,
        flushActivity: @escaping @Sendable (Date) async -> Void,
        onStatus: @escaping @Sendable (HourlySummaryRunStatus) -> Void = { _ in }
    ) {
        self.client = client
        self.activity = activity
        self.captures = captures
        self.summaries = summaries
        self.settings = settings
        self.clock = clock
        self.timeZone = timeZone
        self.rules = rules
        self.flushActivity = flushActivity
        self.onStatus = onStatus
    }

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
    public func runOnce() async {
        guard settings.value(for: AppSettings.aiSummariesEnabled) else {
            lock.withLock { pausedError = nil }
            return onStatus(.off)
        }
        if let paused = lock.withLock({ pausedError }) { return onStatus(.paused(paused)) }
        onStatus(.summarizing)
        let now = clock.now()
        let zone = timeZone()
        let hours = Self.completedHours(before: now, in: zone)
        guard let newest = hours.first, let oldest = hours.last else { return onStatus(.idle) }
        await flushActivity(newest.end)
        let summarizer = HourlySummarizer(client: client, activity: activity, captures: captures, timeZone: zone)
        do {
            let stored = try summaries.records(in: DateInterval(start: oldest.start, end: newest.end))
            let records = Dictionary(stored.map { ($0.hour.start, $0) }, uniquingKeysWith: { _, last in last })
            for hour in hours {
                let record = records[hour.start]
                if record?.isFinal == true { continue }
                guard !Task.isCancelled else { return }
                guard settings.value(for: AppSettings.aiSummariesEnabled) else { return onStatus(.off) }
                var tries = 0
                if case let .pending(count)? = record?.state { tries = count }
                if let status = try await summarize(hour, after: tries, with: summarizer) {
                    return onStatus(status)
                }
            }
            onStatus(.idle)
        } catch {
            onStatus(.storageFailed)
        }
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
        let outcome = try await outcome(of: hour, with: summarizer)
        let state: HourlySummaryRecord.State
        switch outcome {
        case let .summarized(summary): state = .summarized(summary)
        case .noActivity: state = .noActivity
        case let .noSummary(gap): state = .noSummary(HourlySummaryGapReason(gap))
        case let .deferred(error):
            switch error {
            case .disabled: return .off
            case .missingAPIKey, .secretStore: return .missingAPIKey
            case .cancelled: return Task.isCancelled ? .idle : .retrying(error)
            case .invalidAPIKey, .billing, .permissionDenied, .notFound, .spendLimitReached:
                lock.withLock { pausedError = error }
                return .paused(error)
            default:
                // The request may have reached the API (and been billed).
                let count = tries + 1
                let gaveUp = count >= Self.maxAttempts
                try summaries.save(HourlySummaryRecord(
                    hour: hour, state: gaveUp ? .noSummary(.gaveUp) : .pending(attempts: count)
                ))
                return error.isRetryable ? .retrying(error) : nil
            }
        }
        try summaries.save(HourlySummaryRecord(hour: hour, state: state))
        return nil
    }

    /// Calls the summarizer with the rules read now. Throws storage errors only.
    private func outcome(of hour: DateInterval, with summarizer: HourlySummarizer) async throws
        -> HourlySummaryOutcome {
        try await summarizer.summarize(hour: hour, rules: await rules())
    }
}
