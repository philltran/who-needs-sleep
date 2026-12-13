import Testing
import WhoNeedsSleepCore

/// The relaunch retry (#76, ADR-0003): LaunchServices can hand back the dying
/// app instead of starting a new one, so a relaunch that brings no heartbeat
/// within 10 s is issued once more. The grace still ends 20 s after the first
/// relaunch, and the retry doesn't count toward the crash loop.
@Suite("Watchdog relaunch retry")
struct WatchdogRelaunchRetryTests {
    let app: Int32 = 4242
    let start: Uptime = 1_000

    /// A watchdog that has heard the app say it's armed.
    func watching() -> Watchdog {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: start)
        return watchdog
    }

    /// A watchdog that relaunched the armed app after it crashed at `time`.
    func crashRelaunched(at time: Uptime) -> Watchdog {
        var watchdog = watching()
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: time) == [.relaunch(retry: false)])
        return watchdog
    }

    /// A watchdog that killed the hung app and relaunched it after the kill
    /// wait, with no exit seen. Returns it and when it relaunched.
    func killWaitRelaunched() -> (watchdog: Watchdog, at: Uptime) {
        var watchdog = watching()
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
        let relaunchAt = start + 25 + Watchdog.killWait
        #expect(watchdog.handle(.tick, at: relaunchAt) == [.relaunch(retry: false)])
        return (watchdog, relaunchAt)
    }

    @Test("the retry comes 10 s into the 20 s grace")
    func timings() {
        #expect(Watchdog.relaunchRetry == 10)
        #expect(Watchdog.relaunchRetry < Watchdog.grace)
    }

    @Test("after a crash relaunch, no heartbeat for 10 s relaunches exactly once more")
    func crashRelaunchRetriesOnce() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)

        #expect(watchdog.nextDeadline == relaunchAt + Watchdog.relaunchRetry)
        #expect(watchdog.handle(.tick, at: relaunchAt + 9.9) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [.relaunch(retry: true)])
        #expect(watchdog.appPID == nil)
        // Only once: the rest of the grace has no more relaunches.
        #expect(watchdog.nextDeadline == relaunchAt + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: relaunchAt + 15) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + 19.9) == [])
    }

    @Test("after a kill-wait relaunch with no exit seen, no heartbeat for 10 s relaunches exactly once more")
    func killWaitRelaunchRetriesOnce() {
        var (watchdog, relaunchAt) = killWaitRelaunched()

        #expect(watchdog.nextDeadline == relaunchAt + Watchdog.relaunchRetry)
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [.relaunch(retry: true)])
        #expect(watchdog.nextDeadline == relaunchAt + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: relaunchAt + 19.9) == [])
    }

    @Test("a relaunch after a kill that saw the exit retries the same way")
    func killExitRelaunchRetries() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25.5) == [.relaunch(retry: false)])

        #expect(watchdog.handle(.tick, at: start + 35.5) == [.relaunch(retry: true)])
        #expect(watchdog.handle(.tick, at: start + 45.5) == [.disarm(.relaunchGrace)])
    }

    @Test("the relaunch it issues says whether it's the retry, for the log")
    func retryIsReported() {
        let relaunchAt = start + 4
        var watchdog = watching()
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: relaunchAt) == [.relaunch(retry: false)])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [.relaunch(retry: true)])

        // A heartbeat ends that grace; the next crash's relaunch is a first one again.
        _ = watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 12)
        #expect(watchdog.handle(.appExited(pid: 5151, journalFound: true), at: relaunchAt + 15) == [.relaunch(retry: false)])
    }

    @Test("a heartbeat before the retry calls it off")
    func heartbeatBeforeRetry() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 6) == [])
        #expect(watchdog.nextDeadline == relaunchAt + 6 + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [])
    }

    @Test("a disarmed heartbeat before the retry calls it off too")
    func disarmedHeartbeatBeforeRetry() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 5151), at: relaunchAt + 6) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [])
    }

    @Test("a heartbeat before the retry after a kill-wait relaunch calls it off")
    func heartbeatBeforeKillWaitRetry() {
        var (watchdog, relaunchAt) = killWaitRelaunched()

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 3) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [])
    }

    @Test("a late heartbeat from the crashed app doesn't call off the retry")
    func lateHeartbeatKeepsRetry() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)

        #expect(watchdog.hear(armed: true, pid: app, at: relaunchAt + 0.1) == .dropped)
        #expect(watchdog.nextDeadline == relaunchAt + Watchdog.relaunchRetry)
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry) == [.relaunch(retry: true)])
    }

    @Test("with no heartbeat, the grace still disarms 20 s after the first relaunch, retry or not")
    func graceDisarmsFromFirstRelaunch() {
        let relaunchAt = start + 4
        var retried = crashRelaunched(at: relaunchAt)
        _ = retried.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry)
        #expect(retried.handle(.tick, at: relaunchAt + Watchdog.grace) == [.disarm(.relaunchGrace)])
        #expect(retried.nextDeadline == nil)
        #expect(retried.handle(.tick, at: relaunchAt + 60) == [])

        // A tick that comes only once the grace is over disarms without the
        // retry: the grace never outlasts 20 s.
        var late = crashRelaunched(at: relaunchAt)
        #expect(late.handle(.tick, at: relaunchAt + Watchdog.grace) == [.disarm(.relaunchGrace)])
        #expect(late.nextDeadline == nil)
    }

    @Test("a heartbeat after the retry ends the grace as usual")
    func heartbeatAfterRetry() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)
        _ = watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 12) == [])
        #expect(watchdog.appPID == 5151)
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + 12 + Watchdog.missedHeartbeat) == [.kill(pid: 5151)])
    }

    @Test("a heartbeat after a kill-wait retry ends the grace as usual")
    func heartbeatAfterKillWaitRetry() {
        var (watchdog, relaunchAt) = killWaitRelaunched()
        _ = watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 11) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [])
    }

    @Test("an app heard after a retry that then crashes is relaunched, with a retry of its own")
    func crashAfterRetryRelaunches() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)
        _ = watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry)
        _ = watchdog.handle(.heartbeat(armed: true, pid: 5151), at: relaunchAt + 12)

        #expect(watchdog.handle(.appExited(pid: 5151, journalFound: true), at: relaunchAt + 15) == [.relaunch(retry: false)])
        #expect(watchdog.handle(.tick, at: relaunchAt + 25) == [.relaunch(retry: true)])
        #expect(watchdog.handle(.tick, at: relaunchAt + 35) == [.disarm(.relaunchGrace)])
    }

    @Test("a failed disarm at the end of a retried grace is retried every second, as usual")
    func failedDisarmAfterRetry() {
        let relaunchAt = start + 4
        var watchdog = crashRelaunched(at: relaunchAt)
        _ = watchdog.handle(.tick, at: relaunchAt + Watchdog.relaunchRetry)
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace) == [.disarm(.relaunchGrace)])

        #expect(watchdog.handle(.disarmFailed, at: relaunchAt + Watchdog.grace) == [])
        #expect(watchdog.handle(.tick, at: relaunchAt + Watchdog.grace + Watchdog.disarmRetry) == [.disarm(.disarmRetry)])
        #expect(watchdog.handle(.tick, at: relaunchAt + 60) == [])
    }

    @Test("retries don't count toward the crash loop: three crashes, each retried, still relaunch three times")
    func retriesDontCountTowardCrashLoop() {
        var watchdog = watching()
        var pid = app
        var time = start
        for _ in 0..<3 {
            time += 30
            #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: time) == [.relaunch(retry: false)])
            #expect(watchdog.handle(.tick, at: time + Watchdog.relaunchRetry) == [.relaunch(retry: true)])
            pid += 1
            _ = watchdog.handle(.heartbeat(armed: true, pid: pid), at: time + 12)
        }

        // The 4th crash is still the loop: 3 relaunches in 5 minutes, not 6.
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: time + 30) == [.disarm(.crashLoop)])
        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a crash-loop disarm doesn't retry anything")
    func crashLoopDisarmHasNoRetry() {
        var watchdog = watching()
        var pid = app
        var time = start
        for _ in 0..<3 {
            time += 30
            _ = watchdog.handle(.appExited(pid: pid, journalFound: true), at: time)
            pid += 1
            _ = watchdog.handle(.heartbeat(armed: true, pid: pid), at: time + 3)
        }
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: time + 30) == [.disarm(.crashLoop)])

        #expect(watchdog.handle(.tick, at: time + 30 + Watchdog.relaunchRetry) == [])
        #expect(watchdog.handle(.tick, at: time + 30 + Watchdog.grace) == [])
    }

    @Test("the start-up grace issues no retry: it waits 20 s, then disarms")
    func startUpGraceHasNoRetry() {
        var watchdog = Watchdog(journalFound: true, at: start)

        #expect(watchdog.nextDeadline == start + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: start + Watchdog.relaunchRetry) == [])
        #expect(watchdog.handle(.tick, at: start + 15) == [])
        #expect(watchdog.handle(.tick, at: start + Watchdog.grace) == [.disarm(.startUpGrace)])
        #expect(watchdog.nextDeadline == nil)
    }
}
