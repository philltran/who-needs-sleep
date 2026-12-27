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

    /// Healthy when registered and enabled, unchanged since it was turned
    /// on, with a reply within `replyWindow` from a watchdog that can disarm.
    /// Anything else names the first problem, registration first since that's
    /// what the user fixes.
    ///
    /// `recorded` is the identity registered when the user turned the
    /// watchdog on, and `bundled` the bundled watchdog's identity now.
    public init(
        registration: WatchdogRegistration, recorded: WatchdogIdentity?, bundled: WatchdogIdentity?,
        lastReply: WatchdogReply?, at now: Uptime
    ) {
        switch registration {
        case .notRegistered, .notFound:
            self = .unhealthy(.notRegistered)
        case .requiresApproval:
            self = .unhealthy(.needsApproval)
        case .enabled:
            // Unhealthy even while replies arrive: the old watchdog can answer
            // until it exits, and then launchd can't start the changed one.
            if let recorded, let bundled, recorded != bundled {
                self = .unhealthy(.changedSinceTurnedOn)
                return
            }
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
    /// The bundled watchdog isn't the one macOS registered, as after an
    /// ad-hoc rebuild, so launchd can't start it.
    case changedSinceTurnedOn
    /// Reads of the watchdog's registration have stopped finishing, and the
    /// last one is too old to go by (`WatchdogMonitor.readingLimit`), or none
    /// has finished since the watchdog was turned on (#86). It may be fine;
    /// macOS isn't saying.
    case cannotReadRegistration

    public var description: String {
        switch self {
        case .notRegistered: "the watchdog isn't registered"
        case .needsApproval: "the watchdog needs approval in System Settings > General > Login Items"
        case .notResponding: "the watchdog isn't responding"
        case .cannotReachPowerManagement: "the watchdog can't reach macOS power management"
        case .changedSinceTurnedOn: "the watchdog changed since it was turned on"
        case .cannotReadRegistration: "can't read the watchdog's registration"
        }
    }
}

/// The menu's fix for an unhealthy watchdog. Every one is the user's click;
/// nothing registers the watchdog on its own.
public enum WatchdogFix: Sendable, Equatable {
    /// "Turn On Watchdog": registers it, turning it on once more if the new
    /// watchdog doesn't reply.
    case turnOn
    /// "Open Login Items Settings", to approve it.
    case openLoginItemsSettings
    /// "Turn On Watchdog Again": unregisters and registers it, so macOS pins
    /// the bundled watchdog, likewise once more without a reply. Also offered
    /// when it isn't responding, which covers a watchdog turned on before
    /// identities were recorded.
    case turnOnAgain
}

extension Decision {
    /// The fix offered while disarmed for an unhealthy watchdog; nil
    /// otherwise. A click carries out its fix only while this still offers
    /// it, so a stale menu can't unregister the watchdog of an armed app.
    public var watchdogFix: WatchdogFix? {
        guard case .disarmed(.watchdogUnhealthy(let problem)) = self else { return nil }
        switch problem {
        case .notRegistered: return .turnOn
        case .needsApproval: return .openLoginItemsSettings
        case .changedSinceTurnedOn, .notResponding: return .turnOnAgain
        // Registering again wouldn't get macOS to answer.
        case .cannotReachPowerManagement, .cannotReadRegistration: return nil
        }
    }
}
