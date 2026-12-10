---
status: accepted
---

# A busy agent outranks the manual override, and a manual disarm holds off the agents busy at it

The manual override (#12) is the second arming reason. The spec says what it does on its own: 1, 2 or 4 hours, or "until I turn it off", ending by itself at expiry, plus a manual disarm available at any time. It doesn't say how the override meets agent-armed, or what "Disarm" means while an agent is still busy. Both matter. Hotspot failover (#17, ADR-0006) runs only while Policy says agent-armed with the lid closed. And without a rule, the next 2 s reading would arm again for a busy agent, so "Disarm" would do nothing.

Amended by ADR-0012 (#23, 2026-11-15): the manual-override icon is `◷_`, not the `timer` symbol.

Amended by #80 (2026-12-10): a manual disarm holds off only the watched processes busy at it, each until it's idle or gone, or all of them when the lid opens after being closed or the user chooses "Allow Agents Again". It used to hold off every agent until one reading showed none busy. In the field, one agent busy at every reading kept the app from arming for days.

## Decision

- **A busy agent is the arming reason, even under an override.** The icon shows agent-armed, and the menu adds "Then manual override until HH:MM". When the agent finishes, the override becomes the reason with no disarm in between. So failover still covers an agent carried lid-closed under an override.
- **Expiry is a Policy input.** Policy gets the override (its end, or nil for "until I turn it off") and the current time. It arms while `now` is before the end. At the end, with no agent busy, it disarms with "manual override ended at HH:MM". The expired override is kept, so that reason stays across later readings until the app next arms, the user picks a new override, or the user disarms. The reason sticks only while nothing arms in between. An override that expires behind a busy agent is dropped as soon as the app arms for the agent, so the agent finishing reads "no watched agent is busy", not "manual override ended".
- **Every re-apply checks Policy first.** While armed, each re-apply (an event burst or the 5 s backstop) runs Policy again before calling the kernel, as ADR-0007 requires. An override that has ended therefore disarms with "manual override ended at HH:MM" instead of setting the flag again.
- **The safety rules rank above both reasons.** The safety rules are an unconfirmed guard, an unhealthy watchdog, and #10's rules once built. Each disarms under the override as it does under agent-armed.
- **Unreadable agent activity doesn't disarm an active override.** The override doesn't depend on agent activity, so fail closed doesn't apply to it. Once the override has expired, unreadable activity disarms as before.
- **"Disarm" disarms now, whatever the reason** ("you disarmed"), and ends the override.
  - **It holds off the processes busy at it (#80).** The app records the watched processes busy at the disarm's reading, each by pid and start time, so a reused pid isn't held off. If that reading couldn't read agent activity, or none has been read since launch, the next reading that can read it decides. A lid release or "Allow Agents Again" before that reading means nothing is held off. Only those processes are held off: any other that gets busy arms normally. Policy takes the held-off set as an input, and a busy agent arms unless every busy agent is held off.
  - **Each is released on its own** once a reading shows it no longer busy (past its hold-off) or no longer running. After that, its next busy stretch arms.
  - **The lid releases all of them,** but only a reading with it open after one with it closed or unknown since the disarm, the disarm's own reading included. A disarm is usually chosen with the lid open, so a lid-open reading alone doesn't release. The lid closing doesn't either: a disarm often means "let it sleep in the bag".
  - **"Allow Agents Again"** in the menu, shown only while something is held off, releases all of them at once, and Policy runs again at once.
  - **Nothing else releases them,** time included.
  - **While something is held off,** the disarm reason names the held agents that are still busy, each name once: "you disarmed; holding off Claude Code until it's idle or the lid opens". It reads "they're" for more than one held process, even of one agent, as `wns status` counts them. With nothing held off it's "you disarmed", until something arms, although an unreadable reading names itself instead. Once the app has armed since the disarm and nothing is held off, the disarm is no longer the reason. The session log, and so History and the lid-open summary, records a held-off disarm as "you disarmed", without the held agents, which would be stale there. Once the app has armed since the disarm, an end while held agents are still busy is recorded as "no watched agent is busy", as it was the other agent or the override that finished, not the user (#80). An expired override or a safety rule records its own reason, as always.
  - **`wns status`** shows the held processes too: `heldOffAgents` in the JSON (ADR-0011's always-present rule), and a "Holding off:" line for a person. The app logs the disarm with the processes it holds off, and each release with its cause. The icon and the notifications don't change: a held-off agent isn't a warning.
  - **The held-off agents are in memory only.** A disarm clears the arming journal, and the watchdog relaunches a crashed app only while that journal is present, so only a deliberate relaunch clears it.
  - Choosing an override while processes are held off doesn't release them. The override arms and is the reason (the `timer` icon) while only held processes are busy. A busy process that isn't held off outranks the override, as always.
  - An override chosen after a manual disarm that then expires reads "manual override ended", since it's the newer choice.
  - While the override arms or has ended and only held processes are busy, the reason is the override's text, not the held agents. A busy process that isn't held off outranks the override. Anything still held off shows in the menu's "Allow Agents Again" item and in `wns status`'s "Holding off:" line.
  - `wns disarm` (#14) takes the same path.
- **Times read in 24-hour HH:MM, local time,** as in the spec's examples: "manual override until 14:32", "manual override until you turn it off", "manual override ended at 14:32".
- **The journal carries the override separately from the reason.** Its optional `override` holds an override that hasn't ended, even one hidden behind a busy agent. `expectedEnd` holds the override's end when the override is the reason. Launch resumes an unexpired override, as #9 lists it as a valid arming reason, but only one chosen in the current boot. The override records when it was chosen, and launch compares that with the boot time (`kern.boottime`, read behind a protocol). An override from an earlier boot is cleared like any other leftover ("cleared what an earlier run left armed"). If the boot time, or the time the override was chosen, can't be read, nothing resumes (fail closed). A choice the user made while launch waited for the watchdog wins over the journal.
- **A journal that can't be cleared loses its override.** If disarming can't clear the journal, the app writes the entry again without its override, so the next launch can't resume an override the user disarmed or that ended. Before #12, a leftover journal could only make launch disarm. The clear is still retried on every later decision.
- **No new idle-sleep mechanism.** ADR-0007 already holds `PreventUserIdleSystemSleep` for as long as the app is armed, whatever the reason. So with the lid open, the override keeps the Mac from idle-sleeping while the display can still sleep.
- **Icon:** `timer` for the manual-override state.

## Consequences

- **The icon doesn't show an override hidden behind a busy agent;** only the menu does. The icon answers "what will closing the lid do, and why", and the agent is the why.
- **A held-off process can stay held off a long time** while it stays busy, for example a session with a long-lived shell command (#40). Only that process is held off, and the menu names it and offers "Allow Agents Again". Opening the lid after closing it, choosing an override, or quitting and relaunching also ends it.
- **"Until I turn it off" survives a crash and relaunch within the same boot,** but not a restart or power loss. A normal quit or restart clears the journal, and a journal that survives a power loss holds an override from an earlier boot, which doesn't resume.
- **A timed override ends by the wall clock.** Setting the clock back extends it, and setting it forward ends it early. This is accepted as a known limitation.
- **If neither the clear nor the rewrite succeeds,** the override can still resume at the next launch in the same boot. Both need the same directory to be writable, so this is the journal storage itself failing.

## Considered Options

- **The override outranks a busy agent.** This would always show the override's end time and keep the journal simpler. Rejected: failover would stop for a busy agent under an override, or #17 would have to gate on something other than Policy's reason.
- **Clear the override at expiry in the controller,** so Policy sees only on or off. Rejected: expiry wouldn't be tested at the Policy seam, and the "override ended" reason would be lost on the next reading.
- **"Disarm" ends only the override.** Rejected: agent-armed could then be stopped only by quitting, short of the spec's "disarm at any time".
- **Suppress agent arming for a fixed time, or until the user turns arming back on.** Rejected for v1: more state and UI than holding off only the processes busy at the disarm. "Allow Agents Again" is the explicit release, but it's never needed to arm for any other process.
- **Hold off every agent until a reading shows none busy** (the rule before #80). Rejected: with one agent busy at every reading, the app didn't arm for days, and nothing said so.
- **Release held-off agents when the lid closes, or after a time limit** (#80). Rejected: a disarm often means "let it sleep in the bag", and either would arm the Mac against that wish.
