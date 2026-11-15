/// Everything Policy decides from. Later slices add power, battery, thermal,
/// lid and override inputs.
public struct PolicySnapshot: Sendable, Equatable {
    public var agents: AgentActivity
    public var guardHealth: GuardHealth
    /// No default: arming without a healthy watchdog must never be an
    /// accident.
    public var watchdog: WatchdogHealth

    public init(agents: AgentActivity, guardHealth: GuardHealth = .ok, watchdog: WatchdogHealth) {
        self.agents = agents
        self.guardHealth = guardHealth
        self.watchdog = watchdog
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

    public var description: String {
        switch self {
        case .agent(let name, let pid): "agent-armed: \(name) (\(pid))"
        }
    }
}

/// Why the app is disarmed.
public enum DisarmReason: Sendable, Equatable, CustomStringConvertible {
    case noBusyAgent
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
        switch snapshot.agents {
        case .unreadable:
            return .disarmed(.agentsUnreadable)
        case .read(let busy):
            guard let first = busy.first else { return .disarmed(.noBusyAgent) }
            return .armed(.agent(name: first.name, pid: first.pid))
        }
    }
}
