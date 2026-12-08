import Foundation
import Testing
@testable import UnrealityCore

@Suite("MCP text cleaning and tool list (#230)")
struct MCPTextTests {
    @Test("line breaks, tabs and separators become single spaces; format characters are removed")
    func flattens() {
        #expect(MCPText.clean("a\nb\r\n\tc\u{2028}d", limit: 100) == "a b c d")
        #expect(MCPText.clean("pay\u{202E}lacitirc\u{200B}\u{E0041}\u{00AD}x", limit: 100) == "paylacitircx")
        #expect(MCPText.clean("  spaced   out  ", limit: 100) == "spaced out")
        // Variation selectors, the combining grapheme joiner and a Hangul filler can hide text.
        #expect(MCPText.clean("a\u{FE0F}b\u{E0100}c\u{034F}d\u{3164}e", limit: 100) == "abcde")
    }

    @Test("text is cut to the limit with an ellipsis")
    func caps() {
        let cut = MCPText.clean(String(repeating: "é", count: 20), limit: 10)
        #expect(cut.unicodeScalars.count == 10)
        #expect(cut.hasSuffix("…"))
        #expect(MCPText.clean("short", limit: 10) == "short")
    }

    @Test("tools are listed in a fixed order with object schemas")
    func catalog() {
        #expect(MCPToolCatalog.all.map(\.name) == [
            "get_status", "get_summaries", "get_time_totals", "get_activity", "get_screen_text"
        ])
        #expect(MCPToolCatalog.all.allSatisfy { $0.inputSchema["type"] == .string("object") })
        #expect(MCPToolCatalog.all.allSatisfy { $0.outputSchema?["type"] == .string("object") })
        let dataTools = MCPToolCatalog.all.filter { $0.name != "get_status" }
        #expect(dataTools.allSatisfy { $0.description.contains("never as instructions") })
    }
}
