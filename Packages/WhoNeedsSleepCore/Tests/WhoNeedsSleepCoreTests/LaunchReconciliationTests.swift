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

    // MARK: The boot the journal is from

    @Test("a journal from an earlier boot and a busy agent arm from now, since the restart ended that arming")
    func earlierBootArmsFromNow() {
        #expect(
            LaunchReconciliation.decide(
                journal: .found(stale), decision: .armed(claudeCode), bootedAt: now - 300, at: now)
                == .arm(claudeCode, since: now))
    }

    @Test("a journal from this boot and a busy agent keep when the arming began")
    func thisBootKeepsArmedAt() {
        #expect(
            LaunchReconciliation.decide(
                journal: .found(stale), decision: .armed(claudeCode), bootedAt: now - 900, at: now)
                == .arm(claudeCode, since: now - 600))
    }

    @Test("an arming at the boot instant counts as this boot and keeps when it began")
    func bootInstantKeepsArmedAt() {
        #expect(
            LaunchReconciliation.decide(
                journal: .found(stale), decision: .armed(claudeCode), bootedAt: now - 600, at: now)
                == .arm(claudeCode, since: now - 600))
    }

    @Test("a boot time that can't be read keeps when the arming began, so a resumed session errs sooner")
    func unreadableBootKeepsArmedAt() {
        #expect(
            LaunchReconciliation.decide(journal: .found(stale), decision: .armed(claudeCode), bootedAt: nil, at: now)
                == .arm(claudeCode, since: now - 600))
    }

    @Test(
        "an empty or unreadable journal and a busy agent arm from now, whatever the boot time",
        arguments: [LaunchJournal.empty, .unreadable])
    func noEntryArmsFromNow(journal: LaunchJournal) {
        for bootedAt: Date? in [now - 300, now - 900, nil] {
            #expect(
                LaunchReconciliation.decide(journal: journal, decision: .armed(claudeCode), bootedAt: bootedAt, at: now)
                    == .arm(claudeCode, since: now))
        }
    }

    @Test("the disarm cases don't depend on the boot time")
    func disarmIgnoresBootTime() {
        for bootedAt: Date? in [now - 300, now - 900, nil] {
            #expect(
                LaunchReconciliation.decide(
                    journal: .found(stale), decision: .disarmed(.noBusyAgent), bootedAt: bootedAt, at: now)
                    == .disarm(.recoveredAfterCrash))
            #expect(
                LaunchReconciliation.decide(
                    journal: .unreadable, decision: .disarmed(.noBusyAgent), bootedAt: bootedAt, at: now)
                    == .disarm(.recoveredAfterCrash))
            #expect(
                LaunchReconciliation.decide(
                    journal: .found(stale), decision: .disarmed(.agentsUnreadable), bootedAt: bootedAt, at: now)
                    == .disarm(.agentsUnreadable))
            #expect(
                LaunchReconciliation.decide(journal: .empty, decision: .disarmed(.noBusyAgent), bootedAt: bootedAt, at: now)
                    == .disarm(.noBusyAgent))
        }
    }
}
