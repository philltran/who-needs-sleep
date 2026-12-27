import Dispatch
import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Recording to the event log never waits for the disk (#85): a write that
/// fails or blocks is the log's own problem.
@Suite("Event log")
struct EventLogTests {
    /// A store whose writes can fail, or block until `unblock()`.
    final class FakeStore: EventLogStore {
        struct Failed: Error {}
        private struct State {
            var text = ""
            var failing = false
            var trims = 0
        }
        private let state = Mutex(State())
        private let gate: DispatchSemaphore?
        let writeStarted = DispatchSemaphore(value: 0)
        let trimmed = DispatchSemaphore(value: 0)

        init(blocked: Bool = false, failing: Bool = false) {
            gate = blocked ? DispatchSemaphore(value: 0) : nil
            state.withLock { $0.failing = failing }
        }

        var lines: [String] { state.withLock { $0.text.split(separator: "\n").map(String.init) } }
        var trims: Int { state.withLock { $0.trims } }
        func setFailing(_ failing: Bool) { state.withLock { $0.failing = failing } }
        func unblock() { gate?.signal() }

        func append(_ lines: Data, at now: Date) throws {
            writeStarted.signal()
            if let gate {
                gate.wait()
                gate.signal()
            }
            try state.withLock {
                if $0.failing { throw Failed() }
                $0.text += String(decoding: lines, as: UTF8.self)
            }
        }

        func trim(at now: Date) throws {
            state.withLock { $0.trims += 1 }
            trimmed.signal()
        }
    }

    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func event(_ id: Int) -> LogEvent { .launched(version: "1", build: "1", pid: Int32(id)) }

    func line(_ id: Int) -> String { String(EventLogFormat.line(event(id), at: start + Double(id)).dropLast()) }

    func record(_ ids: ClosedRange<Int>, in log: EventLog) {
        for id in ids { log.record(event(id), at: start + Double(id)) }
    }

    @Test("entries are written in the order they were recorded, with the time they were recorded")
    func writesInOrder() {
        let store = FakeStore()
        let log = EventLog(store: store, subsystem: "test")

        record(1...50, in: log)

        #expect(log.flush(within: 5))
        #expect(store.lines == (1...50).map(line))
    }

    @Test("recording doesn't wait for a write that's stuck")
    func recordingNeverWaits() {
        let store = FakeStore(blocked: true)
        defer { store.unblock() }
        let log = EventLog(store: store, subsystem: "test")
        record(1...1, in: log)
        #expect(store.writeStarted.wait(timeout: .now() + 5) == .success)

        let clock = ContinuousClock()
        let took = clock.measure { record(2...2000, in: log) }

        #expect(took < .seconds(2))
        #expect(store.lines.isEmpty)
    }

    @Test("a flush gives up at its limit when the write is stuck, so quitting always ends")
    func flushEnds() {
        let store = FakeStore(blocked: true)
        defer { store.unblock() }
        let log = EventLog(store: store, subsystem: "test")
        record(1...1, in: log)

        let clock = ContinuousClock()
        let took = clock.measure { #expect(!log.flush(within: 0.2)) }

        #expect(took >= .milliseconds(200))
        #expect(took < .seconds(5))
    }

    @Test("entries whose write failed are written with the next one, once each and in order")
    func failedWriteIsRetried() {
        let store = FakeStore(failing: true)
        let log = EventLog(store: store, subsystem: "test")
        record(1...3, in: log)
        #expect(!log.flush(within: 5))
        #expect(store.lines.isEmpty)

        store.setFailing(false)
        record(4...4, in: log)

        #expect(log.flush(within: 5))
        #expect(store.lines == (1...4).map(line))
    }

    @Test("while nothing can be written only the newest entries wait, and the log then says how many were lost")
    func waitingEntriesAreBounded() {
        let store = FakeStore(failing: true)
        let log = EventLog(store: store, subsystem: "test")
        let limit = EventLog.waitingLimit
        record(1...limit + 25, in: log)
        #expect(!log.flush(within: 5))

        store.setFailing(false)
        #expect(log.flush(within: 5))

        #expect(store.lines.count == limit + 1)
        #expect(store.lines.first?.hasSuffix(" 25 events couldn't be recorded") == true)
        #expect(Array(store.lines.dropFirst()) == (26...limit + 25).map(line))
    }

    @Test("entries lost while a write was stuck are counted too")
    func boundedWhileBlocked() {
        let store = FakeStore(blocked: true)
        let log = EventLog(store: store, subsystem: "test")
        record(1...1, in: log)
        #expect(store.writeStarted.wait(timeout: .now() + 5) == .success)
        record(2...EventLog.waitingLimit + 11, in: log)

        store.unblock()

        #expect(log.flush(within: 5))
        #expect(store.lines.first == line(1))
        #expect(store.lines.dropFirst().first?.hasSuffix(" 10 events couldn't be recorded") == true)
        #expect(store.lines.last == line(EventLog.waitingLimit + 11))
    }

    @Test("nothing touches the disk before the first entry or the first trim")
    func inertUntilUsed() {
        let store = FakeStore()
        let log = EventLog(store: store, subsystem: "test")

        // Runs whatever the log had queued.
        #expect(log.flush(within: 5))
        #expect(store.lines.isEmpty)
        #expect(store.trims == 0)
    }

    @Test("the log is trimmed when the app starts and again on a schedule, with nothing recorded")
    func trimsOnSchedule() {
        let store = FakeStore()
        let log = EventLog(store: store, subsystem: "test", trimInterval: 0.05)

        log.startTrimming()

        for _ in 1...3 { #expect(store.trimmed.wait(timeout: .now() + 5) == .success) }
        withExtendedLifetime(log) {}
    }
}
