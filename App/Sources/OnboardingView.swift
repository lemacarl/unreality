import AppKit
import SwiftUI
import UnrealityCore
import UnrealityPlatform

/// First-run onboarding (#40): one page of `OnboardingContent` at a time,
/// with Back and Continue, and "Start Capture" on the last page. All logic
/// lives in `OnboardingModel`; capture starts from its finish handler.
struct OnboardingView: View {
    let model: OnboardingModel
    /// Called after the user finished, to close the window.
    let onFinished: () -> Void

    var body: some View {
        let page = model.currentPage
        VStack(alignment: .leading, spacing: 16) {
            Text(model.progressDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(page.title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text(page.summary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(page.points, id: \.self) { point in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").accessibilityHidden(true)
                            Text(point).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if !model.isFirstPage {
                    Button("Back") { model.back() }
                }
                Spacer()
                if model.isLastPage {
                    Button("Start Capture") {
                        model.finish()
                        onFinished()
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint("Finishes the overview and starts recording")
                } else {
                    Button("Continue") { model.next() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480, height: 440, alignment: .topLeading)
        .id(page.id)
        .onChange(of: model.index) {
            // Tell VoiceOver the page changed.
            NSAccessibility.post(
                element: NSApplication.shared, notification: .announcementRequested,
                userInfo: [.announcement: "\(model.progressDescription): \(model.currentPage.title)"]
            )
        }
    }
}

/// Shows `OnboardingView` in its own window, in front of other apps, and
/// closes it once the user finished. A menu-bar-only (`LSUIElement`) app
/// becomes a regular app while the window is open, as for settings (#66).
/// Only one of the two windows promotes the app (the other finds it regular
/// already), so the accessory policy is restored only once neither is open:
/// this controller checks for a visible settings window when it closes, and
/// `AppModel` calls ``settingsWindowDidClose()`` after the settings
/// presenter's own restore.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let model: OnboardingModel
    private var window: NSWindow?
    private var didPromoteToRegular = false
    /// Closed while settings was open: restore the policy when settings closes.
    private var restoresAfterSettings = false

    init(model: OnboardingModel) {
        self.model = model
    }

    /// Opens (or re-focuses) the window; does nothing once onboarding is
    /// complete.
    func show() {
        guard !model.isComplete else { return }
        let window = window ?? makeWindow()
        self.window = window
        let app = NSApplication.shared
        // Closed earlier while settings was open: this window owns the restore again.
        if restoresAfterSettings {
            restoresAfterSettings = false
            didPromoteToRegular = true
        }
        if app.activationPolicy() == .accessory {
            app.setActivationPolicy(.regular)
            didPromoteToRegular = true
        }
        app.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let view = OnboardingView(model: model) { [weak self] in self?.window?.close() }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Welcome to \(AppIdentity.displayName)"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        guard didPromoteToRegular else { return }
        didPromoteToRegular = false
        let settingsOpen = NSApplication.shared.windows.contains {
            $0.isVisible && AppKitAppActivation.isSwiftUISettingsWindow($0)
        }
        if settingsOpen {
            restoresAfterSettings = true
        } else {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    /// After the settings window closed (and its presenter restored the
    /// policy if it had promoted the app): keep the app regular while this
    /// window is open, or restore the accessory policy this window left.
    func settingsWindowDidClose() {
        let app = NSApplication.shared
        if window != nil {
            if app.activationPolicy() == .accessory {
                app.setActivationPolicy(.regular)
                didPromoteToRegular = true
            }
        } else if restoresAfterSettings {
            restoresAfterSettings = false
            app.setActivationPolicy(.accessory)
        }
    }
}
