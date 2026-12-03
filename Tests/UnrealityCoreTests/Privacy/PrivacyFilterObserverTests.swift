import Foundation
import Testing
import UnrealityCore

@Suite("PrivacyFilter rule-change observers (#151)")
@MainActor
struct PrivacyFilterObserverTests {
    @Test("observers run after every change of the rules, not when the same rules are set again")
    func observers() {
        let filter = PrivacyFilter(rules: PrivacyRules(blocklist: .empty))
        var first = 0
        var second = 0
        filter.observeRulesChanges { first += 1 }
        filter.observeRulesChanges { second += 1 }
        filter.rules = PrivacyRules(blocklist: .empty)
        #expect(first == 0)
        filter.rules.blocklist = Blocklist(bundleIDPatterns: ["com.example.vault"])
        #expect(first == 1 && second == 1)
        filter.rules.urlRedaction = .hostOnly
        #expect(first == 2 && second == 2)
    }
}
