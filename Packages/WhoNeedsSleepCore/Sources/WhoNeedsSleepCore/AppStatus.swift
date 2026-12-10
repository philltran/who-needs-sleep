import Foundation

/// What `wns status` reports, in the shape `docs/user/cli.md` documents. Every key
/// is always present: one that isn't built yet, or can't be read, is null.
public struct AppStatus: Sendable, Equatable, Codable {
    /// Whether closing the lid won't sleep the Mac.
    public var armed: Bool
    /// The arming reason when armed, otherwise the disarm reason, in the
    /// menu's words. "still starting up" while disarmed and starting up:
    /// before the launch pass has run, or while the app asks the watchdog
    /// after the lid guard's first open (#72).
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
    /// The lid closed (or unknown), on AC, with an external display. A label
    /// only: it changes no arming decision.
    public var deskMode: Bool
    /// The safety rules' last power reading; nil when it can't be read.
    public var battery: Battery?
    /// The safety rules' last thermal reading; nil when it can't be read.
    public var thermal: ThermalLevel?
    /// True only once the app has confirmed the lid-sleep flag is clear.
    /// False while armed, after a clear that failed and is being retried
    /// (with no connection to macOS power management, every clear fails),
    /// and while starting up: before the launch pass has run, when a crashed
    /// run may have left the flag set, or while the app asks the watchdog
    /// after the lid guard's first open (#72).
    public var flagCleared: Bool
    /// What the menu warns about, such as a guard failure, plus starting up.
    public var warnings: [String]
    /// The menu-bar icon's look, from the same inputs (ADR-0012).
    public var indicator: MenuBarIndicator.Look
    /// The busy watched processes the user's disarm holds off (#80); empty
    /// when nothing is held off.
    public var heldOffAgents: [Agent]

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

    /// The internal battery's charge and the power source.
    public struct Battery: Sendable, Equatable, Codable {
        public var percent: Int
        /// On AC whether or not it's charging.
        public var onAC: Bool

        public init(percent: Int, onAC: Bool) {
            self.percent = percent
            self.onAC = onAC
        }
    }

    /// `flagCleared` defaults to whether it's disarmed, and `indicator` to
    /// the plain look for `armed` and `agent`. Fail closed (#52): a disarmed
    /// status whose flag isn't confirmed cleared defaults to `warningMayNotSleep`.
    public init(
        armed: Bool, reason: String, agent: Agent? = nil, override: Override? = nil, endsAt: Date? = nil,
        lid: Lid? = nil, deskMode: Bool = false, battery: Battery? = nil, thermal: ThermalLevel? = nil,
        flagCleared: Bool? = nil, warnings: [String] = [], indicator: MenuBarIndicator.Look? = nil,
        heldOffAgents: [Agent] = []
    ) {
        let cleared = flagCleared ?? !armed
        self.armed = armed
        self.reason = reason
        self.agent = agent
        self.override = override
        self.endsAt = endsAt
        self.lid = lid
        self.deskMode = deskMode
        self.battery = battery
        self.thermal = thermal
        self.flagCleared = cleared
        self.warnings = warnings
        self.heldOffAgents = heldOffAgents
        self.indicator =
            indicator ?? (armed ? (agent == nil ? .manualOverride : .agentArmed) : (cleared ? .disarmed : .warningMayNotSleep))
    }

    private enum CodingKeys: String, CodingKey {
        case armed, reason, agent, override, endsAt, lid, deskMode, battery, thermal, network, flagCleared, warnings,
            indicator, heldOffAgents
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        armed = try container.decode(Bool.self, forKey: .armed)
        reason = try container.decode(String.self, forKey: .reason)
        agent = try container.decodeIfPresent(Agent.self, forKey: .agent)
        override = try container.decodeIfPresent(Override.self, forKey: .override)
        endsAt = try container.decodeIfPresent(Date.self, forKey: .endsAt)
        lid = try container.decodeIfPresent(Lid.self, forKey: .lid)
        deskMode = try container.decodeIfPresent(Bool.self, forKey: .deskMode) ?? false
        battery = try container.decodeIfPresent(Battery.self, forKey: .battery)
        thermal = try container.decodeIfPresent(ThermalLevel.self, forKey: .thermal)
        flagCleared = try container.decode(Bool.self, forKey: .flagCleared)
        warnings = try container.decode([String].self, forKey: .warnings)
        indicator = try container.decode(MenuBarIndicator.Look.self, forKey: .indicator)
        // An app from before #80 sends none.
        heldOffAgents = try container.decodeIfPresent([Agent].self, forKey: .heldOffAgents) ?? []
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
        try container.encode(deskMode, forKey: .deskMode)
        try container.encode(battery, forKey: .battery)
        try container.encode(thermal, forKey: .thermal)
        // Built by a later slice (#17).
        try container.encodeNil(forKey: .network)
        try container.encode(flagCleared, forKey: .flagCleared)
        try container.encode(warnings, forKey: .warnings)
        try container.encode(indicator, forKey: .indicator)
        try container.encode(heldOffAgents, forKey: .heldOffAgents)
    }
}

extension AppStatus {
    /// The status of an app whose arming path is in `state`, with `override`
    /// while it still arms, the lid closed or not (nil when unreadable),
    /// whether it's in desk mode, and the safety rules' power and thermal
    /// readings (nil when unreadable).
    /// `disarmFailed` is a clear that failed and is being retried. `starting`
    /// is a launch pass that hasn't finished: while disarmed, the reason then
    /// says so rather than giving the controller's initial disarm reason, as
    /// nothing has been decided yet (#66). The app passes it for the
    /// watchdog wait after the lid guard's first open too, when the reason
    /// is the lost connection that open just fixed (#72). The other flags
    /// are the menu's warnings. `heldOff` is what the user's disarm holds
    /// off (#80).
    public init(
        state: Decision, override: ManualOverride?, lidClosed: Bool?, deskMode: Bool = false,
        power: PowerReading? = nil, thermal: ThermalLevel? = nil, disarmFailed: Bool = false,
        guardFailure: GuardFailure? = nil, displayStayedOn: Bool = false, watchedAgentsUnreadable: Bool = false,
        starting: Bool = false, heldOff: [BusyAgent] = []
    ) {
        let warnings =
            (starting ? [Self.startingWarning] : [])
            + MenuBarIndicator.listedWarnings(
                guardFailure: guardFailure, displayStayedOn: displayStayedOn,
                watchedAgentsUnreadable: watchedAgentsUnreadable)
        let lid = lidClosed.map { $0 ? Lid.closed : .open }
        let pending = override.map { Override(until: $0.end) }
        let battery = power.map { Battery(percent: $0.batteryPercent, onAC: $0.onAC) }
        let held = heldOff.map { Agent(name: $0.name, pid: $0.pid) }
        let flagCleared = Self.flagCleared(state: state, disarmFailed: disarmFailed, starting: starting)
        let indicator = MenuBarIndicator(
            state: state, disarmFailed: disarmFailed, guardFailure: guardFailure, displayStayedOn: displayStayedOn,
            watchedAgentsUnreadable: watchedAgentsUnreadable, starting: starting
        ).look
        switch state {
        case .armed(.agent(let name, let pid)):
            self.init(
                armed: true, reason: state.description, agent: Agent(name: name, pid: pid), override: pending, lid: lid,
                deskMode: deskMode, battery: battery, thermal: thermal, flagCleared: flagCleared, warnings: warnings,
                indicator: indicator, heldOffAgents: held)
        case .armed(.manualOverride(let end)):
            self.init(
                armed: true, reason: state.description, override: pending, endsAt: end, lid: lid,
                deskMode: deskMode, battery: battery, thermal: thermal, flagCleared: flagCleared, warnings: warnings,
                indicator: indicator, heldOffAgents: held)
        case .disarmed(let reason):
            self.init(
                armed: false, reason: starting ? Self.startingReason : reason.description, override: pending,
                lid: lid, deskMode: deskMode, battery: battery, thermal: thermal, flagCleared: flagCleared,
                warnings: warnings, indicator: indicator, heldOffAgents: held)
        }
    }

    /// `wns status` for a person: one fact per line, `unknown` for what
    /// can't be read or isn't built yet.
    public var humanReadable: String {
        // The headline is the look's lid sentence, so it agrees with the menu (#52).
        let sentence = indicator.lid
        let headline = (armed ? "Armed: " : "Disarmed: ") + sentence.prefix(1).lowercased() + sentence.dropFirst() + "."
        var lines = [headline, "Reason: \(reason)"]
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
            case .retrying: lines.append("Lid-sleep flag: may still be set (retrying)")
            }
        }
        if !heldOffAgents.isEmpty {
            let held = heldOffAgents.map { "\($0.name) (\($0.pid))" }.joined(separator: ", ")
            let pronoun = heldOffAgents.count == 1 ? "it's" : "they're"
            lines.append("Holding off: \(held), until \(pronoun) idle or the lid opens")
        }
        lines.append("Lid: \(lid?.rawValue ?? "unknown")")
        // Desk mode keeps the Mac awake whatever the app does (#52).
        if deskMode {
            lines.append("Desk mode: macOS keeps the Mac awake with the lid closed, on power with an external display")
        }
        lines += [
            "Battery: \(battery.map { "\($0.percent)%, on \($0.onAC ? "AC" : "battery")" } ?? "unknown")",
            "Thermal: \(thermal?.rawValue ?? "unknown")",
            "Network: unknown",
        ]
        lines += warnings.map { "Warning: \($0)" }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension AppStatus {
    /// Whether the lid-sleep flag is confirmed cleared, shared with the
    /// menu-bar indicator's warning kind. Fail closed: cleared only once
    /// launch or a successful clear says so.
    static func flagCleared(state: Decision, disarmFailed: Bool, starting: Bool) -> Bool {
        !state.isArmed && !disarmFailed && !starting
    }

    static let startingWarning = "still starting up; state not confirmed yet"

    /// A disarmed status's reason while starting up. Display only: it's no `DisarmReason`, so it never reaches the session log,
    /// the journal or a notification.
    static let startingReason = "still starting up"

    /// Why a disarmed app can't say the flag is cleared.
    enum FlagProblem {
        /// The app is starting up: the launch pass hasn't run, or the app is
        /// asking the watchdog after the lid guard's first open.
        case starting
        /// A clear failed and is being retried.
        case retrying
    }

    /// Nil when cleared, or while armed.
    var flagProblem: FlagProblem? {
        guard !armed, !flagCleared else { return nil }
        if warnings.contains(Self.startingWarning) { return .starting }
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
