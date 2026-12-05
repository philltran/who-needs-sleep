import Testing
import WhoNeedsSleepCore

/// Which of the lid guard's opens the app logs (#70). A failed open is
/// retried at every reading, so the log records only changes.
@Suite("Lid guard open log")
struct LidGuardOpenLogTests {
    let refused = LidGuardError.connectionFailed(kernReturn: -536_870_174)

    @Test("a run of failed opens and then a success logs exactly the first failure and the recovery")
    func firstFailureAndRecovery() {
        var log = LidGuardOpenLog()

        let entries = [log.failed(refused), log.failed(refused), log.failed(refused), log.opened()]

        #expect(entries == [.failed(refused), nil, nil, .opened(afterFailures: 3)])
    }

    @Test("a failure with a new cause is logged, a repeat of it isn't")
    func newCauseLogged() {
        var log = LidGuardOpenLog()

        let entries = [log.failed(refused), log.failed(.serviceNotFound), log.failed(.serviceNotFound)]

        #expect(entries == [.failed(refused), .failed(.serviceNotFound), nil])
    }

    @Test("an open with no failure before it is logged, as the first open and a reopen after a lost connection are")
    func openWithoutFailures() {
        var log = LidGuardOpenLog()

        #expect(log.opened() == .opened(afterFailures: 0))
        #expect(log.opened() == .opened(afterFailures: 0))
    }

    @Test("after a recovery, the next failure is logged again")
    func failureAfterRecovery() {
        var log = LidGuardOpenLog()
        _ = log.failed(refused)
        _ = log.opened()

        #expect(log.failed(refused) == .failed(refused))
        #expect(log.opened() == .opened(afterFailures: 1))
    }

    @Test("the entries say what happened, with the cause and how many opens failed")
    func messages() {
        #expect(
            LidGuardOpenLog.Entry.failed(.serviceNotFound).message == "can't open the lid guard: serviceNotFound")
        #expect(
            LidGuardOpenLog.Entry.opened(afterFailures: 0).message
                == "opened a lid-guard connection to macOS power management")
        #expect(
            LidGuardOpenLog.Entry.opened(afterFailures: 1).message
                == "opened a lid-guard connection to macOS power management after 1 failed open")
        #expect(
            LidGuardOpenLog.Entry.opened(afterFailures: 30).message
                == "opened a lid-guard connection to macOS power management after 30 failed opens")
    }
}
