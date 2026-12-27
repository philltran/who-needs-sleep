import Foundation
import os

/// The arming path: a system snapshot goes through AgentDetector and Policy,
/// with the user's manual override or disarm and the safety rules' readings,
/// and the decision drives the ArmingController. A poll whose reading is still
/// in flight decides on the last agent activity (#92). Between polls, every
/// re-apply while armed runs Policy again on that activity first, so an
/// override that has ended disarms instead of setting the flag again, and
/// Policy runs again whenever the guard's health changes, so an unhealthy guard
/// disarms at once; a change in the watchdog's health, or the user's choice,
/// does the same. A reading whose disarm reopens the lid guard's lost
/// connection runs Policy once more on that reading, or, at the guard's first
/// open after a launch without one, waits for the watchdog (#72). Each safety
/// reading also follows the lid-closed session, for the session log, the
/// open-session journal and the lid-open summary.
@MainActor
public final class AgentArming {
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "safety")

    public let controller: ArmingController
    /// The manual override the user last chose. An expired one is kept, so
    /// "override expired" stays the disarm reason, until the app next arms.
    public private(set) var override: ManualOverride?
    /// What the safety latch holds (ADR-0013); nil when it doesn't.
    public private(set) var latch: HeldLatch?
    /// Whether the last reading was in desk mode: a label, not an input to
    /// any decision.
    public private(set) var deskMode = false
    /// The last safety reading, for `wns status`.
    public private(set) var lastReading: SafetyReading?
    /// The other processes holding keep-awake requests at the last snapshot,
    /// watched agents' included; empty when it couldn't be read.
    public private(set) var alsoKeepingAwake: [KeepAwakeHolder] = []
    /// How many sessions the session log has taken since launch, recorded
    /// again or not, so the History window can re-read it when one is.
    public private(set) var sessionsRecorded = 0
    /// The last `watch(from:)` couldn't read the watched-agent list, so
    /// nothing is watched.
    public private(set) var watchedAgentsUnreadable = false
    /// The busy watched processes the user's disarm still holds off (#80).
    public var heldOffAgents: [BusyAgent] {
        heldOff?.held ?? []
    }
    private var detector: AgentDetector
    private var agents = AgentActivity.read([])
    private var watchdog: WatchdogHealth
    /// Whether a snapshot has been read since launch, so `agents` is a real
    /// reading.
    private var agentsRead = false
    /// The user's last disarm and the processes it holds off (#80). Once the
    /// app has armed since with nothing held off, Policy no longer sees it.
    private var heldOff: HeldOffAgents?
    /// The disarm and releases of held-off agents since the last
    /// `takeHeldOffLog()`.
    private var heldOffLog: [HeldOffEvent] = []
    private let bootTime: any BootTime
    private let sensors: any SafetySensors
    private var clocks = SafetyClocks()
    private let latchJournal: any SafetyLatchJournal
    /// A clear of the journaled latch failed, so it's retried at the next
    /// reading with the lid open. A latch left behind only keeps the app
    /// from arming after a relaunch with the lid closed.
    private var latchClearPending = false
    /// The latch that couldn't be journaled, retried at every reading while
    /// it holds, so a relaunch in the same boot still finds it. Until then,
    /// a disarm counts as fail closed, so the lid-closed session is kept.
    private var latchWritePending: SafetyLatch?
    private var recorder: SessionRecorder
    private let sessionLog: any SessionLog
    private let openSessionJournal: any OpenSessionJournal
    /// The open session couldn't be journaled, so it's retried at every
    /// reading while the session lasts.
    private var openSessionWritePending = false
    /// The open-session journal couldn't be cleared, so it's retried at
    /// every reading outside a session. One left behind can only resume an
    /// older start, so the battery cap errs sooner.
    private var openSessionClearPending = false
    /// An earlier run's session is resumed, and the launch pass hasn't
    /// decided yet. The app wasn't keeping itself armed meanwhile, which is
    /// fail closed, so the session carries on until then.
    private var resumingSession: Bool
    /// The launch pass is still to come. Until it runs, the user's choices,
    /// a change in the watchdog's health and a failed event source are only
    /// recorded, for the launch pass to apply, and a reading applies nothing,
    /// so the indicator stays on starting up (ADR-0012) and no state reaches
    /// the session recorder (readings still fold in). The safety latch is
    /// still set or ended meanwhile: latching early errs safe.
    private var awaitingLaunch: Bool
    /// The lid guard has just opened for the first time since launch, after
    /// heartbeats were held (#70), so the watchdog's health is stale until
    /// the round the app runs at once has it. Until `watchdogHeard(_:at:)`,
    /// as before the launch pass, the user's choices, a change in the
    /// watchdog's health and a failed event source are only recorded, and a
    /// reading applies nothing, so a "watchdog isn't responding" nobody asked
    /// about never shows. Readings still fold in. The app shows it as
    /// starting up, so the lost connection's reason, stale since the open,
    /// doesn't show or warn either (#72).
    public private(set) var awaitingWatchdog = false
    /// Heartbeats are held until the lid guard first opens (#70), so the
    /// watchdog's health is stale until then. The disarm that first restores
    /// the guard's health starts the watchdog wait, rather than running
    /// Policy again on that stale health (#72).
    private var awaitingLidGuard: Bool
    /// Nothing is applied: the launch pass, or the watchdog's first round
    /// after the lid guard opened, is still to come.
    private var deferring: Bool { awaitingLaunch || awaitingWatchdog }
    private var lidOpenSummary: LidOpenSummary?
    /// Left out of "Also keeping the Mac awake".
    private let ownPID: Int32

    /// Reads the journaled safety latch, so it holds from the first decision,
    /// and the open session, so its clocks carry on. A journaled session that
    /// doesn't carry on is recorded as ended when the app stopped, unless it
    /// journaled a disarm that isn't fail closed, which gives its true end.
    /// `awaitingLaunch` says `launch(watchdog:at:)` will run first, as
    /// the app's does; until then nothing applies a decision.
    /// `awaitingLidGuard` says the lid guard hasn't opened yet, so heartbeats
    /// are held and the watchdog's health is stale until it does.
    /// The watched-agent list is read from `store` through `watch(from:)`,
    /// so it's never left watching nothing while the list counts as
    /// readable (#19).
    public init(
        watching store: any SettingsStore, controller: ArmingController, watchdog: WatchdogHealth, bootTime: any BootTime,
        sensors: any SafetySensors, latchJournal: any SafetyLatchJournal, sessionLog: any SessionLog,
        openSessionJournal: any OpenSessionJournal, ownPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        awaitingLaunch: Bool = false, awaitingLidGuard: Bool = false
    ) {
        detector = AgentDetector(watched: [])
        self.awaitingLaunch = awaitingLaunch
        self.awaitingLidGuard = awaitingLidGuard
        self.controller = controller
        self.watchdog = watchdog
        self.bootTime = bootTime
        self.sensors = sensors
        self.latchJournal = latchJournal
        self.sessionLog = sessionLog
        self.openSessionJournal = openSessionJournal
        self.ownPID = ownPID
        let bootedAt = bootTime.bootedAt()
        latch = latchJournal.latchAtLaunch(bootedAt: bootedAt)
        let atLaunch = openSessionJournal.sessionAtLaunch(
            bootedAt: bootedAt, lidClosed: sensors.lidClosed(), armingJournal: controller.readJournalAtLaunch())
        let resumed = atLaunch.resumed
        clocks = resumed.map(SafetyClocks.init(resuming:)) ?? SafetyClocks()
        recorder = SessionRecorder(resuming: resumed)
        resumingSession = resumed != nil
        // Removes a latch from an earlier boot.
        if latch == nil {
            do {
                try latchJournal.clear()
            } catch {
                Self.logger.error("couldn't clear an old safety latch; retrying while the lid is open")
                latchClearPending = true
            }
        }
        // A session from an earlier boot, or one the lid opened on, is
        // recorded and cleared first, so a later relaunch can't record it
        // again even if what follows can't be journaled.
        // With a journaled disarm that isn't fail closed, it ended as the
        // running app would have recorded it, with the battery reading then;
        // otherwise when the app stopped, with the latest reading journaled.
        // Like a resumed session, it never replaces a complete record of the
        // same start: that journal was stale.
        if let dropped = atLaunch.dropped {
            if !dropped.startUnknown {
                // Not shared with the recorder's: a session that ends before
                // the launch pass ends at that reading, not at `savedAt`.
                let (end, disarm, batteryAtEnd) =
                    dropped.disarm?.ending ?? (dropped.savedAt, .appStopped(at: dropped.savedAt), dropped.batteryAtEnd)
                record(
                    LidClosedSession(
                        start: dropped.start, end: end, armingReason: dropped.armingReason, disarm: disarm,
                        batteryAtStart: dropped.batteryAtStart, batteryAtEnd: batteryAtEnd,
                        peakThermal: dropped.peakThermal, deskMode: !dropped.leftDeskMode),
                    resumed: true)
            }
            clearOpenSession()
        }
        // A start-unknown session is journaled with its bound now, retried
        // at every reading if that fails, so a later relaunch resumes it too.
        // A known one is journaled by the launch pass's first reading, which
        // always changes a field of one resumed from the arming journal.
        switch resumed {
        case .known:
            break
        case .unknown:
            if let open = recorder.open { journalOpenSession(open) }
        case nil:
            if atLaunch.dropped == nil { clearOpenSession() }
        }
        watch(from: store)
    }

    /// The first pass after launch: resumes armed if there's a valid arming
    /// reason now, and otherwise clears whatever an earlier run left behind.
    /// `watchdog` is the first reading of its health, waited for so that an
    /// app the watchdog relaunched doesn't disarm before it hears back. The
    /// agent activity is what `readAgents(from:at:)` has read meanwhile.
    @discardableResult
    public func launch(watchdog: WatchdogHealth, at now: Date) -> Decision {
        self.watchdog = watchdog
        let stale = controller.readJournalAtLaunch()
        let bootedAt = bootTime.bootedAt()
        // An override chosen in this boot that hasn't ended is a valid arming
        // reason, even one that was hidden behind a busy agent. A choice the
        // user made while launch waited for the watchdog is newer.
        if heldOff == nil {
            override = activeOverride(at: now) ?? stale.unexpiredOverride(at: now, bootedAt: bootedAt)
        }
        forgetUnwatchedAgents()
        let decision = policyDecision(at: now)
        let healthBefore = controller.health
        controller.launch(
            decision, override: activeOverride(at: now), sessionStart: clocks.sessionStart, bootedAt: bootedAt,
            journal: stale, at: now)
        followRestoredHealth(from: healthBefore, at: now)
        resumingSession = false
        awaitingLaunch = false
        settle(at: now)
        return controller.state
    }

    /// Pass nil when the snapshot couldn't be read; that disarms (fail
    /// closed). Returns what the app is now doing. Before the launch pass,
    /// which goes by `readAgents(from:at:)`, it only sets or ends the safety
    /// latch.
    @discardableResult
    public func update(with snapshot: SystemSnapshot?, at now: Date) -> Decision {
        if awaitingLaunch {
            _ = policyDecision(at: now)
            return controller.state
        }
        // Agent activity is read, for the decision once the watchdog is heard.
        readAgents(from: snapshot, at: now)
        let decision = policyDecision(at: now)
        guard !awaitingWatchdog else { return controller.state }
        return apply(decision, at: now)
    }

    /// A poll whose reading is still in flight (#92): Policy runs again on the
    /// last agent activity, with fresh safety readings, and applies. The
    /// detector doesn't run, so no hold-off starts again or runs out, and no
    /// agent still watched is released from the user's disarm as idle or gone.
    /// Before the launch pass, it only sets or ends the safety latch.
    @discardableResult
    public func updateWithoutReading(at now: Date) -> Decision {
        forgetUnwatchedAgents()
        let decision = policyDecision(at: now)
        guard !deferring else { return controller.state }
        return apply(decision, at: now)
    }

    /// Reads the watched-agent list from `store` again, so a change in
    /// Settings needs no relaunch (#19). It applies from the next reading;
    /// an agent's hold-off already running keeps its start. A list that
    /// can't be read watches nothing (fail closed) and sets
    /// `watchedAgentsUnreadable` for the menu's warning; once it can be read
    /// again, the flag clears.
    public func watch(from store: any SettingsStore) {
        do {
            detector.watched = try WatchedAgentSettings.watchedAgents(in: store)
            watchedAgentsUnreadable = false
        } catch {
            detector.watched = []
            watchedAgentsUnreadable = true
        }
    }

    /// The user's "Keep awake manually" for `duration`, or until they turn it
    /// off when nil. It replaces any earlier override, counting from now. The
    /// processes a manual disarm holds off stay held off, so the override is
    /// the arming reason while only they are busy.
    @discardableResult
    public func startOverride(for duration: TimeInterval?, at now: Date) -> Decision {
        override = .starting(at: now, for: duration)
        guard !deferring else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    /// The user's "Disarm": disarms now whatever the reason, ends the
    /// override, and holds off the watched processes busy at the last
    /// reading (#80). With no agent activity read since launch, or the last
    /// reading unreadable, the next reading that can read it says which.
    @discardableResult
    public func disarmManually(at now: Date) -> Decision {
        override = nil
        let busy: [BusyAgent]? = if agentsRead, case .read(let busy) = agents { busy } else { nil }
        let held = HeldOffAgents(holdingOff: busy)
        heldOffLog.append(held.disarmEvent)
        heldOff = held
        guard !deferring else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    /// The user's "Allow Agents Again": releases every process the disarm
    /// holds off, so a busy one arms at once.
    @discardableResult
    public func allowAgentsAgain(at now: Date) -> Decision {
        heldOffLog += heldOff?.releaseAll(because: .allowedAgain) ?? []
        guard !deferring else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    /// The held-off agents' log since the last call: the disarm with the
    /// processes it holds off, and each release with its cause.
    public func takeHeldOffLog() -> [HeldOffEvent] {
        defer { heldOffLog = [] }
        return heldOffLog
    }

    /// The override, while it still arms.
    public func activeOverride(at now: Date) -> ManualOverride? {
        guard let override, override.isActive(at: now) else { return nil }
        return override
    }

    /// An event that can clear the flag happened.
    @discardableResult
    public func reapplyEvent(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckPolicy(at: now)
        controller.reapplyEvent(at: now)
        return recheckHealth(at: now)
    }

    /// The app's timer reached `controller.nextReapply`.
    @discardableResult
    public func reapplyIfDue(at now: Date) -> Decision {
        // Policy must still say armed before the kernel is called.
        recheckPolicy(at: now)
        controller.reapplyIfDue(at: now)
        return recheckHealth(at: now)
    }

    /// A re-apply event source couldn't be registered.
    @discardableResult
    public func eventSourceFailed(_ source: String, at now: Date) -> Decision {
        controller.eventSourceFailed(source)
        return recheckHealth(at: now)
    }

    /// The watchdog's health changed: Policy runs again on the last agent
    /// activity, so losing the watchdog disarms at once and getting it back
    /// arms for an agent that's still busy.
    @discardableResult
    public func watchdogHealthChanged(_ health: WatchdogHealth, at now: Date) -> Decision {
        watchdog = health
        guard !deferring else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    /// The lid guard has just opened for the first time since launch, after
    /// heartbeats were held: nothing applies until `watchdogHeard(_:at:)`.
    /// The hold is over either way, so a lost connection that's reopened
    /// later runs Policy again rather than waiting. The disarm that first
    /// restores the guard's health calls it too, before the app does.
    public func awaitWatchdog() {
        awaitingLidGuard = false
        awaitingWatchdog = true
    }

    /// The round the app ran when the lid guard first opened has the
    /// watchdog's health: Policy runs again on the last agent activity and
    /// applies, along with whatever was recorded meanwhile.
    @discardableResult
    public func watchdogHeard(_ health: WatchdogHealth, at now: Date) -> Decision {
        watchdog = health
        awaitingWatchdog = false
        guard !awaitingLaunch else { return controller.state }
        return apply(policyDecision(at: now), at: now)
    }

    /// Runs Policy again while armed, on the last agent activity, so an
    /// override that has ended, or a guard or watchdog that's no longer
    /// healthy, disarms: before a re-apply, and before `wns status` reads the
    /// state. Armed with the same decision, nothing reaches the kernel.
    /// While disarmed it runs Policy only for the safety latch: a lid seen
    /// open ends it, and a rule seen firing with the lid closed sets it,
    /// between polls. It never applies the decision; arming waits for the
    /// next poll.
    @discardableResult
    public func recheckPolicy(at now: Date) -> Decision {
        guard case .armed = controller.state else {
            _ = policyDecision(at: now)
            return controller.state
        }
        return apply(policyDecision(at: now), at: now)
    }

    @discardableResult
    private func recheckHealth(at now: Date) -> Decision {
        // The launch pass applies what changed meanwhile.
        guard !deferring else { return controller.state }
        // The watchdog clause is defence in depth: losing the watchdog already
        // disarms through `watchdogHealthChanged`, and a disarmed controller
        // ignores re-applies.
        if controller.health != .ok || watchdog != .healthy {
            apply(policyDecision(at: now), at: now)
        }
        return controller.state
    }

    /// Applies a decision made on the reading just taken.
    @discardableResult
    private func apply(_ decision: Decision, at now: Date) -> Decision {
        let healthBefore = controller.health
        applyToController(decision, at: now)
        followRestoredHealth(from: healthBefore, at: now)
        settle(at: now)
        return controller.state
    }

    /// Hands a decision to the controller, with the override that hasn't
    /// ended and the lid-closed session's start, both journaled with it.
    private func applyToController(_ decision: Decision, at now: Date) {
        controller.apply(decision, override: activeOverride(at: now), sessionStart: clocks.sessionStart, at: now)
    }

    /// After a decision's disarm, when it reopened the lid guard's lost
    /// connection: Policy decided on the lost connection, so the reading
    /// would show a stale reason (#72). If it's the guard's first open since
    /// launch, the watchdog's health is stale too, so the watchdog wait
    /// starts. Otherwise Policy runs once more on the same reading with the
    /// guard healthy, so a busy agent arms on it. Once only, so a guard that
    /// loses each fresh connection can't loop; a disarm that leaves the
    /// guard unhealthy decides as before.
    private func followRestoredHealth(from healthBefore: GuardHealth, at now: Date) {
        guard healthBefore != .ok, controller.health == .ok else { return }
        if awaitingLidGuard {
            awaitWatchdog()
        } else if let reading = lastReading {
            applyToController(policyDecision(on: reading, at: now), at: now)
        }
    }

    /// Once armed, the user's disarm has been overtaken, unless it still
    /// holds off a busy agent, and an expired override is no longer the latest
    /// disarm reason.
    private func settle(at now: Date) {
        // The session log says when the app disarmed, and why.
        _ = perform(recorder.observe(controller.state, at: now))
        guard case .armed = controller.state else { return }
        heldOff?.armedSince = true
        if activeOverride(at: now) == nil { override = nil }
    }

    /// Reads agent activity from `snapshot`, nil when it couldn't be read, and
    /// decides nothing: what comes next goes by it. While the launch pass waits
    /// for the watchdog, every reading comes here, so each agent's hold-off
    /// counts from the reading that last saw it active (#92).
    public func readAgents(from snapshot: SystemSnapshot?, at now: Date) {
        agents = if let snapshot { .read(detector.busyAgents(in: snapshot, at: now)) } else { .unreadable }
        alsoKeepingAwake =
            snapshot.map {
                detector.otherKeepAwakeRequests(in: $0, excluding: ownPID)
            } ?? []
        if let snapshot, case .read(let busy) = agents {
            agentsRead = true
            heldOffLog += heldOff?.read(busy: busy, processes: snapshot.processes) ?? []
        } else {
            forgetUnwatchedAgents()
        }
    }

    /// Without a new reading, an agent no longer on the watched list stops
    /// counting as busy, and being held off, as it would at one. One added to
    /// the list waits for a reading.
    private func forgetUnwatchedAgents() {
        let watched = Set(detector.watched.map(\.name))
        if case .read(let busy) = agents { agents = .read(busy.filter { watched.contains($0.name) }) }
        heldOffLog += heldOff?.releaseUnwatched(watching: watched) ?? []
    }

    /// Reads the safety inputs fresh for each decision, folds them into the
    /// clocks, and sets or ends the safety latch.
    private func policyDecision(at now: Date) -> Decision {
        policyDecision(on: safetyReading(at: now), at: now)
    }

    /// Policy on a reading already folded in, with the guard's health now.
    private func policyDecision(on reading: SafetyReading, at now: Date) -> Decision {
        var snapshot = PolicySnapshot(
            agents: agents, guardHealth: controller.health, watchdog: watchdog, override: override,
            userDisarm: heldOff?.userDisarm, lidClosed: reading.lidClosed, power: reading.power,
            thermal: reading.thermal, settings: sensors.settings(), capClockStart: clocks.capClockStart,
            thermalSeriousSince: clocks.thermalSeriousSince, warmSince: clocks.warmSince, latch: latch,
            deskMode: deskMode, now: now)
        // Decided apart from the reason shown, so a rule that fires behind a
        // higher-ranked failure still latches. The latch keeps the first rule,
        // but a real one replaces a latch that couldn't be read, so it's
        // journaled. The same decision uses the new latch.
        if latch == nil || latch == .unreadable, let rule = Policy.latchingRule(snapshot) {
            setLatch(rule, at: now)
            snapshot.latch = latch
        }
        return Policy.decide(snapshot)
    }

    /// Reads the lid, power and thermal state, retries a latch that couldn't
    /// be journaled, folds them into the clocks, and ends the latch on a
    /// reading with the lid open.
    private func safetyReading(at now: Date) -> SafetyReading {
        let lidClosed = sensors.lidClosed()
        // First, so the reading that lands it already ends the session as
        // usual.
        if lidClosed != false, let pending = latchWritePending { journal(pending) }
        let power = sensors.power()
        // An unknown lid counts as closed; an unreadable display list isn't
        // desk mode.
        deskMode = lidClosed != false && power?.onAC == true && sensors.externalDisplayIsPresent() == true
        // While the latch isn't on disk, a disarm keeps the session too, so
        // its open-session journal still holds it: a relaunch in the same
        // boot resumes it and the battery cap fires again at once (#74).
        let failClosed =
            if case .disarmed(let reason) = controller.state {
                reason.isFailure || resumingSession || latchWritePending != nil
            } else {
                false
            }
        let reading = SafetyReading(
            lidClosed: lidClosed, power: power, thermal: sensors.thermal(), deskMode: deskMode,
            armed: controller.state.isArmed, failClosed: failClosed, now: now)
        clocks.fold(reading)
        lastReading = reading
        heldOffLog += heldOff?.lid(closed: lidClosed) ?? []
        recordSession(reading)
        if lidClosed == false { endLatch() }
        return reading
    }

    /// The lid-open summary due since the last call, if any.
    public func takeLidOpenSummary() -> LidOpenSummary? {
        defer { lidOpenSummary = nil }
        return lidOpenSummary
    }

    /// macOS is going to sleep: the first sleep after a disarm is when the
    /// Mac slept, for the lid-open summary and the session log.
    public func systemWillSleep(at now: Date) {
        _ = perform(recorder.systemWillSleep(at: now))
    }

    /// Journals, records and summarises the lid-closed session after a
    /// reading, and retries a journal write or clear that failed.
    private func recordSession(_ reading: SafetyReading) {
        let journaled = perform(recorder.fold(reading, clocks: clocks, state: controller.state))
        if openSessionWritePending, !journaled, let open = recorder.open {
            journalOpenSession(open)
        } else if openSessionClearPending, clocks.sessionStart == nil {
            clearOpenSession()
        }
    }

    /// Returns whether the open session was journaled.
    private func perform(_ effects: [SessionRecorder.Effect]) -> Bool {
        var journaled = false
        // A record the log declines (the app having stopped, or a session
        // resumed from a journal that couldn't be cleared, after a complete
        // record of the same start) gets no summary either, so the menu line
        // stays the complete one, nor is it recorded again with when the Mac
        // slept. This set covers a summary from the same fold; the recorder
        // forgets the session for a sleep or a lid opening at a later one.
        var declined: Set<Date> = []
        for effect in effects {
            switch effect {
            case .journal(let session):
                journalOpenSession(session)
                journaled = true
            case .clearJournal:
                openSessionWritePending = false
                clearOpenSession()
            case .record(let session, let resumed):
                if !record(session, resumed: resumed) {
                    declined.insert(session.start)
                    recorder.declined(session)
                }
            case .summary(let summary):
                if !declined.contains(summary.session.start) { lidOpenSummary = summary }
            }
        }
        return journaled
    }

    /// False when the log declines it. One that couldn't be written still
    /// counts as kept, for its summary.
    @discardableResult
    private func record(_ session: LidClosedSession, resumed: Bool) -> Bool {
        do {
            let recorded = try sessionLog.record(session, resumed: resumed)
            if recorded { sessionsRecorded += 1 }
            return recorded
        } catch {
            Self.logger.error("couldn't add the lid-closed session to the session log")
            return true
        }
    }

    private func journalOpenSession(_ session: OpenSession) {
        do {
            try openSessionJournal.write(session)
            openSessionWritePending = false
            openSessionClearPending = false
        } catch {
            // Once per failure, not at every retry.
            if !openSessionWritePending {
                Self.logger.error("couldn't journal the lid-closed session; retrying while it lasts")
            }
            openSessionWritePending = true
        }
    }

    private func clearOpenSession() {
        do {
            try openSessionJournal.clear()
            openSessionClearPending = false
        } catch {
            if !openSessionClearPending {
                Self.logger.error("couldn't clear the journaled lid-closed session; retrying")
            }
            openSessionClearPending = true
        }
    }

    /// Holds even when it can't be journaled (fail closed).
    private func setLatch(_ rule: SafetyRule, at now: Date) {
        latch = .rule(rule)
        latchClearPending = false
        journal(SafetyLatch(rule: rule, setAt: now))
    }

    private func journal(_ entry: SafetyLatch) {
        do {
            try latchJournal.write(entry)
            latchWritePending = nil
        } catch {
            // Once per entry, not at every retry.
            if latchWritePending != entry {
                Self.logger.error("couldn't journal the safety latch; it holds, and the write is retried")
            }
            latchWritePending = entry
        }
    }

    /// A reading showed the lid open.
    private func endLatch() {
        latchWritePending = nil
        guard latch != nil || latchClearPending else { return }
        latch = nil
        do {
            try latchJournal.clear()
            latchClearPending = false
        } catch {
            // Once per failure, not at every retry.
            if !latchClearPending {
                Self.logger.error("couldn't clear the journaled safety latch; retrying while the lid is open")
            }
            latchClearPending = true
        }
    }
}
