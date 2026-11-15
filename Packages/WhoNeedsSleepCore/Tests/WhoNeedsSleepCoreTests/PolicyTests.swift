import Foundation
import Testing
import WhoNeedsSleepCore

/// The Policy seam: a snapshot in, a decision with its reason out.
@Suite("Policy")
struct PolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("a busy watched agent arms, naming the agent and its pid")
    func busyAgentArms() {
        let decision = Policy.decide(PolicySnapshot(agents: .read([BusyAgent(name: "Claude Code", pid: 48962)]), watchdog: .healthy, now: now))

        #expect(decision == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(decision.description == "agent-armed: Claude Code (48962)")
    }

    @Test("with several busy agents the first one is the arming reason")
    func firstBusyAgentIsTheReason() {
        let busy = [BusyAgent(name: "Codex", pid: 81000), BusyAgent(name: "Claude Code", pid: 48962)]

        #expect(Policy.decide(PolicySnapshot(agents: .read(busy), watchdog: .healthy, now: now)) == .armed(.agent(name: "Codex", pid: 81000)))
    }

    @Test("no busy watched agent disarms")
    func noBusyAgentDisarms() {
        let decision = Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .healthy, now: now))

        #expect(decision == .disarmed(.noBusyAgent))
        #expect(decision.description == "disarmed: no watched agent is busy")
    }

    @Test("agent activity that can't be read disarms (fail closed)")
    func unreadableAgentsDisarm() {
        let decision = Policy.decide(PolicySnapshot(agents: .unreadable, watchdog: .healthy, now: now))

        #expect(decision == .disarmed(.agentsUnreadable))
        #expect(decision.description == "disarmed: can't read which agents are running")
    }

    @Test("a guard that can't confirm it keeps the flag set disarms, even with a busy agent (fail closed)")
    func unconfirmedGuardDisarms() {
        let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])

        let decision = Policy.decide(PolicySnapshot(agents: busy, guardHealth: .cannotConfirm(.reapplyFailed), watchdog: .healthy, now: now))

        #expect(decision == .disarmed(.guardCannotConfirm(.reapplyFailed)))
        #expect(
            decision.description
                == "disarmed: can't keep the lid guard armed: 3 re-applies of the lid-sleep flag failed in a row")
    }

    @Test("an unconfirmed guard is the disarm reason even when no agent is busy, so the warning stays")
    func unconfirmedGuardOutranksIdleAgents() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), guardHealth: .cannotConfirm(.eventSourceUnregistered("display changes")),
                watchdog: .healthy, now: now))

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

    @Test("an unhealthy watchdog refuses to arm, even with a busy agent", arguments: [
        (WatchdogProblem.notRegistered, "disarmed: the watchdog isn't registered"),
        (.needsApproval, "disarmed: the watchdog needs approval in System Settings > General > Login Items"),
        (.notResponding, "disarmed: the watchdog isn't responding"),
        (.cannotReachPowerManagement, "disarmed: the watchdog can't reach macOS power management"),
        (.changedSinceTurnedOn, "disarmed: the watchdog changed since it was turned on"),
    ])
    func unhealthyWatchdogDisarms(problem: WatchdogProblem, wording: String) {
        let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])

        let decision = Policy.decide(PolicySnapshot(agents: busy, watchdog: .unhealthy(problem), now: now))

        #expect(decision == .disarmed(.watchdogUnhealthy(problem)))
        #expect(decision.description == wording)
    }

    @Test("an unhealthy watchdog is the disarm reason even when no agent is busy, so it shows")
    func unhealthyWatchdogOutranksIdleAgents() {
        let decision = Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .unhealthy(.notRegistered), now: now))

        #expect(decision == .disarmed(.watchdogUnhealthy(.notRegistered)))
    }

    @Test("an unhealthy watchdog outranks unreadable agents")
    func unhealthyWatchdogOutranksUnreadableAgents() {
        let decision = Policy.decide(PolicySnapshot(agents: .unreadable, watchdog: .unhealthy(.notResponding), now: now))

        #expect(decision == .disarmed(.watchdogUnhealthy(.notResponding)))
    }

    @Test("a guard that can't confirm outranks an unhealthy watchdog, keeping its relaunch hint")
    func unconfirmedGuardOutranksWatchdog() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), guardHealth: .cannotConfirm(.connectionLost), watchdog: .unhealthy(.notRegistered), now: now))

        #expect(decision == .disarmed(.guardCannotConfirm(.connectionLost)))
    }
}
