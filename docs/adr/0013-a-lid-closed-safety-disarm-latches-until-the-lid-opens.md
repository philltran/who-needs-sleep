---
status: accepted
---

# A safety rule that fires with the lid closed latches until the lid opens

The safety rules (#10) end a lid-closed session early, and with the lid shut the Mac then sleeps. A lid-closed session ends when the app disarms, so without more state, the next reading with the lid still closed starts a new one. macOS wakes a closed Mac on its own (DarkWake for Power Nap, network maintenance or a scheduled wake), and ADR-0007 re-applies on DarkWake. On such a wake the agent may still be busy, the Mac has cooled, and the battery cap's clock would start again from zero. The app would re-arm, and the battery cap, the hot bag and the thermal rule would cap nothing.

## Decision

- **The safety latch.** When the battery cap, the hot bag, the thermal rule or the battery floor disarms the app with the lid closed, the app refuses to arm, for any arming reason including a manual override, until a reading shows the lid open. Opening the lid is the evidence that the user is back with the Mac.
- **An unknown lid counts as closed,** both when the rule fires and when deciding whether the latch can end.
- **Fail closed doesn't latch.** A battery, power or thermal reading that can't be read disarms the app, which re-arms once the readings are back. An unreadable sensor isn't evidence of a bag.
- **With the lid open, nothing latches.** The battery floor and the thermal rule apply with the lid open too (#10), and there the app re-arms as soon as the condition clears.
- **The disarm reason stays the rule that fired** for as long as the latch holds, so the menu, the icon and `wns status` say why the app won't arm.
- **The latch is journaled.** It survives an app crash, a watchdog relaunch and a quit and relaunch within the same boot, since any of these can happen during a DarkWake. A latch that can't be written or read counts as set (fail closed). A restart clears it, because a reboot needs the lid open, or a deliberate act, to log in.

## Consequences

- **A Mac that cooled down in a bag stays disarmed** until it's opened, even if an agent is still busy and a later reading would pass every rule. This is intended.
- **Plugging in power doesn't end the latch.** With the lid closed, connecting power sleeps the Mac anyway (ADR-0007), and desk mode is reached by opening the lid, docking and closing it again.
- **`wns arm` can't override the latch.** A script can't keep a Mac awake that a safety rule put to sleep in a bag.

## Considered Options

- **No latch; re-arm whenever the condition clears.** Rejected: DarkWake re-arms, as above.
- **Latch for a fixed time.** Rejected: any length is a guess, and the bag case can outlast it.
- **Keep the latch in memory only.** Rejected: a crash during a DarkWake would clear a safety decision, the opposite of fail closed.
