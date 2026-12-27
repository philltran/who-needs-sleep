import Foundation
import Testing
import WhoNeedsSleepCore

/// The Policy seam for the processes a manual disarm holds off (#80): a busy
/// agent arms unless every busy agent is held off, and the reason names the
/// held agents.
@Suite("Policy: held-off agents")
struct HeldOffPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let claudeCode = BusyAgent(name: "Claude Code", pid: 48962)
    let codex = BusyAgent(name: "Codex", pid: 81000)

    func decide(
        busy: [BusyAgent], holdingOff held: [BusyAgent], override: ManualOverride? = nil
    ) -> Decision {
        Policy.decide(
            PolicySnapshot(
                agents: .read(busy), watchdog: .healthy, override: override, userDisarm: UserDisarm(holdingOff: held),
                now: now))
    }

    @Test("a busy agent that isn't held off arms, even while a held one is still busy")
    func anotherBusyAgentArms() {
        #expect(decide(busy: [claudeCode, codex], holdingOff: [claudeCode]) == .armed(.agent(name: "Codex", pid: 81000)))
    }

    @Test("with every busy agent held off, the disarm reason names them")
    func everyBusyAgentHeldOff() {
        let decision = decide(busy: [claudeCode], holdingOff: [claudeCode])

        #expect(decision == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
        #expect(decision.description == "disarmed: you disarmed; holding off Claude Code until it's idle or the lid opens")
    }

    @Test("the reason names each held agent once, in the held order")
    func reasonDeduplicatesByName() {
        let secondClaude = BusyAgent(name: "Claude Code", pid: 50000)
        let decision = decide(busy: [claudeCode, codex, secondClaude], holdingOff: [claudeCode, codex, secondClaude])

        #expect(decision == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code", "Codex", "Claude Code"])))
        #expect(
            decision.description
                == "disarmed: you disarmed; holding off Claude Code and Codex until they're idle or the lid opens")
        #expect(
            DisarmReason.userDisarmedHoldingOff(agents: ["Claude Code", "Codex", "Gemini"]).description
                == "you disarmed; holding off Claude Code, Codex and Gemini until they're idle or the lid opens")
    }

    @Test("two held processes of one agent read as they, as wns status counts them")
    func pronounFollowsProcessCount() {
        let secondClaude = BusyAgent(name: "Claude Code", pid: 50000)

        #expect(
            decide(busy: [claudeCode, secondClaude], holdingOff: [claudeCode, secondClaude]).description
                == "disarmed: you disarmed; holding off Claude Code until they're idle or the lid opens")
    }

    @Test("the reason says whether the app has armed since the disarm, for the session log")
    func reasonCarriesArmedSince() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: .read([claudeCode]), watchdog: .healthy,
                userDisarm: UserDisarm(holdingOff: [claudeCode], armedSince: true), now: now))

        #expect(decision == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"], armedSince: true)))
        #expect(decision.description == "disarmed: you disarmed; holding off Claude Code until it's idle or the lid opens")
    }

    @Test("a process on a held pid with a different start time isn't held off")
    func reusedPIDIsNotHeldOff() {
        let reused = BusyAgent(name: "Claude Code", pid: 48962, startTime: now)

        #expect(decide(busy: [reused], holdingOff: [claudeCode]) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("with nothing held off, the reason is the plain disarm")
    func nothingHeldOff() {
        let decision = decide(busy: [], holdingOff: [])

        #expect(decision == .disarmed(.userDisarmed))
        #expect(decision.description == "disarmed: you disarmed")
    }

    @Test("a held agent that isn't busy at this reading isn't named")
    func heldButNotBusy() {
        #expect(decide(busy: [], holdingOff: [claudeCode]) == .disarmed(.userDisarmed))
    }

    /// Claude Code running under T3 Code.
    let t3Code = BusyAgent(name: "T3 Code", pid: 74010)
    var covered: BusyAgent {
        BusyAgent(name: "Claude Code", pid: 74100, startTime: now, runBy: [t3Code])
    }

    @Test("an agent running under a held-off T3 Code doesn't arm, and the reason names only T3 Code")
    func coveredAgentDoesntArm() {
        #expect(
            decide(busy: [covered, t3Code], holdingOff: [t3Code])
                == .disarmed(.userDisarmedHoldingOff(agents: ["T3 Code"])))
    }

    @Test("an agent running under a T3 Code that isn't held off arms, as does one under a new T3 Code on a held one's pid")
    func coverNeedsTheHold() {
        #expect(
            decide(busy: [covered, claudeCode, t3Code], holdingOff: [claudeCode])
                == .armed(.agent(name: "Claude Code", pid: 74100)))
        let earlier = BusyAgent(name: "T3 Code", pid: 74010, startTime: now - 86400)
        #expect(
            decide(busy: [covered, t3Code], holdingOff: [earlier]) == .armed(.agent(name: "Claude Code", pid: 74100)))
    }

    @Test("an agent outside the held-off T3 Code arms, and an override outranks one that's only covered")
    func coveredAgentBesideOtherReasons() {
        let override = ManualOverride(until: now + 3600)

        #expect(
            decide(busy: [covered, codex, t3Code], holdingOff: [t3Code], override: override)
                == .armed(.agent(name: "Codex", pid: 81000)))
        #expect(
            decide(busy: [covered, t3Code], holdingOff: [t3Code], override: override)
                == .armed(.manualOverride(until: now + 3600)))
    }

    @Test("an override chosen while agents are held off arms while only held agents are busy")
    func overrideArmsBehindHeldAgents() {
        let override = ManualOverride(until: now + 3600)

        #expect(decide(busy: [claudeCode], holdingOff: [claudeCode], override: override) == .armed(.manualOverride(until: now + 3600)))
    }

    @Test("a busy agent that isn't held off outranks an override chosen while agents are held off")
    func unheldAgentOutranksOverride() {
        let override = ManualOverride(until: now + 3600)

        #expect(
            decide(busy: [claudeCode, codex], holdingOff: [claudeCode], override: override)
                == .armed(.agent(name: "Codex", pid: 81000)))
    }
}
