/// Whether the watchdog's LaunchAgent is registered with macOS, as
/// `SMAppService` reports it.
public enum WatchdogRegistration: Sendable, Equatable {
    case notRegistered
    case enabled
    /// Registered, but turned off or not yet allowed in Login Items.
    case requiresApproval
    /// macOS can't find the LaunchAgent in the app bundle.
    case notFound
}

/// The watchdog's reply to a heartbeat.
public struct WatchdogReply: Sendable, Equatable {
    /// When the reply arrived.
    public var at: Uptime
    /// Whether the watchdog has its own connection to power management open,
    /// so it could disarm.
    public var canDisarm: Bool

    public init(at: Uptime, canDisarm: Bool) {
        self.at = at
        self.canDisarm = canDisarm
    }
}

/// Whether the watchdog could recover a crashed app. Policy refuses to arm,
/// and disarms, without a healthy one (ADR-0003).
public enum WatchdogHealth: Sendable, Equatable {
    case healthy
    case unhealthy(WatchdogProblem)

    /// No reply for this long means the watchdog isn't responding. It rides
    /// out launchd restarting a watchdog that crashed.
    public static let replyWindow: Uptime = 25

    /// Healthy when registered and enabled, with a reply within
    /// `replyWindow` from a watchdog that can disarm. Anything else names the
    /// first problem, registration first since that's what the user fixes.
    public init(registration: WatchdogRegistration, lastReply: WatchdogReply?, at now: Uptime) {
        switch registration {
        case .notRegistered, .notFound:
            self = .unhealthy(.notRegistered)
        case .requiresApproval:
            self = .unhealthy(.needsApproval)
        case .enabled:
            guard let reply = lastReply, now - reply.at < Self.replyWindow else {
                self = .unhealthy(.notResponding)
                return
            }
            self = reply.canDisarm ? .healthy : .unhealthy(.cannotReachPowerManagement)
        }
    }
}

/// Why the watchdog isn't healthy.
public enum WatchdogProblem: Sendable, Equatable, CustomStringConvertible {
    case notRegistered
    case needsApproval
    case notResponding
    case cannotReachPowerManagement

    public var description: String {
        switch self {
        case .notRegistered: "the watchdog isn't registered"
        case .needsApproval: "the watchdog needs approval in System Settings > General > Login Items"
        case .notResponding: "the watchdog isn't responding"
        case .cannotReachPowerManagement: "the watchdog can't reach macOS power management"
        }
    }
}
