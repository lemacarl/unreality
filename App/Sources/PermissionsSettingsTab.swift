import AppKit
import SwiftUI
import UnrealityCore

/// Settings > Permissions (#41): every macOS permission Unreality uses, its
/// state, what still works without it, and buttons to ask macOS or open
/// its page in System Settings. States are read without prompting when the
/// tab appears and whenever the app becomes active (for example after a
/// change in System Settings); a prompt is shown only from a button press.
/// Memory-only; nothing here is stored.
struct PermissionsSettingsTab: View {
    let capture: CaptureServices?

    var body: some View {
        Form {
            if let capture {
                ForEach(capture.permissionRows) { row in
                    PermissionSection(row: row, capture: capture)
                }
            } else {
                Section {
                    Text("Permissions cannot be shown: the database could not be opened, so capture is off.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { capture?.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            capture?.refreshPermissions()
        }
    }
}

private struct PermissionSection: View {
    let row: PermissionRow
    let capture: CaptureServices

    var body: some View {
        Section {
            LabeledContent(row.permission.title) {
                Label(row.status.label, systemImage: row.status.symbolName)
                    .foregroundStyle(row.status.isSatisfied ? Color.secondary : Color.orange)
            }
            .accessibilityElement(children: .combine)
            caption(row.permission.purpose)
            if let effect = row.effect {
                caption("Without it: \(effect)")
            }
            if row.permission == .automation {
                AutomationBrowsers(row: row, capture: capture)
            }
            ForEach(row.actions, id: \.self) { action in
                actionButton(action)
            }
            if row.permission == .screenRecording, !row.status.isSatisfied {
                // macOS may keep reporting the old refusal until asked again (#29).
                let retry = row.actions.contains(.checkAgain) ? "Check Again" : "Allow Screen Recording"
                let app = AppIdentity.displayName
                caption("After switching \(app) on there, you can choose Later if macOS offers to quit it. "
                    + "If screenshots do not resume, click \(retry) or quit and reopen \(app).")
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: PermissionAction) -> some View {
        let title = row.permission.title
        switch action {
        case .request:
            // Automation is asked per browser, in `AutomationBrowsers`.
            if row.permission == .screenRecording {
                Button("Allow Screen Recording…") { capture.requestScreenRecording() }
                    .accessibilityHint("Asks macOS for Screen Recording; macOS shows its prompt only the first time")
            } else if row.permission == .accessibility {
                Button("Allow Accessibility…") { capture.requestAccessibility() }
                    .accessibilityHint("Shows the macOS Accessibility prompt")
            }
        case .checkAgain:
            Button("Check Again…") { capture.requestScreenRecording() }
                .accessibilityHint("Asks macOS whether \(title) is on again; may show the macOS prompt")
        case .openSettings:
            // Secondary next to a request: macOS lists Unreality on some
            // pages (Camera, Automation) only after it has asked.
            Button("Open \(title) Settings…") { capture.openSettings(for: row.permission) }
                .buttonStyle(.link)
                .accessibilityHint("Opens Privacy & Security, \(title), in System Settings")
        }
    }
}

/// The running supported browsers, each with its Automation state and, if
/// undecided, a button that alone shows the macOS prompt for it.
private struct AutomationBrowsers: View {
    let row: PermissionRow
    let capture: CaptureServices

    var body: some View {
        let requesting = capture.browserAutomation.requestingBundleID
        if requesting != nil {
            caption("Answer the macOS prompt to continue.")
        }
        ForEach(row.browsers) { browser in
            LabeledContent(browser.name) {
                if browser.permission == .notDetermined {
                    Button("Allow…") { capture.requestAutomation(for: browser) }
                        .disabled(requesting != nil)
                        .accessibilityLabel("Allow \(browser.name)")
                        .accessibilityHint("Shows the macOS Automation prompt for \(browser.name)")
                } else {
                    Text(browser.permission.settingsLabel)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension PermissionStatus {
    /// SF Symbol shown next to the status.
    var symbolName: String {
        switch self {
        case .granted: "checkmark.circle.fill"
        case .noBrowserRunning, .notUsed: "minus.circle"
        case .off, .denied, .lost, .partial, .restricted: "exclamationmark.triangle.fill"
        }
    }
}

extension BrowserAutomationPermission {
    /// A browser's state in Settings > Permissions.
    var settingsLabel: String {
        switch self {
        case .granted: "On"
        case .denied: "Denied"
        case .notDetermined: "Not asked yet"
        case .notRunning, .notApplicable, .unknown: "Unknown"
        }
    }
}

private func caption(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}
