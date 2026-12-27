# Safety

**What ships today:**

- **It needs the watchdog.** The app won't arm, and disarms, unless its watchdog is turned on and answering, and macOS confirms that it's turned on. The watchdog is a small companion that runs separately from the app. If the app crashes or hangs while armed, the watchdog relaunches it. If the relaunched app doesn't answer within 20 seconds, or the app would need a 4th relaunch within 5 minutes, the watchdog disarms on its own. **Turn Off Watchdog**, in the menu and in Settings > Permissions, is greyed out while the app is armed, so the app can't take the watchdog away from an armed Mac; turning it off in System Settings instead disarms.
- **Safety rules end a session early.** Whatever the reason for arming, the app disarms, and with the lid shut the Mac sleeps. The numbers below are the defaults:
  - **Battery cap:** after 2 hours lid-closed on battery, per lid-closed session. When the agent finishes and the app disarms normally, the session ends, so a later arming with the lid still shut starts a new 2 hours. The clock counts time asleep too, so a Mac woken hours later can go straight to "battery cap, until the lid opens". Connecting power, or opening the lid, starts the 2 hours again.
  - **Battery floor:** at or below 15% on battery power, the app disarms and won't arm. On power it's ignored.
  - **Thermal rule:** when macOS reports the Mac running seriously hot for 30 seconds, or critically hot at once.
  - **Hot bag:** when the Mac stays warm for 5 minutes lid-closed on battery, a sign it's in a bag.

  When one of these fires with the lid closed, the app won't arm again, for an agent, a manual override or `wns arm`, until you open the lid. That holds across a crash, a quit or a relaunch within the same boot, as long as the app could save it, so a Mac that cooled down in a bag stays asleep when macOS wakes it briefly. A restart clears it.

  Change the numbers in **Settings…** > Safety, within set ranges: see [First run and Settings](first-run-and-settings.md#safety). The thermal rule and the hot bag can be switched off there; the battery cap and the battery floor can't. Switching the thermal rule off only stops the disarm when the Mac runs seriously hot: critically hot always disarms. A stored value the app can't read, or that's outside its range, counts as unreadable: the app disarms rather than fall back to the defaults.
- **Desk mode is recorded, not exempt.** With the lid closed, on power and with an external display, macOS keeps the Mac awake on its own; `wns status` prints a `Desk mode:` line, and `wns status --json` reports it as `deskMode`. A desk-mode session gets no lid-open summary and is marked in History. The safety rules still apply, so unplugging with the lid closed and an agent busy is covered.
- **It fails closed.** If the app can't read the battery or power source, the thermal state or the safety settings, can't read which agents are running, can't keep the lid-sleep flag set, can't write its journal (its record of why it armed), or can't hold its own keep-awake request, it disarms or doesn't arm.
- **Quitting disarms.** So does logging out, and the termination signals (`SIGTERM`, `SIGINT`, `SIGHUP`, `SIGQUIT`). A crash or `kill -9` can't be caught; the watchdog and the next launch cover those.
- **Every launch clears what an earlier run left.** At launch, the app disarms unless it has a reason to be armed. A manual override chosen since the Mac last started resumes after a crash; one from before a restart is cleared.
- **It warns when something is wrong.** The icon shows a warning, and the menu says what, when:
  - the Mac went to sleep while armed with the lid closed (a guard failure);
  - the display couldn't be turned off with the lid closed (the app stays armed rather than strand the agent, and keeps trying);
  - the lid-sleep flag couldn't be cleared (the app keeps retrying);
  - the watchdog is off or not answering, so the app can't arm;
  - the app can't read the watchdog's registration: macOS has stopped telling it whether the watchdog is still turned on. The app stays armed for the first 2 minutes of that, as long as the watchdog goes on answering, then disarms until macOS answers again. If that doesn't clear, quit and reopen the app. Turning the watchdog on again wouldn't help, so the menu doesn't offer it;
  - the watched-agent setting can't be read, so no agent is watched;
  - the app can't read which agents are running, the battery or power source, the thermal state or the safety settings;
  - the app can't read its record that a safety rule fired with the lid closed, so it won't arm until you open the lid;
  - the app disarmed, or couldn't arm, because something failed: it couldn't set or keep the lid-sleep flag, couldn't write its journal, couldn't create its keep-awake request, or couldn't reach macOS power management. The menu names which.

  A warning is also posted as a notification when permission allows, so you see it even when the icon is hidden behind the notch. So is a change of its kind, between "closing the lid sleeps the Mac" and "may not sleep the Mac", when the warnings differ from those last notified.
- **You stay in control.** **Disarm** is in the menu whenever the app is armed or an override is set, **Quit who-needs-sleep** always is, and `wns disarm` works from a terminal. A disarm holds off the agents that were busy when you chose it, until each is idle or the lid opens after being closed. **Allow Agents Again** in the menu ends that early. A Claude Code run can sometimes arm the app again after you disarm, unless it's in a held-off T3 Code, so check [the menu-bar icon](menu-bar-icon.md) before you close the lid: if the app is still disarmed then, the Mac goes to sleep. See [Overview](overview.md).
