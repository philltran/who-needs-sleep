/// The menu-bar icon's state. The manual-override state comes with the
/// override itself.
public enum MenuBarIndicator: Sendable, Equatable {
    case disarmed
    case agentArmed
    /// The app can't keep itself armed, couldn't clear the flag, or the Mac
    /// slept while armed with the lid closed (a guard failure).
    case warning

    public init(state: Decision, disarmFailed: Bool, guardFailure: GuardFailure?) {
        if disarmFailed || guardFailure != nil {
            self = .warning
            return
        }
        switch state {
        case .armed:
            self = .agentArmed
        case .disarmed(let reason):
            self = reason.isFailure ? .warning : .disarmed
        }
    }
}

extension DisarmReason {
    /// The app disarmed because it can't keep itself armed, not because
    /// there was nothing to arm for.
    public var isFailure: Bool {
        switch self {
        case .guardCannotConfirm, .journalUnwritable, .keepAwakeRequestFailed, .lidGuardFailed, .lidGuardUnavailable:
            true
        case .noBusyAgent, .agentsUnreadable, .quit, .recoveredAfterCrash:
            false
        }
    }
}
