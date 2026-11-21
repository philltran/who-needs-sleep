import Foundation
import Testing
import WhoNeedsSleepCore

/// The episode rule for warning notifications: notify on entering a warning,
/// and again on a change of kind from the previous look that comes with a
/// change of warnings, and otherwise stay silent until the indicator leaves
/// the warnings. Starting up records nothing. A notification waiting on
/// permission is taken afterwards, once, in the current words.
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

    @Test("a change of kind is measured from the previous look, so a new warning after a silent flip back notifies")
    func kindChangeAfterSilentFlipNotifies() {
        var episode = WarningEpisode()
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true)) != nil)
        #expect(
            episode.update(to: MenuBarIndicator(state: .armed(.manualOverride(until: nil)), watchedAgentsUnreadable: true))
                == nil)

        #expect(
            episode.update(
                to: MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), watchedAgentsUnreadable: true))
                == WarningNotification(
                    title: "Closing the lid sleeps the Mac", body: "Warning, the watchdog isn't responding (+1 more)."))
    }

    @Test("after a silent flip, gaining or losing a warning of the look's own kind stays silent")
    func sameKindAfterSilentFlipIsSilent() {
        var gained = WarningEpisode()
        #expect(gained.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure)) != nil)
        #expect(gained.update(to: MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure)) == nil)
        #expect(
            gained.update(to: MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure, displayStayedOn: true))
                == nil)

        var dismissed = WarningEpisode()
        let override = Decision.armed(.manualOverride(until: nil))
        #expect(
            dismissed.update(
                to: MenuBarIndicator(
                    state: .disarmed(.noBusyAgent), guardFailure: guardFailure, watchedAgentsUnreadable: true))
                != nil)
        #expect(
            dismissed.update(to: MenuBarIndicator(state: override, guardFailure: guardFailure, watchedAgentsUnreadable: true))
                == nil)
        #expect(dismissed.update(to: MenuBarIndicator(state: override, watchedAgentsUnreadable: true)) == nil)
    }

    @Test("a guard failure re-worded by a time-zone change is the same warning, so an arming flip stays silent")
    func rewordedWarningIsTheSame() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        var tokyo = utc
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let before = MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure, calendar: utc)
        let after = MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure, calendar: tokyo)
        #expect(before.menuLine.contains("slept at 08:00"))
        #expect(after.menuLine.contains("slept at 17:00"))

        var episode = WarningEpisode()
        #expect(episode.update(to: before) != nil)

        #expect(episode.update(to: after) == nil)
    }

    @Test("a notification due while permission is asked survives a silent kind flip, and is taken once in the current words")
    func dueSurvivesSilentFlip() {
        var episode = WarningEpisode()
        let failure = "guard failure: the Mac slept at \(guardFailure.sleptAt.clockTime) while armed with the lid closed"
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure)) != nil)
        #expect(episode.update(to: MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure)) == nil)

        #expect(
            episode.takeDue()
                == WarningNotification(title: "Closing the lid may not sleep the Mac", body: "Warning, \(failure)."))
        #expect(episode.takeDue() == nil)
    }

    @Test("nothing is due for an episode that ended while permission was asked")
    func endedEpisodeIsNotDue() {
        var episode = WarningEpisode()
        #expect(episode.update(to: mayNotSleep) != nil)
        #expect(episode.update(to: disarmed) == nil)

        #expect(episode.takeDue() == nil)
    }

    @Test("notifications queued behind one permission prompt deliver only the current episode's, once")
    func queuedDeliversLatestOnce() {
        var episode = WarningEpisode()
        #expect(episode.update(to: mayNotSleep) != nil)
        #expect(episode.update(to: disarmed) == nil)
        #expect(episode.update(to: willSleep) != nil)
        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true))
                != nil)

        #expect(
            episode.takeDue()
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the lid-sleep flag may still be set (+1 more)."))
        #expect(episode.takeDue() == nil)
    }

    @Test("once taken, a notification isn't due again, and a silent flip doesn't make it due")
    func takenIsNotDueAgain() {
        var episode = WarningEpisode()
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure)) != nil)
        #expect(episode.takeDue() != nil)

        #expect(episode.update(to: MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure)) == nil)

        #expect(episode.takeDue() == nil)
    }

    @Test("what's taken after a delayed permission is what was notified, so an arming flip afterwards stays silent")
    func takenWarningsAreTheBaseline() {
        var episode = WarningEpisode()
        let failure = "guard failure: the Mac slept at \(guardFailure.sleptAt.clockTime) while armed with the lid closed"
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure)) != nil)
        #expect(
            episode.update(
                to: MenuBarIndicator(state: .disarmed(.noBusyAgent), guardFailure: guardFailure, displayStayedOn: true))
                == nil)
        #expect(
            episode.takeDue()
                == WarningNotification(title: "Closing the lid sleeps the Mac", body: "Warning, \(failure) (+1 more)."))

        #expect(
            episode.update(to: MenuBarIndicator(state: .armed(claudeCode), guardFailure: guardFailure, displayStayedOn: true))
                == nil)
    }

    @Test("a change of kind after a notification was taken makes the next one due")
    func laterChangeIsDue() {
        var episode = WarningEpisode()
        #expect(episode.update(to: willSleep) != nil)
        #expect(episode.takeDue() != nil)

        #expect(
            episode.update(to: MenuBarIndicator(state: .disarmed(.watchdogUnhealthy(.notResponding)), disarmFailed: true))
                != nil)

        #expect(
            episode.takeDue()
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the lid-sleep flag may still be set (+1 more)."))
    }

    @Test("a change of kind that swaps one warning for another notifies")
    func swappedWarningNotifies() {
        var episode = WarningEpisode()
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), watchedAgentsUnreadable: true)) != nil)

        #expect(
            episode.update(to: MenuBarIndicator(state: .armed(claudeCode), displayStayedOn: true))
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac",
                    body: "Warning, the display couldn't be turned off with the lid closed."))
    }

    @Test("a warning at launch whose settled kind matches its kind while starting notifies once, after the launch pass")
    func launchWarningOfSameKindNotifies() {
        var episode = WarningEpisode()
        #expect(episode.update(to: MenuBarIndicator(state: .disarmed(.noBusyAgent), disarmFailed: true, starting: true)) == nil)

        #expect(
            episode.update(to: mayNotSleep)
                == WarningNotification(
                    title: "Closing the lid may not sleep the Mac", body: "Warning, the lid-sleep flag may still be set."))
        #expect(episode.update(to: mayNotSleep) == nil)
    }
}
