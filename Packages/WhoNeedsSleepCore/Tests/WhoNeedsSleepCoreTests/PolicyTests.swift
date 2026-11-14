import Testing
import WhoNeedsSleepCore

/// The Policy seam: a snapshot in, a decision with its reason out.
@Suite("Policy")
struct PolicyTests {
    @Test("a busy watched agent arms, naming the agent and its pid")
    func busyAgentArms() {
        let decision = Policy.decide(PolicySnapshot(agents: .read([BusyAgent(name: "Claude Code", pid: 48962)])))

        #expect(decision == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(decision.description == "agent-armed: Claude Code (48962)")
    }

    @Test("with several busy agents the first one is the arming reason")
    func firstBusyAgentIsTheReason() {
        let busy = [BusyAgent(name: "Codex", pid: 81000), BusyAgent(name: "Claude Code", pid: 48962)]

        #expect(Policy.decide(PolicySnapshot(agents: .read(busy))) == .armed(.agent(name: "Codex", pid: 81000)))
    }

    @Test("no busy watched agent disarms")
    func noBusyAgentDisarms() {
        let decision = Policy.decide(PolicySnapshot(agents: .read([])))

        #expect(decision == .disarmed(.noBusyAgent))
        #expect(decision.description == "disarmed: no watched agent is busy")
    }

    @Test("agent activity that can't be read disarms (fail closed)")
    func unreadableAgentsDisarm() {
        let decision = Policy.decide(PolicySnapshot(agents: .unreadable))

        #expect(decision == .disarmed(.agentsUnreadable))
        #expect(decision.description == "disarmed: can't read which agents are running")
    }

    @Test("a guard that can't confirm it keeps the flag set disarms, even with a busy agent (fail closed)")
    func unconfirmedGuardDisarms() {
        let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])

        let decision = Policy.decide(PolicySnapshot(agents: busy, guardHealth: .cannotConfirm(.reapplyFailed)))

        #expect(decision == .disarmed(.guardCannotConfirm(.reapplyFailed)))
        #expect(
            decision.description
                == "disarmed: can't keep the lid guard armed: 3 re-applies of the lid-sleep flag failed in a row")
    }

    @Test("an unconfirmed guard is the disarm reason even when no agent is busy, so the warning stays")
    func unconfirmedGuardOutranksIdleAgents() {
        let decision = Policy.decide(
            PolicySnapshot(agents: .read([]), guardHealth: .cannotConfirm(.eventSourceUnregistered("display changes"))))

        #expect(decision == .disarmed(.guardCannotConfirm(.eventSourceUnregistered("display changes"))))
        #expect(decision.description == "disarmed: can't keep the lid guard armed: couldn't watch for display changes")
    }

    @Test("a lid guard that can't open has its own disarm reason, distinct from a failed set")
    func lidGuardUnavailableWording() {
        #expect(
            Decision.disarmed(.lidGuardUnavailable).description
                == "disarmed: can't reach macOS power management, so the app can't arm")
        #expect(Decision.disarmed(.lidGuardFailed).description == "disarmed: couldn't set the lid-sleep flag")
    }
}
