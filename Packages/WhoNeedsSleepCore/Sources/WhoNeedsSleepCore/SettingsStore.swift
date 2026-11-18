import Foundation

/// Where the app's settings live: `UserDefaults.standard` in the app, an
/// in-memory store in tests, so a test run never writes to the user's
/// preferences folder. Only the members the settings readers and writers
/// use.
public protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: SettingsStore {}
