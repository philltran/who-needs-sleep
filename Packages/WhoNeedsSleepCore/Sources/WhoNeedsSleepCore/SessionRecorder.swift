import Foundation

/// Follows the lid-closed session the safety clocks track, after each
/// reading is folded in, and says what to journal, record and summarise.
struct SessionRecorder {
    enum Effect: Equatable {
        /// Journal the open session.
        case journal(OpenSession)
        /// The session ended: clear the open-session journal.
        case clearJournal
        /// Record the ended session in the session log, or record it again
        /// with when the Mac slept. `resumed` when it's the first record of
        /// a session resumed at launch, which never replaces a complete one.
        case record(LidClosedSession, resumed: Bool)
        /// The lid opened after a session that gets a summary.
        case summary(LidOpenSummary)
    }

    /// The open session, journaled while it lasts; nil outside one. A
    /// start-unknown one is never recorded.
    private(set) var open: OpenSession?
    /// The start of the session resumed at launch from an earlier run's
    /// journal, if one was.
    private var resumedStart: Date?
    /// The session's start as the clocks had it at the last reading.
    private var sessionStart: Date?
    private var batteryAtEnd: Int?
    /// The app's state at the last decision; nil until the launch pass has
    /// decided.
    private var state: Decision?
    /// The current disarmed stretch: since when, why, when the Mac was seen
    /// sleeping, and since when the app has had its current reason; nil
    /// while armed. A resumed session's journaled one carries through to the
    /// launch pass. Journaled with the open session.
    private var disarm: OpenSessionDisarm?
    /// How a resumed session ended if it ends before the launch pass has
    /// decided: the app stopped at about its last journaling, unless it
    /// journaled a disarm that isn't fail closed, which gives its true end.
    private var stoppedDisarm: SessionDisarm?
    /// The latest session that ended since a reading last showed the lid
    /// open.
    private var latest: LidClosedSession?

    init(resuming resumed: ResumedSession?) {
        switch resumed {
        case .known(let session):
            open = session
            resumedStart = session.start
            sessionStart = session.start
            stoppedDisarm = .appStopped(at: session.savedAt)
            disarm = session.disarm
        case .unknown(let earliestStart):
            open = .unknown(earliestStart: earliestStart)
            sessionStart = earliestStart
        case nil:
            break
        }
    }

    /// The app's state after a decision. A disarmed stretch keeps its
    /// first disarm's time, and its sleep, when the reason changes. So does
    /// the stretch a resumed session journaled, through the launch pass's
    /// decision, which then also keeps when it took on its reason, unless
    /// that was fail closed: the relaunch doesn't move the session's end.
    /// The open session is journaled with the stretch, or without it once
    /// the app arms.
    mutating func observe(_ state: Decision, at now: Date) -> [Effect] {
        guard state != self.state else { return [] }
        let launchPass = self.state == nil
        self.state = state
        if case .disarmed(let reason) = state {
            let since = if launchPass, let disarm, !disarm.failClosed { disarm.since } else { now }
            disarm = OpenSessionDisarm(
                stretch: disarm?.stretch.withReason(reason) ?? SessionDisarm(reason, at: now), since: since,
                failClosed: reason.isFailure)
        } else {
            disarm = nil
        }
        return journalingDisarm(at: now)
    }

    /// macOS is going to sleep. The first sleep in a disarmed stretch is
    /// when the Mac slept, for the session it ends, even one already
    /// recorded; an open one is journaled with it.
    mutating func systemWillSleep(at now: Date) -> [Effect] {
        guard var stretch = disarm?.stretch, stretch.sleptAt == nil else { return [] }
        stretch.sleptAt = now
        disarm?.stretch = stretch
        guard open == nil else { return journalingDisarm(at: now) }
        guard var session = latest, session.disarm?.at == stretch.at, session.disarm?.sleptAt == nil
        else { return [] }
        session.disarm?.sleptAt = now
        latest = session
        return [.record(session, resumed: false)]
    }

    /// Journals the open session with the current disarmed stretch, if that
    /// changes it. Not a start-unknown one, which is never recorded.
    private mutating func journalingDisarm(at now: Date) -> [Effect] {
        guard var session = open, !session.startUnknown, session.disarm != disarm else { return [] }
        session.disarm = disarm
        session.savedAt = now
        open = session
        return [.journal(session)]
    }

    /// The session log declined `session`'s record, so it isn't recorded
    /// again with when the Mac slept and gets no summary when the lid opens.
    mutating func declined(_ session: LidClosedSession) {
        if latest?.start == session.start { latest = nil }
    }

    /// After `clocks` has folded in `reading`, with the app in `state`.
    mutating func fold(_ reading: SafetyReading, clocks: SafetyClocks, state: Decision) -> [Effect] {
        var effects: [Effect] = []
        let battery = reading.power?.batteryPercent
        switch (sessionStart, clocks.sessionStart) {
        case (nil, let start?):
            let session = OpenSession(
                start: start, leftDeskMode: clocks.sessionLeftDeskMode, switchedToBattery: clocks.switchedToBattery,
                warmSince: clocks.warmSince, savedAt: reading.now, armingReason: state.armingReason,
                batteryAtStart: battery, peakThermal: reading.thermal)
            open = session
            batteryAtEnd = battery
            effects.append(.journal(session))
        case (_?, _?):
            guard var session = open else { break }
            let journaled = session
            session.leftDeskMode = clocks.sessionLeftDeskMode
            session.switchedToBattery = clocks.switchedToBattery
            session.warmSince = clocks.warmSince
            if session.batteryAtStart == nil { session.batteryAtStart = battery }
            if let thermal = reading.thermal { session.peakThermal = max(session.peakThermal ?? thermal, thermal) }
            if let battery { batteryAtEnd = battery }
            if session != journaled {
                session.savedAt = reading.now
                effects.append(.journal(session))
            }
            open = session
        case (_?, nil):
            if var session = open, !session.startUnknown {
                let (end, disarm) = ending(at: reading.now, state: state)
                // The reading that ends it counts, unless a disarm ended it
                // before.
                if end == reading.now {
                    if let thermal = reading.thermal { session.peakThermal = max(session.peakThermal ?? thermal, thermal) }
                    if let battery { batteryAtEnd = battery }
                }
                let ended = LidClosedSession(
                    start: session.start, end: end, armingReason: session.armingReason, disarm: disarm,
                    batteryAtStart: session.batteryAtStart, batteryAtEnd: batteryAtEnd,
                    peakThermal: session.peakThermal, deskMode: !session.leftDeskMode)
                latest = ended
                effects.append(.record(ended, resumed: ended.start == resumedStart))
            }
            open = nil
            batteryAtEnd = nil
            // A resumed stretch is the ended session's, so it doesn't carry
            // into the launch pass. Once that has decided, the stretch is the
            // app's own, kept for when the Mac sleeps.
            if self.state == nil { disarm = nil }
            effects.append(.clearJournal)
        case (nil, nil):
            break
        }
        sessionStart = clocks.sessionStart

        if reading.lidClosed == false, let session = latest {
            latest = nil
            if let summary = LidOpenSummary(session) { effects.append(.summary(summary)) }
        }
        return effects
    }

    /// When the session ended, at a reading at `now` in `state`, and the
    /// disarm in effect. A disarm that isn't fail closed ended it when the
    /// state last changed; otherwise this reading, with the lid open, did. A
    /// resumed session that ends before the launch pass has decided ended as
    /// its journaled disarm says, or, with none that isn't fail closed, with
    /// the app stopped.
    private func ending(at now: Date, state: Decision) -> (end: Date, disarm: SessionDisarm?) {
        guard self.state != nil else {
            if let ending = disarm?.ending { return (ending.end, ending.disarm) }
            return (now, stoppedDisarm)
        }
        guard case .disarmed = state, let disarm else { return (now, nil) }
        return (disarm.failClosed ? now : disarm.since, disarm.stretch)
    }
}

extension Decision {
    var armingReason: ArmingReason? {
        if case .armed(let reason) = self { reason } else { nil }
    }
}
