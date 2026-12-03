import Testing
import UnrealityCore
@testable import UnrealityPlatform

@MainActor
@Suite("Keyboard layout key labels (#59)")
struct KeyboardLayoutKeyLabelsTests {
    @Test("printable text is uppercased; whitespace and control characters are not labels")
    func printable() {
        #expect(KeyboardLayoutKeyLabels.printable("p") == "P")
        #expect(KeyboardLayoutKeyLabels.printable("ß") == "SS")
        #expect(KeyboardLayoutKeyLabels.printable("") == nil)
        #expect(KeyboardLayoutKeyLabels.printable(" ") == nil)
        #expect(KeyboardLayoutKeyLabels.printable("\r") == nil)
        #expect(KeyboardLayoutKeyLabels.printable("\u{10}") == nil)
    }

    @Test("the current layout names letter keys and not Return")
    func currentLayout() {
        let labels = KeyboardLayoutKeyLabels()
        // CI machines may have no layout data; when they do, the P position is one printable character.
        if let label = labels.label(forKeyCode: 35) {
            #expect(!label.isEmpty)
            #expect(label == label.uppercased())
        }
        #expect(labels.label(forKeyCode: 36) == nil) // kVK_Return
        #expect(labels.label(forKeyCode: 0x1_0000) == nil)
    }
}
