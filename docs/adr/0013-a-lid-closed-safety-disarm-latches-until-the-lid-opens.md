---
status: accepted
---

# A safety rule that fires with the lid closed latches until the lid opens

The safety rules (#10) end a lid-closed session early, and with the lid shut the Mac then sleeps. A lid-closed session ends when the app disarms, so without more state, the next reading with the lid still closed starts a new one. macOS wakes a closed Mac on its own (DarkWake for Power Nap, network maintenance or a scheduled wake), and ADR-0007 re-applies on DarkWake. On such a wake the agent may still be busy, the Mac has cooled, and the battery cap's clock would start again from zero. The app would re-arm, and the battery cap, the hot bag and the thermal rule would cap nothing.

## Decision

- **The safety latch.** When the battery cap, the hot bag, the thermal rule or the battery floor disarms the app with the lid closed, the app refuses to arm, for any arming reason including a manual override, until a reading shows the lid open. Opening the lid is the evidence that the user is back with the Mac.
- **An unknown lid counts as closed,** both when the rule fires and when deciding whether the latch can end.
- **Fail closed doesn't latch.** A battery, power or thermal reading that can't be read disarms the app, which re-arms once the readings are back. An unreadable sensor isn't evidence of a bag.
  - **It doesn't end the lid-closed session either,** while the lid stays closed or unknown. The session's start, the battery cap's clock and the hot bag's warm clock carry over to the next arm, so one unreadable reading late in a bag session can't hand it a fresh battery cap. Their usual resets still apply: the lid opening, power connecting, a nominal reading. A disarm that isn't fail closed, such as the agent finishing, ends the session as before.
- **With the lid open, nothing latches.** The battery floor and the thermal rule apply with the lid open too (#10), and there the app re-arms as soon as the condition clears.
- **The disarm reason stays the rule that fired** for as long as the latch holds, so the menu, the icon and `wns status` say why the app won't arm, unless a higher-ranked failure applies: an unconfirmed guard, an unhealthy watchdog or unreadable safety settings. The latch still holds behind it.
- **The latch is set by the rule, not by the transition.** Whenever one of those four rules is Policy's decision with the lid closed or unknown, the latch is set, whether or not the app was armed. So a critical reading that refuses to arm during a DarkWake latches too.
- **The latch is journaled.** It survives an app crash, a watchdog relaunch and a quit and relaunch within the same boot, since any of these can happen during a DarkWake. A latch that can't be written or read counts as set (fail closed); a write that failed is retried at every reading until it succeeds or the lid opens. A restart clears it, because a reboot needs the lid open, or a deliberate act, to log in.
  - **A latch that can't be read** has no rule to name, so its reason is its own warning: "can't read the safety latch, until the lid opens". A reading with the lid open ends it and clears the file.
  - **A clear that fails** with the lid open still ends the latch in memory, so the app can arm, and the clear is retried at every reading with the lid open. The file left behind can only err closed: a relaunch with the lid closed before the retry succeeds finds the latch set again.

## Consequences

- **A Mac that cooled down in a bag stays disarmed** until it's opened, even if an agent is still busy and a later reading would pass every rule. This is intended.
- **Plugging in power doesn't end the latch.** With the lid closed, connecting power sleeps the Mac anyway (ADR-0007), and desk mode is reached by opening the lid, docking and closing it again.
- **`wns arm` can't override the latch.** A script can't keep a Mac awake that a safety rule put to sleep in a bag.
- **An idle Mac in desk mode that runs hot latches too,** so an agent can't arm it until the lid has been opened.
- **The lid-closed session's start isn't journaled,** only the latch. After a crash or watchdog relaunch mid-session, the battery cap's clock and the hot bag's warm clock start again from the relaunch. #15's SessionLog, which records sessions, is the place to carry the start across.

## Considered Options

- **No latch; re-arm whenever the condition clears.** Rejected: DarkWake re-arms, as above.
- **Latch for a fixed time.** Rejected: any length is a guess, and the bag case can outlast it.
- **Keep the latch in memory only.** Rejected: a crash during a DarkWake would clear a safety decision, the opposite of fail closed.
