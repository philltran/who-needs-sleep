# who-needs-sleep

A macOS menu-bar app that keeps a MacBook awake with the lid closed while a coding agent is working, so you can close the lid on a busy agent and carry the Mac somewhere else without the agent stopping. The rest of the time the Mac sleeps as it normally would.

It's a personal tool, built for one workflow (Claude Code and Codex on Apple Silicon MacBooks) and shared under the MIT licence as it is. It is still in development: the features listed under [Planned](#planned) aren't built yet.

## What it does

The app is **armed** only while a **watched agent** is **busy**, or while you've chosen a **manual override**. While it's armed, closing the lid doesn't sleep the Mac. The rest of the time it's **disarmed**, and closing the lid sleeps the Mac as usual.

- **Watched agents** are the Claude Code and Codex command-line tools. Desktop agent apps aren't watched, because they ask macOS to stay awake all day whether they're working or not.
- **Busy** means the agent, or anything it launched, is asking macOS to stay awake or is running a tool command (a build, a test run, a shell command). An agent sitting idle at its prompt isn't busy. It stays busy for a short hold-off after both stop: 90 seconds for Claude Code and 5 minutes for Codex, which makes no keep-awake requests of its own.
- The app checks every 2 seconds, so it arms within a few seconds of an agent getting busy.
- **Manual override:** **Keep Awake Manually** in the menu arms the app for 1, 2 or 4 hours, or until you turn it off. A timed override ends on its own. A busy agent still counts as the reason while the override runs, and the override takes over when the agent finishes.
- **Disarm** in the menu disarms at once, whatever the reason, and ends any override. A busy agent can't arm the app again until the app has seen no watched agent busy. A manual override chosen meanwhile still arms.
- While armed, the app also keeps the Mac from idle-sleeping with the lid open. The display can still sleep.
- **History…** in the menu opens a window listing the last 50 lid-closed sessions, newest first: start, end, arming reason, disarm reason, battery used, peak thermal state and network gaps and switches, with desk-mode sessions and ones the app stopped during marked. It shows a session as soon as it's recorded.
- When the lid closes while armed, the app turns the display off, so macOS locks as it does whenever the display turns off (see [Recommended macOS settings](#recommended-macos-settings)). It leaves the displays alone while an external display is connected.

### The menu-bar icon

The icon says what closing the lid will do:

| Icon | Closing the lid |
| --- | --- |
| `>_` | won't sleep the Mac: an agent is busy |
| `◷_` (a clock and an underscore) | won't sleep the Mac until the manual override ends |
| A crescent holding `>_` | sleeps the Mac |
| The crescent holding `>_`, dimmed | not confirmed yet: the app is still starting up |
| A triangle holding a crescent | sleeps the Mac, but something is wrong: open the menu |
| A triangle holding `>_` | may not sleep the Mac, and something is wrong: open the menu |

The menu's first line says the same in words, with the reason: for example "Armed, Claude Code is busy. Closing the lid won't sleep the Mac."

### The `wns` command

`wns` lets you, a script or an agent ask whether closing the lid will sleep the Mac, and start or end a manual override:

```sh
wns status            # the state, for people
wns status --json     # the state, for scripts and agents
wns arm --for 2h      # a manual override for 2 hours (or `wns arm` until you turn it off)
wns disarm            # the menu's Disarm
wns log               # the last 50 lid-closed sessions, as the History window shows them (--json for scripts)
```

It talks to the running app, so it fails while the app isn't running. To install it, choose **Install Command-Line Tool…** in the menu; see [docs/cli.md](docs/cli.md) for everything it does.

## How it works without root

Most apps that keep a closed Mac awake run `sudo pmset disablesleep 1`. That needs root, survives a crash or a restart, and turns off the kernel's own emergency sleep, so a Mac can be left unable to sleep or overheating in a bag.

who-needs-sleep doesn't use root, `sudo`, a sudoers rule or a privileged helper. It sets the kernel's clamshell flag: the lid-sleep switch macOS itself uses, which any app can set through the `IOPMrootDomain` power-management interface. That flag:

- **lives only in the running kernel.** Nothing is written to disk, so restarting the Mac clears it.
- **only decides whether closing the lid sleeps the Mac.** From Apple's open-source kernel, the emergency sleep for a critically low battery or overheating doesn't depend on it. This hasn't been tested on hardware, on purpose.
- **is undocumented.** A macOS update could change it.

macOS's power management resets the flag on its own at some power, wake and display changes, so while armed the app sets it again after each one, and every 5 seconds as well.

## Safety

**What ships today:**

- **It needs the watchdog.** The app won't arm, and disarms, unless its watchdog is turned on and answering. The watchdog is a small companion that runs separately from the app. If the app crashes or hangs while armed, the watchdog relaunches it. If the relaunched app doesn't answer within 20 seconds, or the app would need a 4th relaunch within 5 minutes, the watchdog disarms on its own.
- **Safety rules end a session early.** Whatever the reason for arming, the app disarms, and with the lid shut the Mac sleeps:
  - **Battery cap:** after 2 hours lid-closed on battery. Connecting power, or opening the lid, starts the 2 hours again.
  - **Battery floor:** at or below 15% on battery power, the app disarms and won't arm. On power it's ignored.
  - **Thermal rule:** when macOS reports the Mac running seriously hot for 30 seconds, or critically hot at once.
  - **Hot bag:** when the Mac stays warm for 5 minutes lid-closed on battery, a sign it's in a bag.

  When one of these fires with the lid closed, the app won't arm again, for an agent, a manual override or `wns arm`, until you open the lid. That holds across a crash or a relaunch, so a Mac that cooled down in a bag stays asleep when macOS wakes it briefly. A restart clears it. There's no settings window yet ([#19](https://github.com/philltran/who-needs-sleep/issues/19)), so the defaults above apply.
- **Desk mode is only a label for now.** With the lid closed, on power and with an external display, macOS keeps the Mac awake on its own; `wns status` prints a `Desk mode:` line, and `wns status --json` reports it as `deskMode`. The safety rules still apply, so unplugging with the lid closed and an agent busy is covered.
- **It fails closed.** If the app can't read the battery or power source, the thermal state or the safety settings, can't read which agents are running, can't keep the lid-sleep flag set, can't write its journal (its record of why it armed), or can't hold its own keep-awake request, it disarms or doesn't arm.
- **Quitting disarms.** So does logging out, and the termination signals (`SIGTERM`, `SIGINT`, `SIGHUP`, `SIGQUIT`). A crash or `kill -9` can't be caught; the watchdog and the next launch cover those.
- **Every launch clears what an earlier run left.** At launch, the app disarms unless it has a reason to be armed. A manual override chosen since the Mac last started resumes after a crash; one from before a restart is cleared.
- **It warns when something is wrong.** The icon shows a warning, and the menu says what, when:
  - the Mac went to sleep while armed with the lid closed (a guard failure);
  - the display couldn't be turned off with the lid closed (the app stays armed rather than strand the agent, and keeps trying);
  - the lid-sleep flag couldn't be cleared (the app keeps retrying);
  - the watchdog is off or not answering, so the app can't arm;
  - the watched-agent setting can't be read, so no agent is watched;
  - the app can't read which agents are running, the battery or power source, the thermal state or the safety settings;
  - the app can't read its record that a safety rule fired with the lid closed, so it won't arm until you open the lid;
  - the app disarmed, or couldn't arm, because something failed: it couldn't set or keep the lid-sleep flag, couldn't write its journal, couldn't create its keep-awake request, or couldn't reach macOS power management. The menu names which.

  A warning is also posted as a notification when permission allows, so you see it even when the icon is hidden behind the notch. So is a change of its kind, between "closing the lid sleeps the Mac" and "may not sleep the Mac", when the warnings differ from those last notified.
- **You stay in control.** **Disarm** is in the menu whenever the app is armed or an override is set, **Quit who-needs-sleep** always is, and `wns disarm` works from a terminal.

### Planned

Not built yet:

- **Hotspot failover** onto your phone's hotspot when Wi‑Fi drops during a lid-closed session ([#17](https://github.com/philltran/who-needs-sleep/issues/17)), and **switch-back** to a known network ([#18](https://github.com/philltran/who-needs-sleep/issues/18)).
- **First-run screen, Settings window, Permissions and start at login** ([#19](https://github.com/philltran/who-needs-sleep/issues/19)).

## Requirements

- A Mac with Apple Silicon, on macOS 15 or later.
- Xcode 26 or later, to build the app. The Command Line Tools alone can build the core package (`make build`) but not the app or the tests.

## Install

1. Build the app:

   ```sh
   git clone https://github.com/philltran/who-needs-sleep.git
   cd who-needs-sleep
   make app
   ```

   This makes `build/WhoNeedsSleep.app`, signed ad hoc, so it needs no Apple Developer account.

2. Copy it to `/Applications` (or `~/Applications`) and open it from there:

   ```sh
   ditto build/WhoNeedsSleep.app /Applications/WhoNeedsSleep.app &&
     open /Applications/WhoNeedsSleep.app
   ```

   It's a menu-bar app, so it has no Dock icon or window.

3. **Turn on the watchdog.** Until you do, the icon shows a warning and the app won't arm. Choose **Turn On Watchdog** in the menu. If macOS asks you to approve it, choose **Open Login Items Settings** and turn on **WhoNeedsSleep** under **Allow in the Background**.

4. Optionally, choose **Install Command-Line Tool…** to link `wns` into `~/.local/bin`. It tells you if that folder isn't on your PATH.

5. Optionally, have the app open at login: System Settings > General > Login Items & Extensions > **Open at Login**, then add WhoNeedsSleep. The app doesn't offer this itself yet.

Build on each Mac you run it on. An ad-hoc build copied from another Mac is quarantined, and macOS won't open it until you allow it in System Settings > Privacy & Security.

### Updating

Quit the app (**Quit who-needs-sleep** in the menu), build again, and replace the whole app rather than copying over it. The commands are chained, so a failed build leaves the installed app alone:

```sh
make app &&
  rm -rf /Applications/WhoNeedsSleep.app &&
  ditto build/WhoNeedsSleep.app /Applications/WhoNeedsSleep.app &&
  open /Applications/WhoNeedsSleep.app
```

**After installing an ad-hoc rebuild, choose Turn On Watchdog Again** when the menu offers it. macOS ties the watchdog to the exact build that was turned on, and every ad-hoc rebuild is a new one. Until you do, the app says the watchdog changed or isn't responding, and won't arm. A build signed with your own Team ID (see [Signing](#signing-and-notarization)) keeps the watchdog on across rebuilds.

## Uninstall

1. Choose **Quit who-needs-sleep** in the menu. Quitting disarms.
2. Turn off the watchdog: System Settings > General > Login Items & Extensions, and turn off **WhoNeedsSleep** under **Allow in the Background**. If you added the app under **Open at Login**, remove it there too.
3. Delete the app and what it keeps:

   ```sh
   rm -rf /Applications/WhoNeedsSleep.app                    # or ~/Applications
   [ -L ~/.local/bin/wns ] && rm ~/.local/bin/wns            # the wns link, if you installed it
   rm -rf ~/Library/Application\ Support/who-needs-sleep     # the journal and wns's socket
   defaults delete dev.who-needs-sleep.app                   # the app's settings
   ```

4. If you added `~/.local/bin` to your PATH just for `wns`, remove that line from your shell's startup file.

The lid-sleep flag doesn't outlive a restart, so restarting the Mac clears anything a crashed copy left behind.

## Recommended macOS settings

- **Require a password as soon as the display turns off.** System Settings > Lock Screen > "Require password after screen saver begins or display is turned off": **Immediately**. The app turns the display off when the lid closes while armed, and this setting is what locks the Mac then. The app doesn't lock it for you.
- **Join hotspots automatically.** In System Settings > Wi‑Fi, set "Ask to join hotspots" to **Automatic**. It's the setting for nearby Personal Hotspots when no known network is available, so look for that if the label differs on your macOS. macOS then joins a nearby Personal Hotspot by itself, which helps an agent stay online while you move the Mac with the lid closed. With the lid shut there's no one to answer "Ask". This advice may change once hotspot failover and switch-back ship ([#17](https://github.com/philltran/who-needs-sleep/issues/17), [#18](https://github.com/philltran/who-needs-sleep/issues/18)).

## Known limitations

- **Undocking with the lid closed is expected to sleep the Mac.** macOS resets the lid-sleep flag as power or the external display is disconnected, and decides about the lid in the same moment, before the app can set the flag again. This hasn't been measured yet. Dock and undock with the lid open.
- **Plugging in power with the lid closed sleeps the Mac.** This was measured on macOS 26: the Mac began to sleep within about a second of the charger going in, before the app could set the flag again. Plug in with the lid open. Afterwards, the menu reports a guard failure.
- **Codex thinking for more than 5 minutes without running a command looks idle,** so with the lid closed the Mac sleeps.
- **Claude Code installed with an old npm release** that runs as a Node script isn't watched. Update it, or use the native installer.
- **A timed manual override follows the wall clock.** Setting the clock back makes it last longer.
- **Display-off is skipped while any other display is connected,** including Sidecar and AirPlay displays, so the built-in display can stay on with the lid closed then.
- **Some behaviour has only been checked on macOS 26 so far:** setting the flag again after power changes, and turning the display off. Their runs on macOS 15 are still to do.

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

## Development

```sh
make build      # build the core package (the Command Line Tools are enough)
make test       # run the core package's tests (needs Xcode)
make app        # build build/WhoNeedsSleep.app (needs Xcode)
make clean      # remove what these built
```

Run them with macOS's own `make`. The app is a thin Xcode project (the app, the watchdog and `wns`); all the logic is in the local Swift package `Packages/WhoNeedsSleepCore`, tested with `swift test` and Swift Testing.

- [`CONTEXT.md`](CONTEXT.md) defines the project's terms (armed, watched agent, busy, lid-closed session…).
- Design decisions live in [`docs/adr/`](docs/adr/).
- [`docs/cli.md`](docs/cli.md) documents `wns` and its socket protocol.
- [`docs/research/`](docs/research/) has the research on other apps and on the mechanism.

### Signing and notarization

Builds are signed ad hoc by default, so a fresh clone builds with no Apple Developer account. Signing comes from `Config/Signing.xcconfig`, which optionally includes `Config/Signing.local.xcconfig`. That file is gitignored, so your identity and Team ID stay out of the repo.

**To sign with your own identity,** copy the example and fill it in:

```sh
cp -n Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
```

Set `CODE_SIGN_IDENTITY` to a certificate in your keychain and `DEVELOPMENT_TEAM` to your Team ID, then run `make app` again. After switching signing either way, choose **Turn On Watchdog Again** once.

**To notarize,** which needs a paid Apple Developer membership:

1. Set `CODE_SIGN_IDENTITY = Developer ID Application` in `Config/Signing.local.xcconfig`, with your Team ID.
2. Save your notarization credentials in the keychain once, under the profile name `who-needs-sleep`. It asks for an app-specific password:

   ```sh
   xcrun notarytool store-credentials who-needs-sleep --apple-id you@example.com --team-id YOUR_TEAM_ID
   ```

3. Build, notarize and staple:

   ```sh
   make app notarize
   ```

   `make notarize` zips `build/WhoNeedsSleep.app`, submits it with `xcrun notarytool` and waits, staples the ticket to the app, and checks it with Gatekeeper. It refuses an app that isn't signed with a Developer ID Application identity, before uploading anything. To use another keychain profile, run `make notarize NOTARY_PROFILE=<name>`. If Apple rejects the build, `xcrun notarytool log <submission id> --keychain-profile who-needs-sleep` says why.

`make app` always builds the way notarization needs: without the debugger entitlement, and with a secure timestamp, so a Developer ID build needs the network.

## Licence

[MIT](LICENSE).
