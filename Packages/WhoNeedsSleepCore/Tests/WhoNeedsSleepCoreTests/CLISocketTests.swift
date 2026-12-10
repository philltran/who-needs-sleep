import Darwin
import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// `wns` and the app over a real Unix socket, at a throwaway path with a
/// fake request handler. Never the real app's socket.
@Suite("wns socket")
struct CLISocketTests {
    /// A fresh directory that doesn't exist yet, short enough for a socket
    /// path (104 bytes).
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "wns-\(UUID().uuidString.prefix(8))"
    ).path
    var path: String { directory + "/wns.sock" }
    let answer = AppStatus(armed: true, reason: "manual override until you turn it off", override: .init(until: nil))

    init() {
        // The raw peers here write to sockets the app may have hung up on.
        signal(SIGPIPE, SIG_IGN)
    }

    func server(allowedUser: uid_t = geteuid(), handled: RequestLog = RequestLog()) -> CLISocketServer {
        let answer = answer
        return CLISocketServer(path: path, allowedUser: allowedUser) { request in
            handled.record(request)
            return .status(answer)
        }
    }

    /// Off the main actor, so the server can hand the request to it.
    func send(
        _ request: CLIRequest, to path: String? = nil, timeout: TimeInterval = 5
    ) async -> Result<CLIResponse, CLIEndpointError> {
        let endpoint = UnixSocketEndpoint(path: path ?? self.path, timeout: timeout)
        return await Self.blocking { Result { () throws(CLIEndpointError) in try endpoint.send(request) } }
    }

    func mode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o7777
    }

    func cleanUp() {
        try? FileManager.default.removeItem(atPath: directory)
    }

    @Test("a request reaches the app and its answer comes back")
    func roundTrip() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }

        #expect(await send(.arm(seconds: 7200)) == .success(.status(answer)))
        #expect(await send(.disarm) == .success(.status(answer)))
        #expect(handled.requests == [.arm(seconds: 7200), .disarm])
    }

    @Test("wns status --json works end to end over the socket")
    func commandLineOverTheSocket() async throws {
        defer { cleanUp() }
        let server = server()
        try server.start()
        defer { server.stop() }
        let endpoint = UnixSocketEndpoint(path: path)

        let outcome = await Self.blocking { WNSCommandLine.run(["status", "--json"], endpoint: endpoint) }

        #expect(outcome.exitCode == 0)
        #expect(outcome.output.contains("\"reason\" : \"manual override until you turn it off\""))
    }

    @Test("the directory is 0700 and the socket 0600, even when the directory was looser")
    func permissions() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        let server = server()
        try server.start()
        defer { server.stop() }

        #expect(mode(directory) == 0o700)
        #expect(mode(path) == 0o600)
    }

    @Test("a missing directory is created 0700")
    func createsDirectory() throws {
        defer { cleanUp() }
        let server = server()
        try server.start()
        defer { server.stop() }

        #expect(mode(directory) == 0o700)
    }

    @Test("a peer that isn't the user is dropped unanswered, and the app never sees its request")
    func otherUserRefused() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(allowedUser: geteuid() + 1, handled: handled)
        try server.start()
        defer { server.stop() }

        #expect(await send(.disarm) == .failure(.brokenAnswer))
        #expect(handled.requests == [])
    }

    @Test("with no socket, wns says the app isn't running")
    func noSocket() async {
        #expect(await send(.status) == .failure(.notRunning(socketPath: path)))
    }

    @Test("a socket an earlier run left behind, with nothing listening, says the app isn't running")
    func staleSocket() async throws {
        defer { cleanUp() }
        try Self.leaveStaleSocket(at: path, in: directory)

        #expect(FileManager.default.fileExists(atPath: path))
        #expect(await send(.status) == .failure(.notRunning(socketPath: path)))
    }

    @Test("the app replaces a socket an earlier run left behind")
    func replacesStaleSocket() async throws {
        defer { cleanUp() }
        try Self.leaveStaleSocket(at: path, in: directory)

        let server = server()
        try server.start()
        defer { server.stop() }

        #expect(await send(.status) == .success(.status(answer)))
    }

    @Test("a second app doesn't take over a socket that's still answering")
    func doesNotStealALiveSocket() async throws {
        defer { cleanUp() }
        let first = server()
        try first.start()
        defer { first.stop() }

        #expect(throws: CLISocketError.alreadyServed) { try server().start() }
        #expect(await send(.status) == .success(.status(answer)))
    }

    @Test("stopping removes the socket, so wns then says the app isn't running")
    func stopRemovesSocket() async throws {
        defer { cleanUp() }
        let server = server()
        try server.start()
        server.stop()

        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(await send(.status) == .failure(.notRunning(socketPath: path)))
    }

    @Test("a request that isn't one is refused")
    func garbageRequest() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }

        let reply = await Self.blocking { [path] in Self.rawExchange("{\"command\":\"sudo\"}\n", at: path) }

        #expect(reply == "{\"error\":\"the request couldn't be read\"}\n")
        #expect(handled.requests == [])
    }

    @Test(
        "an arm with no length, or a misspelled one, is refused and the app never sees it",
        arguments: ["{\"command\":\"arm\"}\n", "{\"command\":\"arm\",\"second\":7200}\n"])
    func armWithoutLength(line: String) async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }

        let reply = await Self.blocking { [path] in Self.rawExchange(line, at: path) }

        #expect(reply == "{\"error\":\"the request couldn't be read\"}\n")
        #expect(handled.requests == [])
    }

    @Test("a silent peer and a slow one don't hold up another request")
    func slowPeersDontStarve() async throws {
        defer { cleanUp() }
        let server = server()
        try server.start()
        defer { server.stop() }
        let silent = try #require(Self.connected(to: path))
        defer { close(silent) }
        let dripping = try #require(Self.connected(to: path))
        // The drip closes its own descriptor and stops when cancelled, so it
        // never writes to a closed one whose number a test running alongside
        // has since reused.
        let drip = Task.detached {
            defer { close(dripping) }
            for _ in 0..<10 {
                _ = write(dripping, "{", 1)
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { drip.cancel() }
        try await Task.sleep(for: .milliseconds(100))

        let started = ContinuousClock.now
        // Well under the 2 s a starved request would wait behind the silent
        // peer, with room for a busy machine.
        #expect(await send(.status, timeout: 1.5) == .success(.status(answer)))
        #expect(ContinuousClock.now - started < .milliseconds(1500))
    }

    @Test("a peer that keeps dripping bytes is cut off 2 s after it connected")
    func overallReadDeadline() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }
        let fd = try #require(Self.connected(to: path))
        defer { close(fd) }

        let started = ContinuousClock.now
        let cutOff = await Self.blocking {
            var byte: UInt8 = 0
            for _ in 0..<40 {
                guard write(fd, "{", 1) == 1 else { return true }
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                // The server closing shows as readable with nothing to read.
                if poll(&poller, 1, 200) > 0, read(fd, &byte, 1) <= 0 { return true }
            }
            return false
        }

        #expect(cutOff)
        #expect(ContinuousClock.now - started < .milliseconds(3500))
        #expect(handled.requests == [])
    }

    @Test(
        "the app reads the exact request bytes wns sends",
        arguments: [
            ("{\"command\":\"arm\",\"seconds\":7200}\n", CLIRequest.arm(seconds: 7200)),
            ("{\"command\":\"arm\",\"seconds\":null}\n", .arm(seconds: nil)),
            ("{\"command\":\"disarm\"}\n", .disarm),
            ("{\"command\":\"status\"}\n", .status),
            ("{\"command\":\"log\"}\n", .log),
        ])
    func requestBytes(line: String, request: CLIRequest) async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }

        _ = await Self.blocking { [path] in Self.rawExchange(line, at: path) }

        #expect(handled.requests == [request])
    }

    @Test("the app answers with the exact status bytes")
    func answerBytes() async throws {
        defer { cleanUp() }
        let server = CLISocketServer(path: path) { _ in
            .status(
                AppStatus(
                    armed: false, reason: "you disarmed", override: .init(until: Date(timeIntervalSince1970: 1_763_222_400)),
                    lid: .open, flagCleared: false, indicator: .warningMayNotSleep))
        }
        try server.start()
        defer { server.stop() }

        let reply = await Self.blocking { [path] in Self.rawExchange("{\"command\":\"status\"}\n", at: path) }

        #expect(
            reply
                == "{\"status\":{\"agent\":null,\"armed\":false,\"battery\":null,\"deskMode\":false,\"endsAt\":null,\"flagCleared\":false,"
                + "\"heldOffAgents\":[],\"indicator\":\"warningMayNotSleep\",\"lid\":\"open\",\"network\":null,\"override\":{\"until\":\"2025-11-15T16:00:00Z\"},"
                + "\"reason\":\"you disarmed\",\"thermal\":null,\"warnings\":[]}}\n")
    }

    @Test(
        "wns sends the exact request bytes",
        arguments: [
            (CLIRequest.arm(seconds: 7200), "{\"command\":\"arm\",\"seconds\":7200}"),
            (.arm(seconds: nil), "{\"command\":\"arm\",\"seconds\":null}"),
            (.disarm, "{\"command\":\"disarm\"}"),
            (.status, "{\"command\":\"status\"}"),
            (.log, "{\"command\":\"log\"}"),
        ])
    func sentBytes(request: CLIRequest, line: String) async throws {
        defer { cleanUp() }
        let reply = "{\"status\":{\"armed\":false,\"reason\":\"you disarmed\",\"flagCleared\":true,\"warnings\":[],"
            + "\"indicator\":\"disarmed\"}}\n"
        let received = try Self.answerOnce(at: path, in: directory, with: reply)

        #expect(await send(request) == .success(.status(AppStatus(armed: false, reason: "you disarmed"))))
        #expect(await received.value == line)
    }

    @Test("wns reads a literal status answer, every key included")
    func readsAnswerBytes() async throws {
        defer { cleanUp() }
        let reply =
            "{\"status\":{\"agent\":{\"name\":\"Claude Code\",\"pid\":48962},\"armed\":true,\"battery\":null,"
            + "\"deskMode\":true,\"endsAt\":null,\"flagCleared\":false,\"indicator\":\"starting\",\"lid\":\"closed\",\"network\":null,"
            + "\"override\":{\"until\":\"2025-11-15T16:00:00Z\"},\"reason\":\"agent-armed: Claude Code (48962)\","
            + "\"thermal\":null,\"warnings\":[\"still starting up; state not confirmed yet\"]}}\n"
        _ = try Self.answerOnce(at: path, in: directory, with: reply)

        #expect(
            await send(.status)
                == .success(
                    .status(
                        AppStatus(
                            armed: true, reason: "agent-armed: Claude Code (48962)",
                            agent: .init(name: "Claude Code", pid: 48962),
                            override: .init(until: Date(timeIntervalSince1970: 1_763_222_400)), lid: .closed,
                            deskMode: true, warnings: ["still starting up; state not confirmed yet"],
                            indicator: .starting))))
    }

    /// A lid-closed session in the log, with every field filled in.
    var loggedSession: SessionHistory.Entry {
        let start = Date(timeIntervalSince1970: 1_763_222_400)
        return SessionHistory.Entry(
            start: start, end: start + 7202, armingReason: "agent-armed: Claude Code (48962)",
            disarmReason: "on battery for 2 h with the lid closed (battery cap)", disarmedAt: start + 7202,
            sleptAt: start + 7260, appStopped: false, batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
            networkEvents: [NetworkEvent(kind: .wentOffline, at: start + 600)], deskMode: false)
    }

    @Test("the app answers log with the exact history bytes, every key included, null where unknown")
    func logAnswerBytes() async throws {
        defer { cleanUp() }
        let start = Date(timeIntervalSince1970: 1_763_222_400)
        let unknown = SessionHistory.Entry(
            start: start + 10_000, end: start + 10_300, armingReason: nil, disarmReason: nil, disarmedAt: nil,
            sleptAt: nil, appStopped: false, batteryAtStart: nil, batteryAtEnd: nil, peakThermal: nil,
            networkEvents: [], deskMode: true)
        let history = SessionHistory(sessions: [unknown, loggedSession])
        let server = CLISocketServer(path: path) { _ in .log(history) }
        try server.start()
        defer { server.stop() }

        let reply = await Self.blocking { [path] in Self.rawExchange("{\"command\":\"log\"}\n", at: path) }

        #expect(
            reply
                == "{\"log\":{\"sessions\":["
                + "{\"appStopped\":false,\"armingReason\":null,\"batteryAtEnd\":null,\"batteryAtStart\":null,"
                + "\"batteryUsed\":null,\"deskMode\":true,\"disarmReason\":null,\"disarmedAt\":null,"
                + "\"end\":\"2025-11-15T18:51:40Z\",\"networkEvents\":[],\"networkEventsDropped\":0,"
                + "\"peakThermal\":null,\"sleptAt\":null,"
                + "\"start\":\"2025-11-15T18:46:40Z\"},"
                + "{\"appStopped\":false,\"armingReason\":\"agent-armed: Claude Code (48962)\",\"batteryAtEnd\":52,"
                + "\"batteryAtStart\":80,\"batteryUsed\":28,\"deskMode\":false,"
                + "\"disarmReason\":\"on battery for 2 h with the lid closed (battery cap)\","
                + "\"disarmedAt\":\"2025-11-15T18:00:02Z\",\"end\":\"2025-11-15T18:00:02Z\","
                + "\"networkEvents\":[{\"at\":\"2025-11-15T16:10:00Z\",\"kind\":\"wentOffline\"}],"
                + "\"networkEventsDropped\":0,"
                + "\"peakThermal\":\"fair\",\"sleptAt\":\"2025-11-15T18:01:00Z\",\"start\":\"2025-11-15T16:00:00Z\"}"
                + "]}}\n")
    }

    @Test("wns reads a literal log answer, and an empty one")
    func readsLogAnswerBytes() async throws {
        defer { cleanUp() }
        let reply =
            "{\"log\":{\"sessions\":[{\"appStopped\":false,\"armingReason\":\"agent-armed: Claude Code (48962)\","
            + "\"batteryAtEnd\":52,\"batteryAtStart\":80,\"batteryUsed\":28,\"deskMode\":false,"
            + "\"disarmReason\":\"on battery for 2 h with the lid closed (battery cap)\","
            + "\"disarmedAt\":\"2025-11-15T18:00:02Z\",\"end\":\"2025-11-15T18:00:02Z\","
            + "\"networkEvents\":[{\"at\":\"2025-11-15T16:10:00Z\",\"kind\":\"wentOffline\"}],"
            + "\"peakThermal\":\"fair\",\"sleptAt\":\"2025-11-15T18:01:00Z\",\"start\":\"2025-11-15T16:00:00Z\"}]}}\n"
        _ = try Self.answerOnce(at: path, in: directory, with: reply)

        #expect(await send(.log) == .success(.log(SessionHistory(sessions: [loggedSession]))))

        cleanUp()
        _ = try Self.answerOnce(at: path, in: directory, with: "{\"log\":{\"sessions\":[]}}\n")

        #expect(await send(.log) == .success(.log(SessionHistory(sessions: []))))
    }

    @Test("wns reads a log answer's count of dropped network events, and one with none or below 0 as 0")
    func readsNetworkEventsDropped() async throws {
        defer { cleanUp() }
        let session =
            "{\"appStopped\":false,\"armingReason\":null,\"batteryAtEnd\":null,\"batteryAtStart\":null,"
            + "\"batteryUsed\":null,\"deskMode\":false,\"disarmReason\":null,\"disarmedAt\":null,"
            + "\"end\":\"2025-11-15T18:00:02Z\",\"networkEvents\":[],%@\"peakThermal\":null,\"sleptAt\":null,"
            + "\"start\":\"2025-11-15T16:00:00Z\"}"
        let reply =
            "{\"log\":{\"sessions\":[" + String(format: session, "\"networkEventsDropped\":37,") + ","
            + String(format: session, "") + "," + String(format: session, "\"networkEventsDropped\":-5,") + "]}}\n"
        _ = try Self.answerOnce(at: path, in: directory, with: reply)

        guard case .success(.log(let history)) = await send(.log) else {
            Issue.record("the log answer wasn't read")
            return
        }
        #expect(history.sessions.map(\.networkEventsDropped) == [37, 0, 0])
    }

    @Test("the largest history the app can keep comes back as a log answer, well within wns's limit")
    func largestLogAnswer() async throws {
        defer { cleanUp() }
        // More sessions than are kept, each with more network events than
        // are kept, recorded as the app records them.
        let start = Date(timeIntervalSince1970: 1_763_222_400)
        let log = (0..<(FileSessionLog.retained + 10)).reduce(into: [LidClosedSession]()) { log, index in
            let begins = start + TimeInterval(index) * 100_000
            let session = LidClosedSession(
                start: begins, end: begins + 86_399, armingReason: .agent(name: "Claude Code", pid: .max),
                disarm: SessionDisarm(
                    .latched(.batteryCap(.seconds(7200))), at: begins + 86_399, sleptAt: begins + 86_399),
                batteryAtStart: 100, batteryAtEnd: 100, peakThermal: .critical,
                networkEvents: (0..<(FileSessionLog.retainedNetworkEvents * 3)).map {
                    NetworkEvent(kind: .cameBackOnline, at: begins + TimeInterval($0))
                },
                deskMode: true)
            log = log.recording(session) ?? log
        }
        var history = SessionHistory(log)
        // Reasons far longer than any the app words.
        for index in history.sessions.indices {
            history.sessions[index].armingReason = String(repeating: "a", count: 300)
            history.sessions[index].disarmReason = String(repeating: "d", count: 300)
        }
        #expect(history.sessions.count == FileSessionLog.retained)
        #expect(history.sessions.allSatisfy { $0.networkEvents.count == FileSessionLog.retainedNetworkEvents })
        #expect(history.sessions.allSatisfy { $0.networkEventsDropped == FileSessionLog.retainedNetworkEvents * 2 })
        let server = CLISocketServer(path: path) { [history] _ in .log(history) }
        try server.start()
        defer { server.stop() }

        #expect(await send(.log) == .success(.log(history)))
        let reply = await Self.blocking { [path] in Self.rawExchange("{\"command\":\"log\"}\n", at: path) }
        let size = try #require(reply?.utf8.count)
        #expect(size < UnixSocketEndpoint.answerLimit / 2)
    }

    @Test(
        "a log answer missing a session's appStopped, deskMode or networkEvents is refused as broken, not read with defaults",
        arguments: ["appStopped", "deskMode", "networkEvents"])
    func logAnswerMissingKeyRefused(missing: String) async throws {
        defer { cleanUp() }
        let fields = [
            "\"appStopped\":false", "\"armingReason\":null", "\"batteryAtEnd\":null", "\"batteryAtStart\":null",
            "\"batteryUsed\":null", "\"deskMode\":false", "\"disarmReason\":null", "\"disarmedAt\":null",
            "\"end\":\"2025-11-15T18:00:02Z\"", "\"networkEvents\":[]", "\"peakThermal\":null", "\"sleptAt\":null",
            "\"start\":\"2025-11-15T16:00:00Z\"",
        ]
        let kept = fields.filter { !$0.hasPrefix("\"\(missing)\"") }
        #expect(kept.count == fields.count - 1)
        let reply = "{\"log\":{\"sessions\":[{" + kept.joined(separator: ",") + "}]}}\n"
        _ = try Self.answerOnce(at: path, in: directory, with: reply)

        #expect(await send(.log) == .failure(.brokenAnswer))
    }

    @Test("a status answer with no indicator is refused as broken, not read as disarmed")
    func missingIndicatorRefused() async throws {
        defer { cleanUp() }
        let reply = "{\"status\":{\"armed\":false,\"reason\":\"you disarmed\",\"flagCleared\":true,\"warnings\":[]}}\n"
        _ = try Self.answerOnce(at: path, in: directory, with: reply)

        #expect(await send(.status) == .failure(.brokenAnswer))
    }

    @Test("a refusal reads as one")
    func readsRefusal() async throws {
        defer { cleanUp() }
        _ = try Self.answerOnce(at: path, in: directory, with: "{\"error\":\"no\"}\n")

        #expect(await send(.status) == .success(.refused("no")))
    }

    @Test("after accept fails, the app pauses and then serves the waiting request")
    func acceptFailureBacksOff() async throws {
        defer { cleanUp() }
        let failures = Mutex(1)
        let server = CLISocketServer(
            path: path,
            accept: { fd in
                let fail = failures.withLock { left in
                    defer { left = max(0, left - 1) }
                    return left > 0
                }
                guard !fail else {
                    errno = EMFILE
                    return -1
                }
                return Darwin.accept(fd, nil, nil)
            }
        ) { [answer] _ in .status(answer) }
        try server.start()
        defer { server.stop() }

        #expect(await send(.status, timeout: 3) == .success(.status(answer)))
        #expect(failures.withLock { $0 } == 0)
    }

    @Test("stopping while paused after a failed accept is safe, and nothing resumes afterwards", arguments: 0..<10)
    func stopWhileBackingOff(round: Int) async throws {
        defer { cleanUp() }
        let failed = Mutex(false)
        let server = CLISocketServer(
            path: path,
            accept: { _ in
                failed.withLock { $0 = true }
                errno = EMFILE
                return -1
            }
        ) { _ in .refused("") }
        try server.start()
        let fd = try #require(Self.connected(to: path))
        defer { close(fd) }
        while !failed.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        // Anywhere in or around the pause, varying by round.
        try await Task.sleep(for: .milliseconds(round * 7))

        server.stop()
        try await Task.sleep(for: .milliseconds(600))

        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test("a peer whose other end is closed reads as gone")
    func closedPeerHasGone() throws {
        let (mine, theirs) = try Self.socketPair()
        defer { close(mine) }
        close(theirs)

        #expect(CLISocket.peerHasGone(mine))
    }

    @Test("a peer that's still open, with nothing to read, reads as present")
    func silentPeerIsPresent() throws {
        let (mine, theirs) = try Self.socketPair()
        defer { close(mine); close(theirs) }

        #expect(!CLISocket.peerHasGone(mine))
    }

    @Test("a peer that's still open, with unread bytes waiting, reads as present, and the bytes stay unread")
    func peerWithBytesIsPresent() throws {
        let (mine, theirs) = try Self.socketPair()
        defer { close(mine); close(theirs) }
        try #require(write(theirs, "{", 1) == 1)

        #expect(!CLISocket.peerHasGone(mine))
        // Without waiting, so a byte the check swallowed fails here at once.
        var byte: UInt8 = 0
        #expect(recv(mine, &byte, 1, MSG_DONTWAIT) == 1 && byte == UInt8(ascii: "{"))
    }

    @Test("requests whose wns gave up before the app reached them are dropped, never carried out, and free their places")
    func lateRequestDropped() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }
        let release = try #require(await Self.holdMain())
        defer { release.signal() }

        // More than the 8 the app serves at once, all given up on in the
        // same hold. The ones past the 8 are turned away unanswered.
        let late = await withTaskGroup(of: Result<CLIResponse, CLIEndpointError>.self) { group in
            for _ in 0..<10 { group.addTask { await send(.arm(seconds: 7200), timeout: 0.3) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        release.signal()

        #expect(late.filter { $0 == .failure(.noAnswer) }.count == 8)
        #expect(late.filter { $0 == .failure(.brokenAnswer) }.count == 2)
        // A place is taken when a connection is accepted, and a dropped
        // request gives its own back on the main queue. That runs in order,
        // so once this block has run, the server has reached every request
        // it read during the hold. One it read later, on a busy machine,
        // gets up to 2 s more.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        var status = await send(.status)
        var tries = 0
        while status == .failure(.brokenAnswer), tries < 20 {
            tries += 1
            try await Task.sleep(for: .milliseconds(100))
            status = await send(.status)
        }
        #expect(status == .success(.status(answer)))
        #expect(handled.requests == [.status])
    }

    @Test("a peer that shuts down its sending side, as nc -U does when its input ends, reads as gone: dropped unanswered")
    func halfClosedPeerDropped() async throws {
        defer { cleanUp() }
        let handled = RequestLog()
        let server = server(handled: handled)
        try server.start()
        defer { server.stop() }
        let release = try #require(await Self.holdMain())
        defer { release.signal() }

        // Shut down before the main queue reaches the request, whatever the
        // timing.
        let fd = try #require(Self.connected(to: path))
        defer { close(fd) }
        let line = "{\"command\":\"status\"}\n"
        try #require(line.withCString { write(fd, $0, strlen($0)) } == line.utf8.count)
        try #require(shutdown(fd, SHUT_WR) == 0)
        release.signal()

        let reply = await Self.blocking { Self.readToEnd(fd, within: 3) }

        #expect(reply == "")
        #expect(handled.requests == [])
    }

    @Test("a path too long for a socket is refused at start")
    func pathTooLong() {
        let server = CLISocketServer(path: directory + "/" + String(repeating: "x", count: 104)) { _ in .refused("") }

        #expect(throws: CLISocketError.pathTooLong) { try server.start() }
    }

    static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            for (index, byte) in path.utf8.enumerated() { bytes[index] = byte }
        }
        return address
    }

    /// What an app that crashed leaves: a socket file nothing listens on.
    static func leaveStaleSocket(at path: String, in directory: String) throws {
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
    }

    /// Holds the main queue, where the server hands requests over, until the
    /// returned semaphore is signalled, and for no more than 5 s whatever
    /// happens. Nil if the hold didn't start within 5 s.
    static func holdMain() async -> DispatchSemaphore? {
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            held.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        guard await blocking({ held.wait(timeout: .now() + 5) == .success }) else {
            release.signal()
            return nil
        }
        return release
    }

    /// Everything `fd` reads up to its end, or nil if the end doesn't come
    /// within `timeout`.
    static func readToEnd(_ fd: Int32, within timeout: TimeInterval) -> String? {
        let deadline = Date.now + timeout
        var received = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            var readable = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&readable, 1, Int32(left * 1000) + 1) > 0 else { return nil }
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { return count == 0 ? String(decoding: received, as: UTF8.self) : nil }
            received += buffer[..<count]
        }
    }

    /// Two connected Unix stream sockets, neither raising SIGPIPE.
    static func socketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        var on: Int32 = 1
        for fd in fds {
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        return (fds[0], fds[1])
    }

    /// A socket connected to `path`, or nil.
    static func connected(to path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        // A write after the app hangs up must fail, not kill the test run.
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = address(path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// A stand-in app that takes one connection, hands back the request line
    /// it read, and answers `reply` as is.
    static func answerOnce(at path: String, in directory: String, with reply: String) throws -> Task<String, Never> {
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(listener, 1) == 0)
        return Task { await blocking {
            defer { close(listener) }
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return "" }
            defer { close(fd) }
            var received = [UInt8]()
            var byte: UInt8 = 0
            while read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") { received.append(byte) }
            _ = reply.withCString { write(fd, $0, strlen($0)) }
            return String(decoding: received, as: UTF8.self)
        } }
    }

    /// Runs blocking socket calls on a GCD thread, never tying up a thread
    /// of the Swift concurrency pool that tests running alongside need.
    static func blocking<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: work()) }
        }
    }

    /// Writes `request` as is and reads the reply to EOF.
    static func rawExchange(_ request: String, at path: String) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = address(path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }
        _ = request.withCString { write(fd, $0, strlen($0)) }
        var reply = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            reply += buffer[..<count]
        }
        return String(decoding: reply, as: UTF8.self)
    }
}

/// The requests a fake app handled.
final class RequestLog: Sendable {
    private let log = Mutex<[CLIRequest]>([])

    var requests: [CLIRequest] { log.withLock { $0 } }

    func record(_ request: CLIRequest) {
        log.withLock { $0.append(request) }
    }
}
