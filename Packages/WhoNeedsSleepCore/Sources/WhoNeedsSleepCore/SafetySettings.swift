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
        guard settings.isInBounds else { throw Unreadable() }
        return settings
    }

    /// A value outside the bounds, which `store(_:in:)` refuses to write.
    public struct OutOfBounds: Error, Equatable {}

    /// Refuses a value outside the bounds, so the Settings window can't
    /// write one that would then read as unreadable.
    public static func store(_ settings: SafetySettings, in store: any SettingsStore) throws {
        guard settings.isInBounds else { throw OutOfBounds() }
        store.set(try JSONEncoder().encode(settings), forKey: key)
    }

    /// The Settings window's save: re-reads the stored value first, and
    /// refuses rather than write over it with `StoredSettingChanged` if it
    /// changed since the window read it as `loaded`, or with
    /// `StoredSettingUnreadable` if it can't be read. Out of bounds, refuses
    /// with `OutOfBounds`.
    public static func save(
        _ settings: SafetySettings, in store: any SettingsStore, over loaded: StoredSettingVersion
    ) throws {
        try loaded.checkUnchanged(key, in: store)
        do {
            _ = try stored(in: store)
        } catch {
            throw StoredSettingUnreadable()
        }
        try Self.store(settings, in: store)
    }

    /// The bounds (#19, D19-2), checked on decode and used by the Settings
    /// window's controls, so the two can't drift. A switched-off rule's
    /// duration is checked too.
    public static let batteryCapRange: ClosedRange<TimeInterval> = (5 * 60)...(12 * 3600)
    public static let batteryFloorRange: ClosedRange<Int> = 1...100
    public static let thermalDebounceRange: ClosedRange<TimeInterval> = 5...(10 * 60)
    public static let hotBagDurationRange: ClosedRange<TimeInterval> = 60...(2 * 3600)

    /// Every value within its bounds. Anything else stored is nonsense and
    /// fails closed.
    public var isInBounds: Bool {
        Self.batteryCapRange.contains(batteryCap) && Self.batteryFloorRange.contains(batteryFloor)
            && Self.thermalDebounceRange.contains(thermalDebounce)
            && Self.hotBagDurationRange.contains(hotBagDuration)
    }
}
