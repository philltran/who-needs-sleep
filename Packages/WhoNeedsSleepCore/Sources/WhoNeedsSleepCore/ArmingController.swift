import Foundation
import os

/// Drives the LidGuard from Policy decisions.
///
/// Arming writes the journal, then takes the keep-awake request, then sets the
/// flag; disarming releases the request only once the flag is cleared, then
/// clears the journal. If any step of arming fails, it disarms (fail closed).
/// A clear that fails keeps the request and the journal and is retried on
/// every later decision until it succeeds.
///
/// While armed it re-applies the flag on a schedule (ADR-0007): a burst after
/// each event that can clear the flag, and a blind backstop every 5 s. Times
/// are passed in; the app's timer calls `reapplyIfDue(at:)` at `nextReapply`.
@MainActor
public final class ArmingController {
    /// When re-applies follow an event, after the immediate one.
    public static let burst: [TimeInterval] = [0.5, 1, 2, 5]
    public static let backstopInterval: TimeInterval = 5
    /// A timer tick this long after the previous one means the Mac slept in
    /// between, so it counts as a wake. The timer never waits longer than one
    /// backstop interval, so twice that can't be ordinary timer slack or App
    /// Nap coalescing. This is the fallback for a DarkWake that sends no wake
    /// message; a false wake only costs one extra burst.
    public static let wakeGap: TimeInterval = 2 * backstopInterval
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
    /// Every reason lasts until the app relaunches.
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

    public func apply(_ decision: Decision, at now: Date) {
        switch decision {
        case .armed(let reason):
            arm(reason, at: now)
        case .disarmed(let reason):
            disarm(reason)
        }
    }

    /// Launch-time cleanup (ADR-0007), from the first decision and whatever
    /// an earlier run left in the journal. Disarming here clears the flag
    /// unconditionally, in case an earlier run crashed while armed; clearing
    /// a flag that isn't set changes nothing.
    public func launch(_ decision: Decision, at now: Date) {
        let stale: LaunchJournal
        do {
            stale = try journal.read().map(LaunchJournal.found) ?? .empty
        } catch {
            stale = .unreadable
        }
        // An earlier run may have left the flag set either way.
        flagMayBeSet = true
        journalMayExist = true
        switch LaunchReconciliation.decide(journal: stale, decision: decision, at: now) {
        case .arm(let reason, let since):
            armedSince = since
            arm(reason, at: now)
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

    private func arm(_ reason: ArmingReason, at now: Date) {
        if case .armed = state {
            // Already armed: the schedule re-applies, so only a new reason
            // needs recording.
            if state != .armed(reason), record(reason, at: now) { state = .armed(reason) }
            return
        }
        guard record(reason, at: now) else { return }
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
    private func record(_ reason: ArmingReason, at now: Date) -> Bool {
        do {
            try journal.write(JournalEntry(armedAt: armedSince ?? now, reason: reason))
        } catch {
            disarm(.journalUnwritable)
            return false
        }
        journalMayExist = true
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
        if flagMayBeSet {
            do {
                try lidGuard.disarm()
                flagMayBeSet = false
            } catch {
                // Still possibly set; the next decision retries.
            }
        }
        if holdsRequest, !flagMayBeSet {
            keepAwake.release()
            holdsRequest = false
        }
        if journalMayExist, !flagMayBeSet {
            do {
                try journal.clear()
                journalMayExist = false
            } catch {
                // A journal left behind only makes the next launch disarm,
                // which it does anyway, so the clear is retried, not fatal.
                Self.logger.error("couldn't clear the arming journal: \(String(describing: error), privacy: .public)")
            }
        }
        armedSince = nil
        state = .disarmed(reason)
    }
}
