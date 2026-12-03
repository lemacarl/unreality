import Foundation
import Testing
import UnrealityCore

@Suite("Blocklist")
struct BlocklistTests {
    @Test("bundle IDs match exactly and case-insensitively")
    func exactBundleIDs() {
        let list = Blocklist(bundleIDPatterns: ["com.Example.Vault"])
        #expect(list.excludes(bundleID: "com.example.vault"))
        #expect(list.excludes(bundleID: "COM.EXAMPLE.VAULT"))
        #expect(!list.excludes(bundleID: "com.example.vault2"))
        #expect(!list.excludes(bundleID: "com.example"))
    }

    @Test("a .* pattern matches the prefix and identifiers under it only")
    func prefixBundleIDs() {
        let list = Blocklist(bundleIDPatterns: ["com.example.*"])
        #expect(list.excludes(bundleID: "com.example"))
        #expect(list.excludes(bundleID: "com.example.app"))
        #expect(list.excludes(bundleID: "com.example.app.helper"))
        #expect(!list.excludes(bundleID: "com.examples.app"))
        #expect(!list.excludes(bundleID: "org.example.app"))
    }

    @Test("domains match the host and its subdomains only")
    func domains() {
        let list = Blocklist(domains: ["example.com"])
        #expect(list.excludes(host: "example.com"))
        #expect(list.excludes(host: "www.example.com"))
        #expect(list.excludes(host: "a.b.EXAMPLE.com."))
        #expect(!list.excludes(host: "notexample.com"))
        #expect(!list.excludes(host: "example.com.evil.test"))
        #expect(!list.excludes(host: ""))
    }

    @Test("domain entries are normalised", arguments: [
        "Example.com", " example.com ", "*.example.com", ".example.com", "example.com.",
        "https://example.com/login?x=1", "example.com:8443", "user@example.com",
        // #212: a URL in the query or fragment is not the entry's scheme and host.
        "example.com/login?next=https://other.test/", "example.com#https://other.test",
        "example.com?a=b@other.test", "HTTPS://example.com", "git+ssh://example.com/x"
    ])
    func domainNormalisation(_ entry: String) {
        #expect(Blocklist(domains: [entry]).domains == ["example.com"])
    }

    @Test("empty, whitespace and invalid entries are ignored")
    func emptyEntries() {
        let list = Blocklist(bundleIDPatterns: ["", "  ", ".*", "*", "com.*.app", "*.example", "com.ex*.*"],
                             domains: ["", " ", "*.", "https://", "exa mple.com", "[::1", "*", "com.*", "a.*.b",
                                       "*.com", "com", "localhost", ".com", "ch%zzse.com", "ch%2Fase.com",
                                       // #212: browsers read `\` as `/`; wrapped URLs are not unwrapped.
                                       "https://bank.com\\@other.com/", "bank.com\\@other.com",
                                       "view-source:https://bank.com/x", "blob:https://bank.com/id"])
        #expect(list == .empty)
        #expect(!list.excludes(bundleID: ""))
        #expect(!list.excludes(bundleID: "*"))
        #expect(!list.excludes(bundleID: "com.example.app"))
    }

    @Test("IPv6 entries keep the whole address", arguments: ["[::1]", "::1", "[::1]:8080", "http://[::1]:80/x"])
    func ipv6Entries(_ entry: String) {
        let list = Blocklist(domains: [entry])
        #expect(list.domains == ["[::1]"])
        #expect(list.excludes(host: "[::1]"))
        #expect(list.excludes(host: "::1"))
        #expect(!list.excludes(host: "[::2]"))
    }

    @Test("percent-encoded entries and hosts are decoded", arguments: [
        "%63hase.com", "ch%61se.com", "%43HASE.COM", "chase%2Ecom"
    ])
    func percentEncoded(_ value: String) {
        #expect(Blocklist(domains: [value]).domains == ["chase.com"])
        #expect(Blocklist(domains: ["chase.com"]).excludes(host: value))
    }

    @Test("hosts that are not valid fail closed", arguments: [
        "chase.com:443", "example.com:80", "ch%zzse.com", "ch%2Fase.com", "a@b.com", "exa mple.com", "ch%00ase.com"
    ])
    func invalidHostsFailClosed(_ host: String) {
        #expect(Blocklist.empty.excludes(host: host))
    }

    @Test("brackets must hold an IPv6 address", arguments: [
        "[chase.com]", "[%3A%3A1]", "[]", "[1.2.3.4]", "[::1%25]", "[::1%25en 0]", "[::1%en0]",
        "[1:2:3:4:5:6:7:8:9]", "[1:2:3:4:5:6:7]", "[1::2::3]", "[12345::]", "[:1::]", "[::1:]",
        "[::1.2.3.256]", "[::01.2.3.4]", "[::1.2.3]", "[1.2.3.4::]", "[1:2:3:4:5:6:7::1.2.3.4]",
        "[\u{FF46}e80::1]", "[::g]", "[::1"
    ])
    func invalidBracketedHosts(_ host: String) {
        #expect(Blocklist.empty.excludes(host: host))
        #expect(Blocklist(domains: [host]) == .empty)
    }

    @Test("valid IPv6 addresses are accepted", arguments: [
        "[::]", "[::1]", "[1::]", "[2001:DB8::1]", "[1:2:3:4:5:6:7:8]", "[1:2:3:4:5:6::8]",
        "[::ffff:192.0.2.1]", "[64:ff9b::0.0.0.0]", "[1:2:3:4:5:6:1.2.3.4]", "[fe80::1%25en0]", "2001:db8::1"
    ])
    func validIPv6Hosts(_ host: String) {
        #expect(!Blocklist.empty.excludes(host: host))
        #expect(Blocklist(domains: [host]).excludes(host: host))
    }

    @Test("double-encoded hosts fail closed and are not valid entries", arguments: [
        "ch%2561se.com", "%2563hase.com", "chase%252Ecom", "ch%25zzse.com"
    ])
    func doubleEncoded(_ host: String) {
        #expect(Blocklist.empty.excludes(host: host))
        #expect(Blocklist(domains: [host]) == .empty)
    }

    @Test("fullwidth letters and ideographic or fullwidth full stops map as in browsers", arguments: [
        "chase\u{3002}com", "chase\u{FF0E}com", "chase\u{FF61}com", "chase%E3%80%82com", "chase%EF%BC%8Ecom",
        "chase%EF%BD%A1com", "\u{FF43}\u{FF48}\u{FF41}\u{FF53}\u{FF45}.com", "%EF%BD%83hase.com",
        "CHASE\u{3002}COM\u{3002}"
    ])
    func idnaSeparators(_ value: String) {
        #expect(Blocklist(domains: [value]).domains == ["chase.com"])
        #expect(Blocklist(domains: ["chase.com"]).excludes(host: value))
        #expect(Blocklist(domains: ["chase.com"]).excludes(host: "www." + value))
    }

    @Test("fullwidth forbidden characters and invisible code points fail closed", arguments: [
        "chase.com\u{FF0F}x", "a\u{FF20}chase.com", "chase.com\u{FF1A}443", "ch\u{FF05}61se.com",
        "cha\u{FE0F}se.com", "cha%EF%B8%8Fse.com", "cha\u{034F}se.com", "cha\u{200B}se.com", "cha\u{00AD}se.com",
        "%3A%3A1", "\u{FF1A}\u{FF1A}1"
    ])
    func fullwidthForbidden(_ host: String) {
        #expect(Blocklist.empty.excludes(host: host))
    }

    @Test("an IPv6 host with a zone ID is accepted as is")
    func zoneID() {
        #expect(!Blocklist(domains: ["example.com"]).excludes(host: "[fe80::1%25en0]"))
        #expect(!Blocklist.empty.excludes(host: ""))
    }

    @Test("IDN entries and hosts compare in punycode form")
    func idn() {
        #expect(Blocklist(domains: ["bücher.de"]).domains == ["xn--bcher-kva.de"])
        #expect(Blocklist(domains: ["XN--BCHER-KVA.DE"]).domains == ["xn--bcher-kva.de"])
        let list = Blocklist(domains: ["xn--bcher-kva.de"])
        #expect(list.excludes(host: "bücher.de"))
        #expect(list.excludes(host: "www.BÜCHER.de"))
        #expect(list.excludes(host: "xn--bcher-kva.de"))
        #expect(!list.excludes(host: "bucher.de"))
    }

    @Test("union adds user entries to the defaults")
    func union() {
        let user = Blocklist(bundleIDPatterns: ["com.example.bank"], domains: ["bank.example"])
        let merged = Blocklist.defaults.union(user)
        #expect(merged.excludes(bundleID: "com.example.bank"))
        #expect(merged.excludes(host: "online.bank.example"))
        #expect(merged.excludes(bundleID: "com.1password.1password"))
        #expect(merged.excludes(host: "web.whatsapp.com"))
        #expect(!Blocklist.defaults.excludes(bundleID: "com.example.bank"))
    }

    @Test("defaults cover password managers, messaging and banking")
    func defaults() {
        let list = Blocklist.defaults
        for id in ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
                   "com.apple.keychainaccess", "com.apple.Passwords", "com.apple.MobileSMS",
                   "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop"] {
            #expect(list.excludes(bundleID: id), "\(id)")
        }
        for host in ["my.1password.com", "vault.bitwarden.com", "www.paypal.com", "secure.chase.com",
                     "web.telegram.org", "www.messenger.com"] {
            #expect(list.excludes(host: host), "\(host)")
        }
        for id in ["com.apple.Safari", "com.apple.dt.Xcode", "com.example.editor"] {
            #expect(!list.excludes(bundleID: id), "\(id)")
        }
        #expect(!list.excludes(host: "example.com"))
    }

    @Test("every default entry is listed in its category")
    func defaultsMatchCategories() {
        let expected = Blocklist(
            bundleIDPatterns: DefaultExclusions.passwordManagerApps + DefaultExclusions.messagingApps
                + DefaultExclusions.mailApps,
            domains: DefaultExclusions.passwordManagerSites + DefaultExclusions.messagingSites
                + DefaultExclusions.mailSites
                + DefaultExclusions.bankingSites
        )
        #expect(Blocklist.defaults == expected)
        #expect(!DefaultExclusions.bankingSites.isEmpty)
        // Every default entry is valid (none silently ignored).
        let all = DefaultExclusions.allBundleIDPatterns
        #expect(Blocklist.defaults.bundleIDs.count + Blocklist.defaults.bundleIDPrefixes.count == Set(all).count)
        #expect(Blocklist.defaults.domains.count == Set(DefaultExclusions.allDomains).count)
    }

    @Test("docs/PRIVACY.md lists exactly the default exclusions")
    func defaultsMatchPrivacyDoc() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let doc = try String(contentsOf: root.appending(path: "docs/PRIVACY.md"), encoding: .utf8)
        let start = try #require(doc.range(of: "### Default exclusions\n"))
        let section = doc[start.upperBound...]
        let end = section.range(of: "\n#")?.lowerBound ?? section.endIndex
        let rows = section[..<end].split(separator: "\n").filter { $0.hasPrefix("|") && !$0.hasPrefix("|---") }
        var listed: [String] = []
        for row in rows.dropFirst() { // header row
            listed += row.matches(of: /`([^`]+)`/).map { String($0.output.1) }
        }
        let expected = DefaultExclusions.allBundleIDPatterns + DefaultExclusions.allDomains
        #expect(Set(listed) == Set(expected))
        #expect(listed.count == expected.count, "no entry listed twice")
    }

    @Test("mail apps are excluded by default")
    func mailDefaults() {
        #expect(Blocklist.defaults.excludes(bundleID: "com.apple.mail"))
        #expect(Blocklist.defaults.excludes(bundleID: "com.microsoft.Outlook"))
        for host in ["mail.google.com", "outlook.live.com", "outlook.office365.com", "mail.proton.me"] {
            #expect(Blocklist.defaults.excludes(host: host), "\(host)")
        }
        for id in ["com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary"] {
            #expect(Blocklist.defaults.excludes(bundleID: id), "\(id)")
        }
    }
}
