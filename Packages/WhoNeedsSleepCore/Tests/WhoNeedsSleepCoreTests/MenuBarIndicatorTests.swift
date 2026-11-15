import Foundation
import Testing
import WhoNeedsSleepCore

/// Which menu-bar icon state the app shows: disarmed, agent-armed, manual
/// override or warning.
@Suite("Menu-bar indicator")
struct MenuBarIndicatorTests {
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)

    @Test("armed and plainly disarmed show their own states")
    func plainStates() {
        #expect(MenuBarIndicator(state: .armed(claudeCode), disarmFailed: false, guardFailure: nil, displayStayedOn: false) == .agentArmed)
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: false, guardFailure: nil, displayStayedOn: false) == .disarmed)
        #expect(MenuBarIndicator(state: .disarmed(.quit), disarmFailed: false, guardFailure: nil, displayStayedOn: false) == .disarmed)
    }

    @Test("a manual override has its own state, distinct from agent-armed", arguments: [
        Date(timeIntervalSince1970: 1_800_003_600), nil,
    ])
    func manualOverrideState(end: Date?) {
        #expect(
            MenuBarIndicator(
                state: .armed(.manualOverride(until: end)), disarmFailed: false, guardFailure: nil,
                displayStayedOn: false) == .manualOverride)
    }

    @Test("an expired override and a manual disarm are plainly disarmed", arguments: [
        DisarmReason.overrideExpired(at: Date(timeIntervalSince1970: 1_800_003_600)), .userDisarmed,
    ])
    func overrideEndingIsPlainlyDisarmed(reason: DisarmReason) {
        #expect(MenuBarIndicator(state: .disarmed(reason), disarmFailed: false, guardFailure: nil, displayStayedOn: false) == .disarmed)
    }

    @Test("a guard failure under a manual override shows the warning")
    func guardFailureUnderOverrideWarns() {
        let override = ArmingReason.manualOverride(until: nil)
        let failure = GuardFailure(sleptAt: Date(timeIntervalSince1970: 1_800_000_000), reason: override, lidState: .closed)

        #expect(MenuBarIndicator(state: .armed(override), disarmFailed: false, guardFailure: failure, displayStayedOn: false) == .warning)
    }

    @Test("disarming because the app can't keep itself armed shows the warning", arguments: [
        DisarmReason.guardCannotConfirm(.reapplyFailed),
        .guardCannotConfirm(.eventSourceUnregistered("display changes")),
        .guardCannotConfirm(.connectionLost),
        .journalUnwritable,
        .keepAwakeRequestFailed,
        .lidGuardFailed,
        .lidGuardUnavailable,
        .watchdogUnhealthy(.notRegistered),
        .watchdogUnhealthy(.needsApproval),
        .watchdogUnhealthy(.notResponding),
        .watchdogUnhealthy(.cannotReachPowerManagement),
        .watchdogUnhealthy(.changedSinceTurnedOn),
    ])
    func failuresWarn(reason: DisarmReason) {
        #expect(MenuBarIndicator(state: .disarmed(reason), disarmFailed: false, guardFailure: nil, displayStayedOn: false) == .warning)
    }

    @Test("a flag that couldn't be cleared shows the warning")
    func failedClearWarns() {
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, guardFailure: nil, displayStayedOn: false) == .warning)
    }

    @Test("a guard failure shows the warning, even once armed again after the wake")
    func guardFailureWarns() {
        let failure = GuardFailure(sleptAt: Date(timeIntervalSince1970: 1_800_000_000), reason: claudeCode, lidState: .closed)

        #expect(MenuBarIndicator(state: .armed(claudeCode), disarmFailed: false, guardFailure: failure, displayStayedOn: false) == .warning)
    }

    @Test("a display that stayed on shows the warning, while still armed and after disarming", arguments: [
        Decision.armed(.agent(name: "Claude Code", pid: 48962)), .disarmed(.noBusyAgent),
    ])
    func displayStayedOnWarns(state: Decision) {
        #expect(MenuBarIndicator(state: state, disarmFailed: false, guardFailure: nil, displayStayedOn: true) == .warning)
    }
}
