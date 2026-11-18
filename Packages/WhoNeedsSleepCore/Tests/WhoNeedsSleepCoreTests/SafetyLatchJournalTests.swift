import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// The journaled safety latch (ADR-0013): on disk in a scratch directory per
/// test, and what launch makes of it.
@Suite("Safety latch journal")
struct SafetyLatchJournalTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SafetyLatchJournalTests-\(UUID().uuidString)", isDirectory: true)
    var journal: FileSafetyLatchJournal { FileSafetyLatchJournal(url: directory.appendingPathComponent("safety-latch.json")) }
    let setAt = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("each latching rule round-trips, creating the directory", arguments: [
        SafetyRule.batteryCap(.seconds(7200)), .batteryFloor(percent: 14, floor: 15), .thermal(.serious),
        .thermal(.critical), .hotBag(.seconds(300)),
    ])
    func roundTrip(rule: SafetyRule) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let latch = SafetyLatch(rule: rule, setAt: setAt)

        try journal.write(latch)

        #expect(try journal.read() == latch)
    }

    @Test("each latching rule is written in its stored form", arguments: [
        (SafetyRule.batteryCap(.seconds(7200)), #"{"batteryCap":{"seconds":7200}}"#),
        (.batteryFloor(percent: 14, floor: 15), #"{"batteryFloor":{"percent":14,"floor":15}}"#),
        (.thermal(.serious), #"{"thermal":{"_0":"serious"}}"#),
        (.thermal(.critical), #"{"thermal":{"_0":"critical"}}"#),
        (.hotBag(.seconds(300)), #"{"hotBag":{"seconds":300}}"#),
    ])
    func storedForm(rule: SafetyRule, stored: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try journal.write(SafetyLatch(rule: rule, setAt: setAt))

        let written = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("safety-latch.json")))
                as? NSDictionary)
        let expected = try #require(
            JSONSerialization.jsonObject(with: Data(#"{"rule":\#(stored),"setAt":821692800}"#.utf8)) as? NSDictionary)
        #expect(written == expected)
    }

    @Test("valid JSON that doesn't hold one latching rule can't be read, so the latch holds as unreadable", arguments: [
        #"{"rule":{"foo":{}},"setAt":821692800}"#,
        #"{"rule":{"powerUnreadable":{}},"setAt":821692800}"#,
        #"{"rule":{"latched":{"_0":{"thermal":{"_0":"critical"}}}},"setAt":821692800}"#,
        #"{"rule":{"thermal":{"_0":"lukewarm"}},"setAt":821692800}"#,
        #"{"rule":{"thermal":{"_0":"critical"},"hotBag":{"seconds":300}},"setAt":821692800}"#,
        #"{"rule":{},"setAt":821692800}"#,
        #"{"setAt":821692800}"#,
    ])
    func notALatchingRule(json: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: directory.appendingPathComponent("safety-latch.json"))

        #expect(throws: JournalError.unreadable) { try journal.read() }
        #expect(journal.latchAtLaunch(bootedAt: setAt - 3600) == .unreadable)
    }

    @Test("no file reads as no latch")
    func missingIsEmpty() throws {
        #expect(try journal.read() == nil)
    }

    @Test("clearing removes the latch, and clearing again is fine")
    func clear() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try journal.write(SafetyLatch(rule: .thermal(.critical), setAt: setAt))

        try journal.clear()
        try journal.clear()

        #expect(try journal.read() == nil)
    }

    @Test("a file that isn't a latch can't be read")
    func corruptIsUnreadable() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("safety-latch.json"))

        #expect(throws: JournalError.unreadable) { try journal.read() }
    }

    // MARK: At launch

    @Test("a latch set in this boot holds at launch")
    func latchFromThisBootHolds() {
        let journal = FakeSafetyLatchJournal(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: setAt))

        #expect(journal.latchAtLaunch(bootedAt: setAt - 3600) == .rule(.hotBag(.seconds(300))))
    }

    @Test("a latch from an earlier boot is cleared: a restart ends it")
    func latchFromEarlierBootEnds() {
        let journal = FakeSafetyLatchJournal(SafetyLatch(rule: .hotBag(.seconds(300)), setAt: setAt))

        #expect(journal.latchAtLaunch(bootedAt: setAt + 60) == nil)
    }

    @Test("with no boot time to compare, a latch holds (fail closed)")
    func unreadableBootTimeHolds() {
        let journal = FakeSafetyLatchJournal(SafetyLatch(rule: .thermal(.serious), setAt: setAt))

        #expect(journal.latchAtLaunch(bootedAt: nil) == .rule(.thermal(.serious)))
    }

    @Test("a latch that can't be read counts as set")
    func unreadableLatchHolds() {
        let journal = FakeSafetyLatchJournal(nil)
        journal.unreadable = true

        let latch = journal.latchAtLaunch(bootedAt: setAt)

        #expect(latch == .unreadable)
        #expect(latch?.reason == .safetyLatchUnreadable)
        #expect(latch?.reason.isFailure == true)
        #expect(latch?.reason.description == "can't read the safety latch, until the lid opens")
    }

    @Test("no latch stored, none holds")
    func noLatch() {
        #expect(FakeSafetyLatchJournal(nil).latchAtLaunch(bootedAt: setAt) == nil)
    }
}

/// A latch journal in memory.
final class FakeSafetyLatchJournal: SafetyLatchJournal {
    private struct Stored {
        var latch: SafetyLatch?
        var unreadable = false
        var failsWrite = false
        var failsClear = false
        var writes = 0
        var clears = 0
    }

    private let stored: Mutex<Stored>

    init(_ latch: SafetyLatch? = nil) {
        stored = Mutex(Stored(latch: latch))
    }

    var latch: SafetyLatch? { stored.withLock { $0.latch } }

    /// Leaves a latch behind, as an earlier run would.
    func preload(_ latch: SafetyLatch) {
        stored.withLock { $0.latch = latch }
    }
    var writes: Int { stored.withLock { $0.writes } }
    var clears: Int { stored.withLock { $0.clears } }

    var unreadable: Bool {
        get { stored.withLock { $0.unreadable } }
        set { stored.withLock { $0.unreadable = newValue } }
    }

    var failsWrite: Bool {
        get { stored.withLock { $0.failsWrite } }
        set { stored.withLock { $0.failsWrite = newValue } }
    }

    var failsClear: Bool {
        get { stored.withLock { $0.failsClear } }
        set { stored.withLock { $0.failsClear = newValue } }
    }

    func read() throws(JournalError) -> SafetyLatch? {
        let (latch, unreadable) = stored.withLock { ($0.latch, $0.unreadable) }
        if unreadable { throw .unreadable }
        return latch
    }

    func write(_ latch: SafetyLatch) throws(JournalError) {
        let written = stored.withLock { stored in
            stored.writes += 1
            guard !stored.failsWrite else { return false }
            stored.latch = latch
            stored.unreadable = false
            return true
        }
        if !written { throw .unwritable }
    }

    func clear() throws(JournalError) {
        let cleared = stored.withLock { stored in
            stored.clears += 1
            guard !stored.failsClear else { return false }
            stored.latch = nil
            stored.unreadable = false
            return true
        }
        if !cleared { throw .unwritable }
    }
}
