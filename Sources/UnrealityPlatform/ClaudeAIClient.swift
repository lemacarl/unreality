import Foundation
import UnrealityCore

/// ``AIClient`` for the Claude Messages API over plain URLSession (#34).
///
/// - Sends nothing unless ``AppSettings/aiSummariesEnabled`` is on and the
///   Keychain holds ``SecretKey/claudeAPIKey``; both are checked again
///   before every attempt, retries included.
/// - Only `api.anthropic.com`: the endpoint cannot be changed outside this
///   module (tests use an internal initialiser).
/// - Text only (see `ClaudeRequestBody`); HTTPS only; no cookies, cache or
///   redirects (a redirect would carry the key to another host).
/// - Never logs. Errors carry status codes and API error types only.
/// - Retries rate limits, overload, 5xx and dropped connections up to
///   ``RetryPolicy/maxRetries`` times, honouring `retry-after` and
///   `x-should-retry`.
public final class ClaudeAIClient: AIClient {
    /// Bounded retry with exponential backoff. Values are clamped to at
    /// most 2 retries and 30 s per wait, whatever a caller passes, so a
    /// failing API is never sent the same activity text for long.
    public struct RetryPolicy: Sendable, Equatable {
        public let maxRetries: Int
        public let baseDelay: Duration
        /// Longest wait between attempts. A `retry-after` beyond it is not
        /// waited out: the error is thrown for the caller to reschedule.
        public let maxDelay: Duration

        public init(maxRetries: Int = 2, baseDelay: Duration = .seconds(1), maxDelay: Duration = .seconds(30)) {
            self.maxRetries = min(max(0, maxRetries), 2)
            self.baseDelay = min(max(.zero, baseDelay), .seconds(30))
            self.maxDelay = min(max(.zero, maxDelay), .seconds(30))
        }
    }

    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")
    public static let defaultModel = "claude-opus-5-5"
    static let apiVersion = "2026-10-21"
    /// Request timeout. Requests are not streamed, so nothing arrives until
    /// the whole reply is written; long replies with thinking can take
    /// minutes (the Anthropic SDKs use the same 10 minutes).
    static let requestTimeout: TimeInterval = 600

    public let model: String
    let endpoint: URL
    private let secrets: any SecretStore
    private let settings: any SettingsStore
    private let session: URLSession
    private let retry: RetryPolicy
    private let sleep: @Sendable (Duration) async throws -> Void

    public convenience init(
        secrets: any SecretStore,
        settings: any SettingsStore,
        model: String = ClaudeAIClient.defaultModel,
        retry: RetryPolicy = RetryPolicy()
    ) {
        self.init(secrets: secrets, settings: settings, model: model, endpoint: Self.endpoint, retry: retry)
    }

    /// - Parameters:
    ///   - endpoint: must be HTTPS. Internal, so only tests can point the
    ///     client (and the user's key) at another host.
    ///   - configuration: tests pass one with a stub `URLProtocol`; it is
    ///     hardened (no cookies, cache or credential storage) either way.
    ///   - sleep: waits between retries; tests inject a recorder.
    init(
        secrets: any SecretStore,
        settings: any SettingsStore,
        model: String = ClaudeAIClient.defaultModel,
        endpoint: URL?,
        configuration: URLSessionConfiguration = .ephemeral,
        retry: RetryPolicy = RetryPolicy(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        guard let endpoint, endpoint.scheme == "https" else {
            preconditionFailure("ClaudeAIClient endpoint must be HTTPS")
        }
        self.secrets = secrets
        self.settings = settings
        self.model = model
        self.endpoint = endpoint
        self.retry = retry
        self.sleep = sleep
        session = URLSession(configuration: Self.harden(configuration), delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    static func harden(_ base: URLSessionConfiguration) -> URLSessionConfiguration {
        let config = base.copy() as? URLSessionConfiguration ?? .ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = requestTimeout
        config.waitsForConnectivity = false
        return config
    }

    public func complete(_ request: AIRequest) async throws(AIClientError) -> AIResponse {
        var attempt = 0
        while true {
            // Gate every attempt: turning summaries off or deleting the key
            // during a retry wait stops the retry.
            guard settings.value(for: AppSettings.aiSummariesEnabled) else { throw .disabled }
            guard request.isValid else { throw .invalidRequest }
            let urlRequest = try makeURLRequest(for: request, key: try apiKey())
            do {
                return try await send(urlRequest)
            } catch let failure {
                guard let delay = retryDelay(for: failure, attempt: attempt) else { throw failure.error }
                attempt += 1
                do { try await sleep(delay) } catch { throw .cancelled }
            }
        }
    }

    private func apiKey() throws(AIClientError) -> SecretValue {
        let key: SecretValue?
        do { key = try secrets.secret(for: .claudeAPIKey) } catch { throw .secretStore(error) }
        guard let key else { throw .missingAPIKey }
        return key
    }

    func makeURLRequest(for request: AIRequest, key: SecretValue) throws(AIClientError) -> URLRequest {
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        // Fixed values instead of URLSession's defaults, which name the macOS
        // release and the user's preferred languages.
        urlRequest.setValue("Unreality", forHTTPHeaderField: "user-agent")
        urlRequest.setValue("en", forHTTPHeaderField: "accept-language")
        urlRequest.setValue(key.reveal(), forHTTPHeaderField: "x-api-key")
        do {
            urlRequest.httpBody = try JSONEncoder().encode(ClaudeRequestBody(model: model, request: request))
        } catch {
            throw .invalidRequest
        }
        return urlRequest
    }

    /// One attempt's failure: the error plus what the response said about
    /// retrying it.
    struct Failure: Error {
        let error: AIClientError
        var shouldRetryHeader: Bool?
    }

    private func send(_ urlRequest: URLRequest) async throws(Failure) -> AIResponse {
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: urlRequest)
        } catch {
            throw Failure(error: Self.transportError(error))
        }
        let (data, response) = result
        guard let http = response as? HTTPURLResponse else { throw Failure(error: .invalidResponse) }
        guard http.statusCode == 200 else {
            let header = http.value(forHTTPHeaderField: "x-should-retry")
            throw Failure(
                error: Self.statusError(http, body: data),
                shouldRetryHeader: header.map { $0.lowercased() == "true" }
            )
        }
        do {
            return try Self.decode(data)
        } catch {
            throw Failure(error: error)
        }
    }

    static func decode(_ data: Data) throws(AIClientError) -> AIResponse {
        guard let body = try? ClaudeResponseBody.decoder().decode(ClaudeResponseBody.self, from: data) else {
            throw .invalidResponse
        }
        let stop: AIStopReason
        switch body.stopReason {
        case "end_turn": stop = .endTurn
        case "max_tokens": stop = .maxTokens
        case "stop_sequence": stop = .stopSequence
        case "refusal": throw .refused
        default: stop = .other
        }
        let text = body.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        return AIResponse(
            text: text, stopReason: stop, model: body.model,
            inputTokens: body.usage.inputTokens, outputTokens: body.usage.outputTokens
        )
    }

    static func statusError(_ http: HTTPURLResponse, body: Data) -> AIClientError {
        let apiError = (try? ClaudeResponseBody.decoder().decode(ClaudeErrorBody.self, from: body))?.error
        let retryAfter = http.value(forHTTPHeaderField: "retry-after").flatMap(Self.retryAfterSeconds)
        if let fixed = fixedStatusErrors[http.statusCode] { return fixed }
        switch http.statusCode {
        case 400: return .badRequest(errorType: apiError?.type.flatMap(Self.safeErrorType))
        case 429:
            if apiError?.details?.errorCode == "enforced_spend_limit_reached" { return .spendLimitReached }
            return .rateLimited(retryAfter: retryAfter)
        case 529: return .overloaded(retryAfter: retryAfter)
        case 500...599: return .server(status: http.statusCode)
        default: return .unexpectedStatus(http.statusCode)
        }
    }

    /// A `retry-after` value in seconds, if it is a finite number from 0 to
    /// one day; anything else is ignored rather than trusted.
    static func retryAfterSeconds(_ header: String) -> TimeInterval? {
        guard let seconds = TimeInterval(header.trimmingCharacters(in: .whitespaces)),
              seconds.isFinite, (0...86_400).contains(seconds) else { return nil }
        return seconds
    }

    /// The API's error type if it looks like one (`invalid_request_error`),
    /// so a misbehaving server cannot put free text into a loggable error.
    static func safeErrorType(_ type: String) -> String? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz_")
        return (1...64).contains(type.count) && type.allSatisfy(allowed.contains) ? type : nil
    }

    private static let fixedStatusErrors: [Int: AIClientError] = [
        401: .invalidAPIKey, 402: .billing, 403: .permissionDenied, 404: .notFound, 413: .requestTooLarge
    ]

    static func transportError(_ error: any Error) -> AIClientError {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .network(code: URLError.Code.unknown.rawValue) }
        return urlError.code == .cancelled ? .cancelled : .network(code: urlError.code.rawValue)
    }

    /// Errors this client retries itself: rate limits, overload, 5xx and a
    /// dropped connection. Other network errors (offline, DNS, timeout) are
    /// left to the caller to reschedule: a timed-out reply may still be
    /// generated and billed.
    static func retriesAtOnce(_ error: AIClientError) -> Bool {
        switch error {
        case .rateLimited, .overloaded, .server: true
        case let .network(code): code == URLError.Code.networkConnectionLost.rawValue
        default: false
        }
    }

    /// How long to wait before retrying `failure`, or `nil` to give up.
    func retryDelay(for failure: Failure, attempt: Int) -> Duration? {
        guard attempt < retry.maxRetries, Self.retriesAtOnce(failure.error), failure.shouldRetryHeader != false else {
            return nil
        }
        let backoff = retry.baseDelay * (1 << min(attempt, 16))
        switch failure.error {
        case let .rateLimited(seconds?), let .overloaded(seconds?):
            // `seconds` is at most a day (retryAfterSeconds), so this cannot overflow.
            let wanted = Duration.milliseconds(Int64((seconds * 1000).rounded(.up)))
            return wanted <= retry.maxDelay ? wanted : nil
        default:
            return min(backoff, retry.maxDelay)
        }
    }
}

/// Refuses every redirect, so the `x-api-key` header never follows one to
/// another host. The redirect response itself is then returned and maps to
/// ``AIClientError/unexpectedStatus(_:)``.
final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
