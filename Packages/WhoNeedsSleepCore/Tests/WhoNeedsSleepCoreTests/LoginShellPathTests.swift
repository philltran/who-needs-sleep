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
