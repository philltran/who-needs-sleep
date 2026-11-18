import Foundation
import WhoNeedsSleepCore

/// Settings held in a dictionary, so tests never write to the user's
/// preferences folder. A class, so a second reader on the same store sees
/// what the first wrote, as the app does after a relaunch.
final class InMemorySettingsStore: SettingsStore {
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { values[key] }

    func set(_ value: Any?, forKey key: String) { values[key] = value }

    func removeObject(forKey key: String) { values[key] = nil }
}
