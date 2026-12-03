import Carbon.HIToolbox
import Foundation
import UnrealityCore

/// `KeyLabelProvider` reading the current ASCII-capable keyboard layout
/// (the one macOS shows shortcuts with, so QWERTZ, AZERTY and Dvorak, but
/// not Cyrillic or Greek letters) with `UCKeyTranslate` (#59). It translates one key code with no modifiers and
/// reads no keystrokes; it needs no permission.
@MainActor
public final class KeyboardLayoutKeyLabels: KeyLabelProvider {
    public init() {}

    public func label(forKeyCode keyCode: UInt32) -> String? {
        guard keyCode <= UInt32(UInt16.max),
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        return Self.printable(String(utf16CodeUnits: characters, count: length))
    }

    /// `text` uppercased (unless that changes its length, as "ß" to "SS"
    /// would), or `nil` when it is empty or holds whitespace or control
    /// characters (Return, Tab, function keys).
    static func printable(_ text: String) -> String? {
        let invisible = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { invisible.contains($0) }) else { return nil }
        let upper = text.uppercased()
        return upper.count == text.count ? upper : text
    }
}
