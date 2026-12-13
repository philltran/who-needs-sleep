import Foundation
import Testing
import WhoNeedsSleepCore

/// The Watchdog seam (ADR-0003): heartbeats, app exits and timer ticks in,
/// relaunch, kill and disarm out. Times are uptime seconds from a fake clock.
@Suite("Watchdog")
struct WatchdogTests {
    let app: Int32 = 4242
    let start: Uptime = 1_000

    /// A watchdog that has heard the app say it's armed.
    func watching() -> Watchdog {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: start)
        return watchdog
    }

    @Test("the app exiting while armed relaunches it at once")
    func crashRelaunches() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4) == [.relaunch(retry: false)])
    }

    @Test("the app exiting with its journal cleared is a normal quit, even if its last heartbeat said armed")
    func quitDoesNotRelaunch() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4) == [])
    }

    @Test("the app exiting disarmed with a journal left behind relaunches, since it may have armed unheard")
    func exitWithJournalRelaunches() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4) == [.relaunch(retry: false)])
    }

    @Test("heartbeats keep coming, so nothing happens")
    func steadyHeartbeats() {
        var watchdog = watching()

        for beat in 1...6 {
            #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + Uptime(beat) * 10) == [])
            #expect(watchdog.handle(.tick, at: start + Uptime(beat) * 10 + 5) == [])
        }
    }

    @Test("a heartbeat missed for 25 s means the app hung, so it's killed")
    func hangKills() {
        var watchdog = watching()

        #expect(watchdog.nextDeadline == start + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 24) == [])
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
    }

    @Test("a killed app is relaunched as soon as it exits")
    func killedAppRelaunchesOnExit() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25.1) == [.relaunch(retry: false)])
    }

    @Test("a killed app that hasn't been seen to exit is relaunched after 2 s anyway")
    func killedAppRelaunchesAfterWait() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.nextDeadline == start + 25 + Watchdog.killWait)
        #expect(watchdog.handle(.tick, at: start + 26) == [])
        #expect(watchdog.handle(.tick, at: start + 27) == [.relaunch(retry: false)])
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 27.5) == [])
    }

    @Test("a late heartbeat from the killed app doesn't call off the relaunch")
    func killedAppHeartbeatIgnored() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 25.5) == [])
        #expect(watchdog.handle(.tick, at: start + 27) == [.relaunch(retry: false)])
    }

    @Test("while the app is disarmed with no journal, a silent heartbeat isn't a hang; the journal is checked again every 10 s")
    func disarmedSilenceIgnored() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        #expect(watchdog.handle(.tick, at: start + 25) == [.checkJournal])
        #expect(watchdog.handle(.journalChecked(journalFound: false), at: start + 25) == [])
        #expect(watchdog.appPID == app)
        #expect(watchdog.nextDeadline == start + 25 + Watchdog.heartbeatInterval)
        #expect(watchdog.handle(.tick, at: start + 34) == [])
        for check in 1...60 {
            let time = start + 25 + Uptime(check) * Watchdog.heartbeatInterval
            #expect(watchdog.handle(.tick, at: time) == [.checkJournal])
            #expect(watchdog.handle(.journalChecked(journalFound: false), at: time) == [])
            #expect(watchdog.nextDeadline == time + Watchdog.heartbeatInterval)
        }
    }

    @Test("a later check that finds the journal kills the silent app, then relaunches it")
    func laterCheckFindingJournalKills() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.journalChecked(journalFound: false), at: start + 25)

        #expect(watchdog.handle(.tick, at: start + 35) == [.checkJournal])
        #expect(watchdog.handle(.journalChecked(journalFound: true), at: start + 35) == [.kill(pid: app)])
        #expect(watchdog.nextDeadline == start + 35 + Watchdog.killWait)
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 35.2) == [.relaunch(retry: false)])
    }

    @Test("a journal that can't be read counts as armed, so the silent app is killed")
    func unreadableJournalKills() {
        var watchdog = heardDisarmed()
        let journal = FakeJournal(CallLog())
        journal.unreadable = true

        #expect(watchdog.handle(.tick, at: start + 25) == [.checkJournal])
        // The answer comes from the journal's fail-closed read, which says
        // an unreadable journal records arming.
        #expect(watchdog.handle(.journalChecked(journalFound: journal.recordsArming()), at: start + 25) == [.kill(pid: app)])
    }

    @Test("a silent app killed on the journal's word that isn't seen exiting is relaunched after the kill wait")
    func journalKillRelaunchesAfterWait() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.journalChecked(journalFound: true), at: start + 25)

        expectDropped(&watchdog, pid: app, at: start + 26)
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.killWait) == [.relaunch(retry: false)])
        // The grace's first deadline is the relaunch retry (#76).
        #expect(watchdog.nextDeadline == start + 27 + Watchdog.relaunchRetry)
    }

    @Test("any heartbeat from the tracked app, armed or not, moves the deadline")
    func heartbeatMovesDeadline() {
        var watchdog = heardDisarmed()

        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start + 20)
        #expect(watchdog.nextDeadline == start + 20 + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 25) == [])

        _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 30)
        #expect(watchdog.nextDeadline == start + 30 + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 45) == [])
    }

    @Test("a heartbeat while the journal is being checked stops the checks")
    func heartbeatStopsChecks() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.journalChecked(journalFound: false), at: start + 25)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: app), at: start + 30) == [])
        #expect(watchdog.nextDeadline == start + 30 + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 35) == [])
        // A check answered late, after the app was heard, changes nothing.
        #expect(watchdog.handle(.journalChecked(journalFound: true), at: start + 36) == [])
    }

    @Test("an armed heartbeat while the journal is being checked watches the app as armed again")
    func armedHeartbeatDuringChecksWatches() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.journalChecked(journalFound: false), at: start + 25)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 30) == [])
        // The armed app keeps the watch against another process's heartbeat.
        #expect(watchdog.handle(.heartbeat(armed: false, pid: 777), at: start + 40) == [])
        #expect(watchdog.appPID == app)
        #expect(watchdog.handle(.tick, at: start + 55) == [.kill(pid: app)])
    }

    @Test("another process's heartbeat while the journal is being checked takes over, as it does from any app that isn't armed")
    func otherHeartbeatDuringChecksTakesOver() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.journalChecked(journalFound: false), at: start + 25)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 777), at: start + 30) == [])
        #expect(watchdog.appPID == 777)
        #expect(watchdog.nextDeadline == start + 30 + Watchdog.missedHeartbeat)
    }

    @Test("a healthy idle app heartbeating every 10 s is never checked against the journal")
    func healthyIdleAppNeverChecked() {
        var watchdog = heardDisarmed()

        for beat in 1...60 {
            let time = start + Uptime(beat) * Watchdog.heartbeatInterval
            // The timer fires only at the deadline; check it never fell due.
            #expect(watchdog.nextDeadline.map { $0 > time } == true)
            #expect(watchdog.handle(.heartbeat(armed: false, pid: app), at: time) == [])
            #expect(watchdog.handle(.tick, at: time + 5) == [])
        }
    }

    @Test("a journal answer the silence didn't ask for changes nothing")
    func unaskedJournalAnswerIgnored() {
        var idle = heardDisarmed()
        #expect(idle.handle(.journalChecked(journalFound: true), at: start + 5) == [])
        #expect(idle.nextDeadline == start + Watchdog.missedHeartbeat)

        var armed = watching()
        #expect(armed.handle(.journalChecked(journalFound: true), at: start + 5) == [])
        #expect(armed.nextDeadline == start + Watchdog.missedHeartbeat)

        var empty = Watchdog(journalFound: false, at: start)
        #expect(empty.handle(.journalChecked(journalFound: true), at: start + 5) == [])
        #expect(empty.nextDeadline == nil)
    }

    @Test("with no tracked app, idle still has no deadline")
    func idleWithoutAppHasNoDeadline() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4)

        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.handle(.tick, at: start + 600) == [])
    }

    @Test("a silent-app kill that would be the 4th relaunch in 5 minutes disarms instead of relaunching")
    func journalKillCountsTowardsCrashLoop() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: pid), at: third + 5)

        #expect(watchdog.handle(.tick, at: third + 30) == [.checkJournal])
        #expect(watchdog.handle(.journalChecked(journalFound: true), at: third + 30) == [.kill(pid: pid)])
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: third + 30.1) == [.disarm(.crashLoop)])
    }

    /// A watchdog that has heard the app say it isn't armed.
    func heardDisarmed() -> Watchdog {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)
        return watchdog
    }

    @Test("a tracked app silent for 25 s after saying it isn't armed is hung if the journal says it armed: it's killed, then relaunched")
    func silentWithJournalKills() {
        var watchdog = heardDisarmed()

        #expect(watchdog.nextDeadline == start + Watchdog.missedHeartbeat)
        #expect(watchdog.handle(.tick, at: start + 24) == [])
        #expect(watchdog.handle(.tick, at: start + 25) == [.checkJournal])
        #expect(watchdog.handle(.journalChecked(journalFound: true), at: start + 25) == [.kill(pid: app)])
        // Still tracked, so its exit is watched and the relaunch follows it.
        #expect(watchdog.appPID == app)
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25.1) == [.relaunch(retry: false)])
    }

    /// A watchdog that has just relaunched a crashed app.
    func relaunched(at time: Uptime) -> Watchdog {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: time)
        return watchdog
    }

    @Test("no heartbeat within 20 s of a relaunch disarms, after relaunching once more at 10 s")
    func graceExpiryDisarms() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.nextDeadline == start + 4 + Watchdog.relaunchRetry)
        #expect(watchdog.handle(.tick, at: start + 14) == [.relaunch(retry: true)])
        #expect(watchdog.nextDeadline == start + 4 + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: start + 23) == [])
        #expect(watchdog.handle(.tick, at: start + 24) == [.disarm(.relaunchGrace)])
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.handle(.tick, at: start + 60) == [])
    }

    @Test("the relaunched app heartbeating armed within the grace keeps it armed and watched")
    func relaunchedAppResumes() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 10) == [])
        #expect(watchdog.handle(.tick, at: start + 24) == [])
        #expect(watchdog.handle(.tick, at: start + 35) == [.kill(pid: 5151)])
    }

    @Test("the relaunched app heartbeating disarmed has cleaned up itself, so nothing more is done")
    func relaunchedAppDisarmedItself() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 5151), at: start + 10) == [])
        // Its silence is only checked against the journal, which it cleared.
        #expect(watchdog.handle(.tick, at: start + 60) == [.checkJournal])
        #expect(watchdog.handle(.journalChecked(journalFound: false), at: start + 60) == [])
    }

    @Test("starting with a journal waits 20 s for a heartbeat, then disarms")
    func journalAtStartWaitsThenDisarms() {
        var watchdog = Watchdog(journalFound: true, at: start)

        #expect(watchdog.nextDeadline == start + Watchdog.grace)
        #expect(watchdog.handle(.tick, at: start + 19) == [])
        #expect(watchdog.handle(.tick, at: start + 20) == [.disarm(.startUpGrace)])
    }

    @Test("a start-up grace disarm that fails is retried as a disarm retry")
    func failedStartUpDisarmRetries() {
        var watchdog = Watchdog(journalFound: true, at: start)
        _ = watchdog.handle(.tick, at: start + 20)

        #expect(watchdog.handle(.disarmFailed, at: start + 20) == [])
        #expect(watchdog.handle(.tick, at: start + 21) == [.disarm(.disarmRetry)])
    }

    @Test("each disarm cause logs its own line")
    func disarmLinesAreDistinct() {
        let lines = Watchdog.DisarmCause.allCases.map(WatchdogRunner.disarmedLine)
        #expect(Set(lines).count == Watchdog.DisarmCause.allCases.count)
        #expect(lines.allSatisfy { $0.hasPrefix("disarmed") })
    }

    @Test("a clear that fails logs its cause, and that it's retrying, in a line of its own per cause")
    func clearFailedLinesAreDistinct() {
        let lines = Watchdog.DisarmCause.allCases.map(WatchdogRunner.clearFailedLine)
        #expect(Set(lines).count == Watchdog.DisarmCause.allCases.count)
        #expect(lines.allSatisfy { $0.hasPrefix("couldn't clear the lid-sleep flag") && $0.hasSuffix("; retrying") })
        #expect(WatchdogRunner.clearFailedLine(.crashLoop).contains("crash loop"))
    }

    @Test("the start-up grace's line doesn't say the app was relaunched or didn't recover")
    func startUpGraceLine() {
        let line = WatchdogRunner.disarmedLine(.startUpGrace)
        #expect(!line.contains("relaunch"))
        #expect(!line.contains("recover"))
        #expect(line.contains("start"))
    }

    @Test("starting with a journal and hearing the app arms the watch as usual")
    func journalAtStartThenHeartbeat() {
        var watchdog = Watchdog(journalFound: true, at: start)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 3) == [])
        #expect(watchdog.handle(.tick, at: start + 20) == [])
    }

    @Test("starting without a journal has nothing to watch")
    func noJournalAtStart() {
        let watchdog = Watchdog(journalFound: false, at: start)

        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a disarm that fails is retried every second until it succeeds")
    func failedDisarmRetries() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.tick, at: start + 24)

        #expect(watchdog.handle(.disarmFailed, at: start + 24) == [])
        #expect(watchdog.nextDeadline == start + 24 + Watchdog.disarmRetry)
        #expect(watchdog.handle(.tick, at: start + 25) == [.disarm(.disarmRetry)])
        #expect(watchdog.handle(.tick, at: start + 30) == [])
    }

    @Test("an armed heartbeat stops a disarm retry: the app is back and re-applies")
    func heartbeatStopsDisarmRetry() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.tick, at: start + 24)
        _ = watchdog.handle(.disarmFailed, at: start + 24)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 24.5) == [])
        #expect(watchdog.handle(.tick, at: start + 25) == [])
    }

    /// Crashes the armed app and lets the relaunched one, under a new pid,
    /// heartbeat, `times` times, 30 s apart from `from`. Returns when the
    /// last crash happened and the pid of the app running now.
    func crashAndRecover(
        _ watchdog: inout Watchdog, times: Int, from: Uptime
    ) -> (time: Uptime, pid: Int32) {
        var time = from
        var pid = app
        for _ in 0..<times {
            time += 30
            #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: time) == [.relaunch(retry: false)])
            pid += 1
            _ = watchdog.handle(.heartbeat(armed: true, pid: pid), at: time + 3)
        }
        return (time, pid)
    }

    @Test("a 4th relaunch due within 5 minutes is a crash loop: it disarms instead")
    func crashLoopDisarms() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: third + 30) == [.disarm(.crashLoop)])
        #expect(watchdog.nextDeadline == nil)
        expectDropped(&watchdog, pid: pid, at: third + 30.5)
        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a hang that would be the 4th relaunch in 5 minutes kills the app, then disarms instead of relaunching")
    func crashLoopAfterHang() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.tick, at: third + 3 + 25) == [.kill(pid: pid)])
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: third + 29) == [.disarm(.crashLoop)])
    }

    @Test("relaunches more than 5 minutes apart aren't a crash loop")
    func spacedRelaunchesAreFine() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)

        // The first relaunch, at start + 30, has aged out by start + 331.
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: start + 331) == [.relaunch(retry: false)])
        #expect(third < start + 331)
    }

    @Test("a relaunch due exactly 5 minutes after the first relaunch isn't a crash loop")
    func crashLoopWindowEndsAtFiveMinutes() {
        var watchdog = watching()
        let (_, pid) = crashAndRecover(&watchdog, times: 3, from: start)

        // The first relaunch was at start + 30.
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: start + 330) == [.relaunch(retry: false)])
    }

    @Test("a relaunch due just inside 5 minutes of the first relaunch is a crash loop")
    func crashLoopWindowIncludesJustUnderFiveMinutes() {
        var watchdog = watching()
        let (_, pid) = crashAndRecover(&watchdog, times: 3, from: start)

        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: start + 329.9) == [.disarm(.crashLoop)])
    }

    @Test("after a crash loop, relaunching resumes only once the app heartbeats again on its own and the 5-minute window has aged")
    func crashLoopStopsUntilHeartbeatAndWindowAged() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)
        _ = watchdog.handle(.appExited(pid: pid, journalFound: true), at: third + 30)

        // The user launches it again, it arms, and crashes in the same window.
        #expect(watchdog.handle(.heartbeat(armed: true, pid: 6000), at: third + 40) == [])
        #expect(watchdog.handle(.appExited(pid: 6000, journalFound: true), at: third + 50) == [.disarm(.crashLoop)])
        // Once the window has passed, a crash is relaunched again.
        _ = watchdog.handle(.heartbeat(armed: true, pid: 6001), at: third + 400)
        #expect(watchdog.handle(.appExited(pid: 6001, journalFound: true), at: third + 410) == [.relaunch(retry: false)])
    }

    @Test("another process exiting is ignored")
    func otherProcessExitIgnored() {
        var watchdog = watching()

        #expect(watchdog.handle(.appExited(pid: 999, journalFound: true), at: start + 4) == [])
    }

    @Test("another process's heartbeat doesn't take over from the armed app, whose crash is still relaunched")
    func otherHeartbeatKeepsArmedApp() {
        var watchdog = watching()

        #expect(watchdog.handle(.heartbeat(armed: false, pid: 777), at: start + 5) == [])
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 8) == [.relaunch(retry: false)])
    }

    @Test("the armed app falling silent is killed even while another process keeps heartbeating")
    func otherHeartbeatDoesNotHideHang() {
        var watchdog = watching()

        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 10)
        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 20)

        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
    }

    @Test("once the armed app has exited, another process's heartbeat is heard")
    func heartbeatHeardAfterArmedAppExits() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 6) == [])
        #expect(watchdog.handle(.tick, at: start + 31) == [.kill(pid: 777)])
    }

    @Test("a late armed heartbeat from the crashed app changes nothing, and the relaunched app is heard")
    func staleArmedHeartbeatDropped() {
        var watchdog = relaunched(at: start + 4)
        let deadline = watchdog.nextDeadline

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 4.1) == [])
        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == deadline)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 6) == [])
        #expect(watchdog.appPID == 5151)
        #expect(watchdog.nextDeadline == start + 6 + Watchdog.missedHeartbeat)
    }

    @Test("a late disarmed heartbeat from the crashed app doesn't call off the grace, which still ends in a disarm")
    func staleDisarmedHeartbeatKeepsGrace() {
        var watchdog = relaunched(at: start + 4)
        let deadline = watchdog.nextDeadline

        #expect(watchdog.handle(.heartbeat(armed: false, pid: app), at: start + 4.1) == [])
        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == deadline)
        #expect(watchdog.handle(.tick, at: start + 4 + Watchdog.grace) == [.disarm(.relaunchGrace)])
    }

    @Test("a late heartbeat from a killed app seen exiting is dropped after the relaunch")
    func killedAppExitRecorded() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25.5)
        let deadline = watchdog.nextDeadline

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 26) == [])
        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == deadline)
        #expect(watchdog.handle(.tick, at: start + 25.5 + Watchdog.grace) == [.disarm(.relaunchGrace)])
    }

    @Test("a late heartbeat from an app the kill found gone is dropped after the relaunch")
    func killFoundExitRecorded() {
        var watchdog = watching()
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])
        // The kill found the pid gone, or no longer the app, and reports it
        // as the app's exit at once.
        #expect(watchdog.handle(.appExited(pid: app, journalFound: true), at: start + 25) == [.relaunch(retry: false)])
        let deadline = watchdog.nextDeadline

        #expect(watchdog.handle(.heartbeat(armed: false, pid: app), at: start + 25.2) == [])
        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == deadline)
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.grace) == [.disarm(.relaunchGrace)])
    }

    @Test("an app the kill found gone with its journal cleared quit normally: nothing is relaunched or disarmed")
    func killFoundQuitDoesNotRelaunch() {
        var watchdog = watching()
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])

        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 25) == [])
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.appPID == nil)
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.killWait) == [])
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.grace) == [])
    }

    @Test("a killed app seen exiting with its journal cleared quit normally: nothing is relaunched, and its late heartbeat is dropped")
    func killLandedQuitDoesNotRelaunch() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)

        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 26) == [])
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.appPID == nil)
        expectDropped(&watchdog, pid: app, at: start + 26.5)
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.killWait) == [])
        // The user launches the app again, and it's watched as usual.
        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 40) == [])
        #expect(watchdog.appPID == 5151)
    }

    @Test("a silent app killed on the journal's word that exits with its journal cleared quit normally: nothing is relaunched")
    func journalKillQuitDoesNotRelaunch() {
        var watchdog = heardDisarmed()
        _ = watchdog.handle(.tick, at: start + 25)
        #expect(watchdog.handle(.journalChecked(journalFound: true), at: start + 25) == [.kill(pid: app)])

        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 25.5) == [])
        #expect(watchdog.nextDeadline == nil)
        #expect(watchdog.appPID == nil)
    }

    @Test("a killed app's exit with its journal cleared spends no relaunch, so a later crash is still relaunched")
    func killQuitSpendsNoRelaunch() {
        var watchdog = watching()
        let (second, pid) = crashAndRecover(&watchdog, times: 2, from: start)
        #expect(watchdog.handle(.tick, at: second + 3 + 25) == [.kill(pid: pid)])
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: false), at: second + 28) == [])

        // The user launches it again and it crashes, inside the same 5 minutes.
        _ = watchdog.handle(.heartbeat(armed: true, pid: 6000), at: second + 40)
        #expect(watchdog.handle(.appExited(pid: 6000, journalFound: true), at: second + 50) == [.relaunch(retry: false)])
    }

    @Test("a kill wait that ends with no exit seen still relaunches, since the journal can't tell a quit from a hang then")
    func killWaitRelaunchesWithoutExit() {
        var watchdog = watching()
        #expect(watchdog.handle(.tick, at: start + 25) == [.kill(pid: app)])

        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.killWait) == [.relaunch(retry: false)])
        #expect(watchdog.appPID == nil)
        #expect(watchdog.nextDeadline == start + 25 + Watchdog.killWait + Watchdog.relaunchRetry)
        // A cleared-journal exit seen after the relaunch changes nothing.
        #expect(watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 27.5) == [])
        #expect(watchdog.nextDeadline == start + 25 + Watchdog.killWait + Watchdog.relaunchRetry)
    }

    @Test("one crash followed by a late heartbeat from it spends exactly one relaunch")
    func staleHeartbeatSpendsOneRelaunch() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 4.1)

        // The relaunched app is watched from its first heartbeat; nothing is
        // killed or relaunched while it keeps beating.
        for beat in 0...6 {
            let time = start + 6 + Uptime(beat) * 10
            #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: time) == [])
            #expect(watchdog.handle(.tick, at: time + 5) == [])
        }

        // Two more relaunches fit the budget; only the 4th crash is a loop.
        #expect(watchdog.handle(.appExited(pid: 5151, journalFound: true), at: start + 70) == [.relaunch(retry: false)])
        _ = watchdog.handle(.heartbeat(armed: true, pid: 5152), at: start + 72)
        #expect(watchdog.handle(.appExited(pid: 5152, journalFound: true), at: start + 80) == [.relaunch(retry: false)])
        _ = watchdog.handle(.heartbeat(armed: true, pid: 5153), at: start + 82)
        #expect(watchdog.handle(.appExited(pid: 5153, journalFound: true), at: start + 90) == [.disarm(.crashLoop)])
    }

    /// Sends a late heartbeat, armed and not, from `pid` and expects it to be
    /// dropped and change nothing: the same app pid and the same deadline.
    func expectDropped(_ watchdog: inout Watchdog, pid: Int32, at time: Uptime) {
        for armed in [true, false] {
            let appPID = watchdog.appPID, deadline = watchdog.nextDeadline
            #expect(watchdog.hear(armed: armed, pid: pid, at: time) == .dropped)
            #expect(watchdog.appPID == appPID)
            #expect(watchdog.nextDeadline == deadline)
        }
    }

    @Test("a late heartbeat from an app that quit doesn't start a watch")
    func staleHeartbeatAfterQuitDropped() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4)

        expectDropped(&watchdog, pid: app, at: start + 4.1)
        #expect(watchdog.nextDeadline == nil)
    }

    @Test("a late heartbeat from an app that crash-looped doesn't stop a disarm retry")
    func staleHeartbeatWhileRetryingDisarmDropped() {
        var watchdog = watching()
        let (third, pid) = crashAndRecover(&watchdog, times: 3, from: start)
        #expect(watchdog.handle(.appExited(pid: pid, journalFound: true), at: third + 30) == [.disarm(.crashLoop)])
        _ = watchdog.handle(.disarmFailed, at: third + 30)

        expectDropped(&watchdog, pid: pid, at: third + 30.5)
        #expect(watchdog.handle(.tick, at: third + 30 + Watchdog.disarmRetry) == [.disarm(.disarmRetry)])
    }

    @Test("a heartbeat from the pid of an app that quit is heard once a heartbeat interval has passed, so a reused pid isn't ignored")
    func reusedPIDAfterQuitHeard() {
        var watchdog = watching()
        _ = watchdog.handle(.appExited(pid: app, journalFound: false), at: start + 4)

        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 4 + Watchdog.heartbeatInterval) == [])
        #expect(watchdog.appPID == app)
        #expect(watchdog.nextDeadline == start + 4 + Watchdog.heartbeatInterval + Watchdog.missedHeartbeat)
    }

    @Test("a relaunched app that got the crashed app's pid is heard once a heartbeat interval has passed")
    func reusedPIDAfterRelaunchHeard() {
        var watchdog = relaunched(at: start + 4)

        expectDropped(&watchdog, pid: app, at: start + 4 + Watchdog.heartbeatInterval - 0.1)
        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 4 + Watchdog.heartbeatInterval) == [])
        #expect(watchdog.appPID == app)
        #expect(watchdog.handle(.tick, at: start + 4 + Watchdog.grace) == [])
    }

    @Test("an app relaunched after the kill wait is heard, and the killed app's late heartbeat is dropped")
    func killWaitRelaunchHearsNewApp() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)
        #expect(watchdog.handle(.tick, at: start + 25 + Watchdog.killWait) == [.relaunch(retry: false)])

        expectDropped(&watchdog, pid: app, at: start + 27.5)
        #expect(watchdog.handle(.heartbeat(armed: true, pid: 5151), at: start + 28) == [])
        #expect(watchdog.appPID == 5151)
    }

    @Test("a late disarmed heartbeat from an app killed without its exit being seen doesn't call off the grace")
    func killWaitRelaunchKeepsGrace() {
        var watchdog = watching()
        _ = watchdog.handle(.tick, at: start + 25)
        _ = watchdog.handle(.tick, at: start + 25 + Watchdog.killWait)

        #expect(watchdog.handle(.heartbeat(armed: false, pid: app), at: start + 27.5) == [])
        #expect(watchdog.handle(.tick, at: start + 27 + Watchdog.grace) == [.disarm(.relaunchGrace)])
    }

    @Test("another process exiting after a crash doesn't make the crashed app's late heartbeat count")
    func otherExitKeepsCrashedPIDLate() {
        var watchdog = relaunched(at: start + 4)

        #expect(watchdog.handle(.appExited(pid: 999, journalFound: true), at: start + 5) == [])
        expectDropped(&watchdog, pid: app, at: start + 6)
        #expect(watchdog.handle(.tick, at: start + 4 + Watchdog.grace) == [.disarm(.relaunchGrace)])
    }

    @Test("once another pid's heartbeat is heard, the crashed app's pid is an ordinary one again")
    func exitedPIDForgotten() {
        var watchdog = relaunched(at: start + 4)
        _ = watchdog.handle(.heartbeat(armed: false, pid: 5151), at: start + 6)

        // The pid is reused by a new launch of the app.
        #expect(watchdog.handle(.heartbeat(armed: true, pid: app), at: start + 8) == [])
        #expect(watchdog.appPID == app)
        #expect(watchdog.handle(.tick, at: start + 8 + Watchdog.missedHeartbeat) == [.kill(pid: app)])
    }

    @Test("a disarmed app can be replaced by another process's heartbeat")
    func disarmedAppReplaceable() {
        var watchdog = Watchdog(journalFound: false, at: start)
        _ = watchdog.handle(.heartbeat(armed: false, pid: app), at: start)

        _ = watchdog.handle(.heartbeat(armed: true, pid: 777), at: start + 1)

        #expect(watchdog.handle(.tick, at: start + 26) == [.kill(pid: 777)])
    }
}

/// Where the watchdog finds the app it relaunches: the bundle it ships in.
@Suite("Watchdog relaunch target")
struct WatchdogRelaunchTargetTests {
    @Test("the watchdog in Contents/MacOS relaunches the app bundle around it")
    func bundleAroundExecutable() {
        let executable = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleepWatchdog")

        #expect(WatchdogRunner.appBundle(containing: executable)?.path == "/Applications/WhoNeedsSleep.app")
    }

    let appExecutable = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

    @Test("the app executable in the watchdog's own bundle is the app")
    func ownAppIsApp() {
        let peer = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

        #expect(WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("a copy of the app from another bundle isn't, so it can't heartbeat or be killed")
    func otherCopyIsNotApp() {
        let peer = URL(fileURLWithPath: "/Users/someone/Build/Products/Debug/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

        #expect(!WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("the same path written differently is still the app")
    func standardizedPathIsApp() {
        let peer = URL(fileURLWithPath: "/Applications/./WhoNeedsSleep.app/Contents/MacOS/../MacOS/WhoNeedsSleep")

        #expect(WatchdogRunner.isApp(peer, appExecutable: appExecutable))
    }

    @Test("a process whose path can't be read, or a watchdog with no app, never matches")
    func unknownIsNotApp() {
        #expect(!WatchdogRunner.isApp(nil, appExecutable: appExecutable))
        #expect(!WatchdogRunner.isApp(appExecutable, appExecutable: nil))
    }

    @Test("a watchdog run from outside an app bundle has nothing to relaunch")
    func notInBundle() {
        let executable = URL(fileURLWithPath: "/usr/local/bin/WhoNeedsSleepWatchdog")

        #expect(WatchdogRunner.appBundle(containing: executable) == nil)
    }
}

/// The app executable the watchdog hears from and kills: the one the app
/// bundle's Info.plist names, read from a bundle on disk in a scratch
/// directory per test. Both executables exist, so a derivation that guesses
/// one from the bundle's name or layout is caught too. Why `Bundle` can't be
/// asked (inside the app, the watchdog's `Bundle.main` is the app's bundle
/// and names the watchdog as its executable) can't be reproduced in-process;
/// it was confirmed with a probe tool and is a hardware check.
@Suite("Watchdog's app executable")
struct WatchdogAppExecutableTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WatchdogAppExecutableTests-\(UUID().uuidString)", isDirectory: true)
    var bundle: URL { directory.appendingPathComponent("WhoNeedsSleep.app", isDirectory: true) }
    var watchdog: URL { bundle.appendingPathComponent("Contents/MacOS/WhoNeedsSleepWatchdog") }
    var app: URL { bundle.appendingPathComponent("Contents/MacOS/WhoNeedsSleep") }

    /// An app bundle holding the app's and the watchdog's executables and,
    /// if given, an Info.plist.
    func makeBundle(infoPlist: [String: String]?) throws {
        try FileManager.default.createDirectory(
            at: watchdog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: watchdog)
        try Data().write(to: app)
        if let infoPlist {
            try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
                .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        }
    }

    @Test("the app's executable is the one the Info.plist names")
    func namedByInfoPlist() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle)?.path == app.path)
    }

    @Test("the watchdog finds the app's executable from its own path, in the bundle it ships in")
    func fromWatchdogPath() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(forWatchdogAt: watchdog)?.path == app.path)
    }

    @Test("an Info.plist that names no executable gives no app, so nothing is heard from or killed")
    func noExecutableNamed() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }

    @Test("a bundle with no Info.plist gives no app")
    func noInfoPlist() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: nil)

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }

    @Test("an executable name that's a path gives no app")
    func pathAsName() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try makeBundle(infoPlist: ["CFBundleExecutable": "../MacOS/WhoNeedsSleep", "CFBundlePackageType": "APPL"])

        #expect(WatchdogRunner.appExecutable(inBundle: bundle) == nil)
    }
}

/// The watchdog's hold on its own lid-guard connection: reopened whenever
/// there's none or it went bad, so a lost connection can't block a disarm.
@Suite("Watchdog lid guard")
struct WatchdogLidGuardTests {
    /// Hands out `guards` in turn, then nil, counting the opens.
    final class Opener: @unchecked Sendable {
        var guards: [FakeLidGuard?]
        var opens = 0

        init(_ guards: [FakeLidGuard?]) {
            self.guards = guards
        }

        func open() -> (any LidGuard)? {
            opens += 1
            return guards.isEmpty ? nil : guards.removeFirst()
        }
    }

    @Test("a guard that lost its connection is reopened before disarming")
    func lostConnectionReopens() {
        let first = CallLog(), second = CallLog()
        let dead = FakeLidGuard(first)
        let opener = Opener([dead, FakeLidGuard(second)])
        let holder = WatchdogLidGuard(open: opener.open)
        dead.health = .cannotConfirm(.connectionLost)

        #expect(holder.disarm())
        #expect(first.entries == [])
        #expect(second.entries == ["disarm"])
    }

    @Test("a reopen that fails keeps the old guard and still tries it")
    func failedReopenKeepsOldGuard() {
        let calls = CallLog()
        let dead = FakeLidGuard(calls)
        let holder = WatchdogLidGuard(open: Opener([dead]).open)
        dead.health = .cannotConfirm(.connectionLost)
        dead.failsDisarm = true

        #expect(!holder.disarm())
        #expect(calls.entries == ["disarm"])
    }

    @Test("a guard that couldn't open at start is opened later, so the watchdog can disarm again")
    func missingGuardOpensLater() {
        let calls = CallLog()
        let opener = Opener([nil, FakeLidGuard(calls)])
        let holder = WatchdogLidGuard(open: opener.open)

        #expect(holder.canDisarm)
        #expect(opener.opens == 2)
    }

    @Test("no guard at all can't disarm")
    func noGuard() {
        let holder = WatchdogLidGuard(open: Opener([]).open)

        #expect(!holder.canDisarm)
        #expect(!holder.disarm())
    }

    @Test("a healthy guard is kept, not reopened")
    func healthyGuardKept() {
        let opener = Opener([FakeLidGuard(CallLog())])
        let holder = WatchdogLidGuard(open: opener.open)

        #expect(holder.canDisarm)
        #expect(holder.disarm())
        #expect(opener.opens == 1)
    }
}
