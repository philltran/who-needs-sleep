---
status: accepted
---

# A safety rule that fires with the lid closed latches until the lid opens

The safety rules (#10) end a lid-closed session early, and with the lid shut the Mac then sleeps. A lid-closed session ends when the app disarms, so without more state, the next reading with the lid still closed starts a new one. macOS wakes a closed Mac on its own (DarkWake for Power Nap, network maintenance or a scheduled wake), and ADR-0007 re-applies on DarkWake. On such a wake the agent may still be busy, the Mac has cooled, and the battery cap's clock would start again from zero. The app would re-arm, and the battery cap, the hot bag and the thermal rule would cap nothing.

## Decision

- **The safety latch.** When the battery cap, the hot bag, the thermal rule or the battery floor fires with the lid closed or unknown, the app refuses to arm, for any arming reason including a manual override, until a reading shows the lid open. Opening the lid is the evidence that the user is back with the Mac.
- **An unknown lid counts as closed,** both when the rule fires and when deciding whether the latch can end.
- **Fail closed doesn't latch.** A battery, power or thermal reading that can't be read disarms the app, which re-arms once the readings are back, unless a rule latched behind it. An unreadable sensor isn't evidence of a bag.
  - **It doesn't end the lid-closed session either,** while the lid stays closed or unknown. This holds for any fail-closed disarm, that is any disarm reason that is a warning, such as an unreadable reading or setting, an unconfirmed guard, an unhealthy watchdog, or a lid-sleep flag, journal or keep-awake request the app couldn't set. The session's start, the battery cap's clock and the hot bag's warm clock carry over to the next arm, so one unreadable reading late in a bag session can't hand it a fresh battery cap. Their usual resets still apply: the lid opening, power connecting, a nominal reading. A disarm that isn't fail closed, such as the agent finishing, ends the session as before.
  - **The clocks keep running during the disarm,** so the battery cap or the hot bag can fire, and latch, while the app is disarmed. Only the battery cap counts the wall clock with sleep included, so a DarkWake hours later goes straight to "battery cap, until the lid opens". The warm clock, like the thermal debounce, starts again after a reading gap of more than 10 s, and only on a fair-or-worse reading; an unreadable or nominal reading at the wake clears it, so the hot bag never fires without warm evidence since the gap.
- **With the lid open, nothing latches.** The battery floor and the thermal rule apply with the lid open too (#10), and there the app re-arms as soon as the condition clears.
- **The disarm reason stays the rule that fired** for as long as the latch holds, so the menu, the icon and `wns status` say why the app won't arm, unless a higher-ranked failure applies: an unconfirmed guard, an unhealthy watchdog or unreadable safety settings. The latch still holds behind it.
- **The latch is set by the rule, not by the transition or the reason shown.** With the lid closed or unknown, any of those four rules that fires sets the latch, whether or not the app was armed, and even behind a higher-ranked failure that is the reason shown (an unconfirmed guard, an unhealthy watchdog, unreadable safety settings, an unreadable power source or thermal state). So a critical reading that refuses to arm during a DarkWake latches, and so does critical heat seen while the watchdog isn't answering. Each rule is judged only from what it needs: critical from the thermal state alone, serious from the thermal state and the settings, the battery floor from the power reading and the settings, and the battery cap and the hot bag from the power reading, the settings and their clocks. The hot bag needs no current thermal reading, since its warm clock carries on while the thermal state can't be read, until a reading gap clears it. A rule that can't be judged doesn't latch. The latch keeps the first rule; a later one doesn't replace it (an unreadable latch is the exception, below). When a rule latches, the reason shown at that poll is already the latched rule, unless an unconfirmed guard, an unhealthy watchdog or unreadable safety settings outrank it.
- **A check between polls looks after the latch too.** A thermal or power-source change, or `wns status`, runs Policy at once. While the app is disarmed, that check can set the latch, or end it on a lid-open reading, but never arms; arming waits for the next poll. As it applies no decision, the reason shown catches up with a latch it set at the next poll, about 2 s later.
- **The latch is journaled.** It survives an app crash, a watchdog relaunch and a quit and relaunch within the same boot, since any of these can happen during a DarkWake. A latch that can't be written or read counts as set (fail closed); a write that failed is retried at every reading until it succeeds or the lid opens. A restart clears it, because a reboot needs the lid open, or a deliberate act, to log in.
  - **A latch that can't be read** has no rule to name, so its reason is its own warning: "can't read the safety latch, until the lid opens". A reading with the lid open ends it and clears the file. A rule that fires while it holds replaces it and is journaled, so a relaunch in the same boot finds that rule even if the file it couldn't read was an old one.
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
