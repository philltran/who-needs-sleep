import Darwin
import Foundation
import os
import Synchronization

/// The Unix domain socket `wns` and the running app talk over: one request
/// and one answer per connection, each a line of JSON. It's separate from
/// the watchdog's XPC link (ADR-0003), and runs the other way.
public enum CLISocket {
    /// `~/Library/Application Support/who-needs-sleep/wns.sock`, next to the
    /// journal.
    public static func standardPath() -> String {
        AppSupport.directory.appendingPathComponent("wns.sock").path
    }

    /// Nil when `path` doesn't fit in a socket address.
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        // Room for the terminating NUL.
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { sunPath in
            sunPath.copyBytes(from: bytes)
        }
        return address
    }

    static func connect(_ fd: Int32, to address: sockaddr_un) -> Bool {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    /// A blocking socket that closes on exec, doesn't raise SIGPIPE and gives
    /// up on a write after `timeout`. Reads take their own deadline.
    static func configure(_ fd: Int32, timeout: TimeInterval) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let whole = timeout.rounded(.down)
        var limit = timeval(tv_sec: Int(whole), tv_usec: Int32((timeout - whole) * 1_000_000))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeLine(_ data: Data, to fd: Int32) -> Bool {
        let line = data + Data("\n".utf8)
        return line.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    /// Whether the peer has hung up, without waiting or reading anything: a
    /// peek that finds the end of the stream. Unread bytes, nothing to read
    /// yet, or an error all count as still there. A peer that has only shut
    /// down its sending side, as `nc -U` does when its input ends, reads as
    /// gone too: the two can't be told apart.
    package static func peerHasGone(_ fd: Int32) -> Bool {
        var byte: UInt8 = 0
        while true {
            let count = recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if count < 0, errno == EINTR { continue }
            return count == 0
        }
    }

    enum ReadResult {
        case line(Data)
        case timedOut
        case failed
    }

    /// Reads up to the first newline, or to the end, at most `limit` bytes,
    /// all within `timeout` however slowly the bytes come.
    static func readLine(from fd: Int32, limit: Int, within timeout: TimeInterval) -> ReadResult {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return .timedOut }
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&readable, 1, Int32(clamping: (deadline - now + 999_999) / 1_000_000))
            if ready < 0 {
                if errno == EINTR { continue }
                return .failed
            }
            if ready == 0 { return .timedOut }
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return .failed
            }
            if count == 0 { return received.isEmpty ? .failed : .line(received) }
            received.append(contentsOf: buffer[..<count])
            if let newline = received.firstIndex(of: UInt8(ascii: "\n")) {
                return .line(received[..<newline])
            }
            guard received.count <= limit else { return .failed }
        }
    }
}

/// Why the app couldn't serve `wns`.
public enum CLISocketError: Error, Sendable, Equatable {
    /// The path doesn't fit in a socket address.
    case pathTooLong
    /// The socket's directory isn't a directory this user owns.
    case unsafeDirectory
    /// Another copy of the app already answers on the socket.
    case alreadyServed
    /// Something other than a socket is at the path.
    case pathInUse
    case systemCallFailed(String, errno: Int32)
}

/// `wns`'s end: sends one request to the app's socket and reads its answer.
public struct UnixSocketEndpoint: CLIEndpoint {
    /// The longest answer read, in bytes; a longer one is broken. The
    /// session log's bounds keep the `log` answer well within it.
    public static let answerLimit = 1 << 20

    public let path: String
    public let timeout: TimeInterval

    public init(path: String = CLISocket.standardPath(), timeout: TimeInterval = 5) {
        self.path = path
        self.timeout = timeout
    }

    public func send(_ request: CLIRequest) throws(CLIEndpointError) -> CLIResponse {
        // Nothing can be listening at a path no socket can have.
        guard let address = CLISocket.address(path) else { throw .notRunning(socketPath: path) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .brokenAnswer }
        defer { close(fd) }
        CLISocket.configure(fd, timeout: timeout)
        // No socket, or one nothing listens on, is an app that isn't running.
        guard CLISocket.connect(fd, to: address) else { throw .notRunning(socketPath: path) }
        guard let data = try? JSONEncoder.cli().encode(request), CLISocket.writeLine(data, to: fd) else {
            throw .brokenAnswer
        }
        switch CLISocket.readLine(from: fd, limit: Self.answerLimit, within: timeout) {
        case .line(let line):
            guard let response = try? JSONDecoder.cli().decode(CLIResponse.self, from: line) else {
                throw .brokenAnswer
            }
            return response
        case .timedOut:
            throw .noAnswer
        case .failed:
            throw .brokenAnswer
        }
    }
}

/// The app's end of the socket. It accepts only peers running as
/// `allowedUser` (by `getpeereid`), hands each request to `handler` on the
/// main actor and writes back its answer. The directory is made 0700 and the
/// socket 0600.
///
/// Each connection is served on its own, so a slow peer can't hold up
/// another. A peer has 2 s from being accepted to send its whole request,
/// and at most 8 are served at once; more are closed unanswered. A request
/// whose peer has hung up by the time the main actor reaches it is dropped,
/// not carried out.
public final class CLISocketServer: Sendable {
    private static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "wns")
    /// A request is a few dozen bytes.
    private static let requestLimit = 64 * 1024
    private static let requestDeadline: TimeInterval = 2
    private static let connectionLimit = 8

    private struct Listening: @unchecked Sendable {
        var source: any DispatchSourceRead
        /// The socket file this server made, so `stop()` removes only that.
        var device: dev_t
        var inode: ino_t
        /// Backing off after `accept` failed, such as out of descriptors.
        var suspended = false
    }

    private let path: String
    private let allowedUser: uid_t
    private let handler: @MainActor @Sendable (CLIRequest) -> CLIResponse
    private let acceptQueue = DispatchQueue(label: "dev.who-needs-sleep.app.wns-socket")
    private let connectionQueue = DispatchQueue(
        label: "dev.who-needs-sleep.app.wns-connections", attributes: .concurrent)
    private let listening = Mutex<Listening?>(nil)
    private let connections = Mutex(0)
    /// accept(2), or a stand-in that fails in tests.
    private let accept: @Sendable (Int32) -> Int32

    public convenience init(
        path: String = CLISocket.standardPath(), allowedUser: uid_t = geteuid(),
        handler: @escaping @MainActor @Sendable (CLIRequest) -> CLIResponse
    ) {
        self.init(path: path, allowedUser: allowedUser, accept: { Darwin.accept($0, nil, nil) }, handler: handler)
    }

    package init(
        path: String, allowedUser: uid_t = geteuid(), accept: @escaping @Sendable (Int32) -> Int32,
        handler: @escaping @MainActor @Sendable (CLIRequest) -> CLIResponse
    ) {
        self.path = path
        self.allowedUser = allowedUser
        self.accept = accept
        self.handler = handler
    }

    /// Starts listening. Does nothing if already listening.
    public func start() throws(CLISocketError) {
        guard listening.withLock({ $0 == nil }) else { return }
        guard let address = CLISocket.address(path) else { throw .pathTooLong }
        try prepareDirectory()
        try removeStaleSocket(at: address)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw .systemCallFailed("socket", errno: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var bound = address
        let bindResult = withUnsafePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let error = errno
            close(fd)
            throw .systemCallFailed("bind", errno: error)
        }
        var info = stat()
        guard chmod(path, 0o600) == 0, lstat(path, &info) == 0, listen(fd, 16) == 0 else {
            let error = errno
            unlink(path)
            close(fd)
            throw .systemCallFailed("chmod, lstat or listen", errno: error)
        }
        // Readiness comes from the dispatch source; accept must never block.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptConnections(on: fd) }
        source.setCancelHandler { close(fd) }
        listening.withLock { $0 = Listening(source: source, device: info.st_dev, inode: info.st_ino) }
        source.resume()
    }

    deinit {
        // A dispatch source must never be released while suspended.
        stop()
    }

    /// Stops listening and removes the socket, unless another copy of the
    /// app has replaced it since. Safe to call more than once.
    public func stop() {
        // Cancelled and resumed under the lock that guards `suspended`, so a
        // back-off can't suspend or resume it in between.
        guard let stopped = listening.withLock({ state -> Listening? in
            guard let current = state else { return nil }
            state = nil
            current.source.cancel()
            // A suspended source delivers its cancellation only once resumed.
            if current.suspended { current.source.resume() }
            return current
        }) else { return }
        var info = stat()
        if lstat(path, &info) == 0, info.st_dev == stopped.device, info.st_ino == stopped.inode {
            unlink(path)
        }
    }

    /// Makes the socket's directory, or tightens an existing one, to 0700,
    /// and checks it's a real directory this user owns.
    private func prepareDirectory() throws(CLISocketError) {
        let directory = (path as NSString).deletingLastPathComponent
        let parent = (directory as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        if mkdir(directory, 0o700) != 0, errno != EEXIST {
            throw .systemCallFailed("mkdir", errno: errno)
        }
        var info = stat()
        guard lstat(directory, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else {
            throw .unsafeDirectory
        }
        guard chmod(directory, 0o700) == 0 else { throw .systemCallFailed("chmod", errno: errno) }
    }

    /// Removes a socket an earlier run left behind. One that still answers
    /// belongs to another copy of the app, and is left alone. A refusal is
    /// tried again shortly, as a busy app with a full backlog refuses too.
    private func removeStaleSocket(at address: sockaddr_un) throws(CLISocketError) {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw .systemCallFailed("lstat", errno: errno)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw .pathInUse }
        for attempt in 0..<2 {
            if attempt > 0 { usleep(100_000) }
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { throw .systemCallFailed("socket", errno: errno) }
            let answered = CLISocket.connect(probe, to: address)
            let error = errno
            close(probe)
            if answered { throw .alreadyServed }
            // Gone meanwhile: nothing to remove.
            if error == ENOENT { return }
            guard error == ECONNREFUSED else { throw .systemCallFailed("connect", errno: error) }
        }
        guard unlink(path) == 0 || errno == ENOENT else { throw .systemCallFailed("unlink", errno: errno) }
    }

    private func acceptConnections(on listener: Int32) {
        while true {
            let fd = accept(listener)
            guard fd >= 0 else {
                let error = errno
                switch error {
                case EAGAIN, EWOULDBLOCK:
                    return
                case EINTR, ECONNABORTED:
                    continue
                default:
                    Self.logger.error("couldn't accept a wns connection (errno \(error, privacy: .public)); pausing")
                    backOff()
                    return
                }
            }
            admit(fd)
        }
    }

    /// Stops accepting for a moment, so a failing `accept` (out of
    /// descriptors, say) doesn't spin the queue.
    ///
    /// The flag and the dispatch call change together under the lock, so
    /// `stop()` never resumes a source that isn't suspended, or misses one
    /// that is.
    private func backOff() {
        guard let source = listening.withLock({ state -> (any DispatchSourceRead)? in
            guard var current = state, !current.suspended else { return nil }
            current.source.suspend()
            current.suspended = true
            state = current
            return current.source
        }) else { return }
        acceptQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.listening.withLock { state in
                // Stopped since, which resumed it, or a later start's source.
                guard var current = state, current.suspended, current.source === source else { return }
                current.source.resume()
                current.suspended = false
                state = current
            }
        }
    }

    /// Checks the peer, then serves it on its own, within the limit.
    private func admit(_ fd: Int32) {
        CLISocket.configure(fd, timeout: Self.requestDeadline)
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else {
            // Fail closed: a peer that can't be identified is refused.
            Self.logger.error("couldn't identify a wns peer (errno \(errno, privacy: .public)); refused it")
            close(fd)
            return
        }
        guard uid == allowedUser else {
            Self.logger.error("refused a wns connection from uid \(uid, privacy: .public)")
            close(fd)
            return
        }
        let admitted = connections.withLock { count in
            guard count < Self.connectionLimit else { return false }
            count += 1
            return true
        }
        guard admitted else {
            Self.logger.error("too many wns connections at once; refused one")
            close(fd)
            return
        }
        connectionQueue.async { [self] in serve(fd) }
    }

    private func serve(_ fd: Int32) {
        guard case .line(let line) = CLISocket.readLine(
            from: fd, limit: Self.requestLimit, within: Self.requestDeadline)
        else {
            finish(fd)
            return
        }
        guard let request = try? JSONDecoder.cli().decode(CLIRequest.self, from: line) else {
            reply(.refused("the request couldn't be read"), to: fd)
            return
        }
        let handler = handler
        DispatchQueue.main.async { [self] in
            // wns gives up after 5 s and hangs up. A request it has given up
            // on isn't carried out late, so its exit 1 holds. A request from
            // a peer that hangs up from here on is still carried out.
            guard !CLISocket.peerHasGone(fd) else {
                Self.logger.error("dropped a wns request whose client had gone")
                finish(fd)
                return
            }
            let response = MainActor.assumeIsolated { handler(request) }
            connectionQueue.async { [self] in reply(response, to: fd) }
        }
    }

    private func reply(_ response: CLIResponse, to fd: Int32) {
        if let data = try? JSONEncoder.cli().encode(response), CLISocket.writeLine(data, to: fd) {
            finish(fd)
        } else {
            Self.logger.error("couldn't answer a wns request")
            finish(fd)
        }
    }

    private func finish(_ fd: Int32) {
        close(fd)
        connections.withLock { $0 -= 1 }
    }
}
