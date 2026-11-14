import Foundation
import Testing
import WhoNeedsSleepCore

/// The launch-time cleanup seam (ADR-0007): the journal plus the current
/// decision in, disarm or arm out. The flag's own state is never an input.
@Suite("Launch reconciliation")
struct LaunchReconciliationTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)
    var stale: JournalEntry { JournalEntry(armedAt: now - 600, reason: claudeCode) }

    @Test("a stale journal and a busy agent resume armed, keeping when the arming began")
    func staleJournalWithBusyAgentResumes() {
        #expect(
            LaunchReconciliation.decide(journal: .found(stale), decision: .armed(claudeCode), at: now)
                == .arm(claudeCode, since: now - 600))
    }

    @Test("a stale journal and no busy agent disarm as recovery from an earlier run")
    func staleJournalWithoutBusyAgentDisarms() {
        let action = LaunchReconciliation.decide(journal: .found(stale), decision: .disarmed(.noBusyAgent), at: now)

        #expect(action == .disarm(.recoveredAfterCrash))
        #expect(
            Decision.disarmed(.recoveredAfterCrash).description
                == "disarmed: cleared what an earlier run left armed")
    }

    @Test("a journal that can't be read counts as stale, so launch disarms")
    func unreadableJournalDisarms() {
        #expect(
            LaunchReconciliation.decide(journal: .unreadable, decision: .disarmed(.noBusyAgent), at: now)
                == .disarm(.recoveredAfterCrash))
    }

    @Test("a fail-closed reason outranks recovery as the disarm reason")
    func failClosedReasonKept() {
        #expect(
            LaunchReconciliation.decide(journal: .found(stale), decision: .disarmed(.agentsUnreadable), at: now)
                == .disarm(.agentsUnreadable))
    }

    @Test("no journal and no busy agent disarm anyway")
    func noJournalDisarms() {
        #expect(
            LaunchReconciliation.decide(journal: .empty, decision: .disarmed(.noBusyAgent), at: now)
                == .disarm(.noBusyAgent))
    }

    @Test("no journal and a busy agent arm from now")
    func noJournalWithBusyAgentArms() {
        #expect(
            LaunchReconciliation.decide(journal: .empty, decision: .armed(claudeCode), at: now)
                == .arm(claudeCode, since: now))
    }
}
