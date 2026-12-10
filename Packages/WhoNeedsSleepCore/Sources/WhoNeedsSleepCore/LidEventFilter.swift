/// Which lid events are a real lid close (#81). The kernel re-sends the
/// clamshell-state message at each DarkWake while the lid stays closed, but
/// the `AppleClamshellCausesSleep` reading is fresh only at a real lid close
/// (ADR-0007). This tells the two apart from the last known lid state.
public struct LidEventFilter: Sendable, Equatable {
    /// What a lid event was.
    public enum Outcome: Sendable, Equatable {
        /// The lid closed: it was open, or its state wasn't known. The
        /// reading is fresh.
        case freshClose
        /// A closed event with the lid already closed, as at a DarkWake. The
        /// reading isn't fresh.
        case repeatClose
        /// The lid opened, or an open event repeated.
        case opened
    }

    /// The last known lid state: closed, open, or nil when unknown.
    private var closed: Bool?

    public init(launchReading closed: Bool?) {
        self.closed = closed
    }

    /// A clamshell-state message saying the lid is `closed` or open.
    public mutating func lidEvent(closed: Bool) -> Outcome {
        defer { self.closed = closed }
        guard closed else { return .opened }
        return self.closed == true ? .repeatClose : .freshClose
    }
}
