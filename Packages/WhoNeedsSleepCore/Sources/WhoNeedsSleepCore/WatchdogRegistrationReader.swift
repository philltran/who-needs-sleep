import Dispatch

/// Reads the watchdog's registration on a queue of its own.
///
/// macOS can stall those reads for good (#86): each is a synchronous call
/// that holds its thread until it returns. Run as an async function, a
/// stalled one would hold a thread of the small pool all Swift concurrency
/// shares, the system snapshot's reads included. This queue brings its own
/// thread, nothing else runs on it, and nobody waits for it, so a stalled
/// read costs that one thread and nothing more. `WatchdogMonitor` keeps it to
/// one read at a time.
public final class WatchdogRegistrationReader: Sendable {
    private let queue = DispatchQueue(label: "dev.who-needs-sleep.watchdog-registration", qos: .userInitiated)
    private let read: @Sendable () -> WatchdogReading

    public init(read: @escaping @Sendable () -> WatchdogReading) {
        self.read = read
    }

    /// Starts a read and returns at once. `onFinish` gets the reading, and
    /// when it finished, on the main actor; it's never called for a read that
    /// never returns.
    public func start(onFinish: @escaping @MainActor @Sendable (WatchdogReading, Uptime) -> Void) {
        queue.async { [read] in
            let reading = read()
            let finishedAt = UptimeClock.now()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onFinish(reading, finishedAt) }
            }
        }
    }
}
