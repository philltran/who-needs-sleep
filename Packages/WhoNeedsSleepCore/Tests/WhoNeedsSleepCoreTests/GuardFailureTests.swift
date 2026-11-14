import Foundation
import Testing
import WhoNeedsSleepCore

/// A guard failure (ADR-0007): the Mac going to sleep while armed with the lid
/// closed, with no safety rule having disarmed. The app can't veto it, so it
/// records it for the warning state after the wake.
@MainActor
@Suite("Guard failure")
struct GuardFailureTests {
    let calls = CallLog()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)

    func controller() -> ArmingController {
        ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls))
    }

    @Test("a will-sleep while armed with the lid closed is a guard failure")
    func willSleepArmedLidClosed() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)

        arming.systemWillSleep(lidClosed: true, at: start + 300)

        #expect(arming.guardFailure == GuardFailure(sleptAt: start + 300, reason: claudeCode, lidState: .closed))
    }

    @Test("a will-sleep while armed with the lid state unreadable is a guard failure, marked lid unknown")
    func willSleepArmedLidUnknown() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)

        arming.systemWillSleep(lidClosed: nil, at: start + 300)

        #expect(arming.guardFailure == GuardFailure(sleptAt: start + 300, reason: claudeCode, lidState: .unknown))
    }

    @Test("a will-sleep while disarmed with the lid state unreadable isn't a guard failure")
    func willSleepDisarmedLidUnknown() {
        let arming = controller()

        arming.systemWillSleep(lidClosed: nil, at: start + 300)

        #expect(arming.guardFailure == nil)
    }

    @Test("a will-sleep with the lid open is the user's own sleep, not a guard failure")
    func willSleepLidOpen() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)

        arming.systemWillSleep(lidClosed: false, at: start + 300)

        #expect(arming.guardFailure == nil)
    }

    @Test("a will-sleep after a disarm is the disarm working, not a guard failure")
    func willSleepDisarmed() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)
        arming.apply(.disarmed(.noBusyAgent), at: start + 200)

        arming.systemWillSleep(lidClosed: true, at: start + 300)

        #expect(arming.guardFailure == nil)
    }

    @Test("the guard failure outlasts re-arming after the wake")
    func guardFailureSurvivesRearm() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)
        arming.systemWillSleep(lidClosed: true, at: start + 300)

        arming.apply(.disarmed(.noBusyAgent), at: start + 900)
        arming.apply(.armed(claudeCode), at: start + 902)

        #expect(arming.guardFailure?.sleptAt == start + 300)
    }

    @Test("dismissing the guard failure clears it, and the warning with it")
    func dismissClears() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)
        arming.systemWillSleep(lidClosed: true, at: start + 300)

        arming.dismissGuardFailure()

        #expect(arming.guardFailure == nil)
        #expect(
            MenuBarIndicator(state: arming.state, disarmFailed: arming.disarmFailed, guardFailure: arming.guardFailure, displayStayedOn: false)
                == .agentArmed)
    }

    @Test("a new guard failure replaces the previous one")
    func newFailureReplaces() {
        let arming = controller()
        arming.apply(.armed(claudeCode), at: start)
        arming.systemWillSleep(lidClosed: true, at: start + 300)

        arming.systemWillSleep(lidClosed: true, at: start + 900)

        #expect(arming.guardFailure?.sleptAt == start + 900)
    }
}
