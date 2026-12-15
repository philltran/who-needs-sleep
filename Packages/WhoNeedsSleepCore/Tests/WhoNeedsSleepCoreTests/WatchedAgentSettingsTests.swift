import Foundation
import Testing
import WhoNeedsSleepCore

/// The watched-agent list, each with its command signature and hold-off, is
/// read from settings.
@Suite("Watched-agent settings")
struct WatchedAgentSettingsTests {
    @Test("with nothing stored, the defaults are Claude Code (90 s) and Codex (5 min)")
    func defaultsWhenUnset() throws {
        let store = InMemorySettingsStore()

        let agents = try WatchedAgentSettings.watchedAgents(in: store)

        #expect(agents.map(\.name) == ["Claude Code", "Codex"])
        #expect(agents.map(\.holdOff) == [90, 300])
        #expect(agents == WatchedAgent.defaults)
    }

    @Test("a stored list, with its own signatures and hold-offs, replaces the defaults")
    func storedListIsRead() throws {
        let store = InMemorySettingsStore()
        var claudeCode = WatchedAgent.claudeCode
        claudeCode.holdOff = 120
        let aider = WatchedAgent(
            name: "Aider",
            process: ProcessPattern(executablePaths: ["*/aider"]),
            commandSignature: .namedCommands(commands: [ProcessPattern(executablePaths: ["*/sh"], requiredArguments: ["-c"])]),
            holdOff: 60)
        try WatchedAgentSettings.store([claudeCode, aider], in: store)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [claudeCode, aider])
    }

    @Test("a stored value that can't be read is an error, not the defaults")
    func unreadableValueThrows() {
        let store = InMemorySettingsStore()
        store.set(Data("not json".utf8), forKey: WatchedAgentSettings.key)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store)
        }
    }

    @Test("a stored value that isn't data is an error, not the defaults")
    func nonDataThrows() {
        let store = InMemorySettingsStore()
        store.set("Claude Code", forKey: WatchedAgentSettings.key)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store)
        }
    }
}

/// The Settings window's watched agents (#19, D19-4, D19-7, D19-8): a
/// checkbox and hold-off per built-in agent, stored as its name and hold-off
/// and resolved against the current built-in definitions when read, so a
/// later fix to a built-in pattern always applies. A full definition, which
/// only a hand edit writes, passes through untouched.
@Suite("Watched-agent selection")
struct WatchedAgentSelectionTests {
    private func store(json: String) -> InMemorySettingsStore {
        let store = InMemorySettingsStore()
        store.set(Data(json.utf8), forKey: WatchedAgentSettings.key)
        return store
    }

    private var aider: WatchedAgent {
        WatchedAgent(
            name: "Aider", process: ProcessPattern(executablePaths: ["*/aider"]),
            commandSignature: .namedCommands(commands: [ProcessPattern(executablePaths: ["*/sh"], requiredArguments: ["-c"])]),
            holdOff: 60)
    }

    @Test("a built-in stored by name and hold-off reads as the current built-in definition with that hold-off")
    func selectionResolvesAgainstBuiltIns() throws {
        let store = store(json: #"[{"name":"Codex","holdOff":120}]"#)

        var expected = WatchedAgent.codex
        expected.holdOff = 120
        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [expected])
    }

    @Test("selections and full definitions mix, in stored order")
    func mixedListKeepsOrder() throws {
        let full = String(decoding: try JSONEncoder().encode(aider), as: UTF8.self)
        let store = store(json: #"[\#(full),{"name":"Claude Code","holdOff":90}]"#)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [aider, .claudeCode])
    }

    @Test("a selection naming no built-in agent is unreadable")
    func unknownSelectionIsUnreadable() {
        let store = store(json: #"[{"name":"Aider","holdOff":60}]"#)

        #expect(throws: WatchedAgentSettings.Unreadable.self) { try WatchedAgentSettings.watchedAgents(in: store) }
    }

    @Test("an empty list watches nothing")
    func emptyListWatchesNothing() throws {
        #expect(try WatchedAgentSettings.watchedAgents(in: store(json: "[]")) == [])
    }

    @Test("a hold-off outside 10 s–1 h is unreadable, in a selection or a full definition", arguments: [9.0, 3601])
    func holdOffOutOfBoundsIsUnreadable(holdOff: TimeInterval) throws {
        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store(json: #"[{"name":"Codex","holdOff":\#(holdOff)}]"#))
        }
        var custom = aider
        custom.holdOff = holdOff
        let full = InMemorySettingsStore()
        full.set(try JSONEncoder().encode([custom]), forKey: WatchedAgentSettings.key)
        #expect(throws: WatchedAgentSettings.Unreadable.self) { try WatchedAgentSettings.watchedAgents(in: full) }
    }

    @Test("hold-offs at 10 s and 1 h are read", arguments: [10.0, 3600])
    func holdOffBoundsAreRead(holdOff: TimeInterval) throws {
        let agents = try WatchedAgentSettings.watchedAgents(in: store(json: #"[{"name":"Codex","holdOff":\#(holdOff)}]"#))

        #expect(agents.map(\.holdOff) == [holdOff])
        #expect(WatchedAgentSettings.holdOffRange == 10...3600)
    }

    @Test("with nothing stored, every built-in row is checked at its default hold-off")
    func rowsWhenUnset() throws {
        let rows = try WatchedAgentSettings.rows(in: InMemorySettingsStore())

        #expect(
            rows == [
                WatchedAgentRow(name: "Claude Code", isWatched: true, holdOff: 90, source: .builtIn),
                WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn),
            ])
    }

    @Test("a built-in left out of the stored list is an unchecked row at its default hold-off")
    func rowsForPartialSelection() throws {
        let rows = try WatchedAgentSettings.rows(in: store(json: #"[{"name":"Codex","holdOff":120}]"#))

        #expect(
            rows == [
                WatchedAgentRow(name: "Claude Code", isWatched: false, holdOff: 90, source: .builtIn),
                WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 120, source: .builtIn),
            ])
    }

    @Test("a full definition is a checked row set outside Settings, replacing a built-in of the same name")
    func rowsForFullDefinitions() throws {
        var handEditedCodex = WatchedAgent.codex
        handEditedCodex.commandSignature = .namedCommands(commands: [])
        let store = InMemorySettingsStore()
        try WatchedAgentSettings.store([handEditedCodex, aider], in: store)

        let rows = try WatchedAgentSettings.rows(in: store)

        #expect(
            rows == [
                WatchedAgentRow(name: "Claude Code", isWatched: false, holdOff: 90, source: .builtIn),
                WatchedAgentRow(
                    name: "Codex", isWatched: true, holdOff: 300, source: .setOutsideSettings(handEditedCodex)),
                WatchedAgentRow(name: "Aider", isWatched: true, holdOff: 60, source: .setOutsideSettings(aider)),
            ])
    }

    @Test("two full definitions with one name are two rows, and both survive saving an unrelated row")
    func sameNamedFullDefinitionsKeepTheirRows() throws {
        var first = WatchedAgent.codex
        first.commandSignature = .namedCommands(commands: [])
        var second = WatchedAgent.codex
        second.holdOff = 600
        let store = InMemorySettingsStore()
        try WatchedAgentSettings.store([first, second], in: store)

        var rows = try WatchedAgentSettings.rows(in: store)
        #expect(
            rows == [
                WatchedAgentRow(name: "Claude Code", isWatched: false, holdOff: 90, source: .builtIn),
                WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .setOutsideSettings(first)),
                WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 600, source: .setOutsideSettings(second)),
            ])

        rows[0].isWatched = true
        try WatchedAgentSettings.store(rows: rows, in: store)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [.claudeCode, first, second])
    }

    @Test("unchecking one of two same-named full definitions drops only that one")
    func uncheckingOneSameNamedDropsOnlyIt() throws {
        var first = WatchedAgent.codex
        first.commandSignature = .namedCommands(commands: [])
        var second = WatchedAgent.codex
        second.holdOff = 600
        let store = InMemorySettingsStore()
        try WatchedAgentSettings.store([first, second], in: store)

        var rows = try WatchedAgentSettings.rows(in: store)
        rows[1].isWatched = false
        try WatchedAgentSettings.store(rows: rows, in: store)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [second])
    }

    @Test("a selection whose name appears again in the list is unreadable", arguments: [
        #"[{"name":"Codex","holdOff":300},{"name":"Codex","holdOff":120}]"#,
        #"[{"name":"Codex","holdOff":300},FULL]"#,
        #"[FULL,{"name":"Codex","holdOff":300}]"#,
    ])
    func duplicateSelectionIsUnreadable(json: String) throws {
        let full = String(decoding: try JSONEncoder().encode(WatchedAgent.codex), as: UTF8.self)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store(json: json.replacingOccurrences(of: "FULL", with: full)))
        }
    }

    @Test("a selection with a key other than name and holdOff is unreadable", arguments: [
        #"[{"name":"Codex","holdOff":300,"proces":{}}]"#,
        #"[{"name":"Codex","holdOff":300,"enabled":true}]"#,
    ])
    func selectionWithExtraKeyIsUnreadable(json: String) {
        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store(json: json))
        }
    }

    @Test("an unreadable stored list has no rows to show")
    func rowsForUnreadable() {
        #expect(throws: WatchedAgentSettings.Unreadable.self) { try WatchedAgentSettings.rows(in: store(json: "nope")) }
    }

    @Test("saving rows stores checked built-ins by name and hold-off only, and drops unchecked rows")
    func savingRowsStoresSelections() throws {
        let store = InMemorySettingsStore()
        let rows = [
            WatchedAgentRow(name: "Claude Code", isWatched: false, holdOff: 90, source: .builtIn),
            WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 600, source: .builtIn),
            WatchedAgentRow(name: "Aider", isWatched: false, holdOff: 60, source: .setOutsideSettings(aider)),
        ]

        try WatchedAgentSettings.store(rows: rows, in: store)

        let json = try #require(store.object(forKey: WatchedAgentSettings.key) as? Data)
        let entries = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(Set(entries[0].keys) == ["name", "holdOff"])
        var codex = WatchedAgent.codex
        codex.holdOff = 600
        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [codex])
    }

    @Test("saving a checked full definition keeps it whole, with the row's hold-off")
    func savingRowsKeepsFullDefinitions() throws {
        let store = InMemorySettingsStore()
        let rows = [WatchedAgentRow(name: "Aider", isWatched: true, holdOff: 45, source: .setOutsideSettings(aider))]

        try WatchedAgentSettings.store(rows: rows, in: store)

        var expected = aider
        expected.holdOff = 45
        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [expected])
        #expect(
            try WatchedAgentSettings.rows(in: store).last
                == WatchedAgentRow(name: "Aider", isWatched: true, holdOff: 45, source: .setOutsideSettings(expected)))
    }

    @Test("saving a hold-off outside 10 s–1 h is refused and writes nothing", arguments: [9.0, 3601])
    func savingOutOfBoundsIsRefused(holdOff: TimeInterval) {
        let store = InMemorySettingsStore()
        let rows = [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: holdOff, source: .builtIn)]

        #expect(throws: WatchedAgentSettings.OutOfBounds.self) { try WatchedAgentSettings.store(rows: rows, in: store) }
        #expect(store.object(forKey: WatchedAgentSettings.key) == nil)
    }

    @Test("an unchecked row's hold-off isn't checked, since it isn't stored")
    func uncheckedRowIsNotBoundsChecked() throws {
        let store = InMemorySettingsStore()
        let rows = [WatchedAgentRow(name: "Codex", isWatched: false, holdOff: 1, source: .builtIn)]

        try WatchedAgentSettings.store(rows: rows, in: store)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [])
    }
}
