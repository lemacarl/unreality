import Testing
import UnrealityCore

@Suite("Hotkey validation (#59)")
struct HotkeyValidationTests {
    private func hotkey(_ keyCode: UInt32, _ modifiers: Hotkey.Modifiers) -> Hotkey {
        Hotkey(keyCode: keyCode, modifiers: modifiers, keyLabel: "")
    }

    @Test("the default shortcut is supported")
    func defaultSupported() {
        #expect(Hotkey.defaultPause.unsupportedReason == nil)
        #expect(hotkey(35, [.control, .shift]).unsupportedReason == nil)
        #expect(hotkey(0, [.command, .shift]).unsupportedReason == nil)
    }

    @Test("shortcuts without Command or Control are rejected", arguments: [
        Hotkey.Modifiers(), [.shift], [.option], [.option, .shift]
    ])
    func needsCommandOrControl(_ modifiers: Hotkey.Modifiers) {
        #expect(hotkey(35, modifiers).unsupportedReason == .needsCommandOrControl)
    }

    @Test("Command or Control plus a key alone is rejected")
    func appShortcuts() {
        #expect(hotkey(8, [.command]).unsupportedReason == .clashesWithAppShortcuts)
        #expect(hotkey(0, [.control]).unsupportedReason == .clashesWithAppShortcuts)
    }

    @Test("system shortcuts are rejected", arguments: [
        (48, Hotkey.Modifiers([.command])), (48, [.command, .shift]), (49, [.command]), (49, [.command, .option]),
        (49, [.control]), (49, [.control, .command]), (21, [.command, .shift]), (22, [.command, .shift]),
        (23, [.command, .shift]), (20, [.command, .shift, .control]), (53, [.command, .option]),
        (12, [.command, .control]), (10, [.command]), (126, [.control]), (123, [.control]), (120, [.control]),
        (99, [.control]), (2, [.command, .option]), (50, [.command]), (49, [.control, .option])
    ] as [(UInt32, Hotkey.Modifiers)])
    func reserved(_ keyCode: UInt32, _ modifiers: Hotkey.Modifiers) {
        #expect(hotkey(keyCode, modifiers).unsupportedReason == .reservedBySystem)
    }
}
