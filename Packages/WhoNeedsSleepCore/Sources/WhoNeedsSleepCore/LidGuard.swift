import Foundation

/// What `AppleClamshellCausesSleep` says closing the lid would do. It's a
/// stale snapshot between lid, power and clamshell events (ADR-0007), so it's
/// a diagnostic for logs and the proof spike only: no decision reads it.
public enum LidGuardState: Sendable, Equatable {
    /// Closing the lid would not put the Mac to sleep.
    case armed
    /// Closing the lid would put the Mac to sleep as macOS normally would.
    case disarmed
    /// The value could not be read.
    case cannotConfirm
}

/// Keeps a closed lid from sleeping the Mac. The clamshell-flag backend is the
/// only v1 implementation (ADR-0001); the interface leaves room for a
/// `SleepDisabled` backend without changes elsewhere.
public protocol LidGuard: Sendable {
    func arm() throws(LidGuardError)
    func disarm() throws(LidGuardError)
    /// Whether the guard itself can still set the flag. The flag isn't read
    /// back (ADR-0007).
    var health: GuardHealth { get }
    /// Opens a fresh connection now if there's no healthy one. Changes
    /// nothing about the flag; does nothing for a guard that can't reconnect.
    func reconnectIfNeeded()
}

extension LidGuard {
    public func reconnectIfNeeded() {}
}

public enum LidGuardError: Error, Equatable {
    /// The power-management service could not be found in the I/O Registry.
    case serviceNotFound
    /// Opening a connection to the power-management service failed.
    case connectionFailed(kernReturn: Int32)
    /// The kernel rejected the request to set or clear the lid-sleep flag.
    case requestFailed(kernReturn: Int32)
    /// The connection was lost, and the call failed again on a fresh one, or
    /// no fresh one could be opened.
    case reconnectFailed
}

/// Whether the guard can keep the flag set. The flag can't be read back
/// reliably (ADR-0007), so "confirmed" means the guard asked correctly and is
/// listening for every known way the flag is cleared.
public enum GuardHealth: Sendable, Equatable {
    case ok
    /// Policy disarms (fail closed) and the app shows the warning state.
    case cannotConfirm(CannotConfirmReason)
}

/// Why the guard can't confirm it keeps the flag set.
public enum CannotConfirmReason: Sendable, Equatable, CustomStringConvertible {
    /// There is no connection to `IOPMrootDomain`: it was lost, or none has
    /// opened yet.
    case connectionLost
    /// One of the events that trigger a re-apply couldn't be watched, named
    /// as in "couldn't watch for …".
    case eventSourceUnregistered(String)
    /// `ArmingController.failedReapplyLimit` re-applies in a row failed.
    case reapplyFailed

    public var description: String {
        switch self {
        case .connectionLost: "can't reach macOS power management"
        case .eventSourceUnregistered(let source): "couldn't watch for \(source)"
        case .reapplyFailed: "\(ArmingController.failedReapplyLimit) re-applies of the lid-sleep flag failed in a row"
        }
    }
}

/// The Mac went to sleep while armed with the lid closed and no safety rule
/// had disarmed it. Detected afterwards, since it can't be prevented.
public struct GuardFailure: Sendable, Equatable {
    /// Where the lid was as the Mac went to sleep.
    public enum LidState: Sendable, Equatable {
        case closed
        /// The lid state couldn't be read, so the sleep counts as a guard
        /// failure rather than being explained away.
        case unknown
    }

    public var sleptAt: Date
    public var reason: ArmingReason
    public var lidState: LidState

    public init(sleptAt: Date, reason: ArmingReason, lidState: LidState) {
        self.sleptAt = sleptAt
        self.reason = reason
        self.lidState = lidState
    }
}
