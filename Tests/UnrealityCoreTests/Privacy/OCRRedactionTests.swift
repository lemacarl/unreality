import Foundation
import Testing
import UnrealityCore

/// Fixtures are made-up values in well-known shapes, assembled from parts so
/// no complete token appears in the source. None is a real secret.
@Suite("OCR redaction (#109)")
struct OCRRedactionTests {
    private func redact(_ line: String) -> String { OCRRedaction.redact(line: line) }

    @Test("URL queries, fragments and credentials are removed", arguments: [
        ("Visit https://example.com/path?q=private#frag now", "Visit https://example.com/path now"),
        ("http://example.com/?token=abc", "http://example.com/"),
        ("https://user:pw@example.com/a", "https://example.com/a"),
        ("www.example.com/search?q=diagnosis", "www.example.com/search"),
        ("example.org/reset?key=12345", "example.org/reset"),
        ("https://example.com/page#section", "https://example.com/page"),
        ("https://example.com/app;jsessionid=ABC123", "https://example.com/app"),
        ("https://user:p@ss@example.com/a", "https://example.com/a"),
        ("example.com:8443/login?next=1", "example.com:8443/login")
    ])
    func urls(_ input: String, _ expected: String) {
        #expect(redact(input) == expected)
    }

    @Test("URLs without a query, and ordinary text, are unchanged", arguments: [
        "https://example.com/docs/page", "Meeting at 10:30 in room 4", "Is this right? Yes.",
        "Version 2.4.1 released", "Call +1 415 555 0100", "Total: 1,234.56", "2026-12-02"
    ])
    func unchanged(_ input: String) {
        #expect(redact(input) == input)
    }

    @Test("Luhn-valid card numbers are redacted, grouped or not", arguments: [
        ("Card 4111 1111 1111 1111 exp", "Card [card] exp"),
        ("4111-1111-1111-1111", "[card]"),
        ("5555555555554444", "[card]"),
        ("Amex 3782 822463 10005", "Amex [card]")
    ])
    func cards(_ input: String, _ expected: String) {
        #expect(redact(input) == expected)
    }

    @Test("numbers that fail the Luhn check or are too short are kept")
    func notCards() {
        #expect(redact("Order 4111111111111112") == "Order 4111111111111112")
        #expect(redact("Ref 123456789012") == "Ref 123456789012")
        #expect(!OCRRedaction.luhnValid("4111111111111112"))
        #expect(OCRRedaction.luhnValid("4111111111111111"))
        #expect(!OCRRedaction.luhnValid("12a4"))
    }

    @Test("one-time codes are redacted only next to a code keyword", arguments: [
        ("Your verification code is 482913", "Your verification code is [code]"),
        ("Enter code 482 913 to sign in", "Enter code [code] to sign in"),
        ("OTP: 9051", "OTP: [code]"),
        ("Your 2FA passcode: 12345678", "Your 2FA passcode: [code]"),
        ("Your verification code is 482913.", "Your verification code is [code]."),
        ("code: 482913, valid for 10 minutes", "code: [code], valid for 10 minutes"),
        ("G-482913 is your verification code.", "G-[code] is your verification code."),
        ("PIN 1234.", "PIN [code].")
    ])
    func codes(_ input: String, _ expected: String) {
        #expect(redact(input) == expected)
    }

    @Test("numbers without a code keyword, and times or versions beside one, are kept")
    func notCodes() {
        #expect(redact("Order 482913 shipped") == "Order 482913 shipped")
        #expect(redact("Code review at 10:30 for v1.2.3") == "Code review at 10:30 for v1.2.3")
    }

    @Test("well-known key and token formats are redacted")
    func tokens() {
        let fixtures = [
            "AKIA" + "ABCDEFGHIJKLMNOP",
            "ghp" + "_" + String(repeating: "a1B2", count: 9),
            "github" + "_pat_" + String(repeating: "Ab3_", count: 6),
            "xoxb" + "-" + "1234567890-abcdefghij",
            "sk" + "_live_" + String(repeating: "x9", count: 10),
            "sk" + "-ant-" + String(repeating: "q7", count: 15),
            "AIza" + String(repeating: "B", count: 35),
            "eyJ" + "hbGciOiJIUzI1" + ".eyJzdWIiOiIx" + ".c2lnbmF0dXJl"
        ]
        for token in fixtures {
            #expect(redact("key \(token) end") == "key [secret] end", "\(token.prefix(4))…")
        }
        #expect(redact("Authorization: Bearer " + String(repeating: "t0k", count: 8)) == "Authorization: [secret]")
        #expect(redact("-----BEGIN RSA PRIVATE KEY-----") == "[secret]")
    }

    @Test("host-only URL redaction drops paths too, like stored URLs")
    func hostOnly() {
        let line = "Open https://example.com/reset/abc123?x=1 or www.example.org/invite/xyz"
        #expect(OCRRedaction.redact(line: line, urls: .hostOnly)
            == "Open https://example.com/ or www.example.org/")
        #expect(OCRRedaction.redact(line: "example.com/reset/abc123token", urls: .hostOnly) == "example.com/")
        #expect(OCRRedaction.redact(line: "user@example.com/x and a/b/c.txt", urls: .hostOnly)
            == "user@example.com/x and a/b/c.txt")
    }

    @Test("PEM key bodies and over-long lines are not kept")
    func pemAndLongLines() {
        #expect(redact(String(repeating: "MIIEvQIBADANBgkqhkiG9w0B", count: 3)) == "[secret]")
        #expect(redact(String(repeating: "a", count: OCRRedaction.maxLineLength + 1)) == "[long line]")
        let longest = String(repeating: "word ", count: OCRRedaction.maxLineLength / 5)
        #expect(redact(longest) == longest)
    }

    @Test("password and token assignments keep the name and drop the value")
    func assignments() {
        #expect(redact("password: hunter2") == "password: [secret]")
        #expect(redact("API_KEY=abc123def") == "API_KEY: [secret]")
        #expect(redact("client_secret = s3cr3t") == "client_secret: [secret]")
        #expect(redact("DB_PASSWORD=hunter2hunter2") == "DB_PASSWORD: [secret]")
        #expect(redact("export GITHUB_TOKEN=abcdefabcdef") == "export GITHUB_TOKEN: [secret]")
        #expect(redact("aws_secret_access_key = wJalrXUtnFEMIEXAMPLE") == "aws_secret_access_key: [secret]")
        #expect(redact(#""password": "hunter2","#) == #""password": [secret]"#)
        #expect(redact("access_token: Bearer " + String(repeating: "t0k", count: 8)) == "access_token: [secret]")
        #expect(redact("DJANGO_SECRET_KEY=abcdef") == "DJANGO_SECRET_KEY: [secret]")
        #expect(redact("SECRET_KEY_BASE=abcdef") == "SECRET_KEY_BASE: [secret]")
        #expect(redact("'password' => 'hunter2'") == "'password': [secret]")
        #expect(redact("token := abcdef") == "token: [secret]")
        #expect(redact("tokens: 5") == "tokens: 5")
        #expect(redact("secretary: Ann") == "secretary: Ann")
    }

    @Test("stored capture text is redacted before it is built, line by line")
    func storedCaptureRedacted() throws {
        let text = TestCaptures.frameText(
            at: Date(timeIntervalSince1970: 0), app: "com.apple.Safari",
            lines: ["https://example.com/a?q=1", "Card 4111 1111 1111 1111", "plain line"]
        )
        let capture = try #require(PrivacyRules().capture(
            text, thumbnail: TestCaptures.image("thumb"), fullSize: nil
        ))
        #expect(capture.text == "https://example.com/a\nCard [card]\nplain line")
        #expect(!capture.text.contains("4111"))
        #expect(!capture.text.contains("q=1"))
    }
}
