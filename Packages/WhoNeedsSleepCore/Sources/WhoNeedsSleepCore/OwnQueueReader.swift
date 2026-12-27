import Dispatch

/// Reads something from macOS on a queue of its own: the watchdog's
/// registration (#86), or the running processes (#92).
///
/// macOS can stall such a read for good: each is a synchronous call that holds
/// its thread until it returns. Run as an async function, a stalled one would
/// hold a thread of the small pool all Swift concurrency shares. This queue
/// brings its own thread, nothing else runs on it, and nobody waits for it, so
/// a stalled read costs that one thread and nothing more. Its caller keeps it
/// to one read at a time, with a `ReadingSlot`.
public final class OwnQueueReader<Reading: Sendable>: Sendable {
    private let queue: DispatchQueue
    private let read: @Sendable () -> Reading

    /// `name` ends the queue's label.
    public init(name: String, read: @escaping @Sendable () -> Reading) {
        queue = DispatchQueue(label: "dev.who-needs-sleep.\(name)", qos: .userInitiated)
        self.read = read
    }

    /// Starts a read and returns at once. `onFinish` gets the reading, and
    /// when it finished, on the main actor; it's never called for a read that
    /// never returns.
    public func start(onFinish: @escaping @MainActor @Sendable (Reading, Uptime) -> Void) {
        queue.async { [read] in
            let reading = read()
            let finishedAt = UptimeClock.now()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onFinish(reading, finishedAt) }
            }
        }
    }
}

extension OwnQueueReader: SnapshotReader where Reading == SystemSnapshot? {}
