---
status: accepted
---

# Only one copy of the app runs

Every copy of the app shares the kernel lid-sleep flag and the arming journal (#73). LaunchServices opens one copy per bundle, but running the binary directly starts another. A second copy runs its own launch pass, and since #71 the watchdog drops its heartbeats while the first copy is armed and watched, so it always reads the watchdog as unhealthy and disarms. That clears the shared flag and deletes the shared journal under the armed first copy. The first copy sets the flag again at its next re-apply, within 5 s, so with the lid closed the Mac can sleep in between. The journal stays deleted, so if the first copy then crashes, the watchdog finds no journal, neither relaunches the app nor disarms, and the flag stays set: a fail-open.

## Decision

- **Only one copy of the app runs, enforced by an exclusive `flock`** on a lock file, `app.lock`, in the app's Application Support folder. Taking it is the very first step of startup, before the `wns` socket, the lid guard, the journal, the launch pass and the watchdog's heartbeats.
  - **It's taken without waiting** (`LOCK_EX | LOCK_NB`). A lock another process holds (`EWOULDBLOCK`) means another copy is running.
  - **The kernel releases it when the process ends,** however it ends, a crash or SIGKILL included. So the watchdog's relaunch after a crash takes it normally.
  - **The lock is per user, not per bundle,** so a development build next to the installed app shares it.
  - **The lock file is opened close-on-exec,** so a tool the app spawns doesn't inherit it and keep the lock after the app died.
  - **The app holds it for the rest of the process's life.** Nothing releases it, not even dropping its object; the kernel does at exit.
  - **A missing folder is made,** private to the user (0700) as the `wns` socket makes it; it doesn't count as another copy.
- **A refused second copy touches nothing.** It never touches the flag, the journal, the `wns` socket, a keep-awake request or the watchdog. It logs an error, prints `who-needs-sleep is already running` to stderr and exits with status 1.
  - **It ends the process directly, never through the quit path.** That path disarms for quit, which would clear the shared flag and journal: the bug itself.
- **Any other lock error carries on starting as before,** logging the error with its cause: a lock file that can't be made or opened, or an unexpected `flock` error. There is no new menu state or disarm reason. The journal and the socket live in the same folder and already fail closed on their own, and carrying on keeps the launch pass's clear of a flag a crash left set.

## Consequences

- **The first copy stays armed and its journal intact** while a second copy is refused.
- **A killed app that hasn't died when the watchdog's 2 s kill wait ends,** such as one stuck in uninterruptible I/O, still holds the lock. The watchdog's relaunch is then refused and exits, the grace disarms (fail closed), and no copy runs until the user starts the app again. This is accepted as rare. Since #76, the watchdog relaunches once more 10 s into the grace (ADR-0003), which recovers if the stuck app has died by then; only one still alive at the retry ends in the disarm.
- **A second copy can only be started from a terminal,** so the refusal says so there and in the log, not in an alert.
- **The watchdog no longer hears a second copy** (ADR-0003): one can't start while another runs. The heartbeat drop for another pid while an armed app is watched (#71) stays, for a lock that couldn't be taken.
- **With a lock error, two copies can still run,** as before #73. That needs a lock file the app can't open, usually because the Application Support folder is unusable, and then the journal there can't be written either, which already stops the app arming.
- **Two copies starting at the same instant can't both start:** `flock` is atomic, so the socket race in ADR-0011 can't happen while the lock works.

## Considered Options

- **Reuse the `wns` socket's "already served" check.** Rejected: its probe-then-unlink isn't atomic, and it would tie the single-copy rule to the CLI socket.
- **`LSMultipleInstancesProhibited` in Info.plist.** Rejected: it applies only to LaunchServices, which already opens one copy.
- **Check the running applications for the bundle ID.** Rejected: two copies launched at once can both miss each other.
- **Refuse to start on any lock error.** Rejected: it gives up the launch pass's clear of a flag a crash left set.
- **A new "can't confirm this is the only copy" disarm reason.** Rejected: a new reason, wording and menu ranking for a very narrow case.
- **An alert or a notification for the refused copy, or a silent exit with only the log.** Rejected: the case is reached from a terminal, where stderr is what's read.
