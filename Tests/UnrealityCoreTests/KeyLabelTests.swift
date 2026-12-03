import Testing
import UnrealityCore

@MainActor
@Suite("Hotkey labels from the keyboard layout (#59)")
struct KeyLabelTests {
    @Test("the layout's label replaces the QWERTY one without changing identity")
    func relabels() {
        let german = FakeKeyLabelProvider(labels: [16: "Z"])
        let hotkey = Hotkey(keyCode: 16, modifiers: [.control, .command], keyLabel: "Y")
        let labelled = hotkey.labelled(by: german)
        #expect(labelled.keyLabel == "Z")
        #expect(labelled == hotkey)
    }

    @Test("a key the layout cannot name keeps its label")
    func keepsLabel() {
        #expect(Hotkey.defaultPause.labelled(by: FakeKeyLabelProvider()).keyLabel == "P")
    }
}
