/// The menu-bar icon: what closing the lid will do, at a glance (ADR-0012).
/// It takes the inputs `AppStatus` takes, so the icon and `wns status` can't
/// disagree.
public struct MenuBarIndicator: Sendable, Equatable {
    /// The icon's six looks. The names are `wns status --json`'s `indicator`
    /// values, public contract that changes only with a new ADR.
    public enum Look: String, Sendable, Equatable, Codable, CaseIterable {
        /// A busy watched agent arms: closing the lid won't sleep the Mac.
        case agentArmed
        /// Armed for a manual override, until it ends. A busy agent under the
        /// override shows agent-armed, as it's then the arming reason.
        case manualOverride
        /// Closing the lid sleeps the Mac.
        case disarmed
        /// The launch pass hasn't finished, so the lid's behaviour isn't
        /// confirmed yet.
        case starting
        /// A warning, with the lid-sleep flag confirmed cleared.
        case warningWillSleep
        /// A warning, with the flag set or not confirmed cleared.
        case warningMayNotSleep
    }

    public let look: Look
    /// What closing the lid will do, and why, in the glossary's words: the
    /// status item's VoiceOver label and tooltip. With more than one warning,
    /// it names the first and adds "(+N more)".
    public let sentence: String
    /// The plain state, for the menu's second line while a warning takes the
    /// first: "Armed, Claude Code is busy.", or "Still starting up." when
    /// that's what the warning outranks. Nil with no warning, when the first
    /// line already says it.
    public let stateLine: String?
    /// The warning half of the menu's first line, such as "Warning, the
    /// lid-sleep flag may still be set (+1 more)." Nil with no warning.
    let warningLine: String?
    /// The launch pass hasn't finished.
    let starting: Bool
    /// The warnings that apply, first the one the sentence names.
    let warnings: [String]

    /// The sentence without the app-name prefix, for the menu's first line.
    public var menuLine: String {
        let line = sentence.dropFirst(Self.prefix.count)
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private static let prefix = "who-needs-sleep: "

    /// `disarmFailed` is a clear that failed and is being retried. `starting`
    /// is a launch pass that hasn't finished. The other flags are the menu's
    /// warnings.
    public init(
        state: Decision, disarmFailed: Bool = false, guardFailure: GuardFailure? = nil, displayStayedOn: Bool = false,
        watchedAgentsUnreadable: Bool = false, starting: Bool = false
    ) {
        // A warning that keeps the flag from being confirmed cleared comes
        // first, as it's why the lid may not sleep (the maintainer's call in
        // #24). Then the disarm reason: it's the one warning with no menu
        // line of its own.
        self.starting = starting
        var causes: [String] = []
        var warnings: [String] = []
        if case .disarmed(let reason) = state, reason.isFailure {
            if reason == .lidGuardUnavailable { causes.append(reason.description) } else { warnings.append(reason.description) }
        }
        if disarmFailed { causes.append("the lid-sleep flag may still be set") }
        warnings = causes + warnings
        warnings += Self.listedWarnings(
            guardFailure: guardFailure, displayStayedOn: displayStayedOn,
            watchedAgentsUnreadable: watchedAgentsUnreadable)
        self.warnings = warnings

        let plainLook: Look
        let plain: String
        if starting {
            plainLook = .starting
            plain = "starting up"
        } else {
            switch state {
            case .armed(.agent(let name, _)):
                plainLook = .agentArmed
                plain = "armed, \(name) is busy"
            case .armed(let override):
                plainLook = .manualOverride
                plain = "armed, \(override)"
            case .disarmed(let reason):
                plainLook = .disarmed
                plain = "disarmed, \(reason)"
            }
        }

        if let first = warnings.first {
            let flagCleared = AppStatus.flagCleared(state: state, disarmFailed: disarmFailed, starting: starting)
            look = flagCleared ? .warningWillSleep : .warningMayNotSleep
            let more = warnings.count > 1 ? " (+\(warnings.count - 1) more)" : ""
            sentence = "\(Self.prefix)warning, \(first)\(more). \(look.lid)."
            warningLine = "Warning, \(first)\(more)."
            stateLine = starting ? "Still starting up." : plain.prefix(1).uppercased() + plain.dropFirst() + "."
        } else {
            look = plainLook
            sentence = "\(Self.prefix)\(plain). \(look.lid)."
            stateLine = nil
            warningLine = nil
        }
    }

    /// The warnings `wns status` lists in `warnings`, in the menu's words.
    /// A failure disarm reason and a failed clear are warnings too, shown in
    /// `reason` and `flagCleared` instead.
    static func listedWarnings(guardFailure: GuardFailure?, displayStayedOn: Bool, watchedAgentsUnreadable: Bool)
        -> [String]
    {
        var warnings: [String] = []
        if let guardFailure {
            let lid = guardFailure.lidState == .closed ? "with the lid closed" : "(lid state unknown)"
            warnings.append("guard failure: the Mac slept at \(guardFailure.sleptAt.clockTime) while armed \(lid)")
        }
        if displayStayedOn { warnings.append("the display couldn't be turned off with the lid closed") }
        if watchedAgentsUnreadable { warnings.append("the watched-agent setting can't be read, so no agent is watched") }
        return warnings
    }
}

extension MenuBarIndicator.Look {
    /// What closing the lid will do, with no full stop.
    var lid: String {
        switch self {
        case .agentArmed, .manualOverride: "Closing the lid won't sleep the Mac"
        case .disarmed, .warningWillSleep: "Closing the lid sleeps the Mac"
        case .starting: "Whether closing the lid sleeps the Mac isn't confirmed yet"
        case .warningMayNotSleep: "Closing the lid may not sleep the Mac"
        }
    }
}

extension DisarmReason {
    /// The app disarmed because it can't keep itself armed, not because
    /// there was nothing to arm for.
    public var isFailure: Bool {
        switch self {
        case .guardCannotConfirm, .journalUnwritable, .keepAwakeRequestFailed, .lidGuardFailed, .lidGuardUnavailable,
            .watchdogUnhealthy, .agentsUnreadable, .powerUnreadable, .thermalUnreadable, .safetySettingsUnreadable,
            .safetyLatchUnreadable:
            true
        case .noBusyAgent, .overrideExpired, .userDisarmed, .quit, .recoveredAfterCrash, .safetyRule, .latched:
            false
        }
    }
}
