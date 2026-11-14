/// Drives the LidGuard from Policy decisions.
///
/// Arming takes the keep-awake request before setting the flag; disarming
/// releases the request only once the flag is cleared. If either step of
/// arming fails, it disarms (fail closed). A clear that fails keeps the request
/// and is retried on every later decision until it succeeds.
@MainActor
public final class ArmingController {
    /// What the app is actually doing, which differs from the last decision
    /// when arming failed.
    public private(set) var state: Decision = .disarmed(.noBusyAgent)
    /// The last attempt to clear the flag failed, so it may still be set. The
    /// next decision retries.
    public var disarmFailed: Bool {
        guard case .disarmed = state else { return false }
        return flagMayBeSet
    }

    private let lidGuard: any LidGuard
    private let keepAwake: any KeepAwakeRequest
    private var holdsRequest = false
    /// True from the first arm attempt until a disarm succeeds.
    private var flagMayBeSet = false

    public init(lidGuard: any LidGuard, keepAwake: any KeepAwakeRequest) {
        self.lidGuard = lidGuard
        self.keepAwake = keepAwake
    }

    public func apply(_ decision: Decision) {
        switch decision {
        case .armed(let reason):
            arm(reason)
        case .disarmed(let reason):
            disarm(reason)
        }
    }

    /// Clears the flag unconditionally, in case an earlier run crashed while
    /// armed (ADR-0007). Clearing a flag that isn't set changes nothing.
    public func disarmAtLaunch() {
        flagMayBeSet = true
        disarm(.noBusyAgent)
    }

    /// Clears the flag on the way out, unconditionally like at launch.
    public func disarmForQuit() {
        flagMayBeSet = true
        disarm(.quit)
    }

    private func arm(_ reason: ArmingReason) {
        if !holdsRequest {
            guard keepAwake.acquire() else {
                disarm(.keepAwakeRequestFailed)
                return
            }
            holdsRequest = true
        }
        flagMayBeSet = true
        // Setting the flag again while armed is a re-apply: it changes nothing
        // if the flag is still set, and restores it if macOS cleared it.
        do {
            try lidGuard.arm()
        } catch {
            disarm(.lidGuardFailed)
            return
        }
        state = .armed(reason)
    }

    private func disarm(_ reason: DisarmReason) {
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
        state = .disarmed(reason)
    }
}
