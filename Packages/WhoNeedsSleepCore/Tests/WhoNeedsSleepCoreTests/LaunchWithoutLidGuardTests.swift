import Foundation
import Testing
import WhoNeedsSleepCore

/// The launch pass when the lid guard's first open of `IOPMrootDomain` fails
/// (#70): the app carries on starting, stays disarmed while no open has
/// succeeded, and retries the open at every reading. The fake guard factory
/// scripts the opens; nothing here touches the kernel flag.
@MainActor
@Suite("Launch without a lid guard")
struct LaunchWithoutLidGuardTests {
    let calls = CallLog()
    let journal: FakeJournal
    let sessionLog = FakeSessionLog()
    let openSession = FakeOpenSessionJournal()
    let start = Recorded.start
    let booted = Recorded.start - 3600
    let cannotReach = Decision.disarmed(.guardCannotConfirm(.connectionLost))
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    init() {
        journal = FakeJournal(calls)
    }

    /// Arming as the app makes it, awaiting the launch pass and the lid
    /// guard's first open, on a reconnecting guard whose opens `opener`
    /// scripts.
    func agentArming(_ opener: GuardOpener) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: ReconnectingLidGuard(open: opener.open), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: booted),
            sensors: FakeSafetySensors(), latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog,
            openSessionJournal: openSession, awaitingLaunch: true, awaitingLidGuard: true)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    @Test("the launch pass runs on a guard that couldn't open: it handles the session journal and disarms, the flag possibly set")
    func launchPassRuns() {
        // A session an earlier boot left behind.
        openSession.preload(
            OpenSession(
                start: booted - 600, leftDeskMode: true, savedAt: booted - 60,
                armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 90, peakThermal: .nominal))
        let opener = GuardOpener([nil, nil])
        let arming = agentArming(opener)

        let decision = arming.launch(with: working, watchdog: .healthy, at: start)

        #expect(sessionLog.sessions.map(\.start) == [booted - 600])
        #expect(openSession.session == nil)
        #expect(decision == cannotReach)
        #expect(arming.controller.disarmFailed)
        #expect(opener.opens == 2)
        #expect(calls.entries.isEmpty)
    }

    @Test("every reading retries the open, and nothing arms while none succeeds")
    func eachReadingRetries() {
        let opener = GuardOpener([])
        let arming = agentArming(opener)
        arming.launch(with: working, watchdog: .healthy, at: start)

        for reading in 1...3 {
            #expect(arming.update(with: working, at: start + Double(2 * reading)) == cannotReach)
            #expect(opener.opens == 2 + reading)
            #expect(arming.controller.disarmFailed)
            #expect(!arming.awaitingWatchdog)
        }
        #expect(!calls.entries.contains("arm"))
        #expect(!calls.entries.contains("acquire"))
    }

    @Test("once an open succeeds, that reading clears the flag and waits for the watchdog, and its reply arms a busy agent")
    func armsAfterAnOpenSucceeds() {
        let opener = GuardOpener([nil, nil, nil, FakeLidGuard(calls)])
        let arming = agentArming(opener)
        arming.launch(with: working, watchdog: .healthy, at: start)
        arming.update(with: working, at: start + 2)
        #expect(arming.controller.disarmFailed)

        arming.update(with: working, at: start + 4)
        #expect(calls.entries == ["disarm", "clear journal"])
        #expect(!arming.controller.disarmFailed)
        #expect(arming.controller.health == .ok)
        #expect(arming.awaitingWatchdog)

        #expect(arming.watchdogHeard(.healthy, at: start + 4.1) == claudeCode)
        #expect(calls.entries.suffix(3) == ["write journal", "acquire", "arm"])
    }
}

/// How a failed first open shows in the menu and `wns status` (#70): as the
/// guard's lost connection, with the usual warning that the flag may still be
/// set, never as cleared.
@Suite("A failed first open in the menu and wns status")
struct FailedFirstOpenStatusTests {
    let state = Decision.disarmed(.guardCannotConfirm(.connectionLost))

    @Test("a connection that dropped or never opened reads \"can't reach macOS power management\"")
    func wording() {
        #expect(CannotConfirmReason.connectionLost.description == "can't reach macOS power management")
        #expect(state.description == "disarmed: can't keep the lid guard armed: can't reach macOS power management")
    }

    @Test("the menu names the flag that may still be set first, then the reason, and says the lid may not sleep")
    func menu() {
        let indicator = MenuBarIndicator(state: state, disarmFailed: true)

        #expect(indicator.look == .warningMayNotSleep)
        #expect(
            indicator.sentence
                == "who-needs-sleep: warning, the lid-sleep flag may still be set (+1 more). Closing the lid may not sleep the Mac.")
        #expect(indicator.stateLine == "Disarmed, can't keep the lid guard armed: can't reach macOS power management.")
    }

    @Test("wns status says the flag may still be set and is being retried, never that it's cleared")
    func status() {
        let status = AppStatus(state: state, override: nil, lidClosed: false, disarmFailed: true)

        #expect(!status.flagCleared)
        #expect(status.indicator == .warningMayNotSleep)
        #expect(status.reason == "can't keep the lid guard armed: can't reach macOS power management")
        #expect(status.humanReadable.contains("\nLid-sleep flag: may still be set (retrying)\n"))
        #expect(
            WNSCommandLine.run(["disarm"], endpoint: FakeApp(replying: .status(status)))
                == WNSOutcome(exitCode: 1, errors: "wns: couldn't clear the lid-sleep flag; retrying\n"))
    }
}
