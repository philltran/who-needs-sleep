import Foundation

/// Reads and writes the watched-agent list in the settings store, as JSON
/// under `watchedAgents`. With nothing stored, the defaults apply.
///
/// Each entry is one of two shapes (#19, ADR-0009's amendment):
/// - a built-in agent the Settings window checked, stored as its name and
///   hold-off only, `{"name":"Codex","holdOff":300}`, and resolved against the
///   current built-in definition when read, so a later fix to a built-in
///   pattern always applies;
/// - a full definition, with its process pattern and command signature,
///   which only a hand edit writes. It passes through untouched.
public enum WatchedAgentSettings {
    public static let key = "watchedAgents"

    /// Every entry's hold-off, in the Settings window and on decode.
    public static let holdOffRange: ClosedRange<TimeInterval> = 10...3600

    /// A stored list that can't be decoded, names a built-in that doesn't
    /// exist, or has an unknown key or a hold-off out of bounds. Callers must not fall back to
    /// the defaults: watching nothing is the fail-closed reading.
    public struct Unreadable: Error, Equatable {}

    /// A row with a hold-off out of bounds, which `store(rows:in:)` refuses
    /// to write.
    public struct OutOfBounds: Error, Equatable {}

    public static func watchedAgents(in store: any SettingsStore) throws(Unreadable) -> [WatchedAgent] {
        guard let entries = try storedEntries(in: store) else { return WatchedAgent.defaults }
        return entries.map(\.agent)
    }

    /// Writes full definitions, as a hand edit would.
    public static func store(_ agents: [WatchedAgent], in store: any SettingsStore) throws {
        store.set(try JSONEncoder().encode(agents.map(Entry.full)), forKey: key)
    }

    /// The Settings window's rows: every built-in agent, checked when the
    /// stored list has it, at its stored or default hold-off, then each full
    /// definition not named like a built-in, checked. Every full definition
    /// keeps a row of its own, even when several share a name; those named
    /// like a built-in take that built-in's place, and its own row goes.
    public static func rows(in store: any SettingsStore) throws(Unreadable) -> [WatchedAgentRow] {
        let entries = try storedEntries(in: store) ?? WatchedAgent.defaults.map { .builtIn($0) }
        var rows = WatchedAgent.defaults.flatMap { builtIn in
            let named = entries.filter { $0.agent.name == builtIn.name }
            if named.isEmpty {
                return [WatchedAgentRow(name: builtIn.name, isWatched: false, holdOff: builtIn.holdOff, source: .builtIn)]
            }
            // A selection's name is unique in the list, so this is either
            // one selection or only full definitions.
            return named.map(\.row)
        }
        let builtInNames = Set(WatchedAgent.defaults.map(\.name))
        rows += entries.filter { !builtInNames.contains($0.agent.name) }.map(\.row)
        return rows
    }

    /// Stores the checked rows, in order: a built-in by name and hold-off,
    /// a full definition whole with the row's hold-off. Unchecked rows are
    /// dropped.
    public static func store(rows: [WatchedAgentRow], in store: any SettingsStore) throws {
        let watched = rows.filter(\.isWatched)
        guard watched.allSatisfy({ holdOffRange.contains($0.holdOff) }) else { throw OutOfBounds() }
        let entries: [Entry] = watched.compactMap { row in
            switch row.source {
            case .builtIn:
                guard var agent = WatchedAgent.defaults.first(where: { $0.name == row.name }) else { return nil }
                agent.holdOff = row.holdOff
                return .builtIn(agent)
            case .setOutsideSettings(var agent):
                agent.holdOff = row.holdOff
                return .full(agent)
            }
        }
        store.set(try JSONEncoder().encode(entries), forKey: key)
    }

    /// The Settings window's save: re-reads the stored list first, and
    /// refuses rather than write over it with `StoredSettingChanged` if it
    /// changed since the window read it as `loaded`, such as a full
    /// definition added by hand meanwhile, or with `StoredSettingUnreadable`
    /// if it can't be read.
    public static func save(
        rows: [WatchedAgentRow], in store: any SettingsStore, over loaded: StoredSettingVersion
    ) throws {
        try loaded.checkUnchanged(key, in: store)
        do {
            _ = try storedEntries(in: store)
        } catch {
            throw StoredSettingUnreadable()
        }
        try Self.store(rows: rows, in: store)
    }

    /// Nil when nothing is stored.
    private static func storedEntries(in store: any SettingsStore) throws(Unreadable) -> [Entry]? {
        guard let stored = store.object(forKey: key) else { return nil }
        guard let data = stored as? Data else { throw Unreadable() }
        let entries: [Entry]
        do {
            entries = try JSONDecoder().decode([Entry].self, from: data)
        } catch {
            throw Unreadable()
        }
        guard entries.allSatisfy({ holdOffRange.contains($0.agent.holdOff) }) else { throw Unreadable() }
        // A selection's name must appear nowhere else in the list, as
        // another selection or a full definition: which one would be meant
        // is unclear. Settings never writes that shape.
        for case .builtIn(let agent) in entries where entries.filter({ $0.agent.name == agent.name }).count > 1 {
            throw Unreadable()
        }
        return entries
    }

    /// One stored entry, resolved: a built-in carries the current built-in
    /// definition with the stored hold-off.
    private enum Entry: Codable {
        case builtIn(WatchedAgent)
        case full(WatchedAgent)

        var agent: WatchedAgent {
            switch self {
            case .builtIn(let agent), .full(let agent): agent
            }
        }

        var row: WatchedAgentRow {
            switch self {
            case .builtIn(let agent):
                WatchedAgentRow(name: agent.name, isWatched: true, holdOff: agent.holdOff, source: .builtIn)
            case .full(let agent):
                WatchedAgentRow(
                    name: agent.name, isWatched: true, holdOff: agent.holdOff, source: .setOutsideSettings(agent))
            }
        }

        private struct Selection: Codable {
            var name: String
            var holdOff: TimeInterval
        }

        private struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        /// A full definition has a process pattern; a selection doesn't, and
        /// has nothing but a name and a hold-off. A key neither shape has is
        /// unreadable rather than ignored: a mistyped `proces`, or a mistyped
        /// `requestSignature`, which would otherwise count any request. The
        /// same goes for its command signature.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: AnyKey.self)
            let keys = Set(container.allKeys.map(\.stringValue))
            if keys.contains("process") {
                guard keys.allSatisfy({ WatchedAgent.CodingKeys(stringValue: $0) != nil }) else {
                    throw DecodingError.dataCorrupted(
                        DecodingError.Context(
                            codingPath: decoder.codingPath, debugDescription: "a full definition has an unknown key"))
                }
                let agent = try WatchedAgent(from: decoder)
                try Self.checkKeys(
                    ofCommandSignature: container.nestedContainer(
                        keyedBy: AnyKey.self, forKey: AnyKey(stringValue: "commandSignature")))
                self = .full(agent)
                return
            }
            guard keys.isSubset(of: ["name", "holdOff"]) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: decoder.codingPath, debugDescription: "a selection has only a name and a hold-off"))
            }
            let selection = try Selection(from: decoder)
            guard var agent = WatchedAgent.defaults.first(where: { $0.name == selection.name }) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "no such built-in agent"))
            }
            agent.holdOff = selection.holdOff
            self = .builtIn(agent)
        }

        /// A command signature has one key, its kind, and `namedCommands` has
        /// no key but its own. A mistyped `helpers`, or one beside the kind
        /// instead of in it, would otherwise be ignored, so the helpers would
        /// count as tool commands, and the next save would drop them.
        private static func checkKeys(ofCommandSignature signature: KeyedDecodingContainer<AnyKey>) throws {
            guard signature.allKeys.count == 1 else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: signature.codingPath, debugDescription: "a command signature has only its kind"))
            }
            let namedCommands = AnyKey(stringValue: "namedCommands")
            guard signature.contains(namedCommands) else { return }
            let keys = try signature.nestedContainer(keyedBy: AnyKey.self, forKey: namedCommands).allKeys
            guard keys.allSatisfy({ CommandSignature.NamedCommandsCodingKeys(stringValue: $0.stringValue) != nil }) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: signature.codingPath, debugDescription: "namedCommands has an unknown key"))
            }
        }

        func encode(to encoder: any Encoder) throws {
            switch self {
            case .builtIn(let agent):
                try Selection(name: agent.name, holdOff: agent.holdOff).encode(to: encoder)
            case .full(let agent):
                try agent.encode(to: encoder)
            }
        }
    }
}

/// One watched agent in the Settings window: a checkbox and a hold-off
/// (D19-4). Process patterns and command signatures aren't editable.
public struct WatchedAgentRow: Sendable, Equatable {
    public var name: String
    public var isWatched: Bool
    /// Seconds; see `WatchedAgentSettings.holdOffRange`.
    public var holdOff: TimeInterval
    public var source: Source

    public enum Source: Sendable, Equatable {
        /// One of the app's own agents, whose definition the app supplies.
        case builtIn
        /// A full definition a hand edit stored. Unchecking it drops it for
        /// good.
        case setOutsideSettings(WatchedAgent)
    }

    public init(name: String, isWatched: Bool, holdOff: TimeInterval, source: Source) {
        self.name = name
        self.isWatched = isWatched
        self.holdOff = holdOff
        self.source = source
    }
}
