import Foundation
import Testing
import WhoNeedsSleepCore

/// The launch wait: between the app starting and its launch pass, which
/// waits for the watchdog's first reply, nothing applies a decision, and no
/// state reaches the session recorder (readings still fold in). The user's
/// choices, health changes and event-source failures are only recorded, and
/// the launch pass applies them.
@MainActor
@Suite("Launch wait")
struct LaunchWaitTests {
    let calls = CallLog()
    let journal: FakeJournal
    let sensors = FakeSafetySensors()
    let latchJournal = FakeSafetyLatchJournal()
    let sessionLog = FakeSessionLog()
    let openSession = FakeOpenSessionJournal()
    let start = Recorded.start
    let booted = Recorded.start - 3600
    /// The controller's state before any decision.
    let initial = Decision.disarmed(.noBusyAgent)
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    init() {
        journal = FakeJournal(calls)
    }

    /// As the app builds it: the watchdog not yet heard from, and a launch
    /// pass to come.
    func agentArming() -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: booted), sensors: sensors,
            latchJournal: latchJournal, sessionLog: sessionLog, openSessionJournal: openSession, awaitingLaunch: true)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell], assertions: [])
    }

    @Test("a re-apply event and an event-source failure before the launch pass leave the state as it started")
    func reapplyAndSourceFailureApplyNothing() {
        let arming = agentArming()

        #expect(arming.reapplyEvent(at: start) == initial)
        #expect(arming.eventSourceFailed("display wake", at: start + 1) == initial)
        #expect(arming.controller.state == initial)
        #expect(calls.entries == [])
        // The menu still shows starting up, with no watchdog fix to offer.
        #expect(MenuBarIndicator(state: arming.controller.state, starting: true).look == .starting)
        #expect(arming.controller.state.watchdogFix == nil)
    }

    @Test("an event-source failure before the launch pass is still in effect after it")
    func sourceFailureLastsThroughLaunch() {
        let arming = agentArming()
        arming.eventSourceFailed("display wake", at: start)

        #expect(
            arming.launch(with: working, watchdog: .healthy, at: start + 3)
                == .disarmed(.guardCannotConfirm(.eventSourceUnregistered("display wake"))))
        #expect(!calls.entries.contains("arm"))
    }

    /// The change is recorded, but the launch pass's own reading, taken
    /// after it, supersedes it.
    @Test("a watchdog health change before the launch pass applies nothing, and the launch pass's newer reading supersedes it")
    func healthChangeAppliesNothing() {
        let arming = agentArming()

        #expect(arming.watchdogHealthChanged(.healthy, at: start) == initial)
        #expect(arming.watchdogHealthChanged(.unhealthy(.notRegistered), at: start + 1) == initial)
        #expect(calls.entries == [])
        #expect(arming.launch(with: working, watchdog: .healthy, at: start + 3) == claudeCode)
    }

    /// What an earlier run in this boot leaves when it crashes armed for an
    /// override that hasn't ended.
    var journaledOverride: JournalEntry {
        let override = ManualOverride(until: start + 3000, chosenAt: start - 600)
        return JournalEntry(
            armedAt: start - 600, reason: .manualOverride(until: start + 3000), expectedEnd: start + 3000,
            override: override)
    }

    /// The override is recorded and arms once the launch pass runs, so the
    /// reason mustn't read as a refusal for having no busy agent (#66).
    @Test("wns arm, status and disarm in the launch wait give still starting up as the reason, and the launch pass's own reason after it")
    func cliReasonInWait() {
        let arming = agentArming()
        let app = ArmingCLIApp(arming: arming, now: start, starting: true)

        guard case .status(let armReply) = CLIRequestHandler.respond(to: .arm(seconds: nil), app: app) else {
            Issue.record("no status")
            return
        }
        #expect(!armReply.armed)
        #expect(armReply.reason == "still starting up")
        #expect(armReply.override == .init(until: nil))
        #expect(
            WNSCommandLine.run(["arm"], endpoint: FakeApp(replying: .status(armReply))).errors.hasPrefix(
                "wns: not armed yet: still starting up; the override stays set and arms when that clears\n"))

        guard case .status(let statusReply) = CLIRequestHandler.respond(to: .status, app: app) else {
            Issue.record("no status")
            return
        }
        #expect(statusReply.reason == "still starting up")

        guard case .status(let disarmReply) = CLIRequestHandler.respond(to: .disarm, app: app) else {
            Issue.record("no status")
            return
        }
        #expect(disarmReply.reason == "still starting up")
        #expect(calls.entries == [])

        arming.launch(with: idle, watchdog: .healthy, at: start + 3)
        app.starting = false
        guard case .status(let launched) = CLIRequestHandler.respond(to: .status, app: app) else {
            Issue.record("no status")
            return
        }
        #expect(launched.reason == "you disarmed")
    }

    @Test("an override chosen before the launch pass applies nothing then, and the launch pass arms for it over a journaled one")
    func overrideWaitsForLaunch() {
        journal.preload(journaledOverride)
        let arming = agentArming()

        #expect(arming.startOverride(for: nil, at: start) == initial)
        #expect(calls.entries == [])
        #expect(arming.activeOverride(at: start + 1) == ManualOverride(until: nil, chosenAt: start))

        #expect(arming.launch(with: idle, watchdog: .healthy, at: start + 3) == .armed(.manualOverride(until: nil)))
        #expect(journal.entry?.override == ManualOverride(until: nil, chosenAt: start))
    }

    @Test("a disarm before the launch pass applies nothing then, and the launch pass honours it over a busy agent and a journaled override")
    func disarmWaitsForLaunch() {
        journal.preload(journaledOverride)
        let arming = agentArming()

        #expect(arming.disarmManually(at: start) == initial)
        #expect(calls.entries == [])

        #expect(arming.launch(with: working, watchdog: .healthy, at: start + 3) == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
        #expect(!calls.entries.contains("arm"))
        #expect(journal.entry == nil)
        #expect(arming.override == nil)
    }

    @Test("a resumed session the lid opening ends before the launch pass, with an override chosen in the wait, is recorded as the app having stopped")
    func overrideInWaitLeavesResumedSessionStopped() {
        // In the bag, with a session an earlier run journaled.
        inTheBag(journaledAt: start + 500)
        let arming = agentArming()

        arming.startOverride(for: nil, at: start + 550)
        sensors.lid = false
        arming.recheckPolicy(at: start + 600)

        #expect(sessionLog.sessions.map(\.end) == [start + 600])
        #expect(sessionLog.sessions.map(\.disarm) == [.appStopped(at: start + 500)])
        #expect(calls.entries == [])
    }

    @Test("a battery-cap rule seen firing with the lid closed before the launch pass still sets the latch")
    func latchSetInWait() {
        inTheBag(journaledAt: start + 7000)
        let arming = agentArming()

        #expect(arming.reapplyEvent(at: start + 7300) == initial)
        #expect(arming.latch == .rule(.batteryCap(.seconds(7200))))
        #expect(latchJournal.latch == SafetyLatch(rule: .batteryCap(.seconds(7200)), setAt: start + 7300))

        #expect(
            arming.launch(with: working, watchdog: .healthy, at: start + 7303)
                == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("a reading before the launch pass applies nothing, even with a busy agent and a healthy watchdog")
    func readingAppliesNothing() {
        let arming = agentArming()
        arming.watchdogHealthChanged(.healthy, at: start)

        #expect(arming.update(with: working, at: start + 1) == initial)
        #expect(calls.entries == [])
        // So a disarm in the wait still holds the busy agent off at launch.
        arming.disarmManually(at: start + 2)
        #expect(arming.launch(with: working, watchdog: .healthy, at: start + 3) == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
    }

    @Test("a reading before the launch pass still sets the latch for a battery-cap rule seen firing with the lid closed")
    func readingStillLatches() {
        inTheBag(journaledAt: start + 7000)
        let arming = agentArming()

        #expect(arming.update(with: working, at: start + 7300) == initial)
        #expect(arming.latch == .rule(.batteryCap(.seconds(7200))))
        #expect(calls.entries == [])
    }

    @Test("after the launch pass, every entry point applies at once, as before")
    func afterLaunchAppliesAtOnce() {
        let arming = agentArming()
        arming.launch(with: idle, watchdog: .healthy, at: start)

        #expect(arming.startOverride(for: nil, at: start + 1) == .armed(.manualOverride(until: nil)))
        #expect(
            arming.watchdogHealthChanged(.unhealthy(.notRegistered), at: start + 2)
                == .disarmed(.watchdogUnhealthy(.notRegistered)))
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 3) == .armed(.manualOverride(until: nil)))
        #expect(arming.disarmManually(at: start + 4) == .disarmed(.userDisarmed))
        #expect(arming.startOverride(for: nil, at: start + 5) == .armed(.manualOverride(until: nil)))
        #expect(
            arming.eventSourceFailed("display wake", at: start + 6)
                == .disarmed(.guardCannotConfirm(.eventSourceUnregistered("display wake"))))
    }

    /// Lid closed on battery, with the session an earlier run journaled at
    /// `savedAt`, from `start`.
    func inTheBag(journaledAt savedAt: Date) {
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        openSession.preload(
            OpenSession(
                start: start, leftDeskMode: true, switchedToBattery: nil, warmSince: nil, savedAt: savedAt,
                armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 90, peakThermal: .nominal))
    }
}
