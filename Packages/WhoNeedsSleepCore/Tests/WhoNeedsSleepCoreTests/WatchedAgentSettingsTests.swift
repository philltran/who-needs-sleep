import Foundation
import Testing
import WhoNeedsSleepCore

/// The watched-agent list, each with its command signature and hold-off, is
/// read from settings.
@Suite("Watched-agent settings")
struct WatchedAgentSettingsTests {
    /// A throwaway defaults domain, so tests never touch the app's settings.
    final class TemporaryDefaults {
        let name = "who-needs-sleep-tests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() {
            defaults = UserDefaults(suiteName: name)!
        }

        deinit {
            defaults.removePersistentDomain(forName: name)
        }
    }

    @Test("with nothing stored, the defaults are Claude Code (90 s) and Codex (5 min)")
    func defaultsWhenUnset() throws {
        let temporary = TemporaryDefaults()

        let agents = try WatchedAgentSettings.watchedAgents(in: temporary.defaults)

        #expect(agents.map(\.name) == ["Claude Code", "Codex"])
        #expect(agents.map(\.holdOff) == [90, 300])
        #expect(agents == WatchedAgent.defaults)
    }

    @Test("a stored list, with its own signatures and hold-offs, replaces the defaults")
    func storedListIsRead() throws {
        let temporary = TemporaryDefaults()
        var claudeCode = WatchedAgent.claudeCode
        claudeCode.holdOff = 120
        let aider = WatchedAgent(
            name: "Aider",
            process: ProcessPattern(executablePaths: ["*/aider"]),
            commandSignature: .namedCommands(commands: [ProcessPattern(executablePaths: ["*/sh"], requiredArguments: ["-c"])]),
            holdOff: 60)
        try WatchedAgentSettings.store([claudeCode, aider], in: temporary.defaults)

        #expect(try WatchedAgentSettings.watchedAgents(in: temporary.defaults) == [claudeCode, aider])
    }

    @Test("a stored value that can't be read is an error, not the defaults")
    func unreadableValueThrows() {
        let temporary = TemporaryDefaults()
        temporary.defaults.set(Data("not json".utf8), forKey: WatchedAgentSettings.key)

        #expect(throws: WatchedAgentSettings.Unreadable.self) {
            try WatchedAgentSettings.watchedAgents(in: temporary.defaults)
        }
    }
}
