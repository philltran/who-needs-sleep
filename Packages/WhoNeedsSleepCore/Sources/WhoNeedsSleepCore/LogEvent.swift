import Foundation

/// Everything the event log records, the app's events and the watchdog's
/// (ADR-0015). To record a new kind of event, add a case here and its words
/// in `text`.
///
/// No case may carry a command line, a file path, a network name, a session
/// name or an agent name the user typed: people paste this log into public
/// bug reports.
public enum LogEvent: Sendable, Equatable {
    // MARK: The app

    case launched(version: String, build: String, pid: Int32)
    case quit
    case armed(ArmingReason)
    /// The app stayed armed, but now for this reason.
    case stillArmed(ArmingReason)
    case disarmed(DisarmReason)
    case safetyRuleFired(SafetyRule)
    case warningStarted(MenuBarIndicator.Warning)
    case warningEnded(MenuBarIndicator.Warning)
    case watchdogHealth(WatchdogHealth)
    /// A heartbeat round came this long after the one before it.
    case heartbeatLate(after: Uptime)
    /// A reading of the watchdog's registration is still going, this long
    /// after it started.
    case registrationReadSlow(after: Uptime)
    /// A slow reading finished, this long after it started.
    case registrationReadFinished(after: Uptime)
    /// A reading of the running processes is still going, this long after it
    /// started.
    case agentReadSlow(after: Uptime)
    /// A slow reading of them finished, this long after it started.
    case agentReadFinished(after: Uptime)
    /// None has completed for `AgentPolling.readingLimit`.
    case agentReadLimitPassed
    /// Nil when it can't be read.
    case lidAtLaunch(closed: Bool?)
    case lidClosed
    case lidOpened
    case goingToSleep
    case woke

    // MARK: The watchdog

    case watchdogStarted(version: String, build: String, pid: Int32)
    /// The app went silent, and what came of killing it.
    case appKill(pid: Int32, WatchdogRunner.KillOutcome)
    case relaunch(retry: Bool)
    /// The error's domain and code only: its description can hold paths.
    case relaunchFailed(domain: String, code: Int)

    /// The watchdog cleared the lid-sleep flag, or couldn't. Made by
    /// `watchdogDisarm(_:cleared:)`.
    case watchdogDisarmed(Watchdog.DisarmCause)
    case watchdogClearFailed(Watchdog.DisarmCause)

    // MARK: The log itself

    /// This many events were dropped while the log couldn't be written.
    case eventsLost(Int)

    /// The watchdog's disarm. Nil for a retry that failed again: it's retried
    /// every second, and only the first failure and the end are worth an entry.
    public static func watchdogDisarm(_ cause: Watchdog.DisarmCause, cleared: Bool) -> LogEvent? {
        if cleared { return .watchdogDisarmed(cause) }
        return cause == .disarmRetry ? nil : .watchdogClearFailed(cause)
    }

    /// What happened, in the glossary's words.
    public var text: String {
        switch self {
        case .launched(let version, let build, let pid): "launched: version \(version) (\(build)), pid \(pid)"
        case .quit: "quit"
        case .armed(let reason): "armed: \(reason.logText)"
        case .stillArmed(let reason): "still armed: \(reason.logText)"
        case .disarmed(let reason): "disarmed: \(reason.logText)"
        case .safetyRuleFired(let rule): "safety rule fired: \(rule)"
        case .warningStarted(let warning): "warning: \(warning.logText)"
        case .warningEnded(let warning): "warning ended: \(warning.logText)"
        case .watchdogHealth(.healthy): "watchdog: healthy"
        case .watchdogHealth(.unhealthy(let problem)): "watchdog: \(problem)"
        case .heartbeatLate(let gap): "heartbeat round late: \(Int(gap.rounded())) s after the one before"
        case .registrationReadSlow(let sofar):
            "still reading the watchdog's registration after \(Int(sofar.rounded())) s"
        case .registrationReadFinished(let took): "reading the watchdog's registration took \(Int(took.rounded())) s"
        case .agentReadSlow(let sofar): "still reading the running processes after \(Int(sofar.rounded())) s"
        case .agentReadFinished(let took): "reading the running processes took \(Int(took.rounded())) s"
        case .agentReadLimitPassed:
            "no reading of the running processes has finished for \(Duration.seconds(AgentPolling.readingLimit).spoken); "
                + "can't read which agents are running"
        case .lidAtLaunch(closed: true?): "lid closed at launch"
        case .lidAtLaunch(closed: false?): "lid open at launch"
        case .lidAtLaunch(closed: nil): "lid state at launch can't be read"
        case .lidClosed: "lid closed"
        case .lidOpened: "lid opened"
        case .goingToSleep: "the Mac is going to sleep"
        case .woke: "the Mac woke"
        case .watchdogStarted(let version, let build, let pid):
            "watchdog started: version \(version) (\(build)), pid \(pid)"
        case .appKill(let pid, let outcome): "no heartbeat from the app (pid \(pid)): \(outcome.logText)"
        case .relaunch(retry: false): "relaunching the app"
        case .relaunch(retry: true):
            "relaunching the app once more: no heartbeat \(Int(Watchdog.relaunchRetry)) s after the first relaunch"
        case .relaunchFailed(let domain, let code): "couldn't relaunch the app: \(domain) \(code)"
        case .watchdogDisarmed(let cause): WatchdogRunner.disarmedLine(cause)
        case .watchdogClearFailed(let cause): WatchdogRunner.clearFailedLine(cause)
        case .eventsLost(let count): "\(count) \(count == 1 ? "event" : "events") couldn't be recorded"
        }
    }
}

extension ArmingReason {
    /// The reason in the event log: built-in agents only by name, no pid, and
    /// times in UTC.
    fileprivate var logText: String {
        switch self {
        case .agent(let name, _):
            WatchedAgent.defaults.contains { $0.name == name } ? "\(name) is busy" : "an agent added by hand is busy"
        case .manualOverride(let end?): "manual override until \(EventLogFormat.time(end))"
        case .manualOverride(nil): "\(self)"
        }
    }
}

extension DisarmReason {
    /// The reason in the event log: no agent names, and times in UTC. No
    /// `default`, so a new reason has to be checked for anything private.
    fileprivate var logText: String {
        switch self {
        case .overrideExpired(let end): "manual override ended at \(EventLogFormat.time(end))"
        case .userDisarmedHoldingOff(let agents, _):
            "you disarmed, holding off \(agents.count) busy \(agents.count == 1 ? "agent" : "agents")"
        case .noBusyAgent, .userDisarmed, .agentsUnreadable, .keepAwakeRequestFailed, .lidGuardFailed,
            .journalUnwritable, .guardCannotConfirm, .watchdogUnhealthy, .quit, .recoveredAfterCrash, .safetyRule,
            .powerUnreadable, .thermalUnreadable, .safetySettingsUnreadable, .safetyLatchUnreadable, .latched:
            description
        }
    }
}

extension MenuBarIndicator.Warning {
    /// The warning in the event log, with times in UTC.
    fileprivate var logText: String {
        switch self {
        case .disarmReason(let reason): reason.logText
        case .guardFailure(let failure):
            "guard failure: the Mac went to sleep at \(EventLogFormat.time(failure.sleptAt)) while armed, "
                + (failure.lidState == .closed ? "lid closed" : "lid state unknown")
        case .flagMayBeSet, .displayStayedOn, .watchedAgentsUnreadable: text(in: .current)
        }
    }
}

extension WatchdogRunner.KillOutcome {
    fileprivate var logText: String {
        switch self {
        case .killed: "killed it"
        case .notTheApp, .alreadyGone: "it had already exited"
        case .failed(let error): "couldn't kill it, errno \(error)"
        }
    }
}

/// The version and build number of the bundle the process runs from, for its
/// first entry. The watchdog's main bundle is the app's too.
public struct BundleVersion: Sendable, Equatable {
    public var version: String
    public var build: String

    public static var main: BundleVersion {
        let info = Bundle.main.infoDictionary
        return BundleVersion(
            version: info?["CFBundleShortVersionString"] as? String ?? "unknown",
            build: info?["CFBundleVersion"] as? String ?? "unknown")
    }
}
