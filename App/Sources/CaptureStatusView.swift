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
                statusCaption("Capture is unavailable: the database could not be opened.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // The menu-bar panel does not activate the app, so a grant made in
        // System Settings is read here rather than on activation.
        .onAppear { capture?.refreshPermissions() }
    }

    @ViewBuilder
    private func content(_ capture: CaptureServices) -> some View {
        ScreenRecordingStatus(capture: capture)
        if capture.coordinator.accessibilityTrust == .notTrusted {
            statusCaption("Accessibility is off: titles and browser sites are not read, and browsers are not captured.")
            Button("Allow Accessibility…") { capture.requestAccessibility() }
                .accessibilityHint("Shows the macOS Accessibility prompt")
        }
        BrowserAutomationStatus(capture: capture)
        if capture.runtime.retentionFailing {
            statusCaption("Old full-size screenshots could not be deleted; new ones are not kept until that works.")
        }
        if let reason = capture.runtime.lastSkipReason {
            statusCaption("Last screenshot skipped: \(reason.displayText)")
        }
        statusCaption("Screenshots stored since launch: \(capture.runtime.storedCount)")
    }
}

/// Screen Recording off (#29): never granted, or lost while running (the
/// user switched it off, or macOS 15 and later stopped it at their
/// re-confirmation, about once a month). Shows that screenshots are paused, a
/// link to System Settings (macOS prompts only once per app) and a button
/// that asks macOS again, which may show the prompt. Capture resumes by
/// itself once the permission reads granted again.
private struct ScreenRecordingStatus: View {
    let capture: CaptureServices

    var body: some View {
        switch capture.controller.access {
        case .granted:
            EmptyView()
        case .notGranted:
            statusCaption("Screen Recording is off, so no screenshots are taken.")
            Button("Allow Screen Recording…") { capture.requestScreenRecording() }
                .accessibilityHint("Asks macOS for Screen Recording; macOS shows its prompt only the first time")
            settings(retry: "Allow Screen Recording")
        case .lost:
            Label("Screenshots paused", systemImage: "exclamationmark.triangle")
                .font(.caption.weight(.semibold))
            statusCaption(
                "Screen Recording is off for Unreality, so screenshots are paused (macOS 15 and later ask "
                    + "about once a month). Activity is still tracked."
            )
            settings(retry: "Check Again")
            Button("Check Again…") { capture.requestScreenRecording() }
                .accessibilityHint("Asks macOS whether Screen Recording is on again; may show the macOS prompt")
        }
    }

    /// The settings link, and what to do if capture does not resume (`retry`
    /// names the button that asks macOS again).
    @ViewBuilder
    private func settings(retry: String) -> some View {
        Button("Open Screen Recording Settings…") { capture.openSettings(for: .screenRecording) }
            .accessibilityHint("Opens Privacy & Security, Screen Recording, in System Settings")
        statusCaption("After switching Unreality on there, you can choose Later if macOS offers to quit it. "
            + "If screenshots do not resume, click \(retry) or quit and reopen Unreality.")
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
            statusCaption("Without Automation, sites in these browsers are not checked, so they are not captured.")
            if model.requestingBundleID != nil {
                statusCaption("Answer the macOS prompt to continue.")
            }
            ForEach(browsers) { browser in
                if browser.permission == .notDetermined {
                    Button("Allow \(browser.name)…") { capture.requestAutomation(for: browser) }
                        .disabled(model.requestingBundleID != nil)
                        .accessibilityHint("Shows the macOS Automation prompt for \(browser.name)")
                } else {
                    statusCaption("\(browser.name) is denied in System Settings.")
                }
            }
            if browsers.contains(where: { $0.permission == .denied }) {
                Button("Open Automation Settings…") { capture.openSettings(for: .automation) }
                    .accessibilityHint("Opens Privacy & Security, Automation, in System Settings")
            }
        }
    }
}

extension ScreenCaptureSkipReason {
    /// Short popover text; names no app, window or site.
    var displayText: String {
        switch self {
        case .noTrackedActivity: "nothing tracked in front (paused, excluded or no app)"
        case .uncheckedSite: "a browser site that could not be checked"
        case .browserAutomationOff: "a browser site that could not be checked (Automation is off for that browser)"
        case .browserURLsOff: "a browser whose site reading is off (Settings > Privacy)"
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

/// Secondary caption text used throughout the capture status.
private func statusCaption(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
}
