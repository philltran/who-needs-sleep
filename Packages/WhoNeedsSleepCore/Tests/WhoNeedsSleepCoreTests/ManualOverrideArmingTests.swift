import Foundation
import Testing
import WhoNeedsSleepCore

/// The manual override and manual disarm through the arming path: the
/// override's lifetime across readings, the journal it leaves, and launch.
@MainActor
@Suite("Manual override arming")
struct ManualOverrideArmingTests {
    let calls = CallLog()
    let journal: FakeJournal
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)

    /// This boot began a day before the tests' start.
    let thisBoot = FakeBootTime(booted: Recorded.start - 86400)

    init() {
        journal = FakeJournal(calls)
    }

    func agentArming(watchdog: WatchdogHealth = .healthy, bootTime: FakeBootTime? = nil) -> AgentArming {
        AgentArming(
            watching: InMemorySettingsStore(),
            controller: ArmingController(lidGuard: FakeLidGuard(calls), keepAwake: FakeKeepAwake(calls), journal: journal),
            watchdog: watchdog, bootTime: bootTime ?? thisBoot)
    }

    /// What an earlier run leaves when it crashes armed for an override it
    /// chose at `chosenAt`.
    func journaledOverride(until end: Date?, chosenAt: Date) -> JournalEntry {
        JournalEntry(
            armedAt: chosenAt, reason: .manualOverride(until: end), expectedEnd: end,
            override: ManualOverride(until: end, chosenAt: chosenAt))
    }

    var working: SystemSnapshot {
        SystemSnapshot(
            processes: [
                Recorded.loginShell, Recorded.claudeCode,
                Recorded.claudeShell(parent: Recorded.claudeCode, command: "sleep 240"),
            ],
            assertions: [])
    }

    var idle: SystemSnapshot {
        SystemSnapshot(processes: [Recorded.loginShell, Recorded.claudeCode], assertions: [])
    }

    @Test("an override arms through the normal path, journaling when it ends")
    func overrideArmsAndJournals() {
        let arming = agentArming()
        arming.update(with: idle, at: Recorded.start)

        let decision = arming.startOverride(for: 3600, at: Recorded.start + 1)

        #expect(decision == .armed(.manualOverride(until: Recorded.start + 3601)))
        #expect(calls.entries == ["write journal", "acquire", "arm"])
        #expect(
            journal.entry
                == JournalEntry(
                    armedAt: Recorded.start + 1, reason: .manualOverride(until: Recorded.start + 3601),
                    expectedEnd: Recorded.start + 3601,
                    override: ManualOverride(until: Recorded.start + 3601, chosenAt: Recorded.start + 1)))
    }

    @Test("an override disarms at the first reading after it ends, and the reason stays until something else happens")
    func overrideExpiresAndTheReasonSticks() {
        let arming = agentArming()
        arming.startOverride(for: 3600, at: Recorded.start)

        #expect(arming.update(with: idle, at: Recorded.start + 3599) == .armed(.manualOverride(until: Recorded.start + 3600)))
        #expect(arming.update(with: idle, at: Recorded.start + 3601) == .disarmed(.overrideExpired(at: Recorded.start + 3600)))
        #expect(arming.update(with: idle, at: Recorded.start + 3700) == .disarmed(.overrideExpired(at: Recorded.start + 3600)))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
        #expect(journal.entry == nil)
    }

    @Test("until I turn it off lasts until the user disarms")
    func untilTurnedOffLastsUntilDisarm() {
        let arming = agentArming()
        arming.startOverride(for: nil, at: Recorded.start)

        #expect(arming.update(with: idle, at: Recorded.start + 7 * 24 * 3600) == .armed(.manualOverride(until: nil)))
        #expect(arming.disarmManually(at: Recorded.start + 7 * 24 * 3600 + 1) == .disarmed(.userDisarmed))
        #expect(arming.update(with: idle, at: Recorded.start + 7 * 24 * 3600 + 3) == .disarmed(.userDisarmed))
        #expect(arming.override == nil)
    }

    @Test("a busy agent is the reason under an override, and the override takes over with no gap when it finishes")
    func agentFinishingHandsBackToTheOverride() {
        let arming = agentArming()
        arming.startOverride(for: 3600, at: Recorded.start)

        #expect(arming.update(with: working, at: Recorded.start + 10) == .armed(claudeCode))
        #expect(arming.update(with: idle, at: Recorded.start + 200) == .armed(.manualOverride(until: Recorded.start + 3600)))
        #expect(!calls.entries.contains("disarm"))
    }

    @Test("an override hidden behind a busy agent is in the journal")
    func hiddenOverrideIsJournaled() {
        let arming = agentArming()
        arming.startOverride(for: 3600, at: Recorded.start)
        arming.update(with: working, at: Recorded.start + 10)

        #expect(
            journal.entry
                == JournalEntry(
                    armedAt: Recorded.start, reason: claudeCode,
                    override: ManualOverride(until: Recorded.start + 3600, chosenAt: Recorded.start)))
    }

    @Test("an override that expires behind a busy agent leaves agent-armed, and the agent finishing says so")
    func expiredOverrideBehindAgentIsForgotten() {
        let arming = agentArming()
        arming.startOverride(for: 60, at: Recorded.start)
        arming.update(with: working, at: Recorded.start + 10)

        #expect(arming.update(with: working, at: Recorded.start + 100) == .armed(claudeCode))
        #expect(journal.entry == JournalEntry(armedAt: Recorded.start, reason: claudeCode))
        #expect(arming.update(with: idle, at: Recorded.start + 300) == .disarmed(.noBusyAgent))
    }

    @Test("disarming while an agent is busy holds it off until a reading shows it idle, then its next busy stretch arms")
    func manualDisarmSuppressesTheBusyStretch() {
        let arming = agentArming()
        arming.update(with: working, at: Recorded.start)
        let holdingOff = Decision.disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"]))

        #expect(arming.disarmManually(at: Recorded.start + 1) == holdingOff)
        #expect(arming.update(with: working, at: Recorded.start + 3) == holdingOff)
        // Inside the hold-off the agent still counts as busy.
        #expect(arming.update(with: idle, at: Recorded.start + 60) == holdingOff)
        #expect(arming.update(with: idle, at: Recorded.start + 200) == .disarmed(.userDisarmed))
        #expect(arming.update(with: working, at: Recorded.start + 300) == .armed(claudeCode))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal", "write journal", "acquire", "arm"])
    }

    @Test("a reading that can't be read doesn't release a held-off agent")
    func unreadableReadingKeepsSuppression() {
        let arming = agentArming()
        arming.update(with: working, at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)

        #expect(arming.update(with: nil, at: Recorded.start + 3) == .disarmed(.agentsUnreadable))
        #expect(arming.update(with: working, at: Recorded.start + 5) == .disarmed(.userDisarmedHoldingOff(agents: ["Claude Code"])))
    }

    @Test("an override chosen after a manual disarm arms for the override while the busy stretch lasts, then a busy agent outranks it again")
    func overrideAfterDisarmKeepsTheSuppression() {
        let arming = agentArming()
        arming.update(with: working, at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        let override = ArmingReason.manualOverride(until: Recorded.start + 3602)

        #expect(arming.startOverride(for: 3600, at: Recorded.start + 2) == .armed(override))
        #expect(arming.update(with: working, at: Recorded.start + 4) == .armed(override))
        // The first reading with the held agent idle releases it.
        #expect(arming.update(with: idle, at: Recorded.start + 200) == .armed(override))
        #expect(arming.update(with: working, at: Recorded.start + 300) == .armed(claudeCode))
        #expect(arming.update(with: idle, at: Recorded.start + 500) == .armed(override))
        #expect(!calls.entries.dropFirst(6).contains("disarm"))
    }

    @Test("once an agent has armed after a manual disarm, its finishing reads as no busy agent, not as the disarm")
    func agentArmingEndsTheManualDisarm() {
        let arming = agentArming()
        arming.update(with: working, at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        arming.update(with: idle, at: Recorded.start + 200)

        #expect(arming.update(with: working, at: Recorded.start + 300) == .armed(claudeCode))
        #expect(arming.update(with: idle, at: Recorded.start + 500) == .disarmed(.noBusyAgent))
    }

    @Test("an override chosen after a manual disarm that expires during the suppression says it ended")
    func overrideExpiringDuringSuppression() {
        let arming = agentArming()
        arming.update(with: working, at: Recorded.start)
        arming.disarmManually(at: Recorded.start + 1)
        arming.startOverride(for: 60, at: Recorded.start + 2)

        #expect(arming.update(with: working, at: Recorded.start + 70) == .disarmed(.overrideExpired(at: Recorded.start + 62)))
    }

    @Test("a re-apply after the override has ended disarms instead of setting the flag again", arguments: [false, true])
    func reapplyAfterExpiryDisarms(backstop: Bool) {
        let arming = agentArming()
        arming.startOverride(for: 60, at: Recorded.start)

        let decision =
            backstop ? arming.reapplyIfDue(at: Recorded.start + 61) : arming.reapplyEvent(at: Recorded.start + 61)

        #expect(decision == .disarmed(.overrideExpired(at: Recorded.start + 60)))
        #expect(calls.entries == ["write journal", "acquire", "arm", "disarm", "release", "clear journal"])
    }

    @Test("a journal that couldn't be cleared after the override ended doesn't bring the override back at the next launch")
    func failedClearDoesNotResurrectTheOverride() {
        let arming = agentArming()
        arming.startOverride(for: nil, at: Recorded.start)
        journal.failsClear = true
        arming.disarmManually(at: Recorded.start + 10)
        #expect(journal.entry != nil)

        journal.failsClear = false
        let before = calls.entries.count
        let relaunched = agentArming()

        #expect(relaunched.launch(with: idle, watchdog: .healthy, at: Recorded.start + 20) == .disarmed(.recoveredAfterCrash))
        #expect(!calls.entries.dropFirst(before).contains("arm"))
    }

    @Test("a new duration replaces the override, counting from now")
    func newDurationReplaces() {
        let arming = agentArming()
        arming.startOverride(for: 4 * 3600, at: Recorded.start)

        #expect(arming.startOverride(for: 3600, at: Recorded.start + 600) == .armed(.manualOverride(until: Recorded.start + 4200)))
        #expect(journal.entry?.expectedEnd == Recorded.start + 4200)
        #expect(journal.entry?.armedAt == Recorded.start)
    }

    @Test("an override can't arm without a healthy watchdog, and arms once it's healthy")
    func overrideWaitsForTheWatchdog() {
        let arming = agentArming(watchdog: .unhealthy(.notResponding))

        #expect(arming.startOverride(for: 3600, at: Recorded.start) == .disarmed(.watchdogUnhealthy(.notResponding)))
        #expect(arming.watchdogHealthChanged(.healthy, at: Recorded.start + 5) == .armed(.manualOverride(until: Recorded.start + 3600)))
        #expect(arming.watchdogHealthChanged(.unhealthy(.notRegistered), at: Recorded.start + 10) == .disarmed(.watchdogUnhealthy(.notRegistered)))
    }

    @Test("a snapshot that can't be read doesn't disarm the override")
    func unreadableSnapshotKeepsOverride() {
        let arming = agentArming()
        arming.startOverride(for: nil, at: Recorded.start)

        #expect(arming.update(with: nil, at: Recorded.start + 2) == .armed(.manualOverride(until: nil)))
    }

    @Test("launching with a journaled override that hasn't ended resumes it")
    func launchResumesUnexpiredOverride() {
        journal.preload(journaledOverride(until: Recorded.start + 3000, chosenAt: Recorded.start - 600))
        let arming = agentArming()

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .armed(.manualOverride(until: Recorded.start + 3000)))
        #expect(calls.entries == ["write journal", "acquire", "arm"])
        #expect(journal.entry?.override == ManualOverride(until: Recorded.start + 3000, chosenAt: Recorded.start - 600))
        #expect(arming.controller.armedSince == Recorded.start - 600)
        #expect(arming.update(with: idle, at: Recorded.start + 3001) == .disarmed(.overrideExpired(at: Recorded.start + 3000)))
    }

    @Test("launching with a journaled override that has ended clears what was left")
    func launchClearsExpiredOverride() {
        journal.preload(journaledOverride(until: Recorded.start - 1, chosenAt: Recorded.start - 600))
        let arming = agentArming()

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
        #expect(calls.entries == ["disarm", "clear journal"])
        #expect(arming.override == nil)
    }

    @Test("launching restores an override that was hidden behind an agent that is no longer busy")
    func launchRestoresHiddenOverride() {
        journal.preload(
            JournalEntry(
                armedAt: Recorded.start - 600, reason: claudeCode,
                override: ManualOverride(until: nil, chosenAt: Recorded.start - 600)))
        let arming = agentArming()

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .armed(.manualOverride(until: nil)))
    }

    @Test("an override chosen before the launch pass, while the watchdog isn't yet heard from, survives it")
    func overrideBeforeLaunchSurvives() {
        let arming = agentArming(watchdog: .unhealthy(.notResponding))
        arming.startOverride(for: nil, at: Recorded.start)

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start + 3) == .armed(.manualOverride(until: nil)))
    }

    @Test("a manual disarm before the launch pass keeps a journaled override from resuming")
    func disarmBeforeLaunchWins() {
        journal.preload(journaledOverride(until: nil, chosenAt: Recorded.start - 600))
        let arming = agentArming(watchdog: .unhealthy(.notResponding))
        arming.disarmManually(at: Recorded.start)

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start + 3) == .disarmed(.userDisarmed))
        #expect(journal.entry == nil)
    }

    @Test("launching after a reboot clears a journaled override chosen before it")
    func overrideFromAnEarlierBootDoesNotResume() {
        journal.preload(journaledOverride(until: nil, chosenAt: Recorded.start - 90000))
        let arming = agentArming()

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
        #expect(calls.entries == ["disarm", "clear journal"])
    }

    @Test("launching when the boot time can't be read doesn't resume a journaled override (fail closed)")
    func unreadableBootTimeDoesNotResume() {
        journal.preload(journaledOverride(until: nil, chosenAt: Recorded.start - 600))
        let arming = agentArming(bootTime: FakeBootTime(booted: nil))

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
    }

    @Test("a journaled override with no record of when it was chosen doesn't resume (fail closed)")
    func overrideWithoutChosenAtDoesNotResume() {
        journal.preload(
            JournalEntry(
                armedAt: Recorded.start - 600, reason: .manualOverride(until: nil), override: ManualOverride(until: nil)))
        let arming = agentArming()

        #expect(arming.launch(with: idle, watchdog: .healthy, at: Recorded.start) == .disarmed(.recoveredAfterCrash))
    }
}
