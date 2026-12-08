import Foundation
import Testing
@testable import UnrealityCore

@Suite("MCP setup snippets (#230)")
struct MCPSetupTests {
    private let path = "/Applications/Unreality.app/Contents/Helpers/unreality-mcp"

    @Test("the helper path is inside the app bundle")
    func helperPath() {
        let app = URL(filePath: "/Applications/My Apps/Unreality.app", directoryHint: .isDirectory)
        let expected = "/Applications/My Apps/Unreality.app/Contents/Helpers/unreality-mcp"
        #expect(MCPSetup.helperPath(appBundle: app) == expected)
    }

    @Test("translocated and disk-image paths are temporary")
    func temporary() {
        #expect(MCPSetup.isTemporaryLocation("/private/var/folders/x/AppTranslocation/1234/d/Unreality.app"))
        #expect(MCPSetup.isTemporaryLocation("/Volumes/Unreality 1.0/Unreality.app"))
        #expect(!MCPSetup.isTemporaryLocation("/Applications/Unreality.app"))
    }

    @Test("the Claude Desktop entry is valid JSON naming the helper")
    func desktop() throws {
        let tricky = "/Users/a \"b\"/Unreality.app/Contents/Helpers/unreality-mcp"
        let config = try JSONValue.decode(MCPSetup.desktopConfig(helperPath: tricky))
        #expect(config["mcpServers"]?["unreality"]?["command"] == .string(tricky))
    }

    @Test("the Claude Code command quotes the path for the shell")
    func claudeCode() {
        #expect(MCPSetup.claudeCodeCommand(helperPath: path) == "claude mcp add --scope user unreality -- '\(path)'")
        #expect(MCPSetup.shellQuoted("it's") == "'it'\\''s'")
    }

    @Test("a settings model shows a value another process wrote once it reloads")
    @MainActor
    func reload() {
        let store = InMemorySettingsStore()
        let model = SettingsModel(store: store)
        model[AppSettings.mcpServerEnabled] = false
        store.setValue(true, for: AppSettings.mcpServerEnabled)
        #expect(!model[AppSettings.mcpServerEnabled])
        model.reload(AppSettings.mcpServerEnabled)
        #expect(model[AppSettings.mcpServerEnabled])
    }
}
