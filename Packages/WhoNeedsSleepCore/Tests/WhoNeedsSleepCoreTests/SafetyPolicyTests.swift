import Foundation
import Testing
import WhoNeedsSleepCore

/// The Policy seam for the safety rules: the battery cap and floor, the
/// thermal rule, the hot bag, fail closed, the safety latch and desk mode.
@Suite("Policy: safety rules")
struct SafetyPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let busy = AgentActivity.read([BusyAgent(name: "Claude Code", pid: 48962)])
    let onAC = PowerReading(onAC: true, batteryPercent: 80)
    let onBattery = PowerReading(onAC: false, batteryPercent: 80)
    let armed = Decision.armed(.agent(name: "Claude Code", pid: 48962))

    /// A busy agent with a healthy watchdog, so only the safety inputs decide.
    func decide(
        agents: AgentActivity? = nil, lidClosed: Bool? = true, override: ManualOverride? = nil,
        power: PowerReading? = PowerReading(onAC: false, batteryPercent: 80), thermal: ThermalLevel? = .nominal,
        settings: SafetySettings? = .defaults, capClockStart: Date? = nil, thermalSeriousSince: Date? = nil,
        warmSince: Date? = nil, latch: HeldLatch? = nil, deskMode: Bool = false
    ) -> Decision {
        Policy.decide(
            PolicySnapshot(
                agents: agents ?? busy, watchdog: .healthy, override: override, lidClosed: lidClosed, power: power,
                thermal: thermal, settings: settings, capClockStart: capClockStart,
                thermalSeriousSince: thermalSeriousSince, warmSince: warmSince, latch: latch, deskMode: deskMode,
                now: now))
    }

    @Test("a power source that can't be read disarms, on AC or battery (fail closed)")
    func powerUnreadable() {
        let decision = decide(lidClosed: false, power: nil)

        #expect(decision == .disarmed(.powerUnreadable))
        #expect(decision.description == "disarmed: can't read the battery or power source")
    }

    @Test("a thermal state that can't be read disarms (fail closed), ranked after an unreadable power source")
    func thermalUnreadable() {
        let decision = decide(lidClosed: false, thermal: nil)

        #expect(decision == .disarmed(.thermalUnreadable))
        #expect(decision.description == "disarmed: can't read the thermal state")
        #expect(decide(lidClosed: false, power: nil, thermal: nil) == .disarmed(.powerUnreadable))
    }

    @Test("safety settings that can't be read disarm (fail closed), outranking every other safety input")
    func settingsUnreadable() {
        let decision = decide(power: nil, thermal: nil, settings: nil, latch: .rule(.batteryCap(.seconds(7200))))

        #expect(decision == .disarmed(.safetySettingsUnreadable))
        #expect(decision.description == "disarmed: can't read the safety settings")
    }

    @Test("unreadable safety settings outrank a held latch, as a higher-ranked failure (R2)")
    func settingsOutrankLatch() {
        #expect(decide(settings: nil, latch: .rule(.hotBag(.seconds(300)))) == .disarmed(.safetySettingsUnreadable))
    }

    @Test("an unconfirmed guard and an unhealthy watchdog still outrank the safety settings")
    func guardAndWatchdogOutrankSettings() {
        func decide(_ guardHealth: GuardHealth, _ watchdog: WatchdogHealth) -> Decision {
            Policy.decide(
                PolicySnapshot(
                    agents: busy, guardHealth: guardHealth, watchdog: watchdog, lidClosed: nil, power: nil,
                    thermal: nil, settings: nil, now: now))
        }

        #expect(decide(.cannotConfirm(.connectionLost), .unhealthy(.notResponding)) == .disarmed(.guardCannotConfirm(.connectionLost)))
        #expect(decide(.ok, .unhealthy(.notResponding)) == .disarmed(.watchdogUnhealthy(.notResponding)))
    }

    @Test("the fail-closed reasons are warnings, unreadable agent activity included")
    func failClosedReasonsAreWarnings() {
        #expect(DisarmReason.agentsUnreadable.isFailure)
        #expect(DisarmReason.powerUnreadable.isFailure)
        #expect(DisarmReason.thermalUnreadable.isFailure)
        #expect(DisarmReason.safetySettingsUnreadable.isFailure)
    }

    @Test("a critical thermal state disarms at once, lid open or closed")
    func criticalDisarmsAtOnce() {
        let decision = decide(lidClosed: false, thermal: .critical, thermalSeriousSince: now)

        #expect(decision == .disarmed(.safetyRule(.thermal(.critical))))
        #expect(decision.description == "disarmed: the Mac is running critically hot")
        #expect(decide(lidClosed: false, thermal: .critical) == .disarmed(.safetyRule(.thermal(.critical))))
    }

    @Test("a serious thermal state disarms once it has lasted the 30 s debounce, lid open or closed")
    func seriousDisarmsAfterDebounce() {
        let decision = decide(lidClosed: false, thermal: .serious, thermalSeriousSince: now - 30)

        #expect(decision == .disarmed(.safetyRule(.thermal(.serious))))
        #expect(decision.description == "disarmed: the Mac is running seriously hot")
    }

    @Test("a serious thermal state shorter than the debounce doesn't disarm")
    func briefSeriousIsIgnored() {
        #expect(decide(lidClosed: false, thermal: .serious, thermalSeriousSince: now - 29) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(decide(lidClosed: false, thermal: .serious, thermalSeriousSince: nil) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("the debounce comes from the settings")
    func debounceFromSettings() {
        var settings = SafetySettings.defaults
        settings.thermalDebounce = 90

        #expect(decide(lidClosed: false, thermal: .serious, settings: settings, thermalSeriousSince: now - 60) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(decide(lidClosed: false, thermal: .serious, settings: settings, thermalSeriousSince: now - 90) == .disarmed(.safetyRule(.thermal(.serious))))
    }

    @Test("with the thermal rule off, serious doesn't disarm but critical still does")
    func thermalRuleOff() {
        var settings = SafetySettings.defaults
        settings.thermalRuleEnabled = false

        #expect(decide(lidClosed: false, thermal: .serious, settings: settings, thermalSeriousSince: now - 600) == .armed(.agent(name: "Claude Code", pid: 48962)))
        #expect(decide(lidClosed: false, thermal: .critical, settings: settings) == .disarmed(.safetyRule(.thermal(.critical))))
    }

    @Test("fair and nominal don't trip the thermal rule")
    func fairIsNotHot() {
        #expect(decide(lidClosed: false, thermal: .fair, thermalSeriousSince: now - 600) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("an unreadable power source outranks a critical thermal state, which names itself over a debounced serious")
    func thermalRanking() {
        #expect(decide(lidClosed: false, power: nil, thermal: .critical) == .disarmed(.powerUnreadable))
        #expect(decide(lidClosed: false, thermal: .critical, thermalSeriousSince: now - 600) == .disarmed(.safetyRule(.thermal(.critical))))
    }

    @Test("on battery at or below the 15% floor, the app disarms or won't arm, lid open or closed", arguments: [15, 14, 0])
    func batteryFloorDisarms(percent: Int) {
        let decision = decide(lidClosed: false, power: PowerReading(onAC: false, batteryPercent: percent))

        #expect(decision == .disarmed(.safetyRule(.batteryFloor(percent: percent, floor: 15))))
        #expect(decision.description == "disarmed: battery at \(percent)%, at or below the 15% floor")
    }

    @Test("above the floor on battery, the app arms")
    func aboveFloorArms() {
        #expect(decide(lidClosed: false, power: PowerReading(onAC: false, batteryPercent: 16)) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("the floor is ignored on AC, charging or not")
    func floorIgnoredOnAC() {
        #expect(decide(power: PowerReading(onAC: true, batteryPercent: 3)) == .armed(.agent(name: "Claude Code", pid: 48962)))
    }

    @Test("the floor comes from the settings")
    func floorFromSettings() {
        var settings = SafetySettings.defaults
        settings.batteryFloor = 30

        #expect(decide(lidClosed: false, power: PowerReading(onAC: false, batteryPercent: 30), settings: settings) == .disarmed(.safetyRule(.batteryFloor(percent: 30, floor: 30))))
    }

    @Test("the thermal rule outranks the battery floor")
    func thermalOutranksFloor() {
        #expect(decide(lidClosed: false, power: PowerReading(onAC: false, batteryPercent: 10), thermal: .serious, thermalSeriousSince: now - 30) == .disarmed(.safetyRule(.thermal(.serious))))
    }

    @Test("warm for 5 min with the lid closed on battery disarms (hot bag), and latches")
    func hotBagDisarms() {
        let decision = decide(thermal: .fair, warmSince: now - 300)

        #expect(decision == .disarmed(.latched(.hotBag(.seconds(300)))))
        #expect(
            decision.description
                == "disarmed: warm for 5 min with the lid closed on battery (hot bag), until the lid opens")
        #expect(decide(thermal: .serious, thermalSeriousSince: now, warmSince: now - 300) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("warm for less than 5 min doesn't disarm")
    func briefWarmthIsIgnored() {
        #expect(decide(thermal: .fair, warmSince: now - 299) == armed)
        #expect(decide(thermal: .fair, warmSince: nil) == armed)
    }

    @Test("the hot bag applies only with the lid closed (or unknown) on battery, and not when nominal")
    func hotBagScope() {
        #expect(decide(lidClosed: nil, thermal: .fair, warmSince: now - 300) == .disarmed(.latched(.hotBag(.seconds(300)))))
        #expect(decide(lidClosed: false, thermal: .fair, warmSince: now - 300) == armed)
        #expect(decide(power: onAC, thermal: .fair, warmSince: now - 300) == armed)
        #expect(decide(thermal: .nominal, warmSince: now - 300) == armed)
    }

    @Test("the hot bag can be switched off, and its length comes from the settings")
    func hotBagSettings() {
        var settings = SafetySettings.defaults
        settings.hotBagEnabled = false
        #expect(decide(thermal: .fair, settings: settings, warmSince: now - 3600) == armed)

        settings = .defaults
        settings.hotBagDuration = 600
        #expect(decide(thermal: .fair, settings: settings, warmSince: now - 300) == armed)
        #expect(decide(thermal: .fair, settings: settings, warmSince: now - 600) == .disarmed(.latched(.hotBag(.seconds(600)))))
    }

    @Test("a lid-closed session on battery for 2 h disarms (battery cap), and latches")
    func batteryCapDisarms() {
        let decision = decide(capClockStart: now - 7200)

        #expect(decision == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(
            decision.description == "disarmed: on battery for 2 h with the lid closed (battery cap), until the lid opens")
        #expect(decide(capClockStart: now - 7199) == armed)
    }

    @Test("the battery cap applies only with the lid closed (or unknown) on battery")
    func batteryCapScope() {
        #expect(decide(lidClosed: nil, capClockStart: now - 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(decide(lidClosed: false, capClockStart: now - 7200) == armed)
        #expect(decide(power: onAC, capClockStart: now - 7200) == armed)
        #expect(decide(capClockStart: nil) == armed)
    }

    @Test("the battery cap comes from the settings")
    func batteryCapFromSettings() {
        var settings = SafetySettings.defaults
        settings.batteryCap = 90 * 60

        let decision = decide(settings: settings, capClockStart: now - 90 * 60)

        #expect(decision == .disarmed(.latched(.batteryCap(.seconds(5400)))))
        #expect(decision.description.hasPrefix("disarmed: on battery for 1 h 30 min with the lid closed"))
    }

    @Test("ranking: the battery floor, then the hot bag, then the battery cap")
    func floorHotBagCapRanking() {
        let low = PowerReading(onAC: false, batteryPercent: 10)

        #expect(decide(power: low, thermal: .fair, capClockStart: now - 7200, warmSince: now - 300) == .disarmed(.latched(.batteryFloor(percent: 10, floor: 15))))
        #expect(decide(thermal: .fair, capClockStart: now - 7200, warmSince: now - 300) == .disarmed(.latched(.hotBag(.seconds(300)))))
    }

    @Test("every safety rule disarms under a manual override too")
    func rulesDisarmTheOverride() {
        let override = ManualOverride(until: nil)

        #expect(decide(agents: .read([]), override: override, capClockStart: now - 7200) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(decide(agents: .read([]), lidClosed: false, override: override, thermal: .critical) == .disarmed(.safetyRule(.thermal(.critical))))
        #expect(decide(agents: .read([]), lidClosed: false, override: override, power: nil) == .disarmed(.powerUnreadable))
    }

    @Test("the thermal rule and the battery floor latch when they fire with the lid closed or unknown, not open", arguments: [true, nil] as [Bool?])
    func thermalAndFloorLatchWithLidClosed(lidClosed: Bool?) {
        let low = PowerReading(onAC: false, batteryPercent: 10)

        #expect(decide(lidClosed: lidClosed, thermal: .critical) == .disarmed(.latched(.thermal(.critical))))
        #expect(decide(lidClosed: lidClosed, thermal: .serious, thermalSeriousSince: now - 30) == .disarmed(.latched(.thermal(.serious))))
        #expect(decide(lidClosed: lidClosed, power: low) == .disarmed(.latched(.batteryFloor(percent: 10, floor: 15))))
        #expect(decide(lidClosed: false, power: low) == .disarmed(.safetyRule(.batteryFloor(percent: 10, floor: 15))))
    }

    @Test("fail closed never latches, even with the lid closed")
    func failClosedDoesNotLatch() {
        #expect(decide(power: nil) == .disarmed(.powerUnreadable))
        #expect(decide(thermal: nil) == .disarmed(.thermalUnreadable))
        #expect(decide(settings: nil) == .disarmed(.safetySettingsUnreadable))
    }

    @Test("while the latch holds, the latched rule stays the reason with the lid closed or unknown", arguments: [true, nil] as [Bool?])
    func latchHolds(lidClosed: Bool?) {
        let decision = decide(lidClosed: lidClosed, latch: .rule(.hotBag(.seconds(300))))

        #expect(decision == .disarmed(.latched(.hotBag(.seconds(300)))))
        #expect(decision.description == "disarmed: warm for 5 min with the lid closed on battery (hot bag), until the lid opens")
    }

    @Test("the latch blocks a manual override, on AC and with every reading calm")
    func latchBlocksOverride() {
        #expect(
            decide(agents: .read([]), override: ManualOverride(until: nil), power: onAC, latch: .rule(.thermal(.critical)))
                == .disarmed(.latched(.thermal(.critical))))
    }

    @Test("the latched rule outranks unreadable readings and every rule that fires later")
    func latchOutranksLaterRules() {
        #expect(decide(power: nil, thermal: nil, latch: .rule(.batteryCap(.seconds(7200)))) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
        #expect(decide(thermal: .critical, latch: .rule(.batteryCap(.seconds(7200)))) == .disarmed(.latched(.batteryCap(.seconds(7200)))))
    }

    @Test("a reading with the lid open ends the latch: the app arms if nothing else stops it")
    func lidOpenEndsLatch() {
        #expect(decide(lidClosed: false, latch: .rule(.batteryCap(.seconds(7200)))) == armed)
        #expect(decide(lidClosed: false, power: nil, latch: .rule(.batteryCap(.seconds(7200)))) == .disarmed(.powerUnreadable))
    }

    @Test("a safety rule isn't a warning, latched or not")
    func latchedIsNotAWarning() {
        for rule in [SafetyRule.batteryCap(.seconds(7200)), .batteryFloor(percent: 14, floor: 15), .thermal(.serious), .thermal(.critical), .hotBag(.seconds(300))] {
            #expect(!DisarmReason.safetyRule(rule).isFailure)
            #expect(!DisarmReason.latched(rule).isFailure)
        }
    }

    @Test("a latch that can't be read holds with the lid closed or unknown, as a warning", arguments: [true, nil] as [Bool?])
    func unreadableLatchHolds(lidClosed: Bool?) {
        #expect(decide(lidClosed: lidClosed, power: onAC, latch: .unreadable) == .disarmed(.safetyLatchUnreadable))
        #expect(DisarmReason.safetyLatchUnreadable.isFailure)
    }

    @Test("a reading with the lid open ends a latch that can't be read")
    func lidOpenEndsUnreadableLatch() {
        #expect(decide(lidClosed: false, latch: .unreadable) == armed)
    }

    @Test("unreadable safety settings outrank a latch that can't be read")
    func settingsOutrankUnreadableLatch() {
        #expect(decide(settings: nil, latch: .unreadable) == .disarmed(.safetySettingsUnreadable))
    }

    // MARK: Which rule latches, apart from the reason shown (R4)

    /// The latching rule Policy finds from the readings that can be read, with
    /// a busy agent and, unless a test says otherwise, the lid closed.
    func latchingRule(
        lidClosed: Bool? = true, guardHealth: GuardHealth = .ok, watchdog: WatchdogHealth = .healthy,
        power: PowerReading? = PowerReading(onAC: false, batteryPercent: 80), thermal: ThermalLevel? = .nominal,
        settings: SafetySettings? = .defaults, capClockStart: Date? = nil, thermalSeriousSince: Date? = nil,
        warmSince: Date? = nil
    ) -> SafetyRule? {
        Policy.latchingRule(
            PolicySnapshot(
                agents: busy, guardHealth: guardHealth, watchdog: watchdog, lidClosed: lidClosed, power: power,
                thermal: thermal, settings: settings, capClockStart: capClockStart,
                thermalSeriousSince: thermalSeriousSince, warmSince: warmSince, now: now))
    }

    @Test("a critical reading latches behind every higher-ranked failure, needing only the thermal reading")
    func criticalLatchesBehindFailures() {
        #expect(latchingRule(watchdog: .unhealthy(.notResponding), thermal: .critical) == .thermal(.critical))
        #expect(latchingRule(guardHealth: .cannotConfirm(.connectionLost), thermal: .critical) == .thermal(.critical))
        #expect(latchingRule(power: nil, thermal: .critical) == .thermal(.critical))
        #expect(latchingRule(thermal: .critical, settings: nil) == .thermal(.critical))
        #expect(latchingRule(lidClosed: nil, power: nil, thermal: .critical, settings: nil) == .thermal(.critical))
    }

    @Test("serious needs the settings for its debounce, so it doesn't latch while they can't be read")
    func seriousNeedsSettings() {
        #expect(latchingRule(power: nil, thermal: .serious, thermalSeriousSince: now - 30) == .thermal(.serious))
        #expect(latchingRule(thermal: .serious, settings: nil, thermalSeriousSince: now - 600) == nil)
    }

    @Test("the floor needs the power reading and the settings")
    func floorNeedsPowerAndSettings() {
        let low = PowerReading(onAC: false, batteryPercent: 10)

        #expect(latchingRule(watchdog: .unhealthy(.notRegistered), power: low, thermal: nil) == .batteryFloor(percent: 10, floor: 15))
        #expect(latchingRule(power: low, settings: nil) == nil)
    }

    @Test("the battery cap and the hot bag need the power reading, the settings and their clocks")
    func capAndHotBagNeedPowerAndSettings() {
        #expect(latchingRule(watchdog: .unhealthy(.notResponding), thermal: nil, capClockStart: now - 7200) == .batteryCap(.seconds(7200)))
        #expect(latchingRule(power: nil, capClockStart: now - 7200) == nil)
        #expect(latchingRule(settings: nil, capClockStart: now - 7200) == nil)
        #expect(latchingRule(watchdog: .unhealthy(.notResponding), thermal: .fair, warmSince: now - 300) == .hotBag(.seconds(300)))
        #expect(latchingRule(power: nil, thermal: .fair, warmSince: now - 300) == nil)
        // The warm clock is enough: the hot bag needs no current thermal reading.
        #expect(latchingRule(thermal: nil, warmSince: now - 300) == .hotBag(.seconds(300)))
        #expect(latchingRule(lidClosed: false, thermal: nil, warmSince: now - 300) == nil)
        #expect(latchingRule(thermal: .fair, settings: nil, warmSince: now - 300) == nil)
    }

    @Test("nothing latches with the lid open, or when no rule fires")
    func noLatchWithLidOpenOrCalm() {
        #expect(latchingRule(lidClosed: false, watchdog: .unhealthy(.notResponding), thermal: .critical) == nil)
        #expect(latchingRule(lidClosed: false, power: PowerReading(onAC: false, batteryPercent: 10)) == nil)
        #expect(latchingRule(watchdog: .unhealthy(.notResponding)) == nil)
    }

    @Test("the latching rule follows the ranking: critical, serious, floor, hot bag, cap")
    func latchingRuleRanking() {
        let low = PowerReading(onAC: false, batteryPercent: 10)

        #expect(latchingRule(power: low, thermal: .critical, capClockStart: now - 7200, warmSince: now - 300) == .thermal(.critical))
        #expect(latchingRule(power: low, thermal: .fair, capClockStart: now - 7200, warmSince: now - 300) == .batteryFloor(percent: 10, floor: 15))
        #expect(latchingRule(thermal: .fair, capClockStart: now - 7200, warmSince: now - 300) == .hotBag(.seconds(300)))
    }

    @Test("the reason shown keeps the ranking: a higher-ranked failure shows over a rule that latches behind it")
    func failureShowsOverHiddenRule() {
        let decision = Policy.decide(
            PolicySnapshot(
                agents: busy, watchdog: .unhealthy(.notResponding), lidClosed: true, power: onBattery,
                thermal: .critical, settings: .defaults, now: now))

        #expect(decision == .disarmed(.watchdogUnhealthy(.notResponding)))
    }

    @Test("desk mode only labels: every decision is the same with it on or off")
    func deskModeOnlyLabels() {
        let cases: [(Bool?, PowerReading?, ThermalLevel?, Date?, Date?, HeldLatch?)] = [
            (true, onAC, .nominal, nil, nil, nil),
            (true, onAC, .critical, nil, nil, nil),
            (true, onAC, .serious, now - 30, nil, nil),
            (true, onAC, nil, nil, nil, nil),
            (nil, onAC, .nominal, nil, nil, .rule(.thermal(.serious))),
            (true, onBattery, .fair, nil, now - 300, nil),
        ]
        for (lidClosed, power, thermal, seriousSince, warmSince, latch) in cases {
            func decide(deskMode: Bool) -> Decision {
                self.decide(
                    lidClosed: lidClosed, power: power, thermal: thermal, thermalSeriousSince: seriousSince,
                    warmSince: warmSince, latch: latch, deskMode: deskMode)
            }
            #expect(decide(deskMode: true) == decide(deskMode: false))
        }
    }
}
