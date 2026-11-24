import Foundation
import os

/// Drives the LidGuard from Policy decisions.
///
/// Arming writes the journal, then takes the keep-awake request, then sets the
/// flag; disarming releases the request only once the flag is cleared, then
/// clears the journal. If any step of arming fails, it disarms (fail closed).
/// A clear that fails keeps the journal and is retried on every later decision
/// until it succeeds. It keeps the request too, unless the clear failed even
/// on a fresh connection (`LidGuardError.reconnectFailed`): then the request
/// is released so idle sleep can still take the Mac down.
///
/// While armed it re-applies the flag on a schedule (ADR-0007): a burst after
/// each event that can clear the flag, and a blind backstop every 5 s. Times
/// are passed in; the app's timer calls `reapplyIfDue(at:)` at `nextReapply`.
@MainActor
public final class ArmingController {
    /// When re-applies follow an event, after the immediate one.
    public static let burst: [TimeInterval] = [0.5, 1, 2, 5]
    public nonisolated static let backstopInterval: TimeInterval = 5
    /// A timer tick this long after the previous one means the Mac slept in
    /// between, so it counts as a wake. The timer never waits longer than one
    /// backstop interval, so twice that can't be ordinary timer slack or App
    /// Nap coalescing. This is the fallback for a DarkWake that sends no wake
    /// message; a false wake only costs one extra burst.
    public nonisolated static let wakeGap: TimeInterval = 2 * backstopInterval
    /// Failed re-applies in a row that make the guard's health "can't confirm".
    public nonisolated static let failedReapplyLimit = 3
    private nonisolated static let logger = Logger(subsystem: "dev.who-needs-sleep.app", category: "arming")

    /// What the app is actually doing, which differs from the last decision
    /// when arming failed.
    public private(set) var state: Decision = .disarmed(.noBusyAgent)
    /// When the current arming began; nil while disarmed.
    public private(set) var armedSince: Date?
    /// The last attempt to clear the flag failed, so it may still be set. The
    /// next decision retries.
    public var disarmFailed: Bool {
        guard case .disarmed = state else { return false }
        return flagMayBeSet
    }
    /// The last guard failure, kept across re-arming so the app can show it
    /// after the wake, until the user dismisses it. A new one replaces it.
    public private(set) var guardFailure: GuardFailure?
    /// The first reason the guard can't confirm it keeps the flag set, or ok.
    /// A lost connection lasts until a fresh one opens; every other reason
    /// lasts until the app relaunches.
    public var health: GuardHealth {
        for health in [lidGuard.health, eventSourceHealth, reapplyHealth] where health != .ok {
            return health
        }
        return .ok
    }
    /// When the next scheduled re-apply is due; nil while disarmed.
    public var nextReapply: Date? {
        guard case .armed = state else { return nil }
        return (pendingBurst + [nextBackstop].compactMap { $0 }).min()
    }

    private let lidGuard: any LidGuard
    private let keepAwake: any KeepAwakeRequest
    private let journal: any ArmingJournal
    private var holdsRequest = false
    /// True from the first arm attempt until a disarm succeeds.
    private var flagMayBeSet = false
    /// True from a journal write (or launch) until the journal is cleared.
    private var journalMayExist = false
    /// The last entry written, or found at launch.
    private var journaled: JournalEntry?
    private var pendingBurst: [Date] = []
    private var nextBackstop: Date?
    /// The last re-apply event or timer tick while armed, for spotting a wake.
    private var lastTick: Date?
    private var failedReapplies = 0
    private var reapplyHealth = GuardHealth.ok
    private var eventSourceHealth = GuardHealth.ok

    public init(lidGuard: any LidGuard, keepAwake: any KeepAwakeRequest, journal: any ArmingJournal) {
        self.lidGuard = lidGuard
        self.keepAwake = keepAwake
        self.journal = journal
    }

    /// `override` is the manual override that hasn't ended, journaled even
    /// while a busy agent is the reason, and `sessionStart` the lid-closed
    /// session's, journaled with it.
    public func apply(
        _ decision: Decision, override: ManualOverride? = nil, sessionStart: Date? = nil, at now: Date
    ) {
        switch decision {
        case .armed(let reason):
            arm(reason, override: override, sessionStart: sessionStart, at: now)
        case .disarmed(let reason):
            disarm(reason)
        }
    }

    /// What an earlier run left in the journal, read at launch before the
    /// first decision, since an override in it can be the arming reason.
    public func readJournalAtLaunch() -> LaunchJournal {
        do {
            return try journal.read().map(LaunchJournal.found) ?? .empty
        } catch {
            return .unreadable
        }
    }

    /// Launch-time cleanup for a decision that doesn't need the journal.
    public func launch(_ decision: Decision, at now: Date) {
        launch(decision, journal: readJournalAtLaunch(), at: now)
    }

    /// Launch-time cleanup (ADR-0007), from the first decision and whatever
    /// an earlier run left in the journal (`stale`, from
    /// `readJournalAtLaunch()`). Disarming here clears the flag
    /// unconditionally, in case an earlier run crashed while armed; clearing
    /// a flag that isn't set changes nothing. `bootedAt` (nil when it can't
    /// be read) decides whether a re-arm keeps the journaled `armedAt`.
    public func launch(
        _ decision: Decision, override: ManualOverride? = nil, sessionStart: Date? = nil, bootedAt: Date? = nil,
        journal stale: LaunchJournal, at now: Date
    ) {
        // An earlier run may have left the flag set either way.
        flagMayBeSet = true
        journalMayExist = true
        // So a clear that fails can still take an override out of it.
        if case .found(let entry) = stale { journaled = entry }
        switch LaunchReconciliation.decide(journal: stale, decision: decision, bootedAt: bootedAt, at: now) {
        case .arm(let reason, let since):
            armedSince = since
            arm(reason, override: override, sessionStart: sessionStart, at: now)
        case .disarm(let reason):
            disarm(reason)
        }
    }

    /// An event that can clear the flag happened: re-applies now and again
    /// over the next 5 s. Ignored while disarmed.
    public func reapplyEvent(at now: Date) {
        guard case .armed = state else { return }
        pendingBurst += Self.burst.map { now + $0 }
        lastTick = now
        reapply()
    }

    /// Re-applies once if any burst step or the backstop is due by `now`. A
    /// tick more than `wakeGap` after the last one starts a wake burst.
    public func reapplyIfDue(at now: Date) {
        guard case .armed = state else { return }
        var due = false
        if let last = lastTick, now.timeIntervalSince(last) > Self.wakeGap {
            pendingBurst += Self.burst.map { now + $0 }
            due = true
        }
        lastTick = now
        if pendingBurst.contains(where: { $0 <= now }) {
            pendingBurst.removeAll { $0 <= now }
            due = true
        }
        if let backstop = nextBackstop, backstop <= now {
            nextBackstop = now + Self.backstopInterval
            due = true
        }
        if due { reapply() }
    }

    /// macOS is about to sleep. While armed with the lid closed, that means
    /// the guard failed: a safety rule's disarm would have come first. Pass
    /// nil when the lid state can't be read; while armed that counts too.
    public func systemWillSleep(lidClosed: Bool?, at now: Date) {
        guard case .armed(let reason) = state else { return }
        switch lidClosed {
        case true?: guardFailure = GuardFailure(sleptAt: now, reason: reason, lidState: .closed)
        case nil: guardFailure = GuardFailure(sleptAt: now, reason: reason, lidState: .unknown)
        case false?: break
        }
    }

    /// The user has seen the guard failure.
    public func dismissGuardFailure() {
        guardFailure = nil
    }

    /// One of the events that trigger a re-apply couldn't be watched, so the
    /// guard can't confirm it would catch every way the flag is cleared.
    public func eventSourceFailed(_ source: String) {
        if eventSourceHealth == .ok {
            eventSourceHealth = .cannotConfirm(.eventSourceUnregistered(source))
        }
    }

    /// Clears the flag on the way out, unconditionally like at launch.
    public func disarmForQuit() {
        flagMayBeSet = true
        journalMayExist = true
        disarm(.quit)
    }

    private func arm(_ reason: ArmingReason, override: ManualOverride?, sessionStart: Date?, at now: Date) {
        if case .armed = state {
            // Already armed: the schedule re-applies, so only a new reason,
            // override or lid-closed session needs recording. A session's
            // start leaves the entry when it ends, so the next session isn't
            // given it.
            if state != .armed(reason) || override != journaled?.override || sessionStart != journaled?.sessionStart,
                record(reason, override: override, sessionStart: sessionStart, at: now)
            {
                state = .armed(reason)
            }
            return
        }
        guard record(reason, override: override, sessionStart: sessionStart, at: now) else { return }
        if !holdsRequest {
            guard keepAwake.acquire() else {
                disarm(.keepAwakeRequestFailed)
                return
            }
            holdsRequest = true
        }
        flagMayBeSet = true
        do {
            try lidGuard.arm()
        } catch {
            disarm(.lidGuardFailed)
            return
        }
        if armedSince == nil { armedSince = now }
        nextBackstop = now + Self.backstopInterval
        lastTick = now
        state = .armed(reason)
    }

    /// Writes the journal; if it can't, disarms (fail closed).
    @discardableResult
    private func record(_ reason: ArmingReason, override: ManualOverride?, sessionStart: Date?, at now: Date) -> Bool {
        let entry = JournalEntry(
            armedAt: armedSince ?? now, reason: reason, expectedEnd: reason.end, override: override,
            sessionStart: sessionStart)
        do {
            try journal.write(entry)
        } catch {
            disarm(.journalUnwritable)
            return false
        }
        journalMayExist = true
        journaled = entry
        return true
    }

    /// Sets the flag again. It changes nothing if the flag is still set, and
    /// restores it if macOS cleared it.
    private func reapply() {
        guard health == .ok else { return }
        do {
            try lidGuard.arm()
            failedReapplies = 0
        } catch {
            failedReapplies += 1
            if failedReapplies >= Self.failedReapplyLimit {
                reapplyHealth = .cannotConfirm(.reapplyFailed)
            }
        }
    }

    private func disarm(_ reason: DisarmReason) {
        // Disarm wins every race: nothing scheduled runs after this.
        pendingBurst = []
        nextBackstop = nil
        lastTick = nil
        failedReapplies = 0
        // Set once even a fresh connection couldn't clear the flag.
        var reconnectFailed = false
        if flagMayBeSet {
            do throws(LidGuardError) {
                try lidGuard.disarm()
                flagMayBeSet = false
            } catch .reconnectFailed {
                // Still possibly set, and the next decision retries, but
                // holding the request too would keep idle sleep from taking
                // the Mac down as well.
                reconnectFailed = true
            } catch {
                // Still possibly set; the next decision retries.
            }
        } else if lidGuard.health != .ok {
            // Nothing to clear, so no call would reopen a lost connection,
            // and without one the app could never arm again.
            lidGuard.reconnectIfNeeded()
        }
        if holdsRequest, !flagMayBeSet || reconnectFailed {
            if flagMayBeSet {
                Self.logger.error(
                    "couldn't clear the lid-sleep flag on a fresh connection either; releasing the keep-awake request")
            }
            keepAwake.release()
            holdsRequest = false
        }
        if journalMayExist, !flagMayBeSet {
            do {
                try journal.clear()
                journalMayExist = false
                journaled = nil
            } catch {
                // A journal left behind only makes the next launch disarm,
                // which it does anyway, so the clear is retried, not fatal.
                Self.logger.error("couldn't clear the arming journal: \(String(describing: error), privacy: .public)")
                forgetJournaledOverride()
            }
        }
        armedSince = nil
        state = .disarmed(reason)
    }

    /// A journaled override would resume at the next launch, so one that
    /// can't be cleared is written out of the entry instead (fail closed).
    private func forgetJournaledOverride() {
        guard var entry = journaled, entry.override != nil else { return }
        entry.override = nil
        do {
            try journal.write(entry)
            journaled = entry
        } catch {
            Self.logger.error("couldn't remove the manual override from the arming journal either")
        }
    }
}

extension ArmingReason {
    /// When arming for this reason ends on its own; nil while it lasts as
    /// long as its reason.
    var end: Date? {
        switch self {
        case .agent: nil
        case .manualOverride(let end): end
        }
    }
}
