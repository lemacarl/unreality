import AppKit
import SwiftUI
import UnrealityCore
import UnrealityPlatform

/// Popover shown from the menu-bar status item. "Timeline…" opens the
/// timeline window (`TimelineView`); "Settings…" opens the Settings scene
/// (`SettingsView`).
struct StatusPopover: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    private var store: CaptureStateStore { model.captureState }
    private var indicator: CaptureIndicator { model.captureIndicator }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: indicator.symbolName)
                    .foregroundStyle(indicator.tint)
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppIdentity.displayName)
                        .font(.headline)
                    Text(indicator.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let detail = indicator.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)

            if !model.onboarding.isComplete {
                Text("Capture starts when you finish the welcome overview.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Continue Setup…") { model.onboardingWindow.show() }
                    .accessibilityHint("Opens the welcome overview")
            }

            // Capture controls apply only once capture can start (#40).
            if model.onboarding.isComplete {
                CaptureStatusView(capture: model.capture)

                Button {
                    store.toggle()
                } label: {
                    Label(store.state.toggleActionTitle, systemImage: store.isPaused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .accessibilityLabel(store.state.toggleActionTitle)
                .accessibilityValue(indicator.title)

                Label(
                    model.pauseShortcut.status.caption(for: model.pauseShortcut.hotkey),
                    systemImage: model.pauseShortcut.status.needsAttention ? "exclamationmark.triangle" : "keyboard"
                )
                    .font(.caption)
                    .foregroundStyle(model.pauseShortcut.status.needsAttention ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                // Activate first, as for Settings below.
                NSApplication.shared.activate()
                openWindow(id: TimelineView.windowID)
            } label: {
                Label("Timeline…", systemImage: "calendar.day.timeline.left")
                    .frame(maxWidth: .infinity)
            }

            Divider()

            HStack {
                Button("Settings…") {
                    // A menu-bar-only (LSUIElement) app is not active while
                    // its popover is open; the presenter makes it a regular,
                    // active app while the window is open and orders the
                    // window front, so it does not open behind other apps.
                    model.settingsWindow.open { openSettings() }
                }
                .keyboardShortcut(",")
                .accessibilityHint("Opens the \(AppIdentity.displayName) settings window")
                Spacer()
                Button("Quit \(AppIdentity.displayName)") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
                .accessibilityHint("Quits \(AppIdentity.displayName)")
            }

            Text("macOS \(PlatformInfo.operatingSystemVersion)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 280)
    }
}

extension Hotkey {
    /// Menu-style shortcut text, e.g. "⌃⌥⌘P".
    var displayString: String {
        let symbols: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + keyLabel
    }
}

extension AppModel {
    /// What the menu-bar icon and the popover show (#162), from live state.
    var captureIndicator: CaptureIndicator {
        CaptureIndicator(
            state: captureState.state, isAvailable: capture != nil, isRunning: capture?.runtime.isRunning ?? false,
            screenRecording: capture?.controller.permission ?? .granted,
            lastSkipReason: capture?.runtime.lastSkipReason
        )
    }
}

/// Presentation of the capture indicator for the menu bar (UI-only, so it
/// lives in the app shell rather than the core). Names no app, window or site.
/// A crossed-out eye means nothing is recorded; an eye means activity is
/// recorded, even when screenshots are not, except that an excluded app or
/// site in front keeps the plain eye (and the running label) on the status
/// item, so onlookers and other apps do not learn it.
extension CaptureIndicator {
    /// Status-item accessibility label: as ``title``, but an excluded app or
    /// site in front reads as running, like the icon.
    var menuBarTitle: String {
        self == .blocked(.excluded) ? CaptureIndicator.running.title : title
    }

    /// SF Symbol for the status item; rendered as a template image.
    var symbolName: String {
        switch self {
        case .running: "eye"
        case .paused: "eye.slash"
        // Not shown on the icon: an onlooker or a screen share would see
        // when an excluded app or site is in front. The popover says it.
        case .blocked(.excluded): "eye"
        case let .blocked(reason) where !reason.recordsActivity: "eye.slash.circle"
        case let .blocked(reason): reason.needsAction ? "eye.trianglebadge.exclamationmark" : "eye.circle"
        }
    }

    var title: String {
        switch self {
        case .running: "Capture running"
        case .paused: "Capture paused"
        case let .blocked(reason) where reason.recordsActivity:
            reason.needsAction ? "Screenshots blocked" : "Screenshots waiting"
        case let .blocked(reason): reason.needsAction ? "Capture blocked" : "Not recording"
        }
    }

    /// Why capture is blocked or waiting; `nil` while running or paused.
    var detail: String? {
        guard case let .blocked(reason) = self else { return nil }
        let still = " Activity is still recorded."
        return switch reason {
        case .unavailable: "The database could not be opened, so nothing is recorded."
        case .notStarted: "Capture is starting or stopped."
        case .excluded: "An excluded app or site, or no app, is in front."
        case .screenRecordingOff: "Screen Recording is off, so no screenshots are taken." + still
        case .screenLocked: "The screen is locked or asleep." + still
        case .idle: "No recent keyboard, mouse or trackpad input; the time is recorded as idle."
        case .lowPower: "Low Power Mode is on or the battery is low." + still
        case .siteUnchecked: "The site in front could not be checked, so it is not captured." + still
        case .browserURLsOff:
            "Site reading is off for the browser in front, so it is not captured (Settings > Privacy)." + still
        case .screenshotsFailing: "The last screenshot failed or timed out." + still
        }
    }

    var tint: Color {
        switch self {
        case .running: .accentColor
        case .paused: .secondary
        case let .blocked(reason): reason.needsAction ? .orange : .secondary
        }
    }
}

extension CaptureState {
    var toggleActionTitle: String {
        switch self {
        case .running: "Pause Capture"
        case .paused: "Resume Capture"
        }
    }
}
