import Foundation

/// Redacts likely secrets and URL queries from OCR text before it is stored
/// (#109) and, later, before it is used as summarisation input. Pure,
/// `Sendable`, deterministic; works line by line, as OCR reports text.
///
/// What it catches (see docs/PRIVACY.md, "OCR text"):
/// - URLs: query strings, fragments, `;` path parameters and user names and
///   passwords before `@` are removed, and with ``URLRedaction/hostOnly`` the
///   path too (also of bare `host.tld/path` forms), like stored URLs. Applies to
///   `scheme://…`, `www.…` and bare `host.tld/path?…` forms.
/// - Lines longer than ``maxLineLength`` are replaced whole by `[long line]`
///   (fail closed; also bounds the pattern work per line).
/// - Card numbers: 13 to 19 digits, optionally grouped by single spaces or
///   dashes, that pass the Luhn check, become `[card]`.
/// - One-time codes: 4 to 8 digit numbers (also `123 456` / `123-456`) on a
///   line that mentions a code, verification, OTP, passcode, PIN or 2FA,
///   become `[code]`.
/// - Well-known API key and token formats (AWS, GitHub, Slack, Stripe,
///   Anthropic/OpenAI-style `sk-`, Google API keys, JWTs, `Bearer` tokens,
///   PEM private key headers and base64 body lines of 60+ characters) and
///   `password:`/`token=`-style assignments (also `DB_PASSWORD=`,
///   `"api_key":`) become `[secret]`.
///
/// It is a heuristic: secrets in other formats, split across lines, or
/// misread by OCR are not caught.
public enum OCRRedaction {
    public static let card = "[card]"
    public static let code = "[code]"
    public static let secret = "[secret]"
    public static let longLine = "[long line]"
    /// Longer OCR lines (in UTF-16 units) are not kept.
    public static let maxLineLength = 1_000

    /// Each line redacted.
    public static func redact(lines: [String], urls: URLRedaction = .keepPath) -> [String] {
        lines.map { redact(line: $0, urls: urls) }
    }

    /// One line with every rule applied.
    public static func redact(line: String, urls: URLRedaction = .keepPath) -> String {
        guard line.utf16.count <= maxLineLength else { return longLine }
        var text = line
        // URLs first, so a `?token=…` query goes with the query.
        text = replace(Patterns.urlCredentials, in: text) { match in match[1] }
        text = replace(Patterns.urlQuery, in: text) { match in match[1] }
        text = replace(Patterns.bareURLQuery, in: text) { match in match[1] }
        if urls == .hostOnly {
            text = replace(Patterns.urlPath, in: text) { match in match[1] + "/" }
            text = replace(Patterns.bareURLPath, in: text) { match in match[1] + "/" }
        }
        text = replace(Patterns.pemBody, in: text) { _ in secret }
        text = replace(Patterns.privateKey, in: text) { _ in secret }
        // Token formats before assignments, so `token: Bearer …` loses the token.
        for pattern in Patterns.tokens {
            text = replace(pattern, in: text) { _ in secret }
        }
        text = replace(Patterns.assignment, in: text) { match in "\(match[1]): \(secret)" }
        text = replace(Patterns.cardNumber, in: text) { match in
            luhnValid(match[0].filter(\.isNumber)) ? card : match[0]
        }
        if firstMatch(Patterns.codeKeyword, in: text) {
            text = replace(Patterns.codeNumber, in: text) { _ in code }
        }
        return text
    }

    /// Whether `digits` (ASCII digits only) passes the Luhn checksum.
    public static func luhnValid(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, (13...19).contains(values.count) else { return false }
        var sum = 0
        for (index, value) in values.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = value * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += value
            }
        }
        return sum % 10 == 0
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Replaces every match of `regex` with `replacement(groups)`, where
    /// `groups[0]` is the whole match and missing groups are empty.
    private static func replace(
        _ regex: NSRegularExpression, in text: String, with replacement: ([String]) -> String
    ) -> String {
        let source = text as NSString
        var result = text
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: source.length))
        for match in matches.reversed() {
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : source.substring(with: range)
            }
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: replacement(groups))
        }
        return result
    }
}

/// The compiled patterns. `NSRegularExpression` is immutable and safe to
/// share across threads once created.
private enum Patterns {
    nonisolated(unsafe) static let privateKey = regex(#"-----BEGIN [A-Z ]*PRIVATE KEY-----"#)
    /// A key ending in a secret-like word, with any identifier prefix
    /// (`DB_PASSWORD`, `aws_secret_access_key`) and an optional closing quote
    /// (`"password":`), then `:` or `=` and the value.
    nonisolated(unsafe) static let assignment = regex(
        #"(?i)(?<![A-Za-z0-9_-])([A-Za-z0-9_-]*?(?:password|passwd|pwd|secret|token|api[_-]?key"#
            + #"|access[_-]?key|(?:secret|private)[_-]?key(?:[_-]?base)?)["']?)\s*(?:=>|:=|[:=])\s*\S+"#
    )
    nonisolated(unsafe) static let tokens: [NSRegularExpression] = [
        #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{22,}"#,
        #"\bxox[abposr]-[A-Za-z0-9-]{10,}"#,
        #"\b(?:sk|rk|pk)_(?:live|test)_[A-Za-z0-9]{16,}"#,
        #"\bsk-[A-Za-z0-9_-]{20,}"#,
        #"\bAIza[0-9A-Za-z_-]{35}"#,
        #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
        #"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{16,}"#
    ].map(regex)
    nonisolated(unsafe) static let urlCredentials = regex(#"(?i)(\b[a-z][a-z0-9+.-]*://)[^\s/]*@"#)
    nonisolated(unsafe) static let urlQuery = regex(#"(?i)(\b(?:[a-z][a-z0-9+.-]*://|www\.)[^\s?#;]*)[?#;]\S*"#)
    nonisolated(unsafe) static let bareURLQuery = regex(
        #"(?i)((?<![\w.-])[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}(?::\d+)?/[^\s?#;]*)[?#;]\S*"#
    )
    /// `scheme://host[:port]` or `www.host`, then the path to drop.
    nonisolated(unsafe) static let urlPath = regex(#"(?i)(\b(?:[a-z][a-z0-9+.-]*://|www\.)[^\s/]+)/\S*"#)
    /// A bare `host.tld[:port]` (as Chrome's address bar shows it), then the path to drop.
    nonisolated(unsafe) static let bareURLPath = regex(
        #"(?i)((?<![\w.@/-])[a-z0-9-]+(?:\.[a-z0-9-]+)*\.[a-z]{2,}(?::\d+)?)/\S*"#
    )
    nonisolated(unsafe) static let pemBody = regex(#"^[A-Za-z0-9+/]{60,}={0,2}$"#)
    nonisolated(unsafe) static let cardNumber = regex(#"(?<![\d-])\d(?:[ -]?\d){12,18}(?![\d-])"#)
    nonisolated(unsafe) static let codeKeyword = regex(
        #"(?i)\b(?:code|codes|verification|verify|otp|passcode|pin|2fa|one[- ]time|security code)\b"#
    )
    /// Not part of a longer number, decimal, time or version; sentence
    /// punctuation after it, and a letter prefix such as `G-`, are fine.
    nonisolated(unsafe) static let codeNumber = regex(
        #"(?<!\d)(?<!\d[.,:/-])(?:\d{3}[ -]\d{3}|\d{4,8})(?!\d|[.,:/-]\d)"#
    )

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("invalid redaction pattern")
        }
    }
}
