import Testing
import WhoNeedsSleepCore

/// Which lid events get the fresh `AppleClamshellCausesSleep` reading
/// (#81). The kernel re-sends the clamshell message at each DarkWake while
/// the lid stays closed, and the reading is fresh only at a real lid close
/// (ADR-0007).
@Suite("Lid event filter")
struct LidEventFilterTests {
    @Test("a close with the lid seen open at launch is a fresh close")
    func openToClosed() {
        var filter = LidEventFilter(launchReading: false)

        #expect(filter.lidEvent(closed: true) == .freshClose)
    }

    @Test("closed events with the lid still closed, as at DarkWakes, are repeats after the one fresh close")
    func repeatsAtDarkWakes() {
        var filter = LidEventFilter(launchReading: false)

        let outcomes = (0..<4).map { _ in filter.lidEvent(closed: true) }

        #expect(outcomes == [.freshClose, .repeatClose, .repeatClose, .repeatClose])
    }

    @Test("closing, opening and closing again gives a fresh close each time the lid closes")
    func closeOpenClose() {
        var filter = LidEventFilter(launchReading: false)

        let outcomes = [true, true, false, true, true].map { filter.lidEvent(closed: $0) }

        #expect(outcomes == [.freshClose, .repeatClose, .opened, .freshClose, .repeatClose])
    }

    @Test("the first close is a repeat when the launch reading showed the lid closed")
    func launchedLidClosed() {
        var filter = LidEventFilter(launchReading: true)

        let outcomes = [true, false, true].map { filter.lidEvent(closed: $0) }

        #expect(outcomes == [.repeatClose, .opened, .freshClose])
    }

    @Test("the first close is a fresh close when the lid state couldn't be read at launch")
    func launchReadingUnknown() {
        var filter = LidEventFilter(launchReading: nil)

        let outcomes = [true, true].map { filter.lidEvent(closed: $0) }

        #expect(outcomes == [.freshClose, .repeatClose])
    }

    @Test("an open event with the lid state unknown at launch is an open, and the next close is fresh")
    func launchReadingUnknownThenOpen() {
        var filter = LidEventFilter(launchReading: nil)

        let outcomes = [false, true].map { filter.lidEvent(closed: $0) }

        #expect(outcomes == [.opened, .freshClose])
    }
}
