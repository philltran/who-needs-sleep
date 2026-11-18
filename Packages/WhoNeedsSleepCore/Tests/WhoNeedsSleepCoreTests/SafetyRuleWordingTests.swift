import Foundation
import Testing
import WhoNeedsSleepCore

/// The words each safety rule is shown in, latched or not: the menu's lines,
/// `wns status` and `wns status --json`. Pinned, so a change to how the rules
/// are typed can't change what the user reads or what a script parses.
@Suite("Safety rule wording")
struct SafetyRuleWordingTests {
    static let rules: [(SafetyRule, String)] = [
        (.batteryCap(.seconds(7200)), "on battery for 2 h with the lid closed (battery cap)"),
        (.batteryCap(.seconds(5400)), "on battery for 1 h 30 min with the lid closed (battery cap)"),
        (.batteryFloor(percent: 14, floor: 15), "battery at 14%, at or below the 15% floor"),
        (.thermal(.critical), "the Mac is running critically hot"),
        (.thermal(.serious), "the Mac is running seriously hot"),
        (.thermal(.fair), "the Mac's thermal state is fair"),
        (.hotBag(.seconds(300)), "warm for 5 min with the lid closed on battery (hot bag)"),
    ]

    @Test("each rule's reason, as it fires with the lid open", arguments: rules)
    func unlatched(rule: SafetyRule, wording: String) throws {
        #expect(rule.description == wording)
        try expectShown(.safetyRule(rule), as: wording)
    }

    @Test("each rule's reason, as the latch holds it", arguments: rules)
    func latched(rule: SafetyRule, wording: String) throws {
        try expectShown(.latched(rule), as: "\(wording), until the lid opens")
    }

    @Test("a latch that can't be read is a warning in its own words")
    func unreadableLatch() throws {
        let reason = DisarmReason.safetyLatchUnreadable
        let wording = "can't read the safety latch, until the lid opens"
        let indicator = MenuBarIndicator(state: .disarmed(reason))

        #expect(reason.description == wording)
        #expect(indicator.menuLine == "Warning, \(wording). Closing the lid sleeps the Mac.")
        #expect(indicator.stateLine == "Disarmed, \(wording).")
        try expectStatus(reason, as: wording)
    }

    private func expectShown(_ reason: DisarmReason, as wording: String) throws {
        let indicator = MenuBarIndicator(state: .disarmed(reason))

        #expect(reason.description == wording)
        #expect(Decision.disarmed(reason).description == "disarmed: \(wording)")
        #expect(indicator.menuLine == "Disarmed, \(wording). Closing the lid sleeps the Mac.")
        #expect(indicator.stateLine == nil)
        try expectStatus(reason, as: wording)
    }

    private func expectStatus(_ reason: DisarmReason, as wording: String) throws {
        let status = AppStatus(state: .disarmed(reason), override: nil, lidClosed: true)
        let app = FakeApp(replying: .status(status))

        let human = WNSCommandLine.run(["status"], endpoint: app).output
        let json = WNSCommandLine.run(["status", "--json"], endpoint: app).output

        #expect(human.contains("\nReason: \(wording)\n"))
        #expect(json.contains("\n  \"reason\" : \"\(wording)\",\n"))
        let printed = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(printed["reason"] as? String == wording)
    }
}
