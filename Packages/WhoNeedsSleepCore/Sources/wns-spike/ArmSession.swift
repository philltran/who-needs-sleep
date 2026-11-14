import Foundation
import IOKit.ps
import WhoNeedsSleepCore

struct ArmOptions {
    /// Disarms after this long; nil runs until stopped. Bounded by `arm` parsing.
    var duration: TimeInterval?
    /// How often the observed state is read while armed.
    var poll: TimeInterval = 1
    /// Re-arm when the flag is observed cleared, instead of only logging it.
    var reapply = false
    /// Re-arm each time the power source changes, without waiting for the
    /// observed state: the registry value can lag the flag.
    var reapplyOnPower = false
    /// Re-arm after the Mac wakes, which powerd may clear the flag on.
    var reapplyOnWake = false
    /// Posted when the power source changes; `--dry-run` uses a private name.
    var powerNotifyName = kIOPSNotifyPowerSource
    /// False for `--dry-run`, where no registry value is read.
    var readsRegistry = true
}

/// Holds the Mac armed until Ctrl-C, Ctrl-\, SIGTERM, SIGHUP or the optional
/// duration ends, then disarms. Every exit path goes through `finish`.
///
/// A crash or SIGKILL can't be caught, so it leaves the flag set. Run
/// `wns-spike disarm` (or reboot) afterwards.
@MainActor
final class ArmSession {
    private let lidGuard: any ObservableLidGuard
    private let assertion: SleepAssertion
    private let systemSleepAssertion: SleepAssertion?
    private let options: ArmOptions
    private var sources: [any DispatchSourceProtocol] = []
    private var lastLogged: (state: LidGuardState, at: Date)?
    private var lastCheck = Date()
    /// A check this much later than the poll interval means the Mac slept.
    private static let wakeGapMargin: TimeInterval = 1
    private static let reapplyBurstDelays: [TimeInterval] = [0.5, 1, 2, 5]

    init(lidGuard: any ObservableLidGuard, assertion: SleepAssertion, systemSleepAssertion: SleepAssertion?, options: ArmOptions) {
        self.lidGuard = lidGuard
        self.assertion = assertion
        self.systemSleepAssertion = systemSleepAssertion
        self.options = options
    }

    func run() -> Never {
        // Catch signals before arming, so one arriving mid-arm still disarms.
        let signals = [(SIGINT, "SIGINT"), (SIGTERM, "SIGTERM"), (SIGHUP, "SIGHUP"), (SIGQUIT, "SIGQUIT")]
        for (signalNumber, name) in signals {
            signal(signalNumber, SIG_IGN)
            handle(DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)) {
                $0.finish(reason: "received \(name)", exitCode: 0)
            }
        }

        if lidGuard.observedState() == .armed {
            log("note: already reads armed before arming (a leftover flag, or macOS desk mode)")
        }

        do {
            try lidGuard.arm()
        } catch {
            finish(reason: "arm failed: \(error)", exitCode: 1)
        }

        let state = lidGuard.observedState()
        guard state == .armed else {
            // Fail closed: never stay "armed" without reading it back.
            finish(reason: "arm not confirmed, observed \(describe(state))", exitCode: 1)
        }
        log("armed: closing the lid will not sleep the Mac. Ctrl-C to disarm.")
        log("polling every \(options.poll) s; \(options.reapply ? "re-applying" : "only logging") if the flag is cleared")
        lastLogged = (state, Date())

        if options.reapplyOnPower {
            guard watchPowerSourceChanges(notifyName: options.powerNotifyName, { [self] in powerSourceChanged() })
            else {
                finish(reason: "couldn't watch for power-source changes", exitCode: 1)
            }
            log("re-applying on every power-source change")
        }
        if options.reapplyOnWake {
            log("re-applying after every wake")
        }

        lastCheck = Date()
        let check = DispatchSource.makeTimerSource(queue: .main)
        check.schedule(deadline: .now() + options.poll, repeating: options.poll)
        handle(check) { $0.checkObservedState() }

        if let duration = options.duration {
            log("will disarm in \(Int(duration)) s")
            let end = DispatchSource.makeTimerSource(queue: .main)
            end.schedule(deadline: .now() + duration)
            handle(end) { $0.finish(reason: "duration ended", exitCode: 0) }
        }

        dispatchMain()
    }

    /// Runs `action` on the main actor whenever `source` fires, and keeps the
    /// source alive for the session.
    private func handle(_ source: any DispatchSourceProtocol, _ action: @escaping @MainActor (ArmSession) -> Void) {
        source.setEventHandler {
            MainActor.assumeIsolated { action(self) }
        }
        source.resume()
        sources.append(source)
    }

    private func checkObservedState() {
        let now = Date()
        let sinceLastCheck = now.timeIntervalSince(lastCheck)
        lastCheck = now
        if options.reapplyOnWake, sinceLastCheck > options.poll + Self.wakeGapMargin {
            log("woke: no check for \(Int(sinceLastCheck)) s")
            reapplyBurst(after: "wake")
        }

        let state = lidGuard.observedState()
        switch state {
        case .cannotConfirm:
            finish(reason: "observed state can't be confirmed", exitCode: 1)
        case .disarmed where options.reapply:
            log("observed: \(describe(state)), flag cleared while armed; re-applying")
            reapply()
        case .armed, .disarmed:
            // Without --reapply a cleared flag is logged and the session keeps
            // running. That is data-gathering for proof tests 2–3, not the
            // product's fail-closed behaviour (which disarms and warns).
            logIfChangedOrDue(state)
        }
    }

    private func reapply() {
        do {
            try lidGuard.arm()
        } catch {
            finish(reason: "re-apply failed: \(error)", exitCode: 1)
        }
        let state = lidGuard.observedState()
        guard state == .armed else {
            finish(reason: "re-apply not confirmed, observed \(describe(state))", exitCode: 1)
        }
        log("re-applied: \(describe(state))")
        lastLogged = (state, Date())
    }

    private func powerSourceChanged() {
        log("power source changed: \(providingPowerSource())")
        reapplyBurst(after: "power change")
    }

    /// powerd may clear the flag just after an event, so re-arm now and again
    /// over the next few seconds.
    private func reapplyBurst(after event: String) {
        rearmWithoutConfirming(after: event)
        for delay in Self.reapplyBurstDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
                MainActor.assumeIsolated { rearmWithoutConfirming(after: event) }
            }
        }
    }

    /// The observed state is only logged: right after a re-arm it can be stale.
    private func rearmWithoutConfirming(after event: String) {
        do {
            try lidGuard.arm()
        } catch {
            finish(reason: "re-apply after \(event) failed: \(error)", exitCode: 1)
        }
        log("re-applied after \(event); reads \(describe(lidGuard.observedState()))")
    }

    /// Logs every change of state, and the unchanged state every 10 s.
    private func logIfChangedOrDue(_ state: LidGuardState) {
        let now = Date()
        if let last = lastLogged, last.state == state, now.timeIntervalSince(last.at) < 10 {
            return
        }
        let cleared = state == .disarmed && lastLogged?.state == .armed
        log("observed: \(describe(state))\(cleared ? ", flag cleared while armed" : "")")
        lastLogged = (state, now)
    }

    private func finish(reason: String, exitCode: Int32) -> Never {
        // Disarm before any I/O, so nothing that goes wrong with output can
        // stop it.
        var disarmError: (any Error)?
        do {
            try lidGuard.disarm()
        } catch {
            disarmError = error
        }
        let state = lidGuard.observedState()
        assertion.release()
        systemSleepAssertion?.release()

        var code = exitCode
        log("disarmed: \(reason)")
        if let disarmError {
            logError("disarm failed: \(disarmError). Run `wns-spike disarm` or reboot.")
            code = 1
        }
        log("observed after disarm: \(describe(state))")
        if state != .disarmed {
            logError("not observed disarmed (macOS desk mode also reads armed). Check `wns-spike status`.")
            code = 1
        }
        exit(code)
    }

    private func describe(_ state: LidGuardState) -> String {
        stateDescription(state, readsRegistry: options.readsRegistry)
    }
}
