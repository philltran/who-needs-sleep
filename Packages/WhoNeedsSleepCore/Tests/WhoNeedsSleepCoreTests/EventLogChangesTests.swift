import Foundation
import Testing
import WhoNeedsSleepCore

/// Which of the app's changes are events for the event log (#85).
@Suite("Event log changes")
struct EventLogChangesTests {
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let claude = ArmingReason.agent(name: "Claude Code", pid: 1)
    let codex = ArmingReason.agent(name: "Codex", pid: 2)

    /// The app's published state, as each publish hands it over.
    struct App {
        var state = Decision.disarmed(.noBusyAgent)
        var latch: HeldLatch?
        var watchdog = WatchdogHealth.healthy
        var disarmFailed = false
        var guardFailure: GuardFailure?
        var displayStayedOn = false
        var starting = false
    }

    func observe(_ app: App, _ changes: inout EventLogChanges) -> [LogEvent] {
        changes.observe(
            state: app.state,
            indicator: MenuBarIndicator(
                state: app.state, disarmFailed: app.disarmFailed, guardFailure: app.guardFailure,
                displayStayedOn: app.displayStayedOn, starting: app.starting),
            latch: app.latch, watchdog: app.watchdog)
    }

    /// Changes that have already seen `app`.
    func changes(after app: App) -> EventLogChanges {
        var changes = EventLogChanges(lidClosedAtLaunch: false, latchAtLaunch: nil)
        _ = observe(app, &changes)
        return changes
    }

    @Test("nothing is recorded while starting up, then the watchdog's health and what the launch decided")
    func launch() {
        var changes = EventLogChanges(lidClosedAtLaunch: false, latchAtLaunch: nil)

        #expect(observe(App(watchdog: .unhealthy(.notResponding), starting: true), &changes) == [])
        #expect(
            observe(App(state: .disarmed(.recoveredAfterCrash)), &changes)
                == [.watchdogHealth(.healthy), .disarmed(.recoveredAfterCrash)])
    }

    @Test("arming and disarming are events, with the reason")
    func armsAndDisarms() {
        var changes = changes(after: App())

        #expect(observe(App(state: .armed(claude)), &changes) == [.armed(claude)])
        #expect(observe(App(state: .disarmed(.userDisarmed)), &changes) == [.disarmed(.userDisarmed)])
    }

    @Test("while the app stays armed, a manual override and an agent taking over from each other are events")
    func overrideTakesOver() {
        var changes = changes(after: App(state: .armed(claude)))
        let override = ArmingReason.manualOverride(until: nil)

        #expect(observe(App(state: .armed(override)), &changes) == [.stillArmed(override)])
        #expect(observe(App(state: .armed(override)), &changes) == [])
        #expect(observe(App(state: .armed(codex)), &changes) == [.stillArmed(codex)])
    }

    @Test("a new end for the manual override the app is armed for is an event")
    func overrideEndChanges() {
        let first = ArmingReason.manualOverride(until: at)
        let second = ArmingReason.manualOverride(until: at + 3600)
        var changes = changes(after: App(state: .armed(first)))

        #expect(observe(App(state: .armed(second)), &changes) == [.stillArmed(second)])
    }

    @Test("while the app stays armed, one busy agent taking over from another isn't an event")
    func staysArmedQuietly() {
        var changes = changes(after: App(state: .armed(claude)))

        for reason in [codex, claude, .agent(name: "Claude Code", pid: 9)] {
            #expect(observe(App(state: .armed(reason)), &changes) == [])
        }
        #expect(observe(App(state: .disarmed(.noBusyAgent)), &changes) == [.disarmed(.noBusyAgent)])
    }

    @Test("while the app stays disarmed, a new reason that isn't a rule or a failure isn't an event")
    func staysDisarmedQuietly() {
        var changes = changes(after: App())

        #expect(observe(App(state: .disarmed(.userDisarmed)), &changes) == [])
        #expect(observe(App(state: .disarmed(.overrideExpired(at: at))), &changes) == [])
    }

    @Test("a safety rule is an event once when it fires, disarming the app, and not as its latch holds")
    func ruleFires() {
        var changes = changes(after: App(state: .armed(claude)))
        let rule = SafetyRule.batteryCap(.seconds(7200))
        let latched = App(state: .disarmed(.latched(rule)), latch: .rule(rule))

        #expect(observe(latched, &changes) == [.safetyRuleFired(rule), .disarmed(.latched(rule))])
        #expect(observe(latched, &changes) == [])
        #expect(observe(App(), &changes) == [])
        #expect(observe(latched, &changes) == [.safetyRuleFired(rule)])
    }

    @Test("a rule that fires while disarmed, or behind a failure that is the reason shown, is an event")
    func ruleFiresUnseen() {
        let failure = App(state: .disarmed(.thermalUnreadable))
        var changes = changes(after: failure)
        let rule = SafetyRule.hotBag(.seconds(300))
        var behind = failure
        behind.latch = .rule(rule)

        #expect(observe(behind, &changes) == [.safetyRuleFired(rule)])
    }

    @Test("the battery floor is one event however far the battery falls, and still one once the lid closes")
    func batteryFallsQuietly() {
        var changes = changes(after: App())
        let floor = { SafetyRule.batteryFloor(percent: $0, floor: 15) }

        #expect(observe(App(state: .disarmed(.safetyRule(floor(15)))), &changes) == [.safetyRuleFired(floor(15))])
        #expect(observe(App(state: .disarmed(.safetyRule(floor(14)))), &changes) == [])
        #expect(observe(App(state: .disarmed(.latched(floor(13))), latch: .rule(floor(13))), &changes) == [])
    }

    @Test("a latch still held from an earlier run isn't a rule firing")
    func latchFromEarlierRun() {
        let rule = SafetyRule.batteryCap(.seconds(7200))
        var changes = EventLogChanges(lidClosedAtLaunch: true, latchAtLaunch: .rule(rule))

        #expect(
            observe(App(state: .disarmed(.latched(rule)), latch: .rule(rule)), &changes)
                == [.watchdogHealth(.healthy), .disarmed(.latched(rule))])
    }

    @Test("each warning is an event when it starts and when it ends")
    func warnings() {
        var changes = changes(after: App(state: .armed(claude)))
        let failure = GuardFailure(sleptAt: at, reason: claude, lidState: .closed)

        #expect(
            observe(App(state: .armed(claude), displayStayedOn: true), &changes) == [.warningStarted(.displayStayedOn)])
        #expect(
            observe(App(state: .armed(claude), guardFailure: failure, displayStayedOn: true), &changes)
                == [.warningStarted(.guardFailure(failure))])
        #expect(
            observe(App(state: .armed(claude), guardFailure: failure), &changes) == [.warningEnded(.displayStayedOn)])
        #expect(observe(App(state: .armed(claude)), &changes) == [.warningEnded(.guardFailure(failure))])
    }

    @Test("a guard failure taking another's place starts, and the earlier one doesn't read as ended")
    func guardFailureReplaced() {
        let first = GuardFailure(sleptAt: at, reason: claude, lidState: .closed)
        let second = GuardFailure(sleptAt: at + 600, reason: claude, lidState: .closed)
        var changes = changes(after: App(state: .armed(claude), guardFailure: first))

        #expect(
            observe(App(state: .armed(claude), guardFailure: second), &changes)
                == [.warningStarted(.guardFailure(second))])
        #expect(observe(App(state: .armed(claude)), &changes) == [.warningEnded(.guardFailure(second))])
    }

    @Test("losing the watchdog while armed is its health, the disarm and the warning; getting it back ends both")
    func watchdogLost() {
        var changes = changes(after: App(state: .armed(claude)))
        let reason = DisarmReason.watchdogUnhealthy(.notResponding)

        #expect(
            observe(App(state: .disarmed(reason), watchdog: .unhealthy(.notResponding)), &changes)
                == [
                    .watchdogHealth(.unhealthy(.notResponding)), .disarmed(reason),
                    .warningStarted(.disarmReason(reason)),
                ])
        #expect(
            observe(App(state: .armed(claude)), &changes)
                == [.watchdogHealth(.healthy), .armed(claude), .warningEnded(.disarmReason(reason))])
    }

    @Test("quitting while armed is a disarm, and ends no warning, since nothing was fixed")
    func quitWhileArmed() {
        var changes = changes(after: App(state: .armed(claude), displayStayedOn: true))

        #expect(observe(App(state: .disarmed(.quit)), &changes) == [.disarmed(.quit)])
    }

    @Test("quitting while disarmed is no disarm, but a flag the quit couldn't clear is still a warning")
    func quitWhileDisarmed() {
        var quiet = changes(after: App())
        #expect(observe(App(state: .disarmed(.quit)), &quiet) == [])

        var failed = changes(after: App())
        #expect(observe(App(state: .disarmed(.quit), disarmFailed: true), &failed) == [.warningStarted(.flagMayBeSet)])
    }

    @Test("quitting while starting up records only a flag the quit couldn't clear")
    func quitWhileStarting() {
        let quitting = App(state: .disarmed(.quit), watchdog: .unhealthy(.notResponding), starting: true)
        var quiet = EventLogChanges(lidClosedAtLaunch: false, latchAtLaunch: nil)
        #expect(observe(quitting, &quiet) == [])

        var stuck = quitting
        stuck.disarmFailed = true
        var failed = EventLogChanges(lidClosedAtLaunch: false, latchAtLaunch: nil)
        #expect(observe(stuck, &failed) == [.warningStarted(.flagMayBeSet)])
    }

    @Test("the lid closing and opening are events, and the repeats a DarkWake sends aren't")
    func lid() {
        var changes = EventLogChanges(lidClosedAtLaunch: false, latchAtLaunch: nil)

        #expect([true, true, false, false, true].map { changes.lid(closed: $0) } == [.lidClosed, nil, .lidOpened, nil, .lidClosed])
    }

    @Test("a closed event with the lid closed since before launch isn't the lid closing")
    func lidClosedAtLaunch() {
        var changes = EventLogChanges(lidClosedAtLaunch: true, latchAtLaunch: nil)

        #expect(changes.lid(closed: true) == nil)
        #expect(changes.lid(closed: false) == .lidOpened)
    }

    @Test("with the lid unreadable at launch, the first lid event counts")
    func lidUnreadableAtLaunch() {
        var changes = EventLogChanges(lidClosedAtLaunch: nil, latchAtLaunch: nil)

        #expect(changes.lid(closed: false) == .lidOpened)
    }
}

/// Which heartbeat rounds ran late enough to record (#85).
@Suite("Late heartbeat rounds")
struct HeartbeatPaceTests {
    /// The events from rounds this many seconds apart, each after a
    /// heartbeat that was answered in time, or wasn't.
    func events(gaps: [Uptime], afterUnanswered: Bool = false) -> [LogEvent?] {
        var pace = HeartbeatPace()
        var now: Uptime = 100
        #expect(pace.round(at: now, afterUnanswered: false) == nil)
        return gaps.map { gap in
            now += gap
            return pace.round(at: now, afterUnanswered: afterUnanswered)
        }
    }

    @Test("rounds on time aren't events, up to 15 s apart")
    func onTime() {
        #expect(events(gaps: [10, 10.2, 15, 3]) == [nil, nil, nil, nil])
        #expect(events(gaps: [15.5]) == [.heartbeatLate(after: 15.5)])
    }

    @Test("a round that waited its full 5 s for a reply that never came doesn't make the next one late")
    func afterUnanswered() {
        #expect(events(gaps: [15.3, 15.2, 16.9], afterUnanswered: true) == [nil, nil, nil])
        #expect(events(gaps: [18], afterUnanswered: true) == [.heartbeatLate(after: 18)])
        #expect(HeartbeatPace.lateAfterUnanswered < Watchdog.missedHeartbeat)
    }

    @Test("a late round is an event with how long it had been, before the watchdog would call it a hang")
    func late() {
        #expect(events(gaps: [10, 21, 10]) == [nil, .heartbeatLate(after: 21), nil])
        #expect(HeartbeatPace.lateAfter < Watchdog.missedHeartbeat)
    }

    @Test("rounds that go on being late are events only when one is later still")
    func staysLateQuietly() {
        #expect(
            events(gaps: [20, 19, 20, 24, 23, 10, 20])
                == [.heartbeatLate(after: 20), nil, nil, .heartbeatLate(after: 24), nil, nil, .heartbeatLate(after: 20)])
    }
}
