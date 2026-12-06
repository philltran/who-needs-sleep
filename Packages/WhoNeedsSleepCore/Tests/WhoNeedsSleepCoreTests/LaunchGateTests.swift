import Darwin
import Testing
import WhoNeedsSleepCore

/// Whether the app may start, from the single-instance lock (#73,
/// ADR-0014), with a fake lock. The real `flock` lock is
/// `FileSingleInstanceLockTests`.
@Suite("Launch gate")
struct LaunchGateTests {
    /// Answers `acquire()` as told, counting the calls.
    final class FakeLock: SingleInstanceLock, @unchecked Sendable {
        let result: Result<Void, SingleInstanceLockError>
        private(set) var acquires = 0

        init(_ result: Result<Void, SingleInstanceLockError>) {
            self.result = result
        }

        func acquire() throws(SingleInstanceLockError) {
            acquires += 1
            try result.get()
        }
    }

    @Test("with the lock acquired, the app starts and nothing is logged")
    func acquiredStarts() {
        let lock = FakeLock(.success(()))

        let gate = LaunchGate(lock: lock)

        #expect(gate == .start)
        #expect(gate.logMessage == nil)
        #expect(lock.acquires == 1)
    }

    @Test("with the lock held by another copy, the app refuses: it logs an error, says so on stderr and exits 1")
    func heldRefuses() {
        let gate = LaunchGate(lock: FakeLock(.failure(.heldByAnotherCopy)))

        #expect(gate == .refuse)
        #expect(gate.logMessage == "another copy of the app is already running; exiting without touching anything")
        #expect(LaunchGate.alreadyRunning == "who-needs-sleep is already running")
        #expect(LaunchGate.refusedExitStatus == 1)
    }

    @Test("any other lock error starts the app anyway, logging the error with its cause")
    func otherErrorStartsAndLogsCause() throws {
        let error = SingleInstanceLockError.systemCallFailed("open", errno: EACCES)

        let gate = LaunchGate(lock: FakeLock(.failure(error)))

        #expect(gate == .startWithoutLock(error))
        let message = try #require(gate.logMessage)
        #expect(
            message == "can't take the single-instance lock (open failed: Permission denied, errno 13); "
                + "starting anyway, so another copy may be running")
    }

    @Test("an unexpected flock error is a cause like any other: it starts, naming the call and the errno")
    func flockErrorStarts() {
        let gate = LaunchGate(lock: FakeLock(.failure(.systemCallFailed("flock", errno: ENOLCK))))

        #expect(gate == .startWithoutLock(.systemCallFailed("flock", errno: ENOLCK)))
        #expect(gate.logMessage?.contains("flock failed: No locks available, errno 77") == true)
    }

    @Test("the lock error's own description names the cause, for the log")
    func errorDescription() {
        #expect(SingleInstanceLockError.heldByAnotherCopy.description == "another copy of the app holds the lock")
        #expect(
            SingleInstanceLockError.systemCallFailed("mkdir", errno: ENOTDIR).description
                == "mkdir failed: Not a directory, errno 20")
    }
}
