import CoreGraphics
import Foundation
import UnrealityCore

/// The real ``IdleSource``: the time since the last hardware input event
/// (keyboard, mouse, trackpad) in the HID system state, from
/// `CGEventSource.secondsSinceLastEventType`. It reads a duration only, never
/// event contents, so it needs no Input Monitoring or Accessibility
/// permission. Events posted at the HID level by other software (mouse
/// jigglers, remote-control tools) may count as input.
public struct CGEventSourceIdleSource: IdleSource {
    /// `kCGAnyInputEventType` (all bits set): any input event type. Imported
    /// C enums accept any raw value, so the fallback is never used.
    private static let anyInput = CGEventType(rawValue: ~0) ?? .null

    public init() {}

    public func secondsSinceLastInput() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: Self.anyInput)
    }
}
