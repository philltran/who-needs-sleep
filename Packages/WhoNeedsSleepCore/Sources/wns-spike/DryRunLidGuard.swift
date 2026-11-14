import Synchronization
import WhoNeedsSleepCore

/// An in-memory LidGuard for `arm --dry-run`. It runs the spike's arm, signal
/// and exit handling without touching the kernel flag.
final class DryRunLidGuard: ObservableLidGuard {
    private struct State {
        var observed = LidGuardState.disarmed
        var refusesArm = false
    }

    private let state = Mutex(State())

    func arm() {
        state.withLock { if !$0.refusesArm { $0.observed = .armed } }
    }

    func disarm() {
        state.withLock { $0.observed = .disarmed }
    }

    var health: GuardHealth { .ok }

    func observedState() -> LidGuardState {
        state.withLock { $0.observed }
    }

    /// Stands in for macOS clearing the flag. With `stuck`, re-arming no
    /// longer takes, which exercises the fail-closed re-apply path.
    func simulateClear(stuck: Bool) {
        state.withLock {
            $0.observed = .disarmed
            $0.refusesArm = stuck
        }
    }
}
