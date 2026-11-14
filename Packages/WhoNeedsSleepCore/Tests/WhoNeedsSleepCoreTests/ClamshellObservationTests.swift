import CoreFoundation
import Foundation
import IOKit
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

/// Which failed calls mean the connection to `IOPMrootDomain` is gone, which
/// makes the guard's health "can't confirm" at once rather than after 3 tries.
@Suite("Clamshell connection health")
struct ClamshellConnectionTests {
    @Test("a dead connection or server means the connection is lost")
    func deadConnectionIsLost() {
        #expect(ClamshellFlagLidGuard.meansConnectionLost(kernReturn: MACH_SEND_INVALID_DEST))
        #expect(ClamshellFlagLidGuard.meansConnectionLost(kernReturn: MIG_SERVER_DIED))
        #expect(ClamshellFlagLidGuard.meansConnectionLost(kernReturn: kIOReturnNotOpen))
    }

    @Test("a refused request is a failed call, not a lost connection")
    func refusedRequestIsNotLost() {
        #expect(!ClamshellFlagLidGuard.meansConnectionLost(kernReturn: kIOReturnNotPrivileged))
        #expect(!ClamshellFlagLidGuard.meansConnectionLost(kernReturn: kIOReturnError))
    }
}

/// The lid switch, from `AppleClamshellState`, which guard-failure detection
/// reads at will-sleep. Unlike `AppleClamshellCausesSleep` it isn't a decision
/// about sleep, only where the lid is.
@Suite("Lid state")
struct LidStateTests {
    @Test("the lid state reads as closed or open")
    func booleanReads() {
        #expect(ClamshellFlagLidGuard.lidClosed(clamshellState: kCFBooleanTrue) == true)
        #expect(ClamshellFlagLidGuard.lidClosed(clamshellState: kCFBooleanFalse) == false)
    }

    @Test("a missing or non-boolean lid state can't be read")
    func unreadable() {
        #expect(ClamshellFlagLidGuard.lidClosed(clamshellState: nil) == nil)
        #expect(ClamshellFlagLidGuard.lidClosed(clamshellState: NSNumber(value: 1 as Int)) == nil)
    }
}
