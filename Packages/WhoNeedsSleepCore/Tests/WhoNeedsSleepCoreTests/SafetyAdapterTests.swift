import Foundation
import Testing
import WhoNeedsSleepCore

/// What the safety adapters make of macOS's readings: the IOPowerSources
/// descriptions and `ProcessInfo.thermalState`.
@Suite("Safety readings from macOS")
struct SafetyAdapterTests {
    func battery(state: Any? = "AC Power", current: Any? = 80, max: Any? = 100, present: Any? = true) -> [String: Any] {
        var description: [String: Any] = ["Type": "InternalBattery", "Name": "InternalBattery-0"]
        description["Power Source State"] = state
        description["Current Capacity"] = current
        description["Max Capacity"] = max
        description["Is Present"] = present
        return description
    }

    @Test("the internal battery on AC power, charging or not, reads as on AC with its percentage")
    func onAC() {
        #expect(IOPowerSourcesReader.reading(from: [battery()]) == PowerReading(onAC: true, batteryPercent: 80))
    }

    @Test("the internal battery on battery power reads as on battery")
    func onBattery() {
        #expect(
            IOPowerSourcesReader.reading(from: [battery(state: "Battery Power", current: 14)])
                == PowerReading(onAC: false, batteryPercent: 14))
    }

    @Test("the percentage is the current capacity over the maximum, rounded")
    func percentage() {
        #expect(
            IOPowerSourcesReader.reading(from: [battery(current: 4199, max: 5000)])
                == PowerReading(onAC: true, batteryPercent: 84))
    }

    @Test("the internal battery is found among other power sources, such as a UPS")
    func amongOthers() {
        let ups: [String: Any] = ["Type": "UPS", "Power Source State": "Battery Power", "Current Capacity": 5, "Max Capacity": 100]

        #expect(IOPowerSourcesReader.reading(from: [ups, battery()]) == PowerReading(onAC: true, batteryPercent: 80))
    }

    @Test("no reading, or no internal battery, is unreadable")
    func noBattery() {
        let ups: [String: Any] = ["Type": "UPS", "Power Source State": "AC Power", "Current Capacity": 100, "Max Capacity": 100]

        #expect(IOPowerSourcesReader.reading(from: nil) == nil)
        #expect(IOPowerSourcesReader.reading(from: []) == nil)
        #expect(IOPowerSourcesReader.reading(from: [ups]) == nil)
    }

    @Test("an internal battery with a missing or nonsense value is unreadable", arguments: [
        { (description: inout [String: Any]) in description["Power Source State"] = "Off Line" },
        { $0["Power Source State"] = nil },
        { $0["Current Capacity"] = nil },
        { $0["Max Capacity"] = nil },
        { $0["Max Capacity"] = 0 },
        { $0["Current Capacity"] = "80" },
        { $0["Current Capacity"] = -1 },
        { $0["Current Capacity"] = 120 },
        { $0["Is Present"] = false },
    ] as [@Sendable (inout [String: Any]) -> Void])
    func nonsenseIsUnreadable(change: @Sendable (inout [String: Any]) -> Void) {
        var description = battery()
        change(&description)

        #expect(IOPowerSourcesReader.reading(from: [description]) == nil)
    }

    @Test("each ProcessInfo thermal state maps to its level")
    func thermalStates() {
        #expect(ProcessInfoThermalReader.level(for: .nominal) == .nominal)
        #expect(ProcessInfoThermalReader.level(for: .fair) == .fair)
        #expect(ProcessInfoThermalReader.level(for: .serious) == .serious)
        #expect(ProcessInfoThermalReader.level(for: .critical) == .critical)
    }
}
