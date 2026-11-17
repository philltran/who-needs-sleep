import Foundation
import Testing
import WhoNeedsSleepCore

/// The safety rules' thresholds and switches, read from settings.
@Suite("Safety settings")
struct SafetySettingsTests {
    typealias TemporaryDefaults = WatchedAgentSettingsTests.TemporaryDefaults

    @Test("with nothing stored, the defaults are a 2 h cap, a 15% floor, the thermal rule after 30 s and the hot bag after 5 min")
    func defaultsWhenUnset() throws {
        let temporary = TemporaryDefaults()

        let settings = try SafetySettings.stored(in: temporary.defaults)

        #expect(settings == .defaults)
        #expect(settings.batteryCap == 7200)
        #expect(settings.batteryFloor == 15)
        #expect(settings.thermalRuleEnabled)
        #expect(settings.thermalDebounce == 30)
        #expect(settings.hotBagEnabled)
        #expect(settings.hotBagDuration == 300)
    }

    @Test("stored settings replace the defaults")
    func storedSettingsAreRead() throws {
        let temporary = TemporaryDefaults()
        let settings = SafetySettings(
            batteryCap: 3600, batteryFloor: 25, thermalRuleEnabled: false, thermalDebounce: 60, hotBagEnabled: false,
            hotBagDuration: 600)
        try SafetySettings.store(settings, in: temporary.defaults)

        #expect(try SafetySettings.stored(in: temporary.defaults) == settings)
    }

    @Test("they're stored as JSON under safetySettings, with durations in seconds")
    func storedAsJSON() throws {
        let temporary = TemporaryDefaults()
        temporary.defaults.set(
            Data(
                #"{"batteryCap":5400,"batteryFloor":20,"thermalRuleEnabled":true,"thermalDebounce":45,"hotBagEnabled":true,"hotBagDuration":240}"#
                    .utf8),
            forKey: "safetySettings")

        #expect(
            try SafetySettings.stored(in: temporary.defaults)
                == SafetySettings(
                    batteryCap: 5400, batteryFloor: 20, thermalRuleEnabled: true, thermalDebounce: 45,
                    hotBagEnabled: true, hotBagDuration: 240))
    }

    @Test("a stored value that can't be decoded is unreadable, not the defaults", arguments: [
        Data("not json".utf8),
        Data(#"{"batteryCap":7200,"batteryFloor":15}"#.utf8),
        Data(#"{"batteryCap":"2h","batteryFloor":15,"thermalRuleEnabled":true,"thermalDebounce":30,"hotBagEnabled":true,"hotBagDuration":300}"#.utf8),
    ])
    func undecodableIsUnreadable(data: Data) {
        let temporary = TemporaryDefaults()
        temporary.defaults.set(data, forKey: SafetySettings.key)

        #expect(throws: SafetySettings.Unreadable.self) { try SafetySettings.stored(in: temporary.defaults) }
    }

    @Test("a stored value that isn't data is unreadable")
    func nonDataIsUnreadable() {
        let temporary = TemporaryDefaults()
        temporary.defaults.set("2h", forKey: SafetySettings.key)

        #expect(throws: SafetySettings.Unreadable.self) { try SafetySettings.stored(in: temporary.defaults) }
    }

    @Test("nonsense values are unreadable: a floor at or below 0 or above 100, a duration at or below 0", arguments: [
        { (settings: inout SafetySettings) in settings.batteryFloor = 0 },
        { $0.batteryFloor = -5 },
        { $0.batteryFloor = 101 },
        { $0.batteryCap = 0 },
        { $0.batteryCap = -60 },
        { $0.thermalDebounce = 0 },
        { $0.hotBagDuration = -1 },
    ] as [@Sendable (inout SafetySettings) -> Void])
    func nonsenseIsUnreadable(change: @Sendable (inout SafetySettings) -> Void) throws {
        let temporary = TemporaryDefaults()
        var settings = SafetySettings.defaults
        change(&settings)
        try SafetySettings.store(settings, in: temporary.defaults)

        #expect(throws: SafetySettings.Unreadable.self) { try SafetySettings.stored(in: temporary.defaults) }
    }

    @Test("a 100% floor and tiny durations are still read; sanity bounds are left to the settings window")
    func edgeValuesAreRead() throws {
        let temporary = TemporaryDefaults()
        let settings = SafetySettings(
            batteryCap: 1, batteryFloor: 100, thermalRuleEnabled: true, thermalDebounce: 1, hotBagEnabled: true,
            hotBagDuration: 1)
        try SafetySettings.store(settings, in: temporary.defaults)

        #expect(try SafetySettings.stored(in: temporary.defaults) == settings)
    }
}
