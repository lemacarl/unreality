import SwiftUI
import UnrealityCore

/// Settings > Privacy, "Browser sites" (#72): one switch per browser whose
/// page address Unreality can read. All are off by default. Safari is turned
/// on only after the user confirms that its private windows are recorded
/// like normal ones; macOS asks for Automation only after a switch is on.
struct BrowserURLSettingsSection: View {
    let model: BrowserURLOptInModel
    let capture: CaptureServices?
    @State private var confirming: KnownBrowser?

    var body: some View {
        Section {
            ForEach(model.browsers, id: \.id) { browser in
                Toggle(browser.name, isOn: binding(for: browser))
                if model.isEnabled(browser) {
                    if let note = BrowserURLOptInModel.privateWindowLimit(for: browser) {
                        caption(note)
                    }
                    automationState(for: browser)
                }
            }
        } header: {
            Text("Browser sites")
        } footer: {
            Text(
                "Off by default. For a browser that is off, only its name and time are recorded: no window "
                    + "title, page address or screenshot, and macOS is not asked for Automation. Turning one on "
                    + "records the address of the page in front (without the part after ? or #)."
            )
                .foregroundStyle(.secondary)
                // On the one footer view: modifiers on a Section apply to each of its rows.
                .onAppear { capture?.refreshPermissions() }
                .confirmationDialog(
                    "Read sites in Safari?", isPresented: isConfirming, titleVisibility: .visible,
                    presenting: confirming
                ) { browser in
                    Button("Turn On Safari") { model.setEnabled(true, for: browser, acceptedLimit: true) }
                    Button("Cancel", role: .cancel) {}
                } message: { browser in
                    Text(BrowserURLOptInModel.privateWindowLimit(for: browser) ?? "")
                }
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

    private var isConfirming: Binding<Bool> {
        Binding { confirming != nil } set: { if !$0 { confirming = nil } }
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
            ForEach(entries) { entry in
                LabeledContent("Automation for \(entry.name)") {
                    if entry.permission == .notDetermined {
                        Button("Allow…") { capture.requestAutomation(for: entry) }
                            .disabled(requesting != nil)
                            .accessibilityHint("Shows the macOS Automation prompt for \(entry.name)")
                    } else {
                        Text(entry.permission.settingsLabel)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if entries.isEmpty {
                caption("Open \(browser.name), then allow Automation for it here or in Settings > Permissions.")
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
