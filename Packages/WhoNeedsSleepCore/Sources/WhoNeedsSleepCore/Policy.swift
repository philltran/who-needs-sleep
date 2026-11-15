import Foundation

/// Everything Policy decides from. Later slices add power, battery, thermal
/// and lid inputs.
public struct PolicySnapshot: Sendable, Equatable {
    public var agents: AgentActivity
    public var guardHealth: GuardHealth
    /// No default: arming without a healthy watchdog must never be an
    /// accident.
    public var watchdog: WatchdogHealth
    /// The manual override the user last chose, kept after it expires so
    /// the disarm reason says so.
    public var override: ManualOverride?
    /// Set from the user's "Disarm" until the app next arms.
    public var userDisarm: UserDisarm?
    /// No default: an override must never outlast its end because a caller
    /// forgot the time.
    public var now: Date

    public init(
        agents: AgentActivity, guardHealth: GuardHealth = .ok, watchdog: WatchdogHealth,
        override: ManualOverride? = nil, userDisarm: UserDisarm? = nil, now: Date
    ) {
        self.agents = agents
        self.guardHealth = guardHealth
        self.watchdog = watchdog
        self.override = override
        self.userDisarm = userDisarm
        self.now = now
    }
}

/// Where the user's "Disarm" stands. Without it, the next reading would arm
/// again for an agent that's still busy.
public enum UserDisarm: Sendable, Equatable {
    /// No reading since the disarm has shown every watched agent idle, so a
    /// busy agent doesn't arm.
    case suppressingAgents
    /// A reading has shown no busy agent since, so the next busy stretch
    /// arms; until then "you disarmed" stays the reason.
    case agentsAllowed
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
    /// Fail closed: agent activity couldn't be read.
    case agentsUnreadable
    /// The app's own keep-awake request couldn't be created, so it didn't arm.
    case keepAwakeRequestFailed
    /// Setting the lid-sleep flag failed.
    case lidGuardFailed
    /// The lid guard couldn't open its connection to power management, so the
    /// app can't arm at all.
    case lidGuardUnavailable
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

    public var description: String {
        switch self {
        case .noBusyAgent: "no watched agent is busy"
        case .overrideExpired(let end): "manual override ended at \(end.clockTime)"
        case .userDisarmed: "you disarmed"
        case .agentsUnreadable: "can't read which agents are running"
        case .keepAwakeRequestFailed: "couldn't create the app's keep-awake request"
        case .lidGuardFailed: "couldn't set the lid-sleep flag"
        case .lidGuardUnavailable: "can't reach macOS power management, so the app can't arm"
        case .journalUnwritable: "couldn't write the arming journal"
        case .guardCannotConfirm(let reason): "can't keep the lid guard armed: \(reason)"
        case .watchdogUnhealthy(let problem): "\(problem)"
        case .quit: "the app quit"
        case .recoveredAfterCrash: "cleared what an earlier run left armed"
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
        // A busy agent outranks the override, so hotspot failover still runs
        // for it; the override takes over with no gap when the agent finishes.
        if case .read(let busy) = snapshot.agents, let first = busy.first, snapshot.userDisarm != .suppressingAgents {
            return .armed(.agent(name: first.name, pid: first.pid))
        }
        if let override = snapshot.override, override.isActive(at: snapshot.now) {
            return .armed(.manualOverride(until: override.end))
        }
        guard case .read = snapshot.agents else { return .disarmed(.agentsUnreadable) }
        // A manual disarm ends the override, so one that's here was chosen
        // after it and is the newer reason.
        if let end = snapshot.override?.end { return .disarmed(.overrideExpired(at: end)) }
        if snapshot.userDisarm != nil { return .disarmed(.userDisarmed) }
        return .disarmed(.noBusyAgent)
    }
}
