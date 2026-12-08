import Foundation

/// The MCP server's switches (#230, ADR 0004 items 5 and 7), all off by
/// default. The helper reads them from the app's defaults domain at every
/// tool call; Settings writes them.
extension AppSettings {
    /// Whether the MCP helper may serve anything. Off: every tool call is a
    /// tool error and nothing is read.
    public static let mcpServerEnabled = SettingKey<Bool>(namespace + "mcpServerEnabled", default: false)
    /// Window titles and redacted URLs (tier 2); needs ``mcpServerEnabled`` too.
    public static let mcpTitlesEnabled = SettingKey<Bool>(namespace + "mcpTitlesEnabled", default: false)
    /// OCR screen text (tier 3); needs ``mcpServerEnabled`` too.
    public static let mcpScreenTextEnabled = SettingKey<Bool>(namespace + "mcpScreenTextEnabled", default: false)

    static var mcpSettingNames: Set<String> {
        [mcpServerEnabled.name, mcpTitlesEnabled.name, mcpScreenTextEnabled.name]
    }
}

/// What the MCP helper may serve right now, read from the settings at each
/// call.
public struct MCPAccess: Sendable, Equatable {
    public let serverEnabled: Bool
    public let titles: Bool
    public let screenText: Bool

    /// Tiers need the main switch: with it off, nothing is allowed.
    public init(serverEnabled: Bool, titles: Bool, screenText: Bool) {
        self.serverEnabled = serverEnabled
        self.titles = serverEnabled && titles
        self.screenText = serverEnabled && screenText
    }

    public init(settings: any SettingsStore) {
        self.init(
            serverEnabled: settings.value(for: AppSettings.mcpServerEnabled),
            titles: settings.value(for: AppSettings.mcpTitlesEnabled),
            screenText: settings.value(for: AppSettings.mcpScreenTextEnabled)
        )
    }
}
