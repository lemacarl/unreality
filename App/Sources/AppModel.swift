import AppKit
import Observation
import os
import UnrealityCore
import UnrealityPlatform

/// App-wide state and services, owned by `AppDelegate` for the app's
/// lifetime so non-SwiftUI code (the global hotkey handler) can reach the
/// same `CaptureStateStore` as the menu bar.
@MainActor
@Observable
final class AppModel {
    let captureState = CaptureStateStore()
    /// User settings, persisted in UserDefaults (non-secret values only).
    let settings: SettingsModel
    let pauseHotkeyController: PauseHotkeyController
    /// Launch at login. macOS (`SMAppService`) holds the state; it is never
    /// registered without the user turning it on in Settings.
    let launchAtLogin: LaunchAtLoginModel
    /// Brings the settings window to the front of other apps (#66).
    let settingsWindow: SettingsWindowPresenter
    /// The app's single privacy filter (its rules are the user's current
    /// exclusions). Capture wiring must use this same instance.
    let privacyFilter = PrivacyFilter()
    /// The user's excluded apps and sites (#42). Created first in `init`, so
    /// the stored list is in the filter before anything reads it.
    let blocklist: BlocklistSettingsModel
    /// The day timeline. Reads stored sessions only; the database is opened
    /// on the first read, when the timeline window is shown.
    let timeline: TimelineModel
    /// True when the system refused to register the pause hotkey.
    private(set) var isPauseHotkeyUnavailable = false
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "app")

    /// - Parameter pauseHotkey: override the default pause shortcut here.
    ///   The settings window shows it read-only; rebinding is not built yet.
    init(
        pauseHotkey: Hotkey = .defaultPause,
        hotkeys: any HotkeyRegistrar = CarbonHotkeyRegistrar(),
        settingsStore: any SettingsStore = UserDefaultsSettingsStore(),
        blocklistStore: any BlocklistStore = UserDefaultsBlocklistStore(),
        loginItems: any LoginItemService = SMAppServiceLoginItemService(),
        activation: AppKitAppActivation = AppKitAppActivation(),
        timelineReader: any TimelineReader = RepositoryTimelineReader {
            let database = try DatabaseManager.open(in: DatabaseManager.defaultDirectory())
            // First open in this process, so no session is in use yet. Capture
            // wiring must open the database here too and start after it (#18, #27).
            do {
                try database.repairOpenSessions()
            } catch {
                Logger(subsystem: AppIdentity.bundleIdentifier, category: "storage")
                    .error("Repairing open sessions failed: \(String(describing: error), privacy: .public)")
            }
            return database.activityRepository()
        }
    ) {
        blocklist = BlocklistSettingsModel(store: blocklistStore, filter: privacyFilter)
        settings = SettingsModel(store: settingsStore)
        launchAtLogin = LaunchAtLoginModel(service: loginItems)
        let settingsWindow = SettingsWindowPresenter(activation: activation)
        activation.onSettingsWindowClose = { [weak settingsWindow] in settingsWindow?.windowDidClose() }
        self.settingsWindow = settingsWindow
        timeline = TimelineModel(reader: timelineReader, clock: SystemClock(), privacyFilter: privacyFilter)
        pauseHotkeyController = PauseHotkeyController(store: captureState, registrar: hotkeys, hotkey: pauseHotkey)
    }

    func start() {
        do {
            try pauseHotkeyController.activate()
        } catch {
            isPauseHotkeyUnavailable = true
            logger.error("Pause hotkey registration failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Owns the `AppModel` and starts its services once the app has launched.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }
}
