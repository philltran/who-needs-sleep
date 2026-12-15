import Foundation
import Testing
import WhoNeedsSleepCore

/// A relaunch mid-session (a crash, a watchdog relaunch, a quit) carries the
/// journaled lid-closed session's clocks on within the same boot, and fails
/// closed when the journal can't be read (ADR-0013).
@MainActor
@Suite("Session resume at launch")
struct SessionResumeTests {
    let calls = CallLog()
    let journal: FakeJournal
    let sensors = FakeSafetySensors()
    let sessionLog = FakeSessionLog()
    let openSession = FakeOpenSessionJournal()
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let cap = Decision.disarmed(.latched(.batteryCap(.seconds(7200))))
    let start = Recorded.start
    let booted = Recorded.start - 3600

    init() {
        journal = FakeJournal(calls)
        // In the bag.
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
    }

    func agentArming(bootedAt: Date?) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: bootedAt), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: sessionLog, openSessionJournal: openSession)
    }

    func relaunch(at now: Date, bootedAt: Date?, with snapshot: SystemSnapshot? = nil) -> (AgentArming, Decision) {
        let arming = agentArming(bootedAt: bootedAt)
        let decision = arming.launch(with: snapshot ?? working, watchdog: .healthy, at: now)
        return (arming, decision)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell], assertions: [])
    }

    func journaled(
        start: Date, savedAt: Date? = nil, leftDeskMode: Bool = true, switchedToBattery: Date? = nil,
        warmSince: Date? = nil
    ) -> OpenSession {
        OpenSession(
            start: start, leftDeskMode: leftDeskMode, switchedToBattery: switchedToBattery, warmSince: warmSince,
            savedAt: savedAt ?? start, armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 90,
            peakThermal: .nominal)
    }

    @Test("a relaunch in the same boot with the lid closed carries the battery cap on from the session's start")
    func resumesBatteryCap() {
        openSession.preload(journaled(start: start))

        let (arming, decision) = relaunch(at: start + 3600, bootedAt: booted)

        #expect(decision == claudeCode)
        #expect(arming.update(with: working, at: start + 7198) == claudeCode)
        #expect(arming.update(with: working, at: start + 7200) == cap)
    }

    @Test("a relaunch past the battery cap disarms for it at the launch pass")
    func resumedCapFiresAtLaunch() {
        openSession.preload(journaled(start: start))

        #expect(relaunch(at: start + 7300, bootedAt: booted).1 == cap)
    }

    @Test("the battery cap carries on from the last switch to battery the session journaled")
    func resumesSwitchToBattery() {
        openSession.preload(journaled(start: start, switchedToBattery: start + 1800))

        let (arming, _) = relaunch(at: start + 3600, bootedAt: booted)

        #expect(arming.update(with: working, at: start + 8998) == claudeCode)
        #expect(arming.update(with: working, at: start + 9000) == cap)
    }

    @Test("a session from an earlier boot is logged as stopped at its last journaling, then cleared, so the cap counts from the relaunch")
    func earlierBootDropped() {
        openSession.preload(journaled(start: booted - 600, savedAt: booted - 60))

        let (arming, decision) = relaunch(at: start, bootedAt: booted)

        #expect(decision == claudeCode)
        #expect(openSession.session == nil)
        #expect(
            sessionLog.sessions == [
                LidClosedSession(
                    start: booted - 600, end: booted - 60, armingReason: .agent(name: "Claude Code", pid: 48962),
                    disarm: .appStopped(at: booted - 60), batteryAtStart: 90, batteryAtEnd: nil, peakThermal: .nominal,
                    deskMode: false)
            ])
        #expect(arming.takeLidOpenSummary() == nil)
        arming.update(with: working, at: start + 2)
        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
        #expect(arming.update(with: working, at: start + 7202) == cap)
    }

    @Test("a session found with the lid open at launch is logged as stopped, cleared and not summarised")
    func lidOpenDropped() {
        openSession.preload(journaled(start: start, savedAt: start + 1800))
        sensors.lid = false

        let arming = agentArming(bootedAt: booted)

        #expect(openSession.session == nil)
        #expect(sessionLog.sessions.map(\.end) == [start + 1800])
        #expect(sessionLog.sessions.first?.disarm == .appStopped(at: start + 1800))
        arming.update(with: working, at: start + 3500)
        #expect(arming.takeLidOpenSummary() == nil)
        sensors.lid = true
        arming.launch(with: working, watchdog: .healthy, at: start + 3600)
        arming.update(with: working, at: start + 3602)
        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
    }

    @Test("an unknown lid at launch counts as closed, so the session carries on")
    func unknownLidResumes() {
        openSession.preload(journaled(start: start))
        sensors.lid = nil

        #expect(relaunch(at: start + 7300, bootedAt: booted).1 == cap)
    }

    @Test("a journal that can't be read counts the session as started at the boot")
    func unreadableResumesFromBoot() {
        openSession.unreadable = true

        let (arming, decision) = relaunch(at: start, bootedAt: booted)

        #expect(decision == claudeCode)
        #expect(arming.update(with: working, at: booted + 7198) == claudeCode)
        #expect(arming.update(with: working, at: booted + 7200) == cap)
    }

    @Test("a journal that can't be read, with no boot time, disarms for the battery cap at launch")
    func unreadableWithoutBootTime() {
        openSession.unreadable = true

        #expect(relaunch(at: start, bootedAt: nil).1 == cap)
    }

    @Test("a session resumed from a journal that couldn't be read isn't recorded, and its journal is cleared at its end")
    func unreadableNotRecorded() throws {
        openSession.unreadable = true
        let (arming, _) = relaunch(at: start, bootedAt: booted)

        sensors.lid = false
        arming.update(with: working, at: start + 60)

        #expect(sessionLog.sessions.isEmpty)
        #expect(try openSession.read() == nil)
    }

    @Test("a resumed session the launch pass disarms is recorded from its journaled start and fields")
    func resumedSessionRecorded() {
        openSession.preload(journaled(start: start))

        let (arming, decision) = relaunch(at: start + 600, bootedAt: booted, with: idle)
        arming.update(with: idle, at: start + 602)

        #expect(decision == .disarmed(.noBusyAgent))
        #expect(
            sessionLog.sessions == [
                LidClosedSession(
                    start: start, end: start + 600, armingReason: .agent(name: "Claude Code", pid: 48962),
                    disarm: SessionDisarm(.noBusyAgent, at: start + 600), batteryAtStart: 90, batteryAtEnd: 80,
                    peakThermal: .nominal, deskMode: false)
            ])
        #expect(openSession.session == nil)
    }

    /// A relaunch longer than the reading gap, with the first reading at
    /// `thermal`, after a warm stretch journaled since +900.
    func relaunchAfterWarmStretch(firstReading thermal: ThermalLevel?) -> AgentArming {
        openSession.preload(journaled(start: start, savedAt: start + 1000, warmSince: start + 900))
        sensors.thermalLevel = thermal
        let (arming, _) = relaunch(at: start + 1100, bootedAt: booted)
        sensors.thermalLevel = .fair
        return arming
    }

    @Test("a warm first reading after a relaunch keeps the journaled warm clock, so the hot bag fires on time")
    func warmClockKept() {
        let arming = relaunchAfterWarmStretch(firstReading: .fair)

        for seconds in stride(from: 1102.0, through: 1198, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == claudeCode)
        }
        #expect(arming.update(with: working, at: start + 1200) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("a nominal or unreadable first reading after a relaunch drops the warm clock, which starts again when warm",
        arguments: [ThermalLevel.nominal, nil])
    func warmClockDropped(firstReading: ThermalLevel?) {
        let arming = relaunchAfterWarmStretch(firstReading: firstReading)

        for seconds in stride(from: 1102.0, through: 1400, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == claudeCode)
        }
        #expect(arming.update(with: working, at: start + 1402) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    // MARK: Falling back to the arming journal (D15-5)

    @Test("with the open session never journaled, a relaunch resumes it from when the app armed")
    func fallsBackToArmingJournal() {
        openSession.failsWrite = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        crashed.update(with: working, at: start + 3600)
        #expect(openSession.session == nil)

        let (arming, decision) = relaunch(at: start + 3610, bootedAt: booted)

        #expect(decision == claudeCode)
        #expect(arming.update(with: working, at: start + 7198) == claudeCode)
        #expect(arming.update(with: working, at: start + 7200) == cap)
    }

    @Test("a crash between arming and the first reading resumes the session from when the app armed")
    func crashBeforeFirstReading() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        #expect(openSession.session == nil)

        let (arming, _) = relaunch(at: start + 3610, bootedAt: booted)

        #expect(arming.update(with: working, at: start + 7198) == claudeCode)
        #expect(arming.update(with: working, at: start + 7200) == cap)
    }

    @Test("an arming from an earlier boot resumes no session")
    func armingFromEarlierBoot() {
        journal.preload(JournalEntry(armedAt: booted - 60, reason: .agent(name: "Claude Code", pid: 48962)))

        let (arming, decision) = relaunch(at: start, bootedAt: booted)

        #expect(decision == claudeCode)
        arming.update(with: working, at: start + 2)
        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
        #expect(arming.update(with: working, at: start + 7202) == cap)
    }

    @Test("a launch that arms over an arming from an earlier boot journals the launch, so a crash later resumes from it")
    func rearmOverEarlierBootResumesLater() {
        let agent = ArmingReason.agent(name: "Claude Code", pid: 48962)
        journal.preload(JournalEntry(armedAt: booted - 60, reason: agent))
        openSession.failsWrite = true

        let (first, decision) = relaunch(at: start, bootedAt: booted)

        #expect(decision == claudeCode)
        #expect(first.controller.armedSince == start)
        #expect(journal.entry?.armedAt == start)
        #expect(openSession.session == nil)

        let (arming, _) = relaunch(at: start + 3610, bootedAt: booted)

        #expect(arming.update(with: working, at: start + 7198) == claudeCode)
        #expect(arming.update(with: working, at: start + 7200) == cap)
    }

    @Test("an arming found with the lid open at launch resumes no session")
    func armingWithLidOpen() {
        journal.preload(JournalEntry(armedAt: start, reason: .agent(name: "Claude Code", pid: 48962)))
        sensors.lid = false
        let arming = agentArming(bootedAt: booted)
        sensors.lid = true

        arming.launch(with: working, watchdog: .healthy, at: start + 3600)
        arming.update(with: working, at: start + 3602)

        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
    }

    @Test("an arming journal that can't be read, with no open session, counts the session as started at the boot")
    func unreadableArmingJournal() {
        journal.unreadable = true

        let (arming, _) = relaunch(at: start, bootedAt: booted)

        #expect(arming.update(with: working, at: booted + 7198) == claudeCode)
        #expect(arming.update(with: working, at: booted + 7200) == cap)
    }

    // MARK: Journaled mid-session, then resumed

    /// A real session journaled through a switch to battery at +600 and a
    /// warm stretch from +900, then a crash at +1000.
    func sessionThroughSwitchAndWarmth() -> OpenSession? {
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 90)
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        // The switch counts from the last reading on AC (#50).
        crashed.update(with: working, at: start + 600)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 85)
        crashed.update(with: working, at: start + 602)
        sensors.thermalLevel = .fair
        crashed.update(with: working, at: start + 900)
        crashed.update(with: working, at: start + 902)
        return openSession.session
    }

    @Test("the open session is journaled again at a switch to battery and when the warm clock starts")
    func journalsMidSession() {
        #expect(
            sessionThroughSwitchAndWarmth()
                == OpenSession(
                    start: start + 2, leftDeskMode: true, switchedToBattery: start + 600, warmSince: start + 900,
                    savedAt: start + 900, armingReason: .agent(name: "Claude Code", pid: 48962), batteryAtStart: 90,
                    batteryAtEnd: 85, peakThermal: .fair))
    }

    @Test("a relaunch from that journal fires the hot bag at its time")
    func relaunchKeepsHotBag() {
        _ = sessionThroughSwitchAndWarmth()

        let (arming, _) = relaunch(at: start + 1000, bootedAt: booted)

        for seconds in stride(from: 1002.0, through: 1198, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == claudeCode)
        }
        #expect(arming.update(with: working, at: start + 1200) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("a relaunch from that journal fires the battery cap 2 h after the switch to battery")
    func relaunchKeepsCapFromSwitch() {
        _ = sessionThroughSwitchAndWarmth()
        sensors.thermalLevel = .nominal

        let (arming, _) = relaunch(at: start + 1000, bootedAt: booted)

        #expect(arming.update(with: working, at: start + 7798) == claudeCode)
        #expect(arming.update(with: working, at: start + 7800) == cap)
    }

    // MARK: Resumed, then ended

    @Test("a resumed session the lid opening ends before the launch pass is recorded as the app having stopped")
    func endedBeforeLaunchPass() throws {
        openSession.preload(journaled(start: start, savedAt: start + 500))
        let arming = agentArming(bootedAt: booted)

        sensors.lid = false
        arming.recheckPolicy(at: start + 600)

        #expect(sessionLog.sessions.map(\.end) == [start + 600])
        #expect(sessionLog.sessions.first?.disarm == .appStopped(at: start + 500))
        // The menu line only (D15-11).
        let summary = try #require(arming.takeLidOpenSummary())
        #expect(!summary.notifies)
        #expect(summary.menuLine.hasSuffix(" — the app stopped after \((start + 500).clockTime)."))
    }

    @Test("a resumed desk-mode session stays one: no summary, and logged as desk mode")
    func resumedDeskMode() {
        openSession.preload(journaled(start: start, leftDeskMode: false))
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        sensors.externalDisplay = true

        let (arming, _) = relaunch(at: start + 3600, bootedAt: booted)
        arming.update(with: working, at: start + 3602)
        sensors.lid = false
        arming.update(with: working, at: start + 3604)

        #expect(arming.takeLidOpenSummary() == nil)
        #expect(sessionLog.sessions.map(\.deskMode) == [true])
    }

    @Test("a resumed session that had left desk mode isn't a desk-mode one, even if desk mode follows")
    func resumedLeftDeskMode() {
        openSession.preload(journaled(start: start, leftDeskMode: true))
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        sensors.externalDisplay = true

        let (arming, _) = relaunch(at: start + 3600, bootedAt: booted)
        arming.update(with: working, at: start + 3602)
        sensors.lid = false
        arming.update(with: working, at: start + 3604)

        #expect(arming.takeLidOpenSummary() != nil)
        #expect(sessionLog.sessions.map(\.deskMode) == [false])
    }

    // MARK: The session start in the arming journal (D15-9)

    /// Runs `crashed` until +3600 with the open session's journal failing,
    /// then relaunches at +3610 and reads until the cap fires.
    func capAfterCrash(_ crashed: AgentArming) -> TimeInterval? {
        crashed.update(with: working, at: start + 3600)
        let (arming, _) = relaunch(at: start + 3610, bootedAt: booted)
        for seconds in stride(from: 3612.0, through: 9100, by: 2) {
            if arming.update(with: working, at: start + seconds) == cap { return seconds }
        }
        return nil
    }

    @Test("a re-arm after an unreadable snapshot mid-session journals the session's start, so the cap stays on time")
    func rearmAfterSnapshotBlip() {
        openSession.failsWrite = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        #expect(crashed.update(with: nil, at: start + 1800) == .disarmed(.agentsUnreadable))
        #expect(crashed.update(with: working, at: start + 1802) == claudeCode)
        #expect(journal.entry?.armedAt == start + 1802)
        #expect(journal.entry?.sessionStart == start + 2)

        #expect(capAfterCrash(crashed) == 7202)
    }

    @Test("a re-arm after an unreadable thermal state mid-session keeps the cap on time after a crash")
    func rearmAfterThermalBlip() {
        openSession.failsWrite = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        crashed.update(with: working, at: start + 1000)
        sensors.thermalLevel = .nominal
        crashed.update(with: working, at: start + 1002)

        #expect(capAfterCrash(crashed) == 7202)
    }

    @Test("an arming entry found with no boot time to check it against resumes a session")
    func armingWithoutBootTime() {
        journal.preload(JournalEntry(armedAt: start, reason: .agent(name: "Claude Code", pid: 48962)))

        #expect(relaunch(at: start + 7300, bootedAt: nil).1 == cap)
    }

    @Test("a session resumed from the arming journal is journaled at the launch pass, and logged with its reason when it ends")
    func fallbackJournaledAndLogged() {
        journal.preload(
            JournalEntry(armedAt: start, reason: .agent(name: "Claude Code", pid: 48962), sessionStart: start - 60))
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        sensors.externalDisplay = true

        let (arming, _) = relaunch(at: start + 600, bootedAt: booted)

        #expect(openSession.session?.start == start - 60)
        #expect(openSession.session?.startUnknown == false)
        arming.update(with: working, at: start + 602)
        sensors.lid = false
        arming.update(with: working, at: start + 604)
        #expect(sessionLog.sessions.map(\.start) == [start - 60])
        #expect(sessionLog.sessions.first?.armingReason == .agent(name: "Claude Code", pid: 48962))
        // Desk mode at every reading seen.
        #expect(sessionLog.sessions.first?.deskMode == true)
    }

    // MARK: A start-unknown session (D15-10)

    @Test("a start-unknown session is journaled as unknown, so a second relaunch keeps the boot bound")
    func unknownSurvivesSecondRelaunch() {
        journal.unreadable = true
        let first = agentArming(bootedAt: booted)
        #expect(openSession.session?.start == booted)
        #expect(openSession.session?.startUnknown == true)
        first.launch(with: working, watchdog: .healthy, at: start)
        journal.unreadable = false
        first.update(with: working, at: start + 2)
        first.update(with: working, at: start + 100)

        let (second, _) = relaunch(at: start + 110, bootedAt: booted)

        #expect(second.update(with: working, at: booted + 7198) == claudeCode)
        #expect(second.update(with: working, at: booted + 7200) == cap)
    }

    @Test("an unreadable open-session journal is replaced by a start-unknown one, never logged")
    func unknownNeverLogged() {
        openSession.unreadable = true
        let first = agentArming(bootedAt: booted)
        #expect(openSession.session?.startUnknown == true)
        first.launch(with: working, watchdog: .healthy, at: start)

        let (second, _) = relaunch(at: start + 110, bootedAt: booted)
        sensors.lid = false
        second.update(with: working, at: start + 200)

        #expect(sessionLog.sessions.isEmpty)
        #expect(openSession.session == nil)
    }

    @Test("an arming journal that can't be read, with no boot time, disarms for the battery cap at launch")
    func unreadableArmingWithoutBootTime() {
        journal.unreadable = true

        #expect(relaunch(at: start, bootedAt: nil).1 == cap)
    }

    @Test("a session journaled in this boot is kept when the boot time can't be read")
    func journaledWithoutBootTime() {
        openSession.preload(journaled(start: start))

        #expect(relaunch(at: start + 7300, bootedAt: nil).1 == cap)
    }

    // MARK: Logged once

    @Test("a dropped session is logged once across relaunches, with a start-unknown session resumed")
    func droppedOnceWithUnknown() {
        openSession.preload(journaled(start: booted - 600, savedAt: booted - 60))
        journal.unreadable = true
        let first = agentArming(bootedAt: booted)
        first.launch(with: working, watchdog: .healthy, at: start)
        journal.unreadable = false
        first.update(with: working, at: start + 2)

        let (_, _) = relaunch(at: start + 110, bootedAt: booted)

        #expect(sessionLog.sessions.count == 1)
    }

    @Test("a dropped session is logged once across relaunches, though the resumed session's journal can't be written")
    func droppedOnceWithFailingWrites() {
        openSession.preload(journaled(start: booted - 600, savedAt: booted - 60))
        journal.preload(JournalEntry(armedAt: start - 100, reason: .agent(name: "Claude Code", pid: 48962)))
        openSession.failsWrite = true
        _ = relaunch(at: start, bootedAt: booted)

        _ = relaunch(at: start + 110, bootedAt: booted)

        #expect(sessionLog.sessions.count == 1)
    }

    @Test("a session recorded but not cleared from the journal, then resumed, isn't logged twice")
    func recordedOnce() {
        sensors.lid = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        openSession.failsClear = true
        sensors.lid = false
        crashed.update(with: working, at: start + 300)
        #expect(sessionLog.sessions.count == 1)
        let complete = sessionLog.sessions

        sensors.lid = true
        openSession.failsClear = false
        let (arming, _) = relaunch(at: start + 310, bootedAt: booted)
        sensors.lid = false
        arming.update(with: working, at: start + 400)

        #expect(sessionLog.sessions.map(\.start) == [start + 2])
        // The complete record survives, with its true end and disarm, and
        // the declined re-record gets no summary (#44).
        #expect(sessionLog.sessions == complete)
        #expect(sessionLog.sessions.map(\.end) == [start + 300])
        #expect(sessionLog.sessions.first?.disarm == nil)
        #expect(arming.takeLidOpenSummary() == nil)
        #expect(openSession.session == nil)
    }

    /// Session S ends with the agent finished, the lid still closed, and the
    /// Mac sleeps; S is recorded complete, with when it slept, but its
    /// journal can't be cleared, and the app stops. Returns S's record.
    func completeRecordLeftJournaled() -> [LidClosedSession] {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        openSession.failsClear = true
        crashed.update(with: idle, at: start + 600)
        crashed.update(with: idle, at: start + 602)
        crashed.systemWillSleep(at: start + 605)
        openSession.failsClear = false
        return sessionLog.sessions
    }

    @Test("a stale journal's session that ends before the lid opens keeps the complete record and gives no summary")
    func declinedBeforeLidOpens() {
        let complete = completeRecordLeftJournaled()
        #expect(complete.map(\.end) == [start + 600])
        #expect(complete.first?.disarm == SessionDisarm(.noBusyAgent, at: start + 600, sleptAt: start + 605))

        let (arming, decision) = relaunch(at: start + 700, bootedAt: booted)
        #expect(decision == claudeCode)
        arming.update(with: working, at: start + 702)
        arming.update(with: idle, at: start + 900)
        arming.update(with: idle, at: start + 902)
        arming.systemWillSleep(at: start + 905)
        sensors.lid = false
        arming.update(with: idle, at: start + 1000)

        #expect(sessionLog.sessions == complete)
        #expect(arming.takeLidOpenSummary() == nil)
        #expect(openSession.session == nil)
    }

    @Test("a stale journal's session keeps the battery cap from the journaled start, and the complete record when the lid opens")
    func staleJournalKeepsCap() {
        let complete = completeRecordLeftJournaled()

        let (arming, _) = relaunch(at: start + 700, bootedAt: booted)
        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
        #expect(arming.update(with: working, at: start + 7202) == cap)
        arming.systemWillSleep(at: start + 7203)
        sensors.lid = false
        arming.update(with: working, at: start + 7300)

        #expect(sessionLog.sessions == complete)
        #expect(arming.takeLidOpenSummary() == nil)
        #expect(openSession.session == nil)
    }

    @Test("a resumed session still replaces a record of the app having stopped, and is recorded again with when the Mac slept")
    func resumedUpgradesAppStopped() throws {
        openSession.preload(journaled(start: start, savedAt: start + 500))
        openSession.failsClear = true
        sensors.lid = false
        _ = agentArming(bootedAt: booted)
        #expect(sessionLog.sessions.first?.disarm == .appStopped(at: start + 500))
        openSession.failsClear = false
        sensors.lid = true

        let (arming, _) = relaunch(at: start + 600, bootedAt: booted)
        arming.update(with: working, at: start + 602)
        arming.update(with: idle, at: start + 900)
        arming.update(with: idle, at: start + 902)
        #expect(sessionLog.sessions.map(\.end) == [start + 900])
        arming.systemWillSleep(at: start + 905)
        sensors.lid = false
        arming.update(with: idle, at: start + 1000)

        let expected = SessionDisarm(.noBusyAgent, at: start + 900, sleptAt: start + 905)
        #expect(sessionLog.sessions.map(\.disarm) == [expected])
        #expect(sessionLog.sessions.map(\.end) == [start + 900])
        let summary = try #require(arming.takeLidOpenSummary())
        #expect(summary.session.disarm == expected)
    }

    // MARK: The journaled disarm (#45)

    /// A session the battery cap disarms at +7202 with the lid closed, and
    /// the Mac sleeps at +7203, before the next reading.
    func cappedThenSlept() -> AgentArming {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        #expect(crashed.update(with: working, at: start + 7202) == cap)
        crashed.systemWillSleep(at: start + 7203)
        return crashed
    }

    /// The record of `cappedThenSlept`'s session, as the running app would
    /// have made it.
    var cappedRecord: LidClosedSession {
        LidClosedSession(
            start: start + 2, end: start + 7202, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7202, sleptAt: start + 7203),
            batteryAtStart: 80, batteryAtEnd: 80, peakThermal: .nominal, deskMode: false)
    }

    @Test("a battery-cap disarm journaled before the Mac slept gives the session's true record after a restart")
    func journaledDisarmAfterRestart() {
        _ = cappedThenSlept()

        let (arming, _) = relaunch(at: start + 9000, bootedAt: start + 8000)

        #expect(sessionLog.sessions == [cappedRecord])
        #expect(sessionLog.sessions.first?.disarm?.appStopped == false)
        #expect(arming.takeLidOpenSummary() == nil)
    }

    /// A fail-closed disarm at +7000, a sleep at +7001, then the battery cap
    /// at +7202 takes over the stretch, before the next reading.
    func reasonChangedThenSlept() -> AgentArming {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        #expect(crashed.update(with: working, at: start + 7000) == .disarmed(.thermalUnreadable))
        crashed.systemWillSleep(at: start + 7001)
        #expect(crashed.update(with: working, at: start + 7202) == cap)
        sensors.thermalLevel = .nominal
        return crashed
    }

    enum StopPath: CaseIterable {
        case laterBoot, lidOpenAtLaunch, beforeLaunchPass, launchPassDisarms
    }

    @Test(
        "after a change of reason, each path records the session ending at the change, with the stretch's first disarm and sleep",
        arguments: StopPath.allCases)
    func reasonChangeRecordedAtChange(path: StopPath) {
        _ = reasonChangedThenSlept()
        switch path {
        case .laterBoot:
            _ = relaunch(at: start + 9000, bootedAt: start + 8000)
        case .lidOpenAtLaunch:
            sensors.lid = false
            _ = agentArming(bootedAt: booted)
        case .beforeLaunchPass:
            let arming = agentArming(bootedAt: booted)
            sensors.lid = false
            arming.recheckPolicy(at: start + 9000)
        case .launchPassDisarms:
            let (arming, decision) = relaunch(at: start + 9000, bootedAt: booted)
            #expect(decision == cap)
            sensors.lid = false
            arming.update(with: working, at: start + 9002)
        }

        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
        #expect(
            sessionLog.sessions.map(\.disarm)
                == [SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: start + 7000, sleptAt: start + 7001)])
    }

    @Test("a fail-closed disarm journaled before a restart still gives the app-stopped record, at the last journal write")
    func failClosedDisarmAfterRestart() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        #expect(crashed.update(with: working, at: start + 3000) == .disarmed(.thermalUnreadable))
        crashed.systemWillSleep(at: start + 3001)
        sensors.thermalLevel = .nominal

        _ = relaunch(at: start + 9000, bootedAt: start + 8000)

        #expect(sessionLog.sessions.map(\.end) == [start + 3001])
        #expect(sessionLog.sessions.map(\.disarm) == [.appStopped(at: start + 3001)])
    }

    @Test("a non-fail-closed disarm journaled before the lid opened gives the session's true record at launch")
    func journaledDisarmLidOpen() {
        _ = cappedThenSlept()
        sensors.lid = false

        let arming = agentArming(bootedAt: booted)

        #expect(sessionLog.sessions == [cappedRecord])
        #expect(openSession.session == nil)
        arming.update(with: working, at: start + 9000)
        #expect(arming.takeLidOpenSummary() == nil)
    }

    @Test("a resumed session that ends before the launch pass, with a journaled disarm, is recorded from that disarm")
    func journaledDisarmBeforeLaunchPass() throws {
        _ = cappedThenSlept()
        let arming = agentArming(bootedAt: booted)

        sensors.lid = false
        arming.recheckPolicy(at: start + 9000)

        #expect(sessionLog.sessions == [cappedRecord])
        #expect(openSession.session == nil)
        // The running app's own record, so its summary notifies too (D45-1).
        let summary = try #require(arming.takeLidOpenSummary())
        #expect(summary.session == cappedRecord)
        #expect(summary.notifies)
    }

    @Test("a same-boot relaunch the launch pass disarms keeps the journaled stretch, so the session ends at the disarm")
    func resumedStretchThroughLaunchPass() {
        _ = cappedThenSlept()

        let (arming, decision) = relaunch(at: start + 9000, bootedAt: booted)
        #expect(decision == cap)
        #expect(openSession.session?.disarm?.since == start + 7202)
        arming.update(with: working, at: start + 9002)

        #expect(sessionLog.sessions == [cappedRecord])
        #expect(openSession.session == nil)
    }

    @Test("a same-boot relaunch the launch pass arms ends the journaled stretch, which is journaled without it")
    func resumedStretchEndsWhenArmed() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        crashed.update(with: working, at: start + 1200)
        crashed.systemWillSleep(at: start + 1201)
        #expect(openSession.session?.disarm?.failClosed == true)
        sensors.thermalLevel = .nominal

        let (arming, decision) = relaunch(at: start + 1300, bootedAt: booted)
        #expect(decision == claudeCode)
        #expect(openSession.session?.start == start + 2)
        #expect(openSession.session?.disarm == nil)
        sensors.lid = false
        arming.update(with: working, at: start + 1400)

        #expect(sessionLog.sessions.map(\.end) == [start + 1400])
        #expect(sessionLog.sessions.map(\.disarm) == [nil])
    }

    @Test("a stretch journaled fail closed, resumed into a disarm that isn't, ends the session at the relaunch")
    func failClosedStretchResumed() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        crashed.update(with: working, at: start + 1200)
        crashed.systemWillSleep(at: start + 1201)
        sensors.thermalLevel = .nominal

        let (arming, decision) = relaunch(at: start + 1300, bootedAt: booted, with: idle)
        #expect(decision == .disarmed(.noBusyAgent))
        arming.update(with: idle, at: start + 1302)

        #expect(sessionLog.sessions.map(\.end) == [start + 1300])
        #expect(
            sessionLog.sessions.map(\.disarm) == [SessionDisarm(.noBusyAgent, at: start + 1200, sleptAt: start + 1201)])
    }

    @Test("a failed journal write of the stretch doesn't disarm, and is retried at the next reading")
    func stretchWriteRetried() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        openSession.failsWrite = true
        #expect(crashed.update(with: working, at: start + 1200) == .disarmed(.thermalUnreadable))
        #expect(openSession.session?.disarm == nil)
        sensors.thermalLevel = .nominal
        openSession.failsWrite = false
        crashed.recheckPolicy(at: start + 1201)
        #expect(openSession.session?.disarm?.stretch == SessionDisarm(.thermalUnreadable, at: start + 1200))

        openSession.failsWrite = true
        #expect(crashed.update(with: working, at: start + 1202) == claudeCode)
        #expect(openSession.session?.disarm != nil)
        openSession.failsWrite = false
        #expect(crashed.update(with: working, at: start + 1204) == claudeCode)
        #expect(openSession.session?.disarm == nil)
    }

    @Test("a stale journal with a stretch, resumed into a disarm, still never replaces the complete record")
    func staleStretchKeepsCompleteRecord() {
        let complete = completeRecordLeftJournaled()
        #expect(openSession.session?.disarm?.stretch == SessionDisarm(.noBusyAgent, at: start + 600))

        let (arming, decision) = relaunch(at: start + 700, bootedAt: booted, with: idle)
        #expect(decision == .disarmed(.noBusyAgent))
        arming.update(with: idle, at: start + 702)
        sensors.lid = false
        arming.update(with: idle, at: start + 800)

        #expect(sessionLog.sessions == complete)
        #expect(arming.takeLidOpenSummary() == nil)
        #expect(openSession.session == nil)
    }

    @Test("a stale journal with a stretch, dropped at launch, never replaces the complete record", arguments: [false, true])
    func droppedStaleStretchKeepsCompleteRecord(laterBoot: Bool) {
        let complete = completeRecordLeftJournaled()
        #expect(complete.first?.disarm?.sleptAt == start + 605)
        #expect(openSession.session?.disarm != nil)
        if !laterBoot { sensors.lid = false }

        _ = relaunch(at: start + 9000, bootedAt: laterBoot ? start + 8000 : booted)

        #expect(sessionLog.sessions == complete)
        #expect(openSession.session == nil)
    }

    @Test("a dropped desk-mode session is logged as one")
    func droppedDeskMode() {
        openSession.preload(journaled(start: booted - 600, savedAt: booted - 60, leftDeskMode: false))

        _ = relaunch(at: start, bootedAt: booted)

        #expect(sessionLog.sessions.map(\.deskMode) == [true])
    }

    @Test("a dropped start-unknown session isn't logged, and is cleared")
    func droppedUnknownNotLogged() {
        openSession.preload(
            OpenSession(
                start: booted, leftDeskMode: true, savedAt: booted, armingReason: nil, batteryAtStart: nil,
                peakThermal: nil, startUnknown: true))
        sensors.lid = false

        _ = agentArming(bootedAt: booted)

        #expect(sessionLog.sessions.isEmpty)
        #expect(openSession.session == nil)
    }

    @Test("with no boot time, an unreadable journal of either kind resumes from the distant past")
    func unreadableBoundWithoutBootTime() {
        openSession.unreadable = true
        #expect(
            openSession.sessionAtLaunch(bootedAt: nil, lidClosed: true, armingJournal: .empty).resumed
                == .unknown(earliestStart: .distantPast))

        #expect(
            FakeOpenSessionJournal().sessionAtLaunch(bootedAt: nil, lidClosed: true, armingJournal: .unreadable)
                .resumed == .unknown(earliestStart: .distantPast))
        #expect(
            FakeOpenSessionJournal().sessionAtLaunch(bootedAt: booted, lidClosed: true, armingJournal: .unreadable)
                .resumed == .unknown(earliestStart: booted))
    }

    // MARK: Round 4

    @Test("a start-unknown session whose journal write failed at launch is journaled at a later reading")
    func unknownWriteRetried() {
        journal.unreadable = true
        openSession.failsWrite = true
        let first = agentArming(bootedAt: booted)
        openSession.failsWrite = false
        first.launch(with: working, watchdog: .healthy, at: start)
        journal.unreadable = false
        first.update(with: working, at: start + 2)
        #expect(openSession.session?.startUnknown == true)
        #expect(openSession.session?.start == booted)
        // A fail-closed disarm clears the arming journal; then a crash.
        #expect(first.update(with: nil, at: start + 300) == .disarmed(.agentsUnreadable))
        #expect(journal.entry == nil)

        let (second, _) = relaunch(at: start + 310, bootedAt: booted)

        #expect(second.update(with: working, at: booted + 7198) == claudeCode)
        #expect(second.update(with: working, at: booted + 7200) == cap)
        // Still start-unknown, so never logged.
        sensors.lid = false
        second.update(with: working, at: booted + 7300)
        #expect(sessionLog.sessions.isEmpty)
    }

    @Test("a session that ends while armed takes its start out of the arming entry, so the next one isn't given it")
    func sessionStartLeavesWithSession() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        #expect(crashed.update(with: nil, at: start + 1800) == .disarmed(.agentsUnreadable))
        #expect(crashed.update(with: working, at: start + 1802) == claudeCode)
        sensors.lid = false
        #expect(crashed.update(with: working, at: start + 3600) == claudeCode)
        #expect(journal.entry?.sessionStart == nil)
        sensors.lid = true
        openSession.failsWrite = true
        crashed.update(with: working, at: start + 5000)
        #expect(journal.entry?.sessionStart == start + 5000)
        crashed.update(with: working, at: start + 5002)
        openSession.failsWrite = false

        let (arming, _) = relaunch(at: start + 5010, bootedAt: booted)

        // From the arming time, the earlier of the two (an arming that began
        // with the lid open overstates the session, which errs closed).
        #expect(arming.update(with: working, at: start + 9000) == claudeCode)
        #expect(arming.update(with: working, at: start + 9002) == cap)
        sensors.lid = false
        arming.update(with: working, at: start + 9100)
        #expect(sessionLog.sessions.map(\.start) == [start + 2, start + 1802])
    }

    @Test("a dropped session never replaces the complete record of the same session")
    func droppedKeepsCompleteRecord() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        openSession.failsClear = true
        sensors.lid = false
        crashed.update(with: working, at: start + 3000)
        let recorded = sessionLog.sessions
        #expect(recorded.map(\.end) == [start + 3000])
        openSession.failsClear = false

        _ = relaunch(at: start + 3010, bootedAt: booted)

        #expect(sessionLog.sessions == recorded)
        #expect(openSession.session == nil)
    }

    @Test("the launch pass's re-arm journals the resumed session's start with the arming")
    func launchRearmJournalsStart() {
        openSession.preload(journaled(start: start + 2, savedAt: start + 2))
        journal.preload(JournalEntry(armedAt: start + 1802, reason: .agent(name: "Claude Code", pid: 48962)))

        #expect(relaunch(at: start + 3610, bootedAt: booted).1 == claudeCode)

        #expect(journal.entry?.sessionStart == start + 2)
    }

    @Test("after a re-arm and a relaunch, a second crash still resumes from the session's start")
    func secondCrashAfterRearm() {
        openSession.failsWrite = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.thermalLevel = nil
        crashed.update(with: working, at: start + 1000)
        sensors.thermalLevel = .nominal
        crashed.update(with: working, at: start + 1002)
        let (relaunched, _) = relaunch(at: start + 3610, bootedAt: booted)
        relaunched.update(with: working, at: start + 3612)

        let (arming, _) = relaunch(at: start + 4010, bootedAt: booted)

        #expect(arming.update(with: working, at: start + 7200) == claudeCode)
        #expect(arming.update(with: working, at: start + 7202) == cap)
    }

    @Test("an override chosen after a re-arm mid-session keeps the session's start in the arming entry")
    func overrideKeepsSessionStart() {
        openSession.failsWrite = true
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        crashed.update(with: nil, at: start + 1800)
        crashed.update(with: working, at: start + 1802)
        crashed.startOverride(for: nil, at: start + 2000)
        #expect(journal.entry?.override != nil)
        #expect(journal.entry?.sessionStart == start + 2)

        #expect(capAfterCrash(crashed) == 7202)
    }

    @Test("an unreadable open-session journal found with the lid open is cleared")
    func unreadableClearedWithLidOpen() throws {
        openSession.unreadable = true
        sensors.lid = false

        _ = agentArming(bootedAt: booted)

        #expect(try openSession.read() == nil)
        #expect(sessionLog.sessions.isEmpty)
    }

    // MARK: Round 5

    /// A start-unknown session (the arming journal unreadable) whose
    /// open-session writes all fail, armed at `start` and read at +2, then a
    /// crash: only the arming entry holds it, with the boot as its start.
    func unknownOnlyInArmingEntry() {
        journal.unreadable = true
        openSession.failsWrite = true
        let first = agentArming(bootedAt: booted)
        first.launch(with: working, watchdog: .healthy, at: start)
        journal.unreadable = false
        first.update(with: working, at: start + 2)
        first.update(with: working, at: start + 4)
        #expect(journal.entry?.sessionStart == booted)
        #expect(openSession.session == nil)
        openSession.failsWrite = false
    }

    @Test("an arming entry whose session start is the boot time resumes a start-unknown session: never logged or summarised")
    func bootStartInferredUnknown() {
        unknownOnlyInArmingEntry()

        let (second, _) = relaunch(at: start + 10, bootedAt: booted)

        #expect(openSession.session?.startUnknown == true)
        #expect(openSession.session?.start == booted)
        sensors.lid = false
        second.update(with: working, at: start + 100)
        #expect(second.takeLidOpenSummary() == nil)
        #expect(sessionLog.sessions.isEmpty)
    }

    @Test("an inferred start-unknown session keeps the boot bound for the battery cap")
    func bootStartInferredKeepsBound() {
        unknownOnlyInArmingEntry()

        let (second, _) = relaunch(at: start + 10, bootedAt: booted)

        #expect(second.update(with: working, at: booted + 7198) == claudeCode)
        #expect(second.update(with: working, at: booted + 7200) == cap)
    }

    @Test("a start-unknown write that failed at launch is retried though the first reading changes no field")
    func unknownRetriedWithoutFieldChange() {
        journal.unreadable = true
        openSession.failsWrite = true
        let first = agentArming(bootedAt: booted)
        #expect(openSession.session == nil)
        openSession.failsWrite = false
        journal.unreadable = false
        sensors.powerReading = nil
        sensors.thermalLevel = nil

        first.launch(with: working, watchdog: .healthy, at: start)

        #expect(
            openSession.session
                == OpenSession(
                    start: booted, leftDeskMode: true, savedAt: booted, armingReason: nil, batteryAtStart: nil,
                    peakThermal: nil, startUnknown: true))
    }

    @Test("a journaled start-unknown session keeps its warm clock on a warm first reading")
    func unknownKeepsWarmClock() {
        openSession.preload(
            OpenSession(
                start: booted, leftDeskMode: true, warmSince: booted + 100, savedAt: booted + 100, armingReason: nil,
                batteryAtStart: nil, peakThermal: .fair, startUnknown: true))
        sensors.thermalLevel = .fair

        let (arming, _) = relaunch(at: booted + 200, bootedAt: booted)

        for seconds in stride(from: 202.0, through: 398, by: 2) {
            #expect(arming.update(with: working, at: booted + seconds) == claudeCode)
        }
        #expect(arming.update(with: working, at: booted + 400) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("a start-unknown session journals its warm clock, and a relaunch keeps it and the mark")
    func unknownJournalsWarmClock() {
        journal.unreadable = true
        sensors.thermalLevel = .fair
        let first = agentArming(bootedAt: booted)
        first.launch(with: working, watchdog: .healthy, at: start)
        journal.unreadable = false
        for seconds in stride(from: 2.0, through: 100, by: 2) {
            first.update(with: working, at: start + seconds)
        }
        #expect(openSession.session?.warmSince == start)
        #expect(openSession.session?.startUnknown == true)

        let (second, _) = relaunch(at: start + 110, bootedAt: booted)

        for seconds in stride(from: 112.0, through: 298, by: 2) {
            #expect(second.update(with: working, at: start + seconds) == claudeCode)
        }
        #expect(second.update(with: working, at: start + 300) == .disarmed(.latched(.hotBag(.seconds(300)))))
        sensors.lid = false
        second.update(with: working, at: start + 400)
        #expect(sessionLog.sessions.isEmpty)
    }

    @Test("a stale journal of a recorded session, ending before the launch pass, leaves the complete menu line")
    func declinedRecordKeepsMenuLine() throws {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        openSession.failsClear = true
        sensors.lid = false
        crashed.update(with: working, at: start + 3602)
        let complete = try #require(crashed.takeLidOpenSummary())
        openSession.failsClear = false
        sensors.lid = true

        let arming = agentArming(bootedAt: booted)
        let summaries = LidOpenSummaries(notifications: FakeSummaryNotifications(granting: true))
        summaries.seed(from: sessionLog)
        sensors.lid = false
        arming.launch(with: working, watchdog: .healthy, at: start + 4000)

        #expect(arming.takeLidOpenSummary() == nil)
        #expect(summaries.menuLine == complete.menuLine)
        #expect(complete.menuLine == "Last lid-closed session: 1 h. Stayed armed until the lid opened.")
        #expect(sessionLog.sessions.map(\.end) == [start + 3602])
    }

    @Test("with no boot time, an arming entry whose session start is the distant past is still start-unknown")
    func distantPastInferredUnknown() {
        journal.preload(
            JournalEntry(armedAt: start, reason: .agent(name: "Claude Code", pid: 48962), sessionStart: .distantPast))

        #expect(relaunch(at: start + 10, bootedAt: nil).1 == cap)

        #expect(openSession.session?.startUnknown == true)
        #expect(openSession.session?.start == .distantPast)
    }

    // MARK: The battery reading at the end (#65)

    /// A session read at 80% at +2 and 70% at +600, then a crash.
    func drainedThenStopped() -> AgentArming {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 70)
        crashed.update(with: working, at: start + 600)
        crashed.update(with: working, at: start + 602)
        return crashed
    }

    @Test("a session the app stopped during is recorded at a later boot with the last reading journaled before it stopped")
    func appStoppedKeepsLastReading() {
        _ = drainedThenStopped()

        _ = relaunch(at: start + 9000, bootedAt: start + 8000)

        #expect(sessionLog.sessions.map(\.end) == [start + 600])
        #expect(sessionLog.sessions.map(\.disarm) == [.appStopped(at: start + 600)])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [70])
        #expect(sessionLog.sessions.first?.batteryUsed == 10)
    }

    @Test("a session the app stopped during right after its first reading is recorded with that reading")
    func appStoppedAfterFirstReading() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)

        _ = relaunch(at: start + 9000, bootedAt: start + 8000)

        #expect(sessionLog.sessions.map(\.end) == [start + 2])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [80])
    }

    @Test("an unreadable battery doesn't replace the journaled reading, so a fail-closed stop still has it")
    func unreadableBatteryKeepsReading() {
        let crashed = drainedThenStopped()
        sensors.powerReading = nil
        #expect(crashed.update(with: working, at: start + 1200) == .disarmed(.powerUnreadable))
        #expect(openSession.session?.disarm?.failClosed == true)

        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 60)
        _ = relaunch(at: start + 9000, bootedAt: start + 8000)

        #expect(sessionLog.sessions.map(\.disarm) == [.appStopped(at: start + 1200)])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [70])
    }

    @Test("a resumed session the lid opens on before the launch pass, unreadable, keeps the journaled reading")
    func resumedKeepsJournaledReading() {
        _ = drainedThenStopped()
        let arming = agentArming(bootedAt: booted)

        sensors.lid = false
        sensors.powerReading = nil
        arming.recheckPolicy(at: start + 3000)

        #expect(sessionLog.sessions.map(\.end) == [start + 3000])
        #expect(sessionLog.sessions.map(\.disarm) == [.appStopped(at: start + 600)])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [70])
    }

    /// A session read at 80% at +2 and 70% at +600, that ends at +1200 when
    /// no agent is busy, read at 65%; the Mac sleeps at +1201.
    func endedAtDisarm() {
        let crashed = agentArming(bootedAt: booted)
        crashed.update(with: working, at: start)
        crashed.update(with: working, at: start + 2)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 70)
        crashed.update(with: working, at: start + 600)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 65)
        #expect(crashed.update(with: idle, at: start + 1200) == .disarmed(.noBusyAgent))
        crashed.systemWillSleep(at: start + 1201)
    }

    @Test(
        "a session that ended at a journaled disarm is recorded with the reading at the disarm, though a relaunch read on",
        arguments: StopPath.allCases)
    func disarmReadingKept(path: StopPath) {
        endedAtDisarm()
        // A same-boot relaunch reads 50% before its launch pass.
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 50)
        let relaunched = agentArming(bootedAt: booted)
        relaunched.recheckPolicy(at: start + 3000)
        #expect(openSession.session?.batteryAtEnd == 50)
        #expect(openSession.session?.disarm?.batteryAtSince == 65)

        switch path {
        case .laterBoot:
            _ = relaunch(at: start + 9000, bootedAt: start + 8000)
        case .lidOpenAtLaunch:
            sensors.lid = false
            _ = agentArming(bootedAt: booted)
        case .beforeLaunchPass:
            sensors.lid = false
            relaunched.recheckPolicy(at: start + 3002)
        case .launchPassDisarms:
            #expect(relaunched.launch(with: idle, watchdog: .healthy, at: start + 3002) == .disarmed(.noBusyAgent))
            relaunched.update(with: idle, at: start + 3004)
        }

        #expect(sessionLog.sessions.map(\.end) == [start + 1200])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [65])
    }

    @Test(
        "a session dropped at launch from its journaled disarm gets the record the running app made, an unreadable reading and all",
        arguments: [70, nil] as [Int?])
    func droppedMatchesRunning(midway: Int?) throws {
        let running = agentArming(bootedAt: booted)
        running.update(with: working, at: start)
        running.update(with: working, at: start + 2)
        // Unreadable, a fail-closed disarm the session carries on through.
        sensors.powerReading = midway.map { PowerReading(onAC: false, batteryPercent: $0) }
        running.update(with: working, at: start + 600)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 65)
        #expect(running.update(with: idle, at: start + 1200) == .disarmed(.noBusyAgent))
        running.systemWillSleep(at: start + 1201)
        let journaled = try #require(openSession.session)
        sensors.lid = false
        running.update(with: idle, at: start + 3000)
        let ranOn = try #require(sessionLog.sessions.last)

        let droppedLog = FakeSessionLog()
        _ = AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: booted), sensors: sensors,
            latchJournal: FakeSafetyLatchJournal(), sessionLog: droppedLog,
            openSessionJournal: FakeOpenSessionJournal(journaled))

        #expect(droppedLog.sessions == [ranOn])
        #expect(ranOn.end == start + 1200)
        #expect(ranOn.batteryAtEnd == 65)
    }
}
