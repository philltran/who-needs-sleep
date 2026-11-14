import Foundation

/// The agent-armed path: a system snapshot goes through AgentDetector and
/// Policy, and the decision drives the ArmingController. Between snapshots,
/// re-applies run Policy again on the last agent activity whenever the
/// guard's health changes, so an unhealthy guard disarms at once.
@MainActor
public final class AgentArming {
    public let controller: ArmingController
    private var detector: AgentDetector
    private var agents = AgentActivity.read([])

    public init(watched: [WatchedAgent], controller: ArmingController) {
        detector = AgentDetector(watched: watched)
        self.controller = controller
    }

    /// The first pass after launch: resumes armed if there's a valid arming
    /// reason now, and otherwise clears whatever an earlier run left behind.
    @discardableResult
    public func launch(with snapshot: SystemSnapshot?, at now: Date) -> Decision {
        controller.launch(decide(snapshot, at: now), at: now)
        return controller.state
    }

    /// Pass nil when the snapshot couldn't be read; that disarms (fail
    /// closed). Returns what the app is now doing.
    @discardableResult
    public func update(with snapshot: SystemSnapshot?, at now: Date) -> Decision {
        controller.apply(decide(snapshot, at: now), at: now)
        return controller.state
    }

    /// An event that can clear the flag happened.
    @discardableResult
    public func reapplyEvent(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckHealth(at: now)
        controller.reapplyEvent(at: now)
        return recheckHealth(at: now)
    }

    /// The app's timer reached `controller.nextReapply`.
    @discardableResult
    public func reapplyIfDue(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckHealth(at: now)
        controller.reapplyIfDue(at: now)
        return recheckHealth(at: now)
    }

    /// A re-apply event source couldn't be registered.
    @discardableResult
    public func eventSourceFailed(_ source: String, at now: Date) -> Decision {
        controller.eventSourceFailed(source)
        return recheckHealth(at: now)
    }

    @discardableResult
    private func recheckHealth(at now: Date) -> Decision {
        if controller.health != .ok {
            controller.apply(Policy.decide(PolicySnapshot(agents: agents, guardHealth: controller.health)), at: now)
        }
        return controller.state
    }

    private func decide(_ snapshot: SystemSnapshot?, at now: Date) -> Decision {
        agents = if let snapshot { .read(detector.busyAgents(in: snapshot, at: now)) } else { .unreadable }
        return Policy.decide(PolicySnapshot(agents: agents, guardHealth: controller.health))
    }
}
