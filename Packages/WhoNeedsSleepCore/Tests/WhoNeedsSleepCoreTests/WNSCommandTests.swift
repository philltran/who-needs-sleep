import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// `wns` commands against a fake app endpoint: what each command asks the
/// app, and what it prints and exits with.
@Suite("wns commands")
struct WNSCommandTests {
    let end = Date(timeIntervalSince1970: 1_763_222_400)

    var disarmed: AppStatus {
        AppStatus(armed: false, reason: "no watched agent is busy")
    }

    func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("status --json asks for the status and prints every documented key, null where unknown")
    func statusJSON() throws {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(["status", "--json"], endpoint: app)

        #expect(app.requests == [.status])
        #expect(outcome.exitCode == 0)
        #expect(outcome.errors == "")
        let printed = try json(outcome.output)
        #expect(
            Set(printed.keys)
                == [
                    "armed", "reason", "agent", "override", "endsAt", "lid", "deskMode", "battery", "thermal",
                    "network", "flagCleared", "warnings", "indicator", "heldOffAgents",
                ])
        #expect(printed["armed"] as? Bool == false)
        #expect(printed["deskMode"] as? Bool == false)
        #expect(printed["indicator"] as? String == "disarmed")
        #expect(printed["flagCleared"] as? Bool == true)
        #expect(printed["reason"] as? String == "no watched agent is busy")
        for key in ["agent", "override", "endsAt", "lid", "battery", "thermal", "network"] {
            #expect(printed[key] is NSNull, "\(key)")
        }
        #expect(printed["warnings"] as? [String] == [])
        #expect(printed["heldOffAgents"] as? [Any] != nil)
        #expect((printed["heldOffAgents"] as? [Any])?.isEmpty == true)
    }

    @Test("status --json lists the processes a disarm holds off, by name and pid")
    func statusJSONHeldOffAgents() throws {
        let status = AppStatus(
            state: .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code", "Claude Code"])), override: nil,
            lidClosed: false,
            heldOff: [
                BusyAgent(name: "Claude Code", pid: 48962), BusyAgent(name: "Claude Code", pid: 50000),
            ])
        let app = FakeApp(replying: .status(status))

        let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)

        #expect(
            printed["heldOffAgents"] as? [[String: AnyHashable]] == [
                ["name": "Claude Code", "pid": 48962], ["name": "Claude Code", "pid": 50000],
            ])
        #expect(printed["reason"] as? String == "you disarmed; holding off Claude Code until they're idle or the lid opens")
    }

    @Test("status mentions the held-off processes for a person, even while armed for another")
    func statusHumanHeldOff() {
        let status = AppStatus(
            state: .armed(.agent(name: "Codex", pid: 81000)), override: nil, lidClosed: false,
            heldOff: [BusyAgent(name: "Claude Code", pid: 48962)])

        #expect(
            WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(status))).output == """
                Armed: closing the lid won't sleep the Mac.
                Reason: agent-armed: Codex (81000)
                Ends: when Codex is no longer busy
                Holding off: Claude Code (48962), until it's idle or the lid opens
                Lid: open
                Battery: unknown
                Thermal: unknown
                Network: unknown

                """)
    }

    @Test("a status from an app that sends no held-off key reads as nothing held off")
    func statusWithoutHeldOffKey() throws {
        let encoded = try JSONEncoder().encode(disarmed)
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["heldOffAgents"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(AppStatus.self, from: data)

        #expect(decoded.heldOffAgents == [])
        #expect(decoded == disarmed)
    }

    @Test("status --json prints the agent, the override behind it, its end and the lid")
    func statusJSONFilledIn() throws {
        let app = FakeApp(
            replying: .status(
                AppStatus(
                    armed: true, reason: "agent-armed: Claude Code (48962)",
                    agent: .init(name: "Claude Code", pid: 48962), override: .init(until: end), lid: .closed,
                    warnings: ["the display couldn't be turned off with the lid closed"])))

        let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)

        #expect(printed["armed"] as? Bool == true)
        #expect(printed["flagCleared"] as? Bool == false)
        #expect(printed["agent"] as? [String: AnyHashable] == ["name": "Claude Code", "pid": 48962])
        #expect(printed["override"] as? [String: AnyHashable] == ["until": "2025-11-15T16:00:00Z"])
        #expect(printed["endsAt"] is NSNull)
        #expect(printed["lid"] as? String == "closed")
        #expect(printed["warnings"] as? [String] == ["the display couldn't be turned off with the lid closed"])
    }

    @Test("status --json's indicator is the look's name, one of six pinned names")
    func statusJSONIndicator() throws {
        #expect(
            MenuBarIndicator.Look.allCases.map(\.rawValue) == [
                "agentArmed", "manualOverride", "disarmed", "starting", "warningWillSleep", "warningMayNotSleep",
            ])
        for look in MenuBarIndicator.Look.allCases {
            let app = FakeApp(replying: .status(AppStatus(armed: false, reason: "you disarmed", indicator: look)))

            let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)

            #expect(printed["indicator"] as? String == look.rawValue)
        }
    }

    @Test("the human status's headline follows the indicator, so a flag not confirmed cleared never reads as sleeping")
    func statusHumanHeadlineFollowsIndicator() {
        let status = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: false, watchedAgentsUnreadable: true,
            starting: true)

        #expect(status.indicator == .warningMayNotSleep)
        #expect(
            WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(status))).output == """
                Disarmed: closing the lid may not sleep the Mac.
                Reason: still starting up
                Lid-sleep flag: not confirmed cleared yet (starting up)
                Lid: open
                Battery: unknown
                Thermal: unknown
                Network: unknown
                Warning: still starting up; state not confirmed yet
                Warning: the watched-agent setting can't be read, so no agent is watched

                """)
    }

    @Test("an override until the user turns it off prints a null end")
    func statusJSONUntilTurnedOff() throws {
        let app = FakeApp(
            replying: .status(
                AppStatus(armed: true, reason: "manual override until you turn it off", override: .init(until: nil))))

        let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)

        #expect(printed["override"] as? [String: AnyHashable] == ["until": NSNull()])
    }

    @Test("status prints the state for a person, with unknown for what can't be read yet")
    func statusHuman() {
        let app = FakeApp(
            replying: .status(
                AppStatus(
                    armed: true, reason: "manual override until \(end.clockTime)", override: .init(until: end),
                    endsAt: end, lid: .open)))

        let outcome = WNSCommandLine.run(["status"], endpoint: app)

        #expect(app.requests == [.status])
        #expect(outcome.exitCode == 0)
        #expect(
            outcome.output == """
                Armed: closing the lid won't sleep the Mac.
                Reason: manual override until \(end.clockTime)
                Ends: \(end.clockTime)
                Lid: open
                Battery: unknown
                Thermal: unknown
                Network: unknown

                """)
    }

    @Test("status --json fills in the battery and the thermal state from the safety rules' readings, keeping every key")
    func statusJSONBatteryAndThermal() throws {
        let status = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: true,
            power: PowerReading(onAC: false, batteryPercent: 64), thermal: .fair)
        let app = FakeApp(replying: .status(status))

        let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)

        #expect(printed.count == 14)
        #expect(printed["battery"] as? [String: AnyHashable] == ["percent": 64, "onAC": false])
        #expect(printed["thermal"] as? String == "fair")
        #expect(printed["network"] is NSNull)
    }

    @Test("an unreadable battery or thermal state stays null in --json and unknown for a person")
    func statusUnreadableReadings() throws {
        let status = AppStatus(state: .disarmed(.powerUnreadable), override: nil, lidClosed: true, power: nil, thermal: nil)
        let app = FakeApp(replying: .status(status))

        let printed = try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)
        let human = WNSCommandLine.run(["status"], endpoint: app).output

        #expect(printed["battery"] is NSNull)
        #expect(printed["thermal"] is NSNull)
        #expect(human.contains("Battery: unknown\nThermal: unknown\nNetwork: unknown\n"))
    }

    @Test("status prints the battery's charge and power source, and the thermal state, for a person")
    func statusHumanBatteryAndThermal() {
        for (power, line) in [
            (PowerReading(onAC: true, batteryPercent: 80), "Battery: 80%, on AC"),
            (PowerReading(onAC: false, batteryPercent: 64), "Battery: 64%, on battery"),
        ] {
            let status = AppStatus(
                state: .disarmed(.noBusyAgent), override: nil, lidClosed: false, power: power, thermal: .serious)

            let output = WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(status))).output

            #expect(output.contains("Lid: open\n\(line)\nThermal: serious\nNetwork: unknown\n"), "\(line)")
        }
    }

    @Test("the battery and thermal state survive the socket's JSON")
    func batteryAndThermalRoundTrip() throws {
        let status = AppStatus(
            state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: true,
            power: PowerReading(onAC: false, batteryPercent: 64), thermal: .critical)

        let data = try JSONEncoder().encode(CLIResponse.status(status))
        let decoded = try JSONDecoder().decode(CLIResponse.self, from: data)

        #expect(decoded == .status(status))
    }

    @Test("status names what ends an agent's arming, the override behind it, and every warning")
    func statusHumanAgentArmed() {
        let app = FakeApp(
            replying: .status(
                AppStatus(
                    armed: true, reason: "agent-armed: Claude Code (48962)",
                    agent: .init(name: "Claude Code", pid: 48962), override: .init(until: nil),
                    warnings: ["still starting up; state not confirmed yet"])))

        let outcome = WNSCommandLine.run(["status"], endpoint: app)

        #expect(
            outcome.output == """
                Armed: closing the lid won't sleep the Mac.
                Reason: agent-armed: Claude Code (48962)
                Ends: when Claude Code is no longer busy
                Then: manual override until you turn it off
                Lid: unknown
                Battery: unknown
                Thermal: unknown
                Network: unknown
                Warning: still starting up; state not confirmed yet

                """)
    }

    @Test("status when disarmed says the lid sleeps the Mac, with no end")
    func statusHumanDisarmed() {
        let outcome = WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(disarmed)))

        #expect(
            outcome.output == """
                Disarmed: closing the lid sleeps the Mac.
                Reason: no watched agent is busy
                Lid: unknown
                Battery: unknown
                Thermal: unknown
                Network: unknown

                """)
    }

    @Test("an override until the user turns it off ends when they do")
    func statusHumanUntilTurnedOff() {
        let app = FakeApp(
            replying: .status(
                AppStatus(armed: true, reason: "manual override until you turn it off", override: .init(until: nil))))

        let outcome = WNSCommandLine.run(["status"], endpoint: app)

        #expect(outcome.output.contains("\nEnds: when you turn it off\n"))
        #expect(!outcome.output.contains("Then:"))
    }

    @Test(
        "arm --for asks for an override of that many hours and minutes",
        arguments: [
            (["arm", "--for", "2h"], 7200), (["arm", "--for", "90m"], 5400), (["arm", "--for", "1h30m"], 5400),
            (["arm", "--for", "45m"], 2700), (["arm", "--for", "24h"], 86400), (["arm", "--for=1m"], 60),
            (["arm", "--for", "0h5m"], 300),
        ] as [([String], TimeInterval)])
    func armFor(arguments: [String], seconds: TimeInterval) {
        let armed = AppStatus(armed: true, reason: "manual override until \(end.clockTime)", override: .init(until: end))
        let app = FakeApp(replying: .status(armed))

        let outcome = WNSCommandLine.run(arguments, endpoint: app)

        #expect(app.requests == [.arm(seconds: seconds)])
        #expect(outcome == WNSOutcome(exitCode: 0, output: "Armed: manual override until \(end.clockTime).\n"))
    }

    @Test("a bare arm asks for an override until the user turns it off")
    func armUntilTurnedOff() {
        let app = FakeApp(
            replying: .status(
                AppStatus(armed: true, reason: "manual override until you turn it off", override: .init(until: nil))))

        let outcome = WNSCommandLine.run(["arm"], endpoint: app)

        #expect(app.requests == [.arm(seconds: nil)])
        #expect(outcome == WNSOutcome(exitCode: 0, output: "Armed: manual override until you turn it off.\n"))
    }

    @Test("arm under a busy agent says the override takes over after it")
    func armBehindAgent() {
        let app = FakeApp(
            replying: .status(
                AppStatus(
                    armed: true, reason: "agent-armed: Claude Code (48962)",
                    agent: .init(name: "Claude Code", pid: 48962), override: .init(until: end))))

        let outcome = WNSCommandLine.run(["arm", "--for", "2h"], endpoint: app)

        #expect(
            outcome.output == """
                Armed: agent-armed: Claude Code (48962).
                Then: manual override until \(end.clockTime).

                """)
        #expect(outcome.exitCode == 0)
    }

    @Test("arm that leaves the Mac disarmed says why, that the override stays set, and exits non-zero")
    func armRefusedByPolicy() {
        let app = FakeApp(
            replying: .status(
                AppStatus(armed: false, reason: "the watchdog isn't responding", override: .init(until: end))))

        let outcome = WNSCommandLine.run(["arm", "--for", "2h"], endpoint: app)

        #expect(
            outcome
                == WNSOutcome(
                    exitCode: 1,
                    errors:
                        "wns: not armed yet: the watchdog isn't responding; the override stays set and arms when that clears\n"
                ))
    }

    @Test("arm that the app couldn't take at all says only why")
    func armWithoutOverride() {
        let app = FakeApp(
            replying: .status(
                AppStatus(armed: false, reason: "can't keep the lid guard armed: can't reach macOS power management")))

        let outcome = WNSCommandLine.run(["arm"], endpoint: app)

        #expect(
            outcome
                == WNSOutcome(
                    exitCode: 1,
                    errors: "wns: not armed: can't keep the lid guard armed: can't reach macOS power management\n"))
    }

    @Test("status while disarmed shows an override that's set but waiting to arm")
    func statusPendingOverride() {
        let timed = FakeApp(
            replying: .status(
                AppStatus(armed: false, reason: "the watchdog isn't responding", override: .init(until: end))))
        let untilOff = FakeApp(
            replying: .status(
                AppStatus(armed: false, reason: "the watchdog isn't responding", override: .init(until: nil))))

        #expect(
            WNSCommandLine.run(["status"], endpoint: timed).output.hasPrefix(
                """
                Disarmed: closing the lid sleeps the Mac.
                Reason: the watchdog isn't responding
                Override: pending until \(end.clockTime)
                Lid: unknown

                """))
        #expect(
            WNSCommandLine.run(["status"], endpoint: untilOff).output.contains(
                "\nOverride: pending until you turn it off\n"))
    }

    @Test("disarm that couldn't clear the lid-sleep flag exits non-zero, saying so")
    func disarmFlagNotCleared() {
        let app = FakeApp(replying: .status(AppStatus(armed: false, reason: "you disarmed", flagCleared: false)))

        let outcome = WNSCommandLine.run(["disarm"], endpoint: app)

        #expect(outcome == WNSOutcome(exitCode: 1, errors: "wns: couldn't clear the lid-sleep flag; retrying\n"))
    }

    @Test("disarm before the app has confirmed the flag is cleared exits non-zero, saying why")
    func disarmFlagUnconfirmed() {
        let starting = AppStatus(
            state: .disarmed(.userDisarmed), override: nil, lidClosed: nil, starting: true)

        #expect(
            WNSCommandLine.run(["disarm"], endpoint: FakeApp(replying: .status(starting)))
                == WNSOutcome(
                    exitCode: 1,
                    errors: "wns: can't confirm the lid-sleep flag is cleared yet: still starting up\n"
                        + "wns: warning: still starting up; state not confirmed yet\n"))
    }

    @Test("status says why the flag isn't confirmed cleared")
    func statusFlagUnconfirmed() {
        let starting = AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true)
        let noConnection = AppStatus(
            state: .disarmed(.guardCannotConfirm(.connectionLost)), override: nil, lidClosed: nil, disarmFailed: true)

        #expect(starting.humanReadable.contains("\nLid-sleep flag: not confirmed cleared yet (starting up)\n"))
        #expect(noConnection.humanReadable.contains("\nLid-sleep flag: may still be set (retrying)\n"))
    }

    @Test("the headline says the lid may not sleep the Mac unless the flag is confirmed cleared, and follows the menu's sentence")
    func statusHumanHeadlineMatchesMenu() {
        let noConnection = AppStatus(
            state: .disarmed(.guardCannotConfirm(.connectionLost)), override: nil, lidClosed: nil, disarmFailed: true)
        let cleared = AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil)
        let armedAgent = AppStatus(
            state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: nil)
        let armedOverride = AppStatus(state: .armed(.manualOverride(until: nil)), override: nil, lidClosed: nil)
        let starting = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true)
        let armedWithWarning = AppStatus(
            state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: nil, displayStayedOn: true)

        #expect(noConnection.humanReadable.hasPrefix("Disarmed: closing the lid may not sleep the Mac.\n"))
        #expect(noConnection.indicator == .warningMayNotSleep)
        #expect(cleared.humanReadable.hasPrefix("Disarmed: closing the lid sleeps the Mac.\n"))
        #expect(starting.humanReadable.hasPrefix("Disarmed: whether closing the lid sleeps the Mac isn't confirmed yet.\n"))
        #expect(armedAgent.humanReadable.hasPrefix("Armed: closing the lid won't sleep the Mac.\n"))
        #expect(armedOverride.humanReadable.hasPrefix("Armed: closing the lid won't sleep the Mac.\n"))
        #expect(armedWithWarning.humanReadable.hasPrefix("Armed: closing the lid may not sleep the Mac.\n"))
    }

    @Test("a disarmed status whose flag isn't confirmed cleared defaults to a may-not-sleep look, and an explicit look wins")
    func memberwiseIndicatorDefaultFailsClosed() {
        let unconfirmed = AppStatus(armed: false, reason: "you disarmed", flagCleared: false)
        let explicit = AppStatus(armed: false, reason: "you disarmed", flagCleared: false, indicator: .starting)

        #expect(unconfirmed.indicator == .warningMayNotSleep)
        #expect(explicit.indicator == .starting)
        #expect(AppStatus(armed: false, reason: "you disarmed").indicator == .disarmed)
    }

    @Test("status prints the desk-mode line straight after the lid when in desk mode, and no such line otherwise")
    func statusHumanDeskMode() {
        let line = "Desk mode: macOS keeps the Mac awake with the lid closed, on power with an external display"
        let deskMode = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: true, deskMode: true, power: PowerReading(onAC: true, batteryPercent: 80))
        let notDeskMode = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: true, deskMode: false, power: PowerReading(onAC: true, batteryPercent: 80))

        #expect(
            WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(deskMode))).output == """
                Disarmed: closing the lid sleeps the Mac.
                Reason: no watched agent is busy
                Lid: closed
                \(line)
                Battery: 80%, on AC
                Thermal: unknown
                Network: unknown

                """)
        #expect(!WNSCommandLine.run(["status"], endpoint: FakeApp(replying: .status(notDeskMode))).output.contains("Desk mode:"))
    }

    @Test("status shows a lid-sleep flag that may still be set, in both forms")
    func statusFlagNotCleared() throws {
        let app = FakeApp(replying: .status(AppStatus(armed: false, reason: "you disarmed", flagCleared: false)))

        #expect(
            WNSCommandLine.run(["status"], endpoint: app).output.hasPrefix(
                """
                Disarmed: closing the lid may not sleep the Mac.
                Reason: you disarmed
                Lid-sleep flag: may still be set (retrying)
                Lid: unknown

                """))
        #expect(try json(WNSCommandLine.run(["status", "--json"], endpoint: app).output)["flagCleared"] as? Bool == false)
    }

    @Test(
        "a duration that isn't positive hours and minutes, at most 24h, is a usage error and asks nothing",
        arguments: [
            ["arm", "--for", "2"], ["arm", "--for", "2x"], ["arm", "--for", "h"], ["arm", "--for", "2H"],
            ["arm", "--for", "1m2h"], ["arm", "--for", "1.5h"], ["arm", "--for", "-1h"], ["arm", "--for", " 2h"],
            ["arm", "--for", ""], ["arm", "--for=2s"],
        ])
    func badDuration(arguments: [String]) {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(arguments, endpoint: app)

        #expect(app.requests == [])
        #expect(outcome.exitCode == 2)
        #expect(outcome.output == "")
        #expect(
            outcome.errors
                == "wns: \"\(arguments.last!.replacingOccurrences(of: "--for=", with: ""))\" isn't a duration; use hours and minutes, such as 2h, 90m or 1h30m\n"
        )
    }

    @Test("a zero duration is a usage error")
    func zeroDuration() {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(["arm", "--for", "0h0m"], endpoint: app)

        #expect(app.requests == [])
        #expect(outcome == WNSOutcome(exitCode: 2, errors: "wns: the duration must be longer than 0m\n"))
    }

    @Test("a duration over 24h is a usage error", arguments: ["25h", "24h1m", "1441m", "99999999999999999999h"])
    func tooLong(duration: String) {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(["arm", "--for", duration], endpoint: app)

        #expect(app.requests == [])
        #expect(outcome == WNSOutcome(exitCode: 2, errors: "wns: the duration can be at most 24h\n"))
    }

    @Test("--for with no duration is a usage error")
    func forWithoutDuration() {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(["arm", "--for"], endpoint: app)

        #expect(app.requests == [])
        #expect(outcome == WNSOutcome(exitCode: 2, errors: "wns: --for needs a duration, such as 2h\n"))
    }

    @Test("disarm asks the app to disarm and says why it's now disarmed")
    func disarm() {
        let app = FakeApp(replying: .status(AppStatus(armed: false, reason: "you disarmed")))

        let outcome = WNSCommandLine.run(["disarm"], endpoint: app)

        #expect(app.requests == [.disarm])
        #expect(outcome == WNSOutcome(exitCode: 0, output: "Disarmed: you disarmed.\n"))
    }

    @Test("disarm that leaves the Mac armed exits non-zero")
    func disarmStillArmed() {
        let app = FakeApp(replying: .status(AppStatus(armed: true, reason: "agent-armed: Claude Code (48962)")))

        let outcome = WNSCommandLine.run(["disarm"], endpoint: app)

        #expect(outcome == WNSOutcome(exitCode: 1, errors: "wns: still armed: agent-armed: Claude Code (48962)\n"))
    }

    @Test("arm and disarm pass on the menu's warnings on stderr")
    func armAndDisarmWarn() {
        let warning = "the display couldn't be turned off with the lid closed"
        let app = FakeApp(replying: .status(AppStatus(armed: false, reason: "you disarmed", warnings: [warning])))

        let outcome = WNSCommandLine.run(["disarm"], endpoint: app)

        #expect(
            outcome
                == WNSOutcome(exitCode: 0, output: "Disarmed: you disarmed.\n", errors: "wns: warning: \(warning)\n"))
    }

    @Test(
        "every command says clearly that the app isn't running, and exits non-zero",
        arguments: [["status"], ["status", "--json"], ["arm"], ["arm", "--for", "2h"], ["disarm"], ["log"], ["log", "--json"]])
    func notRunning(arguments: [String]) {
        let app = FakeApp(failing: .notRunning(socketPath: "/tmp/nobody/wns.sock"))

        let outcome = WNSCommandLine.run(arguments, endpoint: app)

        #expect(app.requests.count == 1)
        #expect(
            outcome
                == WNSOutcome(
                    exitCode: 1,
                    errors: "wns: who-needs-sleep isn't running (nothing is listening at /tmp/nobody/wns.sock); open the app and try again\n"
                ))
    }

    @Test(
        "an app that doesn't answer, answers garbage or refuses exits non-zero, saying so",
        arguments: [
            (FakeApp(failing: .noAnswer), "wns: who-needs-sleep didn't answer in time\n"),
            (FakeApp(failing: .brokenAnswer), "wns: who-needs-sleep's answer couldn't be read\n"),
            (FakeApp(replying: .refused("not today")), "wns: who-needs-sleep refused: not today\n"),
        ])
    func failedAnswers(app: FakeApp, errors: String) {
        #expect(WNSCommandLine.run(["status"], endpoint: app) == WNSOutcome(exitCode: 1, errors: errors))
    }

    /// A lid-closed session in the log, with every field filled in.
    var loggedSession: SessionHistory.Entry {
        SessionHistory.Entry(
            start: end, end: end + 7202, armingReason: "agent-armed: Claude Code (48962)",
            disarmReason: "on battery for 2 h with the lid closed (battery cap)", disarmedAt: end + 7202,
            sleptAt: end + 7260, appStopped: false, batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
            networkEvents: [NetworkEvent(kind: .wentOffline, at: end + 600)], deskMode: false)
    }

    @Test("log --json asks for the history and prints every session's documented keys, null where unknown")
    func logJSON() throws {
        let unknown = SessionHistory.Entry(
            start: end + 10_000, end: end + 10_300, armingReason: nil, disarmReason: nil, disarmedAt: nil,
            sleptAt: nil, appStopped: true, batteryAtStart: nil, batteryAtEnd: nil, peakThermal: nil,
            networkEvents: [], deskMode: true)
        let app = FakeApp(replying: .log(SessionHistory(sessions: [unknown, loggedSession])))

        let outcome = WNSCommandLine.run(["log", "--json"], endpoint: app)

        #expect(app.requests == [.log])
        #expect(outcome.exitCode == 0)
        #expect(outcome.errors == "")
        let printed = try json(outcome.output)
        #expect(Set(printed.keys) == ["sessions"])
        let sessions = try #require(printed["sessions"] as? [[String: Any]])
        #expect(sessions.count == 2)
        let keys: Set = [
            "start", "end", "armingReason", "disarmReason", "disarmedAt", "sleptAt", "appStopped", "batteryAtStart",
            "batteryAtEnd", "batteryUsed", "peakThermal", "networkEvents", "networkEventsDropped", "deskMode",
        ]
        #expect(sessions.map { Set($0.keys) } == [keys, keys])
        for key in ["armingReason", "disarmReason", "disarmedAt", "sleptAt", "batteryAtStart", "batteryAtEnd",
            "batteryUsed", "peakThermal"]
        {
            #expect(sessions[0][key] is NSNull, "\(key)")
        }
        #expect(sessions[0]["networkEventsDropped"] as? Int == 0)
        #expect(sessions[0]["appStopped"] as? Bool == true)
        #expect(sessions[0]["deskMode"] as? Bool == true)
        #expect(sessions[1]["start"] as? String == "2025-11-15T16:00:00Z")
        #expect(sessions[1]["end"] as? String == "2025-11-15T18:00:02Z")
        #expect(sessions[1]["armingReason"] as? String == "agent-armed: Claude Code (48962)")
        #expect(sessions[1]["disarmReason"] as? String == "on battery for 2 h with the lid closed (battery cap)")
        #expect(sessions[1]["disarmedAt"] as? String == "2025-11-15T18:00:02Z")
        #expect(sessions[1]["sleptAt"] as? String == "2025-11-15T18:01:00Z")
        #expect(sessions[1]["batteryUsed"] as? Int == 28)
        #expect(sessions[1]["peakThermal"] as? String == "fair")
        #expect(
            sessions[1]["networkEvents"] as? [[String: String]] == [
                ["kind": "wentOffline", "at": "2025-11-15T16:10:00Z"]
            ])
    }

    @Test("log asks for the history and prints the window's rows for a person, newest first")
    func logHuman() {
        let history = SessionHistory(sessions: [loggedSession])
        let app = FakeApp(replying: .log(history))

        let outcome = WNSCommandLine.run(["log"], endpoint: app)

        #expect(app.requests == [.log])
        #expect(outcome == WNSOutcome(exitCode: 0, output: history.humanReadable))
        #expect(outcome.output.hasPrefix(loggedSession.row().start + " – " + loggedSession.row().end + "\n"))
        #expect(outcome.output.contains("  Disarm reason: \(loggedSession.row().disarmReason)\n"))
    }

    @Test("log with no sessions says so")
    func logHumanEmpty() {
        #expect(
            WNSCommandLine.run(["log"], endpoint: FakeApp(replying: .log(SessionHistory(sessions: []))))
                == WNSOutcome(exitCode: 0, output: "No lid-closed sessions yet.\n"))
    }

    @Test("the usage names log and its --json")
    func usageNamesLog() {
        #expect(WNSCommandLine.usage.contains("wns log [--json]"))
    }

    @Test("log --json with no sessions prints an empty list")
    func logJSONEmpty() throws {
        let outcome = WNSCommandLine.run(["log", "--json"], endpoint: FakeApp(replying: .log(SessionHistory(sessions: []))))

        #expect(outcome.exitCode == 0)
        #expect(try json(outcome.output)["sessions"] as? [Any] != nil)
        #expect(try (json(outcome.output)["sessions"] as? [Any])?.isEmpty == true)
    }

    @Test("log with a log the app can't read exits non-zero, saying so")
    func logUnreadable() {
        let app = FakeApp(replying: .refused("the session log can't be read"))

        #expect(
            WNSCommandLine.run(["log"], endpoint: app)
                == WNSOutcome(exitCode: 1, errors: "wns: can't show the history: the session log can't be read\n"))
        #expect(
            WNSCommandLine.run(["log", "--json"], endpoint: app)
                == WNSOutcome(exitCode: 1, errors: "wns: can't show the history: the session log can't be read\n"))
    }

    @Test(
        "an answer of the wrong kind can't be read, and exits non-zero",
        arguments: [
            (["log"], CLIResponse.status(AppStatus(armed: false, reason: "you disarmed"))),
            (["log", "--json"], .status(AppStatus(armed: false, reason: "you disarmed"))),
            (["status"], .log(SessionHistory(sessions: []))),
            (["arm"], .log(SessionHistory(sessions: []))),
            (["disarm"], .log(SessionHistory(sessions: []))),
        ])
    func wrongAnswer(arguments: [String], response: CLIResponse) {
        #expect(
            WNSCommandLine.run(arguments, endpoint: FakeApp(replying: response))
                == WNSOutcome(exitCode: 1, errors: "wns: who-needs-sleep's answer couldn't be read\n"))
    }

    @Test("help prints the usage and asks nothing", arguments: [["help"], ["--help"], ["-h"]])
    func help(arguments: [String]) {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(arguments, endpoint: app)

        #expect(app.requests == [])
        #expect(outcome == WNSOutcome(exitCode: 0, output: WNSCommandLine.usage))
    }

    @Test(
        "a missing or unknown command or an extra argument is a usage error that asks nothing",
        arguments: [
            ([], "wns: missing command\n"),
            (["history"], "wns: unknown command \"history\"\n"),
            (["log", "--verbose"], "wns: unexpected argument \"--verbose\"\n"),
            (["log", "--json", "--json"], "wns: unexpected argument \"--json\"\n"),
            (["status", "--verbose"], "wns: unexpected argument \"--verbose\"\n"),
            (["status", "--json", "--json"], "wns: unexpected argument \"--json\"\n"),
            (["disarm", "now"], "wns: unexpected argument \"now\"\n"),
            (["arm", "2h"], "wns: unexpected argument \"2h\"\n"),
            (["arm", "--for", "2h", "--for", "1h"], "wns: unexpected argument \"--for\"\n"),
        ] as [([String], String)])
    func usageErrors(arguments: [String], message: String) {
        let app = FakeApp(replying: .status(disarmed))

        let outcome = WNSCommandLine.run(arguments, endpoint: app)

        #expect(app.requests == [])
        #expect(outcome == WNSOutcome(exitCode: 2, errors: message + WNSCommandLine.usage))
    }
}

/// The app's end of the socket, answering every request with `response`.
final class FakeApp: CLIEndpoint, Sendable {
    private let state: Mutex<(requests: [CLIRequest], response: Result<CLIResponse, CLIEndpointError>)>

    init(replying response: CLIResponse) {
        state = Mutex(([], .success(response)))
    }

    init(failing error: CLIEndpointError) {
        state = Mutex(([], .failure(error)))
    }

    var requests: [CLIRequest] { state.withLock { $0.requests } }

    func send(_ request: CLIRequest) throws(CLIEndpointError) -> CLIResponse {
        let result = state.withLock { state in
            state.requests.append(request)
            return state.response
        }
        return try result.get()
    }
}
