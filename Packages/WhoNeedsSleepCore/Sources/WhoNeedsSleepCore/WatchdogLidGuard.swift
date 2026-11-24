/// The watchdog's own lid-guard connection, on the reconnecting guard the app
/// shares: it reopens whenever there's none or the one it has can't confirm
/// (a lost connection), and keeps the old one if reopening fails, so a dead
/// handle never blocks a disarm for good.
public final class WatchdogLidGuard {
    private let lidGuard: ReconnectingLidGuard

    /// Opens at once; opening changes nothing, only `disarm()` touches the
    /// flag.
    public init(open: @escaping @Sendable () -> (any LidGuard)?) {
        lidGuard = ReconnectingLidGuard(open: open)
    }

    /// Whether the watchdog could disarm now, for the heartbeat's reply.
    public var canDisarm: Bool {
        lidGuard.reconnectIfNeeded()
        return lidGuard.health == .ok
    }

    /// Clears the flag, unconditionally (ADR-0007). False if it couldn't.
    public func disarm() -> Bool {
        do {
            try lidGuard.disarm()
            return true
        } catch {
            return false
        }
    }
}
