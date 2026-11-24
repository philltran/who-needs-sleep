import Foundation
import Testing
import WhoNeedsSleepCore

/// The arming controller on the reconnecting lid guard, when the connection
/// to `IOPMrootDomain` is lost. The fake guard factory hands out fake guards
/// scripted to lose their connection; nothing here touches the kernel flag.
@MainActor
@Suite("Arming on a lost connection")
struct LostConnectionArmingTests {
    let calls = CallLog()
    let journal: FakeJournal
    let claudeCode = Decision.armed(.agent(name: "Claude Code", pid: 48962))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        journal = FakeJournal(calls)
    }

    func controller(_ opener: GuardOpener) -> ArmingController {
        ArmingController(
            lidGuard: ReconnectingLidGuard(open: opener.open), keepAwake: FakeKeepAwake(calls), journal: journal)
    }

    @Test("a disarm on a lost connection retries on a fresh one, then releases the request and clears the journal")
    func disarmRetriesOnFreshConnection() {
        let dying = FakeLidGuard(calls)
        let arming = controller(GuardOpener([dying, FakeLidGuard(calls)]))
        arming.apply(claudeCode, at: now)
        dying.dropsConnection = true

        arming.apply(.disarmed(.noBusyAgent), at: now + 60)

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "disarm", "release", "clear journal"])
        #expect(!arming.disarmFailed)
        #expect(journal.entry == nil)
        #expect(arming.health == .ok)
    }

    @Test("a clear that fails on a fresh connection too releases the request, but keeps the journal until a clear works")
    func freshConnectionFailsReleasesRequest() {
        let first = FakeLidGuard(calls), second = FakeLidGuard(calls)
        let arming = controller(GuardOpener([first, second, FakeLidGuard(calls)]))
        arming.apply(claudeCode, at: now)
        first.dropsConnection = true
        second.dropsConnection = true

        arming.apply(.disarmed(.noBusyAgent), at: now + 60)
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "disarm", "release"])
        #expect(arming.disarmFailed)
        #expect(journal.entry != nil)

        arming.apply(.disarmed(.noBusyAgent), at: now + 62)
        #expect(calls.entries.suffix(2) == ["disarm", "clear journal"])
        #expect(calls.entries.filter { $0 == "release" }.count == 1)
        #expect(!arming.disarmFailed)
        #expect(journal.entry == nil)
    }

    @Test("a clear refused on the old connection alone keeps the request, as before")
    func refusalOnOldConnectionKeepsRequest() {
        let refusing = FakeLidGuard(calls)
        let opener = GuardOpener([refusing, FakeLidGuard(calls)])
        let arming = controller(opener)
        arming.apply(claudeCode, at: now)
        refusing.failsDisarm = true

        arming.apply(.disarmed(.noBusyAgent), at: now + 60)

        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm"])
        #expect(opener.opens == 1)
        #expect(arming.disarmFailed)
        #expect(journal.entry != nil)
    }

    @Test("a lost connection that can't be reopened releases the request, keeping the flag possibly set and the journal")
    func noFreshConnectionReleasesRequest() {
        let dying = FakeLidGuard(calls)
        let opener = GuardOpener([dying, nil, nil, FakeLidGuard(calls)])
        let arming = controller(opener)
        arming.apply(claudeCode, at: now)
        dying.dropsConnection = true

        arming.apply(.disarmed(.noBusyAgent), at: now + 60)
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release"])
        #expect(arming.disarmFailed)
        #expect(journal.entry != nil)
        #expect(arming.health == .cannotConfirm(.connectionLost))

        // Every later disarm still tries to clear the flag, without a second
        // release.
        arming.apply(.disarmed(.guardCannotConfirm(.connectionLost)), at: now + 62)
        #expect(calls.entries.suffix(2) == ["release", "disarm"])
        #expect(arming.disarmFailed)
        #expect(journal.entry != nil)

        // A connection that finally opens clears the flag, then the journal.
        arming.apply(.disarmed(.guardCannotConfirm(.connectionLost)), at: now + 64)
        #expect(opener.opens == 4)
        #expect(calls.entries.suffix(2) == ["disarm", "clear journal"])
        #expect(calls.entries.filter { $0 == "release" }.count == 1)
        #expect(!arming.disarmFailed)
        #expect(journal.entry == nil)
        #expect(arming.health == .ok)
    }

    @Test("once a fresh connection opens, the guard is healthy again and a busy agent arms again")
    func armsAgainAfterReconnecting() {
        let dying = FakeLidGuard(calls)
        let arming = controller(GuardOpener([dying, nil, FakeLidGuard(calls)]))
        arming.apply(claudeCode, at: now)
        dying.dropsConnection = true

        arming.reapplyEvent(at: now + 10)
        #expect(arming.health == .cannotConfirm(.connectionLost))

        arming.apply(.disarmed(.guardCannotConfirm(.connectionLost)), at: now + 12)
        #expect(arming.health == .ok)
        #expect(!arming.disarmFailed)
        #expect(journal.entry == nil)

        arming.apply(claudeCode, at: now + 14)
        #expect(arming.state == claudeCode)
        #expect(calls.entries.suffix(3) == ["write journal", "acquire", "arm"])
    }

    @Test("a lost connection is reopened on a disarm even once the flag is known clear, so the app can arm again")
    func reopensWithFlagKnownClear() {
        let first = FakeLidGuard(calls)
        let opener = GuardOpener([first, nil, FakeLidGuard(calls)])
        let arming = controller(opener)
        arming.apply(claudeCode, at: now)
        // Lost without a failing call, so the clear on the old handle works.
        first.health = .cannotConfirm(.connectionLost)

        arming.apply(.disarmed(.guardCannotConfirm(.connectionLost)), at: now + 10)
        #expect(!arming.disarmFailed)
        #expect(arming.health == .cannotConfirm(.connectionLost))

        arming.apply(.disarmed(.guardCannotConfirm(.connectionLost)), at: now + 12)
        #expect(opener.opens == 3)
        #expect(arming.health == .ok)

        arming.apply(claudeCode, at: now + 14)
        #expect(arming.state == claudeCode)
    }

    @Test("a re-apply that loses the connection carries on on a fresh one, staying armed and healthy")
    func reapplyReconnects() {
        let dying = FakeLidGuard(calls)
        let arming = controller(GuardOpener([dying, FakeLidGuard(calls)]))
        arming.apply(claudeCode, at: now)
        dying.dropsConnection = true

        arming.reapplyEvent(at: now + 10)

        #expect(calls.entries.suffix(2) == ["arm", "arm"])
        #expect(arming.health == .ok)
        #expect(arming.state == claudeCode)
    }

    @Test("the failed re-apply limit still applies through the reconnecting guard")
    func failedReapplyLimitStillApplies() {
        let refusing = FakeLidGuard(calls)
        let arming = controller(GuardOpener([refusing]))
        arming.apply(claudeCode, at: now)
        refusing.failsArm = true

        for second in 1...ArmingController.failedReapplyLimit {
            #expect(arming.health == .ok)
            arming.reapplyEvent(at: now + Double(second * 10))
        }

        #expect(arming.health == .cannotConfirm(.reapplyFailed))
    }
}
