# Competitive research: Insomnia (krishhgg/Insomnia)

Researched 2026-11-06 from a local checkout of `krishhgg/Insomnia`
(HEAD `b8e7e20`, 2026-10-27; `origin` is the fork `philltran/krishhgg-Insomnia`, upstream is
`github.com/krishhgg/Insomnia`). Read-only: nothing was built, run or installed. All `file:line`
references are relative to that checkout and were taken from HEAD `b8e7e20`.

---

## 1. Identity

| Item | Value |
|---|---|
| Author | Krish Garg (`krishhgg`). 521 of ~548 commits; 12 other contributors with 1–5 commits each (`git shortlog -sn HEAD`) |
| License | MIT, © 2026 Krish Garg (`LICENSE`, `Resources/Info.plist`) |
| Bundle ID | `com.kgarg.insomnia`, `LSUIElement = true` (no Dock icon), version 0.1.0 build 1 (`Resources/Info.plist`) |
| Min macOS | **macOS 26** (`Package.swift` `.macOS(.v26)`, `LSMinimumSystemVersion 26.0`). Release zips are **arm64 only**. Intel works only from source and is untested (issue #62) |
| Toolchain | Swift 6.2+, Swift 6 language mode, SwiftPM only, no Xcode project |
| Distribution | (a) Build from source plus `scripts/install.sh`; (b) a GitHub release zip, **ad-hoc signed and not notarized** (`scripts/build-app.sh:10,134` `codesign --force --sign -`), with a SHA-256 and a GitHub build-provenance attestation (`.github/workflows/release.yml:210-292`). Gatekeeper blocks the first launch until the user allows it. No Homebrew (issue #67). Website: getinsomnia.app |
| Channels | Stable `v0.1.0` (2026-10-10, the only stable release) plus daily `nightly-<date>-<sha>` prereleases built from `main` |
| Maturity | Self-labelled **"experimental"** (README badge and warnings). Repo created 2026-09-14, first commit 2026-09-02, last push 2026-10-27. About 8 weeks old |
| Popularity | **1,971 stars, 143 forks**, 22 issues, 53 PRs (`gh repo view`, 2026-11-06). Topics: `amphetamine-alternative`, `caffeinate`, `clamshell-mode`, `claude-code`, `codex`, `ai-agents` |
| Size | About 56.6k lines across Sources, Tests and scripts. `SessionManager.swift` alone is 3,209 lines. About 1,284 test functions in ~50 test files. Shell scripts: `install.sh` 1,191 lines, `uninstall.sh` 1,106, `backstop.sh` 1,489 |
| Positioning | "Keep your Mac awake **with the lid closed**, for timed **AI-agent** sessions." Design goal #1 is "Prevent lid-close sleep for a fixed, user-chosen duration. **Never a toggle.**" (`docs/spec.md:17`) |

The maintainer has a large backlog of community PRs and lands them himself as batch PRs (#145–#156: "land #93, #74…"). Many of those batches are still open, so stable v0.1.0 lacks fixes that `main` or the nightlies have.

---

## 2. Feature inventory

| Feature | What it does | Why (user problem) | How (mechanism and `file:line`) |
|---|---|---|---|
| **Timed session (the only mode)** | Enter days, hours and minutes inline in the menu bar. Enter with empty fields starts the default preset (4 h). Maximum 30 days | The user wants the Mac to stay awake only for a bounded time, so it can't be left awake by accident | `SessionManager.start` `Sources/Insomnia/Core/SessionManager.swift:1169-1269`. Clamp: `Core/SessionMath.swift:8-16`. Defaults: `Model/Config.swift:9-15,99-108` (presets 30m to 3d, default 4 h, max 30 d) |
| **Lid-closed awake (clamshell without a display)** | System sleep is disabled, including lid-close sleep | Coding agents (Claude Code, Codex) keep running with the lid shut | `sudo -n pmset -a disablesleep 1` `Core/SleepGuard.swift:92-104`, with a read-back 5 s later `SleepGuard.swift:52-56,94-103` |
| **Extend** | Click the eye or the countdown to add time | Long jobs overrun | `SessionManager.extend` `SessionManager.swift:1271-1311`. Re-arms the backstop and rewrites `session.json` |
| **Hold-to-end** | Press and hold (0.6 s) the × beside the countdown to end | Prevents ending by accident | `UI/HoldToEndButton.swift:67-91`, `UI/Motion.swift:32`. **Broken on macOS 27** in v0.1.0 (issues #60, #112) |
| **Live countdown** | Second-resolution countdown in the menu bar, 1 Hz, aligned to wall-clock seconds, paused while the lid is closed | At-a-glance status | `SessionManager.swift:2919-2975`. One-shot deadline `Timer` with an early-fire guard `:2928-2954` |
| **5-minute reminder** | Notification 5 min before the end | Gives the user a chance to extend | `UI/ReminderScheduler.swift:9,22-70` |
| **Quit always ends the session** | No "stay awake after quit". Quit is deferred until the restore succeeds | Insomnia's changes must not outlive the app | `InsomniaApp.swift:103-117` (`applicationShouldTerminate` returns `.terminateLater` and calls `manager.end(.quit)`) |
| **Display and keyboard backlight off on lid close** | Saves brightness, sets it to 0, asks the display to sleep. Restores on open, writes again 2 s later | With `disablesleep 1`, macOS **no longer turns the panel or keyboard light off** on lid close, so they stay lit under the closed lid | Private `DisplayServices.framework` via `dlopen`/`dlsym` (`System/DisplayPower.swift:181,259-270`), gated to measured macOS majors 26 and 27 (`:89-95`). Private CoreBrightness `KeyboardBrightnessClient`, with ObjC type encodings checked at runtime (`:98-138`). `IORequestIdle` on `IODisplayWrangler` (`:212-216`). Wake: `IOPMAssertionDeclareUserActivity` (`:219-223`). Brightness sampler `System/BrightnessSampler.swift` (trusted only within 30 s of input) |
| **Freeze apps on lid close** | Sends `SIGSTOP` to the freeze-list apps' whole process trees on close and `SIGCONT` on open. Default list: Slack, WhatsApp, Discord. Optional "freeze every other Dock app" | Background chat apps drain the battery while only the agents need to run | Plan: `System/Freezer.swift:369-379`, tree via `sysctl KERN_PROC_ALL` and `e_ppid` (`:399-427`). Signal: `Core/ProcessControl.swift:98-115`. Built-in protected set (editors, terminals, browsers, AI apps, meeting apps): `Freezer.swift:95-198`. Hard denylist (`com.apple.*`, self, Docker): `:252-255`. Defaults: `Model/Config.swift:111-115` |
| **Identity-verified resume** | Journals each pid's start time to the microsecond and its boot session, and resumes only processes it can prove it stopped | Pid reuse. Avoids `SIGCONT`ing a process it didn't stop | `ProcessControl.swift:17-47`. The CLI mode `Insomnia --resume-frozen <secs>` (`main.swift:6-9`, `Core/ResumeFrozenCommand.swift`) lets the shell backstop borrow the check |
| **Docker idle rule** (off by default) | Freezes Docker Desktop on lid close only if `docker ps -q` comes back empty twice | Idle Docker VM burns battery | `System/DockerRule.swift:17-39` (5 s timeout, Desktop socket pinned), double check in `Core/LidActions.swift:102-125` |
| **Mute on lid close** (on by default) | Saves each output device's volume and mute state, mutes it, and restores it per device on open, even if the device changed meanwhile | Sound from a closed laptop | CoreAudio `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` / `kAudioDevicePropertyMute` (`System/AudioControl.swift:79-105`). Device-list listener restores a device when it reconnects (`:86-91`) |
| **Low Power Mode on lid close** (on by default) | `pmset -b lowpowermode 1` while the lid is closed, off when it opens unless another cause holds | With sleep disabled, a closed Mac runs at full speed and heats up | `Core/FloorRules.swift:64-74` (`.lid` cause), `SleepGuard.swift:106-108` |
| **Battery floors** | Below 40 %: Low Power Mode. Below 10 %: end the session. A battery that can't be read twice while on battery also ends it | Don't drain the battery to zero | `FloorRules.swift:35-58`, event source `IOPSNotificationCreateRunLoopSource` (`System/PowerMonitor.swift:70`), 30 s re-read while unreadable (`:54-56`), `AppleSmartBattery` `ExternalConnected` fallback (`:198-206`) |
| **Thermal rules** (on by default) | `serious`: Low Power Mode. `critical`: end the session | Heat with the lid closed | `ProcessInfo.thermalStateDidChangeNotification` (`PowerMonitor.swift:78`), `FloorRules.swift:48-50,71` |
| **Crash-safe journal and recovery** | Every change is written to `state.json` before it's made. Reconcile runs at launch. A launchd agent checks every 60 s and undoes changes once the deadline has passed | If the app crashes or is force-quit, sleep stays disabled forever. This is the core risk of a `disablesleep` approach | Journal model `Model/RuntimeState.swift`. Atomic writes (temp file plus `rename(2)`) `Store/Store.swift:107-122`. `flock` lock `Core/RecoveryLock.swift:86-89`. Reconcile `SessionManager.swift:2584-2740`. LaunchAgent `Core/LaunchdBackstop.swift:62,144-147` (`RunAtLoad`, `StartInterval`, codesign-pinned). `scripts/backstop.sh:1053-1058` runs `disablesleep 0` |
| **Foreign SleepDisabled detection** | At launch, if `SleepDisabled 1` is set with no session or journal entry, warns once and shows the fix command but **doesn't clear it** | Another tool or a hand-run `pmset` left sleep off | `SessionManager.swift:2717-2740,2827-2847` |
| **App Nap off for agent apps** (opt-in) | Writes `NSAppSleepDisabled = YES` into the agent apps' preferences and journals the previous value to restore | Agent hosts get napped while hidden | `System/AppNap.swift:4-40` (`defaults` domain), `SessionManager.swift:1768-1848` |
| **Browser un-throttling** | Detects Chromium-family browsers (Chrome, Chromium, Arc, Comet) running without `--disable-backgrounding-occluded-windows` / `--disable-renderer-backgrounding` and offers "Relaunch X unthrottled" | With the lid closed every window counts as occluded, so Chromium throttles timers and pauses rAF. That breaks browser-use and computer-use agents | `System/BrowserThrottle.swift:7-15,192,240,387` (`open -b <id> --args …`) |
| **iPhone hotspot failover** | Wi-Fi path down for 5 s: CoreWLAN SSID-filtered scan, then `associate` with the Keychain password. Backoff 5/10/20/30 s. Gaps logged to `handoffs.log` | Agents' API calls fail when home Wi-Fi drops | `NWPathMonitor(requiredInterfaceType: .wifi)` `System/NetworkFailover.swift:16-28,830`. Join `System/HotspotJoiner.swift:22-30`. Keychain service `insomnia-hotspot` (`NetworkFailover.swift:485`). Needs Location permission for SSIDs (`System/LocationPermission.swift`) |
| **tmux "continue" nudge** | After a network gap over 90 s, types `continue` (and Enter only if opted in) into tmux panes the user listed **and** marked with `@insomnia-nudge on` | Agents stall after a network error and wait for input | `System/TmuxNudge.swift:9-33,140,161` |
| **Status menu** (right-click) | Lid state, battery watts, Wi-Fi SSID, frozen app count, Docker paused, warnings with remediation items, Settings, Quit | Visibility into what was changed and what still needs undoing | `UI/StatusMenu.swift:49-114`, `UI/StatusSource.swift:63-85`. Watts from `AppleSmartBattery` `InstantAmperage × Voltage` (`PowerMonitor.swift:210-217`) |
| **Launch at login** | `SMAppService.mainApp`, re-registered after reinstall (ad-hoc re-signing breaks the registration) | Survives reboots | `UI/LoginItem.swift:52-56,135` |
| **Check for updates** | Manual only. Two unauthenticated GETs to `api.github.com`. Never auto-installs | Ad-hoc builds have no Sparkle | `UI/ReleaseCheck.swift:124-240` |
| **Lid simulation** (debug builds only) | A file trigger replays the lid actions without closing the lid. Compiled out of normal builds, and CI checks that | Testing | `System/LidSimulation.swift`, `scripts/simulate-lid.sh`, `scripts/check-lid-simulation-gate.sh` |
| **Agent skills** | `skills/install-insomnia`, `skills/maintain-insomnia`: SKILL.md playbooks for Claude Code or other agents to install, troubleshoot and uninstall. They never run `sudo` themselves; they hand the user the command | The README's install method is "paste this into your coding agent" | `skills/*/SKILL.md`, `README.md` (Install section) |

---

## 3. Sleep-prevention mechanism and privilege model

**Mechanism: `pmset -a disablesleep 1` only.** The app creates **no** `IOPMAssertionCreateWithName`
assertions and never runs `caffeinate`. A grep finds no `PreventUserIdleSystemSleep` or `NoIdleSleep` in `Sources/`. The only
IOPM call is `IOPMAssertionDeclareUserActivity`, which wakes the display on lid open
(`System/DisplayPower.swift:219-223`).

- `disablesleep 1` sets the kernel `SleepDisabled` flag. That blocks **all system sleep, lid close included**,
  for all power sources (`-a`, chosen deliberately: `docs/spec.md:1446`). It is the only
  way to survive a lid close **without an external display**. Ordinary assertions don't stop
  clamshell sleep.
- **Display sleep isn't prevented.** The display still sleeps after `displaysleep` minutes, and the
  screen can lock. Issue #159 and PR #160 ask for an opt-in `PreventUserIdleDisplaySleep` assertion
  to keep the screen on and unlocked for computer-use agents.
- **Side effect they had to engineer around:** with `SleepDisabled`, macOS no longer turns off the
  built-in panel or keyboard backlight on lid close, because that happens on the sleep path. Hence the
  private-framework brightness-0 approach and the 2 s re-assert, since powerd re-applies its own
  brightness after wake (`docs/spec.md:428-511`). This is the most fragile part of the codebase. It
  relies on private APIs gated by macOS version, and two open bugs (#121, keyboard restored to 0; #103,
  mute fails on devices without volume control) sit in the same area.
- **Read-back guard.** 5 s after `disablesleep 1` the app runs `pmset -g` and fails the start if
  `SleepDisabled` has gone back to 0. It found another keep-awake tool's root LaunchDaemon resetting it
  every 2 s (`Core/SleepGuard.swift:52-56,92-104`).

**Privilege model: a sudoers rule, with no privileged helper, SMJobBless or SMAppService daemon.**

- `install.sh` writes `/etc/sudoers.d/insomnia`, validated with `visudo -cf`
  (`scripts/install.sh:441-465`), which allows **exactly four commands** with `NOPASSWD`:
  ```
  $USER ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1
  $USER ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0
  $USER ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 1
  $USER ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 0
  ```
- The app always calls `sudo -n` (never prompts) through a single choke point,
  `PmsetSleepGuard.sudoPmset` (`Core/SleepGuard.swift:234-249`). It refuses to run unless the recovery
  `flock` is held, applies a 20 s timeout, sends SIGTERM and **never SIGKILL**, so an orphaned root
  `pmset` can't change power state later. The `sudo` child inherits the lock fd, so a crash of the
  app doesn't release the lock while `pmset` is still running.
- **The README is candid about the trade-off:** the rule applies to *any process running as the user*, not
  only to Insomnia (README, "What the installer changes").
- Spec non-goals: "Not a kernel extension, not a signed privileged helper, not a notarized download"
  (`docs/spec.md:25-26`).

**State revert on quit, crash and reboot**

1. **Normal end** (timer, hold-to-end, Quit, floor, thermal): delete `session.json`, then undo every
   `RuntimeState` entry from disk (`SessionManager.swift:1313-1495`). Quit waits for the restore
   (`InsomniaApp.swift:103-117`).
2. **Start ordering** puts safety first: `session.json`, then `state.json` (`sleepDisabledByUs = true`), then **the backstop
   agent is confirmed loaded**, and only then `pmset disablesleep 1` (`SessionManager.swift:1160-1240`).
   A session never starts without the backstop armed.
3. **Crash or force-quit:** the LaunchAgent `com.insomnia.backstop` (`RunAtLoad`, `StartInterval 60`) runs
   `backstop.sh`. It leaves a valid future deadline alone, and once the deadline has passed it undoes the journal
   (`disablesleep 0`, `lowpowermode 0`, verified `SIGCONT`, `defaults` restore). It **can't** restore
   audio or brightness (private frameworks and CoreAudio), and it **doesn't** apply the battery or thermal floors.
   (PR #114, which would add these after the app exits, is still open.)
4. **Tamper resistance for the agent:** the plist's command line runs `codesign --verify --strict -R=<pinned
   requirement>` on the bundle, for an ad-hoc build that build's cdhash, before it `exec`s the sealed
   `Contents/Resources/backstop.sh` (`Core/LaunchdBackstop.swift:54-62,144-147`).
5. **Launch reconcile** (`SessionManager.swift:2584-2740`): expired or unreadable session means restore the journal.
   A valid session means re-arm the backstop, re-apply the guard and resume. A session file that can't be read is
   renamed aside as evidence, never deleted.

**Lid-closed behaviour**

- Lid detection: an IOKit interest notification on `IOPMrootDomain`, reading `AppleClamshellState`, with a 2 s
  debounce (`System/LidObserver.swift:9-10,40-74`). It costs nothing between events.
- Lid actions run only during a session. Each event gets a sequence number, so an open cancels a queued
  close (`Core/LidActions.swift:58-136`).
- **Known gaps:** (a) a session that ends while the lid is closed restores `disablesleep 0` but the Mac
  doesn't sleep. The close event was swallowed, and any idle assertion keeps it awake for hours (issue #94;
  fix PR #138 runs `pmset sleepnow`). (b) clamshell with an **external display** is treated as "lid closed",
  so it freezes apps, mutes, darkens and enables Low Power Mode while the user is working on the external screen
  (issue #97; PR #135).

---

## 4. Triggers and automation

| Trigger | Present? | Notes |
|---|---|---|
| Manual timed session | Yes | The only way to start. "Never a toggle" is a design goal |
| Indefinite or toggle mode | **No**, by design | Maximum 30 days |
| Schedules (time-of-day) | No | Issue #82 |
| App-running trigger / "while app X runs" | No | Issue #57 asks for agent-aware "Auto". PR #79 is open |
| Power or charger triggers | Only as **safety** reactions (Low Power Mode, end) | Not as start conditions |
| Battery % | Safety floors only | 40 % Low Power Mode, 10 % end (`FloorRules.swift`) |
| Thermal | Safety only | `serious` Low Power Mode, `critical` end |
| Display / external monitor | No (and treated wrongly, see #97) | |
| Network | Reactive: hotspot failover and tmux nudge | `NWPathMonitor` |
| CLI | **Not on main.** The only CLI is the internal `--resume-frozen` mode (`main.swift:6-9`) | PR #99 / #146: `Insomnia --session start|extend|end|status` |
| URL scheme | No | Issue #133 proposes `insomnia://start?hours=2`. No `CFBundleURLTypes` in Info.plist |
| Shortcuts / App Intents / AppleScript | No | Nothing found in `Sources/` |
| Launch at login | Yes | `SMAppService.mainApp` |

So automation is the biggest gap relative to Amphetamine, and the community is filling it through PRs.

---

## 5. Safety features

- **Battery:** Low Power Mode floor (default 40 %) and an end-session floor (default 10 %; 0 turns it off). The end floor is kept
  below the Low Power Mode floor in 5 % steps, and a bad `config.json` is corrected at load (`docs/spec.md:641-647`). An
  **unreadable battery** while on battery ends the session after 2 consecutive misses (`FloorRules.swift:51`).
  Desktops (no `AppleSmartBattery`) skip the floors (`PowerMonitor.swift:134,192`).
- **Thermal:** `ProcessInfo.thermalState` `serious` turns on Low Power Mode and `critical` ends the session. Users want more
  (#52, #55: "backpack" overheating). Open PRs #80, #81 and #113 add "end after 15 min of serious heat" and similar. There is
  no fan control and no bag detection, and the README warns "Use a stable, well-ventilated surface, not a closed bag."
- **Recovery from crash or reboot:** the journal-first write-ahead log, the launchd backstop every 60 s, the `flock` shared with
  the shell scripts, verified pid identity, unreadable files kept as evidence, and incomplete restores surfaced in the menu
  and notifications rather than hidden.
- **Hard limits:** 30-day maximum, Quit always restores, a session can't start without the backstop armed.
- **Foreign-tool coexistence:** the read-back after `disablesleep 1`, and a foreign `SleepDisabled` is reported but not
  cleared.
- **Limits** (the README says so explicitly): floors and thermal rules work **only while the app runs**. The backstop doesn't
  watch the battery or temperature.

---

## 6. UI/UX

- **Menu-bar-only** app (`LSUIElement`, `.accessory` policy, `InsomniaApp.swift:53`). It's an `NSStatusItem` hosting SwiftUI with no
  popover; the inline "pills" expand **inside the menu bar itself** (Days / Hours / Minutes), modelled on a reference
  app's inline H/M/S fields (`docs/spec.md:1153-1243`).
- Typing goes to a **non-activating `NSPanel`**, so the frontmost app keeps focus, as with Spotlight
  (`UI/KeyCatcherPanel.swift:15-22`). Tab and Shift-Tab move between pills, Enter starts, Esc collapses. The focused pill is configurable (default
  hours).
- Custom animated **eye** icon: it opens when awake and the pupil shrinks when the lid drops (`UI/EyeMark*.swift`). Spring animations are
  tuned to Dynamic Island feel, Reduce Motion is respected, and digits use `.contentTransition(.numericText())`.
- **Performance lesson they documented:** writing `NSStatusItem.length` makes Control Center re-lay out the bar
  and blocks the next render commit for 8–130 ms. They write the width once per layout change and never animate it
  (`UI/StatusWidthWriter.swift`, `docs/superpowers/specs/2026-09-17-menubar-smoothness-design.md`). Even so, v0.1.0
  uses **47 % CPU during the countdown on macOS 27.2** (issue #164, fixed on main by #111 but not released).
- Right-click shows an AppKit `NSMenu` with status lines, orange warning lines, actions ("Relaunch Chrome unthrottled",
  "Stop waiting for <device>"), Settings… and Quit. Status text is dense and precise. Copy is plain-English and
  careful.
- Settings is a hand-managed `NSWindow` with SwiftUI content (`UI/SettingsWindow.swift`, `UI/SettingsView.swift`).
- **Usability complaints:** on macOS 27, clicks on the status item arrive at the item's *centre*, so hold-to-end opens the
  extend pills instead of ending. The only way to end is Quit (#60, #112, 7+ confirmations). The countdown freezes in
  clamshell with an external display (#97). Users ask for an end-time display style (#131) and Compact/Minimal bar
  styles (PR #96).

---

## 7. Architecture and code quality

**Layout** (`Sources/Insomnia/`): `Model/` (Config, Session, RuntimeState), `Store/` (atomic JSON plus owner-only
permissions), `Core/` (SessionManager god-object, FloorRules, LidActions, SleepGuard, LaunchdBackstop, RecoveryLock,
ProcessControl), `System/` (one file per OS integration: LidObserver, PowerMonitor, DisplayPower, AudioControl, Freezer,
DockerRule, AppNap, BrowserThrottle, NetworkFailover, TmuxNudge, Notifier), `UI/`.

**Patterns worth reusing as ideas** (MIT, see the licence note):

- **Protocol seam per side effect** (`SleepGuarding`, `DisplayDimming`, `LoginItemServicing`, `AudioControlling`, a `Sender`
  for `kill(2)`). Tests inject fakes, so `swift test` never touches power state. A C test target sets
  `INSOMNIA_HOME` to a temp dir before any test runs (`Package.swift`, `Tests/InsomniaTestHome`).
- **Write-ahead journal**: `RuntimeState` lists every reversible change, it's written before the change, undone from disk
  (never from memory), and an entry is cleared only after its undo succeeds.
- **Pure rule evaluation**: `FloorRules.evaluate(...) -> [Action]` is a pure function and easy to test.
- **IOKit event sources rather than polling**, for lid, battery and thermal (spec "Event sources" table, `docs/spec.md:1245-1257`).
- **A single choke point for privileged commands**, with a timeout, SIGTERM-only, and lock inheritance.
- **A launchd backstop that verifies its own code signature** before running the recovery script.
- **The read-back check** for `SleepDisabled`, to catch other tools fighting over it.

**Quality observations**

- Heavily defensive, almost to the point of paralysis. `docs/spec.md` (1,451 lines) and code comments describe
  edge cases of edge cases (for example ~150 lines on kept display-brightness entries under Low Power Mode across reboots).
  `SessionManager.swift` is 3,209 lines. Basic UX regressions still shipped (#60, #164) while recovery paths were hardened.
- The doc and commit style, the `.greptile/` AI-review config and the agent-skill install flow suggest heavy
  AI-agent-assisted development (an inference, not stated).
- CI: GitHub-hosted macOS plus a self-hosted Mac mini runner with `tart` VMs, `-warnings-as-errors`, shellcheck, and a merge-gate
  script (`.github/workflows/*.yml`).
- Spec drift: the spec says Electron trees are found "via the responsible-pid relationship", but the code walks `kp_eproc.e_ppid`
  parent links (`System/Freezer.swift:427`). Children are found; processes that are only "responsible" (XPC services) may not be.

**Licence implications:** MIT. Code can be copied into a proprietary or differently licensed app if the copyright and
permission notice ("Copyright (c) 2026 Krish Garg") is kept in copies of substantial portions. Re-implementing
the *ideas* (journal, sudoers-for-pmset, lid observer) needs no attribution. The private-framework shims
(`DisplayServices`, `KeyboardBrightnessClient`) carry App Store rejection risk whoever writes them.

---

## 8. Ideas worth borrowing, and weaknesses

### Ideas worth borrowing

1. **The clamshell-with-no-display problem is real and only `disablesleep` solves it.** Insomnia proves the market: 2k stars
   in 8 weeks, mostly from AI-agent users ("let Claude Code run with the lid shut").
2. **Write-ahead journal plus an independent launchd backstop**, so `disablesleep` can't be left on after a crash. It's essential if we
   use `disablesleep`.
3. **Arm the backstop before disabling sleep**, and **read back `SleepDisabled`** after setting it.
4. **Narrow sudoers rule** (4 exact `pmset` argv) with `visudo -cf` validation, as a simpler alternative to SMJobBless or an SMAppService daemon.
   (Better still: a signed `SMAppService.daemon` helper exposing only these operations, which avoids the "any process as the user
   can use it" hole.)
5. **Lid-close battery mitigations**: brightness 0 for panel and keyboard (needed under `disablesleep`), mute, Low Power Mode on close,
   freezing chat apps, and protecting agent, terminal, browser and meeting apps from freezing.
6. **Battery and thermal floors that end the session** and an "unreadable battery means end" fail-safe.
7. **Agent-specific extras**: un-throttling Chromium for browser agents, hotspot failover, the tmux "continue" nudge,
   App Nap opt-out. These are niche but distinctive.
8. **A non-activating panel for inline time entry** and the `NSStatusItem.length` performance lesson.
9. **Agent-installable**: `skills/` SKILL.md playbooks so a coding agent can install, troubleshoot and uninstall without running sudo
   itself.

### Weaknesses, bugs and complaints (from upstream issues)

- **No automation surface on main**: no URL scheme, CLI, Shortcuts or AppleScript (#133; PR #99 open). No schedules (#82). No
  "until agent finishes" or "while app runs" mode (#57). No indefinite or toggle mode (a deliberate choice, but Amphetamine users expect one).
- **Doesn't sleep the Mac when a session ends with the lid closed.** The Mac stayed awake 5 h and drained 75 % to 25 % (#94).
- **Clamshell with an external display misdetected as "closed bag"**: the countdown freezes and apps are frozen or muted mid-use (#97).
- **Display sleep and screen lock not prevented**, so computer-use agents hit the lock screen (#159).
- **macOS 27 click handling broke hold-to-end** (#60, #112). **High CPU on the countdown in v0.1.0** (#164). Fixes are on main
  but no new stable release has shipped since 2026-10-10.
- **Private-API fragility**: brightness restore bugs (#121 keyboard stuck at 0), mute fails on devices without volume control (#103).
- **Distribution friction**: macOS 26+ and Apple Silicon only (#62 Intel), ad-hoc signed and not notarized (Gatekeeper prompt), no Homebrew
  (#67), the install requires an admin password plus a sudoers file, reinstalling loses the Keychain hotspot password and the
  login-item registration (ad-hoc cdhash changes).
- **Security trade-off**: the sudoers rule lets any user-level process toggle `disablesleep` and `lowpowermode` silently.
- **Safety only while the app runs**: the backstop doesn't enforce battery or thermal limits. Users worry about bag overheating (#52, #55).
- **Name collision** with Kong's Insomnia API client (same process name and support folder; install scripts need codesign checks
  to tell them apart; `brew uninstall --zap insomnia` can trash this app's journal, per `skills/maintain-insomnia/SKILL.md`).
- **Complexity**: about 56k lines for a keep-awake app. Maintainer throughput is the bottleneck: dozens of community PRs are queued as
  "land #NN" batches.

---

## 9. Confidence and unknowns

- **High confidence**: the sleep mechanism (`pmset disablesleep` via sudoers, with no IOPM assertions for sleep), the privilege model,
  the journal and backstop design, the feature list, defaults and GitHub metrics (fetched 2026-11-06 via `gh`).
- **Medium**: exact behaviour of each private-framework path on macOS 27. I read the code, not runtime behaviour. Line numbers
  are from HEAD `b8e7e20` and will drift.
- **Not verified**: real-world battery or thermal outcomes, how well Chromium un-throttling and hotspot failover work (the maintainer's
  validation table claims they passed on one M5), and whether Low Power Mode actually reduces closed-lid heat meaningfully.
- **Not read in full**: `SessionManager.swift` (read the start, extend, end, reconcile and deadline sections), `NetworkFailover.swift`,
  `install.sh`, `uninstall.sh`, `backstop.sh` (read headers and key operations only), and the open PRs' code (titles and issue
  discussions only).
- **Open PRs that may change the picture soon**: #99/#146 (CLI), #79 (Auto/agent-aware mode), #138 (sleep on end with the lid closed),
  #135 (external display), #160 (keep the screen on), #114 (floors in the backstop), #140 (macOS 14 support and Chinese localisation).
