import Synchronization

/// A lid guard that opens a fresh connection whenever the one it has can't
/// confirm, so a lost `IOPMrootDomain` connection never blocks a clear for
/// good. The app's arming controller and the watchdog each hold one, in
/// their own process.
///
/// It reopens only when there's no connection or the current one's health
/// isn't `.ok`, and only on a call (`arm()`, `disarm()` or
/// `reconnectIfNeeded()`), never when health is read. If reopening fails, it
/// keeps the old connection and still tries it. A call that fails after a fresh connection was tried, or that
/// had no connection at all, throws `LidGuardError.reconnectFailed`, so the
/// caller can tell it from a refusal on a connection that's still fine.
public final class ReconnectingLidGuard: LidGuard {
    private let open: @Sendable () -> (any LidGuard)?
    private let current: Mutex<(any LidGuard)?>
    private let opened: Mutex<Bool>

    /// Opens at once; opening changes nothing, only `arm()` and `disarm()`
    /// touch the flag. `open` returns nil when a connection can't be opened.
    public init(open: @escaping @Sendable () -> (any LidGuard)?) {
        self.open = open
        let first = open()
        current = Mutex(first)
        opened = Mutex(first != nil)
    }

    /// Whether any open has succeeded, even if that connection was lost since.
    public var hasOpened: Bool {
        opened.withLock { $0 }
    }

    public func arm() throws(LidGuardError) {
        try call { lidGuard throws(LidGuardError) in try lidGuard.arm() }
    }

    public func disarm() throws(LidGuardError) {
        try call { lidGuard throws(LidGuardError) in try lidGuard.disarm() }
    }

    /// The current connection's health; a lost connection while there's
    /// none. Reading it never reopens.
    public var health: GuardHealth {
        current.withLock { $0?.health } ?? .cannotConfirm(.connectionLost)
    }

    /// Opens a fresh connection now if there's no healthy one.
    public func reconnectIfNeeded() {
        current.withLock { current in _ = reopenIfNeeded(&current) }
    }

    /// Runs `body` on the current connection, reopening first if it can't
    /// confirm, and once more if `body` loses it.
    private func call(_ body: (any LidGuard) throws(LidGuardError) -> Void) throws(LidGuardError) {
        try current.withLock { current throws(LidGuardError) in
            let triedFresh = reopenIfNeeded(&current)
            guard let lidGuard = current else { throw .reconnectFailed }
            do throws(LidGuardError) {
                try body(lidGuard)
                return
            } catch {
                guard !triedFresh else { throw .reconnectFailed }
                // A refusal on a connection that's still fine isn't a lost
                // connection, so there's nothing to reopen.
                guard lidGuard.health != .ok else { throw error }
            }
            // The old connection was healthy, so one has opened already.
            guard let fresh = open() else { throw .reconnectFailed }
            current = fresh
            do throws(LidGuardError) {
                try body(fresh)
            } catch {
                throw .reconnectFailed
            }
        }
    }

    /// Replaces a missing or unhealthy connection with a fresh one, keeping
    /// the old one if opening fails. True if it tried.
    private func reopenIfNeeded(_ current: inout (any LidGuard)?) -> Bool {
        guard current?.health != .ok else { return false }
        if let fresh = open() {
            opened.withLock { $0 = true }
            current = fresh
        }
        return true
    }
}
