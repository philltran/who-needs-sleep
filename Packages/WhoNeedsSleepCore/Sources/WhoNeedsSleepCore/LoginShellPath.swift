import Darwin
import Foundation

/// The PATH a new terminal window gets, read by asking the user's login
/// shell, interactive so its rc files run too. An app launched from Finder
/// has only the system PATH, so its own environment can't tell whether
/// `~/.local/bin` is on the user's.
///
/// It runs only when the user installs the command-line tool. The shell's
/// startup files may print anything, so the PATH is printed between markers.
/// The shell runs in its own process group, so that when time is up it can
/// be stopped with everything it started, even an interactive shell that
/// ignores SIGTERM.
public enum LoginShellPath {
    public static let marker = "_WNS_PATH_7c1f_"

    /// The PATH between the first two markers in `output`.
    public static func extract(from output: String) -> String? {
        let parts = output.components(separatedBy: marker)
        guard parts.count >= 3 else { return nil }
        return parts[1]
    }

    /// Nil when the shell can't be run, or doesn't print the PATH within
    /// `timeout`.
    public static func read(timeout: TimeInterval = 5) async -> String? {
        await read(
            shell: userShell(), arguments: ["-i", "-l", "-c", "printf '%s%s%s' \(marker) \"$PATH\" \(marker)"],
            timeout: timeout)
    }

    /// Runs `shell` with `arguments` and reads the PATH from its output. When
    /// it's done, a shell still running gets `grace` to exit. When time is
    /// up, or it doesn't exit, its group gets SIGTERM, then SIGKILL `grace`
    /// later, whether or not the shell itself has gone by then.
    package static func read(
        shell: String, arguments: [String], timeout: TimeInterval, grace: TimeInterval = 0.5
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(
                    returning: readBlocking(shell: shell, arguments: arguments, timeout: timeout, grace: grace))
            }
        }
    }

    /// `read`, on the calling thread. Blocks for up to `timeout` plus twice
    /// `grace`.
    package static func readBlocking(
        shell: String, arguments: [String], timeout: TimeInterval, grace: TimeInterval
    ) -> String? {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        let (output, input) = (ends[0], ends[1])
        defer { close(output) }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else {
            close(input)
            return nil
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            close(input)
            return nil
        }
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group, none of the app's descriptors (such as the wns
        // socket), and every signal at its default and unblocked: the app
        // ignores SIGTERM and friends for its own handlers, and the GCD
        // thread spawning this blocks most signals, both of which a child
        // would otherwise inherit. SIGKILL and SIGSTOP can't be set, so
        // they're left out, as Foundation does.
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        sigdelset(&allSignals, SIGKILL)
        sigdelset(&allSignals, SIGSTOP)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        let prepared = [
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0),
            posix_spawn_file_actions_adddup2(&actions, input, 1),
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0),
            posix_spawnattr_setflags(&attributes, Int16(flags)),
            posix_spawnattr_setpgroup(&attributes, 0),
            posix_spawnattr_setsigmask(&attributes, &noSignals),
            posix_spawnattr_setsigdefault(&attributes, &allSignals),
        ].allSatisfy { $0 == 0 }
        // Fail the read, not the install: it links anyway.
        guard prepared else {
            close(input)
            return nil
        }

        let argv = ([shell] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, shell, &actions, &attributes, argv, environ)
        close(input)
        guard spawned == 0 else { return nil }

        let (path, timedOut) = readPath(from: output, within: timeout)
        stop(pid, grace: grace, timedOut: timedOut)
        return path
    }

    /// Done at the second marker, rather than at end of output, which a
    /// background job the rc files start can hold open.
    private static func readPath(from fd: Int32, within timeout: TimeInterval) -> (path: String?, timedOut: Bool) {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return (nil, true) }
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&readable, 1, Int32(clamping: (deadline - now + 999_999) / 1_000_000))
            if ready < 0, errno == EINTR { continue }
            if ready == 0 { return (nil, true) }
            guard ready > 0 else { return (nil, false) }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return (extract(from: String(decoding: received, as: UTF8.self)), false) }
            received.append(contentsOf: buffer[..<count])
            if let path = extract(from: String(decoding: received, as: UTF8.self)) { return (path, false) }
        }
    }

    /// Reaps the shell. A shell that finished and exits within `grace` is
    /// left at that, along with anything it left running. Otherwise, or when
    /// time ran out, its whole group is stopped. SIGTERM first, then the
    /// whole `grace` for everything in the group to clean up, however soon
    /// the shell itself goes, and then SIGKILL for anything left, since
    /// something it started may ignore SIGTERM.
    private static func stop(_ pid: pid_t, grace: TimeInterval, timedOut: Bool) {
        if !timedOut, exits(pid, within: grace) { return }
        kill(-pid, SIGTERM)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(grace * 1_000_000_000)
        var reaped = false
        var status: Int32 = 0
        repeat {
            if !reaped {
                let result = waitpid(pid, &status, WNOHANG)
                reaped = result == pid || (result < 0 && errno == ECHILD)
            }
            // Nothing left in the group to wait for.
            if reaped, kill(-pid, 0) != 0, errno == ESRCH { return }
            usleep(20_000)
        } while DispatchTime.now().uptimeNanoseconds < deadline
        kill(-pid, SIGKILL)
        guard !reaped else { return }
        // Also the shell itself, in case it left its group, so the wait
        // below can't hang.
        kill(pid, SIGKILL)
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
    }

    /// Whether `pid` exited, and was reaped, within `seconds`.
    private static func exits(_ pid: pid_t, within seconds: TimeInterval) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1_000_000_000)
        var status: Int32 = 0
        repeat {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result < 0 && errno == ECHILD) { return true }
            usleep(20_000)
        } while DispatchTime.now().uptimeNanoseconds < deadline
        return false
    }

    /// The login shell from the user database, as Terminal uses.
    private static func userShell() -> String {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "/bin/zsh"
    }
}
