import Testing
import UnrealityCore

@Suite("CaptureExclusion")
struct CaptureExclusionTests {
    @Test("an exclusion's description and dump never show the blocklist")
    func exclusionRedacted() {
        let blocklist = Blocklist(bundleIDPatterns: ["com.secret.app"], domains: ["secret.example"])
        let exclusion = CaptureExclusion(blocklist: blocklist)
        var dumped = ""
        dump(exclusion, to: &dumped)
        for text in [exclusion.description, exclusion.debugDescription, dumped, "\(exclusion)"] {
            #expect(!text.contains("secret"))
        }
    }

    @Test("exclusion is case-insensitive for Unreality and fails closed on blank bundle IDs")
    func exclusionEdges() {
        let exclusion = CaptureExclusion(blocklist: .empty)
        #expect(exclusion.excludes(bundleID: AppIdentity.bundleIdentifier.uppercased()))
        #expect(exclusion.excludes(bundleID: ""))
        #expect(exclusion.excludes(bundleID: "  "))
        #expect(!exclusion.excludes(bundleID: "com.apple.finder"))
    }
}
