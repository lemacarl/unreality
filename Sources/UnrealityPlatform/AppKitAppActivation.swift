import AppKit
import os
import UnrealityCore

/// `AppActivation` backed by `NSApplication` (#66). Also reports when the
/// settings window closes, so `SettingsWindowPresenter` can restore the
/// accessory policy.
///
/// The settings window is recognised by `isSettingsWindow`. The default
/// matches the identifier SwiftUI gives its `Settings` scene window
/// (`com_apple_SwiftUI_Settings_window`); this is not public API, so if a
/// macOS release renames it, the window still opens (activation does that)
/// but is not ordered front explicitly and the Dock icon stays until quit.
@MainActor
public final class AppKitAppActivation: AppActivation {
    /// SwiftUI's identifier for the `Settings` scene window.
    public static let swiftUISettingsWindowIdentifier = "com_apple_SwiftUI_Settings_window"

    /// Called when a window matching `isSettingsWindow` closes.
    public var onSettingsWindowClose: (@MainActor () -> Void)?
    private let application: NSApplication
    private let isSettingsWindow: @MainActor (NSWindow) -> Bool
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "settings-window")
    // `nonisolated(unsafe)` only so `deinit` can remove it: it is set once
    // in `init`, and deinit has exclusive access.
    nonisolated(unsafe) private var closeObserver: NSObjectProtocol?

    public init(
        application: NSApplication = .shared,
        isSettingsWindow: @escaping @MainActor (NSWindow) -> Bool = AppKitAppActivation.isSwiftUISettingsWindow
    ) {
        self.application = application
        self.isSettingsWindow = isSettingsWindow
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            // Delivered on the main queue, so the window is only touched on
            // the main thread.
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window, self.isSettingsWindow(window) else { return }
                self.onSettingsWindowClose?()
            }
        }
    }

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    public static func isSwiftUISettingsWindow(_ window: NSWindow) -> Bool {
        window.identifier?.rawValue == swiftUISettingsWindowIdentifier
    }

    public var activationPolicy: AppActivationPolicy {
        application.activationPolicy() == .regular ? .regular : .accessory
    }

    public func setActivationPolicy(_ policy: AppActivationPolicy) {
        application.setActivationPolicy(policy == .regular ? .regular : .accessory)
    }

    public func activate() {
        application.activate()
    }

    @discardableResult
    public func orderSettingsWindowFront() -> Bool {
        guard let window = application.windows.first(where: isSettingsWindow) else {
            logger.notice("No settings window found to order front")
            return false
        }
        window.makeKeyAndOrderFront(nil)
        // Also works when macOS declined to activate the app.
        window.orderFrontRegardless()
        return true
    }

    public func onNextRunLoopTurn(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { work() }
        }
    }
}
