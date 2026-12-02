import Foundation

/// Who wrote one turn of an ``AIRequest``.
public enum AIRole: String, Sendable, Equatable {
    case user
    case assistant
}

/// One text turn of a conversation with the model.
///
/// Text only, by construction: there is no image, document or binary field,
/// so screenshots and camera frames cannot be sent as images (docs/PRIVACY.md,
/// "What leaves the device"). Keeping encoded data or oversized text out of
/// the string itself is the summariser's job (#35, #38). The text can hold activity data, so `description`
/// and `dump` redact it; never log it.
public struct AIMessage: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    public let role: AIRole
    public let text: String

    public init(role: AIRole, text: String) {
        self.role = role
        self.text = text
    }

    public var description: String { "AIMessage(\(role.rawValue), \(text.count) characters)" }
    public var customMirror: Mirror { Mirror(self, children: ["role": role], displayStyle: .struct) }
}

/// How much the model may think before answering (the API's
/// `output_config.effort`). Thinking tokens count against `maxTokens`.
public enum AIEffort: String, Sendable, Equatable {
    case low
    case medium
    case high
}

/// A request for one model reply. Text only (see ``AIMessage``); building
/// the prompt is the summariser's job (#35), not the client's.
public struct AIRequest: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// Largest reply a request may ask for. Requests are not streamed, so
    /// larger replies risk HTTP timeouts; summaries are far shorter.
    public static let maxTokensLimit = 16_000

    /// Instructions for the model (the API's top-level `system` prompt).
    public let system: String?
    /// The conversation; must start and end with a user turn (the current
    /// models reject a final assistant turn).
    public let messages: [AIMessage]
    /// Upper bound on the reply's length, thinking included, in tokens
    /// (1...``maxTokensLimit``).
    public let maxTokens: Int
    /// Thinking effort; `nil` leaves the model's default.
    public let effort: AIEffort?

    public init(system: String? = nil, messages: [AIMessage], maxTokens: Int, effort: AIEffort? = nil) {
        self.system = system
        self.messages = messages
        self.maxTokens = maxTokens
        self.effort = effort
    }

    /// Whether the request can be sent: first and last message from the
    /// user, no blank text and `maxTokens` within its limit.
    public var isValid: Bool {
        messages.first?.role == .user
            && messages.last?.role == .user
            && messages.allSatisfy { !Self.isBlank($0.text) }
            && system.map(Self.isBlank) != true
            && (1...Self.maxTokensLimit).contains(maxTokens)
    }

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }

    public var description: String { "AIRequest(\(messages.count) messages, maxTokens: \(maxTokens))" }
    public var customMirror: Mirror {
        Mirror(self, children: ["messages": messages.count, "maxTokens": maxTokens], displayStyle: .struct)
    }
}

/// Why the model stopped writing.
public enum AIStopReason: String, Sendable, Equatable {
    /// The reply is complete.
    case endTurn
    /// The reply was cut off at the request's `maxTokens`.
    case maxTokens
    /// A stop sequence ended the reply.
    case stopSequence
    /// Any other reason the API reports.
    case other
}

/// The model's reply. Its text may restate activity data, so `description`
/// and `dump` redact it.
public struct AIResponse: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// The reply's text blocks, joined.
    public let text: String
    public let stopReason: AIStopReason
    /// The model id the API reports for the reply.
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int

    public init(text: String, stopReason: AIStopReason, model: String, inputTokens: Int, outputTokens: Int) {
        self.text = text
        self.stopReason = stopReason
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }

    public var description: String {
        "AIResponse(\(text.count) characters, \(stopReason.rawValue), \(model), "
            + "in: \(inputTokens), out: \(outputTokens))"
    }
    public var customMirror: Mirror {
        Mirror(self, children: ["stopReason": stopReason, "model": model], displayStyle: .struct)
    }
}

/// Why a request failed. Cases carry only HTTP status codes, `URLError`
/// codes, Keychain errors (key name and status), API error type names
/// and retry delays: never the API key, the prompt, the reply or the API's
/// error message (which can quote input). Safe to log.
public enum AIClientError: Error, Sendable, Equatable, CustomStringConvertible {
    /// AI summaries are switched off (``AppSettings/aiSummariesEnabled``).
    /// Nothing was read from the Keychain or sent.
    case disabled
    /// No API key is stored. Nothing was sent.
    case missingAPIKey
    /// Reading the key failed (for example the keychain is locked).
    case secretStore(SecretStoreError)
    /// The request is not ``AIRequest/isValid``. Nothing was sent.
    case invalidRequest
    /// The API rejected the request (HTTP 400), with the API's error type.
    case badRequest(errorType: String?)
    /// The key was rejected (HTTP 401).
    case invalidAPIKey
    /// The account cannot pay for the request (HTTP 402).
    case billing
    /// The key may not do this (HTTP 403).
    case permissionDenied
    /// The model does not exist or the key cannot use it (HTTP 404).
    case notFound
    /// The request is too large (HTTP 413).
    case requestTooLarge
    /// Too many requests (HTTP 429); wait `retryAfter` seconds if given.
    case rateLimited(retryAfter: TimeInterval?)
    /// The account's spend limit is reached (HTTP 429 without a retry);
    /// retrying does not help until the limit resets.
    case spendLimitReached
    /// The API is overloaded (HTTP 529).
    case overloaded(retryAfter: TimeInterval?)
    /// Server-side failure (HTTP 5xx).
    case server(status: Int)
    /// Any other HTTP status, including a refused redirect.
    case unexpectedStatus(Int)
    /// The model declined the request (`stop_reason: refusal`).
    case refused
    /// No usable response: a transport error, by `URLError` code only.
    case network(code: Int)
    /// The response body could not be read.
    case invalidResponse
    /// The calling task was cancelled.
    case cancelled

    /// Whether the same request may succeed if sent again later, so a
    /// scheduler should reschedule it rather than give up: rate limits,
    /// overload, server errors and every network error (offline, timeout,
    /// DNS). The client itself retries only some of these at once.
    /// `.refused` is final for that text: store "no summary" and do not
    /// resend the same text.
    public var isRetryable: Bool {
        switch self {
        case .rateLimited, .overloaded, .server, .network: true
        default: false
        }
    }

    public var description: String {
        switch self {
        case .disabled: "AI summaries are turned off"
        case .missingAPIKey: "No Claude API key is stored"
        case let .secretStore(error): "Reading the API key failed: \(error)"
        case .invalidRequest: "The request is empty or malformed"
        case let .badRequest(type): "The API rejected the request (\(type ?? "unknown"))"
        case .invalidAPIKey: "The API key was rejected"
        case .billing: "The API account needs billing attention"
        case .permissionDenied: "The API key is not allowed to do this"
        case .notFound: "The model was not found"
        case .requestTooLarge: "The request is too large"
        case let .rateLimited(after): "Rate limited\(Self.retryText(after))"
        case .spendLimitReached: "The API spend limit is reached"
        case let .overloaded(after): "The API is overloaded\(Self.retryText(after))"
        case let .server(status): "The API failed with status \(status)"
        case let .unexpectedStatus(status): "Unexpected HTTP status \(status)"
        case .refused: "The model declined the request"
        case let .network(code): "Network error \(code)"
        case .invalidResponse: "The API response could not be read"
        case .cancelled: "The request was cancelled"
        }
    }

    private static func retryText(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, (0...86_400).contains(seconds) else { return "" }
        return "; retry after \(Int(seconds.rounded(.up))) s"
    }
}

/// Sends text to a language model and returns its reply (#34).
///
/// The real implementation is `ClaudeAIClient` in UnrealityPlatform (the
/// Claude Messages API over URLSession); tests use ``FakeAIClient``.
///
/// Contract:
/// - Sends nothing unless AI summaries are enabled
///   (``AppSettings/aiSummariesEnabled``) and an API key is stored; throws
///   ``AIClientError/disabled`` or ``AIClientError/missingAPIKey`` instead.
/// - Sends text only; never logs the key, the prompt or the reply.
/// - Throws ``AIClientError`` for every failure. Transient failures may be
///   retried a bounded number of times before throwing.
/// - ``AIClientError/refused`` is final for that text: callers store "no
///   summary" for it and do not resend the same text.
/// - One call can take a long time (retries of slow attempts); hourly
///   callers must not start an overlapping call, or must cancel the
///   previous one (which throws ``AIClientError/cancelled``).
/// - A reply cut off at `maxTokens` (``AIStopReason/maxTokens``) or with
///   empty text is returned, not thrown; callers must not treat it as a
///   complete answer.
public protocol AIClient: Sendable {
    func complete(_ request: AIRequest) async throws(AIClientError) -> AIResponse
}
