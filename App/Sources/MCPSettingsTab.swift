import AppKit
import SwiftUI
import UnrealityCore

/// Settings > MCP (#230, ADR 0004 items 5, 7 and 8): the switches for the
/// local, read-only MCP server and what to paste into a client to use it.
/// Every switch is off by default; the helper reads them on every call.
struct MCPSettingsTab: View {
    let settings: SettingsModel

    private var serverOn: Bool { settings[AppSettings.mcpServerEnabled] }
    private var appPath: String { Bundle.main.bundleURL.path(percentEncoded: false) }
    private var helperPath: String { MCPSetup.helperPath(appBundle: Bundle.main.bundleURL) }

    var body: some View {
        Form {
            Section {
                Toggle("Let MCP clients read Unreality", isOn: settings.binding(for: AppSettings.mcpServerEnabled))
                caption(
                    "An MCP client you set up, such as Claude Desktop or Claude Code, can then read your hourly and "
                        + "day summaries and your time per app, site and project. Summaries are written from window "
                        + "titles, page addresses and screen text and can quote them, even with the switches below "
                        + "off. They are returned as written, also when they mention an app or site you excluded "
                        + "later. The client can keep what it reads and send it to its AI provider; deleting data "
                        + "here does not reach those copies. Delete All Data leaves this switch as it is."
                )
            } header: {
                Text("MCP server")
            } footer: {
                Text("Off by default. Read-only, on this Mac only: no port and no network connection.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(
                    "Window titles and page addresses",
                    isOn: settings.binding(for: AppSettings.mcpTitlesEnabled)
                )
                .disabled(!serverOn)
                Toggle("Screen text", isOn: settings.binding(for: AppSettings.mcpScreenTextEnabled))
                    .disabled(!serverOn)
                caption(
                    "Screen text is the most revealing: everything readable on screen when a screenshot was "
                        + "taken, such as messages and documents, after the secrets filter. Current exclusions and "
                        + "the browser switches apply to both."
                )
            } header: {
                Text("Also share")
            }
            setupSection
            Section {
                caption(
                    "Titles, addresses, screen text and summaries can hold text written by others, such as a web "
                        + "page title or an email. A client with other tools (Claude Code can run commands) could "
                        + "be steered by it. Any app running as you can also read Unreality's data and change these "
                        + "settings, as it could before."
                )
            } header: {
                Text("Before you turn it on")
            }
        }
        .formStyle(.grouped)
    }

    private var setupSection: some View {
        Section {
            if MCPSetup.isTemporaryLocation(appPath) {
                Label(
                    "Unreality is running from a temporary place. Move it to Applications and open it again "
                        + "before you copy this, or the client will lose the path.",
                    systemImage: "exclamationmark.triangle"
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            snippet("Claude Desktop: add to claude_desktop_config.json", MCPSetup.desktopConfig(helperPath: helperPath))
            snippet("Claude Code: run in Terminal", MCPSetup.claudeCodeCommand(helperPath: helperPath))
        } header: {
            Text("Connect a client")
        } footer: {
            Text("Unreality never changes another app's settings. The client starts the server when it needs it.")
                .foregroundStyle(.secondary)
        }
    }

    private func snippet(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
