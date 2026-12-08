import Foundation

/// The MCP protocol for the stdio helper `unreality-mcp` (#230,
/// docs/decisions/0004-local-mcp-server.md): one line of JSON-RPC 2.0 in, at
/// most one line out. Pure logic; the helper only moves lines between stdin,
/// ``handle(line:)`` and stdout.
///
/// Dual-era, as the 2026-07-28 revision's versioning rules describe:
/// - A request whose `_meta` names a protocol version, and `server/discover`,
///   are served statelessly (2026-07-28): `resultType` on every result, the
///   server's identity in each result's `_meta`, cache hints on
///   `server/discover` and `tools/list`, and `-32022` for an unsupported
///   version.
/// - `initialize` selects the older, stateful revisions (2025-11-25,
///   2025-06-18) for the rest of the process; an unsupported requested version
///   gets 2025-11-25, the latest revision with `initialize`.
///
/// Only tools are offered. Requests are handled one at a time, so
/// `notifications/cancelled` has no effect. Nothing here logs; callers must
/// not log lines, which hold stored data and client names.
public final class MCPServer {
    public static let modernVersions = ["2026-07-28"]
    public static let legacyVersions = ["2025-11-25", "2025-06-18"]
    public static var supportedVersions: [String] { modernVersions + legacyVersions }
    /// Longer input lines are refused unread.
    public static let maxLineBytes = 1 << 20
    /// How long clients may cache `server/discover` and `tools/list`.
    public static let cacheMilliseconds = 300_000

    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let capabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverInfoKey = "io.modelcontextprotocol/serverInfo"

    static var supportedData: JSONValue {
        .object(["supported": .array(supportedVersions.map(JSONValue.string))])
    }

    let serverInfo: JSONValue
    let instructions: String
    let provider: any MCPToolProvider
    /// The older revision `initialize` agreed on; `nil` until then.
    public internal(set) var legacyVersion: String?

    public init(version: String, instructions: String, provider: any MCPToolProvider) {
        self.serverInfo = .object([
            "name": .string("unreality-mcp"), "title": .string("Unreality"), "version": .string(version)
        ])
        self.instructions = instructions
        self.provider = provider
    }

    /// Handles one item from ``MCPLineReader``: a line, or the error answer
    /// for a line that was too long or not UTF-8.
    public func handle(_ item: MCPLineReader.Item) -> String? {
        switch item {
        case .line(let line): return handle(line: line)
        case .tooLong: return encode(Self.error(id: .null, .invalidRequest, "Message too large"))
        case .notUTF8: return encode(Self.error(id: .null, .parseError, "Parse error"))
        }
    }

    /// Handles one input line; returns the response line, or `nil` when none
    /// is due (notifications, responses, blank lines).
    public func handle(line: String) -> String? {
        guard line.utf8.count <= Self.maxLineBytes else {
            return encode(Self.error(id: .null, .invalidRequest, "Message too large"))
        }
        if line.allSatisfy(\.isWhitespace) { return nil }
        guard let message = try? JSONValue.decode(line) else {
            return encode(Self.error(id: .null, .parseError, "Parse error"))
        }
        guard let object = message.objectValue else {
            let text = message.arrayValue == nil ? "Invalid request" : "Batches are not supported"
            return encode(Self.error(id: .null, .invalidRequest, text))
        }
        guard object["jsonrpc"] == .string("2.0"), let method = object["method"]?.stringValue else {
            // A response to a request we never send, or garbage.
            if object["result"] != nil || object["error"] != nil { return nil }
            return encode(Self.error(id: Self.validID(object["id"]) ?? .null, .invalidRequest, "Invalid request"))
        }
        let params = object["params"]?.objectValue ?? [:]
        // A notification (no id): notifications/initialized and
        // notifications/cancelled need no action, others are ignored.
        guard let rawID = object["id"] else { return nil }
        guard let id = Self.validID(rawID) else {
            return encode(Self.error(id: .null, .invalidRequest, "Invalid request id"))
        }
        return encode(respond(id: id, method: method, params: params))
    }

    private func respond(id: JSONValue, method: String, params: [String: JSONValue]) -> JSONValue {
        let meta = params["_meta"]?.objectValue
        if let requested = meta?[Self.versionKey] {
            return respondModern(id: id, method: method, params: params, requested: requested)
        }
        if method == "server/discover" {
            return Self.result(id: id, discoverResult())
        }
        if method == "initialize" {
            return Self.result(id: id, initialize(params))
        }
        // The 2025 revisions allow ping before initialize.
        if method == "ping" {
            return Self.result(id: id, [:])
        }
        if legacyVersion != nil {
            return respondLegacy(id: id, method: method, params: params)
        }
        return Self.error(
            id: id, .invalidParams,
            "Missing \(Self.versionKey) in _meta; call initialize first or name a version", data: Self.supportedData
        )
    }

    private func respondModern(id: JSONValue, method: String, params: [String: JSONValue],
                               requested: JSONValue) -> JSONValue {
        guard let version = requested.stringValue else {
            return Self.error(id: id, .invalidParams, "\(Self.versionKey) must be a string", data: Self.supportedData)
        }
        guard Self.modernVersions.contains(version) else {
            let message = Self.legacyVersions.contains(version)
                ? "Protocol version \(version) needs initialize, not per-request _meta"
                : "Unsupported protocol version"
            return Self.error(id: id, .unsupportedProtocolVersion, message, data: .object([
                "supported": .array(Self.supportedVersions.map(JSONValue.string)), "requested": .string(version)
            ]))
        }
        guard params["_meta"]?[Self.capabilitiesKey]?.objectValue != nil else {
            return Self.error(
                id: id, .invalidParams, "Missing \(Self.capabilitiesKey) in _meta", data: Self.supportedData
            )
        }
        switch method {
        case "server/discover":
            return Self.result(id: id, discoverResult())
        case "tools/list":
            return Self.result(id: id, modern(listTools(), cacheable: true))
        case "tools/call":
            return callTool(id: id, params: params) { self.modern($0, cacheable: false) }
        default:
            return Self.error(id: id, .methodNotFound, "Method not found")
        }
    }

    private func respondLegacy(id: JSONValue, method: String, params: [String: JSONValue]) -> JSONValue {
        switch method {
        case "ping":
            return Self.result(id: id, [:])
        case "tools/list":
            return Self.result(id: id, listTools())
        case "tools/call":
            return callTool(id: id, params: params) { $0 }
        default:
            return Self.error(id: id, .methodNotFound, "Method not found")
        }
    }
}
