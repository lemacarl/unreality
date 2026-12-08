import Foundation
import Testing
import UnrealityCore

@Suite("MCP server, initialize revisions and framing (#230)")
struct MCPServerLegacyTests {
    private func server() -> MCPServer {
        MCPServer(version: "1.2.3", instructions: "Reads Unreality.", provider: FakeMCPToolProvider())
    }

    private func initialize(_ server: MCPServer, version: String) throws -> JSONValue {
        let line = MCPLines.request(1, "initialize", [
            "protocolVersion": .string(version),
            "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("client"), "version": .string("1")])
        ])
        return try #require(try MCPLines.parse(server.handle(line: line))["result"])
    }

    @Test("initialize echoes a supported older version", arguments: ["2025-11-25", "2025-06-18"])
    func supportedVersion(_ version: String) throws {
        let server = server()
        let result = try initialize(server, version: version)
        #expect(result["protocolVersion"] == .string(version))
        #expect(result["serverInfo"]?["name"] == .string("unreality-mcp"))
        #expect(result["capabilities"]?["tools"] != nil)
        #expect(result["capabilities"]?["resources"] == nil)
        #expect(result["resultType"] == nil)
        #expect(server.legacyVersion == version)
    }

    @Test("initialize with another version gets 2025-11-25, the latest with initialize",
          arguments: ["2024-11-05", "2026-07-28", ""])
    func otherVersion(_ version: String) throws {
        #expect(try initialize(server(), version: version)["protocolVersion"] == .string("2025-11-25"))
    }

    @Test("after initialize: ping, tools/list and tools/call without _meta")
    func session() throws {
        let server = server()
        _ = try initialize(server, version: "2025-11-25")
        #expect(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(try MCPLines.parse(server.handle(line: MCPLines.request(2, "ping")))["result"] == .object([:]))
        let list = try #require(try MCPLines.parse(server.handle(line: MCPLines.request(3, "tools/list")))["result"])
        #expect(list["tools"]?.arrayValue?.count == 2)
        #expect(list["ttlMs"] == nil)
        let call = MCPLines.request(4, "tools/call", ["name": .string("echo"), "arguments": .object(["a": .int(1)])])
        let result = try #require(try MCPLines.parse(server.handle(line: call))["result"])
        #expect(result["structuredContent"] == .object(["a": .int(1)]))
        #expect(result["resultType"] == nil)
    }

    @Test("ping is answered before initialize")
    func pingFirst() throws {
        #expect(try MCPLines.parse(server().handle(line: MCPLines.request(1, "ping")))["result"] == .object([:]))
    }

    @Test("both eras can share one stream")
    func mixedEras() throws {
        let server = server()
        _ = try initialize(server, version: "2025-06-18")
        let modern = try #require(try MCPLines.parse(server.handle(line: MCPLines.modern(2, "tools/list")))["result"])
        #expect(modern["resultType"] == .string("complete"))
        let legacy = try #require(try MCPLines.parse(server.handle(line: MCPLines.request(3, "tools/list")))["result"])
        #expect(legacy["resultType"] == nil)
    }

    @Test("a request with neither initialize nor a version is refused")
    func noVersion() throws {
        let error = try #require(try MCPLines.parse(server().handle(line: MCPLines.request(1, "tools/list")))["error"])
        #expect(error["code"] == .int(-32_602))
        #expect(error["data"]?["supported"] != nil)
    }

    @Test("parse errors, batches, bad ids and oversized lines get errors with a null id")
    func framing() throws {
        let server = server()
        #expect(try MCPLines.parse(server.handle(line: "{not json"))["error"]?["code"] == .int(-32_700))
        let batch = try MCPLines.parse(server.handle(line: "[" + MCPLines.request(1, "ping") + "]"))
        #expect(batch["error"]?["code"] == .int(-32_600))
        #expect(batch["id"] == .null)
        let badID = #"{"jsonrpc":"2.0","id":{"x":1},"method":"ping"}"#
        #expect(try MCPLines.parse(server.handle(line: badID))["id"] == .null)
        let nullID = #"{"jsonrpc":"2.0","id":null,"method":"ping"}"#
        #expect(try MCPLines.parse(server.handle(line: nullID))["error"]?["code"] == .int(-32_600))
        let fractionalID = #"{"jsonrpc":"2.0","id":1.5,"method":"ping"}"#
        #expect(try MCPLines.parse(server.handle(line: fractionalID))["error"]?["code"] == .int(-32_600))
        let oldVersion = #"{"jsonrpc":"1.0","id":1,"method":"ping"}"#
        #expect(try MCPLines.parse(server.handle(line: oldVersion))["error"]?["code"] == .int(-32_600))
        let huge = String(repeating: " ", count: MCPServer.maxLineBytes + 1)
        #expect(try MCPLines.parse(server.handle(line: huge))["error"]?["code"] == .int(-32_600))
        let noVersion = try MCPLines.parse(server.handle(line: #"{"id":1,"method":"ping"}"#))
        #expect(noVersion["error"]?["code"] == .int(-32_600))
    }

    @Test("blank lines, notifications and responses get no reply")
    func noReply() {
        let server = server()
        #expect(server.handle(line: "") == nil)
        #expect(server.handle(line: "   ") == nil)
        #expect(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{}}"#) == nil)
        #expect(server.handle(line: #"{"jsonrpc":"2.0","id":5,"result":{}}"#) == nil)
    }

    @Test("string ids are echoed; text with line breaks stays on one line")
    func stringIDs() throws {
        let line = #"{"jsonrpc":"2.0","id":"a-1","method":"server/discover"}"#
        #expect(try MCPLines.parse(server().handle(line: line))["id"] == .string("a-1"))
        let call = MCPLines.modern(2, "tools/call", [
            "name": .string("echo"), "arguments": .object(["t": .string("a\nb")])
        ])
        let result = try #require(try MCPLines.parse(server().handle(line: call))["result"])
        #expect(result["structuredContent"]?["t"] == .string("a\nb"))
    }

    @Test("JSON values round-trip; whole doubles read as integers")
    func jsonValues() throws {
        let text = #"{"a":[1,2.5,true,null,"x"],"b":{"c":false}}"#
        let value = try JSONValue.decode(text)
        #expect(value["a"]?.arrayValue == [.int(1), .double(2.5), .bool(true), .null, .string("x")])
        #expect(try JSONValue.decode(value.encodedLine()) == value)
        #expect(JSONValue.double(3).intValue == 3)
        #expect(JSONValue.double(3.5).intValue == nil)
    }
}
