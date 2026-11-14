import Foundation

/// One pass of the agent-armed path: a system snapshot goes through
/// AgentDetector and Policy, and the decision drives the ArmingController.
@MainActor
public final class AgentArming {
    public let controller: ArmingController
    private var detector: AgentDetector

    public init(watched: [WatchedAgent], controller: ArmingController) {
        detector = AgentDetector(watched: watched)
        self.controller = controller
    }

    /// Pass nil when the snapshot couldn't be read; that disarms (fail
    /// closed). Returns what the app is now doing.
    @discardableResult
    public func update(with snapshot: SystemSnapshot?, at now: Date) -> Decision {
        let agents: AgentActivity =
            if let snapshot { .read(detector.busyAgents(in: snapshot, at: now)) } else { .unreadable }
        controller.apply(Policy.decide(PolicySnapshot(agents: agents)))
        return controller.state
    }
}
