import Foundation
import Testing
import WhoNeedsSleepCore

/// Whether the first-run window opens at launch (#19, D19-5): only when first
/// run was never completed and the watchdog isn't registered.
@Suite("First run")
struct FirstRunTests {
    @Test("a new install, with first run never completed and no watchdog, shows it", arguments: [
        WatchdogRegistration.notRegistered, .notFound,
    ])
    func newInstallShows(registration: WatchdogRegistration) {
        let store = InMemorySettingsStore()

        #expect(FirstRun.atLaunch(in: store, watchdog: registration) == .show)
        #expect(!FirstRun.isCompleted(in: store))
    }

    @Test("an existing install with a registered watchdog skips it and is marked done", arguments: [
        WatchdogRegistration.enabled, .requiresApproval,
    ])
    func registeredWatchdogSkipsAndMarksDone(registration: WatchdogRegistration) {
        let store = InMemorySettingsStore()

        #expect(FirstRun.atLaunch(in: store, watchdog: registration) == .skip)
        #expect(FirstRun.isCompleted(in: store))
        // Done for good: turning the watchdog off later doesn't bring it back.
        #expect(FirstRun.atLaunch(in: store, watchdog: .notRegistered) == .skip)
    }

    @Test("once completed it never shows again, even with the watchdog off")
    func completedNeverShows() {
        let store = InMemorySettingsStore()
        FirstRun.markCompleted(in: store)

        #expect(FirstRun.atLaunch(in: store, watchdog: .notRegistered) == .skip)
    }

    @Test("closed without completing, it shows again at the next launch")
    func notCompletedShowsAgain() {
        let store = InMemorySettingsStore()
        #expect(FirstRun.atLaunch(in: store, watchdog: .notRegistered) == .show)

        #expect(FirstRun.atLaunch(in: store, watchdog: .notRegistered) == .show)
    }

    @Test("a stored value that isn't a flag counts as never completed")
    func unreadableCountsAsNotCompleted() {
        let store = InMemorySettingsStore()
        store.set("yes", forKey: FirstRun.key)

        #expect(!FirstRun.isCompleted(in: store))
        #expect(FirstRun.atLaunch(in: store, watchdog: .notRegistered) == .show)
    }
}
