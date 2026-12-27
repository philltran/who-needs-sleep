# How it works without root

Most apps that keep a closed Mac awake run `sudo pmset disablesleep 1`. That needs root, survives a crash or a restart, and turns off the kernel's own emergency sleep, so a Mac can be left unable to sleep or overheating in a bag.

who-needs-sleep doesn't use root, `sudo`, a sudoers rule or a privileged helper. It sets the kernel's clamshell flag: the lid-sleep switch macOS itself uses, which any app can set through the `IOPMrootDomain` power-management interface. That flag:

- **lives only in the running kernel.** Nothing is written to disk, so restarting the Mac clears it.
- **only decides whether closing the lid sleeps the Mac.** From Apple's open-source kernel, the emergency sleep for a critically low battery or overheating doesn't depend on it. This hasn't been tested on hardware, on purpose.
- **is undocumented.** A macOS update could change it.

macOS's power management resets the flag on its own at some power, wake and display changes, so while armed the app sets it again after each one, and every 5 seconds as well.

## Check the state yourself

**`wns status`** (or the menu) is the quickest check. To see it from macOS:

- **The app's keep-awake request.** The app holds one for exactly as long as it's armed, whatever the reason:

  ```sh
  pmset -g assertions | grep "who-needs-sleep"
  ```

  While armed this prints a line like `pid 1234(WhoNeedsSleep): … PreventUserIdleSystemSleep named: "who-needs-sleep: armed"`. Nothing means the app is disarmed. This shows what the app has decided, not the kernel flag itself.

- **The lid, from the I/O Registry:**

  ```sh
  ioreg -r -k AppleClamshellState -d 1 | grep AppleClamshell
  ```

  `AppleClamshellState` says whether the lid is closed (`Yes`) or open (`No`). `AppleClamshellCausesSleep` is macOS's own note of whether closing the lid would sleep the Mac, **but it is not proof either way.** macOS only updates it at certain events, such as lid, power and desk-mode changes, so between them it can be out of date in either direction: it can read `No` long after the flag was cleared, or `Yes` while the Mac is armed.

- **Whether the Mac slept with the lid closed,** after the fact:

  ```sh
  pmset -g log | grep "Clamshell Sleep"
  ```

  No new entry during a lid-closed stretch means the lid didn't sleep the Mac.

Nothing short of closing the lid proves the flag is set. That's why the app sets it again at every change that could clear it, and reports a guard failure when the Mac slept anyway.

## The event log

The app and its watchdog each keep a log of what they did, so a problem can still be explained days later. macOS's own log can drop the app's lines within hours. They're plain text files in the app's Application Support folder:

- `~/Library/Application Support/who-needs-sleep/app-events.log`
- `~/Library/Application Support/who-needs-sleep/watchdog-events.log`

To open the folder in Finder, choose Go > Go to Folder… and paste `~/Library/Application Support/who-needs-sleep`. Or, in Terminal:

```sh
tail -n 50 ~/Library/Application\ Support/who-needs-sleep/*-events.log
```

Each line is a time and what happened. Times are in UTC (the `Z` at the end), not your Mac's time zone:

```text
2027-01-15T08:00:00.250Z armed: Claude Code is busy
2027-01-15T08:04:12.031Z lid closed
2027-01-15T08:31:40.508Z disarmed: no watched agent is busy
```

- **What the app records:** when it launched (with its version, build and process ID) and quit, armed and disarmed with the reason, the lid closing and opening and where it was at launch, the Mac sleeping and waking, warnings starting and ending, safety rules firing, guard failures, changes in the watchdog's health, slow readings of the watchdog's registration or of the running processes, the app going 2 minutes without a finished reading of the processes, and heartbeats to the watchdog that ran late. While the app stays armed, a manual override and an agent taking over from each other is recorded as `still armed`, but one busy agent taking over from another isn't recorded. `the Mac woke` includes the brief wakes macOS makes on its own with the screen off, so a night with the lid shut can show several. A launch with no `quit` before it means the app crashed, was killed, or the Mac went down.
- **What the watchdog records:** when it started, and when it killed, relaunched or disarmed for the app.
- **How much is kept:** 30 days, and 5 MB for the two files together. The oldest entries go first.
- **What's never in it:** command lines, file paths, network names and session names. An agent you added by hand is recorded only as "an agent added by hand". The log stays on your Mac: nothing sends it anywhere.
- **It's only a record.** The app never reads it to decide anything, and carries on as usual if it can't be written. You can delete the files at any time.

**For a bug report,** copy the lines from both files around the time of the problem. They show when your Mac was open, closed, asleep and in use, so check them for anything you'd rather not share, and leave out the days that don't matter.

[Uninstalling](uninstall.md) deletes both files along with the rest of the folder.
