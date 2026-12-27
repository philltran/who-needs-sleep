import Foundation
import Testing
import WhoNeedsSleepCore

/// A safety latch that couldn't be journaled counts the app's disarm as fail
/// closed while its write is pending (#74, ADR-0013): the lid-closed session
/// is kept, so a relaunch in the same boot resumes it and the battery cap
/// fires again at once, rather than the app arming on a fresh cap.
@MainActor
@Suite("A safety latch that can't be journaled")
struct UnjournaledLatchTests {
    let calls = CallLog()
    let journal: FakeJournal
    let latchJournal = FakeSafetyLatchJournal()
    let openSession = FakeOpenSessionJournal()
    let sessionLog = FakeSessionLog()
    let sensors = FakeSafetySensors()
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let capRule = SafetyRule.batteryCap(.seconds(7200))
    let cap = Decision.disarmed(.latched(.batteryCap(.seconds(7200))))
    let hotBag = Decision.disarmed(.latched(.hotBag(.seconds(300))))
    let start = Recorded.start
    let booted = Recorded.start - 86400

    init() {
        journal = FakeJournal(calls)
        // In the bag, with the latch's journal failing to write.
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        latchJournal.failsWrite = true
    }

    /// The app, or a relaunch of it in the same boot: every one is built
    /// from the same journals.
    func agentArming() -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: booted), sensors: sensors, latchJournal: latchJournal,
            sessionLog: sessionLog, openSessionJournal: openSession)
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    /// Arms, starts the session at +2 and runs until the battery cap fires
    /// at +7202.
    func capFires() -> AgentArming {
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        #expect(arming.update(with: working, at: start + 7000) == claudeCode)
        #expect(arming.update(with: working, at: start + 7202) == cap)
        return arming
    }

    @Test("the battery cap fires with the latch write failing, and later readings keep the lid-closed session")
    func sessionKept() {
        // On AC until +1000, so the battery cap counts from that last AC
        // reading, not from the session's start, and fires at +8200.
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 1000)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 1002) == claudeCode)
        #expect(arming.update(with: working, at: start + 8198) == claudeCode)
        #expect(arming.update(with: working, at: start + 8200) == cap)
        let kept = openSession.session
        #expect(kept?.start == start + 2)
        #expect(kept?.switchedToBattery == start + 1000)

        for seconds in [8202.0, 8204, 9000] {
            #expect(arming.update(with: working, at: start + seconds) == cap)
        }

        #expect(latchJournal.latch == nil)
        #expect(openSession.session?.start == start + 2)
        #expect(openSession.session?.switchedToBattery == start + 1000)
        #expect(openSession.session?.warmSince == nil)
        #expect(sessionLog.sessions.isEmpty)

        // A relaunch in the same boot counts the cap from the kept switch to
        // battery, so it fires again at once.
        let relaunched = agentArming()
        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 9002) == cap)
    }

    @Test("the hot bag fires with the latch write failing, and the kept session's warm clock runs on")
    func warmClockKept() {
        sensors.thermalLevel = .fair
        let arming = agentArming()
        // The warm clock starts with the session at +2, so the hot bag fires at +302.
        for seconds in stride(from: 0.0, through: 300, by: 2) { arming.update(with: working, at: start + seconds) }
        #expect(arming.update(with: working, at: start + 302) == hotBag)

        for seconds in stride(from: 304.0, through: 400, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == hotBag)
        }

        #expect(openSession.session?.start == start + 2)
        #expect(openSession.session?.warmSince == start + 2)
        #expect(sessionLog.sessions.isEmpty)
    }

    @Test("a relaunch in the same boot resumes the kept session, so the cap fires at once and latches again",
        arguments: [false, true])
    func relaunchRefiresCap(diskRecovered: Bool) {
        let crashed = capFires()
        crashed.update(with: working, at: start + 7204)
        // The app stops with the lid still closed, and is relaunched later in
        // the same boot, with an agent still busy: on a DarkWake, say.
        #expect(latchJournal.latch == nil)
        #expect(journal.entry == nil)
        latchJournal.failsWrite = !diskRecovered

        let relaunched = agentArming()

        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 9000) == cap)
        #expect(relaunched.latch == .rule(capRule))
        #expect(latchJournal.latch == (diskRecovered ? SafetyLatch(rule: capRule, setAt: start + 9000) : nil))
        #expect(relaunched.update(with: working, at: start + 9002) == cap)
        #expect(relaunched.update(with: working, at: start + 9004) == cap)
    }

    @Test("a relaunch after the hot bag latched unjournaled fires it at once on a warm first reading")
    func relaunchRefiresHotBag() {
        sensors.thermalLevel = .fair
        let crashed = agentArming()
        for seconds in stride(from: 0.0, through: 304, by: 2) { crashed.update(with: working, at: start + seconds) }
        #expect(crashed.controller.state == hotBag)

        let relaunched = agentArming()

        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 3600) == hotBag)
        #expect(relaunched.latch == .rule(.hotBag(.seconds(300))))
    }

    @Test("once the retried latch write lands, that reading ends the session as today, and a relaunch finds the latch")
    func retriedWriteEndsPending() {
        let arming = capFires()
        arming.update(with: working, at: start + 7204)
        #expect(openSession.session != nil)
        latchJournal.failsWrite = false

        #expect(arming.update(with: working, at: start + 7206) == cap)

        #expect(latchJournal.latch == SafetyLatch(rule: capRule, setAt: start + 7202))
        #expect(openSession.session == nil)
        // The session ended at the latch's disarm, as it would have with the
        // latch journaled at once.
        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
        #expect(sessionLog.sessions.first?.disarm?.rule == capRule)

        let relaunched = agentArming()
        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 9000) == cap)
    }

    @Test("the retried latch write lands on a reading with the lid unknown too, and ends the session as today")
    func retriedWriteLandsWithLidUnknown() {
        let arming = capFires()
        sensors.lid = nil
        #expect(arming.update(with: working, at: start + 7204) == cap)
        #expect(openSession.session != nil)
        latchJournal.failsWrite = false

        #expect(arming.update(with: working, at: start + 7206) == cap)

        #expect(latchJournal.latch == SafetyLatch(rule: capRule, setAt: start + 7202))
        #expect(arming.latch == .rule(capRule))
        #expect(openSession.session == nil)
        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
        #expect(sessionLog.sessions.first?.disarm?.rule == capRule)
    }

    @Test(
        "a cooled hot bag or thermal latch that couldn't be journaled lets a relaunch arm, and the resumed session's cap counts from its start",
        arguments: [SafetyRule.hotBag(.seconds(300)), .thermal(.critical)])
    func cooledRelaunchArms(rule: SafetyRule) {
        let crashed = agentArming()
        switch rule {
        case .hotBag:
            // Warm from the session's start at +2, so the hot bag fires at +302.
            sensors.thermalLevel = .fair
            for seconds in stride(from: 0.0, through: 302, by: 2) { crashed.update(with: working, at: start + seconds) }
        default:
            crashed.update(with: working, at: start)
            crashed.update(with: working, at: start + 2)
            sensors.thermalLevel = .critical
            crashed.update(with: working, at: start + 302)
        }
        #expect(crashed.controller.state == .disarmed(.latched(rule)))
        #expect(latchJournal.latch == nil)
        // The Mac cools, and the app stops with the lid still closed.
        sensors.thermalLevel = .nominal
        #expect(crashed.update(with: working, at: start + 304) == .disarmed(.latched(rule)))
        #expect(openSession.session?.start == start + 2)

        // Nothing on disk holds the latch, and nothing fires again on a cool
        // first reading, so the relaunch arms and carries on the kept session.
        let relaunched = agentArming()
        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 3000) == claudeCode)
        #expect(relaunched.latch == nil)
        #expect(relaunched.update(with: working, at: start + 3002) == claudeCode)
        #expect(openSession.session?.start == start + 2)
        #expect(relaunched.update(with: working, at: start + 7200) == claudeCode)
        #expect(relaunched.update(with: working, at: start + 7202) == cap)

        // The History shows one merged record, ended by the battery cap: the
        // hot bag or thermal disarm isn't kept as a record of its own.
        sensors.lid = false
        relaunched.update(with: working, at: start + 9000)
        #expect(sessionLog.sessions.map(\.start) == [start + 2])
        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
        #expect(sessionLog.sessions.first?.disarm?.rule == capRule)
    }

    @Test("a lid-open reading while the write is pending ends the latch, drops the write and ends the session")
    func lidOpenEndsPending() {
        let arming = capFires()
        arming.update(with: working, at: start + 7204)
        sensors.lid = false

        #expect(arming.update(with: working, at: start + 7206) == claudeCode)

        #expect(arming.latch == nil)
        #expect(openSession.session == nil)
        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
        #expect(arming.takeLidOpenSummary() != nil)

        // The dropped write isn't retried once the journal works again, and
        // the next lid-closed session gets a fresh battery cap.
        latchJournal.failsWrite = false
        let writes = latchJournal.writes
        sensors.lid = true
        #expect(arming.update(with: working, at: start + 7208) == claudeCode)
        #expect(arming.update(with: working, at: start + 7210) == claudeCode)
        #expect(arming.update(with: working, at: start + 7208 + 7199) == claudeCode)
        #expect(latchJournal.writes == writes)
    }

    @Test("with the latch journaled normally, the next reading ends the session, as before")
    func journaledLatchEndsSession() {
        latchJournal.failsWrite = false
        let arming = capFires()
        #expect(latchJournal.latch == SafetyLatch(rule: capRule, setAt: start + 7202))

        arming.update(with: working, at: start + 7204)

        #expect(openSession.session == nil)
        #expect(sessionLog.sessions.map(\.end) == [start + 7202])
    }

    // MARK: Another failure interrupts the latch (#82)

    let watchdogSilent = Decision.disarmed(.watchdogUnhealthy(.notResponding))

    /// The watchdog stops responding, with the battery now at `battery`.
    func watchdogFails(_ arming: AgentArming, battery: Int, at seconds: TimeInterval) {
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: battery)
        #expect(arming.watchdogHealthChanged(.unhealthy(.notResponding), at: start + seconds) == watchdogSilent)
    }

    /// The lid-closed session the battery cap ended at +7202, with the
    /// battery reading then.
    var capRecord: LidClosedSession {
        LidClosedSession(
            start: start + 2, end: start + 7202, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: SessionDisarm(.latched(capRule), at: start + 7202), batteryAtStart: 80, batteryAtEnd: 80,
            peakThermal: .nominal, deskMode: false)
    }

    @Test("a failure that interrupts the latch and recovers leaves the session ending at the latch's disarm")
    func interruptedLatchKeepsEnd() {
        let arming = capFires()
        watchdogFails(arming, battery: 75, at: 8000)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 70)
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 8500) == cap)

        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions == [capRecord])
    }

    @Test("two interruptions, one of them passing from one failure to another, leave the session ending at the latch's disarm")
    func interruptedTwiceKeepsEnd() {
        let arming = capFires()
        watchdogFails(arming, battery: 75, at: 8000)
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 8100) == cap)
        watchdogFails(arming, battery: 72, at: 8200)
        sensors.safetySettings = nil
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 8300) == .disarmed(.safetySettingsUnreadable))
        sensors.safetySettings = .defaults
        #expect(arming.update(with: working, at: start + 8500) == cap)

        sensors.lid = false
        arming.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions == [capRecord])
    }

    @Test("the latch write landing during the interruption still ends the session at the latch's disarm, once it recovers")
    func writeLandsDuringInterruption() {
        let arming = capFires()
        watchdogFails(arming, battery: 75, at: 8000)
        latchJournal.failsWrite = false
        #expect(arming.update(with: working, at: start + 8200) == watchdogSilent)
        #expect(latchJournal.latch == SafetyLatch(rule: capRule, setAt: start + 7202))
        // The watchdog's failure is fail closed, so it keeps the session.
        #expect(sessionLog.sessions.isEmpty)

        #expect(arming.watchdogHealthChanged(.healthy, at: start + 8500) == cap)
        arming.update(with: working, at: start + 8502)

        #expect(sessionLog.sessions == [capRecord])
        #expect(openSession.session == nil)
    }

    @Test("a relaunch once the latch's reason has returned keeps the session ending at the latch's disarm")
    func relaunchAfterInterruption() {
        let crashed = capFires()
        watchdogFails(crashed, battery: 75, at: 8000)
        #expect(crashed.watchdogHealthChanged(.healthy, at: start + 8500) == cap)

        let relaunched = agentArming()
        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 8700) == cap)
        sensors.lid = false
        relaunched.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions == [capRecord])
    }

    @Test("a relaunch into the interruption keeps the session ending at the latch's disarm once the same rule's latch is back")
    func relaunchIntoInterruption() {
        _ = capFires()

        let relaunched = agentArming()
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 75)
        #expect(
            relaunched.launch(with: working, watchdog: .unhealthy(.notResponding), at: start + 8000) == watchdogSilent)
        #expect(relaunched.watchdogHealthChanged(.healthy, at: start + 8500) == cap)
        sensors.lid = false
        relaunched.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions == [capRecord])
    }

    /// The journaled stretch is fail closed then, and one of those ends the
    /// session at the relaunch (ADR-0013).
    @Test("a relaunch during the interruption ends the session at the relaunch, where the cap fires again")
    func relaunchDuringInterruption() {
        let crashed = capFires()
        watchdogFails(crashed, battery: 75, at: 8000)

        let relaunched = agentArming()
        #expect(relaunched.launch(with: working, watchdog: .healthy, at: start + 8200) == cap)
        watchdogFails(relaunched, battery: 72, at: 8300)
        #expect(relaunched.watchdogHealthChanged(.healthy, at: start + 8500) == cap)
        sensors.lid = false
        relaunched.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions.map(\.end) == [start + 8200])
        #expect(sessionLog.sessions.map(\.batteryAtEnd) == [75])
        #expect(sessionLog.sessions.map(\.disarm) == [SessionDisarm(.latched(capRule), at: start + 7202)])
    }

    @Test("a failure that gives way to a different rule's latch ends the session when that latch's reason took over")
    func differentLatchReturns() {
        sensors.thermalLevel = .fair
        let crashed = agentArming()
        // The hot bag fires at +302, unjournaled, and the Mac cools.
        for seconds in stride(from: 0.0, through: 302, by: 2) { crashed.update(with: working, at: start + seconds) }
        #expect(crashed.controller.state == hotBag)
        sensors.thermalLevel = .nominal

        // The relaunch finds no latch, and the battery cap latches behind the
        // watchdog's failure.
        let relaunched = agentArming()
        #expect(
            relaunched.launch(with: working, watchdog: .unhealthy(.notResponding), at: start + 3000) == watchdogSilent)
        #expect(relaunched.update(with: working, at: start + 7202) == watchdogSilent)
        #expect(relaunched.latch == .rule(capRule))
        #expect(relaunched.watchdogHealthChanged(.healthy, at: start + 8500) == cap)
        sensors.lid = false
        relaunched.update(with: working, at: start + 9000)

        #expect(sessionLog.sessions.map(\.end) == [start + 8500])
        #expect(sessionLog.sessions.first?.disarm?.rule == capRule)
    }

    @Test("the same rule latching in a later session ends that one at its own disarm")
    func laterSessionHasItsOwnEnd() {
        let arming = agentArming()
        let critical = Decision.disarmed(.latched(.thermal(.critical)))
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .critical
        #expect(arming.update(with: working, at: start + 100) == critical)
        watchdogFails(arming, battery: 75, at: 110)
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 120) == critical)
        // Back at the Mac, which cools: the app arms, and the lid closes again.
        sensors.lid = false
        sensors.thermalLevel = .nominal
        #expect(arming.update(with: working, at: start + 200) == claudeCode)
        sensors.lid = true
        #expect(arming.update(with: working, at: start + 202) == claudeCode)
        sensors.thermalLevel = .critical
        #expect(arming.update(with: working, at: start + 300) == critical)
        sensors.lid = false
        arming.update(with: working, at: start + 400)

        #expect(sessionLog.sessions.map(\.end) == [start + 100, start + 300])
    }
}
