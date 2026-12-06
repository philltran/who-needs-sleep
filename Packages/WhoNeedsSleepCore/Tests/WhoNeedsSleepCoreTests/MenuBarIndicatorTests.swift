import Foundation
import Testing
import WhoNeedsSleepCore

/// Which of the six looks the menu-bar icon shows, and the sentence that says
/// what closing the lid will do (ADR-0012).
@Suite("Menu-bar indicator")
struct MenuBarIndicatorTests {
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)
    let slept = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("armed and plainly disarmed show their own looks")
    func plainLooks() {
        #expect(MenuBarIndicator(state: .armed(claudeCode)).look == .agentArmed)
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent)).look == .disarmed)
        #expect(MenuBarIndicator(state: .disarmed(.quit)).look == .disarmed)
    }

    @Test("a manual override has its own look, distinct from agent-armed", arguments: [
        Date(timeIntervalSince1970: 1_800_003_600), nil,
    ])
    func manualOverrideLook(end: Date?) {
        #expect(MenuBarIndicator(state: .armed(.manualOverride(until: end))).look == .manualOverride)
    }

    @Test("an expired override and a manual disarm are plainly disarmed", arguments: [
        DisarmReason.overrideExpired(at: Date(timeIntervalSince1970: 1_800_003_600)), .userDisarmed,
    ])
    func overrideEndingIsPlainlyDisarmed(reason: DisarmReason) {
        #expect(MenuBarIndicator(state: .disarmed(reason)).look == .disarmed)
    }

    @Test("until the launch pass finishes, the look is starting")
    func starting() {
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent), starting: true).look == .starting)
    }

    @Test("a warning outranks starting up, and while starting the flag isn't confirmed cleared")
    func warningOutranksStarting() {
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true, starting: true).look
                == .warningMayNotSleep)
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, starting: true).look
                == .warningMayNotSleep)
    }

    /// While starting, the disarm reason is undecided, or the lost connection
    /// the lid guard's first open just fixed (#72), as `wns status` says.
    @Test("while starting, a failure disarm reason is no warning, so the look stays starting and names no reason")
    func startingHidesDisarmReason() {
        let indicator = MenuBarIndicator(state: .disarmed(.guardCannotConfirm(.connectionLost)), starting: true)

        #expect(indicator.look == .starting)
        #expect(
            indicator.sentence
                == "who-needs-sleep: starting up. Whether closing the lid sleeps the Mac isn't confirmed yet.")
        #expect(
            MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), starting: true).look == .starting)
    }

    @Test("disarming because the app can't keep itself armed warns that the lid will sleep", arguments: [
        DisarmReason.guardCannotConfirm(.reapplyFailed),
        .guardCannotConfirm(.eventSourceUnregistered("display changes")),
        .guardCannotConfirm(.connectionLost),
        .journalUnwritable,
        .keepAwakeRequestFailed,
        .lidGuardFailed,
        .watchdogUnhealthy(.notRegistered),
        .watchdogUnhealthy(.needsApproval),
        .watchdogUnhealthy(.notResponding),
        .watchdogUnhealthy(.cannotReachPowerManagement),
        .watchdogUnhealthy(.changedSinceTurnedOn),
        .agentsUnreadable,
        .powerUnreadable,
        .thermalUnreadable,
        .safetySettingsUnreadable,
        .safetyLatchUnreadable,
    ])
    func failuresWarnWillSleep(reason: DisarmReason) {
        #expect(MenuBarIndicator(state: .disarmed(reason)).look == .warningWillSleep)
    }

    @Test("a safety rule, latched or not, is plainly disarmed", arguments: [
        DisarmReason.safetyRule(.batteryCap(.seconds(7200))), .safetyRule(.batteryFloor(percent: 14, floor: 15)),
        .safetyRule(.thermal(.critical)), .safetyRule(.hotBag(.seconds(300))), .latched(.thermal(.serious)),
    ])
    func safetyRulesArePlainlyDisarmed(reason: DisarmReason) {
        #expect(MenuBarIndicator(state: .disarmed(reason)).look == .disarmed)
    }

    @Test("a flag that couldn't be cleared warns that the lid may not sleep")
    func failedClearMayNotSleep() {
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true).look == .warningMayNotSleep)
    }

    @Test("an unreadable watched-agent setting warns, where it used to be plainly disarmed")
    func watchedAgentsUnreadableWarns() {
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true).look == .warningWillSleep)
    }

    @Test("a guard failure warns, even once armed again after the wake, and then the lid may not sleep")
    func guardFailureWarns() {
        let failure = GuardFailure(sleptAt: slept, reason: claudeCode, lidState: .closed)

        #expect(MenuBarIndicator(state: .armed(claudeCode), guardFailure: failure).look == .warningMayNotSleep)
        #expect(MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: failure).look == .warningWillSleep)
    }

    @Test("a guard failure under a manual override warns")
    func guardFailureUnderOverrideWarns() {
        let override = ArmingReason.manualOverride(until: nil)
        let failure = GuardFailure(sleptAt: slept, reason: override, lidState: .closed)

        #expect(MenuBarIndicator(state: .armed(override), guardFailure: failure).look == .warningMayNotSleep)
    }

    @Test("a display that stayed on warns while still armed, and after disarming", arguments: [
        (Decision.armed(.agent(name: "Claude Code", pid: 48962)), MenuBarIndicator.Look.warningMayNotSleep),
        (.disarmed(.noBusyAgent), .warningWillSleep),
    ])
    func displayStayedOnWarns(state: Decision, look: MenuBarIndicator.Look) {
        #expect(MenuBarIndicator(state: state, displayStayedOn: true).look == look)
    }

    @Test("each look's sentence says what closing the lid will do, naming the reason")
    func sentences() {
        let end = Date(timeIntervalSince1970: 1_800_003_600)

        #expect(
            MenuBarIndicator(state: .armed(claudeCode)).sentence
                == "who-needs-sleep: armed, Claude Code is busy. Closing the lid won't sleep the Mac.")
        #expect(
            MenuBarIndicator(state: .armed(.manualOverride(until: end))).sentence
                == "who-needs-sleep: armed, manual override until \(end.clockTime). Closing the lid won't sleep the Mac.")
        #expect(
            MenuBarIndicator(state: .armed(.manualOverride(until: nil))).sentence
                == "who-needs-sleep: armed, manual override until you turn it off. Closing the lid won't sleep the Mac.")
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent)).sentence
                == "who-needs-sleep: disarmed, no watched agent is busy. Closing the lid sleeps the Mac.")
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), starting: true).sentence
                == "who-needs-sleep: starting up. Whether closing the lid sleeps the Mac isn't confirmed yet.")
        #expect(
            MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding))).sentence
                == "who-needs-sleep: warning, the watchdog isn't responding. Closing the lid sleeps the Mac.")
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true).sentence
                == "who-needs-sleep: warning, the lid-sleep flag may still be set. Closing the lid may not sleep the Mac.")
    }

    @Test("with more than one warning, the sentence names the first and counts the rest")
    func moreWarnings() {
        let failure = GuardFailure(sleptAt: slept, reason: claudeCode, lidState: .closed)

        #expect(
            MenuBarIndicator(
                state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true, guardFailure: failure,
                displayStayedOn: true, watchedAgentsUnreadable: true
            ).sentence
                == "who-needs-sleep: warning, the lid-sleep flag may still be set (+4 more). Closing the lid may not sleep the Mac.")
        #expect(
            MenuBarIndicator(state: .armed(claudeCode), guardFailure: failure, displayStayedOn: true).sentence
                == "who-needs-sleep: warning, guard failure: the Mac slept at \(slept.clockTime) while armed with the lid "
                + "closed (+1 more). Closing the lid may not sleep the Mac.")
    }

    @Test("the menu's first line is the sentence without the app-name prefix")
    func menuLine() {
        #expect(
            MenuBarIndicator(state: .armed(claudeCode)).menuLine
                == "Armed, Claude Code is busy. Closing the lid won't sleep the Mac.")
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true).menuLine
                == "Warning, the watched-agent setting can't be read, so no agent is watched. Closing the lid sleeps the Mac.")
    }

    @Test("the warnings come in a fixed order, each step pinned", arguments: [
        // A failure disarm reason before a guard failure.
        (DisarmReason.watchdogUnhealthy(.notResponding), false, true, false, false, "the watchdog isn't responding"),
        // A guard failure before a display that stayed on.
        (.noBusyAgent, false, true, true, false, "guard failure"),
        // A display that stayed on before the watched-agent setting.
        (.noBusyAgent, false, false, true, true, "the display couldn't be turned off"),
        // A failed clear before a guard failure.
        (.noBusyAgent, true, true, false, false, "the lid-sleep flag may still be set"),
    ])
    func warningOrder(
        reason: DisarmReason, disarmFailed: Bool, guardFailed: Bool, displayStayedOn: Bool, unreadable: Bool,
        first: String
    ) {
        let failure = GuardFailure(sleptAt: slept, reason: claudeCode, lidState: .closed)

        let sentence = MenuBarIndicator(
            state: .disarmed(reason), disarmFailed: disarmFailed, guardFailure: guardFailed ? failure : nil,
            displayStayedOn: displayStayedOn, watchedAgentsUnreadable: unreadable
        ).sentence

        #expect(sentence.hasPrefix("who-needs-sleep: warning, \(first)"), "\(sentence)")
        #expect(sentence.contains("(+1 more)"), "\(sentence)")
    }

    @Test("the warning that keeps the flag from being confirmed cleared comes first, ahead of a failure disarm reason")
    func kindSetterFirst() {
        #expect(
            MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true).sentence
                == "who-needs-sleep: warning, the lid-sleep flag may still be set (+1 more). Closing the lid may not sleep the Mac.")
        #expect(
            MenuBarIndicator(
                state: .disarmed(.guardCannotConfirm(.connectionLost)), disarmFailed: true,
                watchedAgentsUnreadable: true
            ).sentence
                == "who-needs-sleep: warning, the lid-sleep flag may still be set (+2 more). "
                + "Closing the lid may not sleep the Mac.")
    }

    @Test("under a warning, the menu's state line keeps the plain state")
    func stateLine() {
        let end = Date(timeIntervalSince1970: 1_800_003_600)
        let failure = GuardFailure(sleptAt: slept, reason: claudeCode, lidState: .closed)

        #expect(MenuBarIndicator(state: .armed(claudeCode), displayStayedOn: true).stateLine == "Armed, Claude Code is busy.")
        #expect(
            MenuBarIndicator(state: .armed(.manualOverride(until: end)), displayStayedOn: true).stateLine
                == "Armed, manual override until \(end.clockTime).")
        #expect(
            MenuBarIndicator(state: .disarmed(.overrideExpired(at: end)), guardFailure: failure).stateLine
                == "Disarmed, manual override ended at \(end.clockTime).")
        #expect(
            MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true, starting: true).stateLine
                == "Still starting up.")
    }

    @Test("with no warning, the first line already says the state, so there's no state line", arguments: [
        Decision.armed(.agent(name: "Claude Code", pid: 48962)), .armed(.manualOverride(until: nil)),
        .disarmed(.noBusyAgent),
    ])
    func noStateLineWithoutWarning(state: Decision) {
        #expect(MenuBarIndicator(state: state).stateLine == nil)
        #expect(MenuBarIndicator(state: state, starting: true).stateLine == nil)
    }
}
