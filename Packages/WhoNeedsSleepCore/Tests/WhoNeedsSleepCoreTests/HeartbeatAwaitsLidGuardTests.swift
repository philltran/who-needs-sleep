import Testing
import WhoNeedsSleepCore

/// The app sends no heartbeat until its lid guard has opened once since
/// launch (#70). A relaunched app that can't reach macOS power management
/// then stays silent, so the watchdog's grace disarm clears the flag with the
/// watchdog's own connection, as before #70; once an open succeeds,
/// heartbeats run as usual.
@Suite("Heartbeats await the lid guard")
struct HeartbeatAwaitsLidGuardTests {
    let now: Uptime = 8_000
    let appPID: Int32 = 48_100

    @Test("until the lid guard has opened, no heartbeat goes out, in a round, a report or a turn-on flow")
    func silentUntilOpened() {
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now) == nil)
        monitor.launched()

        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: true, at: now + 15) == nil)
        #expect(monitor.report(armed: false, disarmFailed: true) == nil)
        #expect(monitor.heartbeatSays(armed: false, disarmFailed: true) == nil)
    }

    @Test("a round that sends no heartbeat reads health at once, not responding, without waiting for a reply")
    func silentRoundReadsAtOnce() {
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        _ = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now)

        #expect(monitor.health(at: now) == .unhealthy(.notResponding))
    }

    @Test("once the lid guard has opened, heartbeats say what they always did")
    func heartbeatsAfterOpening() {
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        monitor.lidGuardOpened()

        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now) == true)
        monitor.launched()
        #expect(monitor.beginRound(registration: .enabled, armed: false, disarmFailed: true, at: now + 15) == true)
        #expect(monitor.report(armed: false, disarmFailed: false) == false)
        #expect(monitor.heartbeatSays(armed: true, disarmFailed: false) == true)
    }

    @Test("an app whose open keeps failing stays silent, so a watchdog that started with a journal and heard no heartbeat disarms at the start-up grace")
    func graceDisarmFires() {
        var watchdog = Watchdog(journalFound: true, at: now)
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)

        var round = now + 1
        while round < now + Watchdog.grace {
            if let armed = monitor.beginRound(
                registration: .enabled, armed: false, disarmFailed: true, at: round)
            {
                _ = watchdog.handle(.heartbeat(armed: armed, pid: appPID), at: round)
            }
            monitor.launched()
            round += Watchdog.heartbeatInterval
        }

        #expect(watchdog.handle(.tick, at: now + Watchdog.grace) == [.disarm(.startUpGrace)])
    }

    @Test("a relaunched app whose lid guard opens heartbeats, so the watchdog watches it instead of disarming")
    func openedAppIsWatched() {
        var watchdog = Watchdog(journalFound: true, at: now)
        var monitor = WatchdogMonitor(journalFound: true, awaitingLidGuard: true)
        monitor.lidGuardOpened()

        if let armed = monitor.beginRound(registration: .enabled, armed: false, disarmFailed: false, at: now + 1) {
            _ = watchdog.handle(.heartbeat(armed: armed, pid: appPID), at: now + 1)
        }

        #expect(watchdog.handle(.tick, at: now + Watchdog.grace) == [])
    }
}
