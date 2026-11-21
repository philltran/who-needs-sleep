import Foundation
import Testing
import WhoNeedsSleepCore

/// When a lid-closed session gets a lid-open summary, and its words in the
/// menu and the notification.
@Suite("Lid-open summary")
struct LidOpenSummaryTests {
    /// 14:32 local time, so the clock times read the same in any time zone.
    let slept = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 14, minute: 32))!

    func session(
        lasting length: TimeInterval, disarm: DisarmReason? = nil, sleptAt: Date? = nil, deskMode: Bool = false
    ) -> LidClosedSession {
        LidClosedSession(
            start: slept - 120 - length, end: slept - 120, armingReason: .agent(name: "Claude Code", pid: 48962),
            disarm: disarm.map { SessionDisarm($0, at: slept - 120, sleptAt: sleptAt ?? slept) }, batteryAtStart: 80,
            batteryAtEnd: 52, peakThermal: .fair, deskMode: deskMode)
    }

    @Test("a safety-rule disarm names the rule and the time the Mac slept")
    func batteryCap() throws {
        let summary = try #require(LidOpenSummary(session(lasting: 7200, disarm: .latched(.batteryCap(.seconds(7200))))))

        #expect(summary.menuLine == "Last lid-closed session: 2 h. Disarmed after 2 h battery cap — Mac slept at 14:32.")
        #expect(summary.notificationTitle == "Lid-closed session: 2 h")
        #expect(summary.notificationBody == "Disarmed after 2 h battery cap — Mac slept at 14:32.")
    }

    @Test("each safety rule is named in the summary", arguments: [
        (SafetyRule.batteryCap(.seconds(5400)), "Disarmed after 1 h 30 min battery cap — Mac slept at 14:32."),
        (.batteryFloor(percent: 14, floor: 15), "Disarmed at 14% battery (15% floor) — Mac slept at 14:32."),
        (.thermal(.serious), "Disarmed as the Mac was running seriously hot (thermal rule) — Mac slept at 14:32."),
        (.thermal(.critical), "Disarmed as the Mac was running critically hot (thermal rule) — Mac slept at 14:32."),
        (.hotBag(.seconds(300)), "Disarmed after 5 min warm on battery (hot bag) — Mac slept at 14:32."),
    ])
    func eachRule(rule: SafetyRule, body: String) throws {
        let summary = try #require(LidOpenSummary(session(lasting: 3600, disarm: .latched(rule))))

        #expect(summary.notificationBody == body)
    }

    @Test("with no sleep seen after the disarm, it says when the app disarmed instead")
    func noSleepSeen() throws {
        var session = session(lasting: 7200, disarm: .latched(.batteryCap(.seconds(7200))))
        session.disarm?.sleptAt = nil
        let summary = try #require(LidOpenSummary(session))

        #expect(summary.notificationBody == "Disarmed after 2 h battery cap — disarmed at 14:30.")
    }

    @Test("a session the app stopped during says the app stopped after it was last known running, and isn't notified")
    func appStopped() throws {
        var session = session(lasting: 3600)
        session.disarm = .appStopped(at: slept)
        let summary = try #require(LidOpenSummary(session))

        #expect(summary.menuLine == "Last lid-closed session: 1 h — the app stopped after 14:32.")
        #expect(summary.notificationBody == "The app stopped after 14:32.")
        #expect(!summary.notifies)
        #expect(try #require(LidOpenSummary(self.session(lasting: 3600, disarm: .noBusyAgent))).notifies)
    }

    @Test("another disarm reason is named too")
    func otherDisarm() throws {
        let summary = try #require(LidOpenSummary(session(lasting: 754, disarm: .noBusyAgent)))

        #expect(summary.menuLine == "Last lid-closed session: 12 min. Disarmed (no watched agent is busy) — Mac slept at 14:32.")
    }

    @Test("a session the lid opening ended, armed, says so")
    func stayedArmed() throws {
        let summary = try #require(LidOpenSummary(session(lasting: 4380)))

        #expect(summary.menuLine == "Last lid-closed session: 1 h 13 min. Stayed armed until the lid opened.")
        #expect(summary.notificationBody == "Stayed armed until the lid opened.")
    }

    @Test("a session of a minute or less gets no summary")
    func tooShort() {
        #expect(LidOpenSummary(session(lasting: 60, disarm: .noBusyAgent)) == nil)
        #expect(LidOpenSummary(session(lasting: 61, disarm: .noBusyAgent)) != nil)
    }

    @Test("a desk-mode session gets no summary")
    func deskMode() {
        #expect(LidOpenSummary(session(lasting: 7200, deskMode: true)) == nil)
    }
}
