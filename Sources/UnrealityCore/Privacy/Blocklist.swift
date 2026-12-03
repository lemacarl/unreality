import Foundation

/// Apps and sites whose activity must never be stored.
///
/// - **Bundle ID patterns** match a frontmost app's bundle identifier
///   case-insensitively: exactly, or, when the pattern ends in `.*`, the
///   prefix itself and every identifier under it (`com.example.*` matches
///   `com.example` and `com.example.app`, not `com.examples`). Any other `*`
///   (including a bare `*`) makes the pattern invalid, and it is ignored.
/// - **Domains** match a URL's host and every subdomain of it (`example.com`
///   matches `example.com` and `www.example.com`, not `notexample.com`).
///   A leading `*.` or `.`, a scheme, user info, a port and a path are
///   ignored, so `https://www.example.com/login` is the entry
///   `www.example.com`. Entries and hosts are compared in one canonical
///   form: percent escapes decoded once, NFKC-mapped (so fullwidth letters
///   become ASCII) with ideographic full stops as `.` (a subset of the
///   UTS 46 mapping browsers apply), lowercase
///   ASCII (internationalised names as punycode, so `bücher.de` and
///   `xn--bcher-kva.de` are the same entry) without a trailing dot, and
///   IPv6 addresses in brackets (`[::1]`; anything else in brackets is not
///   a valid host). An entry with a `*` other than a leading `*.`, or with a
///   single label (`com`, `localhost`, also from `*.com`), is invalid.
///   IP-literal entries are not normalised further (`[0:0:0:0:0:0:0:1]`
///   does not match `[::1]`).
///
/// Empty or invalid entries are ignored. The defaults (``defaults``, listed
/// in docs/PRIVACY.md) are extended with the user's own entries via
/// ``union(_:)``; ``UserBlocklist/effectiveBlocklist`` builds the list the
/// filter applies, including defaults the user switched off (#42).
public struct Blocklist: Sendable, Equatable {
    /// Exact bundle identifiers, lowercased.
    public let bundleIDs: Set<String>
    /// Bundle identifier prefixes from `.*` patterns, lowercased, without the `.*`.
    public let bundleIDPrefixes: Set<String>
    /// Domains in canonical form (see the type's documentation).
    public let domains: Set<String>

    /// An empty blocklist.
    public static let empty = Blocklist()

    public init(bundleIDPatterns: some Sequence<String> = [String](), domains: some Sequence<String> = [String]()) {
        var exact = Set<String>()
        var prefixes = Set<String>()
        for pattern in bundleIDPatterns {
            let normalised = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalised.hasSuffix(".*") {
                let prefix = String(normalised.dropLast(2))
                if !prefix.isEmpty, !prefix.contains("*") { prefixes.insert(prefix) }
            } else if !normalised.isEmpty, !normalised.contains("*") {
                exact.insert(normalised)
            }
        }
        bundleIDs = exact
        bundleIDPrefixes = prefixes
        self.domains = Set(domains.compactMap(Self.normaliseDomain))
    }

    /// Entries of both lists.
    public func union(_ other: Blocklist) -> Blocklist {
        Blocklist(
            bundleIDs: bundleIDs.union(other.bundleIDs),
            bundleIDPrefixes: bundleIDPrefixes.union(other.bundleIDPrefixes),
            domains: domains.union(other.domains)
        )
    }

    /// Whether activity in the app with `bundleID` must be dropped.
    public func excludes(bundleID: String) -> Bool {
        let id = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if bundleIDs.contains(id) { return true }
        return bundleIDPrefixes.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Whether activity on `host` must be dropped. `host` is a URL's host
    /// without a port (Unicode, punycode or percent-encoded). A non-empty
    /// host that is not a valid host (for example one with a port) is
    /// treated as excluded: fail closed.
    public func excludes(host: String) -> Bool {
        if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        guard let host = Self.canonicalHost(host) else { return true }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private init(bundleIDs: Set<String>, bundleIDPrefixes: Set<String>, domains: Set<String>) {
        self.bundleIDs = bundleIDs
        self.bundleIDPrefixes = bundleIDPrefixes
        self.domains = domains
    }

    /// Code points that can never appear in a decoded host (the WHATWG
    /// forbidden host code points, plus `*`); `:` is handled separately.
    private static let forbiddenHostCharacters = CharacterSet(charactersIn: "\u{0}#%/<>?@[\\]^|*")
        .union(.whitespacesAndNewlines)
        .union(.controlCharacters)
        .union(.illegalCharacters)

    /// RFC 6874 zone ID characters (unreserved).
    private static let zoneIDCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Lowercase ASCII (punycode) host without trailing dots, IPv6 in
    /// brackets; `nil` when `host` is empty or not a valid host.
    ///
    /// Percent escapes are decoded once (as browsers do: `ch%61se.com` is
    /// `chase.com`), then NFKC-mapped (fullwidth letters become ASCII) and
    /// the ideographic and fullwidth full stops become `.`: the parts of
    /// browsers' UTS 46 mapping that change which site a name is. A host whose escapes do not decode, or that
    /// decodes to a forbidden code point (a `%` left by double encoding,
    /// say), a default-ignorable code point (a variation selector) or a `:`
    /// (a port), is not valid. Something in brackets must be
    /// an IPv6 address, optionally with a `%25` zone ID; it is not decoded.
    static func canonicalHost(_ host: String) -> String? {
        var host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("[") {
            guard host.hasSuffix("]"), host.count > 2, isIPv6Literal(host.dropFirst().dropLast()) else { return nil }
            return host.lowercased()
        }
        if host.contains(":") {
            // A bare IPv6 address, taken as it is (not decoded or mapped, like
            // one in brackets); anything else with a `:` (a port) is invalid.
            guard isIPv6Address(Substring(host)) else { return nil }
            return "[\(host.lowercased())]"
        }
        guard let decoded = host.removingPercentEncoding else { return nil }
        host = String(String.UnicodeScalarView(
            decoded.precomposedStringWithCompatibilityMapping.unicodeScalars.map(mapLabelSeparator)
        ))
        // Default-ignorable code points (variation selectors, joiners) are
        // removed by browsers' mapping but not by NFKC: fail closed on them.
        // A `:` that only appears after decoding or mapping is invalid too.
        guard host.unicodeScalars.allSatisfy({
            !forbiddenHostCharacters.contains($0) && !$0.properties.isDefaultIgnorableCodePoint && $0 != ":"
        }) else { return nil }
        host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, let encoded = URLComponents(string: "https://\(host)/")?.encodedHost,
              !encoded.isEmpty, !encoded.contains("%")
        else { return nil }
        return encoded.lowercased()
    }

    /// The ideographic full stop and its halfwidth form are label
    /// separators in internationalised names (UTS 46), like `.`.
    private static func mapLabelSeparator(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        scalar == "\u{3002}" || scalar == "\u{FF61}" || scalar == "\u{FF0E}" ? "." : scalar
    }

    /// The inside of `[...]`: an IPv6 address, optionally followed by a
    /// zone ID (`fe80::1%25en0`).
    private static func isIPv6Literal(_ text: Substring) -> Bool {
        guard let zone = text.range(of: "%25") else { return isIPv6Address(text) }
        let zoneID = text[zone.upperBound...]
        return !zoneID.isEmpty && zoneID.unicodeScalars.allSatisfy(zoneIDCharacters.contains)
            && isIPv6Address(text[..<zone.lowerBound])
    }

    /// RFC 4291 text form: eight groups of 1-4 hex digits, at most one `::`
    /// standing for one or more zero groups, and optionally a dotted IPv4
    /// address as the last two groups.
    private static func isIPv6Address(_ text: Substring) -> Bool {
        let parts = text.components(separatedBy: "::")
        guard parts.count <= 2 else { return false }
        var groupCount = 0
        for (partIndex, part) in parts.enumerated() where !part.isEmpty {
            let groups = part.split(separator: ":", omittingEmptySubsequences: false)
            for (index, group) in groups.enumerated() {
                let isLast = partIndex == parts.count - 1 && index == groups.count - 1
                if (1...4).contains(group.count), group.unicodeScalars.allSatisfy(isASCIIHexDigit) {
                    groupCount += 1
                } else if isLast, isIPv4Address(group) {
                    groupCount += 2
                } else {
                    return false
                }
            }
        }
        return parts.count == 2 ? groupCount <= 7 : groupCount == 8
    }

    /// Four decimal numbers 0-255 without leading zeros, separated by `.`.
    private static func isIPv4Address(_ text: Substring) -> Bool {
        let octets = text.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { octet in
            (1...3).contains(octet.count) && octet.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
                && (octet.count == 1 || octet.first != "0") && (Int(octet) ?? 256) <= 255
        }
    }

    private static func isASCIIHexDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
    }

    private static let schemeLetters = CharacterSet(charactersIn: "a"..."z")
        .union(CharacterSet(charactersIn: "A"..."Z"))
    private static let schemeCharacters = schemeLetters.union(CharacterSet(charactersIn: "0123456789+.-"))

    /// `text` without a leading `scheme://` (#212). Only an RFC 3986 scheme
    /// (an ASCII letter, then letters, digits, `+`, `.` or `-`) is removed:
    /// in `bank.com/login?next=https://other.com` the `://` belongs to the
    /// query, and the entry is `bank.com`, not `other.com`.
    static func removingScheme(_ text: String) -> String {
        guard let separator = text.range(of: "://") else { return text }
        let scheme = text[..<separator.lowerBound]
        guard let first = scheme.unicodeScalars.first, schemeLetters.contains(first),
              scheme.unicodeScalars.allSatisfy(schemeCharacters.contains)
        else { return text }
        return String(text[separator.upperBound...])
    }

    private static func normaliseDomain(_ entry: String) -> String? {
        var domain = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        domain = removingScheme(domain)
        // Browsers read `\` before the query as `/`, so `bank.com\@other.com`
        // is bank.com to them but other.com here: fail closed, as
        // URLRedaction does for visited URLs.
        if domain.prefix(while: { !"?#".contains($0) }).contains("\\") { return nil }
        if let end = domain.firstIndex(where: { "/?#".contains($0) }) { domain = String(domain[..<end]) }
        if let atSign = domain.lastIndex(of: "@") { domain = String(domain[domain.index(after: atSign)...]) }
        if domain.hasPrefix("[") {
            // IPv6 literal, possibly followed by a port: keep through `]`.
            guard let close = domain.firstIndex(of: "]") else { return nil }
            domain = String(domain[...close])
        } else if domain.filter({ $0 == ":" }).count == 1, let colon = domain.firstIndex(of: ":") {
            domain = String(domain[..<colon]) // host:port
        }
        if domain.hasPrefix("*.") { domain.removeFirst(2) }
        while domain.hasPrefix(".") { domain.removeFirst() }
        // Any other `*` is invalid (`*`, `com.*`, `a.*.b`), and so is a
        // single label (`com`, `localhost`), which would exclude a whole
        // top-level domain; IPv6 literals are the exception.
        guard !domain.contains("*"), let canonical = canonicalHost(domain),
              canonical.hasPrefix("[") || canonical.contains(".")
        else { return nil }
        return canonical
    }
}

extension Blocklist {
    /// Built-in exclusions, applied unless the user switches them off (#42).
    /// Keep in sync with docs/PRIVACY.md, "Default exclusions" (a test
    /// compares them).
    public static let defaults = Blocklist(
        bundleIDPatterns: DefaultExclusions.allBundleIDPatterns,
        domains: DefaultExclusions.allDomains
    )
}

/// The default exclusion lists by category. Best effort: bundle IDs change
/// between app versions, and banking is mostly done on the web, so banking
/// is covered by domains (some large banks and payment services); users add
/// their own bank's app and site.
public enum DefaultExclusions {
    public static let passwordManagerApps = [
        "com.1password.*", // 1Password 8
        "com.agilebits.*", // 1Password 7 and earlier
        "com.bitwarden.*",
        "com.lastpass.*",
        "org.keepassxc.*",
        "in.sinew.*", // Enpass
        "me.proton.pass.*", // Proton Pass
        "com.nordsec.nordpass.*", // NordPass (unverified)
        "com.keepersecurity.*", // Keeper (unverified)
        "com.dashlane.*",
        "com.markmcguill.strongbox.*", // Strongbox (unverified)
        "com.hicknhacksoftware.MacPass",
        "com.apple.keychainaccess",
        "com.apple.Passwords" // macOS 15 Passwords app
    ]

    public static let messagingApps = [
        "com.apple.MobileSMS", // Messages
        "com.apple.FaceTime",
        "net.whatsapp.*",
        "desktop.WhatsApp", // older Electron WhatsApp
        "org.whispersystems.*", // Signal, including beta builds
        "ru.keepcoder.Telegram", // Telegram for macOS
        "com.tdesktop.Telegram", // Telegram Desktop
        "com.facebook.archon.*", // Messenger
        "com.hnc.Discord",
        "com.hnc.DiscordPTB",
        "com.hnc.DiscordCanary",
        "im.riot.app", // Element
        "com.wearezeta.zclient.mac", // Wire
        "ch.threema.*", // Threema (unverified)
        "com.viber.osx",
        "com.tencent.xinWeChat", // WeChat
        "jp.naver.line.mac", // LINE
        "com.automattic.beeper.*", // Beeper (unverified)
        "com.beeper.*" // Beeper (unverified)
    ]

    /// Window titles of mail apps are email subjects and senders.
    public static let mailApps = [
        "com.apple.mail",
        "com.microsoft.Outlook"
    ]

    /// Webmail hosts (titles are subjects and senders, as in mail apps).
    /// iCloud Mail is a path (`icloud.com/mail`) and cannot be matched.
    public static let mailSites = [
        "mail.google.com",
        "outlook.live.com",
        "outlook.office.com",
        "outlook.office365.com",
        "mail.yahoo.com",
        "mail.proton.me",
        "app.fastmail.com"
    ]

    public static let passwordManagerSites = [
        "1password.com", "1password.eu", "1password.ca",
        "bitwarden.com", "bitwarden.eu",
        "lastpass.com",
        "dashlane.com",
        "keepersecurity.com",
        "nordpass.com",
        "pass.proton.me",
        "passwords.google.com"
    ]

    public static let messagingSites = [
        "web.whatsapp.com",
        "web.telegram.org",
        "messenger.com",
        "messages.google.com",
        "discord.com",
        "app.element.io"
    ]

    public static let bankingSites = [
        "paypal.com", "venmo.com", "cash.app", "wise.com", "revolut.com", "monzo.com", "n26.com",
        "coinbase.com", "dashboard.stripe.com",
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "citibank.com", "capitalone.com",
        "usbank.com", "americanexpress.com", "schwab.com", "fidelity.com",
        "hsbc.com", "hsbc.co.uk", "hsbc.com.hk", "barclays.co.uk", "lloydsbank.com", "natwest.com"
    ]

    public static var allBundleIDPatterns: [String] { passwordManagerApps + messagingApps + mailApps }
    public static var allDomains: [String] { passwordManagerSites + messagingSites + mailSites + bankingSites }
}
