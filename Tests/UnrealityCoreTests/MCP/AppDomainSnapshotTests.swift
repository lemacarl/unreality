import Foundation
import Testing
@testable import UnrealityCore

@Suite("MCP helper settings: the app's stored domain only (#230)")
struct AppDomainSnapshotTests {
    @Test("missing keys take their defaults, so every MCP switch is off")
    func defaultsOff() {
        let snapshot = AppDomainSnapshot { nil }
        #expect(MCPAccess(settings: snapshot) == MCPAccess(serverEnabled: false, titles: false, screenText: false))
        #expect(snapshot.load() == .empty)
    }

    @Test("stored values are read again on every lookup")
    func readsEachTime() {
        let stored = StoredDomain()
        let snapshot = AppDomainSnapshot { stored.values }
        #expect(!snapshot.value(for: AppSettings.mcpServerEnabled))
        stored.values = [AppSettings.mcpServerEnabled.name: true]
        #expect(snapshot.value(for: AppSettings.mcpServerEnabled))
        stored.values = [AppSettings.mcpServerEnabled.name: false]
        #expect(!snapshot.value(for: AppSettings.mcpServerEnabled))
    }

    @Test("the stored blocklist is loaded; writes do nothing")
    func blocklistReadOnly() {
        let stored = UserBlocklist(apps: ["com.example.vault"])
        let snapshot = AppDomainSnapshot {
            [UserBlocklist.storageName: UserBlocklist(apps: ["com.example.vault"]).propertyList]
        }
        #expect(snapshot.load() == stored)
        snapshot.save(.empty)
        snapshot.setValue(true, for: AppSettings.mcpServerEnabled)
        #expect(snapshot.load() == stored)
        #expect(!snapshot.value(for: AppSettings.mcpServerEnabled))
    }
}

/// A stand-in for the stored domain that a test changes between lookups.
private final class StoredDomain: @unchecked Sendable {
    // @unchecked: guarded by `lock`.
    private let lock = NSLock()
    private var stored: [String: Any] = [:]

    var values: [String: Any] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
