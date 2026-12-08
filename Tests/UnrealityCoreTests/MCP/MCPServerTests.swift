import Foundation
import Testing
import UnrealityCore

/// A tool provider for protocol tests: one tool that echoes its arguments,
/// one that always fails.
final class FakeMCPToolProvider: MCPToolProvider {
    private(set) var calls: [(String, [String: JSONValue])] = []

    let tools = [
        MCPTool(
            name: "echo", title: "Echo", description: "Returns its arguments.",
            inputSchema: ["type": .string("object")],
            outputSchema: ["type": .string("object")]
        ),
        MCPTool(
            name: "off", title: "Off", description: "Always a tool error.",
            inputSchema: ["type": .string("object")], outputSchema: nil
        )
    ]

    func call(tool name: String, arguments: [String: JSONValue]) -> MCPToolResult {
        calls.append((name, arguments))
        if name == "off" { return .failure("Turned off in Settings") }
        if arguments["nan"] != nil { return .success(["value": .double(.nan)]) }
        return .success(arguments)
    }
}

/// Builds request lines and reads response lines.
enum MCPLines {
    static let modernMeta: JSONValue = .object([
        "io.modelcontextprotocol/protocolVersion": .string("2026-07-28"),
        "io.modelcontextprotocol/clientCapabilities": .object([:])
    ])

    static func request(_ id: Int, _ method: String, _ params: [String: JSONValue] = [:]) -> String {
        var object: [String: JSONValue] = ["jsonrpc": .string("2.0"), "id": .int(id), "method": .string(method)]
        if !params.isEmpty { object["params"] = .object(params) }
        return (try? JSONValue.object(object).encodedLine()) ?? ""
    }

    static func modern(_ id: Int, _ method: String, _ params: [String: JSONValue] = [:]) -> String {
        var params = params
        params["_meta"] = modernMeta
        return request(id, method, params)
    }

    static func parse(_ line: String?) throws -> JSONValue {
        let line = try #require(line)
        #expect(!line.contains("\n"))
        return try JSONValue.decode(line)
    }
}

@Suite("MCP server, 2026-07-28 stateless requests (#230)")
struct MCPServerModernTests {
    private func server() -> MCPServer {
        MCPServer(version: "1.2.3", instructions: "Reads Unreality.", provider: FakeMCPToolProvider())
    }

    @Test("server/discover lists versions, tools capability, identity and cache hints")
    func discover() throws {
        let response = try MCPLines.parse(server().handle(line: MCPLines.modern(1, "server/discover")))
        #expect(response["id"] == .int(1))
        let result = try #require(response["result"])
        let versions: [JSONValue] = [.string("2026-07-28"), .string("2025-11-25"), .string("2025-06-18")]
        #expect(result["supportedVersions"] == .array(versions))
        #expect(result["capabilities"] == .object(["tools": .object([:])]))
        #expect(result["resultType"] == .string("complete"))
        #expect(result["cacheScope"] == .string("private"))
        #expect(result["ttlMs"]?.intValue == MCPServer.cacheMilliseconds)
        #expect(result["instructions"] == .string("Reads Unreality."))
        #expect(result["_meta"]?["io.modelcontextprotocol/serverInfo"]?["version"] == .string("1.2.3"))
    }

    @Test("server/discover is answered without _meta too (the stdio probe)")
    func discoverWithoutMeta() throws {
        let response = try MCPLines.parse(server().handle(line: MCPLines.request(1, "server/discover")))
        #expect(response["result"]?["supportedVersions"] != nil)
    }

    @Test("tools/list marks every tool read-only, in order, with cache hints")
    func listTools() throws {
        let result = try #require(try MCPLines.parse(server().handle(line: MCPLines.modern(2, "tools/list")))["result"])
        let tools = try #require(result["tools"]?.arrayValue)
        #expect(tools.map { $0["name"] } == [.string("echo"), .string("off")])
        let annotations = try #require(tools[0]["annotations"])
        #expect(annotations["readOnlyHint"] == .bool(true))
        #expect(annotations["destructiveHint"] == .bool(false))
        #expect(annotations["idempotentHint"] == .bool(true))
        #expect(annotations["openWorldHint"] == .bool(false))
        #expect(tools[0]["outputSchema"] != nil)
        #expect(tools[1]["outputSchema"] == nil)
        #expect(result["resultType"] == .string("complete"))
        #expect(result["cacheScope"] == .string("private"))
    }

    @Test("tools/call returns structured content, a JSON text block and resultType")
    func callTool() throws {
        let line = MCPLines.modern(3, "tools/call", [
            "name": .string("echo"), "arguments": .object(["day": .string("2026-12-07")])
        ])
        let result = try #require(try MCPLines.parse(server().handle(line: line))["result"])
        #expect(result["structuredContent"] == .object(["day": .string("2026-12-07")]))
        #expect(result["isError"] == .bool(false))
        #expect(result["resultType"] == .string("complete"))
        let text = try #require(result["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(try JSONValue.decode(text) == .object(["day": .string("2026-12-07")]))
        #expect(result["ttlMs"] == nil)
    }

    @Test("a tool error is a result with isError, not a JSON-RPC error")
    func toolError() throws {
        let line = MCPLines.modern(4, "tools/call", ["name": .string("off")])
        let response = try MCPLines.parse(server().handle(line: line))
        #expect(response["error"] == nil)
        #expect(response["result"]?["isError"] == .bool(true))
        #expect(response["result"]?["content"]?.arrayValue?.first?["text"] == .string("Turned off in Settings"))
    }

    @Test("an unsupported version gets -32022 with the supported list")
    func unsupportedVersion() throws {
        let line = MCPLines.request(5, "tools/list", ["_meta": .object([
            "io.modelcontextprotocol/protocolVersion": .string("1900-01-01"),
            "io.modelcontextprotocol/clientCapabilities": .object([:])
        ])])
        let error = try #require(try MCPLines.parse(server().handle(line: line))["error"])
        #expect(error["code"] == .int(-32_022))
        #expect(error["data"]?["requested"] == .string("1900-01-01"))
        #expect(error["data"]?["supported"]?.arrayValue?.contains(.string("2026-07-28")) == true)
    }

    @Test("a modern request without client capabilities is invalid")
    func missingCapabilities() throws {
        let line = MCPLines.request(6, "tools/list", ["_meta": .object([
            "io.modelcontextprotocol/protocolVersion": .string("2026-07-28")
        ])])
        #expect(try MCPLines.parse(server().handle(line: line))["error"]?["code"] == .int(-32_602))
    }

    @Test("ping and initialize do not exist in 2026-07-28")
    func removedMethods() throws {
        let server = server()
        #expect(try MCPLines.parse(server.handle(line: MCPLines.modern(7, "ping")))["error"]?["code"] == .int(-32_601))
        let initialize = MCPLines.modern(8, "initialize", ["protocolVersion": .string("2025-11-25")])
        #expect(try MCPLines.parse(server.handle(line: initialize))["error"]?["code"] == .int(-32_601))
        #expect(server.legacyVersion == nil)
    }

    @Test("an older version in _meta gets -32022 saying it needs initialize")
    func legacyVersionInMeta() throws {
        let line = MCPLines.request(9, "tools/list", ["_meta": .object([
            "io.modelcontextprotocol/protocolVersion": .string("2025-11-25"),
            "io.modelcontextprotocol/clientCapabilities": .object([:])
        ])])
        let error = try #require(try MCPLines.parse(server().handle(line: line))["error"])
        #expect(error["code"] == .int(-32_022))
        #expect(error["message"]?.stringValue?.contains("initialize") == true)
        #expect(error["data"]?["requested"] == .string("2025-11-25"))
    }

    @Test("a non-string version is invalid params with the supported list")
    func nonStringVersion() throws {
        let line = MCPLines.request(10, "tools/list", ["_meta": .object([
            "io.modelcontextprotocol/protocolVersion": .int(2026),
            "io.modelcontextprotocol/clientCapabilities": .object([:])
        ])])
        let error = try #require(try MCPLines.parse(server().handle(line: line))["error"])
        #expect(error["code"] == .int(-32_602))
        #expect(error["data"]?["supported"] != nil)
    }

    @Test("a missing tool name is invalid; null arguments are none")
    func nameAndNullArguments() throws {
        let server = server()
        let noName = MCPLines.modern(11, "tools/call", ["arguments": .object([:])])
        #expect(try MCPLines.parse(server.handle(line: noName))["error"]?["code"] == .int(-32_602))
        let nullArguments = MCPLines.modern(12, "tools/call", ["name": .string("echo"), "arguments": .null])
        #expect(try MCPLines.parse(server.handle(line: nullArguments))["result"]?["structuredContent"] == .object([:]))
    }

    @Test("a result that cannot be encoded is an internal error that keeps the id")
    func unencodable() throws {
        let line = MCPLines.modern(13, "tools/call", ["name": .string("echo"), "arguments": .object(["nan": .null])])
        let response = try MCPLines.parse(server().handle(line: line))
        #expect(response["id"] == .int(13))
        #expect(response["error"]?["code"] == .int(-32_603))
    }

    @Test("unknown tools and non-object arguments are invalid params; the provider is not called")
    func badCalls() throws {
        let provider = FakeMCPToolProvider()
        let server = MCPServer(version: "1", instructions: "", provider: provider)
        let unknown = MCPLines.modern(8, "tools/call", ["name": .string("delete")])
        #expect(try MCPLines.parse(server.handle(line: unknown))["error"]?["code"] == .int(-32_602))
        let badArguments = MCPLines.modern(9, "tools/call", ["name": .string("echo"), "arguments": .int(1)])
        #expect(try MCPLines.parse(server.handle(line: badArguments))["error"]?["code"] == .int(-32_602))
        #expect(provider.calls.isEmpty)
    }
}
