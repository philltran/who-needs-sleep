import Foundation
import Testing
import WhoNeedsSleepCore

/// The watched-agent list, each with its command signature and hold-off, is
/// read from settings.
@Suite("Watched-agent settings")
struct WatchedAgentSettingsTests {
    @Test("with nothing stored, the defaults are Claude Code (90 s), Codex (5 min) and T3 Code (90 s)")
    func defaultsWhenUnset() throws {
        let store = InMemorySettingsStore()

        let agents = try WatchedAgentSettings.watchedAgents(in: store)

        #expect(agents.map(\.name) == ["Claude Code", "Codex", "T3 Code"])
        #expect(agents.map(\.holdOff) == [90, 300, 90])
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
                WatchedAgentRow(name: "T3 Code", isWatched: true, holdOff: 90, source: .builtIn),
            ])
    }

    @Test("a built-in left out of the stored list is an unchecked row at its default hold-off")
    func rowsForPartialSelection() throws {
        let rows = try WatchedAgentSettings.rows(in: store(json: #"[{"name":"Codex","holdOff":120}]"#))

        #expect(
            rows == [
                WatchedAgentRow(name: "Claude Code", isWatched: false, holdOff: 90, source: .builtIn),
                WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 120, source: .builtIn),
                WatchedAgentRow(name: "T3 Code", isWatched: false, holdOff: 90, source: .builtIn),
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
                WatchedAgentRow(name: "T3 Code", isWatched: false, holdOff: 90, source: .builtIn),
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
                WatchedAgentRow(name: "T3 Code", isWatched: false, holdOff: 90, source: .builtIn),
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

    // MARK: Lists stored before T3 Code was built in (#88)

    @Test("a list saved before T3 Code was built in still watches only what it did, with T3 Code unchecked")
    func olderSelectionLeavesT3CodeUnchecked() throws {
        let store = store(json: #"[{"name":"Claude Code","holdOff":90},{"name":"Codex","holdOff":300}]"#)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [.claudeCode, .codex])
        var rows = try WatchedAgentSettings.rows(in: store)
        #expect(rows.map(\.name) == ["Claude Code", "Codex", "T3 Code"])
        #expect(rows.map(\.isWatched) == [true, true, false])

        // Saving something else doesn't turn it on; checking it does.
        rows[1].holdOff = 600
        try WatchedAgentSettings.store(rows: rows, in: store)
        #expect(try WatchedAgentSettings.watchedAgents(in: store).map(\.name) == ["Claude Code", "Codex"])
        rows[2].isWatched = true
        try WatchedAgentSettings.store(rows: rows, in: store)
        #expect(try WatchedAgentSettings.watchedAgents(in: store).last == .t3Code)
    }

    /// A full definition as the builds before #88 wrote it.
    private static let olderFullDefinition = #"""
        {"name":"NAME","holdOff":60,
         "process":{"executablePaths":["*/aider"],"excludedExecutablePaths":[],"requiredArguments":[],"forbiddenArguments":[]},
         "commandSignature":{"namedCommands":{"commands":[
           {"executablePaths":["*/sh"],"excludedExecutablePaths":[],"requiredArguments":["-c"],"forbiddenArguments":[]}]}}}
        """#

    @Test("a full definition stored before #88 still counts any request in its tree, and saving it adds nothing")
    func olderFullDefinitionKeepsItsMeaning() throws {
        let store = store(json: "[\(Self.olderFullDefinition.replacingOccurrences(of: "NAME", with: "Aider"))]")

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [aider])
        #expect(aider.requestSignature == nil)

        try WatchedAgentSettings.store(rows: try WatchedAgentSettings.rows(in: store), in: store)
        let json = try #require(store.object(forKey: WatchedAgentSettings.key) as? Data)
        let entries = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        #expect(entries.map { Set($0.keys) } == [["name", "holdOff", "process", "commandSignature"]])
    }

    @Test("a hand-written definition already named T3 Code passes through, in place of the built-in's row")
    func olderHandWrittenT3Code() throws {
        let store = store(json: "[\(Self.olderFullDefinition.replacingOccurrences(of: "NAME", with: "T3 Code"))]")
        var handWritten = aider
        handWritten.name = "T3 Code"

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [handWritten])
        #expect(
            try WatchedAgentSettings.rows(in: store).filter { $0.name == "T3 Code" } == [
                WatchedAgentRow(name: "T3 Code", isWatched: true, holdOff: 60, source: .setOutsideSettings(handWritten))
            ])
    }

    @Test("a full definition with a key the app doesn't know is unreadable, and saving can't strip the key")
    func fullDefinitionWithUnknownKeyIsUnreadable() throws {
        let encoded = String(decoding: try JSONEncoder().encode([WatchedAgent.t3Code]), as: UTF8.self)
        let mistyped = encoded.replacingOccurrences(of: "requestSignature", with: "requestSignatur")
        try #require(mistyped != encoded)
        let store = store(json: mistyped)

        #expect(throws: WatchedAgentSettings.Unreadable.self) { try WatchedAgentSettings.watchedAgents(in: store) }
        #expect(throws: StoredSettingUnreadable.self) {
            try WatchedAgentSettings.save(
                rows: [], in: store, over: StoredSettingVersion.read(WatchedAgentSettings.key, in: store))
        }
        #expect(store.object(forKey: WatchedAgentSettings.key) as? Data == Data(mistyped.utf8))
    }

    @Test("a full definition with a request signature the app doesn't know is unreadable")
    func unknownRequestSignatureIsUnreadable() throws {
        let encoded = String(decoding: try JSONEncoder().encode([WatchedAgent.t3Code]), as: UTF8.self)
        let mistyped = encoded.replacingOccurrences(of: "caffeinateWaitingOnAgent", with: "caffeinateWaiting")
        try #require(mistyped != encoded)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store(json: mistyped))
        }
    }

    @Test("a full definition keeps its request signature when stored")
    func requestSignatureRoundTrips() throws {
        let store = InMemorySettingsStore()
        try WatchedAgentSettings.store([.t3Code], in: store)

        #expect(try WatchedAgentSettings.watchedAgents(in: store) == [.t3Code])
    }

    // MARK: Definitions stored before helpers could be left out (#83)

    /// Claude Code's full definition as the builds before #83 wrote it.
    private static let olderClaudeCode = #"""
        {"name":"Claude Code","holdOff":90,
         "process":{"executablePaths":["*/.local/share/claude/versions/*"],"excludedExecutablePaths":["*.app/*"],
           "requiredArguments":[],"forbiddenArguments":[]},
         "commandSignature":{"namedCommands":{"commands":[
           {"executablePaths":["*/sh","*/bash","*/zsh"],"excludedExecutablePaths":[],"requiredArguments":["-c"],
            "forbiddenArguments":[]}]}}}
        """#

    /// An idle Claude Code with both helper shells.
    private var idleWithHelpers: SystemSnapshot {
        SystemSnapshot(
            processes: [Recorded.claudeCode, Recorded.t3SupervisorShell(parent: Recorded.claudeCode)]
                + Recorded.fsmonitorHelper(parent: Recorded.claudeCode),
            assertions: [])
    }

    @Test("a full Claude Code definition stored before #83 still counts every matching shell, and saving it adds no key")
    func olderClaudeCodeKeepsItsMeaning() throws {
        let store = store(json: "[\(Self.olderClaudeCode)]")

        let agents = try WatchedAgentSettings.watchedAgents(in: store)
        let shells = ProcessPattern(executablePaths: ["*/sh", "*/bash", "*/zsh"], requiredArguments: ["-c"])
        #expect(agents.map(\.commandSignature) == [.namedCommands(commands: [shells])])
        var detector = AgentDetector(watched: agents)
        #expect(detector.busyAgents(in: idleWithHelpers, at: Recorded.start).map(\.name) == ["Claude Code"])

        try WatchedAgentSettings.store(rows: try WatchedAgentSettings.rows(in: store), in: store)
        #expect(try WatchedAgentSettings.watchedAgents(in: store) == agents)
        let json = try #require(store.object(forKey: WatchedAgentSettings.key) as? Data)
        let entries = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
        let signature = try #require(entries.first?["commandSignature"] as? [String: [String: Any]])
        #expect(signature.mapValues { Set($0.keys) } == ["namedCommands": ["commands"]])
    }

    @Test("Claude Code stored by name and hold-off before #83 leaves the helper shells out")
    func olderSelectionGetsHelpers() throws {
        let agents = try WatchedAgentSettings.watchedAgents(in: store(json: #"[{"name":"Claude Code","holdOff":120}]"#))

        #expect(agents.map(\.holdOff) == [120])
        var detector = AgentDetector(watched: agents)
        #expect(detector.busyAgents(in: idleWithHelpers, at: Recorded.start) == [])
    }

    @Test("a mistyped helpers key in a named-commands signature is unreadable, not ignored")
    func namedCommandsWithUnknownKeyIsUnreadable() throws {
        let encoded = String(decoding: try JSONEncoder().encode([WatchedAgent.claudeCode]), as: UTF8.self)
        let mistyped = encoded.replacingOccurrences(of: #""helpers""#, with: #""helper""#)
        try #require(mistyped != encoded)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: store(json: mistyped))
        }
    }

    @Test(
        "a key beside a command signature's kind, such as misplaced helpers, is unreadable, and saving can't strip it",
        arguments: [(WatchedAgent.claudeCode, "namedCommands"), (.codex, "everyChildExceptHelpers")])
    func keyBesideCommandSignatureIsUnreadable(agent: WatchedAgent, kind: String) throws {
        let encoded = String(decoding: try JSONEncoder().encode([agent]), as: UTF8.self)
        let misplaced = encoded.replacingOccurrences(of: #""\#(kind)":"#, with: #""helpers":[],"\#(kind)":"#)
        try #require(misplaced != encoded)
        let store = store(json: misplaced)

        #expect(throws: WatchedAgentSettings.Unreadable.self) { try WatchedAgentSettings.watchedAgents(in: store) }
        #expect(throws: StoredSettingUnreadable.self) {
            try WatchedAgentSettings.save(
                rows: [], in: store, over: StoredSettingVersion.read(WatchedAgentSettings.key, in: store))
        }
        #expect(store.object(forKey: WatchedAgentSettings.key) as? Data == Data(misplaced.utf8))
    }
}
