import Foundation
import Testing
import WhoNeedsSleepCore

/// Lid-closed sessions on the arming path: each recorded in the session log
/// when it ends, and the open one journaled so a relaunch in the same boot
/// resumes its clocks.
@MainActor
@Suite("Session recording")
struct SessionRecordingTests {
    let calls = CallLog()
    let journal: FakeJournal
    let sensors = FakeSafetySensors()
    let sessionLog = FakeSessionLog()
    let openSession = FakeOpenSessionJournal()
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)
    let start = Recorded.start

    init() {
        journal = FakeJournal(calls)
    }

    func agentArming(bootedAt: Date? = Recorded.start - 86400) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: bootedAt), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog, openSessionJournal: openSession)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    /// Closes the lid on battery, as when the Mac goes into a bag.
    func intoTheBag(percent: Int = 80) {
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: percent)
    }

    @Test("a session the battery cap ends is recorded with every field, ending when the app disarmed")
    func recordsEveryField() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        // The session starts at the first reading armed.
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .fair
        arming.update(with: working, at: start + 600)
        sensors.thermalLevel = .nominal
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 60)
        arming.update(with: working, at: start + 3600)
        #expect(sessionLog.sessions.isEmpty)

        #expect(arming.update(with: working, at: start + 7202) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        arming.update(with: working, at: start + 7204)

        #expect(
            sessionLog.sessions == [
                LidClosedSession(
                    start: start + 2, end: start + 7202, armingReason: claudeCode,
                    disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202),
                    batteryAtStart: 80, batteryAtEnd: 60, peakThermal: .fair, networkEvents: [], deskMode: false)
            ])
        #expect(sessionLog.sessions.first?.batteryUsed == 20)
    }

    @Test("each session the log takes is counted, so the History window can show it as it's recorded")
    func countsRecordedSessions() {
        intoTheBag()
        let arming = agentArming()
        #expect(arming.sessionsRecorded == 0)
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        #expect(arming.sessionsRecorded == 0)

        sensors.lid = false
        arming.update(with: working, at: start + 600)
        #expect(arming.sessionsRecorded == 1)
        arming.update(with: working, at: start + 602)
        #expect(arming.sessionsRecorded == 1)

        sensors.lid = true
        arming.update(with: working, at: start + 800)
        sensors.lid = false
        arming.update(with: working, at: start + 900)
        #expect(sessionLog.sessions.map(\.start) == [start + 2, start + 800])
        #expect(arming.sessionsRecorded == 2)
    }

    @Test("the open session is journaled when it starts and cleared once it's recorded")
    func journalsOpenSession() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        #expect(openSession.session == nil)

        arming.update(with: working, at: start + 2)
        #expect(openSession.session?.start == start + 2)
        #expect(openSession.session?.leftDeskMode == true)

        sensors.lid = false
        arming.update(with: working, at: start + 60)

        #expect(openSession.session == nil)
        #expect(sessionLog.sessions.map(\.start) == [start + 2])
    }

    @Test("a journal write that failed is retried at the next reading, once")
    func retriesWrite() {
        intoTheBag()
        openSession.failsWrite = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        #expect(openSession.session == nil)
        arming.update(with: working, at: start + 4)
        #expect(openSession.writes == 2)

        openSession.failsWrite = false
        arming.update(with: working, at: start + 6)

        #expect(openSession.writes == 3)
        #expect(openSession.session?.start == start + 2)
        arming.update(with: working, at: start + 8)
        #expect(openSession.writes == 3)
    }

    @Test("a journal clear that failed is retried at the next reading outside a session")
    func retriesClear() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        openSession.failsClear = true
        sensors.lid = false
        arming.update(with: working, at: start + 600)
        #expect(openSession.session != nil)

        openSession.failsClear = false
        arming.update(with: working, at: start + 602)

        #expect(openSession.session == nil)
    }

    // MARK: The lid-open summary

    var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell], assertions: [])
    }

    @Test("opening the lid after a session the battery cap ended gives its summary, once")
    func summaryAfterCap() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 7202)
        // The Mac slept; the next reading is the lid opening.
        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        let summary = try #require(arming.takeLidOpenSummary())

        #expect(summary.session == sessionLog.sessions.last)
        #expect(summary.session.end == start + 7202)
        #expect(summary.session.disarm == SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202))
        #expect(arming.takeLidOpenSummary() == nil)
        arming.update(with: working, at: start + 9002)
        #expect(arming.takeLidOpenSummary() == nil)
    }

    @Test("opening the lid while armed ends the session there, with no disarm to name")
    func summaryWhileArmed() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.lid = false
        arming.update(with: working, at: start + 300)

        let summary = try #require(arming.takeLidOpenSummary())

        #expect(summary.session.end == start + 300)
        #expect(summary.session.disarm == nil)
    }

    @Test("a session of a minute or less gives no summary")
    func noSummaryWhenShort() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.lid = false
        arming.update(with: working, at: start + 62)

        #expect(arming.takeLidOpenSummary() == nil)
        #expect(sessionLog.sessions.count == 1)
    }

    @Test("a desk-mode session gives no summary, but is still recorded")
    func noSummaryInDeskMode() {
        sensors.lid = true
        sensors.externalDisplay = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 3600)
        #expect(arming.deskMode)
        sensors.lid = false
        arming.update(with: working, at: start + 3602)

        #expect(arming.takeLidOpenSummary() == nil)
        #expect(sessionLog.sessions.map(\.deskMode) == [true])
    }

    @Test("leaving desk mode in the session gives a summary")
    func summaryAfterUndock() {
        sensors.lid = true
        sensors.externalDisplay = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.externalDisplay = false
        arming.update(with: working, at: start + 600)
        sensors.lid = false
        arming.update(with: working, at: start + 602)

        #expect(arming.takeLidOpenSummary()?.session.deskMode == false)
    }

    @Test("with two sessions in one lid closure, the summary is the latest one's")
    func latestSessionOnly() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        // The user disarms with the lid closed; the agent is busy again later.
        arming.disarmManually(at: start + 3600)
        arming.update(with: idle, at: start + 3602)
        arming.update(with: working, at: start + 4000)
        arming.update(with: working, at: start + 4002)
        sensors.lid = false
        arming.update(with: working, at: start + 4302)

        let summary = try #require(arming.takeLidOpenSummary())

        #expect(sessionLog.sessions.map(\.start) == [start + 2, start + 4002])
        #expect(sessionLog.sessions.first?.disarm == SessionDisarm(.userDisarmed, at: start + 3600))
        #expect(summary.session.start == start + 4002)
    }

    @Test("when the latest session of the lid closure was a minute or less, there's no summary")
    func latestTooShort() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.disarmManually(at: start + 3600)
        arming.update(with: idle, at: start + 3602)
        arming.update(with: working, at: start + 4000)
        arming.update(with: working, at: start + 4002)
        sensors.lid = false
        arming.update(with: working, at: start + 4030)

        #expect(arming.takeLidOpenSummary() == nil)
    }

    @Test("a session from an earlier lid closure isn't summarised at a later one")
    func earlierClosureNotSummarised() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.lid = false
        arming.update(with: working, at: start + 600)
        _ = arming.takeLidOpenSummary()

        sensors.lid = true
        arming.update(with: idle, at: start + 700)
        sensors.lid = false
        arming.update(with: idle, at: start + 800)

        #expect(arming.takeLidOpenSummary() == nil)
    }

    @Test("a fail-closed disarm in effect when the lid opens is named, with when the Mac slept")
    func failClosedNamed() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        #expect(arming.update(with: working, at: start + 1200) == .disarmed(.thermalUnreadable))
        sensors.lid = false
        arming.update(with: working, at: start + 5000)

        let summary = try #require(arming.takeLidOpenSummary())

        #expect(summary.session.end == start + 5000)
        #expect(summary.session.disarm == SessionDisarm(.thermalUnreadable, at: start + 1200))
    }

    @Test("the reading that shows the lid open, ending an armed session, counts towards its battery and peak thermal")
    func lidOpenReadingCounts() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.lid = false
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 70)
        sensors.thermalLevel = .serious
        arming.update(with: working, at: start + 600)

        let session = try #require(sessionLog.sessions.last)
        #expect(session.batteryAtEnd == 70)
        #expect(session.batteryUsed == 10)
        #expect(session.peakThermal == .serious)
    }

    @Test("a reading after a disarm ended the session doesn't count towards it")
    func readingAfterDisarmDoesntCount() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 7202)
        sensors.lid = false
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 40)
        arming.update(with: working, at: start + 9000)

        #expect(try #require(sessionLog.sessions.last).batteryAtEnd == 80)
    }

    @Test("a reading at the instant a disarm took effect ends the session without moving its battery, but its thermal counts")
    func sameInstantReadingAfterDisarm() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 70)
        #expect(arming.update(with: idle, at: start + 100) == .disarmed(.noBusyAgent))
        // A re-apply's second check reads again at the same instant (D65-2).
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 69)
        sensors.thermalLevel = .serious
        arming.recheckPolicy(at: start + 100)

        let session = try #require(sessionLog.sessions.last)
        #expect(session.end == start + 100)
        #expect(session.batteryAtEnd == 70)
        #expect(session.peakThermal == .serious)
    }

    // MARK: When the Mac slept (D15-8)

    /// A session the battery cap ends at +7202, the disarm applied.
    func cappedSession() -> AgentArming {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 7202)
        return arming
    }

    @Test("the first sleep after the disarm is when the Mac slept, seen before the session ended")
    func sleepBeforeSessionEnds() throws {
        let arming = cappedSession()
        arming.systemWillSleep(at: start + 7203)
        arming.systemWillSleep(at: start + 8000)
        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        let summary = try #require(arming.takeLidOpenSummary())
        #expect(summary.session.disarm?.sleptAt == start + 7203)
        #expect(sessionLog.sessions.map(\.disarm?.sleptAt) == [start + 7203])
    }

    @Test("a session recorded again, with when the Mac slept, is counted again, so the History window shows it")
    func countsRecordedAgain() {
        let arming = cappedSession()
        arming.update(with: working, at: start + 7204)
        let recorded = arming.sessionsRecorded
        #expect(recorded >= 1)

        arming.systemWillSleep(at: start + 7205)

        #expect(sessionLog.sessions.map(\.disarm?.sleptAt) == [start + 7205])
        #expect(arming.sessionsRecorded == recorded + 1)
    }

    @Test("a sleep seen after the reading that ended the session updates its record")
    func sleepAfterSessionEnds() throws {
        let arming = cappedSession()
        arming.update(with: working, at: start + 7204)
        #expect(sessionLog.sessions.map(\.disarm?.sleptAt) == [nil])

        arming.systemWillSleep(at: start + 7205)
        #expect(sessionLog.sessions.map(\.disarm?.sleptAt) == [start + 7205])
        #expect(sessionLog.sessions.count == 1)

        sensors.lid = false
        arming.update(with: working, at: start + 9000)
        #expect(try #require(arming.takeLidOpenSummary()).session.disarm?.sleptAt == start + 7205)
    }

    @Test("with no sleep seen, the session records none")
    func noSleepSeen() throws {
        let arming = cappedSession()
        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        #expect(try #require(arming.takeLidOpenSummary()).session.disarm?.sleptAt == nil)
    }

    @Test("a sleep while armed isn't a disarm's sleep")
    func sleepWhileArmed() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.systemWillSleep(at: start + 100)
        arming.update(with: working, at: start + 7202)
        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        #expect(try #require(arming.takeLidOpenSummary()).session.disarm?.sleptAt == nil)
    }

    @Test("the disarm time is the stretch's first disarm, though the reason changes, and the session ends at the change")
    func firstDisarmOfStretch() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        #expect(arming.update(with: working, at: start + 7000) == .disarmed(.thermalUnreadable))
        arming.systemWillSleep(at: start + 7001)
        #expect(arming.update(with: working, at: start + 7202) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        arming.update(with: working, at: start + 7204)

        let session = try #require(sessionLog.sessions.last)
        #expect(session.end == start + 7202)
        #expect(
            session.disarm
                == SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7000, sleptAt: start + 7001))
    }

    // MARK: The journaled disarm (#45)

    @Test("a disarm that starts a stretch journals the open session with it, and a will-sleep with when the Mac slept")
    func journalsStretchAndSleep() {
        let arming = cappedSession()
        let cap = SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202)
        #expect(
            openSession.session?.disarm
                == OpenSessionDisarm(stretch: cap, since: start + 7202, failClosed: false, batteryAtSince: 80))
        #expect(openSession.session?.savedAt == start + 7202)

        arming.systemWillSleep(at: start + 7203)
        let writes = openSession.writes
        arming.systemWillSleep(at: start + 8000)

        var slept = cap
        slept.sleptAt = start + 7203
        #expect(
            openSession.session?.disarm
                == OpenSessionDisarm(stretch: slept, since: start + 7202, failClosed: false, batteryAtSince: 80))
        #expect(openSession.session?.savedAt == start + 7203)
        #expect(openSession.writes == writes)
    }

    @Test("a change of reason journals the stretch with it, keeping when it began and when the Mac slept")
    func journalsReasonChange() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        arming.update(with: working, at: start + 7000)
        #expect(
            openSession.session?.disarm
                == OpenSessionDisarm(
                    stretch: SessionDisarm(.thermalUnreadable, at: start + 7000), since: start + 7000, failClosed: true,
                    batteryAtSince: 80))
        arming.systemWillSleep(at: start + 7001)

        // The reading moves with when the app took on its reason (#65).
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 75)
        #expect(arming.update(with: working, at: start + 7202) == .disarmed(.latched(.batteryCap(.seconds(7200)))))

        #expect(
            openSession.session?.disarm
                == OpenSessionDisarm(
                    stretch: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7000, sleptAt: start + 7001),
                    since: start + 7202, failClosed: false, batteryAtSince: 75))
    }

    @Test("arming again journals the open session without the stretch")
    func armingClearsStretch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        arming.update(with: working, at: start + 1200)
        #expect(openSession.session?.disarm != nil)

        sensors.thermalLevel = .nominal
        #expect(arming.update(with: working, at: start + 1202) == .armed(claudeCode))

        #expect(openSession.session?.start == start + 2)
        #expect(openSession.session?.disarm == nil)
        #expect(openSession.session?.savedAt == start + 1202)
    }

    @Test("a change of arming reason while armed doesn't journal the open session again")
    func armedReasonChangeNoWrite() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.startOverride(for: nil, at: start + 10)
        let writes = openSession.writes

        #expect(arming.update(with: idle, at: start + 20) == .armed(.manualOverride(until: nil)))

        #expect(openSession.writes == writes)
    }

    @Test("a session that started with the battery unreadable takes its first readable charge as its start")
    func batteryAtStartFilled() throws {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.powerReading = nil
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.powerUnreadable))
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 77)
        arming.update(with: working, at: start + 4)
        sensors.lid = false
        arming.update(with: working, at: start + 600)

        #expect(try #require(sessionLog.sessions.last).batteryAtStart == 77)
    }
}
