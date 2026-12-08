import Foundation

/// JSON-RPC error codes the server uses.
enum MCPErrorCode: Int {
    case parseError = -32_700
    case invalidRequest = -32_600
    case methodNotFound = -32_601
    case invalidParams = -32_602
    case internalError = -32_603
    /// 2026-07-28: the requested protocol version is not supported.
    case unsupportedProtocolVersion = -32_022
}

extension MCPServer {
    func discoverResult() -> [String: JSONValue] {
        var result = modern([
            "supportedVersions": .array(Self.supportedVersions.map(JSONValue.string)),
            "capabilities": .object(["tools": .object([:])])
        ], cacheable: true)
        result["instructions"] = .string(instructions)
        return result
    }

    func initialize(_ params: [String: JSONValue]) -> [String: JSONValue] {
        let requested = params["protocolVersion"]?.stringValue ?? ""
        let version = Self.legacyVersions.contains(requested) ? requested : Self.legacyVersions[0]
        legacyVersion = version
        return [
            "protocolVersion": .string(version),
            "capabilities": .object(["tools": .object(["listChanged": .bool(false)])]),
            "serverInfo": serverInfo,
            "instructions": .string(instructions)
        ]
    }

    func listTools() -> [String: JSONValue] {
        ["tools": .array(provider.tools.map(\.listing))]
    }

    /// Adds what every 2026-07-28 result carries.
    func modern(_ result: [String: JSONValue], cacheable: Bool) -> [String: JSONValue] {
        var result = result
        result["resultType"] = .string("complete")
        var meta = result["_meta"]?.objectValue ?? [:]
        meta[Self.serverInfoKey] = serverInfo
        result["_meta"] = .object(meta)
        if cacheable {
            result["ttlMs"] = .int(Self.cacheMilliseconds)
            result["cacheScope"] = .string("private")
        }
        return result
    }

    func callTool(
        id: JSONValue, params: [String: JSONValue],
        finish: ([String: JSONValue]) -> [String: JSONValue]
    ) -> JSONValue {
        guard let name = params["name"]?.stringValue else {
            return Self.error(id: id, .invalidParams, "Missing tool name")
        }
        guard provider.tools.contains(where: { $0.name == name }) else {
            return Self.error(id: id, .invalidParams, "Unknown tool")
        }
        let arguments: [String: JSONValue]
        switch params["arguments"] {
        case nil, .null?:
            arguments = [:]
        case .object(let object)?:
            arguments = object
        default:
            return Self.error(id: id, .invalidParams, "Arguments must be an object")
        }
        let output = provider.call(tool: name, arguments: arguments)
        let text: String
        if let given = output.text {
            text = given
        } else if let structured = output.structured, let line = try? JSONValue.object(structured).encodedLine() {
            text = line
        } else {
            return Self.error(id: id, .internalError, "Tool result could not be encoded")
        }
        var result: [String: JSONValue] = [
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(output.isError)
        ]
        if let structured = output.structured { result["structuredContent"] = .object(structured) }
        return Self.result(id: id, finish(result))
    }

    static func validID(_ value: JSONValue?) -> JSONValue? {
        switch value {
        case .string?, .int?:
            return value
        default:
            return nil
        }
    }

    static func result(id: JSONValue, _ result: [String: JSONValue]) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": .object(result)])
    }

    static func error(id: JSONValue, _ code: MCPErrorCode, _ message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .int(code.rawValue), "message": .string(message)]
        if let data { error["data"] = data }
        return .object(["jsonrpc": .string("2.0"), "id": id, "error": .object(error)])
    }

    /// `message` as one line; if it cannot be encoded (a non-finite number,
    /// say), an internal error that keeps the request's `id`, so the client
    /// is not left waiting.
    func encode(_ message: JSONValue) -> String {
        if let line = try? message.encodedLine() { return line }
        let fallback = Self.error(id: message["id"] ?? .null, .internalError, "Internal error")
        return (try? fallback.encodedLine())
            ?? #"{"error":{"code":-32603,"message":"Internal error"},"id":null,"jsonrpc":"2.0"}"#
    }
}
