import Foundation

/// The arming path: a system snapshot goes through AgentDetector and Policy,
/// with the user's manual override or disarm, and the decision drives the
/// ArmingController. Between snapshots, every re-apply while armed runs Policy
/// again on the last agent activity first, so an override that has ended
/// disarms instead of setting the flag again, and Policy runs again whenever
/// the guard's health changes, so an unhealthy guard disarms at once; a change
/// in the watchdog's health, or the user's choice, does the same.
@MainActor
public final class AgentArming {
    public let controller: ArmingController
    /// The manual override the user last chose. An expired one is kept, so
    /// "override expired" stays the disarm reason, until the app next arms.
    public private(set) var override: ManualOverride?
    private var detector: AgentDetector
    private var agents = AgentActivity.read([])
    private var watchdog: WatchdogHealth
    private var userDisarm: UserDisarm?
    private let bootTime: any BootTime

    public init(watched: [WatchedAgent], controller: ArmingController, watchdog: WatchdogHealth, bootTime: any BootTime) {
        detector = AgentDetector(watched: watched)
        self.controller = controller
        self.watchdog = watchdog
        self.bootTime = bootTime
    }

    /// The first pass after launch: resumes armed if there's a valid arming
    /// reason now, and otherwise clears whatever an earlier run left behind.
    /// `watchdog` is the first reading of its health, waited for so that an
    /// app the watchdog relaunched doesn't disarm before it hears back.
    @discardableResult
    public func launch(with snapshot: SystemSnapshot?, watchdog: WatchdogHealth, at now: Date) -> Decision {
        self.watchdog = watchdog
        let stale = controller.readJournalAtLaunch()
        // An override chosen in this boot that hasn't ended is a valid arming
        // reason, even one that was hidden behind a busy agent. A choice the
        // user made while launch waited for the watchdog is newer.
        if userDisarm == nil {
            override = activeOverride(at: now) ?? stale.unexpiredOverride(at: now, bootedAt: bootTime.bootedAt())
        }
        controller.launch(decide(snapshot, at: now), override: activeOverride(at: now), journal: stale, at: now)
        settle(at: now)
        return controller.state
    }

    /// Pass nil when the snapshot couldn't be read; that disarms (fail
    /// closed). Returns what the app is now doing.
    @discardableResult
    public func update(with snapshot: SystemSnapshot?, at now: Date) -> Decision {
        apply(decide(snapshot, at: now), at: now)
    }

    /// The user's "Keep awake manually" for `duration`, or until they turn it
    /// off when nil. It replaces any earlier override, counting from now. A
    /// manual disarm's hold on a still-busy agent stays, so the override is
    /// the arming reason until that busy stretch ends.
    @discardableResult
    public func startOverride(for duration: TimeInterval?, at now: Date) -> Decision {
        override = .starting(at: now, for: duration)
        return apply(policyDecision(at: now), at: now)
    }

    /// The user's "Disarm": disarms now whatever the reason, ends the
    /// override, and keeps a still-busy agent from arming until a reading
    /// shows no busy agent.
    @discardableResult
    public func disarmManually(at now: Date) -> Decision {
        override = nil
        userDisarm = .suppressingAgents
        return apply(policyDecision(at: now), at: now)
    }

    /// The override, while it still arms.
    public func activeOverride(at now: Date) -> ManualOverride? {
        guard let override, override.isActive(at: now) else { return nil }
        return override
    }

    /// An event that can clear the flag happened.
    @discardableResult
    public func reapplyEvent(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckPolicy(at: now)
        controller.reapplyEvent(at: now)
        return recheckHealth(at: now)
    }

    /// The app's timer reached `controller.nextReapply`.
    @discardableResult
    public func reapplyIfDue(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckPolicy(at: now)
        controller.reapplyIfDue(at: now)
        return recheckHealth(at: now)
    }

    /// A re-apply event source couldn't be registered.
    @discardableResult
    public func eventSourceFailed(_ source: String, at now: Date) -> Decision {
        controller.eventSourceFailed(source)
        return recheckHealth(at: now)
    }

    /// The watchdog's health changed: Policy runs again on the last agent
    /// activity, so losing the watchdog disarms at once and getting it back
    /// arms for an agent that's still busy.
    @discardableResult
    public func watchdogHealthChanged(_ health: WatchdogHealth, at now: Date) -> Decision {
        watchdog = health
        return apply(policyDecision(at: now), at: now)
    }

    /// Runs Policy again while armed, on the last agent activity, so an
    /// override that has ended, or a guard or watchdog that's no longer
    /// healthy, disarms: before a re-apply, and before `wns status` reads the
    /// state. Armed with the same decision, nothing reaches the kernel.
    @discardableResult
    public func recheckPolicy(at now: Date) -> Decision {
        guard case .armed = controller.state else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    @discardableResult
    private func recheckHealth(at now: Date) -> Decision {
        // The watchdog clause is defence in depth: losing the watchdog already
        // disarms through `watchdogHealthChanged`, and a disarmed controller
        // ignores re-applies.
        if controller.health != .ok || watchdog != .healthy {
            apply(policyDecision(at: now), at: now)
        }
        return controller.state
    }

    @discardableResult
    private func apply(_ decision: Decision, at now: Date) -> Decision {
        controller.apply(decision, override: activeOverride(at: now), at: now)
        settle(at: now)
        return controller.state
    }

    /// Once armed, the user's disarm has been overtaken, unless it still
    /// holds off a busy agent behind the override, and an expired override is
    /// no longer the latest disarm reason.
    private func settle(at now: Date) {
        guard case .armed = controller.state else { return }
        if userDisarm != .suppressingAgents { userDisarm = nil }
        if activeOverride(at: now) == nil { override = nil }
    }

    private func decide(_ snapshot: SystemSnapshot?, at now: Date) -> Decision {
        agents = if let snapshot { .read(detector.busyAgents(in: snapshot, at: now)) } else { .unreadable }
        // The busy stretch the user disarmed in has ended.
        if userDisarm == .suppressingAgents, agents == .read([]) { userDisarm = .agentsAllowed }
        return policyDecision(at: now)
    }

    private func policyDecision(at now: Date) -> Decision {
        Policy.decide(
            PolicySnapshot(
                agents: agents, guardHealth: controller.health, watchdog: watchdog, override: override,
                userDisarm: userDisarm, now: now))
    }
}
