import Foundation

/// Honesty guardrails for summaries (#38): deterministic checks, run on the
/// Mac, that keep a reply which names or claims more than was sent from
/// being stored as a summary. They cannot prove a summary true (a reply can
/// still misread the data); they catch the kinds of invention that can be
/// checked without a model:
/// - a redaction marker repeated from the data (the prompt forbids it);
/// - a dotted name (a site, domain, file or bundle ID, such as `github.com`
///   or `Package.swift`) that does not appear in the data that was sent;
/// - more minutes or hours than were recorded in the hour.
///
/// A reply that fails is final for that text (``HourlySummaryGap/ungrounded``):
/// sending the same data again would cost another call for the same risk.
public enum SummaryGrounding {
    /// Why a reply is not stored.
    public enum Problem: String, Sendable, Equatable, CaseIterable {
        case redactionMarker
        case unknownName
        case tooManyMinutes
    }

    /// Minutes of slack for rounding before a duration counts as too long.
    public static let minuteSlack = 2

    /// The first problem with `reply`, or `nil` when it passes.
    /// - Parameters:
    ///   - sent: the data that was sent (the request's messages).
    ///   - recordedMinutes: the most minutes the reply may claim, or `nil`
    ///     to skip that check.
    public static func problem(in reply: String, sent: String, recordedMinutes: Int?) -> Problem? {
        let lowered = reply.lowercased()
        if markers.contains(where: { lowered.contains($0) }) { return .redactionMarker }
        let known = sent.lowercased()
        if dottedNames(in: reply).contains(where: { !known.contains($0) }) { return .unknownName }
        if let recordedMinutes, let claimed = claimedMinutes(in: reply).max(),
           claimed > Double(recordedMinutes + minuteSlack) {
            return .tooManyMinutes
        }
        return nil
    }

    /// The text of every message in `request`, the data a reply may name.
    public static func sentText(of request: AIRequest) -> String {
        request.messages.map(\.text).joined(separator: "\n")
    }

    private static let markers = [OCRRedaction.card, OCRRedaction.code, OCRRedaction.secret, OCRRedaction.longLine]
        .map { $0.lowercased() }

    /// Lowercased dotted names whose last part has at least two letters
    /// (so `e.g.`, `3.5` and `v1.2` are not names).
    static func dottedNames(in text: String) -> [String] {
        matches(of: dottedName, in: text).compactMap { match in
            let name = match.lowercased()
            guard let last = name.split(separator: ".").last,
                  last.filter(\.isLetter).count >= 2 else { return nil }
            return name
        }
    }

    /// Every duration stated in digits, in minutes ("90 minutes", "1.5 hours", "2 h").
    static func claimedMinutes(in text: String) -> [Double] {
        let range = NSRange(text.startIndex..., in: text)
        return duration.matches(in: text, range: range).compactMap { match in
            guard let numberRange = Range(match.range(at: 1), in: text),
                  let unitRange = Range(match.range(at: 2), in: text),
                  let number = Double(text[numberRange]) else { return nil }
            return text[unitRange].lowercased().hasPrefix("h") ? number * 60 : number
        }
    }

    private static func matches(of expression: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    // `NSRegularExpression` is immutable and safe to share once created.
    nonisolated(unsafe) private static let dottedName = regex(#"[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)+"#)
    nonisolated(unsafe) private static let duration = regex(#"(?i)(\d+(?:\.\d+)?)\s*(minutes?|mins?|hours?|hrs?|h)\b"#)

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("invalid grounding pattern")
        }
    }
}
