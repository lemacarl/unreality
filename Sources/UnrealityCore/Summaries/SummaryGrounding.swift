import Foundation

/// Honesty guardrails for summaries (#38): deterministic checks, run on the
/// Mac, that keep a reply which names or claims more than was sent from
/// being stored as a summary. They cannot prove a summary true (a reply can
/// still misread the data or invent a task without naming anything); they
/// catch the kinds of invention that can be checked without a model:
/// - a redaction marker repeated from the data (the prompt forbids it);
/// - a dotted name (a site, domain, file or bundle ID, such as `github.com`
///   or `Package.swift`) or a `#123` ticket number that the sent data does
///   not contain. A name counts as sent when it equals a dotted name in the
///   data, is a domain that a sent host ends with (`apple.com` for
///   `developer.apple.com`), is the start of a sent bundle ID read backwards
///   (`zoom.us` for `us.zoom.xos`, but also `apple.com` for any
///   `com.apple.*` app), or is `<name>.app` for a sent bundle ID ending in
///   that name;
/// - a duration in digits longer than the limit (``DurationLimit``).
///   Durations quoted from the data ("last 24 hours" in a title) and ones
///   after "next" or "every" are not claims.
///
/// A reply that fails is final for that text (``HourlySummaryGap/ungrounded(_:)``):
/// sending the same data again would cost another call for the same risk.
public enum SummaryGrounding {
    /// Why a reply is not stored.
    public enum Problem: String, Sendable, Equatable, CaseIterable {
        case redactionMarker
        case unknownName
        case tooManyMinutes
    }

    /// The longest durations a reply may state.
    public struct DurationLimit: Sendable, Equatable {
        /// App and web minutes. A claim up to this, rounded up to the next
        /// 5 minutes, plus ``minuteSlack`` passes.
        public let activeMinutes: Int
        /// Idle minutes, which the data states; a claim within
        /// ``minuteSlack`` of it passes. `nil` when not sent.
        public let idleMinutes: Int?

        public init(activeMinutes: Int, idleMinutes: Int?) {
            self.activeMinutes = activeMinutes
            self.idleMinutes = idleMinutes
        }

        func allows(_ minutes: Double) -> Bool {
            let rounded = (activeMinutes + 4) / 5 * 5
            if minutes <= Double(rounded + minuteSlack) { return true }
            guard let idleMinutes else { return false }
            return abs(minutes - Double(idleMinutes)) <= Double(minuteSlack)
        }
    }

    /// Minutes of slack for model rounding.
    public static let minuteSlack = 2

    /// The first problem with `reply`, or `nil` when it passes.
    /// - Parameters:
    ///   - sent: the data that was sent (the request's messages).
    ///   - limit: the durations the reply may state, or `nil` to skip that check.
    public static func problem(in reply: String, sent: String, limit: DurationLimit?) -> Problem? {
        let lowered = reply.lowercased()
        if markers.contains(where: { lowered.contains($0) }) { return .redactionMarker }
        let known = Set(matches(of: dottedName, in: sent).map { $0.lowercased() })
        if dottedNames(in: reply).contains(where: { !isKnown($0, in: known) }) { return .unknownName }
        let tickets = Set(matches(of: ticket, in: sent))
        if matches(of: ticket, in: reply).contains(where: { !tickets.contains($0) }) { return .unknownName }
        if let limit, claimedMinutes(in: reply, sent: sent).contains(where: { !limit.allows($0) }) {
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

    private static func isKnown(_ name: String, in known: Set<String>) -> Bool {
        if known.contains(name) { return true }
        // "Terminal.app" for a sent com.apple.Terminal.
        let app = String(name.dropLast(4))
        if name.hasSuffix(".app"), !app.isEmpty, app.firstIndex(of: ".") == nil,
           known.contains(where: { $0.split(separator: ".").last.map(String.init) == app }) {
            return true
        }
        let reversed = name.split(separator: ".").reversed().joined(separator: ".")
        return known.contains { $0.hasSuffix("." + name) || $0 == reversed || $0.hasPrefix(reversed + ".") }
    }

    /// Lowercased dotted names whose last part starts with a letter and has
    /// at least two (so `e.g.`, `3.5`, `v1.2`, `2.5GB` and `10.30am` are
    /// not names).
    static func dottedNames(in text: String) -> [String] {
        matches(of: dottedName, in: text).compactMap { match in
            let name = match.lowercased()
            guard let last = name.split(separator: ".").last, last.first?.isLetter == true,
                  last.filter(\.isLetter).count >= 2 else { return nil }
            return name
        }
    }

    /// Every duration stated as a claim in digits, in minutes ("90 minutes",
    /// "1.5 hours", "2 h"); not one quoted from `sent` or after "next" or
    /// "every".
    static func claimedMinutes(in text: String, sent: String = "") -> [Double] {
        let quoted = sent.lowercased()
        let range = NSRange(text.startIndex..., in: text)
        return duration.matches(in: text, range: range).compactMap { match in
            guard match.range(at: 1).location == NSNotFound,
                  let claimRange = Range(match.range(at: 2), in: text),
                  let numberRange = Range(match.range(at: 3), in: text),
                  let unitRange = Range(match.range(at: 4), in: text),
                  let number = Double(text[numberRange]) else { return nil }
            if !quoted.isEmpty, quoted.contains(text[claimRange].lowercased()) { return nil }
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
    private static let dottedName = regex(#"[\p{L}\p{N}_-]+(?:\.[\p{L}\p{N}_-]+)+"#)
    private static let ticket = regex(#"#\d+\b"#)
    private static let duration = regex(
        #"(?i)(\b(?:next|every)\s+)?((\d+(?:\.\d+)?)\s*(minutes?|mins?|hours?|hrs?|h)\b)"#
    )

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("invalid grounding pattern")
        }
    }
}
