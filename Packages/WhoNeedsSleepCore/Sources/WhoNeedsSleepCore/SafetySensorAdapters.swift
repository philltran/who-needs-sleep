import Foundation
import IOKit.ps

/// The power source and battery charge from IOPowerSources. Read-only.
public enum IOPowerSourcesReader {
    public static func read() -> PowerReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let descriptions = list.compactMap { source in
            IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
        }
        return reading(from: descriptions)
    }

    /// The internal battery's reading from the power sources' descriptions.
    /// No descriptions, no internal battery, or a missing or nonsense value
    /// is unreadable (nil).
    public static func reading(from descriptions: [[String: Any]]?) -> PowerReading? {
        guard
            let battery = descriptions?.first(where: {
                $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            }),
            battery[kIOPSIsPresentKey] as? Bool != false,
            let current = battery[kIOPSCurrentCapacityKey] as? Int,
            let max = battery[kIOPSMaxCapacityKey] as? Int, max > 0, (0...max).contains(current)
        else { return nil }
        // On AC whether or not it's charging.
        let onAC: Bool
        switch battery[kIOPSPowerSourceStateKey] as? String {
        case kIOPSACPowerValue?: onAC = true
        case kIOPSBatteryPowerValue?: onAC = false
        default: return nil
        }
        let percent = Int((Double(current) * 100 / Double(max)).rounded())
        return PowerReading(onAC: onAC, batteryPercent: percent)
    }
}

/// The thermal state from `ProcessInfo`. Read-only.
public enum ProcessInfoThermalReader {
    public static func read() -> ThermalLevel? {
        level(for: ProcessInfo.processInfo.thermalState)
    }

    /// A state this build doesn't know is unreadable (nil).
    public static func level(for state: ProcessInfo.ThermalState) -> ThermalLevel? {
        switch state {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: nil
        }
    }
}

/// The safety rules' readings from the running system, and the settings
/// from the settings store, each read fresh when asked.
@MainActor
public final class LiveSafetySensors: SafetySensors {
    private let display: any DisplayPower
    private let store: any SettingsStore

    public init(display: any DisplayPower, defaults store: any SettingsStore) {
        self.display = display
        self.store = store
    }

    public func lidClosed() -> Bool? { ClamshellFlagLidGuard.readLidClosed() }
    public func power() -> PowerReading? { IOPowerSourcesReader.read() }
    public func thermal() -> ThermalLevel? { ProcessInfoThermalReader.read() }
    public func externalDisplayIsPresent() -> Bool? { display.externalDisplayIsPresent() }

    public func settings() -> SafetySettings? {
        do {
            return try SafetySettings.stored(in: store)
        } catch {
            return nil
        }
    }
}
