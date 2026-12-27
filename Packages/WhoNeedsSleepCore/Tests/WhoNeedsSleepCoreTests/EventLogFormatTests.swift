import Foundation
import Testing
import WhoNeedsSleepCore

/// The event log's entries (#85): one line each, UTC, with nothing private.
@Suite("Event log entries")
struct EventLogFormatTests {
    /// 2027-01-15T08:00:00Z.
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    func line(_ event: LogEvent) -> String {
        EventLogFormat.line(event, at: at)
    }

    @Test("an entry is one line: the time in UTC to the millisecond, then what happened")
    func launchLine() {
        #expect(
            EventLogFormat.line(.launched(version: "0.1.0", build: "1", pid: 4242), at: at + 0.25)
                == "2027-01-15T08:00:00.250Z launched: version 0.1.0 (1), pid 4242\n")
    }

    @Test("armed names a built-in agent, without its pid")
    func armedForAgent() {
        #expect(
            line(.armed(.agent(name: "Claude Code", pid: 48962)))
                == "2027-01-15T08:00:00.000Z armed: Claude Code is busy\n")
    }

    @Test("an agent added by hand isn't named, since its name is the user's own text")
    func customAgentNotNamed() {
        let armed = line(.armed(.agent(name: "/Users/someone/secret-client/agent", pid: 7)))

        #expect(armed == "2027-01-15T08:00:00.000Z armed: an agent added by hand is busy\n")
    }

    @Test("a disarm that holds agents off counts them, without their names")
    func heldOffAgentsNotNamed() {
        #expect(
            line(.disarmed(.userDisarmedHoldingOff(agents: ["Codex", "secret-client"])))
                == "2027-01-15T08:00:00.000Z disarmed: you disarmed, holding off 2 busy agents\n")
        #expect(
            line(.disarmed(.userDisarmedHoldingOff(agents: ["Codex"])))
                == "2027-01-15T08:00:00.000Z disarmed: you disarmed, holding off 1 busy agent\n")
    }

    @Test("an override's end is in UTC too, not the Mac's own clock time")
    func overrideTimesInUTC() {
        #expect(
            line(.armed(.manualOverride(until: at + 3600)))
                == "2027-01-15T08:00:00.000Z armed: manual override until 2027-01-15T09:00:00.000Z\n")
        #expect(
            line(.disarmed(.overrideExpired(at: at)))
                == "2027-01-15T08:00:00.000Z disarmed: manual override ended at 2027-01-15T08:00:00.000Z\n")
    }

    @Test("the lid's state at launch reads apart from the lid moving")
    func lidAtLaunch() {
        #expect(line(.lidAtLaunch(closed: true)) == "2027-01-15T08:00:00.000Z lid closed at launch\n")
        #expect(line(.lidAtLaunch(closed: false)) == "2027-01-15T08:00:00.000Z lid open at launch\n")
        #expect(line(.lidAtLaunch(closed: nil)) == "2027-01-15T08:00:00.000Z lid state at launch can't be read\n")
    }

    @Test("a failed relaunch gives the error's domain and code")
    func relaunchFailure() {
        #expect(
            line(.relaunchFailed(domain: "NSCocoaErrorDomain", code: 256))
                == "2027-01-15T08:00:00.000Z couldn't relaunch the app: NSCocoaErrorDomain 256\n")
    }

    @Test("a slow reading of the watchdog's registration, and a late heartbeat, say how long")
    func slowReading() {
        #expect(
            line(.registrationReadSlow(after: 5.05))
                == "2027-01-15T08:00:00.000Z still reading the watchdog's registration after 5 s\n")
        #expect(
            line(.registrationReadFinished(after: 42.4))
                == "2027-01-15T08:00:00.000Z reading the watchdog's registration took 42 s\n")
        #expect(
            line(.heartbeatLate(after: 18.2))
                == "2027-01-15T08:00:00.000Z heartbeat round late: 18 s after the one before\n")
    }

    @Test("a slow reading of the running processes says how long, and the limit passing says what it means")
    func slowAgentReading() {
        #expect(
            line(.agentReadSlow(after: 6.02))
                == "2027-01-15T08:00:00.000Z still reading the running processes after 6 s\n")
        #expect(
            line(.agentReadFinished(after: 42.4))
                == "2027-01-15T08:00:00.000Z reading the running processes took 42 s\n")
        #expect(
            line(.agentReadLimitPassed)
                == "2027-01-15T08:00:00.000Z no reading of the running processes has finished for 2 min; "
                + "can't read which agents are running\n")
    }

    @Test("text with a line break still makes one line")
    func oneLine() {
        #expect(
            line(.relaunchFailed(domain: "a\nb\r\nc", code: 1))
                == "2027-01-15T08:00:00.000Z couldn't relaunch the app: a b c 1\n")
    }
}
