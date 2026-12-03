import Foundation

/// A finished summary of one hour. `description` and `dump` never show the
/// text.
public struct HourlySummary: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let hour: DateInterval
    public let text: String
    /// The model id the API reported.
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int

    public init(hour: DateInterval, text: String, model: String, inputTokens: Int, outputTokens: Int) {
        self.hour = hour
        self.text = text
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public var description: String {
        "HourlySummary(\(hour.start), \(text.count) characters, \(model), in: \(inputTokens), out: \(outputTokens))"
    }
    public var customMirror: Mirror { Mirror(self, children: ["model": model], displayStyle: .struct) }
}

/// Why an hour gets no summary. Final for that hour's text: do not send
/// the same text again.
public enum HourlySummaryGap: Sendable, Equatable {
    /// The model declined the request.
    case refused
    /// The reply was cut off at the token limit, was empty, or stopped for
    /// another reason; a partial reply is never kept as a summary.
    case incomplete
    /// The request is invalid or too large for its text; sending it again
    /// would fail the same way. (A 400 `badRequest` is deferred instead: it
    /// can come from parameters the app controls, such as a model change.)
    case rejected(AIClientError)
    /// Too little was recorded to tell what the hour was spent on
    /// (``HourlySummarizer/minimumActiveSeconds``); nothing was sent (#38).
    case insufficientData
    /// The reply named or claimed more than was sent (``SummaryGrounding``),
    /// so it is not kept (#38).
    case ungrounded(SummaryGrounding.Problem)
}

/// What summarising one hour came to.
public enum HourlySummaryOutcome: Sendable, Equatable {
    case summarized(HourlySummary)
    /// Nothing recorded in the hour passed the privacy rules; nothing was sent.
    case noActivity
    /// Store "no summary" for the hour and do not resend (see ``HourlySummaryGap``).
    case noSummary(HourlySummaryGap)
    /// Not summarised now, but worth trying in a later run: AI summaries
    /// are off or have no key, the account needs attention, or the error is
    /// transient (``AIClientError/isRetryable``) or a cancellation. Try no
    /// sooner than the next run: the client already retried what it could.
    case deferred(AIClientError)
}

/// Summarises one hour of recorded activity with an ``AIClient`` (#35):
/// reads the hour's events and captures, re-applies the privacy rules
/// (``HourlySummaryInput``), sends one request (``HourlySummaryPrompt``) and
/// turns the reply or error into an ``HourlySummaryOutcome``.
///
/// It does not store anything or schedule itself. Callers must not run two
/// summaries at once for the same client (one call can take a long time;
/// see ``AIClient``). Repository reads are synchronous: call it off the
/// main actor.
public struct HourlySummarizer: Sendable {
    /// An hour with less app and web time than this is not sent: a minute
    /// or two cannot say what the work was, and a model asked anyway tends
    /// to fill the gap (#38).
    public static let minimumActiveSeconds: TimeInterval = 120

    private let client: any AIClient
    private let activity: any ActivityRepository
    private let captures: any CaptureRepository
    private let timeZone: TimeZone

    public init(
        client: any AIClient, activity: any ActivityRepository, captures: any CaptureRepository, timeZone: TimeZone
    ) {
        self.client = client
        self.activity = activity
        self.captures = captures
        self.timeZone = timeZone
    }

    /// Reads `hour`'s records and summarises them under `rules`. Pass the
    /// live rules of the app's single ``PrivacyFilter``, read just before
    /// the call, never a stored copy or a default ``PrivacyRules``: they
    /// decide what is sent. Throws only storage errors.
    public func summarize(hour: DateInterval, rules: PrivacyRules) async throws -> HourlySummaryOutcome {
        let input = HourlySummaryInput(
            hour: hour, events: try activity.events(overlapping: hour), captures: try captures.captures(in: hour),
            rules: rules
        )
        return await summarize(input)
    }

    /// Summarises an already built input.
    public func summarize(_ input: HourlySummaryInput) async -> HourlySummaryOutcome {
        guard let request = HourlySummaryPrompt.request(for: input, timeZone: timeZone) else { return .noActivity }
        guard input.activeSeconds >= Self.minimumActiveSeconds else { return .noSummary(.insufficientData) }
        guard !Task.isCancelled else { return .deferred(.cancelled) }
        do {
            let response = try await client.complete(request)
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response.stopReason == .endTurn, !text.isEmpty else { return .noSummary(.incomplete) }
            if let problem = SummaryGrounding.problem(
                in: text, sent: SummaryGrounding.sentText(of: request), recordedMinutes: input.recordedMinutes
            ) {
                return .noSummary(.ungrounded(problem))
            }
            return .summarized(HourlySummary(
                hour: input.hour, text: text, model: response.model,
                inputTokens: response.inputTokens, outputTokens: response.outputTokens
            ))
        } catch {
            return Self.outcome(for: error)
        }
    }

    static func outcome(for error: AIClientError) -> HourlySummaryOutcome {
        switch error {
        case .refused: .noSummary(.refused)
        case .invalidRequest, .requestTooLarge: .noSummary(.rejected(error))
        default: .deferred(error)
        }
    }
}
