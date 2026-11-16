import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// Picking the PATH out of what the user's login shell printed, past
/// anything its startup files print, and never leaving a shell behind. The
/// runs use `/bin/sh` with a script, never the user's own shell setup.
@Suite("Login shell PATH")
struct LoginShellPathTests {
    let marker = LoginShellPath.marker

    @Test("the PATH between the markers, ignoring what startup files print around it")
    func extractsBetweenMarkers() {
        let output = "Last login: today\nwelcome!\n\(marker)/usr/bin:/Users/someone/.local/bin\(marker)\ngoodbye\n"

        #expect(LoginShellPath.extract(from: output) == "/usr/bin:/Users/someone/.local/bin")
    }

    @Test("an empty PATH is still a PATH")
    func emptyPath() {
        #expect(LoginShellPath.extract(from: "\(marker)\(marker)") == "")
    }

    @Test("output without both markers is no PATH", arguments: ["", "no markers", "\(LoginShellPath.marker)/usr/bin"])
    func noPath(output: String) {
        #expect(LoginShellPath.extract(from: output) == nil)
    }

    @Test("a shell that prints the markers gives the PATH")
    func readsFromAShell() async {
        let path = await LoginShellPath.read(
            shell: "/bin/sh", arguments: ["-c", "echo noise; printf '%s%s%s' \(marker) /usr/bin:/bin \(marker)"],
            timeout: 5)

        #expect(path == "/usr/bin:/bin")
    }

    @Test("a shell that exits without the markers gives no PATH, without waiting out the timeout")
    func exitsWithoutMarkers() async {
        let started = ContinuousClock.now

        let path = await LoginShellPath.read(shell: "/bin/sh", arguments: ["-c", "echo nothing"], timeout: 5)

        #expect(path == nil)
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test("when the shell dies on SIGTERM, a child of it that ignores SIGTERM still gets SIGKILL")
    func killsATermIgnoringChild() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("wns-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }

        let path = await LoginShellPath.read(
            shell: "/bin/sh",
            arguments: ["-c", "(trap '' TERM; exec sleep 30) & echo $! > '\(pidFile.path)'; wait"],
            timeout: 0.5, grace: 0.3)

        #expect(path == nil)
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        var gone = false
        for _ in 0..<20 where !gone {
            gone = kill(child, 0) != 0 && errno == ESRCH
            if !gone { try await Task.sleep(for: .milliseconds(50)) }
        }
        if !gone { kill(child, SIGKILL) }
        #expect(gone)
    }

    @Test("a child that cleans up on SIGTERM gets the whole grace to do it, though the shell went at once")
    func cooperativeChildGetsItsGrace() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("wns-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }

        let path = await LoginShellPath.read(
            shell: "/bin/sh",
            arguments: [
                "-c",
                "(trap 'sleep 0.3; echo cleaned > \"\(marker.path)\"; exit 0' TERM; while :; do sleep 0.05; done) & wait",
            ],
            timeout: 0.5, grace: 1.5)

        #expect(path == nil)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("a shell spawned from a thread that blocks SIGTERM still gets it")
    func spawnUnblocksSignals() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("wns-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let script = "trap 'echo got-term > \"\(marker.path)\"; exit 0' TERM; while :; do sleep 0.05; done"

        // Blocks SIGTERM on this thread only, as GCD's threads do, leaving
        // the tests running alongside alone.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let thread = Thread {
                var term = sigset_t()
                sigemptyset(&term)
                sigaddset(&term, SIGTERM)
                pthread_sigmask(SIG_BLOCK, &term, nil)
                _ = LoginShellPath.readBlocking(shell: "/bin/sh", arguments: ["-c", script], timeout: 0.3, grace: 1.5)
                continuation.resume()
            }
            thread.start()
        }

        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test("a shell that ignores SIGTERM is killed with everything it started, once the time is up")
    func killsTheGroupAtTimeout() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("wns-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let started = ContinuousClock.now

        // An ignored SIGTERM is inherited, so the background sleep ignores it too.
        let path = await LoginShellPath.read(
            shell: "/bin/sh", arguments: ["-c", "trap '' TERM; sleep 30 & echo $! > '\(pidFile.path)'; wait"],
            timeout: 0.5, grace: 0.3)

        #expect(path == nil)
        #expect(ContinuousClock.now - started < .seconds(2))
        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        var gone = false
        for _ in 0..<20 where !gone {
            gone = kill(child, 0) != 0 && errno == ESRCH
            if !gone { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(gone)
    }
}
