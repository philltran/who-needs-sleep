import Darwin

/// A lock only one copy of the app can hold (ADR-0014).
public protocol SingleInstanceLock: Sendable {
    /// Takes the lock for the rest of the process's life.
    func acquire() throws(SingleInstanceLockError)
}

/// Why the single-instance lock wasn't taken.
public enum SingleInstanceLockError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Another copy of the app holds it.
    case heldByAnotherCopy
    /// Taking it failed for any other reason: the lock file couldn't be made
    /// or opened, or `flock` failed unexpectedly.
    case systemCallFailed(String, errno: Int32)

    public var description: String {
        switch self {
        case .heldByAnotherCopy:
            "another copy of the app holds the lock"
        case .systemCallFailed(let call, let errno):
            "\(call) failed: \(String(cString: strerror(errno))), errno \(errno)"
        }
    }
}

/// Whether the app may start, decided by the single-instance lock as the
/// very first step of startup (ADR-0014).
public enum LaunchGate: Sendable, Equatable {
    /// This is the only copy.
    case start
    /// Another copy holds the lock. This copy must touch nothing: log the
    /// error, print `alreadyRunning` to stderr and exit with
    /// `refusedExitStatus` directly, never through the quit path, which
    /// would clear the other copy's flag and journal.
    case refuse
    /// The lock couldn't be taken for another reason. The app starts as it
    /// would without the lock, logging the error: the journal and the socket
    /// live in the same folder and fail closed on their own, and the launch
    /// pass still clears a flag a crash left set.
    case startWithoutLock(SingleInstanceLockError)

    /// What a refused copy prints to stderr.
    public static let alreadyRunning = "who-needs-sleep is already running"
    /// What a refused copy exits with.
    public static let refusedExitStatus: Int32 = 1

    public init(lock: any SingleInstanceLock) {
        do {
            try lock.acquire()
            self = .start
        } catch .heldByAnotherCopy {
            self = .refuse
        } catch {
            self = .startWithoutLock(error)
        }
    }

    /// What to log, as an error. Nil when the lock was taken.
    public var logMessage: String? {
        switch self {
        case .start:
            nil
        case .refuse:
            "another copy of the app is already running; exiting without touching anything"
        case .startWithoutLock(let error):
            "can't take the single-instance lock (\(error)); starting anyway, so another copy may be running"
        }
    }
}
