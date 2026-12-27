# The `wns` command

`wns` tells you, or an agent, whether closing the lid will sleep the Mac, starts or ends a manual override, and prints the history of lid-closed sessions. It is a small executable inside the app bundle, at `WhoNeedsSleep.app/Contents/Helpers/wns`, and it talks to the running app over a local socket. It does nothing on its own: with the app not running, every command fails.

`wns` lets you, a script or an agent ask whether closing the lid will sleep the Mac, and start or end a manual override:

```sh
wns status            # the state, for people
wns status --json     # the state, for scripts and agents
wns arm --for 2h      # a manual override for 2 hours (or `wns arm` until you turn it off)
wns disarm            # the menu's Disarm
wns log               # the last 50 lid-closed sessions, as the History window shows them (--json for scripts)
```

It talks to the running app, so it fails while the app isn't running. To install it, choose **Install Command-Line Tool…** in the menu; see [Commands](#commands) for everything it does.

## Installing

Choose **Install Command-Line Tool…** from the menu-bar menu. It links `~/.local/bin/wns` to the copy inside the app, with no sudo:
- It creates `~/.local/bin` (0755) if it's missing.
- It replaces an existing `~/.local/bin/wns` only if that's a symlink, for example to an older copy of the app. A real file there is left alone, and the install reports an error.
- It reads your login shell's PATH and tells you if `~/.local/bin` isn't on it, with the line to add.

Moving the app breaks the link. Choose the menu item again to fix it.

## Commands

```
wns status [--json]
wns arm [--for <duration>]
wns disarm
wns log [--json]
```

- **`wns status`** prints the state for a person, including the battery's charge and power source ("Battery: 64%, on battery" or "on AC") and the thermal state ("Thermal: fair"). Anything that can't be read, or isn't built yet, reads `unknown`. Its first line is the menu-bar icon's sentence for the same state, as a headline:
  - armed: "Armed: closing the lid won't sleep the Mac.", or "Armed: closing the lid may not sleep the Mac." when a warning applies;
  - disarmed with the lid-sleep flag confirmed cleared: "Disarmed: closing the lid sleeps the Mac.";
  - disarmed with the flag not confirmed cleared (a failed clear, or a warning while starting up): "Disarmed: closing the lid may not sleep the Mac.";
  - disarmed and starting up, with no warning: "Disarmed: whether closing the lid sleeps the Mac isn't confirmed yet." While disarmed, it also shows an override that's set but waiting to arm ("Override: pending until 18:00"), and a lid-sleep flag that may still be set ("Lid-sleep flag: may still be set (retrying)" or "not confirmed cleared yet (starting up)"). In desk mode it adds a line after `Lid:`: "Desk mode: macOS keeps the Mac awake with the lid closed, on power with an external display". While a disarm holds off busy agents, armed or not, it adds a line before `Lid:`: "Holding off: Claude Code (48962), until it's idle or the lid opens".
- **`wns status --json`** prints the JSON below, for scripts and agents.
- **`wns arm`** starts a manual override until you turn it off. **`wns arm --for <duration>`** starts one for that long. A duration is whole hours and minutes: `2h`, `90m`, `1h30m` or `45m`. It must be longer than zero and at most `24h`. This is the menu's "Keep Awake Manually", so a busy watched agent still outranks the override (ADR-0010). If something keeps the app from arming, such as a watchdog that isn't healthy, a safety rule, or the safety latch until the lid opens (ADR-0013), the override stays set and arms once that clears: `wns: not armed yet: <reason>; the override stays set and arms when that clears`, exit 1. While the app is still starting up, the reason is `still starting up`: the override arms once the app has finished starting up, unless something else keeps the app from arming then.
- **`wns disarm`** is the menu's "Disarm": it disarms now, whatever the arming reason, and ends any manual override (ADR-0010). It holds off the watched agent processes busy at the time until each is idle or has exited, or the lid opens after being closed; any other agent process that gets busy arms as usual, unless it's running in a held-off T3 Code. The menu's **Allow Agents Again** releases them all at once; `wns` has no command for it. See [Overview](overview.md). If the lid-sleep flag couldn't be cleared, it says `wns: couldn't clear the lid-sleep flag; retrying` and exits 1; the app keeps retrying. That includes a launch that can't reach macOS power management: the app counts the flag as possibly set until a connection opens and clears it. It also exits 1 while the app is still starting up, as it can't confirm the flag is cleared yet.

- **`wns log`** prints the last 50 lid-closed sessions from the session log, newest first, as the History window shows them: one session per paragraph, its start and end on the first line (with "desk mode" or "app stopped" after them when either applies), then the arming reason, the disarm reason with when the app disarmed and when the Mac slept, the battery used, the peak thermal state and the network gaps and switches (`Network:`). With no sessions yet it prints `No lid-closed sessions yet.` Times are in the Mac's time zone. It asks the running app, as the other commands do; it never reads the log file itself. If the app can't read the session log, it says `wns: can't show the history: the session log can't be read` and exits 1, rather than printing an empty history.
- **`wns log --json`** prints the same sessions as JSON, below.

`arm` and `disarm` print the arming or disarm reason that follows, and print the menu's warnings, if any, on stderr.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | The command did what it asked. |
| 1 | It didn't. The app isn't running, didn't answer (though a request the app was answering just as `wns` gave up can still take effect), or refused. Or `arm` left the Mac disarmed (for example, with no healthy watchdog), or `disarm` left it armed, couldn't clear the lid-sleep flag, or can't confirm it's cleared yet. Or, for `log`, the app couldn't read the session log. |
| 2 | A usage error, such as an unknown command or a bad duration. Nothing was sent to the app. |

## `wns status --json`

Every key is always present. A value that isn't built yet, or can't be read, is `null`. A later slice fills in `network` without renaming or removing any key.

```json
{
  "agent" : { "name" : "Claude Code", "pid" : 48962 },
  "armed" : true,
  "battery" : { "onAC" : false, "percent" : 64 },
  "deskMode" : false,
  "endsAt" : null,
  "flagCleared" : false,
  "heldOffAgents" : [ ],
  "indicator" : "agentArmed",
  "lid" : "closed",
  "network" : null,
  "override" : { "until" : "2026-11-15T18:00:00Z" },
  "reason" : "agent-armed: Claude Code (48962)",
  "thermal" : "nominal",
  "warnings" : [ ]
}
```

| Key | Type | Meaning |
| --- | --- | --- |
| `armed` | boolean | `true` when the app is armed, so closing the lid won't sleep the Mac. |
| `flagCleared` | boolean | `true` only once the app has confirmed the lid-sleep flag is clear. `false` while armed, after a disarm whose clear failed and is being retried (including a launch that can't reach macOS power management, until a connection opens and clears the flag), and while the app is still starting up, since a run that crashed may have left the flag set, or the app hasn't heard from the watchdog yet after first reaching macOS power management. Disarmed with `flagCleared` false, closing the lid may still not sleep the Mac. |
| `reason` | string | The arming reason when armed, otherwise the disarm reason, in the menu's words. While the app is still starting up and disarmed, `still starting up`, as nothing has been decided yet. That includes the moment after a launch that couldn't reach macOS power management first reaches it, while the app asks the watchdog before deciding. Meant for people; don't parse it. |
| `agent` | object or null | The busy watched agent, `{"name": string, "pid": number}`, when agent-armed. Otherwise `null`. |
| `override` | object or null | The manual override while it still arms, even behind a busy agent, or set but waiting while disarmed: `{"until": time}`, with `until` set to `null` for "until I turn it off". `null` when there's no override. |
| `endsAt` | time or null | When the arming is set to end: the override's end, while the override is the arming reason. `null` when nothing sets an end: agent-armed, an override until you turn it off, or disarmed. |
| `lid` | `"open"`, `"closed"` or null | `null` when the lid state can't be read. |
| `deskMode` | boolean | `true` in desk mode: the lid closed (or unknown), on AC, with an external display. A label only; it changes nothing about arming. `false` when the display list can't be read. |
| `battery` | object or null | The safety rules' last power reading: `{"percent": number, "onAC": boolean}`, with `onAC` true on AC whether or not it's charging. `null` when it can't be read. |
| `thermal` | string or null | The safety rules' last thermal reading: `"nominal"`, `"fair"`, `"serious"` or `"critical"`. `null` when it can't be read. |
| `network` | null | Not built yet (#17). |
| `indicator` | string | The menu-bar icon's look, which says what closing the lid will do (ADR-0012). One of `agentArmed`, `manualOverride`, `disarmed`, `starting` (the launch pass hasn't finished, or the app is asking the watchdog after first reaching macOS power management, so it isn't confirmed yet), `warningWillSleep` (a warning, with the lid-sleep flag confirmed cleared) or `warningMayNotSleep` (a warning, with the flag set or not confirmed cleared). A warning outranks the other looks, so it can be a warning while `armed` is `true`. These six names change only with a new ADR. |
| `heldOffAgents` | array of objects | The busy watched agent processes the user's disarm holds off, each `{"name": string, "pid": number}`, until each is idle or has exited, or the lid opens after being closed. It can list some while `armed` is `true`, for another agent or an override. An agent kept from arming only because it runs in a held-off T3 Code isn't listed; T3 Code is. Always present: `[]` when nothing is held off. |
| `warnings` | array of strings | What the menu warns about: a guard failure, a display that stayed on with the lid closed, or an unreadable watched-agent setting. While the app is still starting up and hasn't confirmed its state, also `still starting up; state not confirmed yet`. A flag that couldn't be cleared shows in `flagCleared` instead. Empty when there's nothing. |

Times are ISO 8601 in UTC, such as `2026-11-15T18:00:00Z`. The keys come out sorted, and the layout (indentation, line breaks) isn't part of the shape.

## `wns log --json`

The sessions are newest first, at most 50, each with at most 100 network events, so the answer stays well within the 1 MiB `wns` reads. Each has every key below, `null` where unknown. With no sessions, `sessions` is `[]`.

```json
{
  "sessions" : [
    {
      "appStopped" : false,
      "armingReason" : "agent-armed: Claude Code (48962)",
      "batteryAtEnd" : 52,
      "batteryAtStart" : 80,
      "batteryUsed" : 28,
      "deskMode" : false,
      "disarmReason" : "on battery for 2 h with the lid closed (battery cap)",
      "disarmedAt" : "2026-11-15T18:00:02Z",
      "end" : "2026-11-15T18:00:02Z",
      "networkEvents" : [ ],
      "networkEventsDropped" : 0,
      "peakThermal" : "fair",
      "sleptAt" : "2026-11-15T18:01:00Z",
      "start" : "2026-11-15T16:00:00Z"
    }
  ]
}
```

| Key | Type | Meaning |
| --- | --- | --- |
| `start` | time | When the lid-closed session started. |
| `end` | time | When it ended: when the app disarmed (other than to fail closed) or the lid was seen open. For a session the app stopped during, one dropped at launch ends at its open session's last journaling, and one resumed that ends before the launch pass has decided ends at that reading. |
| `armingReason` | string or null | What the app first armed for in the session, in the menu's words. `null` when unknown. Meant for people; don't parse it. |
| `disarmReason` | string or null | The disarm reason in effect when the session ended, in the menu's words. `null` when the lid opened while the app was armed. |
| `disarmedAt` | time or null | When the app disarmed; for a session the app stopped during, the last time it was known to be running. `null` when there was no disarm. |
| `sleptAt` | time or null | The first time macOS was seen going to sleep after the disarm. `null` when no sleep was seen. |
| `appStopped` | boolean | `true` when the app stopped (a crash, a quit or a restart) during the session. |
| `batteryAtStart`, `batteryAtEnd` | number or null | The battery's charge at the session's first and last readable reading up to its recorded end. `null` when none could be read. |
| `batteryUsed` | number or null | `batteryAtStart` minus `batteryAtEnd`: negative when it charged. `null` when either is. |
| `peakThermal` | string or null | The hottest thermal state read during the session: `"nominal"`, `"fair"`, `"serious"` or `"critical"`. `null` when none could be read. |
| `networkEvents` | array | The network gaps and switches, oldest first, each `{"kind": string, "at": time}` with `kind` one of `wentOffline`, `cameBackOnline`, `joinedHotspot` or `switchedBack`. A session keeps all of them up to 100; of more, it keeps its first 10 followed by its last 90. Empty until hotspot failover is built (#17, #18). |
| `networkEventsDropped` | number | How many network events the session didn't keep, between its first 10 and last 90; `0` when it kept them all. Where it's above 0, `wns log` and the History window show the gap in place, after the first 10: `…, joined the hotspot at 10:14, (37 more not kept), went offline at 12:31, …`. |
| `deskMode` | boolean | `true` when the session was in desk mode throughout. |

## The socket

The app listens on a Unix domain socket at `~/Library/Application Support/who-needs-sleep/wns.sock` (ADR-0011):
- The directory is 0700 and the socket 0600.
- The app checks every connection with `getpeereid` and drops any peer that isn't running as the same user, unanswered.
- Each connection is served on its own and has 2 s from being accepted to send its whole request. At most 8 are served at once.
- A request whose `wns` has already given up is dropped, not carried out.
- Keep your end open until the answer arrives: a connection whose sending side is shut down (as `nc -U` does when its input ends) reads as given up, and its request is dropped.

Each connection carries one request and one answer, each a single line of JSON:

| Request | Answer |
| --- | --- |
| `{"command":"status"}` | `{"status":{…}}`, the object above |
| `{"command":"arm","seconds":7200}`; the `seconds` key is required, and `null` means "until I turn it off" | the status after arming, or `{"error":"…"}` unless the length is more than 0 and at most 24 h. A request without the `seconds` key gets `{"error":"the request couldn't be read"}` and arms nothing |
| `{"command":"disarm"}` | the status after disarming |
| `{"command":"log"}` | `{"log":{"sessions":[…]}}`, the object above, or `{"error":"the session log can't be read"}` |

For testing, the `WNS_SOCKET_PATH` environment variable points `wns` at a different socket. The app always listens on the standard path.
