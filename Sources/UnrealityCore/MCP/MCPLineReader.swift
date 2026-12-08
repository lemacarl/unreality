import Foundation

/// Splits the helper's stdin into newline-delimited messages without ever
/// holding more than ``MCPServer/maxLineBytes`` of one line (#230, ADR 0004
/// item 2). A longer line is dropped up to its newline and reported as
/// ``Item/tooLong``, so the caller can answer it with an error. Pure logic:
/// the helper feeds it the chunks it reads.
public struct MCPLineReader {
    public enum Item: Equatable, Sendable {
        /// A complete line, without its newline (and a trailing `\r`).
        case line(String)
        /// A line over the limit, dropped unread.
        case tooLong
        /// A line that is not valid UTF-8.
        case notUTF8
    }

    let limit: Int
    private var buffer = Data()
    private var discarding = false

    public init(limit: Int = MCPServer.maxLineBytes) {
        self.limit = limit
    }

    /// Adds one chunk and returns the lines it completed, in order.
    public mutating func feed(_ chunk: Data) -> [Item] {
        var items: [Item] = []
        var rest = chunk[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            let piece = rest[rest.startIndex..<newline]
            rest = rest[rest.index(after: newline)...]
            if discarding {
                discarding = false
                buffer.removeAll()
                items.append(.tooLong)
                continue
            }
            buffer.append(contentsOf: piece)
            items.append(takeLine())
        }
        if !discarding {
            buffer.append(contentsOf: rest)
            if buffer.count > limit {
                buffer.removeAll()
                discarding = true
            }
        }
        return items
    }

    /// At end of input: the last line if it had no newline.
    public mutating func finish() -> Item? {
        if discarding {
            discarding = false
            return .tooLong
        }
        guard !buffer.isEmpty else { return nil }
        return takeLine()
    }

    private mutating func takeLine() -> Item {
        defer { buffer.removeAll() }
        if buffer.last == 0x0D { buffer.removeLast() }
        guard buffer.count <= limit else { return .tooLong }
        guard let line = String(bytes: buffer, encoding: .utf8) else { return .notUTF8 }
        return .line(line)
    }
}
