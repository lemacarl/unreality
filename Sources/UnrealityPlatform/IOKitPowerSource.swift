import Foundation
import IOKit.ps
import UnrealityCore

/// The real ``PowerSource``: the providing power source and internal battery
/// charge from IOKit's power-source API (`IOPSCopyPowerSourcesInfo`), and Low
/// Power Mode from `ProcessInfo`. Reads only power figures; needs no
/// permission. If IOKit returns nothing, reports external power with no
/// battery reading, so only Low Power Mode can then stop capture.
public struct IOKitPowerSource: PowerSource {
    public init() {}

    public func currentPowerState() -> PowerState {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
            return PowerState(isOnBattery: false, batteryLevel: nil, isLowPowerModeEnabled: lowPower)
        }
        let providing = IOPSGetProvidingPowerSourceType(info).map { $0.takeUnretainedValue() as String }
        return PowerState(
            isOnBattery: providing == kIOPSBatteryPowerValue,
            batteryLevel: Self.internalBatteryLevel(info),
            isLowPowerModeEnabled: lowPower
        )
    }

    /// Charge of the first internal battery, from 0 to 1, or `nil`.
    private static func internalBatteryLevel(_ info: CFTypeRef) -> Double? {
        guard let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            return min(max(Double(current) / Double(maximum), 0), 1)
        }
        return nil
    }
}
