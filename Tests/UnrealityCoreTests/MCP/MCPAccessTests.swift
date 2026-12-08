import Foundation
import Testing
@testable import UnrealityCore

@Suite("MCP switches and current rules (#230)")
struct MCPAccessTests {
    @Test("every switch is off by default")
    func offByDefault() {
        #expect(MCPAccess(settings: InMemorySettingsStore()) == MCPAccess(
            serverEnabled: false, titles: false, screenText: false
        ))
    }

    @Test("a tier is on only with the main switch")
    func tiersNeedServer() {
        let settings = InMemorySettingsStore()
        settings.setValue(true, for: AppSettings.mcpTitlesEnabled)
        settings.setValue(true, for: AppSettings.mcpScreenTextEnabled)
        let off = MCPAccess(settings: settings)
        #expect(!off.titles && !off.screenText)
        settings.setValue(true, for: AppSettings.mcpServerEnabled)
        let enabled = MCPAccess(settings: settings)
        #expect(enabled.serverEnabled && enabled.titles && enabled.screenText)
    }

    @Test("current rules are the stored effective blocklist")
    func currentRules() {
        let store = InMemoryBlocklistStore()
        #expect(PrivacyRules.current(blocklist: store).blocklist == UserBlocklist.empty.effectiveBlocklist)
        store.save(UserBlocklist(apps: ["com.example.vault"]))
        let rules = PrivacyRules.current(blocklist: store)
        #expect(rules.blocklist == UserBlocklist(apps: ["com.example.vault"]).effectiveBlocklist)
        #expect(rules.urlRedaction == .keepPath)
    }

    @Test("marker-only lines are recognised as the prompt compares them")
    func markerParity() {
        #expect(HourlySummaryPrompt.isMarkerOnly(OCRRedaction.secret))
        #expect(HourlySummaryPrompt.isMarkerOnly(" \(OCRRedaction.card) "))
        #expect(!HourlySummaryPrompt.isMarkerOnly("token: \(OCRRedaction.secret)"))
    }
}
