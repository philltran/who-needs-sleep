import Foundation
import Testing
import WhoNeedsSleepCore

/// A held-off T3 Code covers the watched agents running under it (#90,
/// ADR-0010), through the arming path, on the recorded T3 Code tree with a
/// Claude Code session in it: what's covered, what isn't, and each way the
/// cover ends.
@MainActor
@Suite("Agents covered by a held-off T3 Code")
struct CoveredAgentsTests {
    let sensors = FakeSafetySensors()
    let sessionLog = FakeSessionLog()
    let settings = InMemorySettingsStore()
    let server = Recorded.t3CodeServer
    /// A Claude Code session T3 Code started.
    let session = Recorded.process(
        74100, parent: Recorded.t3CodeServer.pid, Recorded.claudeCode.executablePath, ["--output-format", "stream-json"])
    /// Claude Code in a terminal of its own.
    let outside = Recorded.claudeCode

    func agentArming() -> AgentArming {
        let calls = CallLog()
        return AgentArming(
            watching: settings,
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog,
            openSessionJournal: FakeOpenSessionJournal())
    }

    /// The recorded tree with its session, and Claude Code outside it. T3 Code
    /// holds its request when `t3Busy`, and each of `running` runs a tool
    /// command. `extra` are more processes.
    func snapshot(
        t3Busy: Bool, running: [ProcessRecord] = [], extra: [ProcessRecord] = []
    ) -> SystemSnapshot {
        let commands = running.enumerated().map { index, agent in
            Recorded.claudeShell(parent: agent, command: "sleep 240", pid: 37763 + Int32(index))
        }
        let request = t3Busy ? [Recorded.t3CodeRequest] : []
        let processes =
            Recorded.idleT3Code + [session, Recorded.t3SupervisorShell(parent: session)] + [Recorded.loginShell, outside]
            + extra + commands + request
        return SystemSnapshot(
            processes: processes,
            assertions: request.map { PowerAssertion(pid: $0.pid, type: "PreventUserIdleSystemSleep") })
    }

    func at(_ seconds: TimeInterval) -> Date { Recorded.start + seconds }

    func armed(_ process: ProcessRecord, as name: String = "Claude Code") -> Decision {
        .armed(.agent(name: name, pid: process.pid))
    }

    let holdingOffT3Code = Decision.disarmed(.userDisarmedHoldingOff(agents: ["T3 Code"]))

    /// Armed as T3 Code while its session waits on the model, then disarmed.
    func disarmedWhileOnlyT3Busy() -> AgentArming {
        let arming = agentArming()
        #expect(arming.update(with: snapshot(t3Busy: true), at: at(0)) == armed(server, as: "T3 Code"))
        #expect(arming.disarmManually(at: at(1)) == holdingOffT3Code)
        return arming
    }

    @Test("disarmed while only T3 Code is busy, the app stays disarmed when its session runs a command")
    func commandAfterDisarmWhileThinking() {
        let arming = disarmedWhileOnlyT3Busy()

        #expect(arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3)) == holdingOffT3Code)
    }

    /// Disarmed while T3 Code is busy and its session runs a command, so both
    /// are held off.
    func disarmedWhileBothBusy() -> AgentArming {
        let arming = agentArming()
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(0))
        #expect(arming.disarmManually(at: at(1)) == holdingOffBoth)
        return arming
    }

    let holdingOffBoth = Decision.disarmed(.userDisarmedHoldingOff(agents: ["Claude Code", "T3 Code"]))
    let holdingOffSession = Decision.disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"]))

    // MARK: What's covered

    @Test("disarmed while both are busy, the app stays disarmed after the session is released and runs another command")
    func commandAfterTheSessionsOwnRelease() {
        let arming = disarmedWhileBothBusy()

        // The model thinks for longer than the session's hold-off.
        #expect(arming.update(with: snapshot(t3Busy: true), at: at(200)) == holdingOffT3Code)
        #expect(arming.heldOffAgents.map(\.pid) == [server.pid])
        #expect(arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(202)) == holdingOffT3Code)
    }

    @Test("a session started later under the held-off T3 Code doesn't arm, nor does an agent in one of its terminals")
    func newAgentsUnderT3Code() {
        let arming = disarmedWhileOnlyT3Busy()
        let later = Recorded.process(
            74200, parent: server.pid, Recorded.claudeCode.executablePath, startedAt: at(100))
        let inTerminal = Recorded.process(
            74300, parent: Recorded.t3CodeTerminal.pid, Recorded.claudeCode.executablePath, startedAt: at(100))

        #expect(
            arming.update(
                with: snapshot(t3Busy: true, running: [later, inTerminal], extra: [later, inTerminal]), at: at(102))
                == holdingOffT3Code)
    }

    @Test("a disarm whose reading couldn't be read covers from the next one that can")
    func disarmAwaitingReading() {
        let arming = agentArming()
        arming.update(with: nil, at: at(0))
        arming.disarmManually(at: at(1))

        #expect(arming.update(with: snapshot(t3Busy: true), at: at(3)) == holdingOffT3Code)
        #expect(arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(5)) == holdingOffT3Code)
    }

    @Test("a second disarm while a covered session is busy gives that session a hold of its own")
    func secondDisarm() {
        let arming = disarmedWhileOnlyT3Busy()
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))

        #expect(arming.disarmManually(at: at(4)) == holdingOffBoth)
        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(200)) == holdingOffSession)
    }

    // MARK: What isn't

    @Test("Claude Code outside T3 Code arms while T3 Code is held off and covers its own session")
    func outsideSessionArms() {
        let arming = disarmedWhileOnlyT3Busy()

        #expect(arming.update(with: snapshot(t3Busy: true, running: [session, outside]), at: at(3)) == armed(outside))
        #expect(arming.heldOffAgents.map(\.pid) == [server.pid])
    }

    @Test("a session that left T3 Code's process tree arms")
    func sessionMovedToLaunchd() {
        let arming = disarmedWhileOnlyT3Busy()
        var reading = snapshot(t3Busy: true, running: [session])
        #expect(arming.update(with: reading, at: at(3)) == holdingOffT3Code)

        reading.processes = reading.processes.map { process in
            var process = process
            if process.pid == session.pid { process.parentPID = 1 }
            return process
        }
        #expect(arming.update(with: reading, at: at(5)) == armed(session))
        #expect(arming.heldOffAgents.map(\.pid) == [server.pid])
    }

    @Test("with T3 Code open but not busy at the disarm, a new session in it arms, even once T3 Code is busy")
    func t3CodeNotBusyAtTheDisarm() {
        let arming = agentArming()
        arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(0))
        #expect(arming.disarmManually(at: at(1)) == holdingOffSession)
        let other = Recorded.process(74200, parent: server.pid, Recorded.claudeCode.executablePath)

        #expect(
            arming.update(with: snapshot(t3Busy: true, running: [session, other], extra: [other]), at: at(3))
                == armed(other))
    }

    @Test("with T3 Code not watched, a session released while the model thinks arms on its next command")
    func t3CodeNotWatched() throws {
        try WatchedAgentSettings.store([.claudeCode, .codex], in: settings)
        let arming = agentArming()
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(0))
        #expect(arming.disarmManually(at: at(1)) == holdingOffSession)

        #expect(arming.update(with: snapshot(t3Busy: true), at: at(200)) == .disarmed(.userDisarmed))
        #expect(arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(202)) == armed(session))
    }

    @Test("a held-off Claude Code doesn't cover a session running under it")
    func otherAgentsDontCover() {
        let arming = agentArming()
        arming.update(with: snapshot(t3Busy: false, running: [outside]), at: at(0))
        arming.disarmManually(at: at(1))
        let nested = Recorded.process(48970, parent: outside.pid, Recorded.claudeCode.executablePath)

        #expect(
            arming.update(with: snapshot(t3Busy: false, running: [outside, nested], extra: [nested]), at: at(3))
                == armed(nested))
    }

    // MARK: Which definitions cover

    @Test("a full definition of T3 Code covers under any name, and one without its request signature doesn't")
    func coverFollowsTheDefinitionNotTheName() throws {
        var renamed = WatchedAgent.t3Code
        renamed.name = "My editor"
        try WatchedAgentSettings.store([.claudeCode, renamed], in: settings)
        let covering = agentArming()
        covering.update(with: snapshot(t3Busy: true), at: at(0))
        covering.disarmManually(at: at(1))
        #expect(
            covering.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))
                == .disarmed(.userDisarmedHoldingOff(agents: ["My editor"])))

        var anyRequest = WatchedAgent.t3Code
        anyRequest.requestSignature = nil
        try WatchedAgentSettings.store([.claudeCode, anyRequest], in: settings)
        let perProcess = agentArming()
        perProcess.update(with: snapshot(t3Busy: true), at: at(0))
        perProcess.disarmManually(at: at(1))
        #expect(perProcess.update(with: snapshot(t3Busy: true, running: [session]), at: at(3)) == armed(session))
    }

    // MARK: How the cover ends

    @Test("T3 Code reading idle ends the cover at that reading, so a session that's only covered arms")
    func endsWhenT3CodeIsIdle() {
        let arming = disarmedWhileOnlyT3Busy()
        // T3 Code's request has ended, but its hold-off hasn't.
        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(60)) == holdingOffT3Code)

        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(100)) == armed(session))
        #expect(arming.heldOffAgents == [])
        #expect(arming.takeHeldOffLog().last?.description == "no longer holding off T3 Code (74010): it's idle")
    }

    @Test("T3 Code quitting ends the cover, so a session that outlives it arms while it's still busy, and no longer")
    func endsWhenT3CodeIsGone() {
        let arming = disarmedWhileOnlyT3Busy()
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))
        var orphan = session
        orphan.parentPID = 1
        let left = SystemSnapshot(
            processes: [orphan, Recorded.claudeShell(parent: orphan, command: "sleep 240")], assertions: [])

        #expect(arming.update(with: left, at: at(5)) == armed(session))
        #expect(arming.takeHeldOffLog().last?.description == "no longer holding off T3 Code (74010): it exited")
        #expect(
            arming.update(with: SystemSnapshot(processes: [], assertions: []), at: at(7)) == .disarmed(.noBusyAgent))
    }

    @Test("the lid opening after being closed ends the cover, and closing doesn't")
    func endsWhenTheLidOpens() {
        let arming = disarmedWhileOnlyT3Busy()
        let working = snapshot(t3Busy: true, running: [session])

        sensors.lid = true
        #expect(arming.update(with: working, at: at(3)) == holdingOffT3Code)
        #expect(arming.update(with: working, at: at(86400)) == holdingOffT3Code)
        sensors.lid = false
        #expect(arming.update(with: working, at: at(86402)) == armed(session))
    }

    @Test("Allow Agents Again ends the cover, so a busy session arms at once")
    func endsWithAllowAgentsAgain() {
        let arming = disarmedWhileOnlyT3Busy()
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))

        #expect(arming.allowAgentsAgain(at: at(4)) == armed(session))
        #expect(arming.heldOffAgents == [])
    }

    @Test("a session busy at the disarm stays held off after T3 Code is idle, until it's idle itself")
    func sessionKeepsItsOwnHold() {
        let arming = disarmedWhileBothBusy()

        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(100)) == holdingOffSession)
        #expect(arming.heldOffAgents.map(\.pid) == [session.pid])
        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(86400)) == holdingOffSession)
        #expect(arming.update(with: snapshot(t3Busy: false), at: at(86500)) == .disarmed(.userDisarmed))
        #expect(arming.update(with: snapshot(t3Busy: false, running: [session]), at: at(86502)) == armed(session))
    }

    // MARK: Between readings

    @Test("the cover holds when Policy runs again without a new reading, and across one that can't be read")
    func holdsBetweenReadings() {
        let arming = disarmedWhileOnlyT3Busy()
        let working = snapshot(t3Busy: true, running: [session])
        arming.update(with: working, at: at(3))

        arming.watchdogHealthChanged(.unhealthy(.notResponding), at: at(4))
        #expect(arming.watchdogHealthChanged(.healthy, at: at(5)) == holdingOffT3Code)
        #expect(arming.update(with: nil, at: at(7)) == .disarmed(.agentsUnreadable))
        #expect(arming.update(with: working, at: at(9)) == holdingOffT3Code)

        // Armed, a re-apply runs Policy again first.
        let override = Decision.armed(.manualOverride(until: nil))
        #expect(arming.startOverride(for: nil, at: at(10)) == override)
        #expect(arming.reapplyEvent(at: at(11)) == override)
    }

    @Test("while armed for another agent, losing it at the next reading leaves the covered session disarmed")
    func outsideAgentFinishes() {
        let arming = disarmedWhileOnlyT3Busy()
        arming.update(with: snapshot(t3Busy: true, running: [session, outside]), at: at(3))
        #expect(arming.recheckPolicy(at: at(4)) == armed(outside))

        #expect(
            arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(200))
                == .disarmed(.userDisarmedHoldingOff(agents: ["T3 Code"], armedSince: true)))
    }

    @Test("a lid seen opening between readings ends the cover without a new reading")
    func lidOpensBetweenReadings() {
        let arming = disarmedWhileOnlyT3Busy()
        sensors.lid = true
        arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))

        sensors.lid = false
        // Disarmed, this applies nothing, but it does see the lid.
        #expect(arming.recheckPolicy(at: at(4)) == holdingOffT3Code)
        #expect(arming.heldOffAgents == [])
        #expect(arming.watchdogHealthChanged(.healthy, at: at(5)) == armed(session))
    }

    // MARK: The override, History and what the user sees

    @Test("an override is the reason while only held-off and covered agents are busy, and the app disarms when it ends")
    func overrideWhileCovered() throws {
        let arming = disarmedWhileOnlyT3Busy()
        let working = snapshot(t3Busy: true, running: [session])
        let override = Decision.armed(.manualOverride(until: at(3602)))
        #expect(arming.startOverride(for: 3600, at: at(2)) == override)
        sensors.lid = true
        #expect(arming.update(with: working, at: at(4)) == override)

        #expect(arming.recheckPolicy(at: at(3602)) == .disarmed(.overrideExpired(at: at(3602))))
        #expect(arming.update(with: working, at: at(3604)) == .disarmed(.overrideExpired(at: at(3602))))
        sensors.lid = false
        arming.update(with: working, at: at(3700))
        let recorded = try #require(sessionLog.sessions.first)
        #expect(recorded.disarm?.reason == DisarmReason.overrideExpired(at: at(3602)).description)
    }

    @Test("History records the disarm as yours, and an outside agent's later end as no busy agent")
    func historyWhileCovered() throws {
        let arming = agentArming()
        let working = snapshot(t3Busy: true, running: [session])
        sensors.lid = true
        arming.update(with: snapshot(t3Busy: true), at: at(0))
        arming.update(with: snapshot(t3Busy: true), at: at(100))
        arming.disarmManually(at: at(101))
        arming.update(with: working, at: at(103))
        #expect(sessionLog.sessions.first?.disarm?.reason == "you disarmed")

        arming.update(with: snapshot(t3Busy: true, running: [session, outside]), at: at(105))
        arming.update(with: working, at: at(300))
        // Recorded by the first reading after the disarm.
        arming.update(with: working, at: at(302))
        #expect(sessionLog.sessions.count == 2)
        #expect(sessionLog.sessions.contains { $0.disarm?.reason == "no watched agent is busy" })
    }

    @Test("the menu's reason and wns status name T3 Code, and not the session it covers")
    func whatTheUserSees() {
        let arming = disarmedWhileOnlyT3Busy()
        let state = arming.update(with: snapshot(t3Busy: true, running: [session]), at: at(3))
        let status = AppStatus(state: state, override: nil, lidClosed: false, heldOff: arming.heldOffAgents)

        #expect(status.reason == "you disarmed; holding off T3 Code until it's idle or the lid opens")
        #expect(status.heldOffAgents == [.init(name: "T3 Code", pid: server.pid)])
        #expect(status.humanReadable.contains("Holding off: T3 Code (74010), until it's idle or the lid opens"))
        #expect(arming.takeHeldOffLog().map(\.description) == ["disarm chosen; holding off T3 Code (74010)"])
    }
}
