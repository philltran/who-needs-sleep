# who-needs-sleep

A macOS menu-bar app that keeps a MacBook awake with the lid closed while a coding agent is working, so the agent survives being carried between locations, and that lets the Mac sleep normally the rest of the time.

## Language

### Arming

**Armed**:
The state in which closing the lid does not put the Mac to sleep.
_Avoid_: on, enabled, active, awake mode

**Disarmed**:
The state in which closing the lid puts the Mac to sleep as macOS normally would.
_Avoid_: off, disabled

**Arming reason**:
Why the app is currently armed: either a busy watched agent or a manual override.

**Agent-armed**:
Armed because at least one watched agent is busy.

**Manual override**:
Armed because the user chose to be, for a chosen duration that always ends on its own unless the user picks "until I turn it off". A busy watched agent outranks it as the arming reason; the override takes over when the agent finishes (ADR-0010). One chosen while the app is starting up takes effect once the app has started: at the launch pass, or at the watchdog's reply after the lid guard first opens.
_Avoid_: manual mode, force on

**Manual disarm**:
The user choosing "Disarm": the app disarms whatever the arming reason, ends any manual override, and holds off the watched agent processes busy at that moment, so they can't arm it until released; any other one that gets busy arms, unless it's running under a held-off T3 Code. A manual override chosen meanwhile still arms (ADR-0010). A disarm chosen while the app is starting up takes effect once the app has started (at the launch pass, or at the watchdog's reply after the lid guard first opens), over a journaled override.
_Avoid_: pause, turn off

**Held-off agent**:
A watched agent process, told apart by its pid and start time, that was busy when the user disarmed and so can't arm the app. It's released once a reading shows it no longer busy or no longer running, and every one is released when a reading shows the lid open after one showed it closed or unknown, or when the user chooses "Allow Agents Again". Neither the lid closing nor time releases it. It's kept in memory only. A held-off T3 Code also **covers** the watched agents running under it, whenever they started: they can't arm the app until T3 Code is released. An agent that's only covered isn't listed as held off, since T3 Code's entry stands for it; one that was busy at the disarm has its own hold as well (ADR-0010).
_Avoid_: suppressed agent; "hold-off" (a watched agent's wait before it stops counting as busy)

**Disarm reason**:
Why the app last stopped being armed (agent finished, override expired, a safety rule fired, user disarmed, lid opened, recovery after a crash).

### Agents

**Watched agent**:
A coding-agent program on the user's list whose activity can arm the app (by default the Claude Code and Codex command-line tools, and T3 Code, a desktop app that runs coding agents). The list holds the built-in agents checked in Settings, each resolved against the app's current definition, and any full definition added by hand (ADR-0009).
_Avoid_: tracked app, trigger app

**Busy**:
A watched agent is busy while it, or anything it launched, is asking macOS to stay awake or is running a tool command or has just finished one, and until its hold-off has passed after all of them stop. An agent with a request signature counts only that one request: T3 Code is busy while it holds its own "agents are working" request, whichever agent it's running, and not because of its terminals, its dev servers or the agents' own requests.
_Avoid_: running (an agent can be running yet idle at a prompt)

**Keep-awake request**:
A request held by any process asking macOS not to idle-sleep; one of the two signals that a watched agent is busy.
_Avoid_: "assertion" in user-facing text, caffeinate

**Tool command**:
A command a watched agent has launched to do work for it (a build, a test run, a shell command), as opposed to a long-lived helper it keeps running, such as a server it talks to.
_Avoid_: child process (helpers are children too), subprocess

**Command signature**:
The per-agent rule in a watched agent's definition that tells its tool commands from its long-lived helpers: either the commands to count except known helpers (Claude Code's `sh`/`bash`/`zsh -c` shells, but not its known long-lived helper shells, such as the git fsmonitor wrapper) or every child of a named process except known helpers (everything under Codex's `codex app-server` but its own helpers). Agents and their processes are matched by executable path and arguments, never by a substring of the command line.

**Request signature**:
The optional rule in a watched agent's definition that names the one keep-awake request that shows it working, for an agent whose process tree holds others that don't (T3 Code's `caffeinate` waiting on its own server process). Without one, any request held by the agent or anything it launched counts (ADR-0009). It also decides which agent covers others: while one with T3 Code's request signature is held off, it covers the watched agents running under it (ADR-0010).

**Hold-off**:
How long a watched agent must show no keep-awake request that counts and no tool command before it stops counting as busy; set per agent, from 10 seconds to 1 hour.
_Avoid_: grace period, timeout, debounce

### Sessions

**Lid-closed session**:
One continuous stretch during which the lid is closed while the app is armed, ending when the lid opens or the app disarms. Any fail-closed disarm (one whose disarm reason is a warning, or any disarm while a safety latch couldn't be journaled) with the lid still closed or unknown doesn't end it: the session's battery cap and hot-bag clocks keep running through the disarm, can fire and latch while it lasts, and carry on when the app arms again. The battery cap counts sleep; after a gap in readings, the hot-bag clock starts again only on a warm reading.
_Avoid_: session (unqualified), run

**Lid-open summary**:
The short account shown when the lid opens after a lid-closed session: how long it lasted, network gaps and switches, and the disarm reason if one occurred, with when the Mac was seen going to sleep after the disarm (or, if it wasn't, when the app disarmed). It describes only the latest lid-closed session of that lid closure, and only if that session lasted over a minute and wasn't a desk-mode session. It updates the "Last lid-closed session" menu line, and is posted as a notification when permission allows. A session the app stopped during says "the app stopped after" the last time the app was known to be running, and is shown in the menu only. A start-unknown session gets no summary. At launch, the menu line shows the session log's latest session that would get a summary.

**Session log**:
The record of the last 50 lid-closed sessions, each with its start, end, arming reason, disarm reason, battery used, peak thermal state and network events (the first 10 and last 90 of them). Desk-mode sessions are recorded too, and so is a session the app stopped during (a crash, quit or restart): one dropped at launch ends at its open session's last journaling, and one resumed that ends before the launch pass has decided ends at that reading. If its open session journaled a disarm that isn't fail closed, it's recorded instead as the running app would have recorded it, ending at that disarm with its reason and when the Mac slept. Left out are start-unknown sessions, resumed from an open-session or arming journal that couldn't be read, since nothing true is known of them but that they ran; a session with no open session journaled, when the launch finds the lid open or no arming in this boot; and a session resumed from an open-session journal that couldn't be cleared after its session was recorded complete, as that record stays.

**Event log**:
The record of what the app and the watchdog did (launches and quits, arming and disarming, the lid, sleep and wake, warnings, safety rules, the watchdog's health and its kills, relaunches and disarms), kept so a problem can be explained days later. The app and the watchdog each write their own file, holding 30 days and 5 MB between them, with nothing private in it. No decision reads it (ADR-0015). It isn't the session log, which records lid-closed sessions for the user.
_Avoid_: log (unqualified), history

**Open session**:
The lid-closed session in progress, journaled when it starts and whenever one of its fields changes, so a relaunch in the same boot carries its clocks on (ADR-0013). Its fields include its latest battery reading and the disarmed stretch in effect, so a session the app stops during keeps its battery used, and after a disarm its true record.

**Desk mode**:
macOS's own closed-lid operation while on power with an external display, in which the Mac stays awake regardless of this app.
_Avoid_: clamshell mode (ambiguous with the app's own behaviour), docked mode

**Undock**:
Leaving desk mode by disconnecting power or the external display.

### Safety

**Safety rule**:
A condition that forces the app to disarm (and so lets a closed Mac sleep) regardless of the arming reason.

**Battery cap**:
The longest a lid-closed session may last on battery before the app disarms, counted from the session's start or the last switch from power to battery, whichever is later. A switch counts from the last reading that showed AC, so an unplug that sleeps the Mac before the next reading counts from before the sleep. Opening the lid or connecting power restarts it.
_Avoid_: timeout, max time

**Battery floor**:
The battery percentage at or below which the app disarms and refuses to arm.

**Thermal rule**:
Disarming when macOS reports the Mac is running seriously hot. Critical heat disarms at once, whatever the settings.

**Hot bag**:
A lid-closed session on battery during which the Mac has stayed warm for several minutes; treated as a sign it is in an enclosed space and disarmed.

**Safety latch**:
What keeps the app from arming, for any arming reason, after a safety rule (other than fail closed) fired with the lid closed or unknown, until the lid is seen open (ADR-0013). It's set whether the rule disarmed the app, kept it from arming, or fired behind a higher-ranked failure that is the reason shown.
_Avoid_: lockout, cooldown

**Fail closed**:
The principle that when the app cannot read a condition it depends on, or can no longer keep itself armed, it disarms. Which agents are busy counts as unreadable at once when the reading fails, and after 2 minutes of uptime when readings stop finishing; until then the last answer stands (ADR-0009). The one deliberate exception is a display that won't turn off, which warns instead.
_Avoid_: fail safe (ambiguous about direction)

**Guard failure**:
The Mac going to sleep while armed with the lid closed, when no safety rule disarmed it; detected afterwards and reported, since it can't be prevented.
_Avoid_: false armed, slept while armed

**Warning**:
Something the user should see before closing the lid: the app can't do its job (a disarm reason that is a failure, an unhealthy watchdog, an unreadable watched-agent setting), or the lid may not behave as expected (a failed flag clear, a guard failure, a display that won't turn off). It comes in two kinds, chosen by whether the lid-sleep flag is confirmed cleared: a **warning (lid will sleep)** and a **warning (lid may not sleep)**. Whatever is unknown counts as "may not sleep" (ADR-0012).
_Avoid_: error, alert (macOS alerts are a different thing)

**Warning episode**:
One continuous stretch during which the menu-bar icon shows a warning, of either kind. Leaving the warnings ends it, so the next warning starts another, however soon. Its start is posted as a notification when permission allows. So is a change of kind from the previous look, but only when the warnings themselves (what they are, not their words) differ from those last notified: a standing warning whose kind flips only because the app armed or disarmed stays silent, and so does gaining or losing a warning without a change of kind. A warning that appears or clears behind a standing one, and so changes the kind, notifies each time it does, even when it flaps. A notification waiting on the permission prompt is posted afterwards in the current warning's words, which then count as those last notified, and not at all if its episode has ended. Starting up records nothing, so an episode begins at the result once the app has started: the launch pass's, or the watchdog's reply after the lid guard first opens. It isn't remembered across a relaunch, so a warning still showing then notifies once again.

### Recovery

**Watchdog**:
The separate companion that keeps watch over the app and, if the app stops responding, relaunches it and finally disarms if it does not recover.
_Avoid_: helper, daemon, backstop

**Heartbeat**:
The regular signal the app sends the watchdog, armed or not, saying whether it is armed; while armed, it proves the app is alive, not that macOS is answering, so a slow reading of the watchdog's registration doesn't hold it up. It waits for the first such reading since launch, and before that for the first reading of the running processes, and for the lid guard's first open, so an app that can't reach macOS power management stays silent and the watchdog's grace disarm still clears the flag. Silence from an app that says it isn't armed counts too when the journal says it armed (or can't be read), since the journal is written before the flag.

**Healthy watchdog**:
A watchdog that is registered and enabled, is unchanged since it was turned on (the same code identity macOS pinned), has answered a heartbeat within the last 25 seconds, checked at each heartbeat round, so a lost watchdog is noticed about 30 seconds after its last answer, and can still reach macOS power management to disarm. Whether it's registered and unchanged is read at every round. If those readings stop finishing, the last completed one counts for 2 minutes of uptime; after that the watchdog isn't healthy, because the app can't read its registration, until a reading finishes (ADR-0003). The app refuses to arm, and disarms, without a healthy watchdog.

**Grace**:
The 20 seconds the app has to send a heartbeat before the watchdog disarms: after the watchdog relaunches it, or when the watchdog starts and finds the journal saying the app armed. After a relaunch, the watchdog relaunches once more if 10 seconds pass with no heartbeat, but the grace still ends 20 seconds after the first relaunch (ADR-0003).
_Avoid_: hold-off (a watched agent's wait), timeout

**Crash loop**:
The app failing repeatedly within a short window, after which the watchdog disarms instead of relaunching again.

**Journal**:
The app's durable record of the fact that it armed, why, and when that arming should end, used to clean up after a crash.

### Network

**Configured hotspot**:
The single phone hotspot the user nominates as the fallback network during lid-closed sessions.

**Known network**:
A Wi‑Fi network macOS already has saved, other than the configured hotspot.

**Hotspot failover**:
Moving onto the configured hotspot when the current network is lost or has no internet during an agent-armed lid-closed session.
_Avoid_: failover (unqualified), handoff

**Switch-back**:
Leaving the configured hotspot for a known network once one is reliably available during an agent-armed lid-closed session.
