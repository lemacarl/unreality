import Foundation

/// Answers requests from a handler registered for the request's host, so
/// parallel tests each use their own host and never touch the network.
/// Records each request with its body (URLSession moves `httpBody` into a
/// stream before a protocol sees it).
final class StubURLProtocol: URLProtocol {
    enum Reply: Sendable {
        case http(status: Int, headers: [String: String], body: Data)
        case failure(URLError.Code)
        /// A real HTTP redirect, through URLSession's redirect handling.
        case redirect(status: Int, location: URL)
    }

    struct Recorded: Sendable {
        let request: URLRequest
        let body: Data
    }

    // Shared (static) state is guarded by `lock`.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (Int) -> Reply] = [:]
    nonisolated(unsafe) private static var recorded: [String: [Recorded]] = [:]

    /// Registers a handler, given the zero-based attempt number, for a new
    /// unique host and returns that host's HTTPS endpoint.
    static func register(_ handler: @escaping @Sendable (Int) -> Reply) -> URL? {
        let host = "stub-\(UUID().uuidString.lowercased()).invalid"
        lock.withLock { handlers[host] = handler }
        return URL(string: "https://\(host)/v1/messages")
    }

    static func requests(for url: URL?) -> [Recorded] {
        lock.withLock { recorded[url?.host() ?? ""] ?? [] }
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return config
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return lock.withLock { handlers[host] != nil }
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        let (handler, attempt) = Self.lock.withLock {
            recordedAppend(host: host, Recorded(request: request, body: body))
        }
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(attempt) {
        case let .http(status, headers, data):
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: headers) else { return fail() }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case let .redirect(status, target):
            let headers = ["Location": target.absoluteString]
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: headers) else { return fail() }
            var next = URLRequest(url: target)
            next.allHTTPHeaderFields = request.allHTTPHeaderFields
            next.httpMethod = request.httpMethod
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private func fail() {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
    }

    /// Appends under `lock` (held by the caller); returns the host's handler
    /// and this request's attempt number.
    private func recordedAppend(host: String, _ entry: Recorded) -> ((@Sendable (Int) -> Reply)?, Int) {
        let attempt = Self.recorded[host, default: []].count
        Self.recorded[host, default: []].append(entry)
        return (Self.handlers[host], attempt)
    }

    private static func read(_ stream: InputStream?) -> Data {
        guard let stream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
