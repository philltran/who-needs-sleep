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
  - A code-signing requirement isn't set, because it is weak under ad-hoc signing. It is worth adding with Developer ID.
  - Even from the app, a heartbeat from another pid never replaces an armed app that hasn't exited. That app keeps the watch until it exits, or until it is killed for missing its own heartbeat.
- **Crash vs hang.** The watchdog watches the tracked app's process for an exit.
  - An exit relaunches at once if the journal still says the app armed (or can't be read). A cleared journal means a normal quit, whatever the last heartbeat said.
  - No heartbeat for 25 s while armed is a hang. The watchdog sends SIGKILL, then relaunches once the exit is seen, or after 2 s.
  - Before the kill it checks that the pid's executable is still the app. A process that's gone, or a reused pid, counts as the app having exited. That is also how an exit the watchdog missed comes to light.
- **Relaunch** is `NSWorkspace.openApplication` on the bundle around the watchdog's executable, without activating it or opening a second instance. The relaunched app resumes through launch reconciliation (#9).
- **Grace.** A relaunched app gets 20 s to heartbeat before the watchdog disarms. So does an app the watchdog didn't hear from when it started with a journal present (after a watchdog crash or at login).
- **Crash loop.** The watchdog allows at most 3 relaunches in any 5 minutes. When a 4th is due, it disarms instead.
  - It relaunches nothing more until the app heartbeats again on its own, for example because the user launched it.
  - The relaunches still count until they are 5 minutes old. So a crash inside the same window disarms again, and relaunching resumes only once both have happened.
- **The watchdog's disarm** clears the flag through its own `IOPMrootDomain` connection. The flag is kernel state no process owns, so a dead app leaves it set.
  - The connection is opened at start, and reopened whenever there is none or it was lost. The old one is kept if reopening fails, so a lost connection can't block a disarm, and a failed open at start can't leave heartbeats saying "can't disarm" for good.
  - A failed clear is retried every second until it succeeds or the app is heard again.
  - The watchdog reads the journal but never writes it. The app's next launch reconciles what's left.
- **Its clock** is uptime, which pauses during sleep, so a wake never looks like a missed heartbeat.
- **Healthy** means all of these, and anything else names a problem:
  - the LaunchAgent is registered and enabled (`SMAppService`);
  - a heartbeat reply arrived within 25 s;
  - the reply says the watchdog can reach power management.

  Each round waits up to 5 s for its own reply before health is read, so a late round isn't judged on the previous reply. At launch, that wait comes before the first decision, so a relaunched app doesn't disarm first.
- **Policy gate.** The watchdog gate ranks after an unconfirmed guard and before the agents, so the reason (and the warning icon) shows even with no busy agent. Losing the watchdog while armed disarms (fail closed).
- **Registration is the user's.** A "Turn On Watchdog" menu button registers the LaunchAgent, and an "Open Login Items Settings" button covers approval. Nothing registers it automatically. Unregistering and uninstalling come later.
- **App Nap.** While armed, the app opts out of App Nap, so it isn't killed as hung.

Not yet checked on hardware:
- the kill, hang and crash-loop paths with the real LaunchAgent;
- whether an ad-hoc rebuild needs the watchdog turning on or approving again;
- whether, after the 2 s kill wait, `createsNewApplicationInstance = false` can hand back the dying instance instead of launching a new one. The grace would then expire and disarm: fail closed, but it strands the agent.

Fixed (2026-11-15) after the first hardware run (2026-11-14). The watchdog started, but the app never armed:
- **The watchdog refused the real app.** It asked `Bundle` for the app's executable. Inside the app's `Contents/MacOS`, the watchdog's own `Bundle.main` is the app's bundle, and `Bundle(url:)` hands that back, naming the watchdog as the executable. The same wrong executable also gated the hang kill, so a hung app would have counted as exited instead of being killed. The watchdog now reads `CFBundleExecutable` from the bundle's Info.plist, for both, and hears from and kills no one if it's missing.
- **Each refused heartbeat crashed the app.** XPC calls the error handler on its own queue, and the handler had inherited the main actor, so Swift's runtime isolation check trapped. Every handler the app gives XPC is now `@Sendable`, so none inherits the main actor; those that touch app state hop to it.

The checks above still stand.

`AppleClamshellCausesSleep` reading `Yes` after a watchdog disarm is a diagnostic only, not proof (ADR-0007).
