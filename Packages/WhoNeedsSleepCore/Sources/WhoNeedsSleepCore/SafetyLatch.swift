import Foundation

/// The safety latch as journaled (ADR-0013): the rule that fired with the
/// lid closed, and when, so a latch from an earlier boot can be told apart.
public struct SafetyLatch: Sendable, Equatable, Codable {
    public var rule: SafetyRule
    public var setAt: Date

    public init(rule: SafetyRule, setAt: Date) {
        self.rule = rule
        self.setAt = setAt
    }
}

/// What the safety latch holds while it's set: the rule that fired, or,
/// when the journaled latch couldn't be read, no rule to name (fail closed).
public enum HeldLatch: Sendable, Equatable {
    case rule(SafetyRule)
    case unreadable

    /// The disarm reason while it holds.
    public var reason: DisarmReason {
        switch self {
        case .rule(let rule): .latched(rule)
        case .unreadable: .safetyLatchUnreadable
        }
    }
}

/// Where the safety latch survives a crash, a watchdog relaunch and a quit
/// within the same boot.
public protocol SafetyLatchJournal: Sendable {
    /// The stored latch, or nil when there is none.
    func read() throws(JournalError) -> SafetyLatch?
    func write(_ latch: SafetyLatch) throws(JournalError)
    func clear() throws(JournalError)
}

extension SafetyLatchJournal {
    /// What the latch holds as the app launches. One set before
    /// `bootedAt` ends with the restart. One that can't be read counts as
    /// set, as does any latch when the boot time can't be read (fail
    /// closed).
    public func latchAtLaunch(bootedAt: Date?) -> HeldLatch? {
        let latch: SafetyLatch?
        do {
            latch = try read()
        } catch {
            return .unreadable
        }
        guard let latch else { return nil }
        if let bootedAt, latch.setAt < bootedAt { return nil }
        return .rule(latch.rule)
    }
}

/// The latch as a small JSON file, replaced atomically on each write.
public final class FileSafetyLatchJournal: SafetyLatchJournal {
    private let store: JSONFileStore<SafetyLatch>

    public convenience init(url: URL) {
        self.init(store: JSONFileStore(url: url))
    }

    private init(store: JSONFileStore<SafetyLatch>) {
        self.store = store
    }

    /// `~/Library/Application Support/who-needs-sleep/safety-latch.json`.
    public static func standard() -> FileSafetyLatchJournal {
        FileSafetyLatchJournal(store: .standard(named: "safety-latch.json"))
    }

    public func read() throws(JournalError) -> SafetyLatch? {
        try store.read()
    }

    public func write(_ latch: SafetyLatch) throws(JournalError) {
        try store.write(latch)
    }

    public func clear() throws(JournalError) {
        try store.clear()
    }
}
