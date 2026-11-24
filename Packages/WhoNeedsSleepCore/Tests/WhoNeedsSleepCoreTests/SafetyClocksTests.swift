import Foundation
import Testing
import WhoNeedsSleepCore

/// The SafetyClocks seam: readings folded in, in order, the safety rules'
/// clocks and the lid-closed session out.
@Suite("Safety clocks")
struct SafetyClocksTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let onAC = PowerReading(onAC: true, batteryPercent: 80)
    let onBattery = PowerReading(onAC: false, batteryPercent: 80)

    /// Folds readings into SafetyClocks, each at `start` plus the given
    /// seconds. Unless a test says otherwise: armed, the lid closed, on
    /// battery and nominal.
    struct Readings {
        var clocks = SafetyClocks()
        let start: Date

        mutating func read(
            at seconds: TimeInterval, lidClosed: Bool? = true,
            power: PowerReading? = PowerReading(onAC: false, batteryPercent: 80), thermal: ThermalLevel? = .nominal,
            deskMode: Bool = false, armed: Bool = true, failClosed: Bool = false
        ) {
            clocks.fold(
                SafetyReading(
                    lidClosed: lidClosed, power: power, thermal: thermal, deskMode: deskMode, armed: armed,
                    failClosed: failClosed, now: start + seconds))
        }

        /// Readings every 2 s from `from` to `to`, inclusive, all alike.
        mutating func read(
            from: TimeInterval, to: TimeInterval, lidClosed: Bool? = true,
            power: PowerReading? = PowerReading(onAC: false, batteryPercent: 80), thermal: ThermalLevel? = .nominal,
            deskMode: Bool = false, armed: Bool = true, failClosed: Bool = false
        ) {
            for seconds in stride(from: from, through: to, by: 2) {
                read(
                    at: seconds, lidClosed: lidClosed, power: power, thermal: thermal, deskMode: deskMode, armed: armed,
                    failClosed: failClosed)
            }
        }
    }

    var readings: Readings { Readings(start: start) }

    // MARK: The lid-closed session

    @Test("a lid-closed session starts at the first reading armed with the lid closed, and keeps that start")
    func sessionStarts() {
        var readings = readings
        readings.read(from: 0, to: 10, lidClosed: false)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(from: 12, to: 20)

        #expect(readings.clocks.sessionStart == start + 12)
    }

    @Test("an unknown lid counts as closed")
    func unknownLidIsClosed() {
        var readings = readings
        readings.read(at: 0, lidClosed: nil)

        #expect(readings.clocks.sessionStart == start)
    }

    @Test("there's no session while disarmed, and disarming or opening the lid ends it")
    func sessionEnds() {
        var readings = readings
        readings.read(at: 0, armed: false)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(at: 2)
        readings.read(at: 4, armed: false)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(at: 6)
        readings.read(at: 8, lidClosed: false)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(at: 10)
        #expect(readings.clocks.sessionStart == start + 10)
    }

    @Test("a session counts as desk mode only if it was in desk mode throughout")
    func sessionLeftDeskMode() {
        var readings = readings
        readings.read(from: 0, to: 10, power: onAC, deskMode: true)
        #expect(!readings.clocks.sessionLeftDeskMode)

        // An undock with the lid closed continues the same session.
        readings.read(from: 12, to: 20, deskMode: false)
        #expect(readings.clocks.sessionStart == start)
        #expect(readings.clocks.sessionLeftDeskMode)

        readings.read(at: 22, power: onAC, deskMode: true)
        #expect(readings.clocks.sessionLeftDeskMode)
    }

    @Test("a new session starts out in desk mode again")
    func newSessionResetsDeskMode() {
        var readings = readings
        readings.read(at: 0, deskMode: false)
        readings.read(at: 2, lidClosed: false)
        readings.read(at: 4, power: onAC, deskMode: true)

        #expect(readings.clocks.sessionStart == start + 4)
        #expect(!readings.clocks.sessionLeftDeskMode)
    }

    @Test("a fail-closed disarm with the lid still closed keeps the session and its clocks for the next arm")
    func failClosedKeepsSession() {
        var readings = readings
        readings.read(from: 0, to: 10, thermal: .fair)
        readings.read(from: 12, to: 20, thermal: .fair, armed: false, failClosed: true)

        #expect(readings.clocks.sessionStart == start)
        #expect(readings.clocks.capClockStart == start)
        #expect(readings.clocks.warmSince == start)

        readings.read(at: 22, thermal: .fair)
        #expect(readings.clocks.sessionStart == start)
        #expect(readings.clocks.capClockStart == start)
        #expect(readings.clocks.warmSince == start)
    }

    @Test("a fail-closed disarm doesn't start a session, and its readings still reset the clocks as usual")
    func failClosedResetsStillApply() {
        var readings = readings
        readings.read(at: 0, armed: false, failClosed: true)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(from: 2, to: 10, thermal: .fair)
        readings.read(at: 12, power: PowerReading(onAC: true, batteryPercent: 80), thermal: .fair, armed: false, failClosed: true)
        #expect(readings.clocks.sessionStart == start + 2)
        #expect(readings.clocks.capClockStart == nil)
        #expect(readings.clocks.warmSince == nil)

        readings.read(at: 14, lidClosed: false, armed: false, failClosed: true)
        #expect(readings.clocks.sessionStart == nil)
    }

    @Test("during a fail-closed disarm, a nominal reading still resets the warm clock")
    func failClosedNominalResetsWarm() {
        var readings = readings
        readings.read(from: 0, to: 10, thermal: .fair)
        readings.read(at: 12, thermal: .nominal, armed: false, failClosed: true)

        #expect(readings.clocks.warmSince == nil)
        #expect(readings.clocks.sessionStart == start)
    }

    @Test("a fail-closed disarm with the lid unknown keeps the session")
    func failClosedUnknownLidKeepsSession() {
        var readings = readings
        readings.read(at: 0)
        readings.read(at: 2, lidClosed: nil, armed: false, failClosed: true)

        #expect(readings.clocks.sessionStart == start)
        #expect(readings.clocks.capClockStart == start)
    }

    @Test("leaving desk mode during a fail-closed disarm counts against the kept session")
    func failClosedMarksLeftDeskMode() {
        var readings = readings
        let ac = PowerReading(onAC: true, batteryPercent: 80)
        readings.read(from: 0, to: 10, power: ac, deskMode: true)
        readings.read(at: 12, deskMode: false, armed: false, failClosed: true)
        readings.read(at: 14, power: ac, deskMode: true)

        #expect(readings.clocks.sessionStart == start)
        #expect(readings.clocks.sessionLeftDeskMode)
    }

    @Test("a fail-closed reading after the session has ended doesn't change the last session's desk-mode flag")
    func failClosedAfterSessionKeepsLastFlag() {
        var readings = readings
        let ac = PowerReading(onAC: true, batteryPercent: 80)
        readings.read(from: 0, to: 10, power: ac, deskMode: true)
        readings.read(at: 12, power: ac, deskMode: true, armed: false)
        #expect(readings.clocks.sessionStart == nil)

        readings.read(at: 14, deskMode: false, armed: false, failClosed: true)
        #expect(!readings.clocks.sessionLeftDeskMode)
    }

    @Test("a normal disarm with the lid closed still ends the session")
    func normalDisarmEndsSession() {
        var readings = readings
        readings.read(from: 0, to: 10)
        readings.read(at: 12, armed: false)
        readings.read(at: 14)

        #expect(readings.clocks.sessionStart == start + 14)
        #expect(readings.clocks.capClockStart == start + 14)
    }

    // MARK: The battery cap's clock

    @Test("on battery, the cap clock starts with the lid-closed session")
    func capClockStartsWithSession() {
        var readings = readings
        readings.read(at: 0, lidClosed: false)
        readings.read(from: 2, to: 7200)

        #expect(readings.clocks.capClockStart == start + 2)
    }

    @Test("there's no cap clock on AC, and it restarts at the switch from power to battery")
    func capClockRestartsOnBattery() {
        var readings = readings
        readings.read(from: 0, to: 100, power: onAC)
        #expect(readings.clocks.capClockStart == nil)

        // Each switch counts from the AC reading before it (#50).
        readings.read(from: 102, to: 200)
        #expect(readings.clocks.capClockStart == start + 100)

        readings.read(at: 202, power: onAC)
        #expect(readings.clocks.capClockStart == nil)
        readings.read(at: 204)
        #expect(readings.clocks.capClockStart == start + 202)
    }

    @Test("a switch to battery before the session starts counts from the session's start")
    func capClockLaterOfTheTwo() {
        var readings = readings
        readings.read(at: 0, power: onAC, armed: false)
        readings.read(from: 2, to: 50, armed: false)
        readings.read(at: 52)

        #expect(readings.clocks.capClockStart == start + 52)
    }

    @Test("an unplug that sleeps the Mac counts from the last reading on AC, not the wake's first battery reading")
    func capClockCountsFromLastACReading() {
        var readings = readings
        readings.read(from: 0, to: 100, power: onAC)

        // The Mac slept at the unplug; the first battery reading is a
        // DarkWake hours later, well past the reading gap.
        let wake: TimeInterval = 100 + 3 * 3600
        #expect(wake - 100 > SafetyClocks.readingGap)
        readings.read(at: wake)

        #expect(readings.clocks.switchedToBattery == start + 100)
        #expect(readings.clocks.capClockStart == start + 100)
    }

    @Test("a power source that can't be read between the AC and battery readings doesn't move the stamp")
    func unreadablePowerKeepsSwitchStamp() {
        var readings = readings
        readings.read(from: 0, to: 100, power: onAC)
        readings.read(at: 102, power: nil)
        readings.read(at: 3600, power: nil)
        readings.read(at: 7200)

        #expect(readings.clocks.switchedToBattery == start + 100)
        #expect(readings.clocks.capClockStart == start + 100)
    }

    @Test("opening the lid resets the cap clock")
    func lidOpenResetsCapClock() {
        var readings = readings
        readings.read(from: 0, to: 100)
        readings.read(at: 102, lidClosed: false)
        #expect(readings.clocks.capClockStart == nil)

        readings.read(at: 104)
        #expect(readings.clocks.capClockStart == start + 104)
    }

    @Test("a power source that can't be read neither restarts nor stops the cap clock")
    func unreadablePowerKeepsCapClock() {
        var readings = readings
        readings.read(from: 0, to: 10)
        readings.read(at: 12, power: nil)
        #expect(readings.clocks.capClockStart == start)

        readings.read(at: 14)
        #expect(readings.clocks.capClockStart == start)
    }

    @Test("the cap clock counts wall-clock time, sleep included: a reading gap doesn't restart it")
    func capClockIgnoresGaps() {
        var readings = readings
        readings.read(at: 0)
        readings.read(at: 3600)

        #expect(readings.clocks.capClockStart == start)
    }

    // MARK: The thermal debounce

    @Test("the serious clock starts at the first serious reading and runs through serious and critical")
    func seriousClock() {
        var readings = readings
        readings.read(from: 0, to: 10, thermal: .fair)
        #expect(readings.clocks.thermalSeriousSince == nil)

        readings.read(from: 12, to: 20, thermal: .serious)
        readings.read(from: 22, to: 30, thermal: .critical)

        #expect(readings.clocks.thermalSeriousSince == start + 12)
    }

    @Test("a reading below serious resets the serious clock, so spikes shorter than the debounce are ignored")
    func seriousSpikesAreIgnored() {
        var readings = readings
        readings.read(from: 0, to: 20, thermal: .serious)
        readings.read(at: 22, thermal: .fair)
        #expect(readings.clocks.thermalSeriousSince == nil)

        readings.read(from: 24, to: 40, thermal: .serious)
        #expect(readings.clocks.thermalSeriousSince == start + 24)
    }

    @Test("the serious clock runs lid open or closed, armed or not")
    func seriousClockEverywhere() {
        var readings = readings
        readings.read(at: 0, lidClosed: false, power: onAC, thermal: .serious, armed: false)

        #expect(readings.clocks.thermalSeriousSince == start)
    }

    @Test("a thermal state that can't be read neither resets nor restarts the serious clock")
    func unreadableThermalKeepsSeriousClock() {
        var readings = readings
        readings.read(at: 0, thermal: .serious)
        readings.read(at: 2, thermal: nil)
        readings.read(at: 4, thermal: .serious)

        #expect(readings.clocks.thermalSeriousSince == start)
    }

    @Test("a reading gap of more than 10 s restarts the serious clock")
    func gapRestartsSeriousClock() {
        var readings = readings
        readings.read(at: 0, thermal: .serious)
        readings.read(at: 10, thermal: .serious)
        #expect(readings.clocks.thermalSeriousSince == start)

        readings.read(at: 20.5, thermal: .serious)
        #expect(readings.clocks.thermalSeriousSince == start + 20.5)
    }

    // MARK: The warm clock

    @Test("the warm clock starts when the Mac reaches fair in a lid-closed session on battery")
    func warmClockStarts() {
        var readings = readings
        readings.read(from: 0, to: 10)
        #expect(readings.clocks.warmSince == nil)

        readings.read(from: 12, to: 20, thermal: .fair)
        readings.read(from: 22, to: 30, thermal: .serious)

        #expect(readings.clocks.warmSince == start + 12)
    }

    @Test("already warm, the warm clock starts with the session or the switch to battery, whichever is later")
    func warmClockLatestStart() {
        var readings = readings
        readings.read(from: 0, to: 10, lidClosed: false, thermal: .fair)
        #expect(readings.clocks.warmSince == nil)

        readings.read(from: 12, to: 20, power: onAC, thermal: .fair)
        #expect(readings.clocks.warmSince == nil)

        readings.read(from: 22, to: 30, thermal: .fair)
        #expect(readings.clocks.warmSince == start + 22)
    }

    @Test("a nominal reading, opening the lid or connecting power resets the warm clock", arguments: [
        "nominal", "lid open", "power",
    ])
    func warmClockResets(reset: String) {
        var readings = readings
        readings.read(from: 0, to: 10, thermal: .fair)
        switch reset {
        case "nominal": readings.read(at: 12, thermal: .nominal)
        case "lid open": readings.read(at: 12, lidClosed: false, thermal: .fair)
        default: readings.read(at: 12, power: onAC, thermal: .fair)
        }
        #expect(readings.clocks.warmSince == nil)

        readings.read(at: 14, thermal: .fair)
        #expect(readings.clocks.warmSince == start + 14)
    }

    @Test("a thermal state or power source that can't be read neither resets nor restarts the warm clock")
    func unreadableKeepsWarmClock() {
        var readings = readings
        readings.read(at: 0, thermal: .fair)
        readings.read(at: 2, thermal: nil)
        readings.read(at: 4, power: nil, thermal: .fair)
        readings.read(at: 6, thermal: .fair)

        #expect(readings.clocks.warmSince == start)
    }

    @Test("a reading gap of more than 10 s restarts the warm clock")
    func gapRestartsWarmClock() {
        var readings = readings
        readings.read(at: 0, thermal: .fair)
        readings.read(at: 60, thermal: .fair)

        #expect(readings.clocks.warmSince == start + 60)
        #expect(readings.clocks.capClockStart == start)
    }

    @Test("after a reading gap, the warm clock restarts only on a fair-or-worse reading; unreadable clears it")
    func gapWithoutWarmReadingClearsWarmClock() {
        var readings = readings
        readings.read(at: 0, thermal: .fair)
        readings.read(at: 2, thermal: nil)
        readings.read(at: 3600, thermal: nil)
        #expect(readings.clocks.warmSince == nil)

        readings.read(at: 3602, thermal: nil)
        #expect(readings.clocks.warmSince == nil)
    }
}
