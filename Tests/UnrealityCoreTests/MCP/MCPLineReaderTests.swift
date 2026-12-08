import Foundation
import Testing
@testable import UnrealityCore

@Suite("MCP stdin line reader (#230)")
struct MCPLineReaderTests {
    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    @Test("lines split across chunks are joined; CRLF and a last line without newline are handled")
    func splitsLines() {
        var reader = MCPLineReader(limit: 100)
        #expect(reader.feed(bytes("{\"a\"")) == [])
        #expect(reader.feed(bytes(":1}\r\n{}\n\n{\"b\"")) == [.line("{\"a\":1}"), .line("{}"), .line("")])
        #expect(reader.feed(bytes(":2}")) == [])
        #expect(reader.finish() == .line("{\"b\":2}"))
        #expect(reader.finish() == nil)
    }

    @Test("a line over the limit is dropped up to its newline, and the next line is read")
    func dropsLongLines() {
        var reader = MCPLineReader(limit: 8)
        #expect(reader.feed(bytes("12345")) == [])
        #expect(reader.feed(bytes("67890")) == [])
        #expect(reader.feed(bytes("more and more")) == [])
        #expect(reader.feed(bytes("end\nok\n")) == [.tooLong, .line("ok")])
        #expect(reader.feed(bytes("123456789\n12345678\n")) == [.tooLong, .line("12345678")])
    }

    @Test("an over-long line cut off by end of input is still reported")
    func longAtEnd() {
        var reader = MCPLineReader(limit: 4)
        _ = reader.feed(bytes("123456"))
        #expect(reader.finish() == .tooLong)
    }

    @Test("bytes that are not UTF-8 are reported, not decoded")
    func rejectsBadBytes() {
        var reader = MCPLineReader(limit: 100)
        #expect(reader.feed(Data([0x7B, 0xFF, 0x7D, 0x0A])) == [.notUTF8])
    }

    @Test("the server answers a dropped line with an error and keeps going")
    func serverAnswers() throws {
        let server = MCPServer(version: "test", instructions: "", provider: FakeMCPToolProvider())
        let tooLong = try MCPLines.parse(server.handle(.tooLong))
        #expect(tooLong["error"]?["code"] == .int(-32_600))
        #expect(tooLong["id"] == .null)
        let notUTF8 = try MCPLines.parse(server.handle(.notUTF8))
        #expect(notUTF8["error"]?["code"] == .int(-32_700))
        #expect(server.handle(.line("")) == nil)
    }
}
