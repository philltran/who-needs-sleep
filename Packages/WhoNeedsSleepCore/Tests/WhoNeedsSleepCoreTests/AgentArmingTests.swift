import Foundation
import Testing
import WhoNeedsSleepCore

/// One pass of the agent-armed path: snapshot, AgentDetector, Policy, then the
/// arming controller.
@MainActor
@Suite("Agent arming")
struct AgentArmingTests {
    let calls = CallLog()

    func agentArming() -> AgentArming {
        AgentArming(
            watched: WatchedAgent.defaults,
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls)))
    }

    @Test("a busy agent arms, and the app disarms once its hold-off has passed")
    func armsThenDisarmsAfterHoldOff() {
        let arming = agentArming()
        let working = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
        let idle = SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])

        #expect(arming.update(with: working, at: Recorded.start) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 89) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(arming.update(with: idle, at: Recorded.start + 91) == .disarmed(.noBusyAgent))
        #expect(calls.entries == ["acquire", "arm", "arm", "disarm", "release"])
    }

    @Test("a snapshot that can't be read disarms at once, even inside a hold-off")
    func unreadableSnapshotDisarms() {
        let arming = agentArming()
        let working = SystemSnapshot(
            processes: [Recorded.loginShell, Recorded.claudeCode, Recorded.caffeinate(parent: Recorded.claudeCode)],
            assertions: [PowerAssertion(pid: 36350, type: "PreventUserIdleSystemSleep")])
        arming.update(with: working, at: Recorded.start)

        #expect(arming.update(with: nil, at: Recorded.start + 2) == .disarmed(.agentsUnreadable))
        #expect(calls.entries == ["acquire", "arm", "disarm", "release"])
    }
}
