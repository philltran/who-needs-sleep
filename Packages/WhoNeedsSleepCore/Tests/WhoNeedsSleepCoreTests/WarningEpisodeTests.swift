import Foundation
import Testing
import WhoNeedsSleepCore

/// The episode rule for warning notifications: notify on entering a warning,
/// and again on a change of kind that comes with a change of warnings, and
/// otherwise stay silent until the indicator leaves the warnings. Starting
/// up records nothing.
@Suite("Warning episodes")
struct WarningEpisodeTests {
    let claudeCode = ArmingReason.agent(name: "Claude Code", pid: 48962)
    let guardFailure = GuardFailure(
        sleptAt: Date(timeIntervalSince1970: 1_800_000_000), reason: .agent(name: "Claude Code", pid: 48962),
        lidState: .closed)

    var disarmed: MenuBarIndicator { MenuBarIndicator(state: .disarmed(.noBusyAgent)) }
    var willSleep: MenuBarIndicator { MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding))) }
    var mayNotSleep: MenuBarIndicator { MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true) }

    @Test("entering a warning that the lid may not sleep notifies, naming the kind and the first warning")
    func entersMayNotSleep() {
        var episode = WarningEpisode()
        #expect(episode.update(to: disarmed) == nil)

        #expect(
            episode.update(to: mayNotSleep)
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac", body: "Warning, the lid-sleep flag may still be set."))
    }

    @Test("episode state is in memory only, so after a relaunch a warning already showing notifies once again")
    func relaunchNotifiesAgain() {
        var beforeQuit = WarningEpisode()
        #expect(beforeQuit.update(to: willSleep) != nil)

        var afterRelaunch = WarningEpisode()
        #expect(afterRelaunch.update(to: willSleep) != nil)
        #expect(afterRelaunch.update(to: willSleep) == nil)
    }

    @Test("a warning that persists, or gains more warnings of the same kind, doesn't notify again")
    func sameKindIsSilent() {
        var episode = WarningEpisode()
        #expect(episode.update(to: mayNotSleep) != nil)

        #expect(episode.update(to: mayNotSleep) == nil)
        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, displayStayedOn: true))
                == nil)
        #expect(
            episode.update(to: MenuBarIndicator(state: .armed(claudeCode), displayStayedOn: true, watchedAgentsUnreadable: true))
                == nil)
    }

    @Test("a change of kind notifies once more, either way")
    func kindChangeNotifies() {
        var episode = WarningEpisode()
        #expect(episode.update(to: willSleep) != nil)

        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true))
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the lid-sleep flag may still be set (+1 more)."))
        #expect(episode.update(to: mayNotSleep) == nil)
        #expect(
            episode.update(to: willSleep)
                == WarningNotification(
                    title: "Closing the lid sleeps the Mac", body: "Warning, the watchdog isn't responding."))
        #expect(episode.update(to: willSleep) == nil)
    }

    @Test("leaving the warnings for any plain look ends the episode, so the very next warning of the same kind notifies again", arguments: [
        MenuBarIndicator(state: .armed(.agent(name: "Claude Code", pid: 48962))),
        MenuBarIndicator(state: .armed(.manualOverride(until: nil))),
        MenuBarIndicator(state: .disarmed(.noBusyAgent)),
    ])
    func leavingEndsEpisode(to plain: MenuBarIndicator) {
        var episode = WarningEpisode()
        #expect(episode.update(to: mayNotSleep) != nil)

        #expect(episode.update(to: plain) == nil)

        #expect(
            episode.update(to: mayNotSleep)
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac", body: "Warning, the lid-sleep flag may still be set."))
    }

    @Test("entering either kind from any look that isn't a warning notifies once", arguments: [
        MenuBarIndicator(state: .armed(.agent(name: "Claude Code", pid: 48962))),
        MenuBarIndicator(state: .armed(.manualOverride(until: nil))),
        MenuBarIndicator(state: .disarmed(.noBusyAgent)),
        MenuBarIndicator(state: .disarmed(.noBusyAgent), starting: true),
    ])
    func entersFromAnyPlainLook(from plain: MenuBarIndicator) {
        let warnings = [
            (
                MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notRegistered))),
                WarningNotification(
                    title: "Closing the lid sleeps the Mac", body: "Warning, the watchdog isn't registered.")
            ),
            (
                MenuBarIndicator(state: .armed(claudeCode), displayStayedOn: true),
                WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the display couldn't be turned off with the lid closed.")
            ),
            (
                MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, watchedAgentsUnreadable: true),
                WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the lid-sleep flag may still be set (+1 more).")
            ),
        ]
        for (warning, expected) in warnings {
            var episode = WarningEpisode()
            #expect(episode.update(to: plain) == nil)

            #expect(episode.update(to: warning) == expected)
            #expect(episode.update(to: warning) == nil)
        }
    }

    @Test("while starting up a warning doesn't notify, and once the launch pass settles its kind it notifies once")
    func silentWhileStarting() {
        var episode = WarningEpisode()
        #expect(
            episode.update(
                to: MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true, starting: true))
                == nil)

        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true))
                == WarningNotification(
                    title: "Closing the lid sleeps the Mac",
                    body: "Warning, the watched-agent setting can't be read, so no agent is watched."))
    }

    @Test("starting up records nothing: a warning that ends while starting leaves nothing, and an episode carries on across it")
    func startingRecordsNothing() {
        var fresh = WarningEpisode()
        #expect(fresh.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, starting: true)) == nil)
        #expect(fresh.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), starting: true)) == nil)
        #expect(fresh.update(to: disarmed) == nil)

        var episode = WarningEpisode()
        #expect(episode.update(to: mayNotSleep) != nil)
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), starting: true)) == nil)
        #expect(episode.update(to: mayNotSleep) == nil)
    }

    @Test("a standing warning whose kind flips only because the app armed or disarmed notifies once")
    func kindFlipWithSameWarningsIsSilent() {
        var episode = WarningEpisode()
        var notified = 0
        for state in [Decision.disarmed(.noBusyAgent), .armed(claudeCode), .disarmed(.noBusyAgent), .armed(claudeCode)] {
            if episode.update(to: MenuBarIndicator(state: state, guardFailure: guardFailure)) != nil { notified += 1 }
        }

        #expect(notified == 1)
    }

    @Test("a change of kind that comes with a change of warnings notifies, and so does that warning clearing again")
    func kindFlipWithNewWarningNotifies() {
        var episode = WarningEpisode()
        let failure = "guard failure: the Mac slept at \(guardFailure.sleptAt.clockTime) while armed with the lid closed"
        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure))
                == WarningNotification(title: "Closing the lid sleeps the Mac", body: "Warning, \(failure)."))

        #expect(
            episode.update(
                to: MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, guardFailure: guardFailure))
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the lid-sleep flag may still be set (+1 more)."))

        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure))
                == WarningNotification(title: "Closing the lid sleeps the Mac", body: "Warning, \(failure)."))
    }

    @Test("the notification is the menu's first line, the first warning then the kind", arguments: [
        MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding))),
        MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true),
        MenuBarIndicator(state: .armed(.agent(name: "Claude Code", pid: 48962)), displayStayedOn: true),
        MenuBarIndicator(
            state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true, displayStayedOn: true,
            watchedAgentsUnreadable: true),
    ])
    func notificationIsMenuLine(warning: MenuBarIndicator) throws {
        var episode = WarningEpisode()

        let posted = episode.update(to: warning)
        let notification = try #require(posted)

        #expect("\(notification.body) \(notification.title)." == warning.menuLine)
    }
}
