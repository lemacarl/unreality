import Foundation

/// The daily rollup (#179): after an hourly pass, the runner rolls up the
/// previous local days with a ``DailySummarizer`` on the same client, one
/// call at a time, and stores each outcome in the
/// ``DailySummaryRepository``.
extension HourlySummaryRunner {
    /// Local days each run looks at: the previous day and, to catch up after
    /// the Mac was off or asleep across midnight, the day before it.
    public static let dayLookback = 2

    /// The `count` local days before the one containing `now`, oldest first.
    static func previousDays(before now: Date, in zone: TimeZone, count: Int = dayLookback) -> [DateInterval] {
        var days: [DateInterval] = []
        var day = DailySummaryInput.day(containing: now, timeZone: zone)
        for _ in 0..<count {
            day = DailySummaryInput.day(containing: day.start.addingTimeInterval(-1), timeZone: zone)
            days.insert(day, at: 0)
        }
        return days
    }

    /// Whether a stored day covers more than half of `day`. After a time
    /// zone change a stored day overlaps two of the new zone's days; it
    /// stands for the one it covers most, so the other is still rolled up
    /// (hours of it the stored day had can be sent again; a shift of exactly
    /// 12 hours rolls up both).
    static func coversMost(_ stored: DateInterval, _ day: DateInterval) -> Bool {
        guard stored.start != day.start else { return true }
        let shared = min(stored.end, day.end).timeIntervalSince(max(stored.start, day.start))
        return shared > day.duration / 2
    }

    /// Rolls up each of the previous ``dayLookback`` local days that no
    /// final day record covers for the most part (``coversMost(_:_:)``),
    /// oldest first. Called only after an hourly pass that went through
    /// every hour. A day is sent once every
    /// hour of it the hourly run may still try is final
    /// (``DailySummaryInput/isReady``); until then nothing is stored for it.
    ///
    /// Days that started before the content window
    /// (``AppSettings/contentRetentionDays``) are skipped: retention deletes
    /// their record (and most of their hours), so rolling them up would
    /// send for a summary deleted at once, and again on every run.
    /// Returns the status that ends the run.
    func rollUpDays(in zone: TimeZone) async throws -> HourlySummaryRunStatus {
        let now = clock.now()
        let window = TimeInterval(settings.value(for: AppSettings.contentRetentionDays)) * 86_400
        let days = Self.previousDays(before: now, in: zone).filter { $0.start >= now.addingTimeInterval(-window) }
        guard let oldest = days.first, let newest = days.last, !Task.isCancelled else { return .idle }
        // From a day earlier, so rows stored under another time zone's days
        // that overlap the oldest day count.
        let stored = try dailySummaries.records(in: DateInterval(
            start: oldest.start.addingTimeInterval(-86_400), end: newest.end
        ))
        let summarizer = DailySummarizer(client: client, summaries: summaries, timeZone: zone)
        for day in days {
            let overlapping = stored.filter { Self.coversMost($0.day, day) }
            if overlapping.contains(where: \.isFinal) { continue }
            guard !Task.isCancelled else { return .idle }
            guard settings.value(for: AppSettings.aiSummariesEnabled) else { return .off }
            let tries = overlapping.map { record -> Int in
                if case let .pending(count) = record.state { return count }
                return 0
            }.max() ?? 0
            if let status = try await rollUp(day, after: tries, with: summarizer) { return status }
        }
        return .idle
    }

    /// Rolls up and stores one day. Returns the status that ends the run,
    /// or `nil` to go on with the next day.
    private func rollUp(
        _ day: DateInterval, after tries: Int, with summarizer: DailySummarizer
    ) async throws -> HourlySummaryRunStatus? {
        guard tries < Self.maxAttempts else {
            try dailySummaries.save(DailySummaryRecord(day: day, state: .noSummary(.gaveUp)))
            return nil
        }
        let pauses = lock.withLock { pauseGeneration }
        // Not in `inFlight`: the request holds stored summaries only (sent
        // as stored), so a rules change does not rebuild it; stop() cancels
        // the run's task, and with it this call.
        let outcome = try await summarizer.summarize(day: day, now: clock.now())
        // Stopped (also for delete-all): store nothing, not even a reply that arrived.
        guard !Task.isCancelled else { return .idle }
        // Switched off during the call: nothing more is stored.
        guard settings.value(for: AppSettings.aiSummariesEnabled) else { return .off }
        let state: DailySummaryRecord.State
        switch outcome {
        case .notReady: return nil
        case let .summarized(summary): state = .summarized(summary)
        case .noActivity: state = .noActivity
        case let .noSummary(gap): state = .noSummary(HourlySummaryGapReason(gap))
        case let .deferred(error):
            if let status = endingStatus(for: error, pauses: pauses) { return status }
            // The request may have reached the API (and been billed).
            let count = tries + 1
            let gaveUp = count >= Self.maxAttempts
            try dailySummaries.save(DailySummaryRecord(
                day: day, state: gaveUp ? .noSummary(.gaveUp) : .pending(attempts: count)
            ))
            return gaveUp ? .idle : .retrying(error)
        }
        try dailySummaries.save(DailySummaryRecord(day: day, state: state))
        return nil
    }
}
