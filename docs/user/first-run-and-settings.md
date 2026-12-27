# First run and Settings

## First run

The first time you open the app, a welcome window explains what it does, when it arms and its safety rules. It has two settings:

- **Start at login** is on by default. The app then opens whenever you log in, so it's always there when an agent gets busy.
- **Enable crash protection (required)** turns on the watchdog, the small companion that relaunches the app if it crashes while armed and disarms if it doesn't recover. Choose **Turn On Watchdog**. If macOS asks you to approve it, choose **Open Login Items Settings** and turn on **WhoNeedsSleep** under **Allow in the Background**. The app won't arm until the watchdog is on.

**Done** is available once crash protection is on, and it applies Start at login. Closing the window any other way doesn't turn on Start at login: you can turn it on later in **Settings…** > General. The window then opens again the next time the app starts, until the watchdog is on. If you already turned the watchdog on from the menu, the app skips the welcome window.

The window also reminds you that the app turns the display off when the lid closes while armed but doesn't lock the Mac. **Open Lock Screen Settings** takes you to the setting that does: see [Recommended macOS settings](settings.md).

## Settings

Choose **Settings…** in the menu (⌘, while the menu is open). Every change is saved at once and takes effect without relaunching: within a couple of seconds for the watched agents, and at the next decision for the safety rules.

### General

- **Start at Login:** opens the app at login. If macOS needs you to approve it, **Open Login Items Settings** takes you there. If you added the app under **Open at Login** by hand in an earlier version, remove that entry in System Settings > General > Login Items & Extensions before turning this on, or the app may open twice.
- **Keep Awake Manually:** the three durations the menu's **Keep Awake Manually** offers, each from 1 to 24 hours. By default they're 1, 2 and 4 hours. The menu lists each duration once, shortest first, plus **Until I Turn It Off**. `wns arm --for` takes any duration up to 24 hours, whatever these say.
- **Command-Line Tool:** **Install Command-Line Tool…** links `wns` into `~/.local/bin`, as the menu item does. See [The `wns` command](cli.md).

### Agents

A checkbox for each watched agent the app knows, Claude Code, Codex and T3 Code, and its hold-off: how long it stays busy after it stops asking macOS to stay awake and stops running tool commands. Hold-offs run from 10 seconds to 1 hour; by default they're 90 seconds for Claude Code and T3 Code, and 5 minutes for Codex. Unchecking an agent stops it arming the app. With every agent unchecked, only a manual override arms it.

The app keeps each agent's own detection rules, so an update that improves them applies even after you change its hold-off. An agent added to the settings by hand, rather than in this window, is listed as "set outside Settings", each on its own row, even when two share a name. Unchecking one removes only that one.

#### T3 Code

T3 Code counts as busy while it's keeping the Mac awake for its own agents, whichever agent it's running, and not just because it's open.

- **Leave its own setting on.** That's "Keep awake while agents work" in T3 Code's settings, which is on by default. With it off, the app can't tell that T3 Code is working. T3 Code says closing the lid still puts the Mac to sleep; this app covers that part.
- **It covers more than runs.** T3 Code also keeps the Mac awake while background tasks are pending, and while a pull request it's watching has checks pending. The app stays armed for those too, within the [safety rules](safety.md).
- **It lets go slowly.** T3 Code waits about a minute after its last run, and then its hold-off here starts.
- **Disarm holds off all of T3 Code.** If T3 Code is busy when you choose **Disarm**, nothing running in it arms the app until T3 Code is released: not the run you disarmed during, and not a new session you start there later, a Claude Code one included.
  - **When it's released.** Once T3 Code is idle or has quit, when the lid opens after being closed, when you choose **Allow Agents Again** in the menu, or if you uncheck T3 Code here. Runs that overlap can keep it held off for hours.
  - **A session that was running a command when you disarmed** is also held off on its own, so it can stay held off after T3 Code is released, until it's idle too.
  - **A long hold-off can arm the app after the run has ended.** If an agent running in T3 Code has a hold-off more than about a minute longer than T3 Code's, such as Codex in one of its terminals or Claude Code with its hold-off raised, it can still count as busy when T3 Code is released, and the app then arms until that hold-off runs out.
  - **Claude Code and Codex outside T3 Code** still arm the app as usual.
- **If you changed the watched agents before T3 Code was added,** it's unchecked. Check it to turn it on. Watching Claude Code alone doesn't cover its sessions in T3 Code while they wait on the model for longer than the hold-off.

### Safety

The thresholds for the [safety rules](safety.md):

| Setting | Default | Range | Can be switched off |
| --- | --- | --- | --- |
| Battery cap | 2 h | 5 min to 12 h | No |
| Battery floor | 15% | 1% to 100% | No |
| Disarm when the Mac runs seriously hot, after | 30 s | 5 s to 10 min | Yes |
| Disarm when the Mac stays warm lid-closed on battery (hot bag), after | 5 min | 1 min to 2 h | Yes |

Switching off the thermal rule only stops the app disarming when the Mac runs seriously hot. Critically hot always disarms at once.

### Permissions

The status of each approval the app uses, with a button to fix one that's missing:

- **Start at login:** on or off. **Turn On** turns it on, or **Open Login Items Settings** opens System Settings > General > Login Items & Extensions when macOS needs you to approve it.
- **Watchdog (crash protection):** whether it's on and answering. The button is the menu's own fix: **Turn On Watchdog**, **Turn On Watchdog Again** or **Open Login Items Settings**. There's no button for "Can't read the watchdog's registration", which clears when macOS answers again. If it doesn't clear, quit and reopen the app: see [Safety](safety.md). **Turn Off Watchdog** is here too, as in the menu, and greyed out in the same cases: see [Uninstall](uninstall.md).
- **Notifications:** on, off or not asked yet. The app asks for permission the first time it has a lid-open summary or a warning to post, never before. If it's off, **Open Notification Settings** opens the app's page in System Settings > Notifications. Without it, summaries and warnings still show in the menu.

## A setting that can't be read

If a stored setting can't be read, because it was edited by hand into something the app doesn't understand or that's outside its range, the app fails closed:

- **Safety settings:** the app won't arm, and the menu says it can't read the safety settings.
- **Watched agents:** no agent is watched, and the menu says so. Unless a manual override is on, the app disarms as it does when no agent is busy, which ends the lid-closed session.
- **Override durations:** **Keep Awake Manually** offers only **Until I Turn It Off**, and says it can't read the durations. An override already running keeps its end.

The app never quietly replaces such a value with the defaults. Its section in Settings says it can't be read and shows no values. **Reset to Defaults…** replaces it, after you confirm.
