import Foundation
import Testing
import WhoNeedsSleepCore

/// The reading whose disarm reopens the lid guard's lost connection (#72).
/// Policy decided on the lost connection before the disarm reopened it, so
/// Policy runs once more on the same reading: no stale "can't reach macOS
/// power management", no warning notification as it's fixed, and a busy
/// agent arms on that reading. The fake guard factory scripts the opens;
/// nothing here touches the kernel flag.
@MainActor
@Suite("The reading that restores the lid guard's connection")
struct RecoveryReadingTests {
    let calls = CallLog()
    let journal: FakeJournal
    let sessionLog = FakeSessionLog()
    let openSession = FakeOpenSessionJournal()
    let sensors = FakeSafetySensors()
    let start = Recorded.start
    let cannotReach = Decision.disarmed(.guardCannotConfirm(.connectionLost))
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    init() {
        journal = FakeJournal(calls)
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

    /// Arming with a healthy watchdog, on a reconnecting guard whose first
    /// connection (`dying`) is the first open. It arms for Claude Code at
    /// `start`; the connection is then lost on a re-apply at `start + 1`,
    /// with the next two opens failing, so it disarms on the lost
    /// connection with the flag possibly set. `later` scripts the opens
    /// after that. `override` starts a manual override, until turned off,
    /// at `start + 0.5`.
    func lostMidRun(
        then later: [FakeLidGuard?], override: Bool = false
    ) -> (AgentArming, GuardOpener, WarningEpisode) {
        let dying = FakeLidGuard(calls)
        let opener = GuardOpener([dying, nil, nil] + later)
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: ReconnectingLidGuard(open: opener.open), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: start - 3600), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog, openSessionJournal: openSession)
        var episode = WarningEpisode()
        #expect(arming.update(with: working, at: start) == claudeCode)
        #expect(episode.update(to: indicator(arming)) == nil)
        if override {
            // Behind the busy agent, so it's journaled but not the reason.
            arming.startOverride(for: nil, at: start + 0.5)
            #expect(journal.entry?.override != nil)
        }

        dying.dropsConnection = true
        #expect(arming.reapplyEvent(at: start + 1) == cannotReach)
        #expect(arming.controller.disarmFailed)
        #expect(episode.update(to: indicator(arming)) != nil)
        #expect(opener.opens == 3)
        return (arming, opener, episode)
    }

    func indicator(_ arming: AgentArming) -> MenuBarIndicator {
        MenuBarIndicator(state: arming.controller.state, disarmFailed: arming.controller.disarmFailed)
    }

    func status(_ arming: AgentArming) -> AppStatus {
        AppStatus(
            state: arming.controller.state, override: nil, lidClosed: sensors.lid,
            disarmFailed: arming.controller.disarmFailed)
    }

    @Test("a busy agent arms on the reading that reopens the connection, with no stale reason and no notification")
    func armsOnRecoveryReading() {
        var (arming, opener, episode) = lostMidRun(then: [FakeLidGuard(calls)])
        let before = calls.entries.count

        let decision = arming.update(with: working, at: start + 2)

        #expect(opener.opens == 4)
        #expect(decision == claudeCode)
        #expect(arming.controller.health == .ok)
        #expect(!arming.controller.disarmFailed)
        #expect(
            Array(calls.entries.dropFirst(before)) == ["disarm", "clear journal", "write journal", "acquire", "arm"])
        #expect(episode.update(to: indicator(arming)) == nil)
        #expect(!status(arming).reason.contains(CannotConfirmReason.connectionLost.description))
        #expect(!arming.awaitingWatchdog)
    }

    @Test("Policy runs again on the same reading: the sensors are read, and the clocks folded, once")
    func sameReading() {
        let (arming, _, _) = lostMidRun(then: [FakeLidGuard(calls)])
        let reads = sensors.lidReads

        #expect(arming.update(with: working, at: start + 2) == claudeCode)
        #expect(sensors.lidReads == reads + 1)
    }

    @Test("Policy's second run journals the manual override that hasn't ended, as any arming does")
    func rerunJournalsOverride() {
        let (arming, _, _) = lostMidRun(then: [FakeLidGuard(calls)], override: true)

        #expect(arming.update(with: working, at: start + 2) == claudeCode)
        #expect(journal.entry?.override != nil)
        #expect(journal.entry?.override == arming.activeOverride(at: start + 2))
    }

    @Test("with no busy agent, the recovery reading disarms for that, and the warning ends without a notification")
    func noBusyAgentOnRecoveryReading() {
        var (arming, _, episode) = lostMidRun(then: [FakeLidGuard(calls)])

        let decision = arming.update(with: idle, at: start + 2)

        #expect(decision == .disarmed(.noBusyAgent))
        #expect(!arming.controller.disarmFailed)
        #expect(episode.update(to: indicator(arming)) == nil)
        #expect(status(arming).reason == "no watched agent is busy")
        #expect(status(arming).flagCleared)
    }

    @Test("a disarm that doesn't reopen the connection decides as before: one open, the lost connection's reason")
    func noRestoreBehavesAsBefore() {
        var (arming, opener, episode) = lostMidRun(then: [nil])
        let before = calls.entries.count

        let decision = arming.update(with: working, at: start + 2)

        #expect(opener.opens == 4)
        #expect(decision == cannotReach)
        #expect(arming.controller.disarmFailed)
        #expect(Array(calls.entries.dropFirst(before)) == ["disarm"])
        #expect(episode.update(to: indicator(arming)) == nil)
    }

    @Test("an arm that fails on the reopened connection ends the reading disarmed for that, the flag cleared")
    func failedArmFailsClosed() {
        var (arming, _, episode) = lostMidRun(then: [FakeLidGuard(calls, failsArm: true)])
        let before = calls.entries.count

        let decision = arming.update(with: working, at: start + 2)

        #expect(decision == .disarmed(.lidGuardFailed))
        #expect(!arming.controller.disarmFailed)
        #expect(journal.entry == nil)
        #expect(
            Array(calls.entries.dropFirst(before)) == [
                "disarm", "clear journal", "write journal", "acquire", "arm", "disarm", "release", "clear journal",
            ])
        #expect(episode.update(to: indicator(arming)) != nil)
    }

    @Test("Policy runs again once per reading: a connection that's lost again as it arms ends disarmed, without another try")
    func rerunIsBounded() {
        let flapping = (1...6).map { _ in
            let lidGuard = FakeLidGuard(calls)
            lidGuard.dropsConnectionOnArm = true
            return lidGuard
        }
        let (arming, opener, _) = lostMidRun(then: flapping)
        let before = calls.entries.count

        let decision = arming.update(with: working, at: start + 2)

        // The reopening disarm, the arm on that connection and on a fresh
        // one, and the clear on a third.
        #expect(decision == .disarmed(.lidGuardFailed))
        #expect(calls.entries.dropFirst(before).filter { $0 == "arm" }.count == 2)
        #expect(opener.opens == 6)
        #expect(!arming.controller.disarmFailed)
    }

    @Test("with the lid closed, the session sees one outcome on the recovery reading: armed again, nothing recorded")
    func sessionSeesOneOutcome() throws {
        sensors.lid = true
        let (arming, _, _) = lostMidRun(then: [FakeLidGuard(calls)])
        let lost = try #require(openSession.session)
        #expect(lost.disarm?.stretch.reason == DisarmReason.guardCannotConfirm(.connectionLost).description)
        let writes = openSession.writes

        arming.update(with: working, at: start + 2)

        let recovered = try #require(openSession.session)
        #expect(openSession.writes == writes + 1)
        #expect(recovered.start == lost.start)
        #expect(recovered.disarm == nil)
        #expect(sessionLog.sessions.isEmpty)
    }
}

/// The lid guard's first open after a launch whose opens all failed (#70,
/// #72). Heartbeats were held, so the watchdog's health is stale too: the
/// disarm that first opens the guard starts the watchdog wait instead of
/// running Policy again, the app shows it as starting up, and the round's
/// reply decides. Fakes stand in for the connections; nothing here touches
/// the kernel flag.
@MainActor
@Suite("The first open after a launch without a lid guard")
struct FirstOpenRecoveryTests {
    let calls = CallLog()
    let journal: FakeJournal
    let start = Recorded.start
    let cannotReach = Decision.disarmed(.guardCannotConfirm(.connectionLost))
    let notResponding = Decision.disarmed(.watchdogUnhealthy(.notResponding))
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    init() {
        journal = FakeJournal(calls)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    /// The app's pieces after a launch pass with heartbeats held, its
    /// opens all failed and the watchdog's stale health from the launch
    /// round. `later` scripts the opens from the reading at `start + 2` on.
    func launchedWithoutLidGuard(
        then later: [FakeLidGuard?]
    ) -> (ReconnectingLidGuard, AgentArming, WarningEpisode) {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([nil, nil] + later).open)
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: start - 3600),
            sensors: FakeSafetySensors(), latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: true,
            awaitingLidGuard: !lidGuard.hasOpened)
        var episode = WarningEpisode()
        #expect(arming.launch(with: working, watchdog: .unhealthy(.notResponding), at: start) == cannotReach)
        #expect(arming.controller.disarmFailed)
        #expect(!arming.awaitingWatchdog)
        #expect(episode.update(to: indicator(arming)) != nil)
        return (lidGuard, arming, episode)
    }

    /// As the app shows it: starting up while the watchdog wait lasts.
    func indicator(_ arming: AgentArming) -> MenuBarIndicator {
        MenuBarIndicator(
            state: arming.controller.state, disarmFailed: arming.controller.disarmFailed,
            starting: arming.awaitingWatchdog)
    }

    func status(_ arming: AgentArming) -> AppStatus {
        AppStatus(
            state: arming.controller.state, override: nil, lidClosed: false,
            disarmFailed: arming.controller.disarmFailed, starting: arming.awaitingWatchdog)
    }

    @Test("the reading that first opens the guard waits for the watchdog: starting up, no stale reason, no notification")
    func firstOpenWaitsForWatchdog() {
        var (_, arming, episode) = launchedWithoutLidGuard(then: [FakeLidGuard(calls)])

        let decisions = [arming.update(with: working, at: start + 2), arming.update(with: working, at: start + 4)]

        #expect(arming.awaitingWatchdog)
        #expect(!arming.controller.disarmFailed)
        #expect(calls.entries == ["disarm", "clear journal"])
        for decision in decisions {
            #expect(decision != notResponding)
            #expect(decision.watchdogFix == nil)
        }
        #expect(indicator(arming).look == .starting)
        #expect(!indicator(arming).sentence.contains(CannotConfirmReason.connectionLost.description))
        #expect(episode.update(to: indicator(arming)) == nil)
    }

    @Test("in that wait, wns says still starting up, never \"can't reach macOS power management\"")
    func noStaleReasonInWait() {
        let (_, arming, _) = launchedWithoutLidGuard(then: [FakeLidGuard(calls)])

        arming.update(with: working, at: start + 2)

        #expect(status(arming).reason == "still starting up")
        #expect(status(arming).indicator == .starting)
        #expect(!status(arming).humanReadable.contains(CannotConfirmReason.connectionLost.description))
        #expect(!status(arming).humanReadable.contains("isn't responding"))
    }

    @Test("the round's reply ends the wait, and a busy agent arms with no notification")
    func replyEndsWait() {
        var (_, arming, episode) = launchedWithoutLidGuard(then: [FakeLidGuard(calls)])
        arming.update(with: working, at: start + 2)
        _ = episode.update(to: indicator(arming))

        #expect(arming.watchdogHeard(.healthy, at: start + 2.1) == claudeCode)
        #expect(!arming.awaitingWatchdog)
        #expect(calls.entries.suffix(3) == ["write journal", "acquire", "arm"])
        #expect(episode.update(to: indicator(arming)) == nil)
        #expect(status(arming).reason == claudeCode.description)
    }

    @Test("a round with no reply by the reply wait ends the wait disarmed, showing the watchdog's problem")
    func noReplyEndsWaitFailClosed() {
        var (_, arming, episode) = launchedWithoutLidGuard(then: [FakeLidGuard(calls)])
        arming.update(with: working, at: start + 2)
        _ = episode.update(to: indicator(arming))

        let expired = start + 2 + WatchdogMonitor.replyWait
        #expect(arming.watchdogHeard(.unhealthy(.notResponding), at: expired) == notResponding)
        #expect(!arming.awaitingWatchdog)
        #expect(!calls.entries.contains("arm"))
        #expect(status(arming).reason == "the watchdog isn't responding")
        #expect(indicator(arming).look != .starting)
        #expect(episode.update(to: indicator(arming)) != nil)
    }

    @Test("a first open by the launch pass's own disarm waits for the watchdog too")
    func launchPassOpenWaits() {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([nil, FakeLidGuard(calls)]).open)
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: start - 3600),
            sensors: FakeSafetySensors(), latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: true,
            awaitingLidGuard: !lidGuard.hasOpened)

        arming.launch(with: working, watchdog: .unhealthy(.notResponding), at: start)

        #expect(arming.awaitingWatchdog)
        #expect(!arming.controller.disarmFailed)
        #expect(status(arming).reason == "still starting up")
        #expect(arming.watchdogHeard(.healthy, at: start + 0.1) == claudeCode)
    }

    @Test("once the hold is over, a connection lost later and reopened arms on that reading, without waiting")
    func laterLossDoesNotWait() {
        let first = FakeLidGuard(calls)
        let (lidGuard, arming, _) = launchedWithoutLidGuard(then: [first, nil, nil, FakeLidGuard(calls)])
        var monitor = WatchdogMonitor(journalFound: false, awaitingLidGuard: true)
        arming.update(with: working, at: start + 2)
        // As the app does at the first open.
        if monitor.checkLidGuard(lidGuard) { arming.awaitWatchdog() }
        #expect(arming.watchdogHeard(.healthy, at: start + 2.1) == claudeCode)

        first.dropsConnection = true
        #expect(arming.reapplyEvent(at: start + 3) == cannotReach)
        let decision = arming.update(with: working, at: start + 4)

        #expect(decision == claudeCode)
        #expect(!arming.awaitingWatchdog)
    }
}
