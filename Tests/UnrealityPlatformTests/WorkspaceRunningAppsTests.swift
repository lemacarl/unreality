import Foundation
import Testing
import UnrealityCore
import UnrealityPlatform

@MainActor
@Suite("WorkspaceRunningApps")
struct WorkspaceRunningAppsTests {
    @Test("lists regular apps only: never this test process, which is not a Dock app")
    func listsRegularAppsOnly() {
        // CI runners may have few regular apps; only the shape is checked.
        let apps = WorkspaceRunningApps().runningApps()
        #expect(apps.allSatisfy { $0.processID > 0 })
        #expect(!apps.contains { $0.processID == ProcessInfo.processInfo.processIdentifier })
    }
}
