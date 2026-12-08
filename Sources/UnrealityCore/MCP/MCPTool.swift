import Foundation

/// One read-only tool the MCP server lists (#230, ADR 0004).
///
/// Every tool is read-only: the listing always marks it `readOnlyHint: true`,
/// `destructiveHint: false`, `idempotentHint: true` and
/// `openWorldHint: false`, so there is no field to say otherwise.
public struct MCPTool: Sendable, Equatable {
    public let name: String
    public let title: String
    public let description: String
    /// A JSON Schema with `"type": "object"` at its root, for the arguments.
    public let inputSchema: [String: JSONValue]
    /// A JSON Schema with `"type": "object"` at its root for
    /// ``MCPToolResult/structured``, if the tool returns one; a tool that
    /// declares one must return structured content on success.
    public let outputSchema: [String: JSONValue]?

    public init(
        name: String, title: String, description: String,
        inputSchema: [String: JSONValue], outputSchema: [String: JSONValue]?
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
    }

    /// The tool as `tools/list` returns it.
    var listing: JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": .object(inputSchema),
            "annotations": .object([
                "title": .string(title),
                "readOnlyHint": .bool(true),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(true),
                "openWorldHint": .bool(false)
            ])
        ]
        if let outputSchema { object["outputSchema"] = .object(outputSchema) }
        return .object(object)
    }
}

/// What a tool call returns: structured data, or a tool error the model can
/// read (`isError: true`, for example "turned off in Settings"). A tool
/// error is not a JSON-RPC error. Structured content is always a JSON
/// object, as the 2025 revisions require.
public struct MCPToolResult: Sendable, Equatable {
    public let structured: [String: JSONValue]?
    /// The text block; when `nil`, the server sends `structured` as JSON text.
    public let text: String?
    public let isError: Bool

    public init(structured: [String: JSONValue]?, text: String?, isError: Bool) {
        self.structured = structured
        self.text = text
        self.isError = isError
    }

    public static func success(_ structured: [String: JSONValue]) -> MCPToolResult {
        MCPToolResult(structured: structured, text: nil, isError: false)
    }

    public static func failure(_ message: String) -> MCPToolResult {
        MCPToolResult(structured: nil, text: message, isError: true)
    }
}

/// The tools behind an ``MCPServer``. Calls are synchronous: the helper
/// handles one request at a time on its own thread (ADR 0004).
public protocol MCPToolProvider {
    /// In a fixed order; names are unique.
    var tools: [MCPTool] { get }
    /// Called only with a name from ``tools``.
    func call(tool name: String, arguments: [String: JSONValue]) -> MCPToolResult
}
