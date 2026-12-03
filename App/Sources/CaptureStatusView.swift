import SwiftUI
import UnrealityCore

/// Capture status in the menu-bar popover (#108): missing permissions, with
/// buttons that show the system prompt only when pressed, the last reason a
/// screenshot was skipped, and retention problems. Memory-only state; nothing
/// here is stored.
struct CaptureStatusView: View {
    let capture: CaptureServices?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let capture {
                content(capture)
            } else {
                caption("Capture is unavailable: the database could not be opened.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // The menu-bar panel does not activate the app, so a grant made in
        // System Settings is read here rather than on activation.
        .onAppear { capture?.refreshPermissions() }
    }

    @ViewBuilder
    private func content(_ capture: CaptureServices) -> some View {
        if capture.controller.permission == .notGranted {
            caption("Screen Recording is off, so no screenshots are taken.")
            Button("Allow Screen Recording…") { capture.requestScreenRecording() }
                .accessibilityHint("Shows the macOS Screen Recording prompt")
        }
        if capture.coordinator.accessibilityTrust == .notTrusted {
            caption("Accessibility is off: titles and browser sites are not read, and browsers are not captured.")
            Button("Allow Accessibility…") { capture.requestAccessibility() }
                .accessibilityHint("Shows the macOS Accessibility prompt")
        }
        BrowserAutomationStatus(capture: capture)
        if capture.runtime.retentionFailing {
            caption("Old full-size screenshots could not be deleted; new ones are not kept until that works.")
        }
        if let reason = capture.runtime.lastSkipReason {
            caption("Last screenshot skipped: \(reason.displayText)")
        }
        caption("Screenshots stored since launch: \(capture.runtime.storedCount)")
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// Running browsers without Automation (#142): a button per undecided
/// browser that shows the macOS prompt when pressed, and a link to System
/// Settings for denied ones. Shows nothing when every running browser is
/// granted or none is running.
private struct BrowserAutomationStatus: View {
    let capture: CaptureServices

    var body: some View {
        let model = capture.browserAutomation
        let browsers = model.browsersNeedingAccess
        if !browsers.isEmpty {
            caption("Without Automation, sites in these browsers are not checked, so they are not captured.")
            if model.requestingBundleID != nil {
                caption("Answer the macOS prompt to continue.")
            }
            ForEach(browsers) { browser in
                if browser.permission == .notDetermined {
                    Button("Allow \(browser.name)…") { capture.requestAutomation(for: browser) }
                        .disabled(model.requestingBundleID != nil)
                        .accessibilityHint("Shows the macOS Automation prompt for \(browser.name)")
                } else {
                    caption("\(browser.name) is denied in System Settings.")
                }
            }
            if browsers.contains(where: { $0.permission == .denied }) {
                Button("Open Automation Settings…") { capture.openAutomationSettings() }
                    .accessibilityHint("Opens Privacy & Security, Automation, in System Settings")
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

extension ScreenCaptureSkipReason {
    /// Short popover text; names no app, window or site.
    var displayText: String {
        switch self {
        case .noTrackedActivity: "nothing tracked in front (paused, excluded or no app)"
        case .uncheckedSite: "a browser site that could not be checked"
        case .browserAutomationOff: "a browser site that could not be checked (Automation is off for that browser)"
        case .permissionNotGranted: "Screen Recording is not allowed"
        case .busy: "the previous screenshot was still running"
        case .superseded: "the activity changed while it was taken"
        case .failed: "macOS could not take it"
        case .timedOut: "macOS did not return it in time"
        case .screenLocked: "the screen is locked or asleep"
        case .idle: "no recent input"
        case .lowPower: "Low Power Mode or low battery"
        }
    }
}
