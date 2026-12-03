import Foundation

/// Scripted ``AIClient`` for tests and previews. Sends nothing anywhere.
///
/// Each call records its request and returns the next queued result; when
/// the queue is empty it returns ``defaultResult``. Like the real client it
/// throws ``AIClientError/invalidRequest`` for an invalid request, without
/// recording it.
///
/// It does not read settings or the Keychain: script
/// ``AIClientError/disabled`` or ``AIClientError/missingAPIKey`` to test
/// those paths.
public final class FakeAIClient: AIClient, @unchecked Sendable {
    // @unchecked: all mutable state is guarded by `lock`.
    private let lock = NSLock()
    private var queued: [Result<AIResponse, AIClientError>]
    private var recorded: [AIRequest] = []
    private let defaultResult: Result<AIResponse, AIClientError>

    /// The reply returned when nothing is queued.
    public static let defaultResponse = AIResponse(
        text: "Fake summary.", stopReason: .endTurn, model: "fake-model", inputTokens: 0, outputTokens: 0
    )

    public init(
        results: [Result<AIResponse, AIClientError>] = [],
        defaultResult: Result<AIResponse, AIClientError> = .success(FakeAIClient.defaultResponse)
    ) {
        queued = results
        self.defaultResult = defaultResult
    }

    /// Queues a result for a later call.
    public func enqueue(_ result: Result<AIResponse, AIClientError>) {
        lock.withLock { queued.append(result) }
    }

    /// Every valid request received so far, oldest first.
    public var requests: [AIRequest] {
        lock.withLock { recorded }
    }

    public func complete(_ request: AIRequest) async throws(AIClientError) -> AIResponse {
        guard request.isValid else { throw .invalidRequest }
        let result = lock.withLock {
            recorded.append(request)
            return queued.isEmpty ? defaultResult : queued.removeFirst()
        }
        return try result.get()
    }
}
