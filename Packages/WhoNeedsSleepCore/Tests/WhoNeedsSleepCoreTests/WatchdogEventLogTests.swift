import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The watchdog's kills, relaunches and disarms in its event log (#85).
@Suite("Watchdog event log")
struct WatchdogEventLogTests {
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    func text(_ event: LogEvent) -> String {
        String(EventLogFormat.line(event, at: at).dropFirst("2027-01-15T08:00:00.000Z ".count).dropLast())
    }

    @Test("a kill says what came of it")
    func kills() {
        #expect(text(.appKill(pid: 42, .killed)) == "no heartbeat from the app (pid 42): killed it")
        #expect(text(.appKill(pid: 42, .notTheApp)) == "no heartbeat from the app (pid 42): it had already exited")
        #expect(text(.appKill(pid: 42, .alreadyGone)) == "no heartbeat from the app (pid 42): it had already exited")
        #expect(
            text(.appKill(pid: 42, .failed(errno: EPERM))) == "no heartbeat from the app (pid 42): couldn't kill it, errno 1")
    }

    @Test("a relaunch and its retry read differently")
    func relaunches() {
        #expect(text(.relaunch(retry: false)) == "relaunching the app")
        #expect(text(.relaunch(retry: true)) == "relaunching the app once more: no heartbeat 10 s after the first relaunch")
    }

    @Test("a disarm is an event with its cause", arguments: Watchdog.DisarmCause.allCases)
    func disarms(cause: Watchdog.DisarmCause) throws {
        let event = try #require(LogEvent.watchdogDisarm(cause, cleared: true))

        #expect(text(event) == WatchdogRunner.disarmedLine(cause))
    }

    @Test("a failed clear is one event, not one for each retry a second later")
    func failedClear() throws {
        let first = try #require(LogEvent.watchdogDisarm(.crashLoop, cleared: false))

        #expect(text(first) == "couldn't clear the lid-sleep flag after a crash loop; retrying")
        #expect(LogEvent.watchdogDisarm(.disarmRetry, cleared: false) == nil)
    }
}
