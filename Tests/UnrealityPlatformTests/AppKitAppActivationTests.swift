import AppKit
import Testing
import UnrealityCore
import UnrealityPlatform

@MainActor
@Suite("AppKitAppActivation")
struct AppKitAppActivationTests {
    private func window(identifier: String?) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        window.identifier = identifier.map { NSUserInterfaceItemIdentifier(rawValue: $0) }
        return window
    }

    @Test("recognises SwiftUI's settings window by its identifier")
    func recognisesSettingsWindow() {
        #expect(AppKitAppActivation.isSwiftUISettingsWindow(window(identifier: "com_apple_SwiftUI_Settings_window")))
        #expect(!AppKitAppActivation.isSwiftUISettingsWindow(window(identifier: "main")))
        #expect(!AppKitAppActivation.isSwiftUISettingsWindow(window(identifier: nil)))
    }

    @Test("reports only the settings window closing")
    func reportsSettingsWindowClose() {
        let activation = AppKitAppActivation()
        var closes = 0
        activation.onSettingsWindowClose = { closes += 1 }
        let other = window(identifier: "main")
        let settings = window(identifier: AppKitAppActivation.swiftUISettingsWindowIdentifier)
        // Posted on the main thread, so the main-queue observer runs before
        // `post` returns.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: other)
        #expect(closes == 0)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settings)
        #expect(closes == 1)
        withExtendedLifetime(activation) {}
    }
}
