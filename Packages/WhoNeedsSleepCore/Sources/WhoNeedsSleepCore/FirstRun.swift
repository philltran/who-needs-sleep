import Foundation

/// Whether the first-run window opens at launch (#19). It opens only while
/// first run was never completed and the watchdog isn't registered; an
/// existing install with a registered watchdog skips it and is marked done
/// (D19-5).
public enum FirstRun {
    /// A flag in the settings store, set once first run is done.
    public static let key = "firstRunCompleted"

    public enum Launch: Sendable, Equatable {
        case show
        case skip
    }

    /// Marks first run done when a registered watchdog skips it.
    public static func atLaunch(in store: any SettingsStore, watchdog: WatchdogRegistration) -> Launch {
        if isCompleted(in: store) { return .skip }
        // Registered, enabled or awaiting approval: set up before this
        // window existed.
        guard !watchdog.offersTurnOff else {
            markCompleted(in: store)
            return .skip
        }
        return .show
    }

    /// Anything but a stored `true` counts as never completed: showing the
    /// window again is harmless.
    public static func isCompleted(in store: any SettingsStore) -> Bool {
        store.object(forKey: key) as? Bool == true
    }

    public static func markCompleted(in store: any SettingsStore) {
        store.set(true, forKey: key)
    }
}
