/// Names the key at a virtual key code on the user's current keyboard
/// layout (#59), so a shortcut shows the letter printed on their keyboard
/// (for example "Z" for the QWERTY "Y" key on a German layout).
@MainActor
public protocol KeyLabelProvider: AnyObject {
    /// The key's label, uppercased, or `nil` when the layout gives no
    /// printable character for it.
    func label(forKeyCode keyCode: UInt32) -> String?
}

/// Test double for `KeyLabelProvider`.
@MainActor
public final class FakeKeyLabelProvider: KeyLabelProvider {
    public var labels: [UInt32: String]

    public init(labels: [UInt32: String] = [:]) {
        self.labels = labels
    }

    public func label(forKeyCode keyCode: UInt32) -> String? { labels[keyCode] }
}

extension Hotkey {
    /// This hotkey with its label taken from `provider`, keeping the
    /// current label when the layout has none. Identity is unchanged.
    @MainActor
    public func labelled(by provider: any KeyLabelProvider) -> Hotkey {
        Hotkey(keyCode: keyCode, modifiers: modifiers, keyLabel: provider.label(forKeyCode: keyCode) ?? keyLabel)
    }
}
