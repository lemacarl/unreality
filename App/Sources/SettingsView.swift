import AppKit
import SwiftUI
import UnrealityCore

/// The Settings window (SwiftUI `Settings` scene), opened from the status
/// popover or with Command-comma while the app is active. Sections for later
/// milestones are stubs. Values persist through `SettingsModel`; exclusions
/// through `BlocklistSettingsModel`.
struct SettingsView: View {
    let model: AppModel

    var body: some View {
        TabView {
            GeneralSettingsTab(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            CaptureSettingsTab(settings: model.settings)
                .tabItem { Label("Capture", systemImage: "camera.viewfinder") }
            PermissionsSettingsTab(capture: model.capture)
                .tabItem { Label("Permissions", systemImage: "lock.shield") }
            PrivacySettingsTab(
                settings: model.settings, dataExport: model.dataExport, dataDeletion: model.dataDeletion
            )
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
            BlocklistSettingsTab(model: model.blocklist)
                .tabItem { Label("Exclusions", systemImage: "nosign") }
            AISettingsTab(summaryStatus: model.summaryStatus)
                .tabItem { Label("AI", systemImage: "sparkles") }
        }
        .frame(width: 480)
        .frame(minHeight: 300)
    }
}

private struct GeneralSettingsTab: View {
    let model: AppModel

    var body: some View {
        Form {
            LaunchAtLoginSection(launchAtLogin: model.launchAtLogin)
            Section {
                LabeledContent("Pause or resume capture") {
                    Text(model.pauseHotkeyController.hotkey.displayString)
                        .font(.body.monospaced())
                        .accessibilityLabel(model.pauseHotkeyController.hotkey.spokenDescription)
                }
                if model.isPauseHotkeyUnavailable {
                    Text("This shortcut could not be registered. Use the menu-bar icon to pause and resume.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Keyboard shortcut")
            } footer: {
                Text("Changing the shortcut is not supported yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Launch-at-login toggle. The status always comes from macOS: it is
/// re-read when the tab appears and whenever the app becomes active again,
/// for example after the user changes it in System Settings.
private struct LaunchAtLoginSection: View {
    let launchAtLogin: LaunchAtLoginModel

    var body: some View {
        Section {
            Toggle(
                "Open \(AppIdentity.displayName) at login",
                isOn: Binding(get: { launchAtLogin.isEnabled }, set: { launchAtLogin.setEnabled($0) })
            )
            if launchAtLogin.status == .requiresApproval {
                Text(
                    "macOS needs your approval before \(AppIdentity.displayName) can open at login. "
                        + "Turn it on in System Settings > General > Login Items."
                )
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Login Items Settings…") {
                    launchAtLogin.openLoginItemsSettings()
                }
            }
            if let error = launchAtLogin.lastError {
                Text(errorMessage(error))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Startup")
        } footer: {
            Text("Off by default. You can also change this in System Settings > General > Login Items.")
                .foregroundStyle(.secondary)
        }
        .onAppear { launchAtLogin.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private func errorMessage(_ error: LoginItemError) -> String {
        let action = error.operation == .register ? "turn on" : "turn off"
        return "macOS could not \(action) opening at login (error \(error.code)). "
            + "Launch at login may need a signed copy of \(AppIdentity.displayName) in the Applications folder."
    }
}

private struct CaptureSettingsTab: View {
    let settings: SettingsModel

    var body: some View {
        Form {
            Section {
                MinutesStepper(
                    title: "Idle after",
                    value: settings.binding(for: AppSettings.idleThresholdMinutes),
                    range: AppSettings.idleThresholdRange
                )
            } header: {
                Text("Idle detection")
            } footer: {
                Text(
                    "Time without keyboard, mouse or trackpad input before you count as idle. "
                        + "Idle time is recorded without an app or window. Activity capture is not switched on yet."
                )
                    .foregroundStyle(.secondary)
            }
            Section {
                Stepper(
                    value: settings.binding(for: AppSettings.duplicateFrameTolerancePermille),
                    in: AppSettings.duplicateFrameToleranceRange
                ) {
                    LabeledContent(
                        "Skip a screenshot when the screen changed by at most",
                        value: changedShare(settings[AppSettings.duplicateFrameTolerancePermille])
                    )
                }
            } header: {
                Text("Screen capture")
            } footer: {
                Text(
                    "A screenshot is skipped when at most this share of the screen changed since the last one kept, "
                        + "so a blinking cursor or a ticking clock does not cause a new one. "
                        + "Screen capture is not switched on yet."
                )
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// Thousandths of the screen, e.g. 5 -> "0.5% of the screen", 0 -> "only unchanged screens".
    private func changedShare(_ permille: Int) -> String {
        guard permille > 0 else { return "nothing (unchanged screens only)" }
        let share = (Double(permille) / 1000).formatted(.percent.precision(.fractionLength(0...1)))
        return "\(share) of the screen"
    }
}

private struct PrivacySettingsTab: View {
    let settings: SettingsModel
    let dataExport: DataExportModel?
    let dataDeletion: DeleteAllDataModel?

    var body: some View {
        Form {
            Section {
                Stepper(
                    value: settings.binding(for: AppSettings.rawCaptureRetentionHours),
                    in: AppSettings.rawCaptureRetentionRange
                ) {
                    LabeledContent(
                        "Keep raw screenshots for",
                        value: hours(settings[AppSettings.rawCaptureRetentionHours])
                    )
                }
                Stepper(
                    value: settings.binding(for: AppSettings.contentRetentionDays),
                    in: AppSettings.contentRetentionRange
                ) {
                    LabeledContent(
                        "Keep thumbnails, text, camera checks and activity for",
                        value: days(settings[AppSettings.contentRetentionDays])
                    )
                }
            } header: {
                Text("Retention")
            } footer: {
                Text(
                    "Screenshots, screen text, activity, camera checks and summaries are deleted "
                        + "when these periods end, while Unreality is running."
                )
                    .foregroundStyle(.secondary)
            }
            DataExportSection(model: dataExport, isDeleting: dataDeletion?.state == .deleting)
            DeleteAllDataSection(model: dataDeletion, isExporting: dataExport?.state == .exporting)
        }
        .formStyle(.grouped)
    }

    private func hours(_ count: Int) -> String { count == 1 ? "1 hour" : "\(count) hours" }
    private func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }
}

private struct AISettingsTab: View {
    let summaryStatus: SummaryStatusModel

    var body: some View {
        Form {
            Section("Summaries") {
                Text(
                    "The switch for AI summaries and the Claude API key arrive in a later milestone (#39). "
                        + "The key will be stored in the Keychain, never in settings. Until then nothing is sent."
                )
                    .foregroundStyle(.secondary)
                if let message = summaryStatus.message {
                    Text(message)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct MinutesStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        Stepper(value: $value, in: range) {
            LabeledContent(title, value: value == 1 ? "1 minute" : "\(value) minutes")
        }
    }
}

extension SettingsModel {
    /// A SwiftUI binding that reads and writes `key` through the model.
    func binding<Value>(for key: SettingKey<Value>) -> Binding<Value> {
        Binding(get: { self[key] }, set: { self[key] = $0 })
    }
}

extension Hotkey {
    /// VoiceOver text, e.g. "Control Option Command P".
    var spokenDescription: String {
        let names: [(Modifiers, String)] = [
            (.control, "Control"), (.option, "Option"), (.shift, "Shift"), (.command, "Command")
        ]
        return (names.filter { modifiers.contains($0.0) }.map(\.1) + [keyLabel]).joined(separator: " ")
    }
}
