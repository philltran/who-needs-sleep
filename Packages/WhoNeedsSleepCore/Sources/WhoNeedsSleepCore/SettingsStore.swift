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

/// A Settings save refused because the stored value has turned unreadable
/// since the window read it (#19). Only a confirmed Reset to Defaults…
/// replaces it, so the window shows it as unreadable instead.
public struct StoredSettingUnreadable: Error, Equatable {
    public init() {}
}

/// A Settings save refused because the stored value changed since the
/// window read it, such as a hand edit made while it was open (#19). The
/// window reloads and shows what's stored now, rather than write over it.
public struct StoredSettingChanged: Error, Equatable {
    public init() {}
}

/// What a settings key held when the Settings window read it, compared
/// again before each save: nothing, data, or anything else.
public struct StoredSettingVersion: Sendable, Equatable {
    private enum Value: Sendable, Equatable {
        case nothing
        case data(Data)
        case other(String)
    }

    private let value: Value

    public static func read(_ key: String, in store: any SettingsStore) -> StoredSettingVersion {
        switch store.object(forKey: key) {
        case nil: StoredSettingVersion(value: .nothing)
        case let data as Data: StoredSettingVersion(value: .data(data))
        case let other?: StoredSettingVersion(value: .other(String(describing: other)))
        }
    }

    /// Refuses with `StoredSettingChanged` when `key` no longer holds what
    /// this version read.
    func checkUnchanged(_ key: String, in store: any SettingsStore) throws {
        guard Self.read(key, in: store) == self else { throw StoredSettingChanged() }
    }
}
