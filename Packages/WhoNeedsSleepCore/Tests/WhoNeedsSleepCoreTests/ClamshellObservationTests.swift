import CoreFoundation
import Foundation
import Testing
import WhoNeedsSleepCore

/// The LidGuard observed-state seam: the `AppleClamshellCausesSleep` registry
/// value in, armed / disarmed / can't confirm out.
@Suite("Clamshell observed state")
struct ClamshellObservationTests {
    @Test("lid would not sleep the Mac reads as armed")
    func causesSleepNoIsArmed() {
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: kCFBooleanFalse) == .armed)
    }

    @Test("lid would sleep the Mac reads as disarmed")
    func causesSleepYesIsDisarmed() {
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: kCFBooleanTrue) == .disarmed)
    }

    @Test("a missing property can't be confirmed")
    func missingCannotConfirm() {
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: nil) == .cannotConfirm)
    }

    @Test("a value that isn't a boolean can't be confirmed")
    func nonBooleanCannotConfirm() {
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: "No" as CFString) == .cannotConfirm)
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: NSNumber(value: 0 as Int)) == .cannotConfirm)
        #expect(ClamshellFlagLidGuard.observedState(clamshellCausesSleep: [kCFBooleanFalse] as CFArray) == .cannotConfirm)
    }
}
