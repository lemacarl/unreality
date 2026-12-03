import Foundation

/// A finished summary of one local day. `description` and `dump` never show
/// the text.
public struct DailySummary: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// The local day, midnight to midnight.
    public let day: DateInterval
    public let text: String
    /// The model id the API reported.
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int

    public init(day: DateInterval, text: String, model: String, inputTokens: Int, outputTokens: Int) {
        self.day = day
        self.text = text
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public var description: String {
        "DailySummary(\(day.start), \(text.count) characters, \(model), in: \(inputTokens), out: \(outputTokens))"
    }
    public var customMirror: Mirror { Mirror(self, children: ["model": model], displayStyle: .struct) }
}

/// What rolling up one day came to.
public enum DailySummaryOutcome: Sendable, Equatable {
    case summarized(DailySummary)
    /// The day has no hourly summary to roll up; nothing was sent.
    case noActivity
    /// The day has not ended, the hourly run after it is not due yet, or
    /// the hourly run may still summarise some hour of it
    /// (``DailySummaryInput/isReady``); nothing was sent. Try again later.
    case notReady
    /// Final for the day's current hourly summaries (see ``HourlySummaryGap``).
    case noSummary(HourlySummaryGap)
    /// Not summarised now, but worth trying in a later run (as for
    /// ``HourlySummaryOutcome/deferred(_:)``).
    case deferred(AIClientError)
}

/// Rolls one local day's hourly summaries into a day summary with an
/// ``AIClient`` (#36): reads the hourly records of the day
/// (``DailySummaryInput``), sends one request (``DailySummaryPrompt``) and
/// turns the reply or error into a ``DailySummaryOutcome``.
///
/// It does not store anything or schedule itself, and keeps no state. It
/// reports ``DailySummaryOutcome/notReady`` until the hourly run after the
/// day's end is due and has handled every hour of the day it still may.
/// Callers must not run two calls at once for the same client. Repository
/// reads are synchronous: call it off the main actor.
public struct DailySummarizer: Sendable {
    private let client: any AIClient
    private let summaries: any HourlySummaryRepository
    private let timeZone: TimeZone

    public init(client: any AIClient, summaries: any HourlySummaryRepository, timeZone: TimeZone) {
        self.client = client
        self.summaries = summaries
        self.timeZone = timeZone
    }

    /// The local day containing `date`, in this summarizer's time zone.
    public func day(containing date: Date) -> DateInterval {
        DailySummaryInput.day(containing: date, timeZone: timeZone)
    }

    /// Reads `day`'s hourly records and rolls them up as of `now`. `day`
    /// must come from ``day(containing:)``; take `now` from the app's clock
    /// at the call. Throws
    /// only storage errors.
    public func summarize(day: DateInterval, now: Date) async throws -> DailySummaryOutcome {
        let records = try summaries.records(in: DailySummaryInput.recordRange(for: day))
        return await summarize(DailySummaryInput(day: day, timeZone: timeZone, records: records, now: now))
    }

    /// Rolls up an already built input (in its own time zone).
    public func summarize(_ input: DailySummaryInput) async -> DailySummaryOutcome {
        guard input.isReady else { return .notReady }
        guard let request = DailySummaryPrompt.request(for: input) else { return .noActivity }
        guard !Task.isCancelled else { return .deferred(.cancelled) }
        do {
            let response = try await client.complete(request)
            // A reply that arrives after cancellation (stop, a rules change)
            // is never handed back as a summary to store.
            guard !Task.isCancelled else { return .deferred(.cancelled) }
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response.stopReason == .endTurn, !text.isEmpty else { return .noSummary(.incomplete) }
            // At most an hour per summarised hour; idle time is not sent for the day.
            let limit = SummaryGrounding.DurationLimit(activeMinutes: input.hours.count * 60, idleMinutes: nil)
            if let problem = SummaryGrounding.problem(
                in: text, sent: SummaryGrounding.sentText(of: request), limit: limit
            ) {
                return .noSummary(.ungrounded(problem))
            }
            return .summarized(DailySummary(
                day: input.day, text: text, model: response.model,
                inputTokens: response.inputTokens, outputTokens: response.outputTokens
            ))
        } catch {
            switch HourlySummarizer.outcome(for: error) {
            case let .noSummary(gap): return .noSummary(gap)
            default: return .deferred(error)
            }
        }
    }
}
