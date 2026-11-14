import Foundation

/// Turns the displays off and reads the display state display-off depends on
/// (ADR-0008). Runs as the user; nothing here needs root.
public protocol DisplayPower: Sendable {
    /// Asks macOS to sleep every display now, external ones included.
    func sleepDisplays()
    /// Whether a display other than the built-in one is online, asleep or
    /// not; nil when the display list can't be read.
    func externalDisplayIsPresent() -> Bool?
    /// Whether the built-in display is asleep; nil when it can't be read.
    func builtInDisplayIsAsleep() -> Bool?
}

/// Turns the display off when the lid closes while armed (ADR-0008), and
/// again whenever the screens wake with the lid still closed. About 2 s later
/// it checks the built-in display and retries once; if it's still on, the app
/// stays armed and warns. Times are passed in; the app's timer calls
/// `checkIfDue(armed:lidClosed:at:)` at `nextCheck`.
@MainActor
public final class DisplayOffController {
    /// How long after turning the displays off it checks the built-in one.
    public static let checkDelay: TimeInterval = 2

    /// The display stayed on after the retry, or the display list couldn't be
    /// read to turn it off. The app stays armed and shows the warning: a
    /// deliberate exception to fail closed.
    public private(set) var displayStayedOn = false
    /// When the app's timer should call `checkIfDue(armed:lidClosed:at:)`;
    /// nil when no check is pending.
    public private(set) var nextCheck: Date?

    private let display: any DisplayPower
    private var retried = false

    public init(display: any DisplayPower) {
        self.display = display
    }

    public func lidClosed(armed: Bool, at now: Date) {
        guard armed else { return }
        turnOff(at: now)
    }

    /// The screens woke. With the lid still closed, it turns them off again.
    /// Pass nil when the lid state can't be read; that leaves them alone.
    public func screensWoke(armed: Bool, lidClosed: Bool?, at now: Date) {
        guard armed, lidClosed == true else { return }
        turnOff(at: now)
    }

    /// The lid opened, so a pending check no longer applies. The warning
    /// stays until a later check succeeds or the user dismisses it.
    public func lidOpened() {
        nextCheck = nil
        retried = false
    }

    /// The app disarmed, so nothing is pending, as with re-applies. The
    /// warning stays until a later check succeeds or the user dismisses it.
    public func disarmed() {
        nextCheck = nil
        retried = false
    }

    /// The app's timer reached `nextCheck`. Pass nil when the lid state
    /// can't be read.
    public func checkIfDue(armed: Bool, lidClosed: Bool?, at now: Date) {
        guard let due = nextCheck, due <= now else { return }
        nextCheck = nil
        // An open lid lights the panel anyway, and one that may be open
        // mustn't be blanked or warned about.
        guard armed, lidClosed == true else { return }
        // A display that can't be read counts as still on.
        if display.builtInDisplayIsAsleep() == true {
            displayStayedOn = false
            return
        }
        if retried {
            displayStayedOn = true
        } else {
            retried = true
            sleepDisplays(at: now)
        }
    }

    /// The user has seen the warning. Otherwise it lasts, through lid open
    /// and disarming, until a later check finds the display asleep.
    public func dismissDisplayStayedOn() {
        displayStayedOn = false
    }

    private func turnOff(at now: Date) {
        retried = false
        sleepDisplays(at: now)
    }

    /// Sleeps the displays and schedules the check. With an external display
    /// present it would sleep a display the user may be working on, so that
    /// stands in for desk mode (ADR-0008). Read fresh each time; a list that
    /// can't be read leaves the displays alone too, but warns, since the
    /// built-in panel may be lit.
    private func sleepDisplays(at now: Date) {
        switch display.externalDisplayIsPresent() {
        case false?: break
        case true?: return
        case nil:
            displayStayedOn = true
            return
        }
        display.sleepDisplays()
        nextCheck = now + Self.checkDelay
    }
}
