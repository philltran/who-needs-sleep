import Foundation
import Testing
import WhoNeedsSleepCore

/// The pure session-log rules on a log as an earlier version could have
/// written it: `recordedAgain`, which reads it as if each session were
/// recorded again, and `recording`, which keeps a log's starts unique and at
/// most 50 whatever it's given. The expected logs are spelled out, not worked
/// out, so they pin what `recordedAgain` gave before it became a single pass.
@Suite("Session log normalising")
struct SessionLogNormalisingTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A complete session `index` slots after `start`, with `events` network
    /// events a second apart.
    func complete(_ index: Int, events: Int = 1) -> LidClosedSession {
        let begins = start + TimeInterval(index) * 10_000
        return LidClosedSession(
            start: begins, end: begins + 7202, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: SessionDisarm(.latched(.batteryCap(.seconds(7200))), at: begins + 7202, sleptAt: begins + 7203),
            batteryAtStart: 80, batteryAtEnd: 52, peakThermal: .fair,
            networkEvents: (0..<events).map {
                NetworkEvent(kind: $0.isMultiple(of: 2) ? .wentOffline : .cameBackOnline, at: begins + TimeInterval($0))
            },
            deskMode: false)
    }

    /// The same session as a record of the app having stopped, `after`
    /// seconds in.
    func stopped(_ index: Int, after: TimeInterval = 2) -> LidClosedSession {
        var session = complete(index)
        session.end = session.start + after
        session.disarm = .appStopped(at: session.start + after)
        return session
    }

    /// `session` with its network events capped as the session log keeps
    /// them, the first 10 and the last 90.
    func capped(_ session: LidClosedSession) -> LidClosedSession {
        var capped = session
        capped.networkEvents = Array(session.networkEvents.prefix(10) + session.networkEvents.suffix(90))
        capped.networkEventsDropped += session.networkEvents.count - 100
        return capped
    }

    // MARK: recordedAgain, characterised on earlier-version logs

    @Test("a stopped record, another session, then the complete record: the complete one, where the stopped one was")
    func stoppedThenComplete() {
        #expect([stopped(0), complete(1), complete(0)].recordedAgain == [complete(0), complete(1)])
    }

    @Test("a complete record, another session, then a stopped record: the complete one is kept")
    func completeThenStopped() {
        #expect([complete(0), complete(1), stopped(0, after: 900)].recordedAgain == [complete(0), complete(1)])
    }

    @Test("two stopped records of one session: the later, where the first was")
    func stoppedTwice() {
        #expect(
            [stopped(0), complete(1), stopped(0, after: 500)].recordedAgain == [stopped(0, after: 500), complete(1)])
    }

    @Test("two complete records of one session: the later, where the first was")
    func completeTwice() {
        var slept = complete(0)
        slept.disarm?.sleptAt = start + 7300
        #expect([complete(0), complete(1), slept, complete(2)].recordedAgain == [slept, complete(1), complete(2)])
    }

    @Test("a start three times, stopped, complete, stopped: the complete record, where the first was")
    func threeTimes() {
        #expect(
            [stopped(0), complete(1), complete(0), complete(2), stopped(0, after: 900)].recordedAgain
                == [complete(0), complete(1), complete(2)])
    }

    @Test("a session of 100 network events is kept as it is, and one of 150 keeps the first 10 and last 90")
    func networkEventsCapped() throws {
        let hundred = complete(0, events: 100)
        let more = complete(1, events: 150)

        let again = [hundred, more].recordedAgain

        #expect(again == [hundred, capped(more)])
        #expect(again.map(\.networkEventsDropped) == [0, 50])
    }

    @Test("a repeated start whose later record has more than 100 network events replaces it capped")
    func repeatedStartCapped() {
        let busy = complete(0, events: 150)
        #expect([stopped(0), complete(1), busy].recordedAgain == [capped(busy), complete(1)])
    }

    @Test("a stopped record after a complete one of more than 100 network events leaves the complete one, capped")
    func cappedSurvivesDecline() {
        let busy = complete(0, events: 150)
        #expect([busy, stopped(0)].recordedAgain == [capped(busy)])
    }

    @Test("more than 50 sessions keeps the last 50")
    func moreThanFifty() {
        let log = (0..<55).map { complete($0) }
        #expect(log.recordedAgain == Array(log.suffix(50)))
    }

    @Test("a start repeated after the first record of it was dropped from the last 50 is added as a new session")
    func repeatedAfterDropped() {
        let log = (0..<51).map { complete($0) }
        var slept = complete(0)
        slept.disarm?.sleptAt = start + 7300

        #expect((log + [slept]).recordedAgain == Array(log[2...]) + [slept])
    }

    @Test("a start repeated while still among the last 50 replaces it where it is, and the oldest drop as sessions are added")
    func repeatedWithinFiftyThenDropped() {
        let log = (0..<50).map { complete($0) }
        var slept = complete(1)
        slept.disarm?.sleptAt = start + 17_300

        let again = (log + [slept, complete(50)]).recordedAgain

        #expect(again == [slept] + Array(log[2...]) + [complete(50)])
    }

    @Test("a stopped record of a session dropped from the last 50 is added, as nothing kept has its start")
    func stoppedAfterDropped() {
        let log = (0..<51).map { complete($0) }
        #expect((log + [stopped(0)]).recordedAgain == Array(log[2...]) + [stopped(0)])
    }

    @Test("an empty log, and one already unique, capped and within 50, read the same")
    func alreadyNormal() {
        let log = (0..<50).map { complete($0, events: $0 * 2) }
        #expect([LidClosedSession]().recordedAgain == [])
        #expect(log.recordedAgain == log)
    }

    // MARK: recording, on a log whatever its shape

    /// 55 sessions, with the last two starts repeated: more than are kept,
    /// and starts that aren't unique.
    var raw: [LidClosedSession] {
        (0..<55).map { complete($0) } + [complete(53), complete(54)]
    }

    @Test("recording a session with a start already kept, into a raw log, gives unique starts and at most 50")
    func recordingReplacesIntoRaw() throws {
        var slept = complete(54)
        slept.disarm?.sleptAt = start + 547_300

        let recorded = try #require(raw.recording(slept))

        #expect(Set(recorded.map(\.start)).count == recorded.count)
        #expect(recorded.count == 50)
        #expect(recorded == (5..<54).map { complete($0) } + [slept])
    }

    @Test("recording a new session into a raw log gives unique starts and at most 50")
    func recordingAppendsIntoRaw() throws {
        let recorded = try #require(raw.recording(complete(55)))

        #expect(Set(recorded.map(\.start)).count == recorded.count)
        #expect(recorded.count == 50)
        #expect(recorded == (6...55).map { complete($0) })
    }

    @Test("a raw log's decline rules are the same as its normalised log's")
    func recordingDeclinesIntoRaw() {
        let log = [stopped(0), complete(1), complete(0)]
        var resumed = complete(0)
        resumed.disarm = nil

        #expect(log.recording(stopped(0, after: 900)) == nil)
        #expect(log.recording(resumed, resumed: true) == nil)
        #expect(log.recording(resumed) == [resumed, complete(1)])
    }
}
