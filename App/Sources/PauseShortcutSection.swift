import SwiftUI
import UnrealityCore

/// Settings > General "Keyboard shortcut" section (#59): shows the pause
/// shortcut, whether it is known to work, and a test that consumes the next
/// press instead of pausing.
struct PauseShortcutSection: View {
    let check: PauseHotkeyCheck

    var body: some View {
        Section {
            // Lifecycle modifiers sit on this one stable row: on a Section
            // in a grouped Form they would run once per row, and a row that
            // swaps (Test / Cancel) would cancel the test it just started.
            LabeledContent("Pause or resume capture") {
                Text(check.hotkey.displayString)
                    .font(.body.monospaced())
                    .accessibilityLabel(check.hotkey.spokenDescription)
            }
            .onChange(of: check.status) { _, status in
                guard [.testing, .verified, .notReceived].contains(status) else { return }
                AccessibilityNotification.Announcement(status.message(for: check.hotkey, spoken: true)).post()
            }
            .onDisappear { check.cancelTest() }
            Label(check.status.message(for: check.hotkey), systemImage: check.status.symbolName)
                .foregroundStyle(check.status.needsAttention ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(check.status.message(for: check.hotkey, spoken: true))
            // One stable row whose title changes, so no row appears or goes.
            Button(check.status == .testing ? "Cancel Test" : "Test Shortcut") {
                if check.status == .testing { check.cancelTest() } else { check.beginTest() }
            }
            .disabled(check.status != .testing && !check.status.isTestable)
            .accessibilityHint(
                "Then press the shortcut within \(PauseHotkeyStatus.testSeconds) seconds. "
                    + "That press does not pause or resume capture."
            )
        } header: {
            Text("Keyboard shortcut")
        } footer: {
            Text(
                "macOS does not tell \(AppIdentity.displayName) when another app or a system shortcut uses the same "
                    + "keys, so test the shortcut. The menu-bar icon always shows whether capture is paused. "
                    + "Changing the shortcut is not supported yet."
            )
                .foregroundStyle(.secondary)
        }
    }
}

extension PauseHotkeyStatus {
    /// ``PauseHotkeyCheck/testWindow`` in whole seconds, for display.
    @MainActor static var testSeconds: Int64 { PauseHotkeyCheck.testWindow.components.seconds }

    /// A test can start once the shortcut is registered.
    var isTestable: Bool {
        switch self {
        case .untested, .verified, .verifiedEarlier, .notReceived: true
        case .inactive, .unsupported, .unavailable, .testing: false
        }
    }

    var symbolName: String {
        switch self {
        case .verified, .verifiedEarlier: "checkmark.circle"
        case .testing: "keyboard"
        case .inactive: "circle.dashed"
        case .untested, .notReceived, .unavailable, .unsupported: "exclamationmark.triangle"
        }
    }

    /// Settings text for the shortcut's state.
    /// - Parameter spoken: names the keys in words for VoiceOver.
    @MainActor
    func message(for hotkey: Hotkey, spoken: Bool = false) -> String {
        let keys = spoken ? hotkey.spokenDescription : hotkey.displayString
        let fallback = "Use the menu-bar icon to pause and resume."
        switch self {
        case .inactive: return "Not registered yet."
        case let .unsupported(reason): return "This shortcut cannot work: \(reason.explanation). \(fallback)"
        case .unavailable: return "macOS refused this shortcut. \(fallback)"
        case .untested: return "Not tested yet. Another app may use the same keys."
        case .testing: return "Press \(keys) now. This press will not pause or resume capture."
        case .verified: return "Works: the test press reached \(AppIdentity.displayName)."
        case .verifiedEarlier: return "Worked when last tested. Test again if pressing it stops pausing capture."
        case .notReceived:
            return "No press arrived within \(Self.testSeconds) seconds. If you pressed it, another app or a "
                + "macOS shortcut probably uses these keys. \(fallback)"
        }
    }

    /// One-line status popover caption.
    func caption(for hotkey: Hotkey) -> String {
        let shortcut = hotkey.displayString
        switch self {
        case .verified, .verifiedEarlier, .testing, .inactive: return "Shortcut: \(shortcut)"
        case .untested: return "Shortcut \(shortcut) is not tested. Test it in Settings."
        case .notReceived: return "Shortcut \(shortcut) did not arrive in its test. Try again in Settings."
        case .unavailable, .unsupported: return "Shortcut \(shortcut) could not be registered."
        }
    }
}

extension HotkeyUnsupportedReason {
    var explanation: String {
        switch self {
        case .needsCommandOrControl: "it needs Command or Control"
        case .clashesWithAppShortcuts: "Command or Control plus one key belongs to app menus and text editing"
        case .reservedBySystem: "macOS uses it"
        }
    }
}
