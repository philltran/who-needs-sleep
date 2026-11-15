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
}
