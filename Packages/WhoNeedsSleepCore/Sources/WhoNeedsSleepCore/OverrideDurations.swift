import Foundation

/// The menu's three Keep Awake Manually slots, in whole hours, stored in the
/// settings store as JSON under `overrideDurations` (#19, D19-6). With nothing
/// stored, the defaults apply.
public enum OverrideDurations {
    public static let key = "overrideDurations"
    public static let defaults = [1, 2, 4]
    public static let slotCount = 3
    /// Each slot's hours, in the Settings window and on decode.
    public static let hourRange: ClosedRange<Int> = 1...24

    /// A stored value that can't be decoded, isn't three slots, or has a slot
    /// out of bounds. Callers must not fall back to the defaults: the menu
    /// offers no timed slot instead.
    public struct Unreadable: Error, Equatable {}

    /// Slots that `store(_:in:)` refuses to write.
    public struct OutOfBounds: Error, Equatable {}

    /// What Keep Awake Manually offers besides "Until I Turn It Off".
    public enum Menu: Sendable, Equatable {
        case hours([Int])
        /// No timed slot, and a line saying the durations can't be read.
        /// Nothing disarms: a running override keeps its own end.
        case unreadable
    }

    /// Read fresh each time the menu is drawn.
    public static func stored(in store: any SettingsStore) throws(Unreadable) -> [Int] {
        guard let stored = store.object(forKey: key) else { return defaults }
        guard let data = stored as? Data else { throw Unreadable() }
        let hours: [Int]
        do {
            hours = try JSONDecoder().decode([Int].self, from: data)
        } catch {
            throw Unreadable()
        }
        guard isValid(hours) else { throw Unreadable() }
        return hours
    }

    public static func store(_ hours: [Int], in store: any SettingsStore) throws {
        guard isValid(hours) else { throw OutOfBounds() }
        store.set(try JSONEncoder().encode(hours), forKey: key)
    }

    /// The Settings window's save: re-reads the stored slots first, and
    /// refuses rather than write over them with `StoredSettingChanged` if
    /// they changed since the window read them as `loaded`, or with
    /// `StoredSettingUnreadable` if they can't be read.
    public static func save(_ hours: [Int], in store: any SettingsStore, over loaded: StoredSettingVersion) throws {
        try loaded.checkUnchanged(key, in: store)
        do {
            _ = try stored(in: store)
        } catch {
            throw StoredSettingUnreadable()
        }
        try Self.store(hours, in: store)
    }

    public static func menu(in store: any SettingsStore) -> Menu {
        do {
            return .hours(menuHours(try stored(in: store)))
        } catch {
            return .unreadable
        }
    }

    /// Sorted, each once.
    public static func menuHours(_ hours: [Int]) -> [Int] {
        Array(Set(hours)).sorted()
    }

    private static func isValid(_ hours: [Int]) -> Bool {
        hours.count == slotCount && hours.allSatisfy { hourRange.contains($0) }
    }
}
