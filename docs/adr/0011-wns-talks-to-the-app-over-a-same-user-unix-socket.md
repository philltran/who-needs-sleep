---
status: accepted
---

# `wns` talks to the app over a same-user Unix socket, and takes the menu's paths

The `wns` command (#14) has to reach the running app, which holds every arming decision. A Unix domain socket at `~/Library/Application Support/who-needs-sleep/wns.sock` needs no registration, and any shell script can use it. The socket's directory is 0700 and the socket itself 0600. The app checks each connection with `getpeereid` and drops any peer whose uid isn't the user's, unanswered (fail closed). The socket is separate from the watchdog's XPC link (ADR-0003), and runs the other way: there the app is the client, here it is the server.

Amended by ADR-0012 (#23, 2026-11-15): while starting up, the menu is no longer unchanged. The icon is dimmed and the menu's first line says the lid's behaviour isn't confirmed yet. The status also gains an always-present `indicator` key.

Amended in #16 (2026-11-21): a fourth request, `log`, answers the session history, newest first, as `{"log":{"sessions":[…]}}`. `wns log` asks the app over the socket only, like the other commands, and never reads the session log file itself; with the app not running it fails the same way, exit 1. A log the app can't read is answered as an error, never as an empty history. The other requests, their answers and the status shape are unchanged.

Amended in #70 (2026-12-05): a lid guard that can't open is no longer a case of its own. The app counts the flag as possibly set and retries the clear until a connection opens, so `wns disarm` then says `couldn't clear the lid-sleep flag; retrying`, not "can't confirm the lid-sleep flag is cleared", and the human status says "may still be set (retrying)".

## Decision

- **One request and one answer per connection,** each a single line of JSON, documented in `docs/user/cli.md`. `status`, `arm` (with seconds, or null for "until I turn it off"), `disarm` and `log`. The answer to `status`, `arm` and `disarm` is the app's status after the request, the answer to `log` is the session history, and any of them can be an error instead.
- **`wns arm` and `wns disarm` take the menu's paths.** The request handler calls the app model's own "Keep Awake Manually" and "Disarm" methods, so they go through `AgentArming.startOverride(for:at:)` and `disarmManually(at:)` with the menu's precedence and held-off agents (ADR-0010). There is no CLI-only arming path.
- **The app checks the duration again.** `wns` accepts whole hours and minutes, longer than zero and at most 24 h. The app refuses any other length, since anything running as the user can write to the socket.
- **The status shape is stable.** Every documented key is always present. A field that isn't built yet (battery, thermal, network) or can't be read (an unreadable lid) is `null`, and `unknown` in the human output. Beyond the issue's fields, it deliberately keeps `agent`, `override` and `warnings`, so a script needn't parse the reason text.
- **`flagCleared` reports a failed clear.** `armed` keeps meaning "armed by the app". `flagCleared` is false while the lid-sleep flag may still be set: while armed, and after a disarm whose clear failed and is retried. `wns disarm` then says `couldn't clear the lid-sleep flag; retrying` and exits 1, and the human status shows the flag may still be set.
  - It is true only once confirmed (fail closed). Before the launch pass has run, a crashed run's flag may still be set, and with the lid guard unavailable nothing can clear it. So both read false, and `wns disarm` exits 1 with "can't confirm the lid-sleep flag is cleared".
- **An override that can't arm yet stays set.** `wns arm` that Policy leaves disarmed (an unhealthy watchdog, say) exits 1 with `not armed yet: <reason>; the override stays set and arms when that clears`, and the human status shows "Override: pending until HH:MM" while disarmed.
- **Status is fresh, and says when it can't be yet.** Before answering, the app runs Policy again on the last agent activity, so an override that has just ended isn't reported as armed. Until the launch pass has finished, `warnings` includes `still starting up; state not confirmed yet`. The menu is unchanged.
- **The socket is served even when the app can't arm,** so `wns status` can say why.
- **Fail closed on the client, and exit codes agents can rely on.** No socket, or one nothing listens on, means the app isn't running: `wns` says so on stderr and exits 1. So does no answer within 5 s. `wns arm` that leaves the Mac disarmed, and `wns disarm` that leaves it armed or the flag uncleared, also exit 1, so 0 always means it took effect. A usage error, such as a bad duration, exits 2 and sends nothing.
- **Each connection is served on its own.** The app checks the peer as it accepts it, then serves it apart from the others, at most 8 at once. A peer has 2 s from being accepted to send its whole request, however slowly the bytes come, so a silent or slow peer can't hold up anyone else's request. If `accept` itself fails, such as when out of descriptors, the app logs it and pauses accepting for half a second.
- **A second copy of the app doesn't take over a live socket.** At start, the app removes a socket that nothing answers on (one a crashed run left behind), but leaves one that answers and logs that it can't serve `wns`. A refused connection is tried once more 100 ms later before the socket counts as stale, since a busy app with a full backlog refuses too. On quit it removes only the socket it made.
- **Install by symlink.** The binary lives at `Contents/Helpers/wns`. "Install Command-Line Tool…" links `~/.local/bin/wns` to it, creating `~/.local/bin` (0755) if needed.
  - It replaces only a symlink, never a real file. The new link is made beside the old one and renamed over it, so `wns` is never missing in between.
  - It refuses an app macOS has translocated (a path under `/AppTranslocation/`), which the link would outlive, and says to move the app to Applications first.
- **The PATH comes from the user's login shell,** because an app opened from Finder only has the system PATH. On the click only, the app runs the user's shell, taken from the user database (`getpwuid`'s `pw_shell`, the same shell `$SHELL` names), as `-i -l -c`, so `.zshrc` counts too.
  - Its stdin is `/dev/null` and its stderr is dropped. It prints the PATH between markers, so whatever the startup files print is ignored.
  - It runs in its own process group with none of the app's descriptors, and with every signal at its default and unblocked. The app ignores SIGTERM and friends for its own handlers, and the GCD thread that spawns the shell blocks most signals, and a child would inherit both.
  - After 5 s, the group gets SIGTERM. Everything in it then gets the whole grace to clean up and exit, however soon the shell itself goes. Then SIGKILL goes to whatever is left, and to the shell itself in case it left the group, since an interactive zsh or something it started may ignore SIGTERM.
  - If the read fails, the install still links `wns` and says the PATH couldn't be checked.

## Consequences

- **Any process running as the user can arm the Mac.** Same-uid is the boundary, as it is for the menu, which any such process could also script. A code-signing check on the peer is worth adding with Developer ID, as for the watchdog.
- **A back-off after a failed `accept` and `stop()` share one lock** with the suspended flag, so the source is never resumed unsuspended or released suspended.
- **More than 8 same-user peers at once are turned away** unanswered, and each can hold its place for up to 2 s.
- **Two copies of the app starting at the same instant can race** for the socket: both can find it stale, and the second to bind wins. This is accepted. The loser's `wns` requests then go to the winner, and running two copies is already unsupported. Since #73, only one copy gets past startup's single-instance lock (ADR-0014), so this race is left only for copies that started when the lock couldn't be taken.
- **Reading the PATH runs the user's shell startup files.** That happens only when the user clicks "Install Command-Line Tool…", and gives up after 5 s.
- **Moving the app breaks the link** until the menu item is used again.

## Considered Options

- **XPC from `wns`, as for the watchdog.** Rejected: the app would need a registered Mach service, which a menu-bar app launched from Finder doesn't have without a LaunchAgent, and shell scripts can't use XPC.
- **A socket in `/tmp` or `$TMPDIR`.** Rejected: a fixed, private directory the app owns makes the path predictable for `wns`, and keeps the 0700 directory under the app's control.
- **Checking the PATH from the app's own environment.** Rejected: it's the system PATH, so `~/.local/bin` would always look missing.
