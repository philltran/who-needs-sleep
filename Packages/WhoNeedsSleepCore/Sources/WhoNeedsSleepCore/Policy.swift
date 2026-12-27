import Foundation

/// Everything Policy decides from.
public struct PolicySnapshot: Sendable, Equatable {
    public var agents: AgentActivity
    public var guardHealth: GuardHealth
    /// No default: arming without a healthy watchdog must never be an
    /// accident.
    public var watchdog: WatchdogHealth
    /// The manual override the user last chose, kept after it expires so
    /// the disarm reason says so.
    public var override: ManualOverride?
    /// Set from the user's "Disarm" until the app next arms with nothing
    /// held off.
    public var userDisarm: UserDisarm?
    /// Nil when the lid state can't be read, which counts as closed. The
    /// safety readings and settings have no defaults: arming past a rule must
    /// never be an accident.
    public var lidClosed: Bool?
    /// Nil when it can't be read (fail closed).
    public var power: PowerReading?
    /// Nil when it can't be read (fail closed).
    public var thermal: ThermalLevel?
    /// Nil when they can't be read (fail closed).
    public var settings: SafetySettings?
    /// When the battery cap's clock started, from SafetyClocks; nil outside a
    /// lid-closed session on battery.
    public var capClockStart: Date?
    /// Since when the thermal state has been serious or worse, from
    /// SafetyClocks.
    public var thermalSeriousSince: Date?
    /// Since when the Mac has been warm in a lid-closed session on battery,
    /// from SafetyClocks.
    public var warmSince: Date?
    /// What the safety latch holds (ADR-0013); nil when it doesn't hold.
    public var latch: HeldLatch?
    /// A label only: the decision is the same either way.
    public var deskMode: Bool
    /// No default: an override must never outlast its end because a caller
    /// forgot the time.
    public var now: Date

    public init(
        agents: AgentActivity, guardHealth: GuardHealth = .ok, watchdog: WatchdogHealth,
        override: ManualOverride? = nil, userDisarm: UserDisarm? = nil, lidClosed: Bool?, power: PowerReading?,
        thermal: ThermalLevel?, settings: SafetySettings?, capClockStart: Date? = nil,
        thermalSeriousSince: Date? = nil, warmSince: Date? = nil, latch: HeldLatch? = nil,
        deskMode: Bool = false, now: Date
    ) {
        self.agents = agents
        self.guardHealth = guardHealth
        self.watchdog = watchdog
        self.override = override
        self.userDisarm = userDisarm
        self.lidClosed = lidClosed
        self.power = power
        self.thermal = thermal
        self.settings = settings
        self.capClockStart = capClockStart
        self.thermalSeriousSince = thermalSeriousSince
        self.warmSince = warmSince
        self.latch = latch
        self.deskMode = deskMode
        self.now = now
    }
}

/// Where the user's "Disarm" stands. Without it, the next reading would arm
/// again for an agent that's still busy.
public struct UserDisarm: Sendable, Equatable {
    /// The watched processes busy at the disarm that are still held off
    /// (#80): none of them arms, and nor does an agent one of them covers
    /// (#90), but any other busy one does. Empty once each has been released,
    /// when "you disarmed" stays the reason until something arms.
    public var heldOff: [BusyAgent]
    /// The app has armed since the disarm, for another agent or an override,
    /// so the session log records its next end as "no watched agent is busy"
    /// (#80).
    public var armedSince: Bool

    public init(holdingOff heldOff: [BusyAgent], armedSince: Bool = false) {
        self.heldOff = heldOff
        self.armedSince = armedSince
    }

    /// Whether the disarm holds off `agent`'s own process.
    public func holdsOff(_ agent: BusyAgent) -> Bool {
        heldOff.contains { $0.isSameProcess(as: agent) }
    }

    /// Whether `agent` can't arm: it's held off itself, or was running under
    /// a held-off T3 Code at the reading that found it busy (#90). The cover
    /// isn't kept anywhere, so it lasts between readings and ends with the
    /// hold it comes from.
    public func keepsFromArming(_ agent: BusyAgent) -> Bool {
        holdsOff(agent) || agent.runBy.contains(where: holdsOff)
    }
}

/// What AgentDetector could see.
public enum AgentActivity: Sendable, Equatable {
    /// The busy watched agents, in watched-list order. Empty when none is busy.
    case read([BusyAgent])
    /// The process list or keep-awake requests couldn't be read.
    case unreadable
}

/// Whether the app should be armed, and why.
public enum Decision: Sendable, Equatable, CustomStringConvertible {
    case armed(ArmingReason)
    case disarmed(DisarmReason)

    public var description: String {
        switch self {
        case .armed(let reason): "\(reason)"
        case .disarmed(let reason): "disarmed: \(reason)"
        }
    }
}

/// Why the app is armed.
public enum ArmingReason: Sendable, Equatable, Codable, CustomStringConvertible {
    /// A watched agent is busy.
    case agent(name: String, pid: Int32)
    /// The user chose to keep the Mac armed until `until`, or until they turn
    /// it off when nil.
    case manualOverride(until: Date?)

    public var description: String {
        switch self {
        case .agent(let name, let pid): "agent-armed: \(name) (\(pid))"
        case .manualOverride(let end?): "manual override until \(end.clockTime)"
        case .manualOverride(nil): "manual override until you turn it off"
        }
    }
}

/// Why the app is disarmed.
public enum DisarmReason: Sendable, Equatable, CustomStringConvertible {
    case noBusyAgent
    /// The manual override reached the end the user chose.
    case overrideExpired(at: Date)
    /// The user chose "Disarm".
    case userDisarmed
    /// The user chose "Disarm", which still holds off busy watched agents
    /// (#80): `agents` has each held process's agent name, in held order,
    /// and the reason names each agent once. `armedSince` says the app has
    /// armed since the disarm, so the session log records the end as no busy
    /// agent; the reason reads the same either way.
    case userDisarmedHoldingOff(agents: [String], armedSince: Bool = false)
    /// Fail closed: agent activity couldn't be read.
    case agentsUnreadable
    /// The app's own keep-awake request couldn't be created, so it didn't arm.
    case keepAwakeRequestFailed
    /// Setting the lid-sleep flag failed.
    case lidGuardFailed
    /// The journal couldn't be written, so the app didn't arm (fail closed).
    case journalUnwritable
    /// Fail closed: the guard can't confirm it keeps the flag set.
    case guardCannotConfirm(CannotConfirmReason)
    /// No arming without a watchdog that could recover a crash (ADR-0003).
    case watchdogUnhealthy(WatchdogProblem)
    /// The app quit.
    case quit
    /// Launch found the journal of an earlier run that ended while armed.
    case recoveredAfterCrash
    /// A safety rule that fired with the lid open, so it doesn't latch.
    case safetyRule(SafetyRule)
    /// Fail closed: the power source or the battery's charge couldn't be
    /// read.
    case powerUnreadable
    /// Fail closed: the thermal state couldn't be read.
    case thermalUnreadable
    /// Fail closed: the safety settings can't be read or make no sense.
    case safetySettingsUnreadable
    /// Fail closed: the journaled safety latch couldn't be read, so it
    /// counts as set until a reading shows the lid open.
    case safetyLatchUnreadable
    /// The safety latch holds this rule, which fired with the lid closed,
    /// until a reading shows the lid open (ADR-0013).
    case latched(SafetyRule)

    public var description: String {
        switch self {
        case .noBusyAgent: "no watched agent is busy"
        case .overrideExpired(let end): "manual override ended at \(end.clockTime)"
        case .userDisarmed: "you disarmed"
        case .userDisarmedHoldingOff(let agents, _):
            "you disarmed; holding off \(agents.uniqued.spokenList) until \(agents.count == 1 ? "it's" : "they're")"
                + " idle or the lid opens"
        case .agentsUnreadable: "can't read which agents are running"
        case .keepAwakeRequestFailed: "couldn't create the app's keep-awake request"
        case .lidGuardFailed: "couldn't set the lid-sleep flag"
        case .journalUnwritable: "couldn't write the arming journal"
        case .guardCannotConfirm(let reason): "can't keep the lid guard armed: \(reason)"
        case .watchdogUnhealthy(let problem): "\(problem)"
        case .quit: "the app quit"
        case .recoveredAfterCrash: "cleared what an earlier run left armed"
        case .safetyRule(let rule): "\(rule)"
        case .powerUnreadable: "can't read the battery or power source"
        case .thermalUnreadable: "can't read the thermal state"
        case .safetySettingsUnreadable: "can't read the safety settings"
        case .safetyLatchUnreadable: "can't read the safety latch, until the lid opens"
        case .latched(let rule): "\(rule), until the lid opens"
        }
    }
}

/// The pure arming decision.
public enum Policy {
    public static func decide(_ snapshot: PolicySnapshot) -> Decision {
        // Before the agents, so the reason (and the warning) stays while no
        // agent is busy.
        if case .cannotConfirm(let reason) = snapshot.guardHealth {
            return .disarmed(.guardCannotConfirm(reason))
        }
        // Also before the agents, so the user sees it before it matters.
        if case .unhealthy(let problem) = snapshot.watchdog {
            return .disarmed(.watchdogUnhealthy(problem))
        }
        // The safety rules, also before the agents and the override, so they
        // disarm under every arming reason. An unknown lid counts as closed.
        let lidMayBeClosed = snapshot.lidClosed != false
        guard snapshot.settings != nil else { return .disarmed(.safetySettingsUnreadable) }
        // Only a reading with the lid open ends the latch.
        if let latch = snapshot.latch, lidMayBeClosed { return .disarmed(latch.reason) }
        // Fail closed never latches.
        if snapshot.power == nil { return .disarmed(.powerUnreadable) }
        if snapshot.thermal == nil { return .disarmed(.thermalUnreadable) }
        if let rule = firingRule(snapshot) { return .disarmed(lidMayBeClosed ? .latched(rule) : .safetyRule(rule)) }
        // A busy agent outranks the override, so hotspot failover still runs
        // for it; the override takes over with no gap when the agent finishes.
        // One the user's disarm holds off, or covers, doesn't arm.
        if case .read(let busy) = snapshot.agents,
            let first = busy.first(where: { snapshot.userDisarm?.keepsFromArming($0) != true })
        {
            return .armed(.agent(name: first.name, pid: first.pid))
        }
        if let override = snapshot.override, override.isActive(at: snapshot.now) {
            return .armed(.manualOverride(until: override.end))
        }
        guard case .read(let busy) = snapshot.agents else { return .disarmed(.agentsUnreadable) }
        // A manual disarm ends the override, so one that's here was chosen
        // after it and is the newer reason.
        if let end = snapshot.override?.end { return .disarmed(.overrideExpired(at: end)) }
        if let userDisarm = snapshot.userDisarm {
            // The held processes still busy. One that's only covered isn't
            // named: the T3 Code that covers it is.
            let held = busy.filter(userDisarm.holdsOff).map(\.name)
            return .disarmed(
                held.isEmpty ? .userDisarmed : .userDisarmedHoldingOff(agents: held, armedSince: userDisarm.armedSince))
        }
        return .disarmed(.noBusyAgent)
    }

    /// The rule that sets the safety latch, decided apart from the reason
    /// shown: with the lid closed or unknown, the first latching rule that
    /// fires from the readings that can be read, even behind a higher-ranked
    /// failure. Nil with the lid open, or when none fires.
    public static func latchingRule(_ snapshot: PolicySnapshot) -> SafetyRule? {
        guard snapshot.lidClosed != false else { return nil }
        return firingRule(snapshot)
    }

    /// The first latching rule that fires, in rank order, each evaluated
    /// only from what it needs: critical from the thermal state alone,
    /// serious with the settings too, the floor from the power reading and
    /// the settings, and the hot bag and the battery cap from those and their
    /// clocks. The hot bag needs no current thermal reading, as its warm
    /// clock is kept while the thermal state can't be read. Nil when none
    /// fires.
    private static func firingRule(_ snapshot: PolicySnapshot) -> SafetyRule? {
        let thermal = snapshot.thermal
        if thermal == .critical { return .thermal(.critical) }
        guard let settings = snapshot.settings else { return nil }
        if settings.thermalRuleEnabled, let thermal, thermal >= .serious, let since = snapshot.thermalSeriousSince,
            snapshot.now.timeIntervalSince(since) >= settings.thermalDebounce
        {
            return .thermal(.serious)
        }
        guard let power = snapshot.power, !power.onAC else { return nil }
        if power.batteryPercent <= settings.batteryFloor {
            return .batteryFloor(percent: power.batteryPercent, floor: settings.batteryFloor)
        }
        // The hot bag and the battery cap apply only in a lid-closed session
        // on battery.
        guard snapshot.lidClosed != false else { return nil }
        // A nominal reading contradicts the warm clock, which it resets.
        if settings.hotBagEnabled, thermal != .nominal, let since = snapshot.warmSince,
            snapshot.now.timeIntervalSince(since) >= settings.hotBagDuration
        {
            return .hotBag(.seconds(settings.hotBagDuration))
        }
        if let start = snapshot.capClockStart, snapshot.now.timeIntervalSince(start) >= settings.batteryCap {
            return .batteryCap(.seconds(settings.batteryCap))
        }
        return nil
    }
}

extension [String] {
    /// Each once, in order.
    var uniqued: [String] {
        var seen: Set<String> = []
        return filter { seen.insert($0).inserted }
    }

    /// "A", "A and B" or "A, B and C".
    var spokenList: String {
        guard let last, count > 1 else { return first ?? "" }
        return dropLast().joined(separator: ", ") + " and " + last
    }
}

extension Duration {
    /// "2 h", "90 min" or "1 h 30 min", for the safety rules' reasons.
    public var spoken: String {
        let minutes = Int(components.seconds) / 60
        let seconds = Int(components.seconds) % 60
        if minutes == 0 || seconds != 0 { return "\(Int(components.seconds)) s" }
        switch (minutes / 60, minutes % 60) {
        case (0, let m): return "\(m) min"
        case (let h, 0): return "\(h) h"
        case (let h, let m): return "\(h) h \(m) min"
        }
    }
}
