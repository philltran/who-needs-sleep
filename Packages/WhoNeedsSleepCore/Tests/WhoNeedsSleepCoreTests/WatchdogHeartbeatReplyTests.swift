import Testing
import WhoNeedsSleepCore

/// The Watchdog seam for a heartbeat's reply (ADR-0003, #71): the state
/// machine says whether it heard each heartbeat or dropped it, and the reply
/// is "can disarm" only for a heartbeat it heard. An app the watchdog isn't
/// tracking reads it as unhealthy, so it doesn't arm (fail closed).
@Suite("Watchdog heartbeat reply")
struct WatchdogHeartbeatReplyTests {
    let app: Int32 = 4242
    let other: Int32 = 777
    let start: Uptime = 1_000

    /// A watchdog that has heard the app say it's armed.
    func watching() -> Watchdog {
        var watchdog = Watchdog(journalFound: false, at: start)
        #expect(watchdog.hear(armed: true, pid: app, at: start) == .heard)
        return watchdog
    }

    @Test("an accepted heartbeat is heard, and its reply is the guard's canDisarm")
    func acceptedHeartbeatIsHeard() {
        var watchdog = Watchdog(journalFound: false, at: start)

        let hearing = watchdog.hear(armed: false, pid: app, at: start)

        #expect(hearing == .heard)
        #expect(Watchdog.reply(to: hearing, canDisarm: true) == true)
        #expect(Watchdog.reply(to: hearing, canDisarm: false) == false)
    }

    @Test("the armed app's own heartbeats keep being heard")
    func armedAppKeepsBeingHeard() {
        var watchdog = watching()

        #expect(watchdog.hear(armed: true, pid: app, at: start + 10) == .heard)
        #expect(watchdog.hear(armed: false, pid: app, at: start + 20) == .heard)
    }

    @Test("a heartbeat from a pid whose exit was handled under 10 s ago is dropped, and replies can't disarm")
    func heartbeatAfterHandledExitDropped() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4)

        // A new app that got the same pid looks just like the late heartbeat.
        let hearing = watchdog.hear(armed: false, pid: app, at: start + 4 + Watchdog.heartbeatInterval - 0.1)

        #expect(hearing == .dropped)
        #expect(Watchdog.reply(to: hearing, canDisarm: true) == false)
    }

    @Test("a heartbeat from the pid being killed is dropped, and replies can't disarm")
    func heartbeatFromKilledPIDDropped() {
        var watchdog = watching()
        #expect(watchdog.handle(.tick, at: start + Watchdog.missedHeartbeat) == [.kill(pid: app)])

        let hearing = watchdog.hear(armed: true, pid: app, at: start + Watchdog.missedHeartbeat + 0.5)

        #expect(hearing == .dropped)
        #expect(Watchdog.reply(to: hearing, canDisarm: true) == false)
    }

    @Test("another pid's heartbeat while an armed app is watched is dropped, and replies can't disarm")
    func otherPIDWhileArmedAppWatchedDropped() {
        var watchdog = watching()

        let hearing = watchdog.hear(armed: false, pid: other, at: start + 5)

        #expect(hearing == .dropped)
        #expect(Watchdog.reply(to: hearing, canDisarm: true) == false)
        #expect(watchdog.appPID == app)
    }

    @Test("once the drop window has passed, the same pid is heard again")
    func reusedPIDHeardAfterWindow() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4)

        let hearing = watchdog.hear(armed: false, pid: app, at: start + 4 + Watchdog.heartbeatInterval)

        #expect(hearing == .heard)
        #expect(Watchdog.reply(to: hearing, canDisarm: true) == true)
    }

    @Test("a dropped heartbeat replies can't disarm whatever the guard says", arguments: [true, false])
    func droppedNeverDisarms(canDisarm: Bool) {
        #expect(Watchdog.reply(to: .dropped, canDisarm: canDisarm) == false)
    }
}
