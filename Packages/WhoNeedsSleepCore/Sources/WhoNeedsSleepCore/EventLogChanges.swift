/// Which of the app's changes are events for the event log (ADR-0015). It's
/// handed what the app publishes, which is mostly the same again, and gives
/// back only what a reader would need to follow what happened:
/// - arming and disarming;
/// - while the app stays armed, a manual override and an agent taking over
///   from each other, and a new end for the override, but not one busy agent
///   taking over from another. While it stays disarmed, no new reason;
/// - a safety rule firing, a warning starting or ending and a change in the
///   watchdog's health, whatever the arming state.
///
/// While the app is starting up its state isn't decided, so nothing counts
/// but a flag that quitting couldn't clear.
public struct EventLogChanges: Sendable {
    private var state: Decision?
    private var warnings: [MenuBarIndicator.Warning] = []
    private var watchdog: WatchdogHealth?
    /// The safety rule in effect.
    private var rule: SafetyRule?
    /// The last known lid state; nil when unknown.
    private var lidClosed: Bool?

    /// A safety latch already held at launch fired in an earlier run.
    public init(lidClosedAtLaunch: Bool?, latchAtLaunch: HeldLatch?) {
        lidClosed = lidClosedAtLaunch
        rule = latchAtLaunch?.rule
    }

    /// A clamshell-state message. Nil when the lid was already so: the kernel
    /// sends it again at each DarkWake.
    public mutating func lid(closed: Bool) -> LogEvent? {
        guard closed != lidClosed else { return nil }
        lidClosed = closed
        return closed ? .lidClosed : .lidOpened
    }

    /// What the app has just published, and the events in it.
    public mutating func observe(
        state: Decision, indicator: MenuBarIndicator, latch: HeldLatch?, watchdog: WatchdogHealth
    ) -> [LogEvent] {
        let quitting = state == .disarmed(.quit)
        guard !indicator.starting else { return quitting ? warningEvents(indicator.warnings, quitting: true) : [] }
        var events: [LogEvent] = []

        if watchdog != self.watchdog { events.append(.watchdogHealth(watchdog)) }
        self.watchdog = watchdog

        // The latch first: it holds a rule that fired behind a failure.
        let rule = latch?.rule ?? state.safetyRule
        if let rule, self.rule?.isSameRule(as: rule) != true { events.append(.safetyRuleFired(rule)) }
        self.rule = rule

        switch (state, self.state) {
        case (.armed(let reason), .armed(let previous)?):
            if !reason.isQuietChange(from: previous) { events.append(.stillArmed(reason)) }
        case (.armed(let reason), _):
            events.append(.armed(reason))
        case (.disarmed(let reason), let previous):
            // At launch there was no state before, and the decision counts.
            if previous?.isArmed ?? !quitting { events.append(.disarmed(reason)) }
        }
        self.state = state

        return events + warningEvents(indicator.warnings, quitting: quitting)
    }

    private mutating func warningEvents(_ current: [MenuBarIndicator.Warning], quitting: Bool) -> [LogEvent] {
        let started = current.filter { !warnings.contains($0) }
        // Quitting takes the warnings away without having fixed anything, and
        // a guard failure taking another's place doesn't end it either.
        let ended = warnings.filter { warning in
            !quitting && !current.contains(warning)
                && !(warning.isGuardFailure && current.contains(where: \.isGuardFailure))
        }
        warnings = current
        return ended.map(LogEvent.warningEnded) + started.map(LogEvent.warningStarted)
    }
}

/// Which heartbeat rounds ran late enough to record, from when each one's
/// heartbeat was due to go out. Times are `UptimeClock` seconds, so a sleep
/// never looks like a late round.
public struct HeartbeatPace: Sendable {
    /// A round follows the last by about the heartbeat interval, so a gap of
    /// more than this is late. The watchdog calls 25 s without one a hang.
    public static let lateAfter: Uptime = 15
    /// After a heartbeat that got no answer, the round waited out the reply
    /// wait as well, so the schedule alone takes 15 s; 2 s more is timer
    /// slack. A watchdog that isn't answering doesn't make the app late.
    public static let lateAfterUnanswered: Uptime = Watchdog.heartbeatInterval + WatchdogMonitor.replyWait + 2

    private var last: Uptime?
    /// The longest gap recorded since a round was last on time.
    private var longest: Uptime = 0

    public init() {}

    /// A round is sending its heartbeat now; `afterUnanswered` when the last
    /// one's got no answer in time. While rounds go on being late, only one
    /// later still is an event.
    public mutating func round(at now: Uptime, afterUnanswered: Bool) -> LogEvent? {
        defer { last = now }
        guard let last, now - last > (afterUnanswered ? Self.lateAfterUnanswered : Self.lateAfter) else {
            longest = 0
            return nil
        }
        guard now - last > longest else { return nil }
        longest = now - last
        return .heartbeatLate(after: longest)
    }
}

extension ArmingReason {
    /// The same reason, or one busy agent taking over from another.
    fileprivate func isQuietChange(from previous: ArmingReason) -> Bool {
        if case (.agent, .agent) = (self, previous) { true } else { self == previous }
    }
}

extension MenuBarIndicator.Warning {
    fileprivate var isGuardFailure: Bool {
        if case .guardFailure = self { true } else { false }
    }
}

extension HeldLatch {
    fileprivate var rule: SafetyRule? {
        if case .rule(let rule) = self { rule } else { nil }
    }
}

extension Decision {
    /// The safety rule that is the disarm reason, latched or not.
    fileprivate var safetyRule: SafetyRule? {
        switch self {
        case .disarmed(.safetyRule(let rule)), .disarmed(.latched(let rule)): rule
        default: nil
        }
    }
}

extension SafetyRule {
    /// The same rule, whatever its numbers: the battery goes on falling once
    /// it's under the floor.
    fileprivate func isSameRule(as other: SafetyRule) -> Bool {
        switch (self, other) {
        case (.batteryCap, .batteryCap), (.batteryFloor, .batteryFloor), (.hotBag, .hotBag): true
        case (.thermal(let level), .thermal(let otherLevel)): level == otherLevel
        default: false
        }
    }
}
