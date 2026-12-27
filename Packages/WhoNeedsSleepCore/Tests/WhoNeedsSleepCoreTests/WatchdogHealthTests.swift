import Testing
import WhoNeedsSleepCore

/// What the app counts as a healthy watchdog for the Policy gate: registered
/// and enabled, a heartbeat reply within 25 s, and that reply saying the
/// watchdog can reach power management, so it could disarm.
@Suite("Watchdog health")
struct WatchdogHealthTests {
    let now: Uptime = 5_000

    @Test("enabled, a fresh reply, and able to disarm is healthy")
    func healthy() {
        let reply = WatchdogReply(at: now - 3, canDisarm: true)

        #expect(WatchdogHealth(registration: .enabled, lastReply: reply, at: now) == .healthy)
    }

    @Test("a registration that isn't enabled names its problem, whatever the replies", arguments: [
        (WatchdogRegistration.notRegistered, WatchdogProblem.notRegistered),
        (.notFound, .notRegistered),
        (.requiresApproval, .needsApproval),
    ])
    func registrationProblems(registration: WatchdogRegistration, problem: WatchdogProblem) {
        let reply = WatchdogReply(at: now - 3, canDisarm: true)

        #expect(WatchdogHealth(registration: registration, lastReply: reply, at: now) == .unhealthy(problem))
    }

    @Test("no reply yet isn't responding (fail closed)")
    func noReply() {
        #expect(WatchdogHealth(registration: .enabled, lastReply: nil, at: now) == .unhealthy(.notResponding))
    }

    @Test("a reply older than 25 s isn't responding")
    func staleReply() {
        let fresh = WatchdogReply(at: now - 24.9, canDisarm: true)
        let stale = WatchdogReply(at: now - 25, canDisarm: true)

        #expect(WatchdogHealth(registration: .enabled, lastReply: fresh, at: now) == .healthy)
        #expect(WatchdogHealth(registration: .enabled, lastReply: stale, at: now) == .unhealthy(.notResponding))
    }

    @Test("a watchdog that can't reach power management couldn't disarm, so it's unhealthy")
    func cannotDisarm() {
        let reply = WatchdogReply(at: now - 3, canDisarm: false)

        #expect(
            WatchdogHealth(registration: .enabled, lastReply: reply, at: now)
                == .unhealthy(.cannotReachPowerManagement))
    }

    @Test("an unregistered watchdog is the problem named even with no reply")
    func registrationOutranksSilence() {
        #expect(
            WatchdogHealth(registration: .notRegistered, lastReply: nil, at: now) == .unhealthy(.notRegistered))
    }

    // MARK: The watchdog changed since it was turned on

    /// What macOS pinned at turn-on: an ad-hoc build's code hash.
    let turnedOn = WatchdogIdentity.cdhash("5f1c0e2a")
    /// The same watchdog rebuilt ad hoc: a new code hash.
    let rebuilt = WatchdogIdentity.cdhash("9b3d47e0")

    @Test("a bundled watchdog that differs from the one turned on is unhealthy, even while replies arrive")
    func changedWithFreshReply() {
        let reply = WatchdogReply(at: now - 3, canDisarm: true)

        #expect(
            WatchdogHealth(registration: .enabled, recorded: turnedOn, bundled: rebuilt, lastReply: reply, at: now)
                == .unhealthy(.changedSinceTurnedOn))
    }

    @Test("a Team-ID watchdog is changed when its team or signing identifier is, not by a rebuild")
    func teamIdentity() {
        let reply = WatchdogReply(at: now - 3, canDisarm: true)
        let team = WatchdogIdentity.team(id: "TEAM000001", signingIdentifier: "dev.who-needs-sleep.watchdog")

        #expect(
            WatchdogHealth(registration: .enabled, recorded: team, bundled: team, lastReply: reply, at: now)
                == .healthy)
        #expect(
            WatchdogHealth(registration: .enabled, recorded: team, bundled: turnedOn, lastReply: reply, at: now)
                == .unhealthy(.changedSinceTurnedOn))
    }

    /// Nothing recorded is an install turned on before identities were
    /// recorded; an unreadable bundled identity can't be compared. Neither is
    /// fail-open: the reply checks still apply, and "Turn On Watchdog Again"
    /// shows for a watchdog that isn't responding.
    @Test("with nothing recorded, or the bundled identity unreadable, health comes from the replies", arguments: [
        (WatchdogIdentity?.none, WatchdogIdentity.cdhash("5f1c0e2a") as WatchdogIdentity?),
        (nil, .cdhash("9b3d47e0")),
        (nil, nil),
        (.cdhash("5f1c0e2a"), .cdhash("5f1c0e2a")),
        (.cdhash("5f1c0e2a"), nil),
    ])
    func unchangedOrUnknown(recorded: WatchdogIdentity?, bundled: WatchdogIdentity?) {
        let fresh = WatchdogReply(at: now - 3, canDisarm: true)
        let stale = WatchdogReply(at: now - 30, canDisarm: true)

        #expect(
            WatchdogHealth(registration: .enabled, recorded: recorded, bundled: bundled, lastReply: fresh, at: now)
                == .healthy)
        #expect(
            WatchdogHealth(registration: .enabled, recorded: recorded, bundled: bundled, lastReply: stale, at: now)
                == .unhealthy(.notResponding))
    }

    @Test("a registration problem outranks a changed watchdog", arguments: [
        (WatchdogRegistration.notRegistered, WatchdogProblem.notRegistered),
        (.notFound, .notRegistered),
        (.requiresApproval, .needsApproval),
    ])
    func registrationOutranksChanged(registration: WatchdogRegistration, problem: WatchdogProblem) {
        let reply = WatchdogReply(at: now - 3, canDisarm: true)

        #expect(
            WatchdogHealth(registration: registration, recorded: turnedOn, bundled: rebuilt, lastReply: reply, at: now)
                == .unhealthy(problem))
    }

    @Test("a changed watchdog outranks the reply checks", arguments: [
        WatchdogReply?.none,
        WatchdogReply(at: 5_000 - 30, canDisarm: true),
        WatchdogReply(at: 5_000 - 3, canDisarm: false),
    ])
    func changedOutranksReplies(reply: WatchdogReply?) {
        #expect(
            WatchdogHealth(registration: .enabled, recorded: turnedOn, bundled: rebuilt, lastReply: reply, at: now)
                == .unhealthy(.changedSinceTurnedOn))
    }
}

/// Which fix the menu offers for an unhealthy watchdog, and so which fix a
/// click may still carry out once the state has moved on.
@Suite("Watchdog fix")
struct WatchdogFixTests {
    @Test("each watchdog problem offers its fix, or none", arguments: [
        (WatchdogProblem.notRegistered, WatchdogFix.turnOn as WatchdogFix?),
        (.needsApproval, .openLoginItemsSettings),
        (.changedSinceTurnedOn, .turnOnAgain),
        (.notResponding, .turnOnAgain),
        (.cannotReachPowerManagement, nil),
        (.cannotReadRegistration, nil),
    ])
    func problemFix(problem: WatchdogProblem, fix: WatchdogFix?) {
        #expect(Decision.disarmed(.watchdogUnhealthy(problem)).watchdogFix == fix)
    }

    @Test("armed, or disarmed for another reason, offers no watchdog fix", arguments: [
        Decision.armed(.agent(name: "Claude Code", pid: 48962)),
        .disarmed(.noBusyAgent),
        .disarmed(.guardCannotConfirm(.connectionLost)),
    ])
    func noFix(decision: Decision) {
        #expect(decision.watchdogFix == nil)
    }
}

extension WatchdogHealth {
    /// Health with no identity recorded and none read, as before identities.
    init(registration: WatchdogRegistration, lastReply: WatchdogReply?, at now: Uptime) {
        self.init(registration: registration, recorded: nil, bundled: nil, lastReply: lastReply, at: now)
    }
}
