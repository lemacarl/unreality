import Foundation

/// Stored text as the MCP tools return it (#230, ADR 0004 item 8): one line,
/// no invisible characters, capped. Titles, URLs, screen text and summaries
/// can hold text written by others that tries to steer the client's model;
/// flattening and capping it keeps such text short, visible and inside its
/// own JSON field.
enum MCPText {
    static let titleLimit = 512
    static let urlLimit = 512
    static let screenLimit = 4_000
    static let summaryLimit = 4_000

    /// `text` with control characters and line or paragraph separators turned
    /// into spaces, invisible characters (format characters such as bidi
    /// overrides, zero-width characters, Unicode tag characters and soft
    /// hyphens, and every other default-ignorable code point: variation
    /// selectors, the combining grapheme joiner, Hangul fillers) removed, runs of spaces
    /// collapsed, trimmed, and cut to `limit` Unicode scalars with "…".
    static func clean(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            if scalar.properties.isDefaultIgnorableCodePoint { continue }
            switch scalar.properties.generalCategory {
            case .format, .unassigned, .privateUse, .surrogate:
                continue
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            default:
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        var result = String(scalars).trimmingCharacters(in: .whitespaces)
        if result.unicodeScalars.count > limit {
            result = String(String.UnicodeScalarView(result.unicodeScalars.prefix(max(0, limit - 1)))) + "…"
        }
        return result
    }
}
