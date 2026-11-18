import Foundation

/// Reads and writes the watched-agent list in the settings store, as JSON
/// under `watchedAgents`. With nothing stored, the defaults apply.
public enum WatchedAgentSettings {
    public static let key = "watchedAgents"

    /// A stored list that can't be decoded. Callers must not fall back to the
    /// defaults: watching nothing is the fail-closed reading.
    public struct Unreadable: Error, Equatable {}

    public static func watchedAgents(in store: any SettingsStore) throws(Unreadable) -> [WatchedAgent] {
        guard let stored = store.object(forKey: key) else { return WatchedAgent.defaults }
        guard let data = stored as? Data else { throw Unreadable() }
        do {
            return try JSONDecoder().decode([WatchedAgent].self, from: data)
        } catch {
            throw Unreadable()
        }
    }

    public static func store(_ agents: [WatchedAgent], in store: any SettingsStore) throws {
        store.set(try JSONEncoder().encode(agents), forKey: key)
    }
}
