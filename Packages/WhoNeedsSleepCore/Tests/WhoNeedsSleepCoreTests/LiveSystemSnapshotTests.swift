import Darwin
import Foundation
import Testing
import WhoNeedsSleepCore

/// The live snapshot adapter's reaped-children time (#42). These read only
/// this test process, its parent and short children it starts itself: no
/// agent, no flag.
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
}
