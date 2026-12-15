import Foundation
import Testing
import WhoNeedsSleepCore

/// The safety rules on the arming path: readings from the sensors, folded into
/// the safety clocks, and the journaled safety latch.
@MainActor
@Suite("Safety rules while arming")
struct SafetyArmingTests {
    let calls = CallLog()
    let journal: FakeJournal
    let latchJournal = FakeSafetyLatchJournal()
    let sensors = FakeSafetySensors()
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let start = Recorded.start
    let booted = Recorded.start - 86400

    init() {
        journal = FakeJournal(calls)
    }

    func agentArming(bootedAt: Date? = Recorded.start - 86400) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: .healthy, bootTime: FakeBootTime(booted: bootedAt), sensors: sensors, latchJournal: latchJournal,
            sessionLog: FakeSessionLog(), openSessionJournal: FakeOpenSessionJournal())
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

    /// Closes the lid on battery, as when the Mac goes into a bag.
    func intoTheBag() {
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
    }

    @Test("a lid-closed session on battery disarms after the 2 h battery cap, and latches")
    func batteryCapFires() {
        intoTheBag()
        let arming = agentArming()
        #expect(arming.update(with: working, at: start) == claudeCode)
        // The session starts at the first reading armed.
        arming.update(with: working, at: start + 2)

        #expect(arming.update(with: working, at: start + 7201) == claudeCode)
        let decision = arming.update(with: working, at: start + 7202)

        #expect(decision == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(arming.latch == .rule(.batteryCap(.seconds(7200))))
        #expect(latchJournal.latch == SafetyLatch(rule: .batteryCap(.seconds(7200)), setAt: start + 7202))
    }

    @Test("connecting power restarts the battery cap")
    func powerRestartsCap() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        arming.update(with: working, at: start + 3600)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        arming.update(with: working, at: start + 3602)

        #expect(arming.update(with: working, at: start + 7202) == claudeCode)
        #expect(arming.update(with: working, at: start + 3602 + 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("an unplug that sleeps the Mac counts the battery cap from before the sleep, so the wake disarms")
    func unplugThatSleepsCountsFromBeforeTheSleep() {
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        let arming = agentArming()
        arming.update(with: working, at: start)
        #expect(arming.update(with: working, at: start + 2) == claudeCode)

        // The unplug sleeps the Mac before the next reading; the first
        // battery reading is a DarkWake just short of the cap's length.
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 2 + 7199) == claudeCode)
        #expect(arming.update(with: working, at: start + 2 + 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("the latch keeps a busy agent and a manual override from arming while the lid stays closed, even on AC")
    func latchHolds() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.latched(.thermal(.critical))))

        sensors.thermalLevel = .nominal
        sensors.powerReading = PowerReading(onAC: true, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 600) == .disarmed(.latched(.thermal(.critical))))
        #expect(arming.startOverride(for: nil, at: start + 602) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("an unknown lid neither ends the latch nor lets the app arm")
    func unknownLidKeepsLatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)

        sensors.thermalLevel = .nominal
        sensors.lid = nil
        #expect(arming.update(with: working, at: start + 600) == .disarmed(.latched(.thermal(.critical))))
        #expect(latchJournal.latch != nil)
    }

    @Test("a reading with the lid open ends the latch and clears it from the journal, so the app arms again")
    func lidOpenEndsLatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)

        sensors.thermalLevel = .nominal
        sensors.lid = false
        #expect(arming.update(with: working, at: start + 600) == claudeCode)
        #expect(arming.latch == nil)
        #expect(latchJournal.latch == nil)
    }

    @Test("with the lid open, the thermal rule disarms without latching and re-arms once below serious")
    func lidOpenThermalReArms() {
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .serious
        for seconds in stride(from: 2.0, through: 30, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == claudeCode)
        }
        #expect(arming.update(with: working, at: start + 32) == .disarmed(.safetyRule(.thermal(.serious))))
        #expect(arming.latch == nil)
        #expect(latchJournal.writes == 0)

        sensors.thermalLevel = .fair
        #expect(arming.update(with: working, at: start + 34) == claudeCode)
    }

    @Test("a brief serious spike doesn't disarm")
    func briefSpikeIgnored() {
        let arming = agentArming()
        sensors.thermalLevel = .serious
        for seconds in stride(from: 0.0, through: 20, by: 2) { arming.update(with: working, at: start + seconds) }
        sensors.thermalLevel = .fair
        arming.update(with: working, at: start + 22)
        sensors.thermalLevel = .serious
        for seconds in stride(from: 24.0, through: 40, by: 2) { arming.update(with: working, at: start + seconds) }

        #expect(arming.update(with: working, at: start + 42) == claudeCode)
    }

    @Test("readings that can't be read disarm without latching, and the app re-arms once they're back")
    func failClosedDoesNotLatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.powerReading = nil
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.powerUnreadable))
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        sensors.thermalLevel = nil
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.thermalUnreadable))
        sensors.thermalLevel = .nominal
        sensors.safetySettings = nil
        #expect(arming.update(with: working, at: start + 6) == .disarmed(.safetySettingsUnreadable))

        sensors.safetySettings = .defaults
        #expect(arming.update(with: working, at: start + 8) == claudeCode)
        #expect(latchJournal.writes == 0)
    }

    @Test("the settings are read fresh for each decision")
    func settingsReadFresh() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        var settings = SafetySettings.defaults
        settings.batteryCap = 600
        sensors.safetySettings = settings

        #expect(arming.update(with: working, at: start + 602) == .disarmed(.latched(.batteryCap(.seconds(600)))))
    }

    @Test("a latch that can't be written still holds")
    func unwritableLatchHolds() {
        intoTheBag()
        latchJournal.failsWrite = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)

        sensors.thermalLevel = .nominal
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("a latch whose clear fails still ends with the lid open, and the clear is retried at the next lid-open reading")
    func failedClearIsRetried() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .nominal
        sensors.lid = false
        latchJournal.failsClear = true

        #expect(arming.update(with: working, at: start + 4) == claudeCode)
        #expect(latchJournal.latch != nil)

        latchJournal.failsClear = false
        arming.update(with: working, at: start + 6)
        #expect(latchJournal.latch == nil)
    }

    @Test("a latch whose write failed is journaled once the journal works again, with the time it was set")
    func failedLatchWriteIsRetried() {
        intoTheBag()
        latchJournal.failsWrite = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        #expect(latchJournal.latch == nil)

        latchJournal.failsWrite = false
        sensors.thermalLevel = .nominal
        arming.update(with: working, at: start + 4)

        #expect(latchJournal.latch == SafetyLatch(rule: .thermal(.critical), setAt: start + 2))
        arming.update(with: working, at: start + 6)
        #expect(latchJournal.writes == 2)
    }

    @Test("a latching rule latches and is journaled while disarmed too, with no agent busy")
    func latchesWhileIdle() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: idle, at: start)
        sensors.thermalLevel = .critical

        #expect(arming.update(with: idle, at: start + 2) == .disarmed(.latched(.thermal(.critical))))
        #expect(latchJournal.latch?.rule == .thermal(.critical))
        sensors.thermalLevel = .nominal
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("after a failed clear with the lid open, the latch is over: closing the lid again doesn't bring it back")
    func failedClearDoesNotRelatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .nominal
        sensors.lid = false
        latchJournal.failsClear = true
        arming.update(with: working, at: start + 4)
        #expect(arming.latch == nil)

        sensors.lid = true
        #expect(arming.update(with: working, at: start + 6) == claudeCode)
    }

    @Test("a recheck while disarmed ends the latch on a lid-open reading, but doesn't arm")
    func recheckWhileDisarmedEndsLatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .nominal
        sensors.lid = false
        let before = calls.entries

        #expect(arming.recheckPolicy(at: start + 3) == .disarmed(.latched(.thermal(.critical))))
        #expect(arming.latch == nil)
        #expect(latchJournal.latch == nil)
        #expect(calls.entries == before)

        // The lid closes again before the next poll: no latch to hold.
        sensors.lid = true
        #expect(arming.update(with: working, at: start + 4) == claudeCode)
    }

    @Test("one unreadable power reading late in a bag session doesn't hand the session a fresh battery cap")
    func failClosedKeepsBatteryCap() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        #expect(arming.update(with: working, at: start + 7190) == claudeCode)
        sensors.powerReading = nil
        #expect(arming.update(with: working, at: start + 7192) == .disarmed(.powerUnreadable))
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 7194) == claudeCode)

        #expect(arming.update(with: working, at: start + 7202) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("a recheck while disarmed latches a rule it sees with the lid closed, without arming, so a later poll can't arm")
    func recheckWhileDisarmedLatches() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.powerReading = nil
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.powerUnreadable))
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        sensors.thermalLevel = .critical
        let before = calls.entries

        #expect(arming.recheckPolicy(at: start + 3) == .disarmed(.powerUnreadable))
        #expect(arming.latch == .rule(.thermal(.critical)))
        #expect(latchJournal.latch == SafetyLatch(rule: .thermal(.critical), setAt: start + 3))
        #expect(calls.entries == before)

        sensors.thermalLevel = .nominal
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("critical heat seen while the watchdog is unhealthy latches, so the app stays disarmed when it recovers")
    func criticalBehindWatchdogLatches() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.watchdogHealthChanged(.unhealthy(.notResponding), at: start + 3)
        sensors.thermalLevel = .critical
        #expect(arming.recheckPolicy(at: start + 4) == .disarmed(.watchdogUnhealthy(.notResponding)))
        #expect(arming.latch == .rule(.thermal(.critical)))
        #expect(latchJournal.latch?.rule == .thermal(.critical))
        sensors.thermalLevel = .nominal
        arming.update(with: working, at: start + 6)

        #expect(arming.watchdogHealthChanged(.healthy, at: start + 7) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("critical heat seen while the power source can't be read latches, so the app stays disarmed once it reads again")
    func criticalBehindUnreadablePowerLatches() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.powerReading = nil
        arming.update(with: working, at: start + 3)
        sensors.thermalLevel = .critical
        // The latched rule ranks above an unreadable power source, so it shows
        // from the poll that sets it.
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
        sensors.thermalLevel = .nominal
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)

        #expect(arming.update(with: working, at: start + 6) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("the latch keeps the first rule: a later rule neither replaces it nor is journaled")
    func latchKeepsFirstRule() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .nominal
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 5)

        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
        #expect(arming.latch == .rule(.thermal(.critical)))
        #expect(latchJournal.writes == 1)
    }

    @Test("a rule that fires while an unreadable latch holds replaces it and is journaled, so a relaunch still latches")
    func ruleReplacesUnreadableLatch() {
        intoTheBag()
        // A transient read failure over an entry from an earlier boot.
        latchJournal.preload(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: booted - 60))
        latchJournal.unreadable = true
        let arming = agentArming()
        latchJournal.unreadable = false
        #expect(arming.launch(with: working, watchdog: .healthy, at: start) == .disarmed(.safetyLatchUnreadable))

        sensors.thermalLevel = .critical
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.latched(.thermal(.critical))))
        #expect(latchJournal.latch == SafetyLatch(rule: .thermal(.critical), setAt: start + 2))
        sensors.thermalLevel = .nominal
        arming.update(with: working, at: start + 4)

        // The same boot, the lid never opened.
        let relaunched = agentArming()
        #expect(
            relaunched.launch(with: working, watchdog: .healthy, at: start + 60)
                == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("the hot bag fires from the warm clock when the thermal state can't be read, and latches")
    func hotBagWithThermalUnreadable() {
        intoTheBag()
        sensors.thermalLevel = .fair
        let arming = agentArming()
        // The warm clock starts with the session at +2, so the hot bag fires
        // at +302, while the thermal state can't be read.
        for seconds in stride(from: 0.0, through: 298, by: 2) { arming.update(with: working, at: start + seconds) }
        #expect(arming.controller.state == claudeCode)
        sensors.thermalLevel = nil
        for seconds in stride(from: 300.0, through: 310, by: 2) { arming.update(with: working, at: start + seconds) }
        sensors.thermalLevel = .nominal

        #expect(arming.update(with: working, at: start + 312) == .disarmed(.latched(.hotBag(.seconds(300)))))
        #expect(arming.latch == .rule(.hotBag(.seconds(300))))
    }

    @Test("after a sleep, no hot bag without warm evidence: an unreadable thermal state doesn't restart the warm clock")
    func noHotBagAfterGapWithoutWarmReading() {
        intoTheBag()
        sensors.thermalLevel = .fair
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 4)
        sensors.thermalLevel = nil
        arming.update(with: working, at: start + 6)
        // An hour asleep, then 5 min awake with the thermal state still unreadable.
        for seconds in stride(from: 3606.0, through: 3606 + 300, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == .disarmed(.thermalUnreadable))
        }
        #expect(arming.latch == nil)
    }

    @Test("after a sleep, a fair reading restarts the warm clock, and the hot bag fires 5 min later")
    func hotBagAfterGapWithWarmReading() {
        intoTheBag()
        sensors.thermalLevel = .fair
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 4)
        for seconds in stride(from: 3604.0, to: 3904, by: 2) {
            #expect(arming.update(with: working, at: start + seconds) == claudeCode)
        }

        #expect(arming.update(with: working, at: start + 3904) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("the battery cap latches while the watchdog is unhealthy, as the kept session's clock runs on")
    func capLatchesBehindWatchdog() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.watchdogHealthChanged(.unhealthy(.notResponding), at: start + 3)
        for seconds in stride(from: 4.0, to: 7202, by: 2) { arming.update(with: working, at: start + seconds) }
        #expect(arming.latch == nil)

        arming.update(with: working, at: start + 7202)
        #expect(arming.latch == .rule(.batteryCap(.seconds(7200))))
        #expect(arming.watchdogHealthChanged(.healthy, at: start + 7203) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("a disarmed recheck while the settings can't be read doesn't end the latch with the lid closed")
    func recheckBehindSettingsKeepsLatch() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        #expect(arming.update(with: working, at: start + 2) == .disarmed(.latched(.thermal(.critical))))
        sensors.thermalLevel = .nominal
        sensors.safetySettings = nil
        arming.recheckPolicy(at: start + 3)
        sensors.safetySettings = .defaults

        #expect(arming.latch == .rule(.thermal(.critical)))
        #expect(arming.update(with: working, at: start + 4) == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("a recheck while disarmed never arms, even when Policy now would; arming waits for the poll")
    func recheckNeverArms() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.powerReading = nil
        arming.update(with: working, at: start + 2)
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        let before = calls.entries

        #expect(arming.recheckPolicy(at: start + 3) == .disarmed(.powerUnreadable))
        #expect(calls.entries == before)
        #expect(arming.update(with: working, at: start + 4) == claudeCode)
    }

    @Test("a latch write still pending when the lid opens is dropped: closing the lid again doesn't journal the ended latch")
    func pendingWriteDroppedOnLidOpen() {
        intoTheBag()
        latchJournal.failsWrite = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        sensors.thermalLevel = .critical
        arming.update(with: working, at: start + 2)
        sensors.thermalLevel = .nominal
        sensors.lid = false
        arming.update(with: working, at: start + 4)
        latchJournal.failsWrite = false
        sensors.lid = true

        #expect(arming.update(with: working, at: start + 6) == claudeCode)
        #expect(latchJournal.latch == nil)
    }

    @Test("the kept session's clocks keep running during a fail-closed disarm, so the cap can fire and latch while disarmed")
    func capFiresWhileFailClosed() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.update(with: working, at: start + 7000)
        #expect(arming.update(with: nil, at: start + 7002) == .disarmed(.agentsUnreadable))
        for seconds in stride(from: 7004.0, to: 7202, by: 2) { arming.update(with: nil, at: start + seconds) }

        #expect(arming.update(with: nil, at: start + 7202) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(latchJournal.latch?.rule == .batteryCap(.seconds(7200)))
    }

    @Test("a lid-open recheck during a fail-closed disarm ends the session, so the next arming starts a new cap")
    func lidOpenRecheckEndsKeptSession() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        sensors.powerReading = nil
        arming.update(with: working, at: start + 7000)
        sensors.lid = false
        arming.recheckPolicy(at: start + 7001)
        sensors.lid = true
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 7002) == claudeCode)
        arming.update(with: working, at: start + 7004)

        #expect(arming.update(with: working, at: start + 7300) == claudeCode)
    }

    @Test("a normal disarm with the lid closed ends the session, so the next arming starts a new battery cap")
    func normalDisarmStartsNewCap() {
        intoTheBag()
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 2)
        arming.disarmManually(at: start + 3600)
        arming.update(with: idle, at: start + 3602)
        arming.update(with: working, at: start + 3604)
        arming.update(with: working, at: start + 3606)

        #expect(arming.update(with: working, at: start + 7202) == claudeCode)
        #expect(arming.update(with: working, at: start + 3606 + 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    // MARK: Launch

    @Test("a latch journaled in this boot holds after a relaunch with the lid closed, even for a manual override")
    func latchSurvivesRelaunch() {
        intoTheBag()
        latchJournal.preload(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: start - 60))
        let arming = agentArming()

        #expect(arming.launch(with: working, watchdog: .healthy, at: start) == .disarmed(.latched(.hotBag(.seconds(300)))))
        #expect(arming.startOverride(for: 3600, at: start + 2) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("a latch from an earlier boot is cleared at launch")
    func latchFromEarlierBootCleared() {
        intoTheBag()
        latchJournal.preload(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: booted - 60))
        let arming = agentArming()

        #expect(arming.launch(with: working, watchdog: .healthy, at: start) == claudeCode)
        #expect(latchJournal.latch == nil)
    }

    @Test("a stale latch whose clear fails at launch is cleared at the next lid-open reading")
    func staleLatchClearRetried() {
        intoTheBag()
        latchJournal.preload(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: booted - 60))
        latchJournal.failsClear = true
        let arming = agentArming()
        #expect(arming.launch(with: working, watchdog: .healthy, at: start) == claudeCode)
        #expect(latchJournal.latch != nil)

        latchJournal.failsClear = false
        sensors.lid = false
        arming.update(with: working, at: start + 2)

        #expect(latchJournal.latch == nil)
    }

    @Test("a latch that can't be read counts as set until the lid opens")
    func unreadableLatchHolds() {
        intoTheBag()
        latchJournal.unreadable = true
        let arming = agentArming()

        let decision = arming.launch(with: working, watchdog: .healthy, at: start)

        #expect(decision == .disarmed(.safetyLatchUnreadable))
        #expect(decision.description == "disarmed: can't read the safety latch, until the lid opens")

        sensors.lid = false
        #expect(arming.update(with: working, at: start + 2) == claudeCode)
        #expect(!latchJournal.unreadable)
    }

    // MARK: Desk mode

    @Test("desk mode: the lid closed or unknown, on AC, with an external display", arguments: [
        (true as Bool?, true, true as Bool?, true),
        (nil, true, true, true),
        (false, true, true, false),
        (true, false, true, false),
        (true, true, false, false),
        // An unreadable display list isn't desk mode.
        (true, true, nil, false),
    ])
    func deskMode(lidClosed: Bool?, onAC: Bool, externalDisplay: Bool?, deskMode: Bool) {
        sensors.lid = lidClosed
        sensors.powerReading = PowerReading(onAC: onAC, batteryPercent: 80)
        sensors.externalDisplay = externalDisplay
        let arming = agentArming()

        #expect(arming.update(with: working, at: start) == claudeCode)
        #expect(arming.deskMode == deskMode)
    }

    @Test("an undock with the lid closed stays armed and starts the battery cap's clock")
    func undockStartsCap() {
        sensors.lid = true
        sensors.externalDisplay = true
        let arming = agentArming()
        arming.update(with: working, at: start)
        arming.update(with: working, at: start + 3600)
        #expect(arming.deskMode)

        sensors.externalDisplay = false
        sensors.powerReading = PowerReading(onAC: false, batteryPercent: 80)
        #expect(arming.update(with: working, at: start + 3602) == claudeCode)
        #expect(!arming.deskMode)
        // The switch counts from the AC reading before it (#50).
        #expect(arming.update(with: working, at: start + 3600 + 7199) == claudeCode)
        #expect(arming.update(with: working, at: start + 3600 + 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }
}
