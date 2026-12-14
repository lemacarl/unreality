import Testing
@testable import UnrealityPlatform

/// `AppleEventBrowserURLProvider.nameMatches`: which scripted window names
/// belong to a window with a given Accessibility title (#238).
@Suite("Browser window name matching")
struct ChromeWindowNameMatchTests {
    private func chrome(_ name: String, _ title: String, appName: String? = "Google Chrome") -> Bool {
        AppleEventBrowserURLProvider.nameMatches(name, title: title, dictionary: .chromium, appName: appName)
    }

    @Test("Chrome: the page title followed by the browser's name, with or without a profile", arguments: [
        "Example Domain", "Example Domain - Google Chrome", "Example Domain - Google Chrome - Work",
        "Example Domain - Google Chrome - A - B"
    ])
    func suffix(_ title: String) {
        #expect(chrome("Example Domain", title))
    }

    @Test("Chrome: a name shortened with one middle ellipsis matches the whole page title")
    func elided() {
        #expect(chrome("A very long pa…ge title", "A very long page about a page title - Google Chrome"))
        #expect(chrome("…tail", "Some long tail - Google Chrome"))
    }

    @Test("Chrome: other titles do not match", arguments: [
        ("Example Domain", "Other Page - Google Chrome"), // another page
        ("Example Domain", "Example Domain - Safari"), // not this browser's name
        ("Example Domain", "Example Domain - Google Chrome - "), // empty profile
        ("Example Domain", "Example Domain extra - Google Chrome"), // longer, no ellipsis
        ("Example Domain", "Example - Google Chrome"), // shorter
        ("Example Domain", "Prefix Example Domain - Google Chrome"),
        ("A very long pa…ge title", "A very long pa different - Google Chrome"), // tail differs
        ("A very long pa…ge title", "A very long page title - Google Chrome"), // nothing elided
        ("A…B…C", "A xx B xx C - Google Chrome"), // more than one ellipsis
        ("…", "Anything - Google Chrome"),
        ("", " - Google Chrome")
    ])
    func mismatch(_ name: String, _ title: String) {
        #expect(!chrome(name, title))
    }

    @Test("without an app name, and for Safari, only the exact title matches")
    func exactOnly() {
        #expect(!chrome("Example Domain", "Example Domain - Google Chrome", appName: nil))
        #expect(!chrome("Example Domain", "Example Domain - Google Chrome", appName: ""))
        #expect(chrome("Example Domain", "Example Domain", appName: nil))
        #expect(!AppleEventBrowserURLProvider.nameMatches("Example Domain", title: "Example Domain - Safari",
                                                          dictionary: .safari, appName: "Safari"))
    }
}
