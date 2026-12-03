/// Why a combination cannot serve as a global shortcut (#59). Checked before
/// registration, because `RegisterEventHotKey` accepts many combinations that
/// then never reach the app.
public enum HotkeyUnsupportedReason: Sendable, Hashable {
    /// No Command or Control: macOS 15 and later refuse Option-only and
    /// Option-Shift-only shortcuts, and a bare key or Shift-key would
    /// swallow ordinary typing. Bare function keys are
    /// refused too, for one simple rule (rebinding, #13, may relax it).
    case needsCommandOrControl
    /// Command or Control plus a key alone: app menus use the Command ones
    /// (Command-C, Command-Q), text editing and Terminal the Control ones
    /// (Control-A, Control-C), so a global binding would take them away.
    /// Only these densest clashes are refused; combinations with more
    /// modifiers can still clash (Command-Shift-Z), which the test shows.
    case clashesWithAppShortcuts
    /// macOS keeps this combination for itself (app switcher, Spotlight,
    /// input sources, screenshots, Force Quit, lock screen).
    case reservedBySystem
}

extension Hotkey {
    /// Virtual key codes (`kVK_*`) used by ``reservedBySystem``.
    private enum Key {
        static let three: UInt32 = 20, four: UInt32 = 21, five: UInt32 = 23, six: UInt32 = 22
        static let quit: UInt32 = 12, tab: UInt32 = 48, space: UInt32 = 49, grave: UInt32 = 50, escape: UInt32 = 53
        static let dock: UInt32 = 2, isoSection: UInt32 = 10, functionTwo: UInt32 = 120, functionThree: UInt32 = 99
        static let arrows: [UInt32] = [123, 124, 125, 126] // left, right, down, up
    }

    /// Combinations macOS handles itself before any app sees them, with the
    /// default system shortcuts. Users may have remapped them; the in-app
    /// test (``PauseHotkeyCheck``) covers what this list cannot know.
    static let reservedBySystem: Set<Hotkey> = {
        let combos: [(UInt32, Modifiers)] = [
            (Key.tab, [.command]), (Key.tab, [.command, .shift]), // app switcher
            (Key.grave, [.command]), (Key.grave, [.command, .shift]), // window cycling
            (Key.isoSection, [.command]), (Key.isoSection, [.command, .shift]), // window cycling, ISO keyboards
            (Key.space, [.command]), (Key.space, [.command, .option]), // Spotlight, Finder search
            (Key.space, [.control]), (Key.space, [.control, .option]), // input sources
            (Key.space, [.control, .command]), // Character Viewer
            (Key.functionTwo, [.control]), (Key.functionThree, [.control]), // focus menu bar, Dock
            (Key.three, [.command, .shift]), (Key.four, [.command, .shift]), // screenshots
            (Key.five, [.command, .shift]), (Key.six, [.command, .shift]),
            (Key.three, [.command, .shift, .control]), (Key.four, [.command, .shift, .control]),
            (Key.escape, [.command, .option]), (Key.dock, [.command, .option]), // Force Quit, Dock hiding
            (Key.quit, [.command, .control]) // Lock Screen
        ]
        let spaces = Key.arrows.map { ($0, Modifiers.control) } // Mission Control, App Exposé, Spaces
        return Set((combos + spaces).map { Hotkey(keyCode: $0.0, modifiers: $0.1, keyLabel: "") })
    }()

    /// Why this combination cannot be the global pause shortcut, or `nil`
    /// when it may be registered. A `nil` result does not prove the shortcut
    /// works: another app may hold it, which only a test press shows.
    public var unsupportedReason: HotkeyUnsupportedReason? {
        if modifiers.isDisjoint(with: [.command, .control]) { return .needsCommandOrControl }
        if Self.reservedBySystem.contains(self) { return .reservedBySystem }
        if modifiers == [.command] || modifiers == [.control] { return .clashesWithAppShortcuts }
        return nil
    }
}
