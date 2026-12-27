---
status: accepted
---

# The watchdog relaunches the app before disarming, and holds no policy

A crashed app would leave the lid-sleep flag set with every safety rule dead. A separate per-user LaunchAgent watchdog (`SMAppService`, no root) watches a heartbeat from the armed app. On a missed heartbeat it kills a hung app and relaunches it, gives it a 20 s grace period, and only then disarms. After a crash loop (3 relaunches in 5 minutes) it disarms outright. We chose relaunch-first over immediate disarm because, with the lid closed, disarming sleeps the Mac at once and strands a mid-task agent, while a dead app holding the flag for a few more seconds is harmless (kernel emergency sleep still works under ADR-0001). The watchdog only relaunches or disarms; every arming and safety decision lives in the app, so there is one source of truth. The app refuses to arm unless the watchdog is registered and running.

Amended in #8 (2026-11-14), recording how it was built:
- **Heartbeat over XPC.** The watchdog's LaunchAgent plist declares a Mach service, and the app connects to it.
  - The app sends a heartbeat every 10 s, armed or not. It says whether the app is armed, or whether a failed clear may have left the flag set. Before the launch pass, the journal stands in for that.
  - The watchdog takes the app's pid from the connection, not from the message. It replies from its own main queue, saying whether it can disarm.
  - This is separate from the `wns` socket (#14), which runs the other way.
- **Only the app in its own bundle is heard.** The watchdog accepts a connection only when the peer's executable (`proc_pidpath` of the connection's pid) is the app executable of the bundle the watchdog lives in, as that bundle's Info.plist names it (`CFBundleExecutable`). So a second copy of the app, such as an Xcode build next to the installed one, can't heartbeat.
  - Since #77, a build with a Team ID also requires the app's code signature, on top of the path check, and the app requires the watchdog's (below). The path check stays in every build: a requirement names a signing identifier and a team, which a second copy of the app shares, so only the path tells the copies apart. An ad-hoc build has the path check alone.
  - Even from the app, a heartbeat from another pid never replaces an armed app that hasn't exited. That app keeps the watch until it exits, or until it is killed for missing its own heartbeat.
  - A heartbeat from a pid whose exit was already handled is dropped. Heartbeats can arrive after the exit, because they take one more queue hop. The drop lasts one heartbeat interval (10 s) from the handled exit, so a reused pid is heard after that. A relaunch after the kill wait, with the exit never seen, counts as the killed pid's exit.
    - A dropped heartbeat is answered "can't disarm", so the app that sent it doesn't arm. A heartbeat is dropped when it comes from a pid whose exit was handled less than 10 s ago, from the pid being killed, or from another pid while an armed app is watched. That covers a new app that got the exited app's pid inside the 10 s, and a second instance while the first is armed. The app reports this as the watchdog not reaching power management (#71). Since #73, a second instance exits before it reaches the watchdog (ADR-0014), so that case is left only for a copy that started when the single-instance lock couldn't be taken.
- **Crash vs hang.** The watchdog watches the tracked app's process for an exit.
  - An exit relaunches at once if the journal still says the app armed (or can't be read). A cleared journal means a normal quit, whatever the last heartbeat said.
  - No heartbeat for 25 s while armed is a hang. The watchdog sends SIGKILL. A seen exit is read like any other (below); with no exit seen after 2 s, it relaunches regardless (#48).
  - Silence from a tracked app that isn't armed is a hang too when the journal says it armed (or can't be read). The journal is written before the flag, so this catches a hang before the first armed heartbeat.
    - A journal the app couldn't clear counts as armed here too. The app keeps the journal when a clear fails and retries it, so a disarmed app with an uncleared journal that stalls (or naps) for 25 s is killed and relaunched, and a clear that keeps failing can end in the crash-loop disarm. The flag is never at risk, so this is accepted.
  - Before the kill it checks that the pid's executable is still the app. A process that's gone, or a reused pid, counts as the app having exited. That is also how an exit the watchdog missed comes to light.
  - An app being killed for a hang also reads the journal when it exits. A cleared journal means no relaunch, whether the kill found the app gone or SIGKILL landed. Only a kill wait that ends without seeing the exit relaunches regardless (#48).
  - Known limitation (#48): a quit whose journal clear fails is read as a crash and relaunched, capped by the crash-loop rule. A temporary failure costs one relaunch, whose launch pass clears the journal. A lasting failure also stops the app writing the journal, so it can't arm.
- **Relaunch** is `NSWorkspace.openApplication` on the bundle around the watchdog's executable, without activating it or opening a second instance. The relaunched app resumes through launch reconciliation (#9).
- **Grace.** A relaunched app gets 20 s to heartbeat before the watchdog disarms. So does an app the watchdog didn't hear from when it started with a journal present (after a watchdog crash or at login). Since #76, a relaunch with no heartbeat 10 s later is issued once more inside the same grace (below).
- **Crash loop.** The watchdog allows at most 3 relaunches in any 5 minutes. When a 4th is due, it disarms instead.
  - It relaunches nothing more until the app heartbeats again on its own, for example because the user launched it.
  - The relaunches still count until they are 5 minutes old. So a crash inside the same window disarms again, and relaunching resumes only once both have happened.
- **The watchdog's disarm** clears the flag through its own `IOPMrootDomain` connection. The flag is kernel state no process owns, so a dead app leaves it set.
  - The connection is opened at start, and reopened whenever there is none or it was lost. The old one is kept if reopening fails, so a lost connection can't block a disarm, and a failed open at start can't leave heartbeats saying "can't disarm" for good.
  - A disarm that loses its connection mid-call retries at once on a fresh connection, through the same reconnecting lid guard type the app uses (#36). The watchdog state machine is unchanged.
  - A failed clear is retried every second until it succeeds or the app is heard again.
  - The watchdog reads the journal but never writes it. The app's next launch reconciles what's left.
- **Its clock** is uptime, which pauses during sleep, so a wake never looks like a missed heartbeat.
- **Healthy** means all of these, and anything else names a problem:
  - the LaunchAgent is registered and enabled (`SMAppService`);
  - a heartbeat reply arrived within 25 s. This is checked when each round ends. Once replies stop, rounds come about 15 s apart (the 10 s wait plus the 5 s reply wait), so a lost watchdog is noticed about 30 s after its last reply (#49);
  - the reply says the watchdog can reach power management.

  Each round waits up to 5 s for its own reply before health is read, so a late round isn't judged on the previous reply. At launch, that wait comes before the first decision, so a relaunched app doesn't disarm first.
- **Policy gate.** The watchdog gate ranks after an unconfirmed guard and before the agents, so the reason (and the warning icon) shows even with no busy agent. Losing the watchdog while armed disarms (fail closed).
- **Registration is the user's.** A "Turn On Watchdog" menu button registers the LaunchAgent, and an "Open Login Items Settings" button covers approval. Nothing registers it automatically.
  - **"Turn Off Watchdog"** (#78) unregisters it, and is what uninstalling uses, with Login Items as the fallback. The menu shows it whenever the LaunchAgent is registered, enabled or awaiting approval.
  - It's refused while the app needs the watchdog: armed, starting up (an earlier run's journal may mean the flag is still set, or arming waits for the watchdog after the lid guard first opens), or a failed clear may have left the flag set. The menu shows it disabled then, and the flow checks both the state it was clicked in and the state when it runs. It's also refused while a turn-on flow runs, and no turn-on starts while it runs.
  - Before the unregister, the app counts the watchdog as not registered and discards its replies, so Policy can't arm while it goes (fail closed). The flow waits for the asynchronous unregister to finish, then clears the recorded identity. A failed unregister keeps the record and logs why.
  - Afterwards the health rounds read the watchdog as not registered, the same path as turning it off in System Settings, and the menu offers "Turn On Watchdog".
- **App Nap.** While armed, the app opts out of App Nap, so it isn't killed as hung. A napping app that isn't armed isn't killed either, as long as its journal is cleared: a journal left uncleared, or one that can't be read, counts as armed.

Not yet checked on hardware:
- the kill, hang and crash-loop paths with the real LaunchAgent (passed, below);
- whether an ad-hoc rebuild needs the watchdog turning on or approving again (answered below: turning on again, and silently);
- whether, after the 2 s kill wait, `createsNewApplicationInstance = false` can hand back the dying instance instead of launching a new one. The grace would then expire and disarm: fail closed, but it strands the agent. (Handled by the relaunch retry since #76, pending its hand check: see the #76 amendment.)

Fixed (2026-11-15) after the first hardware run (2026-11-14). The watchdog started, but the app never armed:
- **The watchdog refused the real app.** It asked `Bundle` for the app's executable. Inside the app's `Contents/MacOS`, the watchdog's own `Bundle.main` is the app's bundle, and `Bundle(url:)` hands that back, naming the watchdog as the executable. The same wrong executable also gated the hang kill, so a hung app would have counted as exited instead of being killed. The watchdog now reads `CFBundleExecutable` from the bundle's Info.plist, for both, and hears from and kills no one if it's missing.
- **Each refused heartbeat crashed the app.** XPC calls the error handler on its own queue, and the handler had inherited the main actor, so Swift's runtime isolation check trapped. Every handler the app gives XPC is now `@Sendable`, so none inherits the main actor; those that touch app state hop to it.

The checks above still stand.

Fixed (2026-11-15) after the second hardware run. An ad-hoc rebuild does need the watchdog turning on again, and nothing said so:
- **What happened.** A rebuilt app was installed over one whose watchdog was turned on. launchd killed the rebuilt watchdog at every launch (a launch-constraint violation). The app failed closed ("the watchdog isn't responding"), but `SMAppService` still said enabled, so the menu offered nothing. Switching the item off and on in Login Items fixed it.
- **Why.** Registering pins the launch item to the watchdog's code identity. With a Team ID, macOS pins the team and signing identifier, which survive a rebuild. Without one, it pins the code hash (cdhash), which every ad-hoc rebuild changes.
- **The app records the identity it registered.** After the user turns the watchdog on, the app reads the bundled watchdog's identity from its code signature and keeps it in its own defaults: the Team ID and signing identifier when there's a Team ID, otherwise the cdhash.
- **A changed watchdog is unhealthy:** "the watchdog changed since it was turned on". It applies when the registration is enabled and the bundled watchdog's identity differs from the recorded one.
  - It holds even while replies arrive, because the old watchdog can keep answering until it exits, and then launchd can't start the new one.
  - It ranks after the registration problems and before the reply checks.
  - With nothing recorded (a watchdog turned on before this fix), or an identity that can't be read, health comes from the replies alone. That isn't fail-open: the reply checks still apply, and the button below shows for a watchdog that isn't responding.
- **"Turn On Watchdog Again"** shows for a changed watchdog and for one that isn't responding. It unregisters, registers and records the new identity, logging each step and stopping at the first failure. Health is left to the next heartbeat rounds. It's still the user's click: nothing registers the watchdog on its own.
  - It registers only after the unregister completes. `SMAppService`'s synchronous unregister doesn't wait for the old watchdog to be reaped; once the asynchronous one completes, the SDK says re-registering is safe.
  - A click acts only while the state still offers the fix, so a stale menu can't unregister the watchdog of an armed app. "Turn On Watchdog" checks the same way.
  - Turning the item off and on in Login Items re-pins without updating the record, so the app then says the watchdog changed until the button is used once.
- **Optional Team-ID signing for local builds.** Signing comes from a committed project-level xcconfig, ad hoc by default (ADR-0005). It optionally includes a gitignored local xcconfig that can set the signing identity and Team ID. The repo holds no Team ID. After switching signing either way, the watchdog must be turned on again once.

Once the item had been switched off and on in Login Items, the same run passed AC1–AC5 with the real LaunchAgent:
- a killed app was relaunched;
- a hung app was killed and relaunched;
- no heartbeat within the 20 s grace disarmed;
- a crash loop disarmed with no 4th relaunch;
- with the watchdog unregistered or unhealthy, the app refused to arm and showed why.

That settles the first earlier open check (the kill, hang and crash-loop paths). The check on `createsNewApplicationInstance = false` handing back the dying instance still stands: the watchdog's own relaunches went six for six, but once a manual `open` straight after `kill -9` was swallowed. (Handled by the relaunch retry since #76, pending its hand check.)

Not yet checked on hardware:
- whether unregistering and registering again from the app re-pins the rebuilt watchdog, as switching it off and on in Login Items did (confirmed, below, with one retry);
- a build signed with a Team ID surviving a rebuild without turning the watchdog on again (confirmed, below).

Fixed (2026-11-15) after the third hardware run, on an ad-hoc build with the identity check. The check worked: the app said the watchdog changed while the old one still answered. But "Turn On Watchdog Again" needed two clicks, and between them the app armed with no watchdog running:
- **One click works after a failed spawn.** With nothing recorded, launchd had already refused the rebuilt watchdog, and about 10 s later the background task manager refreshed the stored launch item. One click then unregistered and registered, and launchd started the new watchdog. So the button does re-pin once the item has been refreshed.
- **The first click misses while the old watchdog runs.** `register()` reuses the stored item, and its launch constraint seems to be refreshed only after launchd reports a failed spawn of the new binary, about 10 s later. With the old watchdog still running as the user clicks, nothing has failed yet. So the first register pins the stale constraint, the new watchdog fails to spawn, the item is refreshed, and a second click works. This is inferred from two runs' logs, not documented by Apple.
- **Old replies armed the app (fail-open).** After that first click, the record matched the bundled watchdog. The old watchdog's last replies, still within 25 s, read as healthy, so the app armed for about 24 s with no watchdog running.
- **Fix: only replies from the watchdog registered last count.** From the start of a turn-on flow, before its first unregister or register, no earlier reply counts. After each register, only replies to heartbeats sent after it count, so a late reply to an earlier heartbeat is ignored. Until a new reply arrives, the watchdog isn't responding, and the app can't arm.
  - A flow that ends without registering hears replies again, but only to heartbeats sent after it ended, so it doesn't leave the app deaf to the watchdog still registered.
  - A round that reads the registration as not enabled drops the replies, as after switching the item off and on in Login Items. A toggle between two rounds isn't seen, so the old replies then count until the 25 s reply window passes, the same bound as after a crash.
- **Fix: one retry within the click.** After a register, the flow heartbeats every 2 s for up to 20 s, waiting for a reply from the new registration, then waits 1 s more for a reply still in flight. Without one, it logs it and turns the watchdog on once more: unregister (waiting for it to finish), register, record. It retries exactly once, then leaves health to the heartbeat rounds. If that fails too, the menu shows "isn't responding" with the button again.
  - "Turn On Watchdog" does the same, since the stored item survives an unregister and a stale pin can hit it too.
  - It retries only while the registration reads as enabled. Needing approval, or not being found, isn't a stale pin, and the menu then offers that problem's own fix.
  - The retry is decided only when no reply has counted since the register, so the watchdog hasn't been healthy on it and the app hasn't armed on it. Replies stop counting again at that moment, before the retry's unregister, so a late reply landing during the retry can't make it healthy before the retry registers.
  - Both registers come from the user's single click. Nothing registers at launch or on a timer.
  - While a flow runs, the menu says "Turning the watchdog on…" instead of offering either button.

Checked on hardware (2026-11-15), with the retry in place: one click recovered the failing case. With the old watchdog running and its identity recorded, a rebuild was installed and "Turn On Watchdog Again" clicked once. launchd refused the first registration (the stale pin), and the item was refreshed about 10 s later. The retry, about 21 s after the click, started the new watchdog, and the app was healthy and armed about 2 s after that. It stayed disarmed from the click until the new watchdog's first reply.

Checked on hardware (2026-11-15): a build signed with a Team ID survives a rebuild. A Developer ID signing identity was set in the local xcconfig. On the first signed install, the app said the watchdog changed (a code hash before, a team now). One click, through the retry, recorded the team and signing identifier. A second signed build (a new code hash, the same team and identifier) was then installed. The app was healthy and armed at launch with no click. When launchd was made to restart the watchdog, it started the rebuilt binary with no launch-constraint violation, and the app stayed healthy throughout.

`AppleClamshellCausesSleep` reading `Yes` after a watchdog disarm is a diagnostic only, not proof (ADR-0007).

Amended in #70 (2026-12-05): **heartbeats wait for the lid guard's first open.** The app now starts even when its lid guard can't open a connection, but it sends no heartbeat at all (no round's, no state-change or quit report, no turn-on flow's) until an open has succeeded since launch. So a relaunched app that can't reach macOS power management stays silent, and the grace disarm clears the flag with the watchdog's own connection, as before #70. A connection lost after that doesn't stop heartbeats (#36). Meanwhile the menu shows the lid guard's reason, which ranks first, and the app can't arm. At the first open the watchdog hasn't been asked, so the app runs a round at once and applies no decision until that round has the watchdog's health, as the launch pass waits for its round; a "watchdog isn't responding" nobody asked about never shows, warns or offers a fix.

Amended in #73 (2026-12-05): **a heartbeat from another pid during the kill wait still takes over.** In the 2 s kill wait, a heartbeat from a pid other than the one being killed is heard, and that pid becomes the tracked app, so the killed app's exit is then ignored. There is no fourth drop case for it. While the single-instance lock works, only one copy of the app runs (ADR-0014), and the hung app holds the lock until it dies, so such a pid can only be a newcomer that started after the killed app died. Its heartbeat is its launch round's, and it runs its own launch pass once the watchdog replies. Handing it the watch is safe. A copy started after a lock error is the exception, as for the dropped heartbeats above. A drop case would answer that legitimate newcomer "can't disarm" and race the watchdog's own relaunch.

Amended in #72 (2026-12-05): **the first open's watchdog wait shows as starting up.** The disarm that first opens the lid guard starts the wait itself, on the reading that opens it, so Policy never runs again on the watchdog's stale health. Until the round has the watchdog's health, the menu and `wns status` show starting up, as during the launch pass, not the lost connection that open just fixed, and no warning is notified. A busy watched agent arms when the round's reply arrives, at most the reply wait (5 s) later. With no reply by then, the watchdog's problem shows, as before. A connection lost after the first open is reopened without a wait (ADR-0007).

Amended in #76 (2026-12-10): **a relaunch that brings no heartbeat is retried once, at mid-grace.** `openApplication` with `createsNewApplicationInstance = false` can hand back the dying instance instead of starting a new one. That can happen after the kill wait, where the exit wasn't seen, and after a crash too: the watchdog relaunches as soon as the kernel reports the exit, and LaunchServices learns of the death later. Nothing heartbeats, so the grace disarms, which fails closed but strands the busy agent.
- **The retry.** In the grace that follows a relaunch, if no heartbeat has been heard 10 s after the relaunch, the watchdog relaunches once more. A heartbeat before then calls it off, and a heartbeat after it ends the grace as usual.
- **The grace is unchanged.** It still ends 20 s after the *first* relaunch, and disarms then if no heartbeat came, retry or not. A tick that only arrives once the grace is over disarms without the retry.
- **It isn't a new relaunch for the crash loop.** The retry is part of the same recovery, so it isn't counted toward the 3 relaunches in 5 minutes.
- **The start-up grace has no retry.** There, the watchdog found a journal at start with no relaunch behind it, so there's nothing to repeat.
- **Why it's safe with #73.** The retry opens the app the same way: without activating it and without asking for a new instance. A second `openApplication` of an app that's running does nothing. Asking for a new instance wouldn't help: a new copy exits while the dying one still holds the single-instance lock (ADR-0014). If a second copy did start anyway, that lock makes it exit.
- **What LaunchServices answers is logged, not trusted.** The completion handler logs the pid it got back and whether that app has terminated, or the error. Nothing decides on it: inspecting it and feeding a "relaunch failed" event to the state machine was rejected, since it needs a new event and state, and it trusts exactly the part of LaunchServices that can't be observed. The retry logs its own line ("…relaunching it once more").
- **The kill decisions are tested.** The runner's process lookup and SIGKILL sit behind an injected seam, so fakes cover them: a pid that isn't the app (gone, or reused) counts as exited without a kill, `ESRCH` counts as exited, and any other errno leaves the relaunch to the kill wait.

Timings, all in uptime:
- heartbeat: every 10 s;
- missed heartbeat (a hang): 25 s;
- kill wait: 2 s;
- relaunch retry: 10 s after a relaunch with no heartbeat (#76);
- grace: 20 s from the first relaunch, or from the watchdog's start with a journal;
- disarm retry: every 1 s;
- crash loop: a 4th relaunch due within 5 minutes.

Still to check on hardware (the maintainer's, on both Macs, with the build that carries #76): about 20 recoveries with a busy watched agent armed, mixing `kill -9` on the app and `kill -STOP` (a hang the watchdog kills). Each should end healthy and armed. Then grep the watchdog log (`log show --last 1h --predicate 'subsystem == "dev.who-needs-sleep.watchdog"'`) for the retry line, to see whether LaunchServices ever handed back the dying instance. Record the result here.

Amended in #77 (2026-12-13): **a build with a Team ID requires the peer's code signature, both ways.** The path check alone let a same-user process connect and then exec the app binary under the same pid, and the app didn't check who answered it at all. The impact is low, since same-user code can set or clear the flag directly (ADR-0001), but releases are now Developer ID signed, so the requirement is worth having.
- **Each side chooses once, at start,** from its own running code's signature and its peer's executable on disk: the watchdog reads the app executable it already checks the path against, and the app reads the bundled watchdog (as for the recorded identity). Nothing about the signing goes into the repo.
  - The choice lasts for the life of the process. A running watchdog keeps it until it restarts, which "Turn On Watchdog Again" brings about. The app's is made again when it relaunches.
  - **The same Team ID on both sides:** the peer must meet `anchor apple generic and identifier "<the peer's signing identifier>" and certificate leaf[subject.OU] = "<team>"`. The watchdog sets it on each connection it accepts, after the path check; the app sets it on its connection to the watchdog. XPC checks it on every message, so a process that execs the app after connecting is caught too.
  - **That requirement admits any certificate Apple issued to the team,** an Apple Development one included, and any copy of the app carrying the same identifier. That's why the path check stays.
  - **No Team ID to hold the peer to:** no requirement, and the watchdog has the path check alone, as before #77. That covers an ad-hoc build (both sides ad hoc), and a side with a Team ID whose peer's signature can't be read. The second case covers a watchdog restarted while an update is half-copied, which mustn't refuse the app until the watchdog is turned on again.
  - **Fail closed** when the build should be checked and can't be (D77-1):
    - **A mixed pair:** a Team ID facing an ad-hoc signature, either way round, or two different Team IDs. One build signs both with one identity, so only tampering or a broken build mixes them.
    - **An unreadable own signature** while the peer's has a Team ID.
    - **A Team ID or signing identifier that can't be quoted safely.** Only letters, digits, dots, hyphens and underscores are quoted, since the requirement language can't escape a backslash and a quote could add a clause.

    The watchdog then refuses every connection, and the app sends no heartbeat, so the watchdog isn't responding and the app can't arm. The log line names the identities it could read.
- **A peer that fails the requirement** hears nothing back, and the app counts the watchdog as not responding (fail closed), through the same health check as any lost watchdog. Nothing waits longer for it. Seen in a probe:
  - **The watchdog rejects the app:** XPC invalidates the watchdog's side of the connection. The app's side is only interrupted (error 4097), so its invalidation handler doesn't run. Its next message reconnects and is rejected again.
  - **The app rejects the watchdog:** each message fails with a code-signing error (4102) in the app's error handler, logged as "heartbeat failed". The connection is neither invalidated nor interrupted.
  - Either way, a peer that does match is heard again on the next message.
- **Each side logs its choice at start.**
  - The watchdog logs one of:
    - "requiring code signature <team> of the app, on top of the path check";
    - "ad-hoc build: path check only";
    - "refusing every connection: <why, naming both identities>".
  - The app logs one of:
    - "requiring code signature <team> of the watchdog";
    - "ad-hoc build: no code-signing requirement on the watchdog";
    - "not connecting to the watchdog: <why, naming both identities>".
- **What's tested.** Which requirement is built, whether each side uses a connection, and the watchdog's accept decision (the path check, then the peer check) are tested with a fake connection. Not tested: the watchdog's listener calling that decision, the app's link calling `admit` on its real connection, and the real XPC connection enforcing the requirement. Those are the hand check.

Still to check on hardware (the maintainer's):
- **A Developer ID build heartbeats with the requirement set on both sides.** Grep each side's log for its mode line, as above. Grep the app's log (`subsystem == "dev.who-needs-sleep.app"`) for "heartbeat failed": during a steady run, no 4102 errors (the app rejecting the watchdog) or 4097 errors (the watchdog rejecting the app) should recur every 10 s. A 4097 also shows whenever the watchdog exits or restarts, so one alone means nothing.
- **An ad-hoc build still connects with the path check alone.**

Amended in #86 (2026-12-27): **heartbeats don't wait for the registration to be read, and a reading counts for 2 minutes.** Each round first read the LaunchAgent's status and the bundled watchdog's identity, and only then sent the heartbeat. Nothing bounded those reads, so a macOS stall of about 15 s got a working app killed as hung. Whether that caused the kills seen in December isn't known. A heartbeat proves the app is alive, not that macOS answered.
- **A round sends its heartbeat at once,** going by the last completed reading, with the next reading started beside it. Heartbeats still go out from the main actor, so an app whose main actor is stuck goes silent and is killed as before.
- **Launch is unchanged.** No heartbeat goes out until the first reading since launch has completed, however long that takes, so a relaunched app that never gets one stays silent and the grace disarms. Heartbeating sooner would tell the watchdog all is well while the flag may be set and no safety rule is running.
- **At most one reading is in flight.** A round waits up to 5 s for its reading, so health normally still depends on a fresh one. If it hasn't finished by then, health goes by the last one, and later rounds don't wait for it again. A late result is used as soon as it arrives, between rounds too. One that arrives when the last reply is too old and the next heartbeat is overdue gets a round of its own first: macOS can stretch the app's timer while it's disarmed, and the watchdog can't be said not to respond when it hasn't been asked.
- **The next heartbeat is timed from the last one, not from its reply:** 10 s after a heartbeat that was answered went out. Timed from the reply, one that took almost 5 s put the next heartbeat almost 15 s after the last, which with a little timer slack was logged as late, and used up more than half of the 25 s of silence the watchdog allows. Neither a slow reply nor the wait for a slow reading puts it off now. After a heartbeat with no answer the next still goes out 10 s after the 5 s wait for its reply.
- **The limit is 2 minutes of uptime** from when the last reading completed. After that the watchdog counts as unhealthy, so the app disarms (fail closed) at the end of the next round. A shorter limit would let a brief macOS stall put a lid-closed Mac to sleep mid-task, and the watchdog's replies are still checked throughout: with those gone too, it isn't responding on the same timing as before. Heartbeats go on past the limit.
- **It has its own reason,** "can't read the watchdog's registration", with no "Turn On Watchdog Again", since registering again wouldn't get macOS to answer. The next completed reading clears it. A call that never returns can't be cancelled, and no other reading starts beside it, so then only quitting and reopening the app does; the user guide says so.
- **Turn-on and turn-off flows.** Once a flow has registered or unregistered the watchdog, or failed, no reading started before that counts, even one that finishes later. A fresh one starts at once, or when the one in flight finishes, and a round then waiting waits up to 5 s for it from the change on; only after that is a watchdog just turned on unhealthy for the new reason. That round also sends another heartbeat, since its first went to the watchdog before. One just turned off counts as not registered at once. The status can lag the register, so the fresh reading may still say it isn't registered: the flow's own heartbeats and its retry don't go by it, and the next round reads again.
- **A reply can now cross a reading that finds the watchdog off,** as they run side by side. A reply to a heartbeat sent before the app heard of that reading doesn't vouch for a watchdog enabled later.
- **The reads run on a dispatch queue of their own,** not as async functions on the thread pool that Swift concurrency shares. Each is a synchronous call that holds its thread until macOS answers, so a stalled one costs that one thread, and nothing else runs on it or waits for it, quitting included.
- **Logged once each,** in the unified log and the event log (ADR-0015): a reading that has taken 5 s, how long it took if it finishes, and a gap of more than 15 s between heartbeats. After a heartbeat that got no answer the schedule alone takes 15 s, so the gap counts as late there only past 17 s; otherwise every watchdog that stops answering would read as a late app. The time a watchdog was off isn't a gap. While readings go on being slow, only one slower than any logged is logged, until one finishes within 5 s.

Not covered: a turn-on flow reads the status once itself before its retry, and the identity after registering (on the main actor). A stall in either holds up the flow the user started. The app is disarmed then.
