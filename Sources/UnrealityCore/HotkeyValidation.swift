/// Why a combination cannot serve as a global shortcut (#59). Checked before
/// registration, because `RegisterEventHotKey` accepts many combinations that
/// then never reach the app.
public enum HotkeyUnsupportedReason: Sendable, Hashable {
    /// No Command or Control: macOS 15 and later refuse global shortcuts
    /// whose only modifiers are Option and/or Shift, and a bare key or
    /// Shift-key would swallow ordinary typing.
    case needsCommandOrControl
    /// Command plus a key alone: every app's menus use these (Command-C,
    /// Command-Q), so a global binding would take them from the user.
    case clashesWithMenuShortcuts
    /// macOS keeps this combination for itself (app switcher, Spotlight,
    /// input sources, screenshots, Force Quit, lock screen).
    case reservedBySystem
}

extension Hotkey {
    /// Virtual key codes (`kVK_*`) used by ``reservedBySystem``.
    private enum Key {
        static let three: UInt32 = 20, four: UInt32 = 21, five: UInt32 = 23, six: UInt32 = 22
        static let quit: UInt32 = 12, tab: UInt32 = 48, space: UInt32 = 49, grave: UInt32 = 50, escape: UInt32 = 53
    }

    /// Combinations macOS handles itself before any app sees them, with the
    /// default system shortcuts. Users may have remapped them; the in-app
    /// test (``PauseHotkeyCheck``) covers what this list cannot know.
    static let reservedBySystem: Set<Hotkey> = {
        let combos: [(UInt32, Modifiers)] = [
            (Key.tab, [.command]), (Key.tab, [.command, .shift]), // app switcher
            (Key.grave, [.command]), (Key.grave, [.command, .shift]), // window cycling
            (Key.space, [.command]), (Key.space, [.command, .option]), // Spotlight, Finder search
            (Key.space, [.control]), (Key.space, [.control, .option]), // input sources
            (Key.three, [.command, .shift]), (Key.four, [.command, .shift]), // screenshots
            (Key.five, [.command, .shift]), (Key.six, [.command, .shift]),
            (Key.three, [.command, .shift, .control]), (Key.four, [.command, .shift, .control]),
            (Key.escape, [.command, .option]), // Force Quit
            (Key.quit, [.command, .control]) // Lock Screen
        ]
        return Set(combos.map { Hotkey(keyCode: $0.0, modifiers: $0.1, keyLabel: "") })
    }()

    /// Why this combination cannot be the global pause shortcut, or `nil`
    /// when it may be registered. A `nil` result does not prove the shortcut
    /// works: another app may hold it, which only a test press shows.
    public var unsupportedReason: HotkeyUnsupportedReason? {
        if modifiers.isDisjoint(with: [.command, .control]) { return .needsCommandOrControl }
        if Self.reservedBySystem.contains(self) { return .reservedBySystem }
        if modifiers == [.command] { return .clashesWithMenuShortcuts }
        return nil
    }
}
