import Dispatch
import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Where the reads of the watchdog's registration (#86) and of the running
/// processes (#92) run: on a thread of their own, so one that stalls holds up
/// nothing else.
@Suite("Reader with its own queue")
struct OwnQueueReaderTests {
    let enabled = WatchdogReading(registration: .enabled, bundled: .cdhash("5f1c0e2a"))

    @Test("a reading comes back on the main actor with when it finished")
    func finishes() async {
        let before = UptimeClock.now()
        let reader = OwnQueueReader(name: "test") { [enabled] in enabled }

        let (reading, finishedAt) = await withCheckedContinuation { done in
            reader.start { reading, finishedAt in
                MainActor.assertIsolated()
                done.resume(returning: (reading, finishedAt))
            }
        }

        #expect(reading == enabled)
        #expect(finishedAt >= before && finishedAt <= UptimeClock.now())
    }

    /// More stalled reads than the shared pool has threads. The app only
    /// ever has one, but even that would take a thread from the pool.
    @Test("stalled reads hold no thread of the pool that async work shares, and starting one never waits")
    func stalledReadsStarveNothing() {
        let release = DispatchSemaphore(value: 0)
        let count = ProcessInfo.processInfo.activeProcessorCount * 2
        let started = DispatchSemaphore(value: 0)
        let readers = (0..<count).map { _ in
            OwnQueueReader(name: "test") { [enabled] in
                started.signal()
                release.wait()
                return enabled
            }
        }
        defer { for _ in readers { release.signal() } }

        for reader in readers { reader.start { _, _ in } }
        // One deadline for them all, so the test ends soon when they starve.
        let deadline = DispatchTime.now() + 10
        #expect(readers.allSatisfy { _ in started.wait(timeout: deadline) == .success })

        let ran = DispatchSemaphore(value: 0)
        Task.detached { ran.signal() }
        #expect(ran.wait(timeout: .now() + 10) == .success)
    }
}
