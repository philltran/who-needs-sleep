import Foundation
import Testing
import WhoNeedsSleepCore

/// The Policy seam for the manual override: arming, expiry, and how it
/// interacts with agent-armed, manual disarm and the safety rules.
@Suite("Policy: manual override")
struct ManualOverridePolicyTests {
    let claudeCode = BusyAgent(name: "Claude Code", pid: 48962)

    /// A local time today, so the 24-hour wording doesn't depend on the time
    /// zone the tests run in.
    func at(_ hour: Int, _ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))!
    }

    @Test("an override with a duration arms, naming when it ends in 24-hour time")
    func timedOverrideArms() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), watchdog: .healthy, override: ManualOverride(until: at(14, 32)), now: at(12, 32)))

        #expect(decision == .armed(.manualOverride(until: at(14, 32))))
        #expect(decision.description == "manual override until 14:32")
    }

    @Test("morning times are zero-padded 24-hour times")
    func morningTime() {
        let override = ManualOverride(until: at(9, 5))

        #expect(
            Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .healthy, override: override, now: at(8, 0)))
                .description == "manual override until 09:05")
        #expect(
            Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .healthy, override: override, now: at(9, 5)))
                .description == "disarmed: manual override ended at 09:05")
    }

    @Test("an override chosen after a manual disarm arms while the disarm still holds off a busy agent")
    func overrideArmsDuringSuppression() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([claudeCode]), watchdog: .healthy, override: ManualOverride(until: at(14, 32)),
                userDisarm: UserDisarm(holdingOff: [claudeCode]), now: at(13, 0)))

        #expect(decision == .armed(.manualOverride(until: at(14, 32))))
    }

    @Test("an override chosen after a manual disarm that has expired names its end, not the disarm")
    func expiredOverrideOutranksManualDisarm() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([claudeCode]), watchdog: .healthy, override: ManualOverride(until: at(14, 32)),
                userDisarm: UserDisarm(holdingOff: [claudeCode]), now: at(15, 0)))

        #expect(decision == .disarmed(.overrideExpired(at: at(14, 32))))
    }

    @Test("an override until turned off arms however much later it is")
    func untilTurnedOffArms() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), watchdog: .healthy, override: ManualOverride(until: nil),
                now: at(12, 32) + 30 * 24 * 3600))

        #expect(decision == .armed(.manualOverride(until: nil)))
        #expect(decision.description == "manual override until you turn it off")
    }

    @Test("an override still arms the second before it ends, and disarms at its end, naming when it ended")
    func overrideExpires() {
        let override = ManualOverride(until: at(14, 32))
        func decide(at now: Date) -> Decision {
            Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .healthy, override: override, now: now))
        }

        #expect(decide(at: at(14, 32) - 1) == .armed(.manualOverride(until: at(14, 32))))
        #expect(decide(at: at(14, 32)) == .disarmed(.overrideExpired(at: at(14, 32))))
        #expect(decide(at: at(14, 32)).description == "disarmed: manual override ended at 14:32")
        #expect(decide(at: at(16, 0)) == .disarmed(.overrideExpired(at: at(14, 32))))
    }

    @Test("a busy agent is the arming reason under an override, and the override takes over when it finishes")
    func agentWinsOverOverride() {
        let override = ManualOverride(until: at(14, 32))

        #expect(
            Policy.decide(
                PolicySnapshot(agents: .read([claudeCode]), watchdog: .healthy, override: override, now: at(13, 0)))
                == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(
            Policy.decide(PolicySnapshot(agents: .read([]), watchdog: .healthy, override: override, now: at(13, 2)))
                == .armed(.manualOverride(until: at(14, 32))))
    }

    @Test("a busy agent arms after the override has expired")
    func agentArmsAfterExpiry() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([claudeCode]), watchdog: .healthy, override: ManualOverride(until: at(14, 32)),
                now: at(15, 0)))

        #expect(decision == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("agent activity that can't be read doesn't disarm an override, which doesn't depend on it")
    func unreadableAgentsKeepOverride() {
        let decision = Policy.decide(
            PolicySnapshot(agents: .unreadable, watchdog: .healthy, override: ManualOverride(until: nil), now: at(13, 0)))

        #expect(decision == .armed(.manualOverride(until: nil)))
    }

    @Test("agent activity that can't be read disarms once the override has expired (fail closed)")
    func unreadableAgentsAfterExpiryDisarm() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .unreadable, watchdog: .healthy, override: ManualOverride(until: at(14, 32)), now: at(15, 0)))

        #expect(decision == .disarmed(.agentsUnreadable))
    }

    @Test("a guard that can't confirm disarms under the override (fail closed)", arguments: [
        CannotConfirmReason.reapplyFailed, .connectionLost, .eventSourceUnregistered("display changes"),
    ])
    func unconfirmedGuardDisarmsOverride(reason: CannotConfirmReason) {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), guardHealth: .cannotConfirm(reason), watchdog: .healthy,
                override: ManualOverride(until: nil), now: at(13, 0)))

        #expect(decision == .disarmed(.guardCannotConfirm(reason)))
    }

    @Test("an unhealthy watchdog refuses to arm for the override", arguments: [
        WatchdogProblem.notRegistered, .needsApproval, .notResponding, .cannotReachPowerManagement,
        .changedSinceTurnedOn,
    ])
    func unhealthyWatchdogDisarmsOverride(problem: WatchdogProblem) {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), watchdog: .unhealthy(problem), override: ManualOverride(until: at(14, 32)),
                now: at(13, 0)))

        #expect(decision == .disarmed(.watchdogUnhealthy(problem)))
    }

    @Test("a manual disarm keeps an agent it holds off from arming while it's still busy")
    func manualDisarmSuppressesBusyAgent() {
        let decision = Policy.decide(
            PolicySnapshot(agents: .read([claudeCode]), watchdog: .healthy, userDisarm: UserDisarm(holdingOff: [claudeCode]), now: at(13, 0)))

        #expect(decision == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
    }

    @Test("once nothing is held off, the manual disarm stays the reason until an agent is busy again")
    func manualDisarmEndsWithTheBusyStretch() {
        func decide(_ agents: AgentActivity) -> Decision {
            Policy.decide(PolicySnapshot(agents: agents, watchdog: .healthy, userDisarm: UserDisarm(holdingOff: []), now: at(13, 0)))
        }

        #expect(decide(.read([])) == .disarmed(.userDisarmed))
        #expect(decide(.read([claudeCode])) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("agent activity that can't be read is the disarm reason after a manual disarm (fail closed)")
    func unreadableAgentsOutrankManualDisarm() {
        let decision = Policy.decide(
            PolicySnapshot(agents: .unreadable, watchdog: .healthy, userDisarm: UserDisarm(holdingOff: []), now: at(13, 0)))

        #expect(decision == .disarmed(.agentsUnreadable))
    }

    @Test("safety rules outrank a manual disarm, so their warning shows")
    func safetyRulesOutrankManualDisarm() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([]), watchdog: .unhealthy(.notResponding), userDisarm: UserDisarm(holdingOff: [claudeCode]), now: at(13, 0)))

        #expect(decision == .disarmed(.watchdogUnhealthy(.notResponding)))
    }
}
