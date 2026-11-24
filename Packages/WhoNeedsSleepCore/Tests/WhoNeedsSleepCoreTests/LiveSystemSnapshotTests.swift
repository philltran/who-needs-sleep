import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The live snapshot adapter: reaped-children time (#42) and which processes
/// get a record (#43). These read only this test process, its parent and
/// short children it starts itself: no agent, no flag.
@Suite("Live system snapshot")
struct LiveSystemSnapshotTests {
    @Test("this process's reaped-children time grows once a short child of its own ends and is reaped")
    func ownValueGrowsOnceChildReaped() throws {
        let before = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: getpid()))

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()

        let after = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: getpid()))
        #expect(after > before)
    }

    @Test("the value is the reaped child's elapsed time, not its CPU time")
    func valueIsElapsedTime() throws {
        let before = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: getpid()))

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["0.2"]
        try child.run()
        child.waitUntilExit()

        let after = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: getpid()))
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        let seconds = Double(after - before) * Double(timebase.numer) / Double(timebase.denom) / 1e9
        // Sleeping uses almost no CPU, so only elapsed time reaches 0.2 s.
        #expect(seconds >= 0.2)
    }

    @Test("a process whose children haven't ended reads the same value twice")
    func valueHoldsWithoutReapedChildren() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer {
            child.terminate()
            child.waitUntilExit()
        }

        let first = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: child.processIdentifier))
        usleep(50_000)
        let second = try #require(LiveSystemSnapshot.reapedChildrenElapsed(of: child.processIdentifier))
        #expect(second == first)
    }

    @Test("a process that can't be read gives nil")
    func unreadableIsNil() {
        // pid_max on macOS is 99999, so this pid never exists.
        #expect(LiveSystemSnapshot.reapedChildrenElapsed(of: 999_999) == nil)
    }

    @Test("the live snapshot fills each process's reaped-children time")
    func snapshotFillsValue() throws {
        let snapshot = try LiveSystemSnapshot.read()

        let me = try #require(snapshot.processes.first { $0.pid == getpid() })
        #expect(me.reapedChildrenElapsed != nil)
        // Another same-user process: the test runner that started this one.
        let parent = try #require(snapshot.processes.first { $0.pid == getppid() })
        #expect(parent.reapedChildrenElapsed != nil)
    }

    @Test("a zombie child (exited, not yet reaped) has no record in a live snapshot")
    func zombieChildAbsentFromSnapshot() throws {
        let pid = try spawnTrue()
        // Reap on every path, including a failed expectation. SIGKILL on a
        // zombie does nothing, and on a child still running it ends the child,
        // so the blocking wait below can't hang.
        defer {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
        try #require(awaitZombie(pid))

        let snapshot = try LiveSystemSnapshot.read()
        // The read really listed processes, so the absence below isn't vacuous.
        #expect(snapshot.processes.contains { $0.pid == getpid() })
        // Still an unreaped zombie after the read, so the absence isn't a
        // child that was reaped or vanished in the meantime.
        #expect(isUnreapedZombie(pid))
        #expect(!snapshot.processes.contains { $0.pid == pid })
    }

    /// Starts /usr/bin/true with posix_spawn. Foundation's Process reaps its
    /// children itself, so it can't leave a zombie. The child gets its own
    /// group, none of the test process's descriptors (parallel tests hold
    /// sockets), and every signal at its default and unblocked, as
    /// LoginShellPath does. SIGKILL and SIGSTOP can't be set, so they're left
    /// out.
    private func spawnTrue() throws -> pid_t {
        var attributes: posix_spawnattr_t? = nil
        try #require(posix_spawnattr_init(&attributes) == 0)
        defer { posix_spawnattr_destroy(&attributes) }

        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        var allDefault = sigset_t()
        sigfillset(&allDefault)
        sigdelset(&allDefault, SIGKILL)
        sigdelset(&allDefault, SIGSTOP)
        try #require(posix_spawnattr_setsigmask(&attributes, &emptyMask) == 0)
        try #require(posix_spawnattr_setsigdefault(&attributes, &allDefault) == 0)
        let flags = Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT)
        try #require(posix_spawnattr_setflags(&attributes, flags) == 0)

        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("true"), nil]
        defer { free(argv[0]) }
        var envp: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let status = posix_spawn(&pid, "/usr/bin/true", nil, &attributes, &argv, &envp)
        try #require(status == 0)
        return pid
    }

    /// Polls until the child has exited, without reaping it (WNOWAIT), for at
    /// most five seconds. Returns false if it never exits.
    private func awaitZombie(_ pid: pid_t) -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if isUnreapedZombie(pid) { return true }
            usleep(1_000)
        }
        return false
    }

    /// Whether `pid` has exited without being reaped (WNOWAIT leaves it in place).
    private func isUnreapedZombie(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT | WNOHANG) == 0 && info.si_pid == pid
    }
}
