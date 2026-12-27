import Dispatch
import Foundation
import Synchronization
import os

/// The event log (ADR-0015): what the app, or the watchdog, did, kept on disk
/// so a problem can be explained days later. Each process has its own.
///
/// Recording never waits for the disk: entries wait in memory and are written
/// on a queue of the log's own, so a write that fails or is stuck can't delay
/// a heartbeat, a decision or a disarm. Nothing is read back, and no decision
/// depends on it.
public final class EventLog: Sendable {
    /// Entries kept while nothing can be written; beyond that the oldest are
    /// dropped and counted.
    public static let waitingLimit = 500

    private struct Waiting {
        var lines: [String] = []
        var lost = 0
        /// A write is queued and hasn't taken the lines yet.
        var writeQueued = false

        mutating func add(_ line: String) {
            lines.append(line)
            dropBeyondLimit()
        }

        /// Puts back what a failed write took.
        mutating func putBack(_ batch: Waiting) {
            lines = batch.lines + lines
            lost += batch.lost
            dropBeyondLimit()
        }

        private mutating func dropBeyondLimit() {
            let excess = lines.count - EventLog.waitingLimit
            guard excess > 0 else { return }
            lines.removeFirst(excess)
            lost += excess
        }
    }

    /// The log's own failures go to the unified log, under the process's own
    /// subsystem.
    private let logger: Logger
    private let store: any EventLogStore
    private let trimInterval: TimeInterval
    /// Held only to add or take lines, never during a write.
    private let waiting = Mutex(Waiting())
    /// The last write failed, so the failure is logged once.
    private let failing = Mutex(false)
    private let queue = DispatchQueue(label: "dev.who-needs-sleep.event-log", qos: .utility)

    /// Touches nothing on disk until the first entry or `startTrimming()`.
    /// `trimInterval` is in seconds of uptime.
    public init(store: any EventLogStore, subsystem: String, trimInterval: TimeInterval = 6 * 60 * 60) {
        self.store = store
        logger = Logger(subsystem: subsystem, category: "events")
        self.trimInterval = trimInterval
    }

    /// The app's own log.
    public static func app() -> EventLog {
        EventLog(store: EventLogFile.app(), subsystem: "dev.who-needs-sleep.app")
    }

    /// The watchdog's own log.
    public static func watchdog() -> EventLog {
        EventLog(store: EventLogFile.watchdog(), subsystem: "dev.who-needs-sleep.watchdog")
    }

    /// Adds an entry and returns at once.
    public func record(_ event: LogEvent, at now: Date = Date()) {
        let line = EventLogFormat.line(event, at: now)
        let queueWrite = waiting.withLock { waiting in
            waiting.add(line)
            defer { waiting.writeQueued = true }
            return !waiting.writeQueued
        }
        if queueWrite { queue.async { self.write() } }
    }

    /// Waits for everything recorded so far to be written, at most `limit`
    /// seconds, for quitting once the app has disarmed. False when it isn't.
    @discardableResult
    public func flush(within limit: TimeInterval) -> Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async {
            self.write()
            done.signal()
        }
        guard done.wait(timeout: .now() + limit) == .success else { return false }
        return waiting.withLock { $0.lines.isEmpty }
    }

    /// Trims the log now and every `trimInterval` from then on, so entries
    /// age out even while nothing is recorded.
    public func startTrimming() {
        queue.async { self.trimAndRepeat() }
    }

    private func trimAndRepeat() {
        do {
            try store.trim(at: Date())
        } catch {
            logger.error("couldn't trim the event log: \(Self.describe(error), privacy: .public)")
        }
        // Uptime, so a clock put back can't hold the next trim off.
        queue.asyncAfter(deadline: .now() + trimInterval) { [weak self] in self?.trimAndRepeat() }
    }

    /// Writes what's waiting. After a failure it waits for the next entry.
    private func write() {
        let batch = waiting.withLock { waiting in
            defer { waiting = Waiting() }
            return waiting
        }
        guard !batch.lines.isEmpty else { return }
        let now = Date()
        let lost = batch.lost > 0 ? EventLogFormat.line(.eventsLost(batch.lost), at: now) : ""
        do {
            try store.append(Data((lost + batch.lines.joined()).utf8), at: now)
            failing.withLock { $0 = false }
        } catch {
            waiting.withLock { $0.putBack(batch) }
            let first = failing.withLock { failing in
                defer { failing = true }
                return !failing
            }
            if first { logger.error("couldn't write the event log: \(Self.describe(error), privacy: .public)") }
        }
    }

    /// Without the description, which can hold a path.
    private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
