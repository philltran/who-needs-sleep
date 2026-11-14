import Foundation
import Synchronization
import Testing
import WhoNeedsSleepCore

/// Turning the display off on lid close while armed (ADR-0008): when to turn
/// it off, the check about 2 s later with one retry, and staying armed with a
/// warning when it stays on. Time is passed in, so the tests are the clock.
@MainActor
@Suite("Display off")
struct DisplayOffTests {
    let display = FakeDisplayPower()
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("closing the lid while armed turns the displays off")
    func lidCloseWhileArmed() {
        let displayOff = DisplayOffController(display: display)

        displayOff.lidClosed(armed: true, at: start)

        #expect(display.sleeps == 1)
    }

    @Test("closing the lid while disarmed, or with an external display, leaves the displays alone", arguments: [
        (armed: false, external: false),
        (armed: true, external: true),
        (armed: false, external: true),
    ])
    func lidCloseLeftAlone(armed: Bool, external: Bool) {
        let displayOff = DisplayOffController(display: display)
        display.externalDisplayPresent = external

        displayOff.lidClosed(armed: armed, at: start)

        #expect(display.sleeps == 0)
        #expect(displayOff.nextCheck == nil)
    }

    @Test("a display list that can't be read leaves the displays alone, and warns", arguments: [true, false])
    func unreadableDisplayListWarns(atLidClose: Bool) {
        let displayOff = DisplayOffController(display: display)
        display.externalDisplayPresent = nil

        if atLidClose {
            displayOff.lidClosed(armed: true, at: start)
        } else {
            displayOff.screensWoke(armed: true, lidClosed: true, at: start)
        }

        #expect(display.sleeps == 0)
        #expect(displayOff.nextCheck == nil)
        #expect(displayOff.displayStayedOn)
    }

    @Test("a display list that can't be read at the retry skips it, and warns")
    func unreadableDisplayListAtRetryWarns() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)

        display.externalDisplayPresent = nil
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)

        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == nil)
        #expect(displayOff.displayStayedOn)
    }

    @Test("the external display is read fresh each time: unplugged by the next screens-wake, the displays go off")
    func externalDisplayReadFresh() {
        let displayOff = DisplayOffController(display: display)
        display.externalDisplayPresent = true
        displayOff.lidClosed(armed: true, at: start)

        display.externalDisplayPresent = false
        displayOff.screensWoke(armed: true, lidClosed: true, at: start + 60)

        #expect(display.sleeps == 1)
    }

    @Test("about 2 s later it checks the built-in display, and stops there if it's asleep")
    func checkFindsAsleep() {
        let displayOff = DisplayOffController(display: display)
        display.reads(true)

        displayOff.lidClosed(armed: true, at: start)
        #expect(displayOff.nextCheck == start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)

        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == nil)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("a display still on at the check is retried once and checked again 2 s later")
    func retriesOnce() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false, true)

        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        #expect(display.sleeps == 2)
        #expect(displayOff.nextCheck == start + 4)

        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)
        #expect(display.sleeps == 2)
        #expect(displayOff.nextCheck == nil)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("a display still on after the retry, or unreadable, warns and waits for the next screens-wake", arguments: [
        false as Bool?, nil,
    ])
    func warnsAfterRetry(read: Bool?) {
        let displayOff = DisplayOffController(display: display)
        display.reads(read)

        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)

        #expect(displayOff.displayStayedOn)
        #expect(display.sleeps == 2)
        #expect(displayOff.nextCheck == nil)
    }

    @Test("screens waking with the lid still closed turn the displays off again, and success clears the warning")
    func screensWakeRetries() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false, false, true)
        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)
        #expect(displayOff.displayStayedOn)

        displayOff.screensWoke(armed: true, lidClosed: true, at: start + 60)
        #expect(display.sleeps == 3)
        #expect(displayOff.nextCheck == start + 62)

        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 62)
        #expect(!displayOff.displayStayedOn)
        #expect(displayOff.nextCheck == nil)
    }

    @Test("screens waking with the lid open, the lid state unknown, an external display or while disarmed leave the displays alone", arguments: [
        (armed: true, lidClosed: false as Bool?, external: false),
        (armed: true, lidClosed: nil, external: false),
        (armed: true, lidClosed: true, external: true),
        (armed: false, lidClosed: true, external: false),
    ])
    func screensWakeLeftAlone(armed: Bool, lidClosed: Bool?, external: Bool) {
        let displayOff = DisplayOffController(display: display)
        display.externalDisplayPresent = external

        displayOff.screensWoke(armed: armed, lidClosed: lidClosed, at: start)

        #expect(display.sleeps == 0)
        #expect(displayOff.nextCheck == nil)
    }

    @Test("the warning outlasts disarming, so it shows once the lid is open, until the user dismisses it")
    func warningLastsUntilDismissed() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)

        displayOff.lidClosed(armed: false, at: start + 60)
        displayOff.screensWoke(armed: false, lidClosed: false, at: start + 61)
        #expect(displayOff.displayStayedOn)

        displayOff.dismissDisplayStayedOn()
        #expect(!displayOff.displayStayedOn)
    }

    @Test("opening the lid before the check drops it: no retry and no warning")
    func lidOpenedBeforeCheck() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)

        displayOff.lidOpened()
        #expect(displayOff.nextCheck == nil)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)

        #expect(display.sleeps == 1)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("a check that reads the lid as open or unknown is dropped: no retry and no warning", arguments: [
        false as Bool?, nil,
    ])
    func checkWithLidNotClosed(lidClosed: Bool?) {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: lidClosed, at: start + 2)
        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == nil)

        // And after a retry, the second check doesn't warn.
        displayOff.lidClosed(armed: true, at: start + 60)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 62)
        displayOff.checkIfDue(armed: true, lidClosed: lidClosed, at: start + 64)
        #expect(display.sleeps == 3)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("an external display plugged in before the retry stops it: no second sleep and no warning")
    func externalDisplayBeforeRetry() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)

        display.externalDisplayPresent = true
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)

        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == nil)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("each lid close gets its own retry, even after an earlier one used its retry")
    func eachLidCloseRetries() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false, true, false)
        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)
        #expect(display.sleeps == 2)

        displayOff.lidClosed(armed: true, at: start + 60)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 62)

        #expect(display.sleeps == 4)
        #expect(displayOff.nextCheck == start + 64)
        #expect(!displayOff.displayStayedOn)
    }

    @Test("a check called before it's due does nothing")
    func checkBeforeDue() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)

        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 1)

        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == start + 2)
    }

    @Test("disarming drops a pending check, but the warning stays")
    func disarmDropsCheck() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 2)
        displayOff.checkIfDue(armed: true, lidClosed: true, at: start + 4)
        displayOff.screensWoke(armed: true, lidClosed: true, at: start + 60)
        #expect(displayOff.nextCheck != nil)

        displayOff.disarmed()

        #expect(displayOff.nextCheck == nil)
        #expect(displayOff.displayStayedOn)
    }

    @Test("a check that falls due after disarming doesn't retry or warn")
    func disarmedBeforeCheck() {
        let displayOff = DisplayOffController(display: display)
        display.reads(false)
        displayOff.lidClosed(armed: true, at: start)

        displayOff.checkIfDue(armed: false, lidClosed: true, at: start + 2)

        #expect(display.sleeps == 1)
        #expect(displayOff.nextCheck == nil)
        #expect(!displayOff.displayStayedOn)
    }
}

final class FakeDisplayPower: DisplayPower {
    private let state = Mutex<(sleeps: Int, asleep: [Bool?], external: Bool?)>((0, [], false))

    var sleeps: Int { state.withLock { $0.sleeps } }

    /// Whether a display other than the built-in one is online; nil when the
    /// display list can't be read.
    var externalDisplayPresent: Bool? {
        get { state.withLock { $0.external } }
        set { state.withLock { $0.external = newValue } }
    }

    /// What each check reads, in order; the last one repeats.
    func reads(_ asleep: Bool?...) {
        state.withLock { $0.asleep = asleep }
    }

    func sleepDisplays() {
        state.withLock { $0.sleeps += 1 }
    }

    func externalDisplayIsPresent() -> Bool? {
        externalDisplayPresent
    }

    func builtInDisplayIsAsleep() -> Bool? {
        state.withLock { state in
            guard let first = state.asleep.first else { return nil }
            if state.asleep.count > 1 { state.asleep.removeFirst() }
            return first
        }
    }
}
