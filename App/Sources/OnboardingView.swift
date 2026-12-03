import AppKit
import SwiftUI
import UnrealityCore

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
            VStack(alignment: .leading, spacing: 8) {
                ForEach(page.points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").accessibilityHidden(true)
                        Text(point).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                if !model.isFirstPage {
                    Button("Back") { model.back() }
                        .keyboardShortcut(.cancelAction)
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
        .frame(width: 480, height: 400, alignment: .topLeading)
        .id(page.id)
    }
}

/// Shows `OnboardingView` in its own window, in front of other apps, and
/// closes it once the user finished. A menu-bar-only (`LSUIElement`) app
/// becomes a regular app while the window is open, as for settings (#66).
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let model: OnboardingModel
    /// The settings window presenter; the accessory policy is restored on
    /// close only if settings did not promote the app meanwhile.
    private let settingsWindow: SettingsWindowPresenter
    private var window: NSWindow?
    private var didPromoteToRegular = false

    init(model: OnboardingModel, settingsWindow: SettingsWindowPresenter) {
        self.model = model
        self.settingsWindow = settingsWindow
    }

    /// Opens (or re-focuses) the window; does nothing once onboarding is
    /// complete.
    func show() {
        guard !model.isComplete else { return }
        let window = window ?? makeWindow()
        self.window = window
        let app = NSApplication.shared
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
        if !settingsWindow.didPromoteToRegular {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }
}
