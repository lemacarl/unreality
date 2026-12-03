import AppKit
import SwiftUI
import UnrealityCore

/// Settings > Privacy, "Browser sites" (#72): one switch per browser whose
/// page address Unreality can read. All are off by default. Safari is turned
/// on only after the user confirms that its private windows are recorded
/// like normal ones (``BrowserURLConfirmation``); macOS asks for Automation
/// only after a switch is on, and only from the "Allow…" button.
struct BrowserURLSettingsSection: View {
    let model: BrowserURLOptInModel
    let capture: CaptureServices?
    /// The browser waiting for the user to accept its private-window limit.
    @Binding var confirming: KnownBrowser?

    var body: some View {
        Section {
            ForEach(model.browsers, id: \.id) { browser in
                Toggle(browser.name, isOn: binding(for: browser))
                // Safari's limit is shown in the dialog before it turns on; the
                // unverified notes are informational, so shown from the start.
                if let note = BrowserURLOptInModel.privateWindowLimit(for: browser),
                   model.isEnabled(browser) || !BrowserURLOptInModel.requiresAcceptance(browser) {
                    caption(note)
                }
                if model.isEnabled(browser) {
                    automationState(for: browser)
                }
            }
        } header: {
            Text("Browser sites")
        } footer: {
            Text(
                "Off by default. A browser that is off is recorded by name and time only: no window title or page "
                    + "address, its windows are left out of every screenshot like an excluded app's, and it is "
                    + "sent no Apple Events. Turning one on records the address of the page in front (without the part "
                    + "after ? or #), its window titles, screenshots and screen text. Each switch covers the "
                    + "browser's other channels, such as Safari Technology Preview. Turning one off does not remove "
                    + "its Automation permission in System Settings."
            )
                .foregroundStyle(.secondary)
        }
    }

    /// Never a raw binding to the setting: Safari goes through the dialog.
    private func binding(for browser: KnownBrowser) -> Binding<Bool> {
        Binding {
            model.isEnabled(browser)
        } set: { isOn in
            if isOn, BrowserURLOptInModel.requiresAcceptance(browser) {
                confirming = browser
            } else {
                model.setEnabled(isOn, for: browser)
            }
        }
    }

    /// The Automation state of each running copy of `browser`, with the
    /// button that alone shows the macOS prompt while it is undecided.
    @ViewBuilder
    private func automationState(for browser: KnownBrowser) -> some View {
        if let capture {
            let requesting = capture.browserAutomation.requestingBundleID
            let entries = capture.browserAutomation.browsers.filter {
                KnownBrowser.matching(bundleID: $0.app.bundleID)?.id == browser.id
            }
            if requesting != nil, !entries.isEmpty {
                caption("Answer the macOS prompt to continue.")
            }
            ForEach(entries) { entry in
                LabeledContent("Automation for \(entry.name)") {
                    automationControl(entry, capture: capture, requesting: requesting != nil)
                }
            }
            if entries.isEmpty {
                caption("Automation is asked for here while \(browser.name) is running, unless it is excluded "
                    + "(Settings > Exclusions).")
            }
        }
    }

    @ViewBuilder
    private func automationControl(
        _ entry: BrowserAutomationEntry, capture: CaptureServices, requesting: Bool
    ) -> some View {
        switch entry.permission {
        case .notDetermined:
            Button("Allow…") { capture.requestAutomation(for: entry) }
                .disabled(requesting)
                .accessibilityLabel("Allow \(entry.name)")
                .accessibilityHint("Shows the macOS Automation prompt for \(entry.name)")
        case .denied:
            Button("Open Automation Settings…") { capture.openSettings(for: .automation) }
                .buttonStyle(.link)
                .accessibilityHint("Denied. Opens Privacy & Security, Automation, in System Settings")
        default:
            Text(entry.permission.settingsLabel)
                .foregroundStyle(.secondary)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Safari confirmation, and refreshing the browsers' Automation states.
/// Applied to the whole Form: a grouped Form makes rows (a section footer
/// too) only while they are on screen, so a dialog on a row may never show.
struct BrowserURLConfirmation: ViewModifier {
    let model: BrowserURLOptInModel
    let capture: CaptureServices?
    @Binding var confirming: KnownBrowser?

    func body(content: Content) -> some View {
        content
            .onAppear { capture?.refreshPermissions() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                capture?.refreshPermissions()
            }
            .confirmationDialog(
                "Read sites in Safari?", isPresented: isConfirming, titleVisibility: .visible,
                presenting: confirming
            ) { browser in
                Button("Turn On \(browser.name)") { model.setEnabled(true, for: browser, acceptedLimit: true) }
                Button("Cancel", role: .cancel) {}
            } message: { browser in
                Text(BrowserURLOptInModel.privateWindowLimit(for: browser) ?? "")
            }
    }

    private var isConfirming: Binding<Bool> {
        Binding { confirming != nil } set: { if !$0 { confirming = nil } }
    }
}
