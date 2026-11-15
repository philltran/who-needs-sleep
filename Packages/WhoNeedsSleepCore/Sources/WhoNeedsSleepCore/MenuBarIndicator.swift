/// The menu-bar icon's state.
public enum MenuBarIndicator: Sendable, Equatable {
    case disarmed
    case agentArmed
    /// Armed for a manual override. A busy agent under the override shows
    /// agent-armed, as it's then the arming reason.
    case manualOverride
    /// The app can't keep itself armed, couldn't clear the flag, the Mac
    /// slept while armed with the lid closed (a guard failure), or the
    /// display couldn't be turned off with the lid closed.
    case warning

    public init(state: Decision, disarmFailed: Bool, guardFailure: GuardFailure?, displayStayedOn: Bool) {
        if disarmFailed || guardFailure != nil || displayStayedOn {
            self = .warning
            return
        }
        switch state {
        case .armed(.agent):
            self = .agentArmed
        case .armed(.manualOverride):
            self = .manualOverride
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
        case .guardCannotConfirm, .journalUnwritable, .keepAwakeRequestFailed, .lidGuardFailed, .lidGuardUnavailable,
            .watchdogUnhealthy:
            true
        case .noBusyAgent, .overrideExpired, .userDisarmed, .agentsUnreadable, .quit, .recoveredAfterCrash:
            false
        }
    }
}
