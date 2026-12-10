---
status: accepted
---

# Keep the lid guard armed by event-driven re-apply, not by reading the flag back

The proof spike (#3) showed that `AppleClamshellCausesSleep` can't confirm arming. The kernel only rewrites it on lid, AC, desktop-mode and clamshell enable/disable events, so between those events it is a stale snapshot. It read `No` on a disarmed Mac and `Yes` on an armed one. A cleared flag read `No` for about a minute after a charger plug-in, until the lid closed and the Mac slept. `kPMSetClamshellSleepState` always returns success, so the call's result proves nothing either. We therefore treat the guard as **confirmed** when it is able to keep the flag set:
- the `IOPMrootDomain` connection is open,
- the last arm or re-apply call succeeded,
- every re-apply event source registered, and
- fewer than 3 re-apply calls in a row have failed.

Anything else is `cannotConfirm`, which disarms (fail closed). We stop trying to observe that the flag is set. While armed, the app re-applies the flag on every event that can clear it, and blindly every 5 s as well. This replaces ADR-0001's read-back and re-apply consequence; the mechanism itself stands.

## Decision

- **Re-apply bursts.** Each event below triggers a re-apply immediately, then again 0.5, 1, 2 and 5 s later (the schedule that held through a lid-open charger plug-in in #3):
  - power-source change
  - system wake, including DarkWake
  - screens sleep and screens wake
  - display reconfiguration
  - lid open and lid close
- **Backstop.** A blind re-apply every 5 s while armed, on the heartbeat timer. Setting the flag when it is already set changes nothing, so extra re-applies are free. The backstop bounds exposure to any clearing event we don't know about.
- **Disarm wins every race.** Disarming cancels pending bursts, and every re-apply checks that Policy still says armed before calling the kernel. A burst's 5 s tail must never re-set the flag after a safety rule has disarmed.
- **Own idle-sleep request.** The app holds its own `PreventUserIdleSystemSleep` request for exactly as long as it is armed, whatever the arming reason. The flag only gates lid sleep; idle sleep would still fire with the lid closed. Every #3 pass ran with this request held, so it is part of the validated mechanism, not an extra. If the request can't be created, the guard is `cannotConfirm` and the app doesn't arm.
- **No read-back in decisions.** `LidGuard` exposes `health`: `ok` or `cannotConfirm(reason)`. It no longer exposes an observed state. The `AppleClamshellCausesSleep` value read at lid close, where it is fresh, goes to the app's unified log (`log show`) as a notice, a diagnostic only. Only a transition gets the reading (#81): an open-to-closed lid event, or the first closed event when the lid state read at launch was open or unreadable. A DarkWake re-sends the clamshell message with the lid still closed, when the value is stale, so a closed event with the lid already closed logs "lid still closed; no fresh reading" at debug level, which isn't persisted, and takes no reading. Every lid event, repeats included, still triggers the re-apply burst and the display-off check (ADR-0008).
- **Guard failure.** A system-will-sleep notification while armed with the lid closed, with no safety rule having disarmed, means the guard failed. The app can't veto a lid sleep, but it records the guard failure, names it in the lid-open summary and shows the warning state.
- **Launch cleanup ignores the flag.** On every launch:
  - With no valid arming reason, the app calls `disarm()` unconditionally. This is idempotent and harmless if the flag is already clear.
  - With a valid reason, it re-arms through the normal path.
  - The watchdog's disarm is likewise unconditional.

Amended in #9 (2026-11-14), filling gaps found while building it:
- **`cannotConfirm` lasts until relaunch.** This covers a lost connection, an event source that didn't register, and 3 failed re-applies in a row. The app stays disarmed with the warning, and the menu says to relaunch. Otherwise the next poll would re-arm within seconds and hide the warning. Superseded for a lost connection by the #36 amendment below.
- **"The last arm call succeeded" means the initial arm.** A failed initial arm disarms at once. The 3-in-a-row rule governs re-applies only.
- **The failed re-apply count resets on disarm.**
- **A refused idle-sleep request isn't guard health.** It keeps its own path: the app doesn't arm, shows the warning, and retries on every poll.
- **Wake detection has a fallback.** The app re-applies on the system-power "has powered on" message. A timer tick more than two backstop intervals after the last one also counts as a wake. Whether a DarkWake sends the message is unverified on hardware.
- **An unreadable lid state counts as a guard failure.** A will-sleep while armed with the lid state unreadable counts, marked "lid state unknown".

Amended in #36 (2026-11-23), for a lost `IOPMrootDomain` connection:
- **A lost connection no longer lasts until relaunch.** The app and the watchdog each use the same reconnecting lid guard type, in their own process. It opens a fresh connection on the next arm, disarm or watchdog "can disarm" check after the current one can't confirm, not when health is read. It also retries a call that loses its connection once on a fresh one. The app's disarm reopens a lost connection even when the flag is known clear, since no clear would otherwise reopen it. Once a fresh connection is open, health is `ok` again and normal Policy resumes, so a busy watched agent can arm again. The other `cannotConfirm` reasons still last until relaunch, and the failed re-apply limit still applies.
- **A first open that fails at launch is retried the same way (#70).** The app carries on starting with no connection, disarmed for the lost connection with the flag possibly set, and each reading's disarm tries a fresh open, so it no longer needs a relaunch to arm.
- **The idle-sleep request is released when even a fresh connection can't clear the flag.** If no fresh connection opens, or the clear fails on it too, disarm releases the request anyway, so idle sleep can still take the Mac down. A clear refused on a connection that's still fine keeps the request, as before. Either way the flag still counts as possibly set: the failed clear stays shown, the arming journal is kept for the next launch and the watchdog, and every later disarm retries the clear.

Amended in #72 (2026-12-05): **the reading whose disarm reopens a lost connection decides on the reopened one.** Policy had decided on the lost connection before the disarm reopened it, so for that reading the app showed the stale "can't reach macOS power management" and posted a warning notification just as it was fixed. Policy now runs once more on the same reading with the guard healthy, so a busy watched agent arms on it. It runs once only, so a guard that loses each fresh connection can't loop. A disarm that leaves the guard unhealthy decides as before, and an arm that fails on the reopened connection still disarms (fail closed). After a launch whose first open failed (#70), the first open starts the watchdog wait instead, shown as starting up (ADR-0003).

## Consequences

- **"Confirmed" is weaker than ADR-0001 assumed.** The app can no longer prove the flag is set before the lid closes, only that it asked correctly and is listening for every known way the flag is cleared. A guard failure is detected afterwards, not prevented.
- **New known limitation: AC plug-in with the lid closed sleeps the Mac.** In both #3 runs on the M4 (macOS 26) the kernel began a lid sleep within about 1 s of the plug-in, before or as the first re-apply ran. This joins ADR-0001's undock case. The maintainer moves lid-closed on battery and docks lid-open, so neither is a normal path. The user docs' known limitations ([`docs/user/limitations.md`](../user/limitations.md)) document both, and the lid-open summary names the guard failure when it happens.
- **`status` and the menu** report what the app knows: armed (reason, since) with a healthy guard, or disarmed (reason). The last lid-close snapshot and any guard failure appear as history, not as current state.
- **The re-apply schedule rests on one Mac.** It was proven on the M4 only. The M1 (macOS 15) runs of tests 2 and 3, and test 3b (undock), are still open on #3.

## Considered Options

- **Gate arming on the read-back** (ADR-0001 as written). Rejected: the value is stale in both directions. A stale `No` looks like a confirmed arm, and a stale `Yes` refuses a good one.
- **Force a fresh snapshot before trusting an arm**, e.g. by waiting for an AC or lid event. Rejected: the app can't cause those events, and a lid close is too late.
- **Hold `PreventSystemSleep` while armed.** Tried in #3 (Clamshell does this around power transitions). On AC it turned the plug-in sleep into DarkWake rather than full wake. It is ignored on battery, so the Mac slept fully on unplug. It would also block system sleep on AC whenever armed, so its lifetime would be one more thing that could break fail closed. Rejected for v1.
- **Promote a DarkWake to full wake** by declaring user activity, then re-applying and turning the display off. Untested, and it would light the panel in a bag for a moment. Kept as a future option for the plug-in limitation, not built.
