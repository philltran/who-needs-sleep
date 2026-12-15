import Foundation
import Testing
import WhoNeedsSleepCore

/// Keeping the flag set while armed (ADR-0007): event bursts, the 5 s
/// backstop, disarm winning every race, and 3 failed re-applies in a row
/// turning the guard's health to "can't confirm". Time is passed in, so the
/// tests are the clock.
@MainActor
@Suite("Re-apply scheduling")
struct ReapplySchedulingTests {
    let calls = CallLog()
    let lidGuard: FakeLidGuard
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    init() {
        lidGuard = FakeLidGuard(calls)
    }

    func armedController() -> ArmingController {
        let controller = ArmingController(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls))
        controller.apply(claudeCode, at: start)
        return controller
    }

    /// Runs every re-apply that falls due up to `end`, as the app's timer
    /// would, and returns when each kernel call happened, in seconds after
    /// `start`.
    func run(_ controller: ArmingController, until end: Date) -> [TimeInterval] {
        var reapplied: [TimeInterval] = []
        while let due = controller.nextReapply, due <= end {
            let before = kernelArms
            controller.reapplyIfDue(at: due)
            if kernelArms > before { reapplied.append(due.timeIntervalSince(start)) }
        }
        return reapplied
    }

    var kernelArms: Int { calls.entries.filter { $0 == "arm" }.count }

    @Test("while armed, the backstop re-applies every 5 s")
    func backstopTicks() {
        let controller = armedController()

        #expect(run(controller, until: start + 16) == [5, 10, 15])
    }

    @Test("a new decision to stay armed leaves re-applying to the schedule")
    func stayingArmedDoesNotCallTheKernel() {
        let controller = armedController()

        controller.apply(claudeCode, at: start + 2)
        controller.apply(claudeCode, at: start + 4)

        #expect(kernelArms == 1)
    }

    @Test("an event re-applies at once, then 0.5, 1, 2 and 5 s later")
    func eventBurst() {
        let controller = armedController()
        _ = run(controller, until: start + 1)

        controller.reapplyEvent(at: start + 1)
        #expect(kernelArms == 2)

        // 5 is the backstop's own tick.
        #expect(run(controller, until: start + 7) == [1.5, 2, 3, 5, 6])
    }

    @Test("a timer tick long after the last one means the Mac slept, so it starts a wake burst")
    func gapStartsWakeBurst() {
        let controller = armedController()

        controller.reapplyIfDue(at: start + 60)
        #expect(kernelArms == 2)

        // 65 is also the backstop's next tick.
        #expect(run(controller, until: start + 66) == [60.5, 61, 62, 65])
    }

    @Test("ticks on time, even a little late, don't start a wake burst")
    func punctualTicksStartNoBurst() {
        let controller = armedController()

        controller.reapplyIfDue(at: start + 5)
        controller.reapplyIfDue(at: start + 14)

        #expect(controller.nextReapply == start + 19)
    }

    @Test("a gap while disarmed starts nothing")
    func gapWhileDisarmedIsIgnored() {
        let controller = armedController()
        controller.apply(.disarmed(.noBusyAgent), at: start + 1)
        let before = calls.entries

        controller.reapplyIfDue(at: start + 600)

        #expect(calls.entries == before)
        #expect(controller.nextReapply == nil)
    }

    @Test("disarming mid-burst cancels the rest of the burst and the backstop")
    func disarmCancelsPendingReapplies() {
        let controller = armedController()
        controller.reapplyEvent(at: start + 1)
        #expect(run(controller, until: start + 2.5) == [1.5, 2])

        controller.apply(.disarmed(.noBusyAgent), at: start + 2.5)

        #expect(controller.nextReapply == nil)
        #expect(run(controller, until: start + 60) == [])
        controller.reapplyIfDue(at: start + 6)
        #expect(calls.entries.last == "clear journal")
    }

    @Test("an event while disarmed doesn't touch the flag, even if a clear failed")
    func eventWhileDisarmedIsIgnored() {
        let controller = armedController()
        lidGuard.failsDisarm = true
        controller.apply(.disarmed(.noBusyAgent), at: start + 1)
        let before = calls.entries

        controller.reapplyEvent(at: start + 2)
        controller.reapplyIfDue(at: start + 10)

        #expect(calls.entries == before)
        #expect(controller.nextReapply == nil)
    }

    @Test("3 failed re-applies in a row turn the guard's health to can't confirm")
    func threeFailuresCannotConfirm() {
        let controller = armedController()
        lidGuard.failsArm = true

        _ = run(controller, until: start + 10)
        #expect(controller.health == .ok)

        _ = run(controller, until: start + 15)
        #expect(controller.health == .cannotConfirm(.reapplyFailed))
    }

    @Test("a successful re-apply resets the count of failures in a row")
    func successResetsFailures() {
        let controller = armedController()
        lidGuard.failsArm = true
        _ = run(controller, until: start + 10)

        lidGuard.failsArm = false
        _ = run(controller, until: start + 15)
        lidGuard.failsArm = true
        _ = run(controller, until: start + 25)

        #expect(controller.health == .ok)
    }

    @Test("an unhealthy guard is never re-applied, by event or by schedule, even before Policy disarms")
    func unhealthyGuardSkipsKernel() {
        let controller = armedController()
        lidGuard.health = .cannotConfirm(.connectionLost)

        controller.reapplyEvent(at: start + 1)
        controller.reapplyIfDue(at: start + 5)

        #expect(kernelArms == 1)
    }

    @Test("the failures-in-a-row count starts again after a disarm")
    func disarmResetsFailures() {
        let controller = armedController()
        lidGuard.failsArm = true
        _ = run(controller, until: start + 10)

        controller.apply(.disarmed(.noBusyAgent), at: start + 11)
        lidGuard.failsArm = false
        controller.apply(claudeCode, at: start + 12)
        lidGuard.failsArm = true
        _ = run(controller, until: start + 17)

        #expect(controller.health == .ok)
    }

    @Test("a re-apply that fails once doesn't disarm on its own")
    func singleFailureStaysArmed() {
        let controller = armedController()
        lidGuard.failsArm = true

        _ = run(controller, until: start + 5)

        #expect(controller.state == claudeCode)
    }
}

/// The same rules through the agent-armed path, where Policy turns an
/// unhealthy guard into a disarm with a warning reason.
@MainActor
@Suite("Re-apply health through Policy")
struct ReapplyHealthPolicyTests {
    let calls = CallLog()
    let lidGuard: FakeLidGuard
    let arming: AgentArming

    init() {
        let calls = calls
        lidGuard = FakeLidGuard(calls)
        arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400))
        arming.update(
            with: SystemSnapshot(
                processes: [
                    Recorded.loginShell, Recorded.claudeCode,
                    Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
                ],
                assertions: []),
            at: Recorded.start)
    }

    @Test("the third failed re-apply in a row disarms, naming why")
    func thirdFailureDisarms() {
        lidGuard.failsArm = true

        arming.reapplyEvent(at: Recorded.start + 1)
        arming.reapplyIfDue(at: Recorded.start + 1.5)
        #expect(arming.controller.state == .armed(.agent(name: "Claude Code", pid: 48962)))

        let decision = arming.reapplyIfDue(at: Recorded.start + 2)

        #expect(decision == .disarmed(.guardCannotConfirm(.reapplyFailed)))
        #expect(calls.entries.suffix(3) == ["disarm", "release", "clear journal"])
    }

    @Test("can't confirm stays the disarm reason while the agent is still busy")
    func cannotConfirmIsSticky() {
        lidGuard.failsArm = true
        for offset in [1.0, 1.5, 2] {
            arming.reapplyEvent(at: Recorded.start + offset)
        }
        lidGuard.failsArm = false

        let decision = arming.update(
            with: SystemSnapshot(
                processes: [
                    Recorded.loginShell, Recorded.claudeCode,
                    Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
                ],
                assertions: []),
            at: Recorded.start + 4)

        #expect(decision == .disarmed(.guardCannotConfirm(.reapplyFailed)))
    }

    @Test("a lost connection to power management disarms before the next re-apply calls the kernel")
    func connectionLostDisarmsWithoutReapplying() {
        lidGuard.health = .cannotConfirm(.connectionLost)

        let decision = arming.reapplyIfDue(at: Recorded.start + 5)

        #expect(decision == .disarmed(.guardCannotConfirm(.connectionLost)))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }

    @Test("an event on an unhealthy guard disarms without calling the kernel")
    func eventOnUnhealthyGuardDisarms() {
        lidGuard.health = .cannotConfirm(.connectionLost)

        let decision = arming.reapplyEvent(at: Recorded.start + 1)

        #expect(decision == .disarmed(.guardCannotConfirm(.connectionLost)))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }

    @Test("an event source that fails to register disarms and refuses to arm")
    func eventSourceFailureDisarms() {
        let decision = arming.eventSourceFailed("display changes", at: Recorded.start + 1)

        #expect(decision == .disarmed(.guardCannotConfirm(.eventSourceUnregistered("display changes"))))
        #expect(arming.controller.health == .cannotConfirm(.eventSourceUnregistered("display changes")))
    }
}
