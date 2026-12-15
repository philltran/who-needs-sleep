import Foundation
import Testing
import WhoNeedsSleepCore

/// The processes a manual disarm holds off (#80), through the arming path:
/// recording them at the disarm, releasing each on idle or exit, releasing
/// all on a lid-close-then-open or Allow Agents Again, never on the lid
/// closing or with time, and a reused pid.
@MainActor
@Suite("Held-off agents arming")
struct HeldOffArmingTests {
    let calls = CallLog()
    let sensors = FakeSafetySensors()
    let sessionLog = FakeSessionLog()
    /// Claude Code (48962), the process busy at the disarm.
    let a = Recorded.claudeCode
    /// A second Claude Code session, not busy at the disarm.
    let b = Recorded.process(50000, parent: Recorded.loginShell.pid, Recorded.claudeCode.executablePath)

    func agentArming(awaitingLaunch: Bool = false) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(
                lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: FakeJournal(calls)),
            watchdog: .healthy, bootTime: FakeBootTime(booted: Recorded.start - 86400), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog,
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: awaitingLaunch)
    }

    /// A snapshot with `busy` each running a tool command and `idle` at a
    /// prompt.
    func snapshot(busy: [ProcessRecord], idle: [ProcessRecord] = []) -> SystemSnapshot {
        let commands = busy.enumerated().map { index, agent in
            Recorded.claudeShell(parent: agent, command: "sleep 240", pid: 37763 + Int32(index))
        }
        return SystemSnapshot(processes: [Recorded.loginShell] + busy + idle + commands, assertions: [])
    }

    func agent(_ process: ProcessRecord) -> BusyAgent {
        BusyAgent(name: "Claude Code", pid: process.pid, startTime: process.startTime)
    }

    func armed(_ process: ProcessRecord) -> Decision {
        .armed(.agent(name: "Claude Code", pid: process.pid))
    }

    let holdingOffClaudeCode = Decision.disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"]))

    /// Armed for A, then disarmed by the user while A is busy.
    func disarmedWhileABusy() -> AgentArming {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a]), at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        return arming
    }

    @Test("a disarm holds off the processes busy at its reading, and the reason names them")
    func disarmRecordsTheBusyProcesses() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a], idle: [b]), at: Recorded.start)

        #expect(arming.disarmManually(at: Recorded.start + 1) == holdingOffClaudeCode)
        #expect(arming.heldOffAgents == [agent(a)])
        #expect(arming.update(with: snapshot(busy: [a], idle: [b]), at: Recorded.start + 3) == holdingOffClaudeCode)
    }

    @Test("after a disarm while A is busy, B going busy arms for B, though A is still busy")
    func anotherProcessArms() {
        let arming = disarmedWhileABusy()

        #expect(arming.update(with: snapshot(busy: [a, b]), at: Recorded.start + 3) == armed(b))
        #expect(arming.heldOffAgents == [agent(a)])
    }

    @Test("A, still busy, doesn't arm until it reads idle, and then its next busy stretch arms")
    func releasedOnIdle() {
        let arming = disarmedWhileABusy()

        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3) == holdingOffClaudeCode)
        // Inside its hold-off A still counts as busy.
        #expect(arming.update(with: snapshot(busy: [], idle: [a]), at: Recorded.start + 60) == holdingOffClaudeCode)
        #expect(arming.update(with: snapshot(busy: [], idle: [a]), at: Recorded.start + 200) == .disarmed(.userDisarmed))
        #expect(arming.heldOffAgents == [])
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 300) == armed(a))
    }

    @Test("A is released once it exits")
    func releasedOnExit() {
        let arming = disarmedWhileABusy()

        #expect(arming.update(with: snapshot(busy: []), at: Recorded.start + 3) == .disarmed(.userDisarmed))
        #expect(arming.heldOffAgents == [])
    }

    @Test("a process on A's pid with a different start time isn't held off")
    func reusedPIDArms() {
        let arming = disarmedWhileABusy()
        var reused = a
        reused.startTime = Recorded.start + 2

        #expect(arming.update(with: snapshot(busy: [reused]), at: Recorded.start + 3) == armed(reused))
    }

    @Test("after a disarm with the lid open, a reading with the lid closed and then one with it open release every held process")
    func lidClosedThenOpenReleases() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a, b]), at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        #expect(arming.heldOffAgents == [agent(a), agent(b)])

        sensors.lid = true
        #expect(
            arming.update(with: snapshot(busy: [a, b]), at: Recorded.start + 3)
                == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code", "Claude Code"])))
        sensors.lid = false
        #expect(arming.update(with: snapshot(busy: [a, b]), at: Recorded.start + 5) == armed(a))
        #expect(arming.heldOffAgents == [])
    }

    @Test("an unknown lid counts as closed, so the next reading with it open releases")
    func unknownLidCountsAsClosed() {
        let arming = disarmedWhileABusy()

        sensors.lid = nil
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3) == holdingOffClaudeCode)
        sensors.lid = false
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 5) == armed(a))
    }

    @Test("a disarm with the lid open followed only by lid-open readings holds, however long it lasts")
    func lidOpenReadingsAndTimeDontRelease() {
        let arming = disarmedWhileABusy()

        for day in 1...7 {
            #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + Double(day) * 86400) == holdingOffClaudeCode)
        }
        #expect(arming.heldOffAgents == [agent(a)])
    }

    @Test("the lid closing never releases a held process, however long it stays closed")
    func lidClosingDoesntRelease() {
        let arming = disarmedWhileABusy()

        sensors.lid = true
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3) == holdingOffClaudeCode)
        #expect(arming.reapplyEvent(at: Recorded.start + 4) == holdingOffClaudeCode)
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 86400) == holdingOffClaudeCode)
        #expect(arming.heldOffAgents == [agent(a)])
    }

    @Test("a disarm chosen with the lid closed is released when the lid next opens")
    func disarmWithLidClosedReleasesOnOpen() {
        sensors.lid = true
        let arming = disarmedWhileABusy()

        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3) == holdingOffClaudeCode)
        sensors.lid = false
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 5) == armed(a))
    }

    @Test("Allow Agents Again releases every held process, so a busy one arms at once")
    func allowAgentsAgainReleasesAll() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a, b]), at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)

        #expect(arming.allowAgentsAgain(at: Recorded.start + 2) == armed(a))
        #expect(arming.heldOffAgents == [])
    }

    @Test("a disarm chosen while starting up holds off what's busy at the launch pass")
    func disarmBeforeLaunchHoldsWhatsBusyAtLaunch() {
        let arming = agentArming(awaitingLaunch: true)
        arming.disarmManually(at: Recorded.start)

        #expect(arming.launch(with: snapshot(busy: [a]), watchdog: .healthy, at: Recorded.start + 3) == holdingOffClaudeCode)
        #expect(arming.heldOffAgents == [agent(a)])
    }

    @Test("a disarm whose reading couldn't read agent activity holds off what's busy at the next reading that can")
    func disarmAfterUnreadableReading() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a]), at: Recorded.start)
        arming.update(with: nil, at: Recorded.start + 2)

        #expect(arming.disarmManually(at: Recorded.start + 3) == .disarmed(.agentsUnreadable))
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 5) == holdingOffClaudeCode)
        #expect(arming.heldOffAgents == [agent(a)])
    }

    @Test("an agent armed after the disarm finishing names the held agent, and once that's released reads as no busy agent")
    func otherAgentFinishingWhileHeld() {
        let arming = disarmedWhileABusy()
        arming.update(with: snapshot(busy: [a, b]), at: Recorded.start + 3)

        #expect(
            arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3 + 100)
                == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"], armedSince: true)))
        #expect(arming.update(with: snapshot(busy: []), at: Recorded.start + 3 + 102) == .disarmed(.noBusyAgent))
    }

    @Test("an override chosen while agents are held off arms, and a busy agent outranks it again once nothing is held off")
    func overrideDuringTheHoldOff() {
        let arming = disarmedWhileABusy()
        let override = Decision.armed(.manualOverride(until: Recorded.start + 3602))

        #expect(arming.startOverride(for: 3600, at: Recorded.start + 2) == override)
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 4) == override)
        #expect(arming.heldOffAgents == [agent(a)])
        #expect(arming.update(with: snapshot(busy: []), at: Recorded.start + 6) == override)
        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 8) == armed(a))
    }

    @Test("the disarm and each release are logged with their cause")
    func heldOffLog() {
        let arming = agentArming()
        let c = Recorded.process(50001, parent: Recorded.loginShell.pid, Recorded.claudeCode.executablePath)
        arming.update(with: snapshot(busy: [a, b, c]), at: Recorded.start)
        #expect(arming.takeHeldOffLog() == [])

        arming.disarmManually(at: Recorded.start + 1)
        #expect(arming.takeHeldOffLog() == [.disarmed(holdingOff: [agent(a), agent(b), agent(c)])])

        // b exits; a and c are past their hold-off idle.
        arming.update(with: snapshot(busy: [a, c]), at: Recorded.start + 3)
        arming.update(with: snapshot(busy: [], idle: [a, c]), at: Recorded.start + 5)
        arming.update(with: snapshot(busy: [], idle: [a, c]), at: Recorded.start + 200)
        #expect(
            arming.takeHeldOffLog() == [
                .released(agent(b), because: .exited), .released(agent(a), because: .idle),
                .released(agent(c), because: .idle),
            ])
        #expect(arming.takeHeldOffLog() == [])
    }

    @Test("releases by the lid and by Allow Agents Again are logged with their cause")
    func heldOffLogLidAndAllowAgain() {
        let arming = disarmedWhileABusy()
        sensors.lid = true
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3)
        sensors.lid = false
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 5)
        #expect(
            arming.takeHeldOffLog() == [
                .disarmed(holdingOff: [agent(a)]), .released(agent(a), because: .lidOpened),
            ])

        arming.disarmManually(at: Recorded.start + 7)
        arming.allowAgentsAgain(at: Recorded.start + 8)
        #expect(
            arming.takeHeldOffLog() == [
                .disarmed(holdingOff: [agent(a)]), .released(agent(a), because: .allowedAgain),
            ])
    }

    @Test("a lid release before agent activity could be read ends the disarm's wait to say what's held off")
    func lidReleaseWhileAwaitingReading() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a]), at: Recorded.start)
        arming.update(with: nil, at: Recorded.start + 2)
        arming.disarmManually(at: Recorded.start + 3)

        sensors.lid = true
        arming.update(with: nil, at: Recorded.start + 5)
        sensors.lid = false
        arming.update(with: nil, at: Recorded.start + 7)

        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 9) == armed(a))
        #expect(arming.heldOffAgents == [])
    }

    @Test("Allow Agents Again before agent activity could be read ends the disarm's wait to say what's held off")
    func allowAgainWhileAwaitingReading() {
        let arming = agentArming()
        arming.update(with: snapshot(busy: [a]), at: Recorded.start)
        arming.update(with: nil, at: Recorded.start + 2)
        arming.disarmManually(at: Recorded.start + 3)
        arming.allowAgentsAgain(at: Recorded.start + 4)

        #expect(arming.update(with: snapshot(busy: [a]), at: Recorded.start + 6) == armed(a))
        #expect(arming.heldOffAgents == [])
    }

    @Test("a disarm before agent activity could be read is logged at once, and what it holds off at the first reading")
    func heldOffLogAwaitingReading() {
        let arming = agentArming()
        arming.update(with: nil, at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        #expect(arming.takeHeldOffLog() == [.disarmedAwaitingReading])

        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3)
        #expect(arming.takeHeldOffLog() == [.heldOffAtFirstReading([agent(a)])])
    }

    @Test("a session the app armed for after the disarm, ending while a held agent is still busy, is logged as no busy agent")
    func sessionAfterTheDisarmEndsAsNoBusyAgent() throws {
        let arming = disarmedWhileABusy()
        sensors.lid = true
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 3)
        #expect(arming.update(with: snapshot(busy: [a, b]), at: Recorded.start + 5) == armed(b))

        // b finishes while a is still held off.
        let live = arming.update(with: snapshot(busy: [a]), at: Recorded.start + 105)
        #expect(live.description == "disarmed: you disarmed; holding off Claude Code until it's idle or the lid opens")
        sensors.lid = false
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 200)

        let session = try #require(sessionLog.sessions.first)
        #expect(session.disarm?.reason == "no watched agent is busy")
    }

    @Test("a session the user disarms is logged as the plain disarm, even while agents are held off")
    func userDisarmedSessionIsLoggedAsTheDisarm() throws {
        let arming = agentArming()
        sensors.lid = true
        arming.update(with: snapshot(busy: [a]), at: Recorded.start)
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 100)
        arming.disarmManually(at: Recorded.start + 101)
        sensors.lid = false
        arming.update(with: snapshot(busy: [a]), at: Recorded.start + 200)

        let session = try #require(sessionLog.sessions.first)
        #expect(session.disarm?.reason == "you disarmed")
    }

    @Test("the session log, and so the lid-open summary, records a held-off disarm as the plain disarm")
    func sessionLogRecordsPlainDisarm() {
        let at = Recorded.start

        #expect(
            SessionDisarm(.userDisarmedHoldingOff(agents: ["Claude Code"]), at: at) == SessionDisarm(.userDisarmed, at: at))
    }

    @Test("the log's messages name each process and the cause")
    func heldOffLogMessages() {
        let claude = agent(a)
        let codex = BusyAgent(name: "Codex", pid: 81000, startTime: Recorded.start)

        #expect(
            HeldOffEvent.disarmed(holdingOff: [claude, codex]).description
                == "disarm chosen; holding off Claude Code (48962), Codex (81000)")
        #expect(HeldOffEvent.disarmed(holdingOff: []).description == "disarm chosen; no watched agent is busy to hold off")
        #expect(
            HeldOffEvent.disarmedAwaitingReading.description
                == "disarm chosen; agent activity can't be read, so the next reading that can says what's held off")
        #expect(
            HeldOffEvent.heldOffAtFirstReading([claude]).description
                == "holding off Claude Code (48962), busy at the first reading since the disarm")
        #expect(
            HeldOffEvent.heldOffAtFirstReading([]).description
                == "no watched agent busy to hold off at the first reading since the disarm")
        #expect(
            HeldOffEvent.released(claude, because: .idle).description
                == "no longer holding off Claude Code (48962): it's idle")
        #expect(
            HeldOffEvent.released(claude, because: .exited).description
                == "no longer holding off Claude Code (48962): it exited")
        #expect(
            HeldOffEvent.released(claude, because: .lidOpened).description
                == "no longer holding off Claude Code (48962): the lid opened")
        #expect(
            HeldOffEvent.released(claude, because: .allowedAgain).description
                == "no longer holding off Claude Code (48962): you chose Allow Agents Again")
    }
}
