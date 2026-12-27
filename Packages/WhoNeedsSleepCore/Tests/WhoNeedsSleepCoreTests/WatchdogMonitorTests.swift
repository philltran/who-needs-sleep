import Foundation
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

/// Only replies from the watchdog registered last count. A turn-on flow
/// unregisters and registers, and the old watchdog's replies must not make
/// the new one look healthy (the 2026-11-15 hardware run armed for 24 s with
/// no watchdog running).
@Suite("Watchdog monitor: replies from before a registration")
struct WatchdogMonitorRegistrationTests {
    let now: Uptime = 9_000
    let rebuilt = WatchdogIdentity.cdhash("9b3d47e0")

    /// A launched monitor whose old watchdog replied 3 s ago, while the
    /// rebuilt one was bundled and the old identity recorded.
    func answeredByOldWatchdog() -> WatchdogMonitor {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.launched()
        _ = monitor.beginRound(
            registration: .enabled, recorded: .cdhash("5f1c0e2a"), bundled: rebuilt,
            armed: false, disarmFailed: false, at: now - 3.2)
        monitor.replied(canDisarm: true, heartbeatSentAt: now - 3.2, at: now - 3)
        return monitor
    }

    @Test("after turning on again, the old watchdog's recent reply doesn't count, so it can't arm")
    func oldReplyAfterTurnOnAgain() {
        var monitor = answeredByOldWatchdog()
        #expect(monitor.health(at: now) == .unhealthy(.changedSinceTurnedOn))

        // Unregister, register, record: the record now matches, and no new
        // watchdog replies.
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 5)

        let health = monitor.health(at: now + 5 + WatchdogMonitor.replyWait)
        #expect(health == .unhealthy(.notResponding))
        let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])
        #expect(
            Policy.decide(PolicySnapshot(agents: busy, watchdog: health ?? .healthy, now: Date(timeIntervalSince1970: 1_800_000_000)))
                == .disarmed(.watchdogUnhealthy(.notResponding)))
    }

    @Test("a reply to a heartbeat sent before registering doesn't count, even arriving after it", arguments: [
        -1.0,  // before the flow started
        0.05,  // during the unregister, to the old watchdog
    ])
    func lateReplyToEarlierHeartbeat(sentAfterStart: Uptime) {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 0.2)

        monitor.replied(canDisarm: true, heartbeatSentAt: now + sentAfterStart, at: now + 0.3)

        #expect(!monitor.heardSinceRegistered)
        #expect(monitor.health(at: now + 0.2 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }

    @Test("a reply to a heartbeat sent after registering counts: heard, and healthy")
    func replyFromNewRegistration() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        #expect(!monitor.heardSinceRegistered)

        monitor.replied(canDisarm: true, heartbeatSentAt: now + 0.2, at: now + 0.25)
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 1)
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 1, at: now + 1.1)

        #expect(monitor.heardSinceRegistered)
        #expect(monitor.health(at: now + 1.1) == .healthy)
    }

    @Test("registering again discards the replies from the registration before it")
    func secondRegistration() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        // Recent enough to count at the health read below, if it still did.
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 18.9, at: now + 19)

        monitor.registered(at: now + 20)

        #expect(!monitor.heardSinceRegistered)
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 20.5)
        #expect(monitor.health(at: now + 20.5 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }

    @Test("between a flow's start and its register, no reply counts, even to a heartbeat sent after the start")
    func noReplyCountsBeforeRegistering() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 0.05)

        // The old watchdog, still alive while the unregister completes.
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 0.05, at: now + 0.1)

        #expect(!monitor.heardSinceRegistered)
        #expect(monitor.health(at: now + 0.05 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }

    /// The retry stops replies counting before its unregister, so a late
    /// reply from the first registration can't make it healthy meanwhile.
    @Test("discarding replies before a retry ignores a late reply to the first registration's heartbeat")
    func retryDiscardsFirstRegistration() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        let heartbeat = now + 18

        monitor.discardReplies()
        monitor.replied(canDisarm: true, heartbeatSentAt: heartbeat, at: now + 21)
        _ = monitor.beginRound(
            registration: .enabled, recorded: rebuilt, bundled: rebuilt, armed: false, disarmFailed: false,
            at: now + 21)

        #expect(!monitor.heardSinceRegistered)
        #expect(monitor.health(at: now + 21 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }

    @Test("a flow that never registered hears replies again, to heartbeats sent after it ended")
    func failedFlowHearsAgain() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()

        monitor.turnOnEnded(at: now + 1)

        // A late reply to a heartbeat from before the flow still doesn't count.
        monitor.replied(canDisarm: true, heartbeatSentAt: now - 0.5, at: now + 1.5)
        _ = monitor.beginRound(
            registration: .enabled, recorded: .cdhash("5f1c0e2a"), bundled: .cdhash("5f1c0e2a"),
            armed: false, disarmFailed: false, at: now + 2)
        #expect(monitor.health(at: now + 2 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))

        _ = monitor.beginRound(
            registration: .enabled, recorded: .cdhash("5f1c0e2a"), bundled: .cdhash("5f1c0e2a"),
            armed: false, disarmFailed: false, at: now + 10)
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 10, at: now + 10.1)
        #expect(monitor.health(at: now + 10.1) == .healthy)
    }

    @Test("a flow that registered keeps counting from its register when it ends")
    func endedFlowKeepsRegistration() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 1)

        monitor.turnOnEnded(at: now + 5)
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 2, at: now + 5.5)

        #expect(monitor.heardSinceRegistered)
    }

    @Test("a round reading the registration as not enabled doesn't erase hearing from the new registration")
    func heardSurvivesLaggingStatus() {
        var monitor = answeredByOldWatchdog()
        monitor.discardReplies()
        monitor.registered(at: now + 0.1)
        monitor.replied(canDisarm: true, heartbeatSentAt: now + 0.2, at: now + 0.3)

        _ = monitor.beginRound(registration: .notRegistered, armed: false, disarmFailed: false, at: now + 1)

        #expect(monitor.heardSinceRegistered)
    }

    @Test("a turn-on flow's heartbeat goes out whatever registration the last round read, saying what any heartbeat would", arguments: [
        (false, false, false, false, true), (true, false, false, false, false),
        (true, true, false, false, true), (true, false, true, false, true), (true, false, false, true, false),
    ])
    func turnOnHeartbeat(launched: Bool, armed: Bool, disarmFailed: Bool, journalFound: Bool, says: Bool) {
        var monitor = WatchdogMonitor(journalFound: launched ? journalFound : true)
        if launched { monitor.launched() }
        _ = monitor.beginRound(registration: .notRegistered, armed: armed, disarmFailed: disarmFailed, at: now)

        #expect(monitor.report(armed: armed, disarmFailed: disarmFailed) == nil)
        #expect(monitor.heartbeatSays(armed: armed, disarmFailed: disarmFailed) == says)
    }

    /// Switching the item off and on in Login Items restarts the watchdog
    /// without a turn-on flow; a reply from before mustn't vouch for the
    /// restarted one.
    @Test("replies from before the watchdog stopped being enabled don't count once it's enabled again", arguments: [
        WatchdogRegistration.requiresApproval, .notRegistered, .notFound,
    ])
    func notEnabledDiscardsReplies(registration: WatchdogRegistration) {
        var monitor = WatchdogMonitor(journalFound: false)
        monitor.launched()
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)
        monitor.replied(canDisarm: true, heartbeatSentAt: now, at: now + 0.1)
        _ = monitor.beginRound(registration: registration, armed: false, disarmFailed: false, at: now + 2)

        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now + 4)

        #expect(monitor.health(at: now + 4 + WatchdogMonitor.replyWait) == .unhealthy(.notResponding))
    }
}

extension WatchdogMonitor {
    /// A reply to a heartbeat sent just before it arrived.
    mutating func replied(canDisarm: Bool, at now: Uptime) {
        replied(canDisarm: canDisarm, heartbeatSentAt: now, at: now)
    }

    /// A reading that reaches the app the moment it finishes.
    mutating func readingFinished(_ reading: WatchdogReading, recorded: WatchdogIdentity?, at now: Uptime) -> Bool {
        readingFinished(reading, recorded: recorded, finishedAt: now, at: now)
    }

    /// A round whose reading finishes at once, before its heartbeat. Returns
    /// what the heartbeat says, or nil when none goes out.
    mutating func beginRound(
        registration: WatchdogRegistration, recorded: WatchdogIdentity?, bundled: WatchdogIdentity?,
        armed: Bool, disarmFailed: Bool, at now: Uptime
    ) -> Bool? {
        beginRound()
        if startReading(at: now) {
            _ = readingFinished(
                WatchdogReading(registration: registration, bundled: bundled), recorded: recorded, at: now)
        }
        return heartbeatDue(armed: armed, disarmFailed: disarmFailed, at: now)
    }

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
