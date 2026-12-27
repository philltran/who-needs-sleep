import Foundation
import Testing
import WhoNeedsSleepCore

/// What the event log drops, by age and by size, oldest first (#85).
@Suite("Event log trimming")
struct EventLogTrimmingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86400

    /// An entry `days` before now; negative is after now. The pid names it.
    func entry(_ id: Int32, daysAgo days: Double) -> String {
        EventLogFormat.line(.launched(version: "1", build: "1", pid: id), at: now - days * day)
    }

    func trimmed(_ text: String, maxBytes: Int = 1_000_000, room: Int = 0) -> String {
        let limits = EventLogLimits(maxAge: 30 * day, maxBytes: maxBytes)
        return String(decoding: EventLogFormat.trimmed(Data(text.utf8), to: limits, room: room, at: now), as: UTF8.self)
    }

    @Test("the limits are 30 days, and 5 MB for the two files together")
    func limits() {
        #expect(EventLogLimits.app.maxAge == 30 * day)
        #expect(EventLogLimits.watchdog.maxAge == 30 * day)
        #expect(EventLogLimits.app.maxBytes + EventLogLimits.watchdog.maxBytes == 5_000_000)
    }

    @Test("entries older than 30 days go, and the rest stay as they were")
    func dropsOldEntries() {
        let kept = entry(3, daysAgo: 29.9) + entry(4, daysAgo: 0)

        #expect(trimmed(entry(1, daysAgo: 45) + entry(2, daysAgo: 30.1) + kept) == kept)
    }

    @Test("a log within both limits isn't changed")
    func withinLimits() {
        let text = entry(1, daysAgo: 20) + entry(2, daysAgo: 1)

        #expect(trimmed(text) == text)
    }

    @Test("over the size limit, the oldest entries go until three quarters of it are left")
    func dropsOldestOverSize() {
        let entries = (1...10).map { entry(Int32($0 + 10), daysAgo: Double(10 - $0)) }
        let size = entries[0].utf8.count

        #expect(trimmed(entries.joined(), maxBytes: size * 8) == entries.suffix(6).joined())
    }

    @Test("a log at the size limit makes room for what's about to be written")
    func makesRoom() {
        let entries = (1...8).map { entry(Int32($0 + 10), daysAgo: Double(8 - $0)) }
        let size = entries[0].utf8.count

        #expect(trimmed(entries.joined(), maxBytes: size * 8) == entries.joined())
        #expect(trimmed(entries.joined(), maxBytes: size * 8, room: 1) == entries.suffix(6).joined())
        #expect(trimmed(entries.joined(), maxBytes: size * 8, room: size * 5) == entries.suffix(3).joined())
    }

    @Test("a half-written last line, junk and blank lines go, and the entries around them stay")
    func dropsUnreadableLines() {
        let first = entry(1, daysAgo: 2)
        let second = entry(2, daysAgo: 1)
        var data = Data((first + "\u{0}\u{0}garbage\n\n" + second).utf8)
        data.append(contentsOf: [0xFF, 0xFE, 0x0A])
        data.append(Data("2027-01-15T07:5".utf8))

        let limits = EventLogLimits(maxAge: 30 * day, maxBytes: 1_000_000)
        #expect(EventLogFormat.trimmed(data, to: limits, room: 0, at: now) == Data((first + second).utf8))
    }

    @Test("an entry of a kind this version doesn't know is kept")
    func keepsUnknownKinds() {
        let text = "2027-01-15T07:59:00.000Z something a later version records\n"

        #expect(trimmed(text) == text)
    }

    @Test("with the clock put back, entries dated after now stay")
    func clockPutBackKeepsFutureEntries() {
        let text = entry(1, daysAgo: -400) + entry(2, daysAgo: -399) + entry(3, daysAgo: 0)

        #expect(trimmed(text) == text)
    }

    @Test("an entry dated in the future goes once a later entry has aged out, so it can't stay for good")
    func futureEntryAgesOut() {
        let kept = entry(3, daysAgo: -900) + entry(4, daysAgo: 5)

        #expect(trimmed(entry(1, daysAgo: -900) + entry(2, daysAgo: 40) + kept) == kept)
    }

    @Test("an entry just written after a quiet month stays when the clock steps back a few seconds")
    func smallStepBackKeepsNewEntry() {
        let new = entry(2, daysAgo: -5 / day)

        #expect(trimmed(entry(1, daysAgo: 31) + new) == new)
    }

    @Test("an entry written while the clock was wrongly in the past stays as long as the ones before it")
    func pastBlipStaysWithNeighbours() {
        let text = entry(1, daysAgo: 3) + entry(2, daysAgo: 20000) + entry(3, daysAgo: 2)

        #expect(trimmed(text) == text)
    }
}
