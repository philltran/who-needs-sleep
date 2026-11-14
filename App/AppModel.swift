import Foundation
import Observation
import os
import WhoNeedsSleepCore

/// Polls the system and drives the core's agent-armed path. All decisions live
/// in `WhoNeedsSleepCore`; this only schedules them and publishes the result.
@MainActor
@Observable
final class AppModel {
    /// "Arms within a few seconds" of an agent getting busy.
    private static let pollInterval: Duration = .seconds(2)
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "arming")

    private(set) var state: Decision = .disarmed(.noBusyAgent)
    private(set) var disarmFailed = false
    private(set) var watchedAgentsUnreadable = false

    @ObservationIgnored private var arming: AgentArming?
    @ObservationIgnored private var loop: Task<Void, Never>?

    func start() {
        guard arming == nil else { return }

        let lidGuard: any LidGuard
        do {
            lidGuard = try ClamshellFlagLidGuard()
        } catch {
            Self.logger.error("can't open the lid guard: \(String(describing: error), privacy: .public)")
            state = .disarmed(.lidGuardUnavailable)
            return
        }

        let watched: [WatchedAgent]
        do {
            watched = try WatchedAgentSettings.watchedAgents(in: .standard)
        } catch {
            Self.logger.error("the watched-agent setting can't be read; watching nothing")
            watchedAgentsUnreadable = true
            watched = []
        }

        let controller = ArmingController(
            lidGuard: lidGuard, keepAwake: IOPMKeepAwakeRequest(name: "who-needs-sleep: armed"))
        controller.disarmAtLaunch()
        let arming = AgentArming(watched: watched, controller: controller)
        self.arming = arming
        publish(controller)

        loop = Task { [weak self] in
            while !Task.isCancelled {
                let snapshot = await Self.readSnapshot()
                guard let self, !Task.isCancelled else { return }
                arming.update(with: snapshot, at: Date())
                self.publish(arming.controller)
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    /// Disarms and stops polling. Safe to call more than once.
    func stop() {
        loop?.cancel()
        loop = nil
        guard let arming else { return }
        arming.controller.disarmForQuit()
        publish(arming.controller)
    }

    /// Reads the process list and keep-awake requests off the main actor.
    @concurrent
    private nonisolated static func readSnapshot() async -> SystemSnapshot? {
        do {
            return try LiveSystemSnapshot.read()
        } catch {
            logger.error("can't read the system snapshot: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func publish(_ controller: ArmingController) {
        if controller.state != state {
            Self.logger.notice("\(controller.state.description, privacy: .public)")
            state = controller.state
        }
        disarmFailed = controller.disarmFailed
    }
}
