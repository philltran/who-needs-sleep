import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The watchdog's kill decisions (#76, ADR-0003), behind faked process lookup
/// and kill: whether a hung app's kill counts as its exit at once, or leaves
/// the kill wait to relaunch it. Nothing here signals a real process.
@Suite("Watchdog kill decisions")
struct WatchdogKillTests {
    let pid: Int32 = 4242
    let appExecutable = URL(fileURLWithPath: "/Applications/WhoNeedsSleep.app/Contents/MacOS/WhoNeedsSleep")

    /// Processes with fixed executables, recording every kill sent.
    final class FakeProcesses: WatchdogProcesses, @unchecked Sendable {
        let executables: [Int32: URL]
        /// What `sigkill` answers: nil for sent, otherwise the errno.
        let killError: Int32?
        private(set) var killed: [Int32] = []

        init(executables: [Int32: URL], killError: Int32? = nil) {
            self.executables = executables
            self.killError = killError
        }

        func executable(of pid: Int32) -> URL? { executables[pid] }

        func sigkill(_ pid: Int32) -> Int32? {
            killed.append(pid)
            return killError
        }
    }

    @Test("the app is killed, and its exit is left to be seen or to the kill wait")
    func appIsKilled() {
        let processes = FakeProcesses(executables: [pid: appExecutable])

        let outcome = WatchdogRunner.kill(pid, appExecutable: appExecutable, processes: processes)

        #expect(outcome == .killed)
        #expect(!outcome.countsAsExited)
        #expect(processes.killed == [pid])
    }

    @Test("a pid that's gone isn't killed, and counts as exited")
    func goneCountsAsExited() {
        let processes = FakeProcesses(executables: [:])

        let outcome = WatchdogRunner.kill(pid, appExecutable: appExecutable, processes: processes)

        #expect(outcome == .notTheApp)
        #expect(outcome.countsAsExited)
        #expect(processes.killed.isEmpty)
    }

    @Test("a pid reused by another process isn't killed, and counts as exited")
    func reusedPIDCountsAsExited() {
        let other = URL(fileURLWithPath: "/usr/bin/some-other-tool")
        let processes = FakeProcesses(executables: [pid: other])

        let outcome = WatchdogRunner.kill(pid, appExecutable: appExecutable, processes: processes)

        #expect(outcome == .notTheApp)
        #expect(outcome.countsAsExited)
        #expect(processes.killed.isEmpty)
    }

    @Test("with no app executable known, nothing is killed")
    func noAppExecutableKillsNothing() {
        let processes = FakeProcesses(executables: [pid: appExecutable])

        let outcome = WatchdogRunner.kill(pid, appExecutable: nil, processes: processes)

        #expect(outcome == .notTheApp)
        #expect(outcome.countsAsExited)
        #expect(processes.killed.isEmpty)
    }

    @Test("a kill that fails with ESRCH found the app gone, so it counts as exited")
    func esrchCountsAsExited() {
        let processes = FakeProcesses(executables: [pid: appExecutable], killError: ESRCH)

        let outcome = WatchdogRunner.kill(pid, appExecutable: appExecutable, processes: processes)

        #expect(outcome == .alreadyGone)
        #expect(outcome.countsAsExited)
        #expect(processes.killed == [pid])
    }

    @Test("a kill that fails with any other errno waits for the kill wait", arguments: [EPERM, EINVAL, EAGAIN])
    func otherErrnoWaits(error: Int32) {
        let processes = FakeProcesses(executables: [pid: appExecutable], killError: error)

        let outcome = WatchdogRunner.kill(pid, appExecutable: appExecutable, processes: processes)

        #expect(outcome == .failed(errno: error))
        #expect(!outcome.countsAsExited)
    }
}
