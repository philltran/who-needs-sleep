import Foundation
import Testing
import WhoNeedsSleepCore

/// The lid guard's first open after a launch that couldn't reach macOS power
/// management (#70). Heartbeats were held until then, so the watchdog's
/// health is stale: the app runs a round at once, and applies nothing until
/// that round has its health, so a "watchdog isn't responding" it never
/// asked about doesn't show, warn or offer a fix. Fakes stand in for the
/// connections; nothing here touches the kernel flag.
@MainActor
@Suite("The watchdog after the lid guard first opens")
struct WatchdogAfterLidGuardOpensTests {
    let calls = CallLog()
    let journal: FakeJournal
    let start = Recorded.start
    let uptime: Uptime = 8_000
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let notResponding = Decision.disarmed(.watchdogUnhealthy(.notResponding))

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

    /// The app's pieces after a launch pass whose opens all failed, with
    /// heartbeats held: the next open, at the reading at `start + 2`,
    /// succeeds.
    func launchedWithoutLidGuard() -> (ReconnectingLidGuard, AgentArming, WatchdogMonitor) {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([nil, nil, FakeLidGuard(calls)]).open)
        var monitor = WatchdogMonitor(journalFound: false, awaitingLidGuard: true)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: uptime)
        let held = monitor.health(at: uptime)!
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: lidGuard, keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: held, bootTime: FakeBootTime(booted: start - 3600), sensors: FakeSafetySensors(),
            latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: true, awaitingLidGuard: true)
        arming.launch(with: working, watchdog: held, at: start)
        monitor.launched()
        return (lidGuard, arming, monitor)
    }

    @Test("the first open ends the hold once, so the app runs a round at once")
    func firstOpenEndsHoldOnce() {
        let (lidGuard, arming, monitor) = launchedWithoutLidGuard()
        var watched = monitor
        let beforeOpening = watched.checkLidGuard(lidGuard)

        arming.update(with: working, at: start + 2)
        let first = watched.checkLidGuard(lidGuard)
        let second = watched.checkLidGuard(lidGuard)
        let heartbeat = watched.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: uptime + 3)

        #expect(!beforeOpening)
        #expect(lidGuard.hasOpened)
        #expect(first)
        #expect(!second)
        #expect(heartbeat == false)
    }

    @Test("until that round has its health, the stale one never shows: no warning, no fix, nothing applied")
    func staleHealthNeverShows() {
        let (lidGuard, arming, monitor) = launchedWithoutLidGuard()
        var watched = monitor
        arming.update(with: working, at: start + 2)
        if watched.checkLidGuard(lidGuard) { arming.awaitWatchdog() }

        let decisions = [
            arming.update(with: working, at: start + 4),
            arming.reapplyEvent(at: start + 5),
            arming.startOverride(for: nil, at: start + 5),
            arming.watchdogHealthChanged(.unhealthy(.notResponding), at: start + 6),
            arming.update(with: working, at: start + 6),
        ]

        for decision in decisions {
            #expect(decision != notResponding)
            #expect(decision.watchdogFix == nil)
            #expect(!MenuBarIndicator(state: decision).sentence.contains("isn't responding"))
            if case .armed = decision { Issue.record("armed before the watchdog was heard: \(decision)") }
        }
        #expect(!calls.entries.contains("arm"))
    }

    @Test("once the round's reply is in, a busy agent arms")
    func armsOnceHeard() {
        let (lidGuard, arming, monitor) = launchedWithoutLidGuard()
        var watched = monitor
        arming.update(with: working, at: start + 2)
        if watched.checkLidGuard(lidGuard) { arming.awaitWatchdog() }
        arming.update(with: working, at: start + 4)

        _ = watched.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: uptime + 4)
        watched.replied(canDisarm: true, at: uptime + 4.1)
        let health = watched.health(at: uptime + 4.1)

        #expect(health == .healthy)
        #expect(arming.watchdogHeard(health!, at: start + 4.1) == claudeCode)
    }

    @Test("once heard, the wait is over: later choices and readings apply again")
    func waitEnds() {
        let (lidGuard, arming, monitor) = launchedWithoutLidGuard()
        var watched = monitor
        arming.update(with: working, at: start + 2)
        if watched.checkLidGuard(lidGuard) { arming.awaitWatchdog() }
        arming.watchdogHeard(.healthy, at: start + 4)

        #expect(arming.update(with: nil, at: start + 5) == .disarmed(.agentsUnreadable))
        #expect(arming.update(with: working, at: start + 6) == claudeCode)
        #expect(arming.disarmManually(at: start + 6) == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
        #expect(arming.startOverride(for: nil, at: start + 8) == .armed(.manualOverride(until: nil)))
        #expect(arming.watchdogHealthChanged(.unhealthy(.notResponding), at: start + 10) == notResponding)
    }

    @Test("heard before the launch pass, the health and a chosen override are only recorded, and the launch pass applies")
    func heardBeforeLaunch() {
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: start - 3600),
            sensors: FakeSafetySensors(), latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: true)
        arming.awaitWatchdog()
        arming.startOverride(for: nil, at: start)

        let heard = arming.watchdogHeard(.healthy, at: start)

        #expect(heard == .disarmed(.noBusyAgent))
        #expect(calls.entries.isEmpty)
        #expect(arming.launch(with: working, watchdog: .healthy, at: start + 1) == claudeCode)
    }

    @Test("a round with no reply shows the watchdog's problem then, with its fix")
    func realProblemShowsOnceHeard() {
        let (lidGuard, arming, monitor) = launchedWithoutLidGuard()
        var watched = monitor
        arming.update(with: working, at: start + 2)
        if watched.checkLidGuard(lidGuard) { arming.awaitWatchdog() }

        let decision = arming.watchdogHeard(.unhealthy(.notResponding), at: start + 7)

        #expect(decision == notResponding)
        #expect(decision.watchdogFix == .turnOnAgain)
    }
}

/// The hold composed end to end: the app's reconnecting lid guard, its
/// watchdog monitor and the watchdog's own state machine (#70).
@Suite("Heartbeats held through the reconnecting lid guard")
struct HeartbeatHoldCompositionTests {
    let calls = CallLog()
    let now: Uptime = 8_000
    let appPID: Int32 = 48_100

    /// Heartbeat rounds every 10 s from just after the relaunch through the
    /// grace, retrying the open before each as the app's readings do.
    func rounds(_ lidGuard: ReconnectingLidGuard, _ monitor: inout WatchdogMonitor, _ watchdog: inout Watchdog) {
        var round = now + 1
        while round < now + Watchdog.grace {
            lidGuard.reconnectIfNeeded()
            monitor.checkLidGuard(lidGuard)
            if let armed = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: true, at: round) {
                _ = watchdog.handle(.heartbeat(armed: armed, pid: appPID), at: round)
            }
            monitor.launched()
            round += Watchdog.heartbeatInterval
        }
    }

    @Test("an app whose opens keep failing sends no heartbeat, so a watchdog that started with a journal disarms at the start-up grace")
    func failingOpensLetGraceDisarm() {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([]).open)
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        var watchdog = Watchdog(journalFound: true, at: now)

        rounds(lidGuard, &monitor, &watchdog)

        #expect(!lidGuard.hasOpened)
        #expect(watchdog.handle(.tick, at: now + Watchdog.grace) == [.disarm(.startUpGrace)])
    }

    @Test("once an open succeeds, heartbeats run, and the watchdog watches instead of disarming")
    func openingStartsHeartbeats() {
        let lidGuard = ReconnectingLidGuard(open: GuardOpener([nil, FakeLidGuard(calls)]).open)
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        var watchdog = Watchdog(journalFound: true, at: now)

        rounds(lidGuard, &monitor, &watchdog)

        #expect(lidGuard.hasOpened)
        #expect(watchdog.handle(.tick, at: now + Watchdog.grace) == [])
    }
}
