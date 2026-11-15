import Testing
import WhoNeedsSleepCore

/// The app's side of the watchdog check: what each heartbeat says, how long a
/// round waits for its own reply, and when health is read from it.
@Suite("Watchdog monitor")
struct WatchdogMonitorTests {
    let now: Uptime = 8_000

    /// A monitor past the launch pass with an enabled watchdog.
    func launched() -> WatchdogMonitor {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.launched()
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now - 100)
        return monitor
    }

    @Test("before the launch pass the heartbeat reports the journal, since an earlier run may have left the flag set", arguments: [true, false])
    func beforeLaunchReportsJournal(journalFound: Bool) {
        var monitor = WatchdogMonitor(journalFound: journalFound)

        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now) == journalFound)
        #expect(monitor.report(armed: !journalFound, disarmFailed: false) == journalFound)
    }

    @Test("after the launch pass the heartbeat says armed while armed or after a failed clear", arguments: [
        (false, false, false), (true, false, true), (false, true, true), (true, true, true),
    ])
    func afterLaunchReportsFlag(armed: Bool, disarmFailed: Bool, reported: Bool) {
        var monitor = WatchdogMonitor(journalFound: true)
        monitor.launched()

        #expect(monitor.beginRound(registration: .enabled, armed: armed, disarmFailed: disarmFailed, at: now) == reported)
    }

    @Test("with no enabled watchdog there's nothing to heartbeat, and its problem is known at once", arguments: [
        (WatchdogRegistration.notRegistered, WatchdogProblem.notRegistered),
        (.requiresApproval, .needsApproval),
        (.notFound, .notRegistered),
    ])
    func notEnabled(registration: WatchdogRegistration, problem: WatchdogProblem) {
        var monitor = WatchdogMonitor(journalFound: false)

        #expect(monitor.beginRound(registration: registration, armed: true, disarmFailed: false, at: now) == nil)
        #expect(monitor.report(armed: true, disarmFailed: false) == nil)
        #expect(monitor.health(at: now) == .unhealthy(problem))
    }

    @Test("a round waits for its own reply, then is healthy as soon as it arrives")
    func roundWaitsForItsReply() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)

        #expect(monitor.health(at: now + 0.2) == nil)
        monitor.replied(canDisarm: true, at: now + 0.3)
        #expect(monitor.health(at: now + 0.3) == .healthy)
    }

    @Test("a round with no reply within 5 s reads health from what it has: none yet isn't responding")
    func roundWaitIsBounded() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)

        #expect(monitor.health(at: now + 4.9) == nil)
        #expect(monitor.health(at: now + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }

    @Test("a late round isn't judged on the previous round's reply: it waits for its own")
    func lateRoundNotJudgedOnStaleReply() {
        var monitor = launched()
        monitor.replied(canDisarm: true, at: now)

        // App Nap held this round back past the reply window.
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now + 26)
        #expect(monitor.health(at: now + 26) == nil)
        monitor.replied(canDisarm: true, at: now + 26.5)
        #expect(monitor.health(at: now + 26.5) == .healthy)
    }

    @Test("a missed reply is tolerated while the last one is within 25 s")
    func missedReplyWithinWindow() {
        var monitor = launched()
        monitor.replied(canDisarm: true, at: now)
        _ = monitor.beginRound(registration: .enabled, armed: true, disarmFailed: false, at: now + 10)

        #expect(monitor.health(at: now + 15) == .healthy)
    }

    @Test("turning the watchdog on waits for its first reply instead of flashing not responding")
    func turnOnWaitsForReply() {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.launched()
        _ = monitor.beginRound(registration: .notRegistered, armed: false, disarmFailed: false, at: now)
        #expect(monitor.health(at: now) == .unhealthy(.notRegistered))

        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now + 1)
        #expect(monitor.health(at: now + 1.5) == nil)
        monitor.replied(canDisarm: true, at: now + 2)
        #expect(monitor.health(at: now + 2) == .healthy)
    }

    @Test("a reply saying the watchdog can't disarm is unhealthy")
    func replyCannotDisarm() {
        var monitor = WatchdogMonitor(journalFound: false)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)
        monitor.replied(canDisarm: false, at: now + 0.1)

        #expect(monitor.health(at: now + 0.1) == .unhealthy(.cannotReachPowerManagement))
    }

    @Test("a round reads the identities it began with: a rebuilt watchdog is changed even when it replies")
    func roundCarriesIdentities() {
        var monitor = launched()
        _ = monitor.beginRound(
            registration: .enabled, recorded: .cdhash("5f1c0e2a"), bundled: .cdhash("9b3d47e0"),
            armed: false, disarmFailed: false, at: now)
        monitor.replied(canDisarm: true, at: now + 0.1)

        #expect(monitor.health(at: now + 0.1) == .unhealthy(.changedSinceTurnedOn))

        _ = monitor.beginRound(
            registration: .enabled, recorded: .cdhash("9b3d47e0"), bundled: .cdhash("9b3d47e0"),
            armed: false, disarmFailed: false, at: now + 10)
        monitor.replied(canDisarm: true, at: now + 10.1)

        #expect(monitor.health(at: now + 10.1) == .healthy)
    }

    @Test("a changed watchdog is still sent heartbeats, so an old one still running knows the arming state")
    func changedStillHeartbeats() {
        var monitor = launched()

        #expect(
            monitor.beginRound(
                registration: .enabled, recorded: .cdhash("5f1c0e2a"), bundled: .cdhash("9b3d47e0"),
                armed: true, disarmFailed: false, at: now) == true)
    }
}

extension WatchdogMonitor {
    /// A round with no identity recorded and none read.
    mutating func beginRound(
        registration: WatchdogRegistration, armed: Bool, disarmFailed: Bool, at now: Uptime
    ) -> Bool? {
        beginRound(
            registration: registration, recorded: nil, bundled: nil, armed: armed, disarmFailed: disarmFailed, at: now)
    }
}

/// The journal's one answer that both the app and the watchdog need.
@Suite("Journal records arming")
struct JournalRecordsArmingTests {
    @Test("an entry records arming; none doesn't; one that can't be read counts")
    func recordsArming() {
        let journal = FakeJournal(CallLog())
        #expect(!journal.recordsArming())

        journal.preload(JournalEntry(armedAt: Recorded.start, reason: .agent(name: "Claude Code", pid: 48962)))
        #expect(journal.recordsArming())

        journal.unreadable = true
        #expect(journal.recordsArming())
    }
}
