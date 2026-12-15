import Foundation
import Testing
import WhoNeedsSleepCore

/// The app's end of the protocol: what each `wns` request does to the app,
/// and the status it answers with, built from the app's own state.
@MainActor
@Suite("wns requests in the app")
struct CLIRequestHandlerTests {
    let end = Date(timeIntervalSince1970: 1_763_222_400)

    @Test("status only reads the status")
    func status() {
        let app = FakeCLIApp()

        let response = CLIRequestHandler.respond(to: .status, app: app)

        #expect(app.calls == ["status"])
        #expect(response == .status(app.answer))
    }

    @Test("arm starts the manual override as the menu does, then answers the status after it")
    func arm() {
        let app = FakeCLIApp()

        #expect(CLIRequestHandler.respond(to: .arm(seconds: 7200), app: app) == .status(app.answer))
        #expect(CLIRequestHandler.respond(to: .arm(seconds: nil), app: app) == .status(app.answer))
        #expect(CLIRequestHandler.respond(to: .arm(seconds: 86400), app: app) == .status(app.answer))

        #expect(
            app.calls == [
                "keep awake for 7200.0", "status", "keep awake until turned off", "status", "keep awake for 86400.0",
                "status",
            ])
    }

    @Test(
        "arm for a length wns would never send is refused and changes nothing",
        arguments: [0, -60, 86401, .infinity, -.infinity, .nan] as [TimeInterval])
    func armOutOfRange(seconds: TimeInterval) {
        let app = FakeCLIApp()

        let response = CLIRequestHandler.respond(to: .arm(seconds: seconds), app: app)

        #expect(app.calls == [])
        #expect(response == .refused("the override must be longer than 0m and at most 24h"))
    }

    @Test("disarm disarms as the menu does, then answers the status after it")
    func disarm() {
        let app = FakeCLIApp()

        let response = CLIRequestHandler.respond(to: .disarm, app: app)

        #expect(app.calls == ["disarm", "status"])
        #expect(response == .status(app.answer))
    }

    @Test("log answers the session history, and only reads it")
    func log() {
        let app = FakeCLIApp()

        let response = CLIRequestHandler.respond(to: .log, app: app)

        #expect(app.calls == ["history"])
        #expect(response == .log(app.logged))
    }

    @Test("a log that can't be read is refused, never answered as an empty history")
    func logUnreadable() {
        let app = FakeCLIApp()
        app.logUnreadable = true

        let response = CLIRequestHandler.respond(to: .log, app: app)

        #expect(app.calls == ["history"])
        #expect(response == .refused("the session log can't be read"))
    }

    @Test("an agent-armed status names the agent and the override behind it, with no end of its own")
    func agentArmedStatus() {
        let status = AppStatus(
            state: .armed(.agent(name: "Claude Code", pid: 48962)), override: ManualOverride(until: end),
            lidClosed: true)

        #expect(
            status
                == AppStatus(
                    armed: true, reason: "agent-armed: Claude Code (48962)",
                    agent: .init(name: "Claude Code", pid: 48962), override: .init(until: end), lid: .closed))
    }

    @Test("an override's status ends when the override does, or never until turned off")
    func overrideStatus() {
        #expect(
            AppStatus(state: .armed(.manualOverride(until: end)), override: ManualOverride(until: end), lidClosed: false)
                == AppStatus(
                    armed: true, reason: "manual override until \(end.clockTime)", override: .init(until: end),
                    endsAt: end, lid: .open))
        #expect(
            AppStatus(state: .armed(.manualOverride(until: nil)), override: ManualOverride(until: nil), lidClosed: nil)
                == AppStatus(armed: true, reason: "manual override until you turn it off", override: .init(until: nil)))
    }

    @Test("a disarmed status gives the disarm reason, and a pending override if one waits")
    func disarmedStatus() {
        #expect(
            AppStatus(state: .disarmed(.userDisarmed), override: nil, lidClosed: false)
                == AppStatus(armed: false, reason: "you disarmed", lid: .open))
        #expect(
            AppStatus(
                state: .disarmed(.watchdogUnhealthy(.notResponding)), override: ManualOverride(until: end),
                lidClosed: false)
                == AppStatus(
                    armed: false, reason: WatchdogProblem.notResponding.description, override: .init(until: end),
                    lid: .open, indicator: .warningWillSleep))
    }

    @Test("the flag counts as cleared only while disarmed with no failed clear")
    func flagCleared() {
        #expect(AppStatus(state: .disarmed(.userDisarmed), override: nil, lidClosed: nil).flagCleared)
        #expect(
            !AppStatus(state: .disarmed(.userDisarmed), override: nil, lidClosed: nil, disarmFailed: true).flagCleared)
        #expect(!AppStatus(state: .armed(.manualOverride(until: nil)), override: nil, lidClosed: nil).flagCleared)
    }

    @Test("before the launch pass finishes, the status warns that it isn't confirmed yet, and the flag isn't cleared")
    func starting() {
        let status = AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true)

        #expect(!status.flagCleared)
        #expect(status.warnings == ["still starting up; state not confirmed yet"])
        #expect(status.humanReadable.hasSuffix("Warning: still starting up; state not confirmed yet\n"))
    }

    @Test("before the launch pass finishes, a disarmed status's reason says it's still starting up, whatever the disarm reason")
    func startingReason() {
        #expect(
            AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true).reason
                == "still starting up")
        #expect(
            AppStatus(state: .disarmed(.watchdogUnhealthy(.notResponding)), override: nil, lidClosed: nil, starting: true)
                .reason == "still starting up")
        #expect(
            AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true).humanReadable
                .contains("\nReason: still starting up\n"))
    }

    @Test("once started, a disarmed status keeps the disarm reason, and an armed one keeps the arming reason even while starting")
    func reasonOutsideStartingDisarmed() {
        let armed = Decision.armed(.agent(name: "Claude Code", pid: 48962))

        #expect(
            AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil).reason
                == "no watched agent is busy")
        #expect(AppStatus(state: armed, override: nil, lidClosed: nil, starting: true).reason == armed.description)
        #expect(
            AppStatus(state: .armed(.manualOverride(until: nil)), override: nil, lidClosed: nil, starting: true).reason
                == Decision.armed(.manualOverride(until: nil)).description)
    }

    @Test("the starting-up reason leaves the JSON reply's shape as it was")
    func startingReasonKeepsShape() throws {
        func keys(_ status: AppStatus) throws -> Set<String> {
            let data = try JSONEncoder().encode(status)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return Set(object.keys)
        }
        let starting = AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true)
        let started = AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil)

        #expect(try keys(starting) == keys(started))
    }

    @Test("the status says whether the Mac is in desk mode, off unless told")
    func deskMode() {
        #expect(AppStatus(state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: true, deskMode: true).deskMode)
        #expect(!AppStatus(state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: true).deskMode)
    }

    @Test("a latched safety rule is the disarm reason, and isn't a warning")
    func latchedReason() {
        let status = AppStatus(state: .disarmed(.latched(.thermal(.critical))), override: nil, lidClosed: true)

        #expect(status.reason == "the Mac is running critically hot, until the lid opens")
        #expect(status.warnings.isEmpty)
        #expect(status.indicator == .disarmed)
    }

    @Test("the status's indicator is the menu-bar icon's look, from the same inputs")
    func indicator() {
        let slept = Date(timeIntervalSince1970: 1_763_200_000)
        let failure = GuardFailure(sleptAt: slept, reason: .manualOverride(until: nil), lidState: .closed)
        let cases: [(AppStatus, MenuBarIndicator.Look)] = [
            (AppStatus(state: .armed(.agent(name: "Claude Code", pid: 48962)), override: nil, lidClosed: nil), .agentArmed),
            (AppStatus(state: .armed(.manualOverride(until: end)), override: ManualOverride(until: end), lidClosed: nil),
             .manualOverride),
            (AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil), .disarmed),
            (AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, starting: true), .starting),
            (AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, guardFailure: failure),
             .warningWillSleep),
            (AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, disarmFailed: true),
             .warningMayNotSleep),
            (AppStatus(state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil, watchedAgentsUnreadable: true),
             .warningWillSleep),
            (AppStatus(
                state: .disarmed(.guardCannotConfirm(.connectionLost)), override: nil, lidClosed: nil,
                disarmFailed: true), .warningMayNotSleep),
        ]
        for (status, look) in cases {
            #expect(status.indicator == look, "\(status.reason)")
        }
    }

    @Test("the status carries the menu's warnings")
    func warnings() {
        let slept = Date(timeIntervalSince1970: 1_763_200_000)
        let status = AppStatus(
            state: .disarmed(.noBusyAgent), override: nil, lidClosed: false, disarmFailed: true,
            guardFailure: GuardFailure(sleptAt: slept, reason: .manualOverride(until: nil), lidState: .closed),
            displayStayedOn: true, watchedAgentsUnreadable: true)

        #expect(
            status.warnings == [
                "guard failure: the Mac slept at \(slept.clockTime) while armed with the lid closed",
                "the display couldn't be turned off with the lid closed",
                "the watched-agent setting can't be read, so no agent is watched",
            ])
        #expect(
            AppStatus(
                state: .disarmed(.noBusyAgent), override: nil, lidClosed: nil,
                guardFailure: GuardFailure(sleptAt: slept, reason: .manualOverride(until: nil), lidState: .unknown)
            ).warnings == ["guard failure: the Mac slept at \(slept.clockTime) while armed (lid state unknown)"])
    }

    @Test("wns arm and disarm through the real arming path: a busy agent outranks the override, and the disarm holds it off")
    func throughAgentArming() {
        let calls = CallLog()
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400))
        let app = ArmingCLIApp(arming: arming, now: Recorded.start)
        let working = SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
        arming.update(with: working, at: Recorded.start)

        guard case .status(let armed) = CLIRequestHandler.respond(to: .arm(seconds: 3600), app: app) else {
            Issue.record("no status")
            return
        }
        #expect(armed.agent?.name == "Claude Code")
        #expect(armed.override == .init(until: Recorded.start + 3600))

        guard case .status(let disarmed) = CLIRequestHandler.respond(to: .disarm, app: app) else {
            Issue.record("no status")
            return
        }
        #expect(
            disarmed
                == AppStatus(
                    armed: false, reason: "you disarmed; holding off Claude Code until it's idle or the lid opens",
                    heldOffAgents: [.init(name: "Claude Code", pid: 48962)]))
        #expect(
            arming.update(with: working, at: Recorded.start + 2)
                == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
    }

    @Test("a Policy re-check, as status runs, disarms an override that has just ended, without touching the flag first")
    func recheckEndsAnExpiredOverride() {
        let calls = CallLog()
        let arming = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400))
        arming.update(with: SystemSnapshot(processes: [Recorded.loginShell], assertions: []), at: Recorded.start)
        arming.startOverride(for: 60, at: Recorded.start)

        #expect(arming.recheckPolicy(at: Recorded.start + 30) == .armed(.manualOverride(until: Recorded.start + 60)))
        #expect(arming.recheckPolicy(at: Recorded.start + 61) == .disarmed(.overrideExpired(at: Recorded.start + 60)))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }
}

/// An app that records what each request did to it.
@MainActor
final class FakeCLIApp: CLIApp {
    private(set) var calls: [String] = []
    let answer = AppStatus(armed: false, reason: "no watched agent is busy")
    let logged = SessionHistory([
        LidClosedSession(
            start: Date(timeIntervalSince1970: 1_763_222_400), end: Date(timeIntervalSince1970: 1_763_229_602),
            armingReason: .agent(name: "Claude Code", pid: 48962), disarm: nil, batteryAtStart: 80,
            batteryAtEnd: 52, peakThermal: .fair, deskMode: false)
    ])
    var logUnreadable = false

    func status() -> AppStatus {
        calls.append("status")
        return answer
    }

    func history() throws(JournalError) -> SessionHistory {
        calls.append("history")
        if logUnreadable { throw .unreadable }
        return logged
    }

    func keepAwakeManually(for duration: TimeInterval?) {
        calls.append(duration.map { "keep awake for \($0)" } ?? "keep awake until turned off")
    }

    func disarm() {
        calls.append("disarm")
    }
}

/// The app model's part, at a fixed time, over the real arming path.
@MainActor
final class ArmingCLIApp: CLIApp {
    let arming: AgentArming
    let now: Date
    /// The launch pass hasn't finished, as the app model's `starting` says.
    var starting: Bool

    init(arming: AgentArming, now: Date, starting: Bool = false) {
        self.arming = arming
        self.now = now
        self.starting = starting
    }

    func status() -> AppStatus {
        AppStatus(
            state: arming.controller.state, override: arming.activeOverride(at: now), lidClosed: nil,
            starting: starting, heldOff: arming.heldOffAgents)
    }

    func history() throws(JournalError) -> SessionHistory {
        SessionHistory(sessions: [])
    }

    func keepAwakeManually(for duration: TimeInterval?) {
        arming.startOverride(for: duration, at: now)
    }

    func disarm() {
        arming.disarmManually(at: now)
    }
}
