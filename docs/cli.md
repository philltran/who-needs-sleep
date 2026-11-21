# The `wns` command

`wns` tells you, or an agent, whether closing the lid will sleep the Mac, and starts or ends a manual override. It is a small executable inside the app bundle, at `WhoNeedsSleep.app/Contents/Helpers/wns`, and it talks to the running app over a local socket. It does nothing on its own: with the app not running, every command fails.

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
```

- **`wns status`** prints the state for a person, including the battery's charge and power source ("Battery: 64%, on battery" or "on AC") and the thermal state ("Thermal: fair"). Anything that can't be read, or isn't built yet, reads `unknown`. While disarmed, it also shows an override that's set but waiting to arm ("Override: pending until 18:00"), and a lid-sleep flag that may still be set ("Lid-sleep flag: may still be set (retrying)", "not confirmed cleared yet (starting up)" or "can't be confirmed cleared").
- **`wns status --json`** prints the JSON below, for scripts and agents.
- **`wns arm`** starts a manual override until you turn it off. **`wns arm --for <duration>`** starts one for that long. A duration is whole hours and minutes: `2h`, `90m`, `1h30m` or `45m`. It must be longer than zero and at most `24h`. This is the menu's "Keep Awake Manually", so a busy watched agent still outranks the override (ADR-0010). If something keeps the app from arming, such as a watchdog that isn't healthy, a safety rule, or the safety latch until the lid opens (ADR-0013), the override stays set and arms once that clears: `wns: not armed yet: <reason>; the override stays set and arms when that clears`, exit 1.
- **`wns disarm`** is the menu's "Disarm": it disarms now, whatever the arming reason, and ends any manual override (ADR-0010). If the lid-sleep flag couldn't be cleared, it says `wns: couldn't clear the lid-sleep flag; retrying` and exits 1; the app keeps retrying. It also exits 1 when the app can't confirm the flag is cleared yet: while still starting up, or with no access to macOS power management.

`arm` and `disarm` print the arming or disarm reason that follows, and print the menu's warnings, if any, on stderr.

### Exit codes

| Code | Meaning |
| --- | --- |
| 0 | The command did what it asked. |
| 1 | It didn't. The app isn't running, didn't answer, or refused. Or `arm` left the Mac disarmed (for example, with no healthy watchdog), or `disarm` left it armed, couldn't clear the lid-sleep flag, or can't confirm it's cleared yet. |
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
| `flagCleared` | boolean | `true` only once the app has confirmed the lid-sleep flag is clear. `false` while armed, after a disarm whose clear failed and is being retried, while the app is still starting up, and while it can't reach macOS power management, since a run that crashed may have left the flag set. Disarmed with `flagCleared` false, closing the lid may still not sleep the Mac. |
| `reason` | string | The arming reason when armed, otherwise the disarm reason, in the menu's words. Meant for people; don't parse it. |
| `agent` | object or null | The busy watched agent, `{"name": string, "pid": number}`, when agent-armed. Otherwise `null`. |
| `override` | object or null | The manual override while it still arms, even behind a busy agent, or set but waiting while disarmed: `{"until": time}`, with `until` set to `null` for "until I turn it off". `null` when there's no override. |
| `endsAt` | time or null | When the arming is set to end: the override's end, while the override is the arming reason. `null` when nothing sets an end: agent-armed, an override until you turn it off, or disarmed. |
| `lid` | `"open"`, `"closed"` or null | `null` when the lid state can't be read. |
| `deskMode` | boolean | `true` in desk mode: the lid closed (or unknown), on AC, with an external display. A label only; it changes nothing about arming. `false` when the display list can't be read. |
| `battery` | object or null | The safety rules' last power reading: `{"percent": number, "onAC": boolean}`, with `onAC` true on AC whether or not it's charging. `null` when it can't be read. |
| `thermal` | string or null | The safety rules' last thermal reading: `"nominal"`, `"fair"`, `"serious"` or `"critical"`. `null` when it can't be read. |
| `network` | null | Not built yet (#17). |
| `indicator` | string | The menu-bar icon's look, which says what closing the lid will do (ADR-0012). One of `agentArmed`, `manualOverride`, `disarmed`, `starting` (the launch pass hasn't finished, so it isn't confirmed yet), `warningWillSleep` (a warning, with the lid-sleep flag confirmed cleared) or `warningMayNotSleep` (a warning, with the flag set or not confirmed cleared). A warning outranks the other looks, so it can be a warning while `armed` is `true`. These six names change only with a new ADR. |
| `warnings` | array of strings | What the menu warns about: a guard failure, a display that stayed on with the lid closed, or an unreadable watched-agent setting. While the app is still starting up and hasn't confirmed its state, also `still starting up; state not confirmed yet`. A flag that couldn't be cleared shows in `flagCleared` instead. Empty when there's nothing. |

Times are ISO 8601 in UTC, such as `2026-11-15T18:00:00Z`. The keys come out sorted, and the layout (indentation, line breaks) isn't part of the shape.

## The socket

The app listens on a Unix domain socket at `~/Library/Application Support/who-needs-sleep/wns.sock` (ADR-0011):
- The directory is 0700 and the socket 0600.
- The app checks every connection with `getpeereid` and drops any peer that isn't running as the same user, unanswered.
- Each connection is served on its own and has 2 s from being accepted to send its whole request. At most 8 are served at once.

Each connection carries one request and one answer, each a single line of JSON:

| Request | Answer |
| --- | --- |
| `{"command":"status"}` | `{"status":{…}}`, the object above |
| `{"command":"arm","seconds":7200}` (`null` for "until I turn it off") | the status after arming, or `{"error":"…"}` unless the length is more than 0 and at most 24 h |
| `{"command":"disarm"}` | the status after disarming |

For testing, the `WNS_SOCKET_PATH` environment variable points `wns` at a different socket. The app always listens on the standard path.
