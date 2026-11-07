/// What closing the lid would do right now, as read back from the system rather
/// than as last requested.
public enum LidGuardState: Sendable, Equatable {
    /// Closing the lid would not put the Mac to sleep.
    case armed
    /// Closing the lid would put the Mac to sleep as macOS normally would.
    case disarmed
    /// The state could not be read. Callers must treat this as a reason to
    /// disarm (fail closed).
    case cannotConfirm
}

/// Keeps a closed lid from sleeping the Mac. The clamshell-flag backend is the
/// only v1 implementation (ADR-0001); the interface leaves room for a
/// `SleepDisabled` backend without changes elsewhere.
public protocol LidGuard: Sendable {
    func arm() throws(LidGuardError)
    func disarm() throws(LidGuardError)
    /// Reads back what closing the lid would do. Never trusts the last request.
    func observedState() -> LidGuardState
}

public enum LidGuardError: Error, Equatable {
    /// The power-management service could not be found in the I/O Registry.
    case serviceNotFound
    /// Opening a connection to the power-management service failed.
    case connectionFailed(kernReturn: Int32)
    /// The kernel rejected the request to set or clear the lid-sleep flag.
    case requestFailed(kernReturn: Int32)
}
