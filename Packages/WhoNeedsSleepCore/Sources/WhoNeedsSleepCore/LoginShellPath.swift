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
    /// it's done, or time is up, a shell still running gets `grace` to exit;
    /// then its group gets SIGTERM, and SIGKILL `grace` later.
    package static func read(
        shell: String, arguments: [String], timeout: TimeInterval, grace: TimeInterval = 0.5
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: run(shell: shell, arguments: arguments, timeout: timeout, grace: grace))
            }
        }
    }

    /// Blocks for up to `timeout` plus twice `grace`.
    private static func run(shell: String, arguments: [String], timeout: TimeInterval, grace: TimeInterval) -> String? {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        let (output, input) = (ends[0], ends[1])
        defer { close(output) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, input, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group, and none of the app's descriptors, such as the
        // wns socket.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = ([shell] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, shell, &actions, &attributes, argv, environ)
        close(input)
        guard spawned == 0 else { return nil }

        let path = readPath(from: output, within: timeout)
        stop(pid, grace: grace)
        return path
    }

    /// Done at the second marker, rather than at end of output, which a
    /// background job the rc files start can hold open.
    private static func readPath(from fd: Int32, within timeout: TimeInterval) -> String? {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return nil }
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&readable, 1, Int32(clamping: (deadline - now + 999_999) / 1_000_000))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return extract(from: String(decoding: received, as: UTF8.self)) }
            received.append(contentsOf: buffer[..<count])
            if let path = extract(from: String(decoding: received, as: UTF8.self)) { return path }
        }
    }

    /// Reaps the shell, stopping its group first if it hasn't exited.
    private static func stop(_ pid: pid_t, grace: TimeInterval) {
        if exits(pid, within: grace) { return }
        kill(-pid, SIGTERM)
        if exits(pid, within: grace) { return }
        kill(-pid, SIGKILL)
        var status: Int32 = 0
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
