import Testing
import UnrealityCore
import UnrealityPlatform

@MainActor
@Suite("WorkspaceRunningApps")
struct WorkspaceRunningAppsTests {
    @Test("lists running apps with process IDs and never this test process twice")
    func listsRunningApps() {
        // CI runners may have few regular apps; only the shape is checked.
        let apps = WorkspaceRunningApps().runningApps()
        #expect(apps.allSatisfy { $0.processID > 0 })
        #expect(Set(apps.map(\.processID)).count == apps.count)
    }
}
