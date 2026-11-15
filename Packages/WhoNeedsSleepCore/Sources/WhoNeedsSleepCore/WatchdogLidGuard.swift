/// The watchdog's own lid-guard connection. It reopens whenever there's none
/// or the one it has can't confirm (a lost connection), and keeps the old one
/// if reopening fails, so a dead handle never blocks a disarm for good.
public final class WatchdogLidGuard {
    private let open: () -> (any LidGuard)?
    private var current: (any LidGuard)?

    /// Opens at once; opening changes nothing, only `disarm()` touches the
    /// flag.
    public init(open: @escaping () -> (any LidGuard)?) {
        self.open = open
        current = open()
    }

    /// Whether the watchdog could disarm now, for the heartbeat's reply.
    public var canDisarm: Bool {
        usable()?.health == .ok
    }

    /// Clears the flag, unconditionally (ADR-0007). False if it couldn't.
    public func disarm() -> Bool {
        guard let lidGuard = usable() else { return false }
        do {
            try lidGuard.disarm()
            return true
        } catch {
            return false
        }
    }

    private func usable() -> (any LidGuard)? {
        if current?.health != .ok, let reopened = open() {
            current = reopened
        }
        return current
    }
}
