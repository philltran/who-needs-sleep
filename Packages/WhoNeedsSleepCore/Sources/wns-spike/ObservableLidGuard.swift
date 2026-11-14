import WhoNeedsSleepCore

/// A LidGuard the spike can read back. The proof tests gather what
/// `AppleClamshellCausesSleep` reports; the app never decides on it (ADR-0007).
protocol ObservableLidGuard: LidGuard {
    func observedState() -> LidGuardState
}

extension ClamshellFlagLidGuard: ObservableLidGuard {
    func observedState() -> LidGuardState {
        Self.readObservedState()
    }
}
