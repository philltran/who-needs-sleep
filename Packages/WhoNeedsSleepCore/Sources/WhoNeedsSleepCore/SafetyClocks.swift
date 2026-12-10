import Foundation

/// One reading of what the safety clocks follow.
public struct SafetyReading: Sendable, Equatable {
    /// Nil when it can't be read, which counts as closed.
    public var lidClosed: Bool?
    /// Nil when it can't be read.
    public var power: PowerReading?
    /// Nil when it can't be read.
    public var thermal: ThermalLevel?
    public var deskMode: Bool
    /// Whether the app is armed as the reading is taken.
    public var armed: Bool
    /// Disarmed for a fail-closed reason (a warning), or disarmed at all
    /// while a safety latch couldn't be journaled, which doesn't end the
    /// lid-closed session.
    public var failClosed: Bool
    public var now: Date

    public init(
        lidClosed: Bool?, power: PowerReading?, thermal: ThermalLevel?, deskMode: Bool, armed: Bool,
        failClosed: Bool, now: Date
    ) {
        self.lidClosed = lidClosed
        self.power = power
        self.thermal = thermal
        self.deskMode = deskMode
        self.armed = armed
        self.failClosed = failClosed
        self.now = now
    }
}

/// The clocks the safety rules compare with the time, and the lid-closed
/// session, kept outside Policy so it stays stateless. Each reading is folded
/// in, in order.
///
/// The session's start, and what its battery cap and warm clock count from,
/// are journaled as the open session, so a relaunch in the same boot resumes
/// them (ADR-0013); the thermal debounce starts again.
public struct SafetyClocks: Sendable, Equatable {
    /// Readings further apart than this mean the Mac slept in between, so
    /// the thermal debounce and the warm clock start again: #9's wake gap.
    public static let readingGap = ArmingController.wakeGap

    /// When the current lid-closed session started; nil outside one.
    public private(set) var sessionStart: Date?
    /// Whether the current (or last) lid-closed session was out of desk mode
    /// at any reading, so it isn't a desk-mode session.
    public private(set) var sessionLeftDeskMode = false
    /// When the battery cap's clock started; nil outside a lid-closed
    /// session on battery.
    public private(set) var capClockStart: Date?
    /// Since when the thermal state has been serious or worse.
    public private(set) var thermalSeriousSince: Date?
    /// Since when the Mac has been warm in a lid-closed session on battery.
    public private(set) var warmSince: Date?
    /// The last switch from power to battery that a reading showed, stamped
    /// at the last reading that showed AC: the earliest the switch could have
    /// happened. An unplug with the lid closed can sleep the Mac before the
    /// next reading, so the first battery reading may come hours later (#50).
    public private(set) var switchedToBattery: Date?
    /// When a reading last showed AC, while the last readable power source
    /// is still AC; nil once a reading shows battery, or before any readable
    /// power source. Not journaled: a resumed session starts with none.
    private var lastACReadingAt: Date?
    private var lastReading: Date?
    /// The warm clock was resumed, and the first reading since decides
    /// whether it carries on.
    private var warmthResumed = false

    public init() {}

    /// Carries on an earlier run's lid-closed session. The battery cap
    /// counts from its start, or its last switch to battery, as before. The
    /// warm clock carries on if the first reading is warm (fair or worse),
    /// however long the relaunch took, so the hot bag can only fire sooner;
    /// a nominal or unreadable first reading clears it.
    public init(resuming session: ResumedSession) {
        switch session {
        case .known(let open):
            sessionStart = open.start
            sessionLeftDeskMode = open.leftDeskMode
            switchedToBattery = open.switchedToBattery
            warmSince = open.warmSince
            warmthResumed = open.warmSince != nil
        case .unknown(let earliestStart):
            sessionStart = earliestStart
        }
    }

    public mutating func fold(_ reading: SafetyReading) {
        if warmthResumed {
            warmthResumed = false
            if reading.thermal.map({ $0 < .fair }) ?? true { warmSince = nil }
        }
        if let last = lastReading, reading.now.timeIntervalSince(last) > Self.readingGap {
            if thermalSeriousSince != nil { thermalSeriousSince = reading.now }
            // Only warm evidence since the gap counts: an unreadable or
            // nominal reading at the wake clears the warm clock.
            if warmSince != nil {
                warmSince = if let thermal = reading.thermal, thermal >= .fair { reading.now } else { nil }
            }
        }
        lastReading = reading.now

        // An unknown lid counts as closed. A fail-closed disarm with the lid
        // closed keeps the session, and its clocks, for the next arm, so a
        // reading that can't be read doesn't restart the battery cap.
        let lidMayBeClosed = reading.lidClosed != false
        if reading.armed, lidMayBeClosed {
            if sessionStart == nil {
                sessionStart = reading.now
                sessionLeftDeskMode = false
            }
            if !reading.deskMode { sessionLeftDeskMode = true }
        } else if reading.failClosed, lidMayBeClosed {
            // Still the same session, so leaving desk mode counts.
            if sessionStart != nil, !reading.deskMode { sessionLeftDeskMode = true }
        } else {
            sessionStart = nil
        }

        let onBattery = reading.power.map { !$0.onAC }
        // A power source that can't be read moves neither the last AC reading
        // nor the stamp.
        if let power = reading.power {
            if power.onAC {
                lastACReadingAt = reading.now
            } else if let lastACReadingAt {
                switchedToBattery = lastACReadingAt
                self.lastACReadingAt = nil
            }
        }

        // Wall-clock time, sleep included. Unchanged while the power source
        // can't be read, which disarms anyway.
        if let sessionStart, onBattery != false {
            if onBattery == true { capClockStart = max(sessionStart, switchedToBattery ?? sessionStart) }
        } else {
            capClockStart = nil
        }

        // Unchanged while the thermal state can't be read, which disarms
        // anyway.
        if let thermal = reading.thermal {
            if thermal < .serious {
                thermalSeriousSince = nil
            } else if thermalSeriousSince == nil {
                thermalSeriousSince = reading.now
            }
        }

        // Reset by a nominal reading, the lid opening or power connecting.
        if sessionStart == nil || onBattery == false || reading.thermal == .nominal {
            warmSince = nil
        } else if let thermal = reading.thermal, thermal >= .fair, onBattery == true, warmSince == nil {
            warmSince = reading.now
        }
    }
}
