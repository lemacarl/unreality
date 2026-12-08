import Foundation

/// What Settings shows to connect an MCP client to the helper (#230, ADR 0004
/// item 5): the helper's path inside the running app and the configuration
/// to paste. Unreality never edits another app's configuration.
public enum MCPSetup {
    /// The name the snippets register the server under.
    public static let serverName = "unreality"

    /// `Contents/Helpers/unreality-mcp` inside `appBundle`.
    public static func helperPath(appBundle: URL) -> String {
        appBundle.appending(path: "Contents/Helpers/unreality-mcp", directoryHint: .notDirectory).path(
            percentEncoded: false
        )
    }

    /// Whether `appPath` will not last: a translocated copy (macOS runs a
    /// quarantined app from a random read-only path until it is moved) or a
    /// disk image or other volume.
    public static func isTemporaryLocation(_ appPath: String) -> Bool {
        appPath.contains("/AppTranslocation/") || appPath.hasPrefix("/Volumes/")
    }

    /// The entry for Claude Desktop's `claude_desktop_config.json`.
    public static func desktopConfig(helperPath: String) -> String {
        let command = (try? JSONValue.string(helperPath).encodedLine()) ?? "\"\""
        let name = (try? JSONValue.string(serverName).encodedLine()) ?? "\"unreality\""
        return """
            {
              "mcpServers": {
                \(name): {
                  "command": \(command)
                }
              }
            }
            """
    }

    /// The Claude Code command that adds the server for this user.
    public static func claudeCodeCommand(helperPath: String) -> String {
        "claude mcp add --scope user \(serverName) -- \(shellQuoted(helperPath))"
    }

    /// `text` in single quotes for a POSIX shell.
    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
