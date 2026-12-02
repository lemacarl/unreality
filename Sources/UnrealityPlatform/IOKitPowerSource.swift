import Foundation
import IOKit.ps
import UnrealityCore

/// The real ``PowerSource``: the providing power source and internal battery
/// charge from IOKit's power-source API (`IOPSCopyPowerSourcesInfo`), and Low
/// Power Mode from `ProcessInfo`. Reads only power figures; needs no
/// permission. If IOKit returns nothing, reports external power with no
/// battery reading, so only Low Power Mode can then stop capture. Only the
/// internal battery counts: a Mac running from a UPS is never "on battery".
public struct IOKitPowerSource: PowerSource {
    public init() {}

    public func currentPowerState() -> PowerState {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return Self.state(providingType: nil, descriptions: [], lowPowerMode: lowPower)
        }
        let providing = IOPSGetProvidingPowerSourceType(info).map { $0.takeUnretainedValue() as String }
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let descriptions = sources.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return Self.state(providingType: providing, descriptions: descriptions, lowPowerMode: lowPower)
    }

    /// The rule, separated for tests: on battery when the providing source is
    /// the battery; the level is the first internal battery's current over
    /// maximum capacity, clamped to 0...1, or `nil` if unreadable.
    static func state(providingType: String?, descriptions: [[String: Any]], lowPowerMode: Bool) -> PowerState {
        PowerState(
            isOnBattery: providingType == kIOPSBatteryPowerValue,
            batteryLevel: descriptions.lazy.compactMap(internalBatteryLevel).first,
            isLowPowerModeEnabled: lowPowerMode
        )
    }

    private static func internalBatteryLevel(_ description: [String: Any]) -> Double? {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = description[kIOPSCurrentCapacityKey] as? Int,
              let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
        else { return nil }
        return min(max(Double(current) / Double(maximum), 0), 1)
    }
}
