import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The live snapshot adapter: reaped-children time (#42), which processes get a
/// record (#43) and the executable path of one whose file is gone (#84). These
/// read only this test process, its parent and short children it starts
/// itself: no agent, no flag.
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
        let pid = try spawn("/usr/bin/true")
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

    @Test("a process keeps its executable path and arguments when its file is deleted while it runs")
    func deletedFileKeepsPath() throws {
        try withTemporaryFolder { folder in
            let binary = folder + "/node_repl"
            try compileSleeper(at: binary)
            try withChild(binary, arguments: ["--stdio"]) { pid in
                let before = try record(of: pid)
                #expect(before.executablePath == binary)

                try FileManager.default.removeItem(atPath: binary)

                // The situation under test: macOS no longer gives the path.
                #expect(!hasKernelPath(pid))
                let after = try record(of: pid)
                #expect(after.executablePath == binary)
                #expect(after.arguments == ["--stdio"])
            }
        }
    }

    @Test("a deleted file's path stays unreadable when it was started by a relative path")
    func relativePathIsUnreadable() throws {
        try withTemporaryFolder { folder in
            // An app's bundled copy, started from inside the bundle: its
            // relative path matches Codex's pattern but doesn't show the
            // bundle that rules it out.
            let bundle = folder + "/Agent.app"
            try FileManager.default.createDirectory(atPath: bundle, withIntermediateDirectories: true)
            try compileSleeper(at: bundle + "/codex")
            try withChild("./codex", arguments: ["exec"], in: bundle) { pid in
                #expect(try record(of: pid).executablePath == bundle + "/codex")

                try FileManager.default.removeItem(atPath: bundle + "/codex")

                #expect(!hasKernelPath(pid))
                let after = try record(of: pid)
                #expect(after.executablePath == "")
                #expect(after.arguments == ["exec"])
                #expect(!WatchedAgent.codex.process.matches(after))
            }
        }
    }

    @Test("a deleted file started through a link is recorded where the link leads", arguments: [
        "bin/codex",  // a link to the file itself, with a relative target
        "current/codex",  // a link to its folder
    ])
    func linkedPathIsResolved(launchedAs: String) throws {
        try withTemporaryFolder { folder in
            let files = FileManager.default
            // An app's bundled copy, reached by a path that doesn't show the
            // bundle that rules it out as Codex.
            let bundle = folder + "/Agent.app"
            try files.createDirectory(atPath: bundle, withIntermediateDirectories: true)
            try files.createDirectory(atPath: folder + "/bin", withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: folder + "/bin/codex", withDestinationPath: "../Agent.app/./codex")
            try files.createSymbolicLink(atPath: folder + "/current", withDestinationPath: bundle)
            try compileSleeper(at: bundle + "/codex")
            try withChild(folder + "/" + launchedAs) { pid in
                #expect(try record(of: pid).executablePath == bundle + "/codex")

                // The whole app goes, so the link dangles.
                try files.removeItem(atPath: bundle)

                #expect(!hasKernelPath(pid))
                let after = try record(of: pid)
                #expect(after.executablePath == bundle + "/codex")
                #expect(!WatchedAgent.codex.process.matches(after))
            }
        }
    }

    @Test("a Claude Code session is still recognised after an update moves its link and deletes its version")
    func updatedClaudeCodeStillMatches() throws {
        try withTemporaryFolder { folder in
            let files = FileManager.default
            let versions = folder + "/.local/share/claude/versions"
            let link = folder + "/.local/bin/claude"
            try files.createDirectory(atPath: versions, withIntermediateDirectories: true)
            try files.createDirectory(atPath: folder + "/.local/bin", withIntermediateDirectories: true)
            try compileSleeper(at: versions + "/2.1.311")
            try files.createSymbolicLink(atPath: link, withDestinationPath: versions + "/2.1.311")
            try withChild(link) { pid in
                try files.copyItem(atPath: versions + "/2.1.311", toPath: versions + "/2.1.312")
                try files.removeItem(atPath: link)
                try files.createSymbolicLink(atPath: link, withDestinationPath: versions + "/2.1.312")
                try files.removeItem(atPath: versions + "/2.1.311")

                #expect(!hasKernelPath(pid))
                let after = try record(of: pid)
                #expect(after.executablePath == versions + "/2.1.312")
                #expect(WatchedAgent.claudeCode.process.matches(after))
            }
        }
    }

    @Test("a script whose interpreter was deleted is recorded as the interpreter, not the script")
    func scriptIsItsInterpreter() throws {
        try withTemporaryFolder { folder in
            let interpreter = folder + "/node"
            let script = folder + "/claude"
            try compileSleeper(at: interpreter)
            try Data("#!\(interpreter)\n".utf8).write(to: URL(fileURLWithPath: script))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
            try withChild(script) { pid in
                try FileManager.default.removeItem(atPath: interpreter)

                #expect(!hasKernelPath(pid))
                let after = try record(of: pid)
                #expect(after.executablePath == interpreter)
                #expect(after.arguments == [script])
                #expect(!WatchedAgent.claudeCode.process.matches(after))
            }
        }
    }

    @Test("a deleted file's path stays unreadable when the link it was started through now leads to itself")
    func linkLoopIsUnreadable() throws {
        try withTemporaryFolder { folder in
            let files = FileManager.default
            try files.createDirectory(atPath: folder + "/real", withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: folder + "/current", withDestinationPath: "real")
            try compileSleeper(at: folder + "/real/codex")
            try withChild(folder + "/current/codex") { pid in
                try files.removeItem(atPath: folder + "/real")
                try files.removeItem(atPath: folder + "/current")
                try files.createSymbolicLink(atPath: folder + "/current", withDestinationPath: "current")

                #expect(!hasKernelPath(pid))
                #expect(try record(of: pid).executablePath == "")
            }
        }
    }

    @Test("a deleted file's path stays unreadable when the link it was started through can't be read")
    func unreadableLinkIsUnreadable() throws {
        try withTemporaryFolder { folder in
            let files = FileManager.default
            // An app's bundled copy, reached through a link in a folder that's
            // then closed: as written, the path would match Codex's pattern.
            let bundle = folder + "/Agent.app"
            let closed = folder + "/closed"
            try files.createDirectory(atPath: bundle, withIntermediateDirectories: true)
            try files.createDirectory(atPath: closed, withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: closed + "/codex", withDestinationPath: bundle + "/codex")
            try compileSleeper(at: bundle + "/codex")
            try withChild(closed + "/codex") { pid in
                try files.removeItem(atPath: bundle)
                try #require(chmod(closed, 0) == 0)
                // Opened again on every path, so the folder can be removed.
                defer { chmod(closed, 0o700) }

                #expect(!hasKernelPath(pid))
                #expect(try record(of: pid).executablePath == "")
            }
        }
    }

    @Test("a deleted file's path stays unreadable when the link it was started through now leads to another volume")
    func linkToAnotherVolumeIsUnreadable() throws {
        try withTemporaryFolder { folder in
            let files = FileManager.default
            try files.createDirectory(atPath: folder + "/real", withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: folder + "/current", withDestinationPath: "real")
            try compileSleeper(at: folder + "/real/codex")
            try withChild(folder + "/current/codex") { pid in
                try files.removeItem(atPath: folder + "/real")
                try files.removeItem(atPath: folder + "/current")
                // No such volume, so nothing real is reached.
                try files.createSymbolicLink(
                    atPath: folder + "/current", withDestinationPath: "/Volumes/wns-\(UUID().uuidString)")

                #expect(!hasKernelPath(pid))
                #expect(try record(of: pid).executablePath == "")
            }
        }
    }

    /// The process's record in a fresh live snapshot.
    private func record(of pid: pid_t) throws -> ProcessRecord {
        try #require(try LiveSystemSnapshot.read().processes.first { $0.pid == pid })
    }

    /// Whether `proc_pidpath` can still name the process's executable.
    private func hasKernelPath(_ pid: pid_t) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
    }

    /// Runs `body` with a new folder's resolved path (`/private/var/…`, as
    /// `proc_pidpath` gives it), and removes the folder on every path.
    private func withTemporaryFolder(_ body: (String) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wns-snapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let resolved = try #require(realpath(folder.path, nil))
        defer { free(resolved) }
        try body(String(cString: resolved))
    }

    /// Compiles a program that says it's running, with one byte on its standard
    /// output, then only sleeps, for a minute at most. macOS kills a copy of
    /// one of its own binaries, such as /bin/sleep, as it starts.
    private func compileSleeper(at path: String) throws {
        let source = path + ".c"
        try Data("#include <unistd.h>\nint main(void) { write(1, \"r\", 1); return sleep(60); }\n".utf8)
            .write(to: URL(fileURLWithPath: source))
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compiler.arguments = [source, "-o", path]
        try compiler.run()
        compiler.waitUntilExit()
        try #require(compiler.terminationStatus == 0)
    }

    /// Runs `body` with a sleeper started from `path`, once it's running, and
    /// ends and reaps it on every path, including a failed expectation. A
    /// program whose file is deleted while it's still loading can die of it.
    private func withChild(
        _ path: String, arguments: [String] = [], in directory: String? = nil, _ body: (pid_t) throws -> Void
    ) throws {
        let output = Pipe()
        let pid = try spawn(
            path, arguments: arguments, in: directory, output: output.fileHandleForWriting.fileDescriptor)
        defer {
            kill(pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
        // With this end closed, a child that dies first ends the read.
        try output.fileHandleForWriting.close()
        try #require(try output.fileHandleForReading.read(upToCount: 1)?.count == 1)
        try body(pid)
    }

    /// Starts `path`, passed to the kernel as it's written, with posix_spawn.
    /// Foundation's Process reaps its children itself, so it can't leave a
    /// zombie, and it makes a relative path absolute. The child gets its own
    /// group, none of the test process's descriptors but `output`, as its
    /// standard output (parallel tests hold sockets), and every signal at its default and unblocked, as
    /// LoginShellPath does. SIGKILL and SIGSTOP can't be set, so they're left
    /// out.
    private func spawn(
        _ path: String, arguments: [String] = [], in directory: String? = nil, output: Int32? = nil
    ) throws -> pid_t {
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

        var actions: posix_spawn_file_actions_t? = nil
        try #require(posix_spawn_file_actions_init(&actions) == 0)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let directory {
            try #require(posix_spawn_file_actions_addchdir_np(&actions, directory) == 0)
        }
        if let output {
            try #require(posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0)
        }

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var envp: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attributes, &argv, &envp)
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
