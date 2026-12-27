---
status: accepted
---

# The app and the watchdog keep an event log that no decision reads

macOS's unified log drops the app's lines within hours: about 6 and 8 hours on the two test Macs. So when the watchdog had killed and relaunched the app three times 9 to 11 days earlier, nothing was left to say why (#85). The session log covers lid-closed sessions only.

## Decision

- **Each process writes its own file** in the app's Application Support folder: `app-events.log` and `watchdog-events.log`. They never contend for one, and neither reads the other's.
- **Recording never waits.** An entry joins a queue in memory, and a background queue writes it, so a write that fails or is stuck can't delay a heartbeat, a decision or a disarm.
  - A failed write is retried with the next entry. Up to 500 entries wait; beyond that the oldest are dropped, and the log says how many.
  - Quitting waits up to 1 second for the last entries, after the disarm and the report to the watchdog.
- **No decision reads it.** Only trimming reads the file back. Deleting or damaging it changes nothing the app does.
- **30 days, and 5 MB in total:** 4 MB for the app and 1 MB for the watchdog, which records far less. It's trimmed at launch, every 6 hours of uptime, and before a write that wouldn't fit or would follow a half-written line, so a file never passes its size limit. A write whose trim fails adds nothing.
- **Plain text, one line per entry,** appended rather than replaced atomically like the journals, which are small and hold one value. A power cut can leave half a line at the end. It's trimmed away before the next entry is added, so it can't pass for a whole one. A trim also takes out any other line that doesn't start with a time.
- **The file's order says which entries are older, not their dates,** because the clock can be put back. An entry dated before one written earlier counts as old as that one. An entry dated in the future has no age that can be told, so it goes once an entry written after it has aged out. So a clock put back drops nothing, and a wrong date can't keep an entry for good. A clock wrongly put forward by a month or more does drop the log at the next trim, as that can't be told from the Mac having been off.
- **Only changes are recorded.** While the app stays armed, one busy agent taking over from another isn't an entry; a manual override and an agent taking over from each other is, and so is a new end for the override, or the log would name the wrong reason for as long as the app stays armed. While it stays disarmed, a new disarm reason isn't an entry unless it's a safety rule or a warning. The lid's state is recorded at each launch, since it can move while the app is down.
- **Nothing private:** no command lines, file paths, network names, session names, or names of agents added by hand. Errors are recorded by domain and code, since their descriptions hold paths. Every entry is a case of one type, `LogEvent`, so what can be recorded is in one place.

## Considered Options

- **Reading more of the unified log.** Rejected: how long it keeps a line is macOS's choice, and an app can't extend it.
- **One shared file.** Rejected: two processes would have to agree on trimming, and a hung app could then get in the watchdog's way.
- **A JSON file replaced on each write, like the session log.** Rejected: it would rewrite megabytes for each line.
