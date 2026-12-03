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
    /// Which browsers' sites are read (#72); all off until turned on in Settings > Privacy.
    let browserURLs: BrowserURLOptInModel
    /// The global pause shortcut and whether it is known to work (#59).
    let pauseShortcut: PauseHotkeyCheck
    /// Launch at login. macOS (`SMAppService`) holds the state; it is never
    /// registered without the user turning it on in Settings.
    let launchAtLogin: LaunchAtLoginModel
    /// Brings the settings window to the front of other apps (#66).
    let settingsWindow: SettingsWindowPresenter
    /// The app's single privacy filter (its rules are the user's current
    /// exclusions), shared by capture and the timeline.
    let privacyFilter = PrivacyFilter()
    /// The user's excluded apps and sites (#42). Created first in `init`, so
    /// the stored list is in the filter before capture or the timeline reads it.
    let blocklist: BlocklistSettingsModel
    /// The day timeline. Reads stored sessions from the app's one database.
    let timeline: TimelineModel
    /// Activity tracking and screen capture (#108); `nil` when the database
    /// or the capture store could not be opened.
    let capture: CaptureServices?
    /// Delete-all (#43); `nil` when the database could not be opened.
    let dataDeletion: DeleteAllDataModel?
    /// Settings > Privacy export (#162); `nil` without a database.
    let dataExport: DataExportModel?
    /// What the hourly summary run last reported (#151), for the AI tab.
    let summaryStatus: SummaryStatusModel
    /// First-run onboarding (#40). Capture starts only once it is complete.
    let onboarding: OnboardingModel
    /// Shows the onboarding window at launch and from the status popover.
    let onboardingWindow: OnboardingWindowController
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "app")

    /// - Parameter pauseHotkey: override the default pause shortcut here.
    ///   The settings window shows it read-only; rebinding is not built yet.
    init(
        pauseHotkey: Hotkey = .defaultPause,
        hotkeys: any HotkeyRegistrar = CarbonHotkeyRegistrar(),
        keyLabels: any KeyLabelProvider = KeyboardLayoutKeyLabels(),
        settingsStore: any SettingsStore = UserDefaultsSettingsStore(),
        blocklistStore: any BlocklistStore = UserDefaultsBlocklistStore(),
        loginItems: any LoginItemService = SMAppServiceLoginItemService(),
        activation: AppKitAppActivation = AppKitAppActivation(),
        database: Result<DatabaseManager, any Error> = Result {
            try DatabaseManager.open(in: DatabaseManager.defaultDirectory())
        }
    ) {
        let summaryStatus = SummaryStatusModel()
        self.summaryStatus = summaryStatus
        blocklist = BlocklistSettingsModel(store: blocklistStore, filter: privacyFilter)
        settings = SettingsModel(store: settingsStore)
        browserURLs = BrowserURLOptInModel(settings: settings)
        let onboarding = OnboardingModel(settings: settingsStore)
        self.onboarding = onboarding
        let storageLogger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "storage")
        // One database for capture and the timeline (#78).
        var capture: CaptureServices?
        if case let .success(manager) = database {
            do {
                capture = try CaptureServices(
                    database: manager, captureState: captureState, filter: privacyFilter, settings: settingsStore,
                    onSummaryStatus: { status in Task { @MainActor in summaryStatus.status = status } }
                )
            } catch {
                storageLogger.error("Opening the capture store failed")
            }
        } else {
            storageLogger.error("Opening the database failed")
        }
        self.capture = capture
        // Capture repairs sessions left open by a crash before it starts (#18).
        // Without capture nothing writes sessions, so the reader repairs once.
        let repairsOnRead = capture == nil
        let timelineReader = RepositoryTimelineReader {
            let manager = try database.get()
            if repairsOnRead { _ = try? manager.repairOpenSessions() }
            return manager.activityRepository()
        }
        launchAtLogin = LaunchAtLoginModel(service: loginItems)
        let settingsWindow = SettingsWindowPresenter(activation: activation)
        let onboardingWindow = OnboardingWindowController(model: onboarding)
        self.onboardingWindow = onboardingWindow
        let pauseShortcut = Self.pauseShortcut(pauseHotkey, keyLabels, hotkeys, captureState, settings)
        self.pauseShortcut = pauseShortcut
        activation.onSettingsWindowClose = { [weak settingsWindow, weak onboardingWindow, weak pauseShortcut] in
            // SwiftUI may keep the settings view alive, so its onDisappear alone cannot end a test (#59).
            pauseShortcut?.cancelTest()
            settingsWindow?.windowDidClose()
            // The onboarding window may still be open, or waiting to restore the policy.
            onboardingWindow?.settingsWindowDidClose()
        }
        self.settingsWindow = settingsWindow
        let timeline = TimelineModel(reader: timelineReader, clock: SystemClock(), privacyFilter: privacyFilter)
        self.timeline = timeline
        let controls = (try? database.get()).map { Self.dataControls($0, capture: capture, timeline: timeline) }
        dataDeletion = controls?.deletion
        dataExport = controls?.export
    }

    /// The pause shortcut, labelled from the keyboard layout at launch (#59).
    private static func pauseShortcut(
        _ hotkey: Hotkey, _ labels: any KeyLabelProvider, _ hotkeys: any HotkeyRegistrar,
        _ state: CaptureStateStore, _ settings: SettingsModel
    ) -> PauseHotkeyCheck {
        let controller = PauseHotkeyController(store: state, registrar: hotkeys, hotkey: hotkey.labelled(by: labels))
        let scheduler = DispatchScheduler(queue: .main)
        return PauseHotkeyCheck(controller: controller, settings: settings, scheduler: scheduler)
    }

    /// Delete-all (#43) and export (#162) on the app's database, never
    /// both at once: each is checked when it actually starts.
    private static func dataControls(
        _ manager: DatabaseManager, capture: CaptureServices?, timeline: TimelineModel
    ) -> (deletion: DeleteAllDataModel, export: DataExportModel) {
        // Capture also stops the hourly summary run (#151); presence (#33) joins when it is wired.
        let participants: [any DataDeletionParticipant] = capture.map { [$0] } ?? []
        let deletion = DeleteAllDataModel(
            participants: participants, erase: { _ = try manager.deleteAllData() },
            onFinished: { _ = timeline.reload() }
        )
        let export = DataExportModel { format, url in
            try manager.exportData(as: format, to: url, exportedAt: Date())
        }
        deletion.isBlocked = { [weak export] in export?.state == .exporting }
        export.isBlocked = { [weak deletion] in deletion?.state == .deleting }
        return (deletion, export)
    }

    /// Starts capture once onboarding is complete (#40): at once if it
    /// already was, otherwise when the user finishes it, which the window
    /// shown here asks for.
    func start() {
        // A switch change reads the browser in front again, so an opt-out applies at once.
        browserURLs.onChange { [weak self] in self?.capture?.browserURLsChanged() }
        if onboarding.isComplete {
            capture?.start()
        } else {
            // Retention keeps deleting expired data meanwhile; nothing is recorded.
            capture?.startMaintenance()
            onboarding.onFinish { [weak self] in
                // "Start Capture" starts recording, even if the hotkey paused meanwhile.
                self?.captureState.resume()
                self?.capture?.start()
            }
            onboardingWindow.show()
        }
        pauseShortcut.activate()
        if case .unavailable = pauseShortcut.status {
            logger.error("Pause hotkey registration was refused")
        } else if case let .unsupported(reason) = pauseShortcut.status {
            let reasonText = String(describing: reason)
            logger.error("Pause hotkey is unsupported: \(reasonText, privacy: .public)")
        }
    }

    /// Stops capture before quitting, so the open activity span is written.
    func stop() {
        capture?.stop()
    }
}

/// Owns the `AppModel` and starts its services once the app has launched.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}

/// The hourly summary run's last status (#151). Holds error cases only.
@MainActor
@Observable
final class SummaryStatusModel {
    var status: HourlySummaryRunStatus?

    /// One line for the AI settings tab, or `nil` when there is nothing to say.
    var message: String? {
        switch status {
        case nil, .off: nil
        case .idle: "Hourly summaries are up to date."
        case .summarizing: "Summarising the last hours…"
        case .missingAPIKey: "No Claude API key is stored, or the Keychain could not be read, so no summaries are made."
        case let .paused(error):
            "Summaries are paused: \(error). They start again when the API key or the AI settings change."
        case let .retrying(error): "The last summary failed (\(error)); it is tried again next hour."
        case .storageFailed: "Summaries could not be read or saved; they are tried again next hour."
        }
    }
}
