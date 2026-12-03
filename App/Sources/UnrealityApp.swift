import SwiftUI
import UnrealityCore

/// Menu-bar-only app shell (LSUIElement: no Dock icon, no main window).
/// The status item's icon reflects `CaptureIndicator` (running, paused or
/// blocked, #162); clicking it opens a
/// popover with the state, a pause/resume control, Timeline, Settings and
/// Quit; the Settings scene is the settings window and the Timeline window
/// shows a day of stored sessions. State lives in
/// `AppModel`, owned by `AppDelegate`, so the global hotkey reaches it too.
@main
struct UnrealityApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        let model = appDelegate.model
        MenuBarExtra {
            StatusPopover(model: model)
        } label: {
            // Template SF Symbol: macOS tints it for light/dark menu bars.
            // Running, paused, or blocked/waiting (#162).
            let indicator = model.captureIndicator
            Image(systemName: indicator.symbolName)
                .accessibilityLabel("\(AppIdentity.displayName): \(indicator.menuBarTitle)")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: appDelegate.model)
        }

        Window("Timeline", id: TimelineView.windowID) {
            TimelineView(model: appDelegate.model.timeline)
        }
        .defaultSize(width: 520, height: 560)
    }
}
