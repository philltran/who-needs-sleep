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
