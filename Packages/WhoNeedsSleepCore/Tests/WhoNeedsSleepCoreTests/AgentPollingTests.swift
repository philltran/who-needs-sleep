import Foundation
import Testing
import WhoNeedsSleepCore

/// Readings the test finishes by hand, or never.
@MainActor
final class FakeSnapshotReader: SnapshotReader {
    private var pending: [@MainActor @Sendable (SystemSnapshot?, Uptime) -> Void] = []
    private(set) var started = 0
    private(set) var mostInFlight = 0
    var inFlight: Int { pending.count }

    func start(onFinish: @escaping @MainActor @Sendable (SystemSnapshot?, Uptime) -> Void) {
        started += 1
        pending.append(onFinish)
        mostInFlight = max(mostInFlight, pending.count)
    }

    /// Finishes the reading that has been going longest.
    func finish(_ snapshot: SystemSnapshot?, at now: Uptime) {
        guard !pending.isEmpty else { return }
        pending.removeFirst()(snapshot, now)
    }
}

/// The app around the polling, in virtual time: it polls every 2 s, and a
/// reading takes 0.1 s unless `stalled`. `elapsed` counts uptime; the wall
/// clock also counts time asleep. The watchdog answers at once unless
/// `watchdogAnswers` is false.
@MainActor
final class PollingApp: AgentPollingApp {
    static let bootUptime: Uptime = 8_000
    let calls = CallLog()
    let journal: FakeJournal
    let sensors = FakeSafetySensors()
    let settings = InMemorySettingsStore()
    let reader = FakeSnapshotReader()
    let arming: AgentArming
    private(set) var polling: AgentPolling!

    /// What a reading finds; nil for one that fails.
    var system: SystemSnapshot?
    var stalled = false
    var watchdogAnswers = true

    private(set) var elapsed: Uptime = 0
    private var asleep: TimeInterval = 0
    private var nextPoll: Uptime = 0
    private(set) var events: [LogEvent] = []
    private(set) var firstReadings = 0
    private(set) var publishes = 0
    private(set) var launched = false

    init(system: SystemSnapshot?) {
        self.system = system
        journal = FakeJournal(calls)
        arming = AgentArming(
            watching: settings,
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .unhealthy(.notResponding), bootTime: FakeBootTime(booted: Recorded.start - 86400), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: FakeSessionLog(),
            openSessionJournal: FakeOpenSessionJournal(), awaitingLaunch: true)
        polling = AgentPolling(
            arming: arming, reader: reader, app: self, uptime: { [unowned self] in uptime }, date: { [unowned self] in now })
    }

    var uptime: Uptime { Self.bootUptime + elapsed }
    var now: Date { Recorded.start + elapsed + asleep }
    var state: Decision { arming.controller.state }

    /// Polls until `end`, counted from the start, and stops there.
    func run(until end: Uptime) {
        while nextPoll <= end {
            elapsed = max(elapsed, nextPoll)
            polling.poll()
            if !stalled, reader.inFlight > 0 {
                elapsed += 0.1
                finish()
            }
            nextPoll += 2
        }
        elapsed = max(elapsed, end)
    }

    /// The next poll comes this much later, as when macOS stretches timers.
    func delayPolls(by delay: Uptime) { nextPoll += delay }

    func sleep(_ duration: TimeInterval) { asleep += duration }

    /// The reading in flight finishes now, finding `system`, or finished
    /// `finishedAt` after the start and only reaches the app now.
    func finish(at finishedAt: Uptime? = nil) { reader.finish(system, at: Self.bootUptime + (finishedAt ?? elapsed)) }

    func watchdogAnswered() {
        polling.launch(watchdog: .healthy)
        launched = true
    }

    func readSettings() { arming.watch(from: settings) }

    func firstReadingCompleted() {
        firstReadings += 1
        if watchdogAnswers { watchdogAnswered() }
    }

    func publish() { publishes += 1 }
    func record(_ event: LogEvent) { events.append(event) }
}

/// What the app does while a reading of the running processes is slow or never
/// returns (#92): the last answer stands for 2 minutes of uptime, and then
/// agent activity counts as unreadable.
@MainActor
@Suite("Polling through a stalled process reading")
struct AgentPollingTests {
    static let agent = Recorded.claudeCode
    static let busy = SystemSnapshot(
        processes: [Recorded.loginShell, agent, Recorded.claudeShell(parent: agent, command: "sleep 240")], assertions: [])
    static let idle = SystemSnapshot(processes: [Recorded.loginShell, agent], assertions: [])
    /// Another Claude Code session, busy while `agent` is idle.
    static let other = Recorded.process(50000, parent: Recorded.loginShell.pid, agent.executablePath)
    static let otherBusy = SystemSnapshot(
        processes: [Recorded.loginShell, agent, other, Recorded.claudeShell(parent: other, command: "sleep 240")],
        assertions: [])

    let armed = Decision.armed(.agent(name: "Claude Code", pid: Self.agent.pid))
    let idleState = Decision.disarmed(.noBusyAgent)
    let unreadable = Decision.disarmed(.agentsUnreadable)

    /// Launched and read once a poll up to 10 s; the poll at 12 s starts a
    /// reading that doesn't return, so the limit passes at 130.1 s.
    func stalledApp(_ system: SystemSnapshot) -> PollingApp {
        let app = PollingApp(system: system)
        app.run(until: 10)
        app.stalled = true
        return app
    }

    // MARK: The limit

    @Test("armed when a reading never returns, the app stays armed up to 2 minutes and disarms within a poll after")
    func armedStall() {
        let app = stalledApp(Self.busy)
        #expect(app.state == armed)

        app.run(until: 130)
        #expect(app.state == armed)
        app.run(until: 132)
        #expect(app.state == unreadable)
        app.run(until: 3_600)
        #expect(app.state == unreadable)
        #expect(MenuBarIndicator(state: app.state).look == .warningWillSleep)
    }

    @Test("disarmed when a reading never returns, the app doesn't arm, and past the limit says it can't read agent activity")
    func disarmedStall() {
        let app = stalledApp(Self.idle)
        app.system = Self.busy

        app.run(until: 130)
        #expect(app.state == idleState)
        app.run(until: 132)
        #expect(app.state == unreadable)
    }

    @Test("a manual override keeps the app armed past the limit, and one chosen past it arms")
    func overrideStall() {
        let app = stalledApp(Self.idle)
        app.arming.startOverride(for: nil, at: app.now)
        app.run(until: 600)
        #expect(app.state == .armed(.manualOverride(until: nil)))

        app.arming.disarmManually(at: app.now)
        app.run(until: 610)
        #expect(app.state == unreadable)
        let end = app.now + 60
        app.arming.startOverride(for: 60, at: app.now)
        #expect(app.state == .armed(.manualOverride(until: end)))
        app.run(until: 680)
        #expect(app.state == unreadable)
    }

    @Test("time asleep doesn't count towards the limit, and the wait still ends")
    func sleepDuringStall() {
        let app = stalledApp(Self.busy)
        app.run(until: 60)
        app.sleep(8 * 3600)

        app.run(until: 130)
        #expect(app.state == armed)
        app.run(until: 132)
        #expect(app.state == unreadable)
    }

    @Test("a reading that fails disarms at once, and the next that can be read arms")
    func failedReading() {
        let app = PollingApp(system: Self.busy)
        app.run(until: 10)
        app.system = nil
        app.run(until: 12)
        #expect(app.state == unreadable)

        app.system = Self.busy
        app.run(until: 14)
        #expect(app.state == armed)
        #expect(app.events == [])
    }

    @Test("no second reading starts while one is in flight")
    func oneReadingAtATime() {
        let app = stalledApp(Self.busy)
        app.run(until: 12)
        let started = app.reader.started
        app.run(until: 600)

        #expect(app.reader.started == started)
        #expect(app.reader.mostInFlight == 1)
    }

    // MARK: A stalled reading that finishes

    @Test("one that finishes within the limit is used", arguments: [true, false])
    func finishesWithinLimit(findsBusy: Bool) {
        // Its hold-off, begun at the last reading, is over by then.
        let app = stalledApp(findsBusy ? Self.idle : Self.busy)
        app.run(until: 129)
        app.system = findsBusy ? Self.busy : Self.idle
        app.finish()

        #expect(app.state == (findsBusy ? armed : idleState))
        app.stalled = false
        app.run(until: 140)
        #expect(app.state == (findsBusy ? armed : idleState))
        #expect(!app.events.contains(.agentReadLimitPassed))
    }

    @Test("one that finishes past the limit is dropped, and a new one starts at once and decides", arguments: [true, false])
    func finishesPastLimit(newFindsBusy: Bool) {
        let app = stalledApp(newFindsBusy ? Self.idle : Self.busy)
        app.run(until: 300)
        let started = app.reader.started

        app.system = newFindsBusy ? Self.idle : Self.busy
        app.finish()
        #expect(app.state == unreadable)
        #expect(app.reader.started == started + 1)
        #expect(app.reader.inFlight == 1)

        app.system = newFindsBusy ? Self.busy : Self.idle
        app.finish()
        #expect(app.state == (newFindsBusy ? armed : idleState))
    }

    @Test("one that finishes past the limit before a poll has seen it pass is dropped too, and disarms")
    func finishesBetweenPollsPastLimit() {
        let app = stalledApp(Self.busy)
        app.run(until: 130.5)
        #expect(app.state == armed)

        app.finish()
        #expect(app.state == unreadable)
        #expect(app.reader.inFlight == 1)
    }

    @Test("two stalls in a row: the second is waited for no longer than 2 minutes, and its late result is dropped too")
    func twoStalls() {
        let app = stalledApp(Self.busy)
        app.run(until: 200)
        app.finish()

        app.run(until: 400)
        #expect(app.state == unreadable)
        let started = app.reader.started
        app.finish()
        #expect(app.state == unreadable)
        #expect(app.reader.started == started + 1)

        app.finish()
        #expect(app.state == armed)
        // The next stall gets its own 2 minutes.
        app.run(until: 519)
        #expect(app.state == armed)
        app.run(until: 522)
        #expect(app.state == unreadable)
    }

    @Test("a quick reading after late polls is used, however long ago the last one was")
    func latePolls() {
        let app = PollingApp(system: Self.idle)
        app.run(until: 10)
        app.delayPolls(by: 600)
        app.system = Self.busy
        app.run(until: 613)

        #expect(app.state == armed)
        #expect(app.events == [])
    }

    @Test("a normal reading that starts long after the last one isn't a stall when the next poll finds it still going")
    func latePollsAndReadingStillGoing() {
        let app = PollingApp(system: Self.idle)
        app.run(until: 10)
        app.delayPolls(by: 600)
        app.stalled = true
        app.system = Self.busy
        app.run(until: 614.5)
        #expect(app.reader.inFlight == 1)
        #expect(app.state == idleState)
        #expect(app.events == [])

        app.finish()
        #expect(app.state == armed)
        #expect(app.events == [])
    }

    @Test("that reading still counts as stalled once it's slow, so the wait ends")
    func latePollsAndStall() {
        let app = PollingApp(system: Self.idle)
        app.run(until: 10)
        app.delayPolls(by: 600)
        app.stalled = true
        app.run(until: 618)

        #expect(app.state == unreadable)
        #expect(app.events == [.agentReadSlow(after: 6), .agentReadLimitPassed])
    }

    @Test("an answer older than the limit never arms, though the reading in flight isn't stalled yet")
    func oldAnswerDoesntArm() {
        let hot = Decision.disarmed(.safetyRule(.thermal(.critical)))
        let app = PollingApp(system: Self.busy)
        app.sensors.thermalLevel = .critical
        app.run(until: 10)
        #expect(app.state == hot)

        app.delayPolls(by: 600)
        app.sensors.thermalLevel = .nominal
        app.stalled = true
        app.run(until: 614.5)
        #expect(app.state == hot)
        app.system = Self.idle
        app.finish()
        #expect(app.state == idleState)
    }

    @Test("a slow reading after a dropped one is used, so a Mac with slow readings recovers")
    func slowReadingAfterDropped() {
        let app = stalledApp(Self.busy)
        app.run(until: 200)
        app.finish()
        app.run(until: 210)
        #expect(app.state == unreadable)

        app.finish()
        #expect(app.state == armed)
    }

    @Test("a quick reading that a busy main actor hands over past the limit is as old as that, so it's dropped")
    func quickReadingDeliveredLate() {
        let app = stalledApp(Self.busy)
        app.run(until: 12)
        app.delayPolls(by: 600)
        app.run(until: 135)
        app.finish(at: 15)

        #expect(app.state == unreadable)
        #expect(app.reader.inFlight == 1)
    }

    // MARK: What later readings rely on

    @Test("a hold-off running when the stall began neither runs out nor starts again on the old reading")
    func holdOffThroughStall() {
        let app = PollingApp(system: Self.busy)
        app.run(until: 10)
        app.system = Self.idle
        app.run(until: 20)
        app.stalled = true

        // Last active at 10.1 s, so 90 s later it's over, but no reading says so.
        app.run(until: 110)
        #expect(app.state == armed)
        app.finish()
        #expect(app.state == idleState)
    }

    @Test("a hold-off still running when the reading finishes ends when it would have")
    func holdOffNotRestarted() {
        let app = PollingApp(system: Self.busy)
        app.run(until: 10)
        app.system = Self.idle
        app.run(until: 20)
        app.stalled = true
        app.run(until: 60)
        app.finish()
        app.stalled = false

        app.run(until: 99)
        #expect(app.state == armed)
        app.run(until: 102)
        #expect(app.state == idleState)
    }

    @Test("held-off agents are still held off after a stall past the limit, and released by the first new reading that shows them idle")
    func heldOffThroughStall() {
        let holding = Decision.disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"]))
        let app = stalledApp(Self.busy)
        app.arming.disarmManually(at: app.now)
        app.run(until: 130)
        #expect(app.state == holding)
        app.run(until: 300)
        #expect(app.state == unreadable)
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])

        app.finish()
        app.finish()
        #expect(app.state == holding)

        app.system = Self.idle
        app.stalled = false
        app.run(until: 302)
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])
        app.run(until: 400)
        #expect(app.state == .disarmed(.userDisarmed))
        #expect(app.arming.heldOffAgents == [])
    }

    @Test("a disarm during a stall holds off the agents of the last answer")
    func disarmWithinLimit() {
        let app = stalledApp(Self.busy)
        app.run(until: 60)
        app.arming.disarmManually(at: app.now)
        #expect(app.state == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])

        app.system = Self.otherBusy
        app.finish()
        #expect(app.state == .armed(.agent(name: "Claude Code", pid: Self.other.pid)))
    }

    @Test("a disarm past the limit holds off the agents the next used reading finds busy, not those of the last answer")
    func disarmPastLimit() {
        let app = stalledApp(Self.busy)
        app.run(until: 300)
        app.arming.disarmManually(at: app.now)
        #expect(app.arming.heldOffAgents == [])

        // Dropped, so what it shows isn't held off either.
        app.finish()
        #expect(app.arming.heldOffAgents == [])
        app.system = Self.otherBusy
        app.finish()
        #expect(app.state == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.other.pid])
    }

    @Test("a held-off T3 Code covers its session through a stall, and at the first new reading after it")
    func coverThroughStall() {
        let session = Recorded.process(
            74100, parent: Recorded.t3CodeServer.pid, Recorded.claudeCode.executablePath, ["--output-format", "stream-json"])
        func t3(sessionRuns: Bool) -> SystemSnapshot {
            SystemSnapshot(
                processes: Recorded.idleT3Code + [session, Recorded.t3CodeRequest]
                    + (sessionRuns ? [Recorded.claudeShell(parent: session, command: "sleep 240")] : []),
                assertions: [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventUserIdleSystemSleep")])
        }
        let holding = Decision.disarmed(.userDisarmedHoldingOff(agents: ["T3 Code"]))
        let app = PollingApp(system: t3(sessionRuns: false))
        app.run(until: 10)
        app.arming.disarmManually(at: app.now)
        app.system = t3(sessionRuns: true)
        app.run(until: 20)
        #expect(app.state == holding)

        app.stalled = true
        app.run(until: 130)
        #expect(app.state == holding)
        app.run(until: 300)
        #expect(app.state == unreadable)
        app.finish()
        app.finish()
        #expect(app.state == holding)
    }

    @Test("after a stall, Codex's command that ended meanwhile counts from the new reading; with none ended, Codex reads idle")
    func codexBaselineThroughStall() {
        func codex(reaped: UInt64) -> SystemSnapshot {
            var snapshot = SystemSnapshot(processes: Recorded.idleCodex, assertions: [])
            for index in snapshot.processes.indices where snapshot.processes[index] == Recorded.codexAppServer {
                snapshot.processes[index].reapedChildrenElapsed = reaped
            }
            return snapshot
        }
        for ended in [true, false] {
            let app = stalledApp(codex(reaped: 1_000))
            #expect(app.state == idleState)
            app.run(until: 600)
            app.system = codex(reaped: ended ? 2_000 : 1_000)
            // The dropped reading shows the command too, but moves no baseline.
            app.finish()
            app.finish()
            #expect(app.state == (ended ? .armed(.agent(name: "Codex", pid: Recorded.codexCLI.pid)) : idleState))

            // For one hold-off at the most.
            app.stalled = false
            app.run(until: 902)
            #expect(app.state == idleState)
        }
    }

    // MARK: What goes on during a stall

    @Test("a safety rule still fires while disarmed or armed by the last answer, and its latch ends when the lid opens")
    func safetyRulesDuringStall() {
        let app = stalledApp(Self.busy)
        app.run(until: 20)
        app.sensors.lid = true
        app.sensors.thermalLevel = .critical
        app.run(until: 22)
        #expect(app.state == .disarmed(.latched(.thermal(.critical))))

        app.sensors.thermalLevel = .nominal
        app.run(until: 30)
        #expect(app.state == .disarmed(.latched(.thermal(.critical))))
        // The last answer still stands, so the app arms for it again.
        app.sensors.lid = false
        app.run(until: 32)
        #expect(app.state == armed)
    }

    @Test("the settings are read at every poll, and an agent no longer watched disarms without waiting for the reading")
    func uncheckedDuringStall() throws {
        let app = stalledApp(Self.busy)
        app.run(until: 20)
        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: "Codex", isWatched: true, holdOff: 300, source: .builtIn)], in: app.settings)

        app.run(until: 22)
        #expect(app.state == idleState)
    }

    @Test("unchecking a held-off agent during a stall releases it at that poll, within the limit and past it")
    func uncheckedHeldOffDuringStall() throws {
        for time in [20.0, 300] {
            let app = stalledApp(Self.busy)
            app.arming.disarmManually(at: app.now)
            app.run(until: time)
            #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])
            _ = app.arming.takeHeldOffLog()

            try watchOnly("Codex", in: app)
            app.run(until: time + 2)
            #expect(app.arming.heldOffAgents == [])
            #expect(app.arming.takeHeldOffLog().map(\.description) == ["no longer holding off Claude Code (48962): it's idle"])
        }
    }

    @Test("unchecking a held-off T3 Code during a stall ends its cover, so its busy session arms")
    func uncheckedT3DuringStall() throws {
        let session = Recorded.process(
            74100, parent: Recorded.t3CodeServer.pid, Recorded.claudeCode.executablePath, ["--output-format", "stream-json"])
        let app = PollingApp(
            system: SystemSnapshot(
                processes: Recorded.idleT3Code + [session, Recorded.t3CodeRequest],
                assertions: [PowerAssertion(pid: Recorded.t3CodeRequest.pid, type: "PreventUserIdleSystemSleep")]))
        app.run(until: 10)
        app.arming.disarmManually(at: app.now)
        app.system?.processes.append(Recorded.claudeShell(parent: session, command: "sleep 240"))
        app.run(until: 20)
        app.stalled = true
        app.run(until: 30)
        #expect(app.state == .disarmed(.userDisarmedHoldingOff(agents: ["T3 Code"])))

        try watchOnly("Claude Code", in: app)
        app.run(until: 32)
        #expect(app.state == .armed(.agent(name: "Claude Code", pid: session.pid)))
    }

    func watchOnly(_ name: String, in app: PollingApp) throws {
        try WatchedAgentSettings.store(
            rows: [WatchedAgentRow(name: name, isWatched: true, holdOff: 90, source: .builtIn)], in: app.settings)
    }

    @Test("a watched-agent list that turns unreadable during a stall disarms and warns, as without one")
    func unreadableListDuringStall() {
        let app = stalledApp(Self.busy)
        app.run(until: 20)
        app.settings.set(Data("not json".utf8), forKey: WatchedAgentSettings.key)

        app.run(until: 22)
        #expect(app.state == idleState)
        #expect(app.arming.watchedAgentsUnreadable)
    }

    @Test("a stall while arming waits for the watchdog after the lid guard's first open applies nothing until it's heard")
    func stallWhileAwaitingWatchdog() {
        for (time, expected) in [(100.0, armed), (300, unreadable)] {
            let app = stalledApp(Self.busy)
            app.arming.controller.apply(idleState, override: nil, sessionStart: nil, at: app.now)
            app.arming.awaitWatchdog()
            app.run(until: time)
            #expect(app.state == idleState)

            app.arming.watchdogHeard(.healthy, at: app.now)
            #expect(app.state == expected)
        }
    }

    @Test("every poll during a stall publishes, so the menu and wns status keep up")
    func publishesDuringStall() {
        let app = stalledApp(Self.busy)
        app.run(until: 12)
        let before = app.publishes
        app.run(until: 32)

        #expect(app.publishes == before + 10)
    }

    // MARK: Launch and quitting

    @Test("until a reading has completed since launch there's no launch pass, however long it takes, and then it's used")
    func firstReadingStalls() {
        let app = PollingApp(system: Self.busy)
        app.journal.preload(JournalEntry(armedAt: Recorded.start - 600, reason: .agent(name: "Claude Code", pid: 48962)))
        app.stalled = true
        app.run(until: 600)

        // The app asks the watchdog, and so sends its first heartbeat, only
        // once told of a first reading.
        #expect(app.firstReadings == 0)
        app.polling.launch(watchdog: .healthy)
        #expect(app.calls.entries == [])
        #expect(app.state == idleState)
        #expect(!app.events.contains(.agentReadLimitPassed))

        app.finish()
        #expect(app.firstReadings == 1)
        #expect(app.state == armed)
    }

    @Test("a first reading that fails still leads to the launch pass, which clears what an earlier run left")
    func firstReadingFails() {
        let app = PollingApp(system: nil)
        app.run(until: 1)

        #expect(app.state == unreadable)
        #expect(app.calls.entries == ["disarm", "clear journal"])
    }

    /// An app relaunched by the watchdog, which hasn't answered it yet.
    func relaunchedApp(_ system: SystemSnapshot) -> PollingApp {
        let app = PollingApp(system: system)
        app.journal.preload(JournalEntry(armedAt: Recorded.start - 600, reason: .agent(name: "Claude Code", pid: 48962)))
        app.watchdogAnswers = false
        return app
    }

    @Test("a relaunched app that finds the agent between two commands while it waits for the watchdog resumes armed")
    func launchKeepsHoldOff() {
        let app = relaunchedApp(Self.busy)
        app.run(until: 1)
        app.system = Self.idle
        app.run(until: 7)
        #expect(app.calls.entries == [])

        app.watchdogAnswered()
        #expect(app.firstReadings == 1)
        #expect(app.state == armed)
        #expect(app.calls.entries == ["write journal", "acquire", "arm"])
        // Counted from the reading that saw it busy, at 0.1 s.
        app.run(until: 89)
        #expect(app.state == armed)
        app.run(until: 92)
        #expect(app.state == idleState)
    }

    @Test("an agent whose hold-off ran out while the launch pass waited for the watchdog doesn't arm")
    func launchAfterHoldOff() {
        let app = relaunchedApp(Self.busy)
        app.run(until: 100)
        app.system = Self.idle
        app.run(until: 200)
        app.watchdogAnswered()

        #expect(app.state == .disarmed(.recoveredAfterCrash))
    }

    @Test("a launch pass long after its last reading starts no new hold-off")
    func launchStartsNoHoldOff() {
        let app = relaunchedApp(Self.busy)
        app.run(until: 1)
        app.stalled = true
        app.run(until: 115)
        app.watchdogAnswered()
        #expect(app.state == armed)

        app.system = Self.idle
        app.finish()
        #expect(app.state == idleState)
    }

    @Test("a reading that fails just before the launch pass makes agent activity unreadable for it")
    func failedReadingBeforeLaunch() {
        let app = relaunchedApp(Self.busy)
        app.run(until: 1)
        app.system = nil
        app.run(until: 2)
        app.watchdogAnswered()

        #expect(app.state == unreadable)
    }

    @Test("an agent unchecked while the launch pass waits on a stalled reading doesn't arm at it")
    func uncheckedBeforeLaunch() throws {
        let app = relaunchedApp(Self.busy)
        app.run(until: 1)
        app.stalled = true
        app.run(until: 3)
        try watchOnly("Codex", in: app)
        app.run(until: 5)
        app.watchdogAnswered()

        #expect(app.state == .disarmed(.recoveredAfterCrash))
    }

    @Test("a disarm before the launch pass holds off the agents busy at the last reading, until one shows them idle")
    func disarmBeforeLaunch() {
        let app = relaunchedApp(Self.busy)
        app.run(until: 1)
        app.arming.disarmManually(at: app.now)
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])
        app.system = Self.otherBusy
        app.run(until: 7)
        app.watchdogAnswered()

        // Still in its hold-off, so still held off; the other one isn't.
        #expect(app.arming.heldOffAgents.map(\.pid) == [Self.agent.pid])
        #expect(app.state == .armed(.agent(name: "Claude Code", pid: Self.other.pid)))
    }

    @Test("a disarm before the first reading holds off what that reading finds busy")
    func disarmBeforeFirstReading() {
        let app = relaunchedApp(Self.busy)
        app.arming.disarmManually(at: app.now)
        app.run(until: 1)
        app.watchdogAnswered()

        #expect(app.state == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
    }

    @Test("a stall that starts while the launch pass waits for the watchdog: the last reading counts up to the limit, and not after")
    func stallBeforeLaunchPass() {
        for (time, expected) in [(100.0, armed), (300, unreadable)] {
            let app = PollingApp(system: Self.busy)
            app.watchdogAnswers = false
            app.run(until: 10)
            app.stalled = true
            app.run(until: time)
            app.watchdogAnswered()
            #expect(app.state == expected)

            // The stall goes on after the launch pass, and still ends.
            app.run(until: max(time, 132))
            #expect(app.state == unreadable)
            app.finish()
            app.finish()
            #expect(app.state == armed)
        }
    }

    @Test("once quitting, a stalled reading that finishes changes nothing and no other starts")
    func quitDuringStall() {
        for time in [60.0, 300] {
            let app = stalledApp(Self.busy)
            app.run(until: time)
            app.polling.stop()
            app.arming.controller.disarmForQuit()
            let started = app.reader.started
            let publishes = app.publishes

            app.finish()
            app.run(until: time + 200)
            app.polling.launch(watchdog: .healthy)
            #expect(app.state == .disarmed(.quit))
            #expect(app.reader.started == started)
            #expect(app.publishes == publishes)
        }
    }

    // MARK: Logging

    @Test("a slow reading, the limit passing and how long it took are each logged once")
    func logsOnce() {
        let app = stalledApp(Self.busy)
        app.run(until: 16)
        #expect(app.events == [])
        app.run(until: 100)
        #expect(app.events == [.agentReadSlow(after: 6)])
        app.run(until: 400)
        #expect(app.events == [.agentReadSlow(after: 6), .agentReadLimitPassed])

        app.finish()
        app.finish()
        app.stalled = false
        app.run(until: 420)
        #expect(app.events == [.agentReadSlow(after: 6), .agentReadLimitPassed, .agentReadFinished(after: 388)])
    }

    @Test("a slow reading within the limit logs how long it took, and a later stall is logged again")
    func logsEachStall() {
        let app = stalledApp(Self.busy)
        app.run(until: 30)
        app.finish()
        app.stalled = false
        app.run(until: 40)
        app.stalled = true
        app.run(until: 200)

        #expect(
            app.events == [
                .agentReadSlow(after: 6), .agentReadFinished(after: 18), .agentReadSlow(after: 6), .agentReadLimitPassed,
            ])
    }

    /// Otherwise a Mac where every reading is slow would fill the event log.
    @Test("while readings go on being slow, one no slower than those logged isn't logged")
    func slowReadingsInARow() {
        let app = stalledApp(Self.busy)
        for end in stride(from: 20.0, through: 200, by: 10) {
            app.run(until: end)
            app.finish()
        }

        #expect(app.events == [.agentReadSlow(after: 6), .agentReadFinished(after: 8)])
    }
}
