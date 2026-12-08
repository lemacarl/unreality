import Foundation
import Testing
import UnrealityCore
import UnrealityPlatform

/// Each test gets a throwaway defaults suite, removed afterwards, so it never
/// reads or changes the app's real settings. Removing the domain empties it
/// but leaves its plist in ~/Library/Preferences, so the file is deleted too.
final class DefaultsSuite {
    let name = "com.lemacarl.unreality.tests.\(UUID().uuidString)"

    func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: name))
    }

    /// Where the suite's plist is written for this user.
    var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Preferences/\(name).plist", directoryHint: .notDirectory)
    }

    deinit {
        let defaults = UserDefaults()
        defaults.removePersistentDomain(forName: name)
        // Flush the removal to disk before deleting, or cfprefsd may write
        // the (empty) file back afterwards.
        defaults.synchronize()
        try? FileManager.default.removeItem(at: plistURL)
    }
}

@Suite("UserDefaultsSettingsStore")
struct UserDefaultsSettingsStoreTests {
    let suite = DefaultsSuite()
    private let threshold = AppSettings.idleThresholdMinutes

    @Test("unset key reads as its default")
    func defaults() throws {
        let store = try UserDefaultsSettingsStore(defaults: suite.makeDefaults())
        #expect(store.value(for: threshold) == threshold.defaultValue)
        #expect(store.value(for: AppSettings.contentRetentionDays) == 30)
    }

    @Test("values persist across store instances (launches)")
    func persists() throws {
        let first = try suite.makeDefaults()
        UserDefaultsSettingsStore(defaults: first).setValue(17, for: threshold)
        first.synchronize()
        // A new UserDefaults object over the same suite, as after a relaunch.
        let store = try UserDefaultsSettingsStore(defaults: suite.makeDefaults())
        #expect(store.value(for: threshold) == 17)
    }

    @Test("writes are clamped; remove restores the default and is idempotent")
    func clampAndRemove() throws {
        let store = try UserDefaultsSettingsStore(defaults: suite.makeDefaults())
        store.setValue(500, for: AppSettings.rawCaptureRetentionHours)
        #expect(store.value(for: AppSettings.rawCaptureRetentionHours) == 24)
        store.setValue(3, for: threshold)
        store.removeValue(for: threshold)
        store.removeValue(for: threshold)
        #expect(store.value(for: threshold) == 5)
        #expect(store.value(for: AppSettings.rawCaptureRetentionHours) == 24)
    }

    @Test("stored values of the wrong type read as the default")
    func wrongType() throws {
        let defaults = try suite.makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults)
        for junk: Any in ["12", true, 2.5, Data([1])] {
            defaults.set(junk, forKey: threshold.name)
            #expect(store.value(for: threshold) == 5, "\(type(of: junk))")
        }
    }

    @Test("the suite's plist is deleted afterwards")
    func cleansUpPlist() throws {
        // The suite only lives inside this closure, so its deinit runs
        // before the check below.
        let url = try { () throws -> URL in
            let suite = DefaultsSuite()
            let defaults = try suite.makeDefaults()
            UserDefaultsSettingsStore(defaults: defaults).setValue(9, for: threshold)
            defaults.synchronize()
            // cfprefsd writes the file asynchronously; wait (bounded) so the
            // test proves deletion rather than a file that never existed.
            let path = suite.plistURL.path(percentEncoded: false)
            let deadline = Date().addingTimeInterval(5)
            while !FileManager.default.fileExists(atPath: path), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            try #require(FileManager.default.fileExists(atPath: path))
            return suite.plistURL
        }()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test("writes only the setting's own key, as a plain number")
    func writesOnlyKnownKeys() throws {
        let defaults = try suite.makeDefaults()
        let store = UserDefaultsSettingsStore(defaults: defaults)
        store.setValue(8, for: threshold)
        store.setValue(12, for: AppSettings.rawCaptureRetentionHours)
        store.setValue(60, for: AppSettings.contentRetentionDays)
        store.setValue(0, for: AppSettings.duplicateFrameTolerancePermille)
        store.setValue(true, for: AppSettings.aiSummariesEnabled)
        store.setValue(1, for: AppSettings.onboardingCompletedVersion)
        store.setValue(1, for: AppSettings.pauseHotkeyVerifiedID)
        store.setValue(true, for: AppSettings.mcpServerEnabled)
        store.setValue(true, for: AppSettings.mcpTitlesEnabled)
        store.setValue(true, for: AppSettings.mcpScreenTextEnabled)
        for browser in KnownBrowser.urlReadable {
            store.setValue(true, for: AppSettings.browserURLsEnabled(browser))
        }
        let domain = try #require(defaults.persistentDomain(forName: suite.name))
        #expect(Set(domain.keys) == AppSettings.allNames)
        #expect(domain.values.allSatisfy { $0 is NSNumber })
    }
}
