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
    /// Disarmed for a fail-closed reason (a warning), which doesn't end the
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
/// Kept in memory only: after a relaunch mid-session, the session and its
/// clocks start again from the relaunch (ADR-0013). #15's SessionLog is the
/// place to carry the session's start across.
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
    /// The last switch from power to battery that a reading showed.
    private var switchedToBattery: Date?
    /// The last readable power source.
    private var lastOnAC: Bool?
    private var lastReading: Date?

    public init() {}

    public mutating func fold(_ reading: SafetyReading) {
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
        if onBattery == true, lastOnAC == true { switchedToBattery = reading.now }
        if let power = reading.power { lastOnAC = power.onAC }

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
