import Foundation

/// What `wns status` reports, in the shape `docs/cli.md` documents. Every key
/// is always present: one that isn't built yet, or can't be read, is null.
public struct AppStatus: Sendable, Equatable, Codable {
    /// Whether closing the lid won't sleep the Mac.
    public var armed: Bool
    /// The arming reason when armed, otherwise the disarm reason, in the
    /// menu's words.
    public var reason: String
    /// The busy watched agent, when agent-armed.
    public var agent: Agent?
    /// The manual override while it still arms, even behind a busy agent.
    public var override: Override?
    /// When the arming is set to end: the override's end while it's the
    /// arming reason. Nil when nothing sets an end.
    public var endsAt: Date?
    /// Nil when the lid state can't be read.
    public var lid: Lid?
    /// True only once the app has confirmed the lid-sleep flag is clear.
    /// False while armed, after a clear that failed and is being retried,
    /// before the launch pass has run, and while the lid guard is
    /// unavailable, when a crashed run may have left the flag set.
    public var flagCleared: Bool
    /// What the menu warns about, such as a guard failure, plus a launch
    /// that hasn't finished.
    public var warnings: [String]

    public struct Agent: Sendable, Equatable, Codable {
        public var name: String
        public var pid: Int32

        public init(name: String, pid: Int32) {
            self.name = name
            self.pid = pid
        }
    }

    public struct Override: Sendable, Equatable, Codable {
        /// Nil until the user turns it off.
        public var until: Date?

        public init(until: Date?) {
            self.until = until
        }

        private enum CodingKeys: String, CodingKey {
            case until
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(until, forKey: .until)
        }
    }

    public enum Lid: String, Sendable, Equatable, Codable {
        case open, closed
    }

    /// `flagCleared` defaults to whether it's disarmed.
    public init(
        armed: Bool, reason: String, agent: Agent? = nil, override: Override? = nil, endsAt: Date? = nil,
        lid: Lid? = nil, flagCleared: Bool? = nil, warnings: [String] = []
    ) {
        self.armed = armed
        self.reason = reason
        self.agent = agent
        self.override = override
        self.endsAt = endsAt
        self.lid = lid
        self.flagCleared = flagCleared ?? !armed
        self.warnings = warnings
    }

    private enum CodingKeys: String, CodingKey {
        case armed, reason, agent, override, endsAt, lid, battery, thermal, network, flagCleared, warnings
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        armed = try container.decode(Bool.self, forKey: .armed)
        reason = try container.decode(String.self, forKey: .reason)
        agent = try container.decodeIfPresent(Agent.self, forKey: .agent)
        override = try container.decodeIfPresent(Override.self, forKey: .override)
        endsAt = try container.decodeIfPresent(Date.self, forKey: .endsAt)
        lid = try container.decodeIfPresent(Lid.self, forKey: .lid)
        flagCleared = try container.decode(Bool.self, forKey: .flagCleared)
        warnings = try container.decode([String].self, forKey: .warnings)
    }

    /// Writes nulls rather than leaving keys out, so the shape never changes.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(armed, forKey: .armed)
        try container.encode(reason, forKey: .reason)
        try container.encode(agent, forKey: .agent)
        try container.encode(override, forKey: .override)
        try container.encode(endsAt, forKey: .endsAt)
        try container.encode(lid, forKey: .lid)
        // Built by later slices: battery (#10, #15), thermal (#10, #15) and
        // network (#17).
        try container.encodeNil(forKey: .battery)
        try container.encodeNil(forKey: .thermal)
        try container.encodeNil(forKey: .network)
        try container.encode(flagCleared, forKey: .flagCleared)
        try container.encode(warnings, forKey: .warnings)
    }
}

extension AppStatus {
    /// The status of an app whose arming path is in `state`, with `override`
    /// while it still arms, and the lid closed or not (nil when unreadable).
    /// `disarmFailed` is a clear that failed and is being retried. `starting`
    /// is a launch pass that hasn't finished. The other flags are the menu's
    /// warnings.
    public init(
        state: Decision, override: ManualOverride?, lidClosed: Bool?, disarmFailed: Bool = false,
        guardFailure: GuardFailure? = nil, displayStayedOn: Bool = false, watchedAgentsUnreadable: Bool = false,
        starting: Bool = false
    ) {
        var warnings: [String] = []
        if starting { warnings.append(Self.startingWarning) }
        if let guardFailure {
            let lid = guardFailure.lidState == .closed ? "with the lid closed" : "(lid state unknown)"
            warnings.append("guard failure: the Mac slept at \(guardFailure.sleptAt.clockTime) while armed \(lid)")
        }
        if displayStayedOn { warnings.append("the display couldn't be turned off with the lid closed") }
        if watchedAgentsUnreadable { warnings.append("the watched-agent setting can't be read, so no agent is watched") }
        let lid = lidClosed.map { $0 ? Lid.closed : .open }
        let pending = override.map { Override(until: $0.end) }
        // Fail closed: cleared only once launch or a successful clear says so.
        let flagCleared =
            !state.isArmed && !disarmFailed && !starting && state != .disarmed(.lidGuardUnavailable)
        switch state {
        case .armed(.agent(let name, let pid)):
            self.init(
                armed: true, reason: state.description, agent: Agent(name: name, pid: pid), override: pending, lid: lid,
                warnings: warnings)
        case .armed(.manualOverride(let end)):
            self.init(
                armed: true, reason: state.description, override: pending, endsAt: end, lid: lid, warnings: warnings)
        case .disarmed(let reason):
            self.init(
                armed: false, reason: reason.description, override: pending, lid: lid, flagCleared: flagCleared,
                warnings: warnings)
        }
    }

    /// `wns status` for a person: one fact per line, `unknown` for what
    /// can't be read or isn't built yet.
    public var humanReadable: String {
        var lines = [
            armed ? "Armed: closing the lid won't sleep the Mac." : "Disarmed: closing the lid sleeps the Mac.",
            "Reason: \(reason)",
        ]
        if armed {
            if let agent {
                lines.append("Ends: when \(agent.name) is no longer busy")
                if let override {
                    lines.append("Then: \(ArmingReason.manualOverride(until: override.until).description)")
                }
            } else if let endsAt {
                lines.append("Ends: \(endsAt.clockTime)")
            } else if override != nil {
                lines.append("Ends: when you turn it off")
            }
        } else {
            // Set, but waiting for the disarm reason to clear.
            if let override {
                lines.append("Override: pending \(override.untilText)")
            }
            switch flagProblem {
            case nil: break
            case .starting: lines.append("Lid-sleep flag: not confirmed cleared yet (starting up)")
            case .unconfirmable: lines.append("Lid-sleep flag: can't be confirmed cleared")
            case .retrying: lines.append("Lid-sleep flag: may still be set (retrying)")
            }
        }
        lines += [
            "Lid: \(lid?.rawValue ?? "unknown")",
            "Battery: unknown",
            "Thermal: unknown",
            "Network: unknown",
        ]
        lines += warnings.map { "Warning: \($0)" }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension AppStatus {
    static let startingWarning = "still starting up; state not confirmed yet"

    /// Why a disarmed app can't say the flag is cleared.
    enum FlagProblem {
        /// The launch pass hasn't run.
        case starting
        /// No lid guard, so nothing can clear it.
        case unconfirmable
        /// A clear failed and is being retried.
        case retrying
    }

    /// Nil when cleared, or while armed.
    var flagProblem: FlagProblem? {
        guard !armed, !flagCleared else { return nil }
        if warnings.contains(Self.startingWarning) { return .starting }
        if reason == DisarmReason.lidGuardUnavailable.description { return .unconfirmable }
        return .retrying
    }
}

extension AppStatus.Override {
    /// "until 14:32", or "until you turn it off".
    var untilText: String {
        until.map { "until \($0.clockTime)" } ?? "until you turn it off"
    }
}

extension Decision {
    var isArmed: Bool {
        if case .armed = self { true } else { false }
    }
}

extension JSONEncoder {
    /// The encoder for the socket and `--json`: ISO 8601 times, sorted keys.
    static func cli(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension JSONDecoder {
    static func cli() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
