import Foundation

/// The safety rules' thresholds and switches, stored in the settings store as
/// JSON under `safetySettings`, read the same way as the watched-agent list.
/// With nothing stored, the defaults apply.
public struct SafetySettings: Sendable, Equatable, Codable {
    /// How long a lid-closed session may last on battery, in seconds.
    public var batteryCap: TimeInterval
    /// The battery percentage at or below which the app disarms on battery.
    public var batteryFloor: Int
    /// Off switches only the serious level; critical always disarms.
    public var thermalRuleEnabled: Bool
    /// How long a serious thermal state must last before it disarms, in
    /// seconds.
    public var thermalDebounce: TimeInterval
    public var hotBagEnabled: Bool
    /// How long the Mac must stay warm in a lid-closed session on battery,
    /// in seconds.
    public var hotBagDuration: TimeInterval

    public init(
        batteryCap: TimeInterval, batteryFloor: Int, thermalRuleEnabled: Bool, thermalDebounce: TimeInterval,
        hotBagEnabled: Bool, hotBagDuration: TimeInterval
    ) {
        self.batteryCap = batteryCap
        self.batteryFloor = batteryFloor
        self.thermalRuleEnabled = thermalRuleEnabled
        self.thermalDebounce = thermalDebounce
        self.hotBagEnabled = hotBagEnabled
        self.hotBagDuration = hotBagDuration
    }

    /// 2 h cap, 15% floor, the thermal rule after 30 s, the hot bag after
    /// 5 min.
    public static let defaults = SafetySettings(
        batteryCap: 2 * 3600, batteryFloor: 15, thermalRuleEnabled: true, thermalDebounce: 30, hotBagEnabled: true,
        hotBagDuration: 5 * 60)

    public static let key = "safetySettings"

    /// A stored value that can't be decoded or makes no sense. Callers must
    /// not fall back to the defaults: the app disarms instead (fail closed).
    public struct Unreadable: Error, Equatable {}

    /// Read fresh for each decision.
    public static func stored(in store: any SettingsStore) throws(Unreadable) -> SafetySettings {
        guard let stored = store.object(forKey: key) else { return .defaults }
        guard let data = stored as? Data else { throw Unreadable() }
        let settings: SafetySettings
        do {
            settings = try JSONDecoder().decode(SafetySettings.self, from: data)
        } catch {
            throw Unreadable()
        }
        guard settings.makesSense else { throw Unreadable() }
        return settings
    }

    public static func store(_ settings: SafetySettings, in store: any SettingsStore) throws {
        store.set(try JSONEncoder().encode(settings), forKey: key)
    }

    /// A floor above 0 and at most 100, and every duration above 0. Tighter
    /// bounds are the settings window's job (#19).
    private var makesSense: Bool {
        (1...100).contains(batteryFloor) && [batteryCap, thermalDebounce, hotBagDuration].allSatisfy { $0 > 0 }
    }
}
