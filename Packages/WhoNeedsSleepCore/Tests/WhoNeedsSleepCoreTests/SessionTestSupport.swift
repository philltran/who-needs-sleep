import Foundation
import Synchronization
import WhoNeedsSleepCore

extension SessionLog {
    /// Adds a finished session the run followed from its start, as the tests
    /// that aren't about resuming record one.
    @discardableResult
    func record(_ session: LidClosedSession) throws(JournalError) -> Bool {
        try record(session, resumed: false)
    }
}

/// A session log in memory.
final class FakeSessionLog: SessionLog {
    private let stored = Mutex<[LidClosedSession]>([])

    var sessions: [LidClosedSession] { stored.withLock { $0 } }

    func read() throws(JournalError) -> [LidClosedSession] {
        sessions
    }

    func record(_ session: LidClosedSession, resumed: Bool) throws(JournalError) -> Bool {
        stored.withLock { sessions in
            guard let recorded = sessions.recording(session, resumed: resumed) else { return false }
            sessions = recorded
            return true
        }
    }
}

/// An open-session journal in memory.
final class FakeOpenSessionJournal: OpenSessionJournal {
    private struct Stored {
        var session: OpenSession?
        var unreadable = false
        var failsWrite = false
        var failsClear = false
        var writes = 0
    }

    private let stored: Mutex<Stored>

    init(_ session: OpenSession? = nil) {
        stored = Mutex(Stored(session: session))
    }

    var session: OpenSession? { stored.withLock { $0.session } }

    /// Leaves a session behind, as an earlier run would.
    func preload(_ session: OpenSession) {
        stored.withLock { $0.session = session }
    }
    var writes: Int { stored.withLock { $0.writes } }

    var unreadable: Bool {
        get { stored.withLock { $0.unreadable } }
        set { stored.withLock { $0.unreadable = newValue } }
    }

    var failsWrite: Bool {
        get { stored.withLock { $0.failsWrite } }
        set { stored.withLock { $0.failsWrite = newValue } }
    }

    func read() throws(JournalError) -> OpenSession? {
        let (session, unreadable) = stored.withLock { ($0.session, $0.unreadable) }
        if unreadable { throw .unreadable }
        return session
    }

    func write(_ session: OpenSession) throws(JournalError) {
        let written = stored.withLock { stored in
            stored.writes += 1
            guard !stored.failsWrite else { return false }
            stored.session = session
            stored.unreadable = false
            return true
        }
        if !written { throw .unwritable }
    }

    var failsClear: Bool {
        get { stored.withLock { $0.failsClear } }
        set { stored.withLock { $0.failsClear = newValue } }
    }

    func clear() throws(JournalError) {
        let cleared = stored.withLock { stored in
            guard !stored.failsClear else { return false }
            stored.session = nil
            stored.unreadable = false
            return true
        }
        if !cleared { throw .unwritable }
    }
}
