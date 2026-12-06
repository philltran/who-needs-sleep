import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The `flock` single-instance lock (#73, ADR-0014) on real files, at a
/// throwaway path in the temporary folder. Never the real app's lock file.
@Suite("Single-instance lock file", .serialized)
struct FileSingleInstanceLockTests {
    /// A fresh folder that doesn't exist yet.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "wns-lock-\(UUID().uuidString.prefix(8))"
    ).path
    var path: String { directory + "/app.lock" }

    func cleanUp() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    /// The acquire's error, or nil when it took the lock. An acquire that
    /// waits for a held lock instead of failing at once means `LOCK_NB` was
    /// lost: the run then hangs on a held lock until the test guard
    /// (`scripts/guarded-swift-test.sh`) kills it. A bounded check here
    /// can't stop that hang, since the waiting acquire keeps the lock
    /// object's mutex and every `release()` of it then waits too.
    func acquireError(_ lock: FileSingleInstanceLock) -> SingleInstanceLockError? {
        do {
            try lock.acquire()
            return nil
        } catch {
            return error
        }
    }

    /// Starts `arguments[0]` in its own process group, so killing the group
    /// takes any child of it down too. The child gets none of the test
    /// process's descriptors unless `inheriting` is set, when it inherits
    /// every one not marked close-on-exec, as the tools the app spawns do.
    /// Its standard input, output and error are `/dev/null` either way.
    func spawn(_ arguments: [String], inheriting: Bool = false) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        try #require(posix_spawn_file_actions_init(&actions) == 0)
        defer { posix_spawn_file_actions_destroy(&actions) }
        try #require(posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0)
        try #require(posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0)
        try #require(posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0) == 0)
        var attributes: posix_spawnattr_t?
        try #require(posix_spawnattr_init(&attributes) == 0)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | (inheriting ? 0 : POSIX_SPAWN_CLOEXEC_DEFAULT)
        try #require(posix_spawnattr_setflags(&attributes, Int16(flags)) == 0)
        try #require(posix_spawnattr_setpgroup(&attributes, 0) == 0)
        let argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, environ)
        try #require(status == 0, "posix_spawn \(arguments[0]) failed: \(status)")
        return pid
    }

    /// Reaps `pid`, retrying on EINTR, and returns its exit status, or nil
    /// when it didn't exit normally (a signal ended it).
    @discardableResult
    func reap(_ pid: pid_t) -> Int32? {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { return nil }
        }
        // WIFEXITED and WEXITSTATUS, which Swift doesn't import.
        guard status & 0x7F == 0 else { return nil }
        return (status >> 8) & 0xFF
    }

    /// SIGKILLs the process group, as a crash ends a process, and reaps the
    /// leader.
    func kill(group pid: pid_t) {
        _ = Darwin.kill(-pid, SIGKILL)
        reap(pid)
    }

    /// `lockf -t 0`'s exit status for the path: 0 when it took the lock at
    /// once, `EX_TEMPFAIL` (75) when another process holds it. Another
    /// process's `flock`, as a second copy of the app is.
    func lockfStatus() throws -> Int32 {
        let pid = try spawn(["/usr/bin/lockf", "-k", "-s", "-t", "0", path, "/usr/bin/true"])
        return try #require(reap(pid), "lockf didn't exit normally")
    }

    /// Whether a fresh acquire takes the lock within 2 s, releasing it
    /// again. A process spawned anywhere in the test run at the moment of a
    /// release can hold a copy of every descriptor, close-on-exec ones too,
    /// until its exec, so a release can take a moment to show. A lock that's
    /// really still held, as by a child that inherited it, stays held.
    func eventuallyAcquires() async throws -> Bool {
        for _ in 0..<100 {
            let probe = FileSingleInstanceLock(path: path)
            let error = acquireError(probe)
            probe.release()
            if error == nil { return true }
            try await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Waits up to 5 s for another process to take the lock: until a fresh
    /// acquire here reports it held.
    func waitUntilHeldElsewhere() async throws {
        for _ in 0..<100 {
            let probe = FileSingleInstanceLock(path: path)
            let error = acquireError(probe)
            probe.release()
            if error == .heldByAnotherCopy { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("the other process never took the lock")
    }

    @Test("the first acquire succeeds, making the missing folder and the lock file")
    func firstAcquireMakesFolder() throws {
        defer { cleanUp() }
        let lock = FileSingleInstanceLock(path: path)
        defer { lock.release() }

        try lock.acquire()

        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test("a folder the lock makes is private to the user (0700), as the socket's is")
    func madeFolderIsPrivate() throws {
        defer { cleanUp() }
        let lock = FileSingleInstanceLock(path: path)
        defer { lock.release() }

        try lock.acquire()

        var info = stat()
        try #require(lstat(directory, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o700)
    }

    @Test("a flock that fails for a reason other than a held lock is an error with its cause, never held")
    func flockFailureIsAnError() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        // flock isn't supported on a FIFO.
        try #require(mkfifo(path, 0o600) == 0)
        let lock = FileSingleInstanceLock(path: path)
        defer { lock.release() }

        #expect(acquireError(lock) == .systemCallFailed("flock", errno: ENOTSUP))
    }

    /// A hang here, rather than a failure, means `LOCK_NB` was lost (see
    /// `acquireError`).
    @Test("a second acquire on the same path reports held, even from the same process")
    func secondAcquireHeld() throws {
        defer { cleanUp() }
        let first = FileSingleInstanceLock(path: path)
        defer { first.release() }
        try first.acquire()

        let second = FileSingleInstanceLock(path: path)
        defer { second.release() }

        #expect(acquireError(second) == .heldByAnotherCopy)
    }

    @Test("releasing the lock lets a new acquire succeed")
    func releaseLetsNewAcquire() async throws {
        defer { cleanUp() }
        let first = FileSingleInstanceLock(path: path)
        try first.acquire()

        first.release()

        #expect(try await eventuallyAcquires())
    }

    @Test("dropping the lock's object without releasing it keeps the lock, so a deinit can't end it early")
    func droppedObjectKeepsLock() throws {
        defer { cleanUp() }
        do {
            let dropped = FileSingleInstanceLock(path: path)
            try dropped.acquire()
        }

        // Its descriptor stays open until this test process exits.
        #expect(acquireError(FileSingleInstanceLock(path: path)) == .heldByAnotherCopy)
    }

    @Test("acquiring again while holding the lock does nothing")
    func acquireAgainWhileHeld() throws {
        defer { cleanUp() }
        let lock = FileSingleInstanceLock(path: path)
        defer { lock.release() }
        try lock.acquire()

        #expect(acquireError(lock) == nil)
        #expect(acquireError(FileSingleInstanceLock(path: path)) == .heldByAnotherCopy)
    }

    @Test("a lock file that can't be opened is an error with its cause, never held")
    func unopenableIsAnError() throws {
        defer { cleanUp() }
        // A file where the folder should be: the folder can't be made.
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let blocker = directory + "/not-a-folder"
        try Data().write(to: URL(fileURLWithPath: blocker))
        let lock = FileSingleInstanceLock(path: blocker + "/app.lock")
        defer { lock.release() }

        #expect(acquireError(lock) == .systemCallFailed("open", errno: ENOTDIR))
    }

    @Test("another process can't take the lock while it's held, and can once it's released")
    func otherProcessConflicts() async throws {
        defer { cleanUp() }
        let lock = FileSingleInstanceLock(path: path)
        try lock.acquire()

        #expect(try lockfStatus() == 75)
        lock.release()
        #expect(try await eventuallyAcquires())
        #expect(try lockfStatus() == 0)
    }

    @Test("a lock another process holds is held here, and a SIGKILL of that process frees it")
    func holderKilledFreesLock() async throws {
        defer { cleanUp() }
        let holder = try spawn(["/usr/bin/lockf", "-k", path, "/bin/sleep", "60"])
        var killed = false
        defer { if !killed { kill(group: holder) } }
        try await waitUntilHeldElsewhere()

        kill(group: holder)
        killed = true

        #expect(try await eventuallyAcquires())
    }

    @Test("a process spawned while the lock is held doesn't inherit it, so it doesn't outlive the release")
    func spawnedChildDoesNotInherit() async throws {
        defer { cleanUp() }
        let lock = FileSingleInstanceLock(path: path)
        try lock.acquire()
        // Inheriting, as a tool the app spawns does: only close-on-exec
        // keeps the lock file from it.
        let child = try spawn(["/bin/sleep", "60"], inheriting: true)
        defer { kill(group: child) }

        lock.release()

        #expect(try await eventuallyAcquires())
    }
}
