import AppKit
import UnrealityCore

/// `RunningAppsSource` backed by `NSWorkspace.runningApplications`: the
/// regular (Dock) apps running now, with their bundle IDs, names and process
/// IDs. Reads nothing from their windows and sends them nothing.
@MainActor
public final class WorkspaceRunningApps: RunningAppsSource {
    private let workspace: NSWorkspace

    public init(workspace: NSWorkspace = .shared) {
        self.workspace = workspace
    }

    public func runningApps() -> [FrontmostApp] {
        workspace.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { FrontmostApp(bundleID: $0.bundleIdentifier, name: $0.localizedName, processID: $0.processIdentifier) }
    }
}
