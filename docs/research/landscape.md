# Keep-awake / lid-closed app landscape (macOS + cross-platform analogs)

Last researched: 2026-11-06

**Scope.** This file covers the market *other than* Clamshell (clamshell.dev), Lidrun, Amphetamine (+ Enhancer), krishhgg/Insomnia and Aboudjem/Sleepless, which have their own files in this folder. For how the mechanisms work, see [mechanisms.md](./mechanisms.md).

**Method.** I read the source code of the open-source apps with `gh api` (read-only). Closed-source apps come from their App Store listings, vendor pages and press coverage. GitHub star counts and "last push" dates are from the GitHub API on 2026-11-06. Homebrew cask data is from `formulae.brew.sh/api/cask.json`. When a mechanism is **inferred** rather than read from code, the table says so.

Legend for the **Lid-closed?** column:
- **Yes (root)**: keeps the Mac awake with the lid shut and no external display, via `SleepDisabled` / `pmset disablesleep`. That always needs a privileged step.
- **Clamshell only**: works with the lid shut only when Apple's own clamshell conditions hold (AC power plus an external display).
- **No**: lid-close sleep is not prevented.

---

## 1. Comparison table

### 1a. General-purpose keep-awake apps (macOS)

| App | Price | Distribution | Status | Lid-closed? | Triggers? | Standout features | Mechanism |
|---|---|---|---|---|---|---|---|
| **KeepingYouAwake** (newmarcel) | Free, MIT | GitHub (Developer ID, Sparkle) + `brew install --cask keepingyouawake` | Maintained. v1.6.8 (Sep 2025), repo pushed Aug 2026, ~7k★ | No (README: "will only prevent sleep on desktop Macs and portable Macs with an open lid") | Battery: deactivate below a capacity threshold, deactivate in Low Power Mode | Durations menu, `keepingyouawake://` URL scheme, launch at login, notifications | Spawns `/usr/bin/caffeinate -di` (or `-i`) `-t <secs> -w <own pid>` via `NSTask`, so the assertion dies with the app (read in `KYASleepWakeTimer.m`). Battery via `IOPSCopyPowerSourcesInfo` |
| **Caffeine** (Lighthead Software, original 2006) | Free | Direct download | Abandoned. Source handed to IntelliScape in 2018; original site only on archive.org | No | None | The original coffee-cup toggle; defined the genre | Closed source (not inspected) |
| **Caffeine** (IntelliScape revival, caffeine-app.net; repos `IntelliScape/caffeine` and `domzilla/Caffeine`) | Free, MIT | Direct DMG + casks `caffeine` (1.1.4) and `domzilla-caffeine` (1.6.4) | Maintained. domzilla repo pushed Oct 2026 | No | None (timeouts only) | **Activity simulator**: after 90 s idle it posts a synthetic mouse-move `CGEvent` so Teams/Slack stay "Available" (needs Accessibility). Pauses when the user session goes inactive | `IOPMAssertionCreateWithDescription(kIOPMAssertPreventUserIdleDisplaySleep, …, timeout 8 s)` re-created every 10 s (read in `SleepPreventionManager.swift`). Note: this leaves ~2 s gaps between assertions |
| **Theine** (App ahead GmbH) | $8.99 (v3→v4 upgrade IAP $4.99) | Mac App Store | Maintained. v4.3 (2026), v4.0 was a full rewrite; macOS 15.6+ | Clamshell only (listing: can't keep a closed MacBook awake without an extra display) | Shortcuts (since 3.4.1), keyboard shortcut | Bundles **Hide Desktop** (icons/widgets cover) and **Focus Dim** (dims everything behind the active window) | Sandboxed App Store app, so IOPM assertions (inferred) |
| **Lungo** (Sindre Sorhus) | $4 one-time | Mac App Store + Setapp | Maintained. macOS 26+ (older builds kept as separate downloads) | Clamshell only. FAQ: not allowed under App Store rules, citing overheating | No built-in triggers; points users to Shortcuts automations instead | Shortcuts "Set Enabled State" action, URL scheme (`activate/deactivate/toggle?hours=&minutes=`), `lungo-cli`, Raycast commands, "Deactivate when switching to battery", "Allow display to sleep" | FAQ equates it with `caffeinate -di` plus UI, so assertions (inferred) |
| **Owly** (FIPLAB) | Free | Mac App Store | Semi-maintained. v2.5 ("Feb 25"), macOS 11.5+ | No | **Yes**: daily schedule (incl. overnight), power connect/disconnect, app running, battery floor | "Display Only" mode vs "Display + System", menu-bar countdown, 10 icon colours, global hotkey | Sandboxed, so assertions (inferred) |
| **Jolt of Caffeine** (Pocket Bits LLC) | Free | Mac App Store | Stale (v1.1; third-party checker says Intel-only) | No | None | Presets and custom duration. Pitched as a GUI for `caffeinate -t` | Assertions (inferred) |
| **Coca** | Free + IAP ("Coca Extras" / subscription) | Mac App Store | Relaunched as Coca 2.0 (May 2026); first released about 10 years ago | No | Shortcuts and Focus integration (2.0) | **"Deep Control"** keeps Teams/Slack presence green; suggested session durations | Assertions plus (likely) synthetic input (inferred) |
| **Caffeinated** (Yugen UG) | $3.99 | Mac App Store | Maintained. v3.3.0, macOS 15+ | No | None noted | Durations, "allow display to sleep while keeping Mac awake", icon colours | Assertions (inferred) |
| **Caffeine** (App Store id6504912858, dev 泳诗 陈) | $1.99 | Mac App Store | 2024 copycat (v3.0, Aug 2024) | No | None | None of note. A reviewer says it gates features behind a 5-star rating | Unknown. Cautionary example of name-squatting |
| **Chai** (lvillani) | Free, GPL-3.0 | GitHub tap only. Dropped from official Homebrew casks (fails Gatekeeper) | Lightly maintained (pushed Oct 2026) | No | None | Runs **sandboxed** by choice, as a security selling point | IOPM assertions (README) |
| **Caffeinate** (LennardKittner) | Free, MIT | GitHub release | Maintained (Aug 2026), 63★ | Only `-s` (AC-only system sleep) | None | Independent menu toggles for each `caffeinate` flag (`-d -i -m -s`, default `-dims`); auto-off timer shown in the menu bar | Mirrors `caffeinate` flags |
| **Jiggler** (Stick Software, `bhaller/Jiggler`) | Free, GPL-3.0 | Direct + cask `jiggler` | Maintained (Dec 2025), 333★ | No | Jiggle only when idle (per app description) | "Mouse jiggler": defeats idle detection in other apps, not only system sleep | Synthetic mouse events |
| **One Switch** (Fireball Studio) | $4.99 lifetime, or in Setapp | Direct (7-day trial) + Setapp | Maintained | Reviewer reports a lid-closed option (mechanism not verified) | Durations 5 min–5 h | Keep Awake is one toggle among many (Dark Mode, hide icons, Night Shift, mic mute, AirPods connect…) | Not disclosed |
| **Vorssaint** (`vorssaint/vorssaint-utils`) | Free, GPL-3.0 | GitHub + cask `vorssaint` | Very active (Nov 2026), **~33k★** | **Yes** (README: "with the lid closed") | **Yes**: timer, selected apps running, power source, external displays present | Menu-bar *toolkit*: clipboard history, display brightness/DDC, XDR extra brightness, **Bluetooth off during sleep** | Not inspected in detail. Lid-closed implies a privileged path |
| **Sleep Aid** (Ohanaware) | $25, 14-day trial | Direct + cask `sleep-aid` | Maintained (v1.5) | n/a (diagnostic) | n/a | The inverse product: shows *what kept the Mac awake*, with a timeline of sleep/wake events and assertion owners; Bluetooth control around sleep | Reads `pmset` logs and assertion history |

### 1b. Historical lid-closed tools

| App | Price | Distribution | Status | Lid-closed? | Triggers? | Standout features | Mechanism |
|---|---|---|---|---|---|---|---|
| **InsomniaX** (semaja2) | Free | GitHub / direct | **Archived 2019** | Yes (historically) | Hotkeys | Separate toggles for lid sleep and idle sleep | Loaded an "Insomnia" **kext** through a setuid/authorized helper (`authtool.c`, `AuthorizedTaskManager.m`) |
| **NoSleep** (integralpro) | Free, GPL-2.0 | GitHub pkg | **Deprecated**. README says it is no longer maintained and to use `pmset`/`caffeinate` instead | Yes (historically) | Battery-check script in installer | Ctrl CLI + menu bar | **Kext** (`NoSleepKext`) + launchd helper. Kexts are now effectively dead on Apple Silicon/SIP |
| **Fermata** (iccir) | Free, MIT or BSD-1 | GitHub | Dormant (2024), 197★ | **Yes (root)** | **Yes**: manual; app *is running*; app *is preventing idle sleep* (it "upgrades" another app's idle-sleep assertion to a lid-close block) | Built for DJs: magnetic headphones near the palm rest falsely trip the lid sensor | v1.0 used private `kIOPMAssertionAppliesOnLidClose`, which Apple locked behind the `com.apple.private.iokit.assertonlidclose` entitlement in 10.13. v1.1+ uses a privileged helper (SMJobBless-style launchd plist) calling private `IOPMSetSystemPowerSetting(kIOPMSleepDisabledKey, true)` |
| "Wimoweh" | — | — | No trace found in 2026 searches | — | — | — | Probably one of the 2010-era kext tools. Not verifiable |

### 1c. The 2025–2026 "AI-agent" wave (lid-closed focused)

The biggest market shift since 2024: a run of apps built so that **Claude Code / Codex / Cursor runs survive a closed lid**. The cause is coding agents running for hours. Claude Code itself spawns `caffeinate -i -t 300` in a loop, and that has drawn battery-drain complaints ([anthropics/claude-code#21432](https://github.com/anthropics/claude-code/issues/21432)). Codex's in-app "Keep this Mac awake" doesn't stop lid sleep ([openai/codex#23294](https://github.com/openai/codex/issues/23294), as cited by StayAwake).

| App | Price | Distribution | Status | Lid-closed? | Triggers? | Standout features | Mechanism |
|---|---|---|---|---|---|---|---|
| **Adrafinil** (kageroumado) | Free, MIT | GitHub + cask `adrafinil` | Very active (Nov 2026), 525★. macOS 26.4+ (15.x backport fork) | Yes (root) | **Agent hooks**: Claude Code, Codex, Cursor, Gemini CLI, Devin, Aider, Hermes, OpenCode, Cline, Pi. Optional process detection | Per-session acquire/release that tracks overlapping agents; **thermal cutout**; **auto-release of abandoned holds**; lid-close audio confirmation; lid-open summary of activity and temperature; CLI **and MCP server**; opt-in anonymous telemetry | Privileged helper (admin approval) |
| **Hold My Lid** (holdmylid.app) | $9.99 early-bird ($14.99), 3 Macs, trial | GitHub DMG + `shobhit99/tap` | New (2026). macOS 14+ | Yes (claimed, no external display) | Lifecycle hooks (Claude Code/Codex/OpenCode; others hook- or process-based) | Battery floor (default 15%), "only when plugged in", **respects Low Power Mode**, display-off on lid close / N s after agents finish, chimes + notifications, ⌥⌘L, 30 min / 1 h pause | Says it holds `PreventUserIdleSystemSleep`. **That alone cannot beat lid-close sleep** (see mechanisms.md §3), so there is likely an undisclosed privileged component |
| **Capsomnia** (fuji-mak) | Free, MIT | **Developer ID-signed and notarized pkg** + cask | Very active (Nov 2026), 444★ | Yes (root) | **Caps Lock key/LED is the physical switch** | `cpsm` CLI + agent "skill"; "keep hotspot connected" (probes the gateway); optional **lock-on-lid-open** for Computer-Use setups; no telemetry | Signed privileged helper + **narrow sudoers rule** + LaunchAgent |
| **StayAwake** (TY-teo) | Free, MIT | GitHub, ad-hoc signed (not notarized) | v1.0 May 2026, 72★. macOS 26+ | Yes (root) | Timer (30/60/120/300 min / ∞) | Separate "screen always on" vs "allow screen off" policies; **crash self-heal**: on launch, resets `disablesleep` if the last session left it on | `PreventUserIdleSystemSleep` (+ optional display assertion) + `pmset -a disablesleep 1` via an admin prompt *or* a scoped sudoers rule for exactly two commands |
| **LidAwake** (TurboKach) | Free (no license file) | GitHub, unsigned | Active (Oct 2026) | Yes (root) | **Separate policies for AC and battery**, re-applied on plug/unplug | `pmset displaysleepnow` on lid close to blank the panel; a **background worker restores sleep if the UI crashes**; a recovery marker retries on next launch; "Repair Sleep Setup"; uninstaller removes the sudoers file | `/etc/sudoers.d/lidawake-<uid>` allowing exactly `pmset -a disablesleep 0/1`, checked with `visudo` |
| **Macchiato** (ObservedObserver) | Free, Apache-2.0 | GitHub DMG (internal signing) | Apr 2026, 80★ | Yes (root) | None (single switch) | One-button UX. README documents verification with `pmset -g assertions` and `pmset -g live \| grep SleepDisabled` | `PreventUserIdleSystemSleep` + **`SMAppService` LaunchDaemon helper** running `pmset disablesleep` (user approves once in Login Items) |
| **Lidless** (nghialuong) | Free, MIT | GitHub, Sparkle | New (listed Jun 2026) | Yes (root) | Charging-only mode | **Heartbeat watchdog**: the root helper restores sleep if the app stops checking in for 90 s; pauses when hot; low-battery cutoff; 15 min–4 h timer | Root helper over XPC sets `SleepDisabled` directly |
| **Clolid** (pixexid) | Free, MIT | GitHub | Jul 2026 | Yes (root) | Login start | `disablesleep` scoped to the active session only, `caffeinate` for the rest | `pmset` + `caffeinate` |
| **Vigil** (vasylenko) | Free, MIT | GitHub | 2026, macOS 15.6+ | No (by design) | — | Deliberately idle-only and honest about it | IOPM assertions |
| Long tail (seen, not profiled) | mostly free/OSS | GitHub / Product Hunt | 2026 | mostly Yes (root) | various | `3289david/nonsleep`, `pehqge/coffee`, `stickerdaniel/sleep-preventer` (fixed time, then normal sleep), `botus-ai/vigil` (agent-aware), Belay, Agent Awake, Vibe Awake, Ajar, `claude-keep-awake` (Claude Code plugin), `CharlonTank/agents-sleep-preventer`, `phin/insomnia` (reads Claude Code hook state), KeepAwake (keepawake-839.pages.dev), crafter.run `awake` (sudoers for two commands) | Nearly all are `pmset disablesleep` + assertion |

### 1d. Launcher/scripting integrations (macOS)

| Integration | Price | Distribution | Status | Lid-closed? | Triggers? | Standout features | Mechanism |
|---|---|---|---|---|---|---|---|
| **Raycast "Coffee"** (mooxl) | Free | Raycast Store, ~160k installs, macOS + Windows | Maintained | No (`-s` option on AC only) | **Caffeinate While <app>**, Caffeinate Until <time>, **natural-language recurring schedules** | 9 commands incl. a status menu-bar command | Spawns `caffeinate` |
| **Alfred "Caffeine Dose"** (vanstrouble) | Free | alfred.app gallery | Maintained (v3.1.0) | No | Timed / indefinite | `caff` toggle, `cfs` timed sessions; sibling "Amphetamine Dose" drives Amphetamine | `caffeinate` |
| **Alfred "Caffeinate Control"** (shawnrice) | Free | Packal | Abandoned (2016) | No | Timed | `caff 2h`, `caff e` | `caffeinate` |

### 1e. Cross-platform analogs (for feature ideas)

| App | Price | Distribution | Status | Lid-closed? | Triggers? | Standout features | Mechanism |
|---|---|---|---|---|---|---|---|
| **PowerToys Awake** (Microsoft) | Free, MIT | PowerToys | Very active (docs updated Oct 2026) | n/a (Windows lid action is a power-plan setting) | Modes: passive / indefinite / **interval** / **until date-time** | **Keep screen on** toggle; display released while locked; CLI `--time-limit`, `--expire-at`, `--display-on`, **`--pid` / `--use-parent-pid`** (tie lifetime to a process); custom tray durations in `settings.json` | Background threads holding execution-state requests (`SetThreadExecutionState`-style); never edits the power plan |
| **GNOME Caffeine** extension (eonpatapon) | Free, GPL-2.0 | extensions.gnome.org | Active (GNOME 45–51) | n/a | **Auto-enable when a fullscreen app runs**, **when media is playing (MPRIS)**, **trigger apps** (running/focused modes) | Timer, restore state after restart, Night Light control, "allow screen blank", scroll-on-icon toggle, gsettings CLI toggle, shortcut | GNOME session inhibitor |
| **systemd-inhibit** (Linux) | Free | systemd | Core OS | **Yes**: `--what=handle-lid-switch` | Wraps a command | Lock types `sleep`, `idle`, `shutdown`, `handle-lid-switch`, key handlers; modes `block` / `block-weak` / `delay`; `--who` / `--why` labels; `--list` shows holders | logind inhibitor locks, released when the wrapped command exits |
| **caffeine-ng** (Linux) | Free, GPL-3.0 | Moved from GitHub to Codeberg | Maintained elsewhere | n/a | Auto-inhibit for fullscreen / specific processes (historical) | Tray app | Session inhibitors |

---

## 2. Short profiles

### KeepingYouAwake
The reference open-source "simple toggle". It wraps Apple's `caffeinate` binary instead of calling IOKit directly: `KYASleepWakeTimer.m` builds `-di` or `-i`, `-t <seconds>` and **`-w <own pid>`**, so even if KYA crashes, `caffeinate` sees the PID exit and drops the assertion. Battery threshold and Low Power Mode monitors live in a small Swift package (`KYADeviceInfo`). The author refuses lid-closed support on purpose ("sensible macOS limitations … thermal considerations"). Recent releases target macOS 12+; 1.6.8 is the last build for 10.13–11. **Common complaints:** it does no lid-closed work, and other apps' comparison tables hold that against it.

### Caffeine (Lighthead → IntelliScape)
The genre's namesake. Tomas Franzén's Lighthead Caffeine (2006) stalled. In 2018 the source went to IntelliScape, which modernized it for macOS 11+ in 2022. The current Swift rewrite (`domzilla/Caffeine`) holds a **display**-idle assertion with an 8 s timeout and re-creates it every 10 s. It adds an **ActivitySimulator** that posts a synthetic mouse-move `CGEvent` when HID idle time reaches 90 s, so collaboration apps don't flip to "Away". That needs Accessibility permission. **Takeaway:** "keep my status green" is a real, separate user need from "keep the system awake".

### Theine
A long-running paid App Store app that turned into a bundle: Keep Awake + Hide Desktop + Focus Dim. **Complaints after the 4.0 rewrite:** presets moved behind extra clicks, the shortcut couldn't be removed, about 300 MB of memory after 30 min, the menu-bar icon disappearing, rating nags. Shows how a rewrite can alienate a loyal base.

### Lungo
The most polished "plain" App Store keep-awake app, with a strong automation surface: Shortcuts action, URL scheme, CLI and Raycast. It deliberately has **no triggers** and sends users to Shortcuts automations instead. The FAQ says plainly that lid-closed use is off-limits under App Store rules because of overheating. This is the clearest public statement of the App Store ceiling.

### Owly
Free App Store app with the richest **trigger set** among sandboxed apps: daily schedule (including overnight), power connect/disconnect, running apps, battery floor. It also has a **Display-Only** mode, which keeps the screen lit while letting the system sleep. An anecdotal review reports it sticking in "always on".

### Jolt of Caffeine, Caffeinated, Coca, App Store "Caffeine" clone
Interchangeable sandboxed timers. Coca 2.0 (2026) is notable for **"Deep Control"** (keeping messaging presence green) and Shortcuts/Focus integration. The clone is a reminder that names like "Caffeine" are crowded and abused.

### Chai, LennardKittner/Caffeinate, Jiggler
- Chai sells *being sandboxed* as a trust signal, but lost its official Homebrew cask for failing Gatekeeper. Notarization matters for distribution.
- LennardKittner/Caffeinate exposes each `caffeinate` flag as its own toggle, a useful "expert mode" model.
- Jiggler moves the mouse, which defeats idle detection in apps that ignore assertions (screen savers in VMs, presence indicators).

### One Switch / Vorssaint (bundles)
In these, keep-awake is one tile in a utility bundle. Vorssaint (~33k★, GPL) shows that lid-closed keep-awake with **app / power / external-display triggers** is now expected even in free toolkits. Its "Bluetooth off during sleep" overlaps with the single-purpose **Bluesnooze** cask.

### Sleep Aid
A diagnostic product ($25) that answers "what kept my Mac awake / why did it sleep?" with a timeline. A verification panel built from `pmset -g assertions` and `pmset -g log` data could be a cheap differentiator for us.

### Historical: InsomniaX, NoSleep, Fermata
- **InsomniaX** and **NoSleep** used **kernel extensions** to hijack lid-close handling. Both are dead (archived or deprecated) because SIP and user-approved kext loading, and then Apple Silicon, made kexts impractical. NoSleep's README now tells users to use `pmset`.
- **Fermata** documents the history of the private API. `kIOPMAssertionAppliesOnLidClose` + `IOPMAssertionDeclareUserActivity` worked until Apple restricted it with the private `com.apple.private.iokit.assertonlidclose` entitlement in 10.13. Fermata then moved to a root helper setting `SleepDisabled`. Its trigger, "**when app X is preventing idle sleep, also block lid sleep**", is unique and clever (it reads other processes' assertions).

### AI-agent wave: Adrafinil, Hold My Lid, Capsomnia, StayAwake, LidAwake, Macchiato, Lidless
All of them converge on the same core: an idle assertion plus `SleepDisabled` through a privileged path. They compete on:
- **Activation signal.** Agent lifecycle hooks (Adrafinil, Hold My Lid) beat timers. Holds track each session and release automatically when the agent turn ends.
- **Safety.** Thermal cutout (Adrafinil, Lidless), battery floor and AC-only modes (Hold My Lid, Lidless, LidAwake), heartbeat watchdog (Lidless), crash self-heal / recovery marker (StayAwake, LidAwake), abandoned-hold cleanup (Adrafinil).
- **Privilege model.**
  - Scoped sudoers: StayAwake, LidAwake, Capsomnia.
  - `SMAppService` daemon: Macchiato.
  - XPC root helper: Lidless.
  - Signed helper: Adrafinil, Capsomnia.
- **Physical / ambient UX.** Caps Lock LED as the switch (Capsomnia), chimes on lock engage/release (Hold My Lid, Adrafinil), lock-on-lid-open (Capsomnia).
- **Distribution trust.** Only Capsomnia ships a notarized, Developer ID-signed pkg. Several are unsigned or ad-hoc signed and need Gatekeeper workarounds (`xattr -dr com.apple.quarantine`), a common friction point.

---

## 3. Feature ideas seen across the market

Tags name the apps that have the feature. "(ours?)" marks something nobody in this survey does well.

**Activation and duration**
- One-click toggle; left-click toggle vs right-click menu: *Caffeine, KYA, Lungo, Owly, Coca, Chai*
- Preset durations and custom duration: *KYA, Lungo, Owly, Theine, Caffeinated, Jolt, One Switch, StayAwake, Lidless*
- "Until <time/date>" expiry: *PowerToys Awake, Raycast Coffee*
- Countdown in the menu bar: *Owly, LennardKittner/Caffeinate*
- Timer starts from the *last user input* instead of activation: *PowerToys Awake*; requested for *Owly*
- Pause for 30 min / 1 h: *Hold My Lid*

**Triggers (automatic activation)**
- App running: *Owly, Raycast Coffee ("While"), Fermata, Vorssaint, GNOME Caffeine, Hold My Lid/Adrafinil (process detection)*
- App focused / frontmost: *GNOME Caffeine (trigger-app mode)*
- Fullscreen app: *GNOME Caffeine*
- Media playing: *GNOME Caffeine (MPRIS)*
- **Another app is holding an idle-sleep assertion**: *Fermata*
- Tie lifetime to a PID / parent process / wrapped command: *PowerToys (`--pid`), systemd-inhibit, `caffeinate -w` / `caffeinate <cmd>`, KYA (internally)*
- **AI-agent lifecycle hooks** (Claude Code, Codex, Cursor, Gemini…) with per-session holds: *Adrafinil, Hold My Lid, phin/insomnia, botus-ai/vigil*
- Power source connect/disconnect; separate AC vs battery policy: *Owly, LidAwake, Vorssaint, Lungo ("deactivate on battery")*
- External display connected: *Vorssaint*
- Schedules (daily windows, overnight, natural-language): *Owly, Raycast Coffee*
- Focus mode: *Coca 2.0*
- Shortcuts actions / App Intents: *Lungo, Theine, Coca*
- URL scheme: *Lungo, KYA*
- CLI: *Lungo (`lungo-cli`), Capsomnia (`cpsm`), Adrafinil, PowerToys Awake*
- MCP server for agents: *Adrafinil*
- Physical switch (Caps Lock): *Capsomnia*
- Wi‑Fi SSID / location: none found (ours?)
- CPU / network / download activity: none found in this set (ours?). Amphetamine has some (see amphetamine.md)

**Safety guardrails**
- Battery floor cutoff: *KYA, Owly, Hold My Lid, Lidless*
- Respect / deactivate in Low Power Mode: *KYA, Hold My Lid*
- AC-only mode: *Hold My Lid, Lidless, LidAwake, Lungo*
- Thermal cutout: *Adrafinil, Lidless*
- Watchdog / heartbeat that restores sleep if the UI dies: *Lidless (90 s), LidAwake (background worker)*
- Crash self-heal on next launch: *StayAwake, LidAwake (recovery marker)*
- Abandoned-hold cleanup: *Adrafinil*
- Assertion auto-release on crash (built in when using `caffeinate -w` or assertion timeouts): *KYA, Caffeine*
- Lock the screen when the lid opens: *Capsomnia*

**Display behavior**
- Keep display on vs allow display off while the system stays awake: *Lungo, Caffeinated, Owly (Display-Only inverse), StayAwake, PowerToys ("Keep screen on")*
- Blank the internal / external screen on lid close (`pmset displaysleepnow`): *LidAwake, Hold My Lid*
- Release display hold while locked: *PowerToys Awake*

**Presence / anti-idle**
- Synthetic input to keep Teams/Slack "Available": *Caffeine (ActivitySimulator), Coca 2.0 (Deep Control), Jiggler*

**Feedback and transparency**
- Notifications on start/stop/battery limit: *KYA, Hold My Lid, GNOME Caffeine*
- Audio chime / lid-close confirmation: *Hold My Lid, Adrafinil*
- Lid-open summary (what ran, temperatures): *Adrafinil*
- "Why is my Mac awake / why did it sleep" diagnostics: *Sleep Aid*
- Documented verification commands: *Macchiato*

**Distribution and trust**
- Mac App Store (sandboxed, no lid-closed): *Theine, Lungo, Owly, Jolt, Coca, Caffeinated*
- Notarized Developer ID + Homebrew cask: *KYA, Capsomnia, Adrafinil, Caffeine*
- Unsigned / ad-hoc (Gatekeeper friction): *LidAwake, StayAwake, Chai*
- Clean uninstaller that removes sudoers / helpers: *LidAwake*
- No telemetry / opt-in telemetry statements: *Capsomnia, Adrafinil*

**Common complaints across the market**
- "It doesn't work with the lid closed": every App Store / assertion-only app (*KYA, Lungo, Theine, Owly…*).
- Battery drained to 0% / hot bag after forgetting it was on: *Claude Code's own `caffeinate` loop (#21432)*, plus generic MacRumors and Apple Community threads.
- `disablesleep` left on after a crash, so the Mac never sleeps: *Macchiato README tells users to run `sudo pmset -a disablesleep 0`*. *StayAwake* and *LidAwake* added recovery for this reason.
- Gatekeeper / unsigned install friction: *LidAwake, StayAwake, Chai*.
- Rewrites that regress UX or memory: *Theine 4.0*.
- Rating nags / feature-gating behind ratings: *Theine, App Store "Caffeine" clone*.
- Menu-bar icon disappearing (crowded menu bar / notch): *Theine*.

---

## Sources

- KeepingYouAwake: https://github.com/newmarcel/KeepingYouAwake (`Packages/KYASleepWakeTimer/.../KYASleepWakeTimer.m`, `KYADeviceInfo`)
- Caffeine revival: https://www.caffeine-app.net/ , https://github.com/domzilla/Caffeine (`SleepPreventionManager.swift`, `ActivitySimulator.swift`), https://github.com/IntelliScape/caffeine
- Theine: https://apps.apple.com/us/app/theine/id955848755
- Lungo: https://sindresorhus.com/lungo
- Owly: https://apps.apple.com/us/app/owly-prevent-display-sleep/id882812218
- Jolt of Caffeine: https://apps.apple.com/us/app/id1437130425
- Coca: https://apps.apple.com/us/app/coca/id1000808993 , https://feedbagel.com/post/coca-20
- Caffeinated: https://eshop.macsales.com/blog/85433-app-star-of-the-week-give-your-mac-insomnia-with-caffeinated-for-mac/
- App Store "Caffeine" clone: https://apps.apple.com/us/app/caffeine/id6504912858
- Chai: https://github.com/lvillani/chai ; LennardKittner/Caffeinate: https://github.com/LennardKittner/Caffeinate ; Jiggler: https://github.com/bhaller/Jiggler
- One Switch: https://www.cultofmac.com/682923/oneswitch-gives-you-one-single-toggle-to-control-everything-useful-on-your-mac , https://setapp.com/apps/one-switch
- Vorssaint: https://github.com/vorssaint/vorssaint-utils
- Sleep Aid: https://ohanaware.com/sleepaid/ , https://www.ifun.de/sleep-aid-will-probleme-mit-dem-mac-ruhezustand-aufdecken-190183/
- InsomniaX: https://github.com/semaja2/InsomniaX ; NoSleep: https://github.com/integralpro/nosleep ; Fermata: https://github.com/iccir/Fermata (`Source/AppleSPI.h`, `Source/Helper_main.m`, README)
- Adrafinil: https://github.com/kageroumado/adrafinil ; Hold My Lid: https://holdmylid.app/ ; Capsomnia: https://github.com/fuji-mak/Capsomnia ; StayAwake: https://github.com/TY-teo/StayAwake ; LidAwake: https://github.com/TurboKach/LidAwake ; Macchiato: https://github.com/ObservedObserver/Macchiato ; Lidless: https://alternativeto.net/software/lidless/about/ ; Clolid: https://github.com/pixexid/Clolid ; Vigil: https://github.com/vasylenko/vigil
- Claude Code caffeinate issue: https://github.com/anthropics/claude-code/issues/21432
- Raycast Coffee: https://www.raycast.com/mooxl/coffee ; Alfred Caffeine Dose: https://alfred.app/workflows/vanstrouble/caffeine-dose/ ; Caffeinate Control: https://github.com/shawnrice/alfred-2-caffeinate-workflow
- PowerToys Awake: https://learn.microsoft.com/en-us/windows/powertoys/awake
- GNOME Caffeine: https://github.com/eonpatapon/gnome-shell-extension-caffeine (gschema keys `enable-fullscreen`, `enable-mpris`, `inhibit-apps`, `trigger-apps-mode`)
- systemd-inhibit: https://www.freedesktop.org/software/systemd/man/latest/systemd-inhibit.html
- Homebrew cask index: https://formulae.brew.sh/api/cask.json
- Market round-ups (vendor-biased, used only for discovery): https://blog.apps.deals/amphetamine-alternatives-mac , https://idlepilot.com/best-keep-awake-apps/ , https://holdmylid.app/blog/caffeine-vs-amphetamine-vs-hold-my-lid
