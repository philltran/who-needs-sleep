import Foundation
import Testing
import WhoNeedsSleepCore

/// One pass of the agent-armed path: snapshot, AgentDetector, Policy, then the
/// arming controller.
@MainActor
@Suite("Agent arming")
struct AgentArmingTests {
    let calls = CallLog()
    let journal: FakeJournal

    init() {
        journal = FakeJournal(calls)
    }

    func agentArming() -> AgentArming {
        AgentArming(
            watched: WatchedAgent.defaults,
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal))
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])
    }

    @Test("launching with a stale journal and a busy agent resumes armed without clearing the flag first")
    func launchResumesArmed() {
        journal.preload(JournalEntry(armedAt: Recorded.start - 600, reason: .agent(name: "Claude Code", pid: 48962)))
        let arming = agentArming()

        #expect(arming.launch(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(calls.entries == ["write journal", "acquire", "arm"])
        #expect(arming.controller.armedSince == Recorded.start - 600)
        #expect(journal.entry?.armedAt == Recorded.start - 600)
    }

    @Test("launching with a stale journal and no busy agent clears the flag and the journal")
    func launchWithStaleJournalDisarms() {
        journal.preload(JournalEntry(armedAt: Recorded.start - 600, reason: .agent(name: "Claude Code", pid: 48962)))
        let arming = agentArming()

        #expect(arming.launch(with: idle, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
        #expect(calls.entries == ["disarm", "clear journal"])
        #expect(journal.entry == nil)
    }

    @Test("launching with no journal and no busy agent still clears the flag")
    func launchWithoutJournalDisarms() {
        let arming = agentArming()

        #expect(arming.launch(with: idle, at: Recorded.start) == .disarmed(.noBusyAgent))
        #expect(calls.entries == ["disarm", "clear journal"])
    }

    @Test("launching when the snapshot can't be read disarms (fail closed)")
    func launchWithUnreadableSnapshotDisarms() {
        journal.preload(JournalEntry(armedAt: Recorded.start - 600, reason: .agent(name: "Claude Code", pid: 48962)))
        let arming = agentArming()

        #expect(arming.launch(with: nil, at: Recorded.start) == .disarmed(.agentsUnreadable))
        #expect(calls.entries == ["disarm", "clear journal"])
    }

    @Test("launching with a journal that can't be read disarms")
    func launchWithUnreadableJournalDisarms() {
        journal.unreadable = true
        let arming = agentArming()

        #expect(arming.launch(with: idle, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
    }

    @Test("a busy agent arms, and the app disarms once its hold-off has passed")
    func armsThenDisarmsAfterHoldOff() {
        let arming = agentArming()

        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 89) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 91) == .disarmed(.noBusyAgent))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }

    @Test("a snapshot that can't be read disarms at once, even inside a hold-off")
    func unreadableSnapshotDisarms() {
        let arming = agentArming()
        let working = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode, Recorded.caffeinate(parent: Recorded.claudeCode)],
            assertions: [PowerAssertion(pid: 36350, type: "PreventUserIdleSystemSleep")])
        arming.update(with: working, at: Recorded.start)

        #expect(arming.update(with: nil, at: Recorded.start + 2) == .disarmed(.agentsUnreadable))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }
}
