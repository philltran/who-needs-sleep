# Competitive research: Amphetamine (+ Amphetamine Enhancer, Power Protect, Process Discovery)

Researched 2026-11-06. Sources:

- The Mac App Store listing, including version history and developer replies, plus the iTunes Lookup API (`itunes.apple.com/lookup?id=937984704`).
- The App Store customer-reviews RSS feed: the 10 most-recent pages, about 450 US reviews.
- The developer's GitHub (`github.com/x74353`). I read the source and scripts in `Amphetamine-Enhancer`, `Amphetamine`, `Amphetamine-Power-Protect`, `Amphetamine-Expanded-Process-Detection`, `CDMManager-Sample`, `IOConnectCallScalarMethod_Issue_AppleFB` and `SaveAmphetamine`.
- Third-party AppleScript integrations: Raycast extension, jbranchaud/til, kennymcavoy/amphetamine-cli, ma08/botfiles.
- Reviews and articles: Macworld (2021), 9to5Mac (2026-06), the Hands-On Mac #137 transcript, classmethod.jp (2026-10), and the gettimex.app blog (a competitor).

The app was **not** installed. The two helper `.scpt` files were downloaded into the scratchpad and read with `osadecompile`. Neither was executed.

> **TL;DR:** Amphetamine is the free Mac App Store benchmark for features. It covers 5 manual session types, about 17 Trigger criteria (ANDed within a Trigger, ORed across Triggers), per-session display, screensaver, lock, cursor and lid options, Drive Alive, hotkeys, AppleScript, stats and heavy icon customization.
>
> Normal keep-awake uses **IOPM power assertions**. Closed-display mode (CDM, since 5.0, Feb 2020) works **from inside the sandbox**. It opens an `IOPMrootDomain` user client and calls `kPMSetClamshellSleepState` with `IOConnectCallScalarMethod`. That kernel flag is **not tied to the process**, so a crash or quit leaves the Mac unable to sleep on lid close.
>
> Two out-of-store add-ons patch the gaps. **Enhancer** (2020) installs two per-user **LaunchAgents** (not daemons, no root) that run shell scripts every 10 s:
> - a CDM fail-safe that clears the clamshell flag if Amphetamine is gone or holds no assertion;
> - an "all processes" lister that writes `ps` output into Amphetamine's container.
>
> **Power Protect** (5.3.1, 2023) is for Apple Silicon. It drops a `pmset -a disablesleep 1/0` AppleScript into `~/Library/Application Scripts/com.if.Amphetamine/`, which a sandboxed app may run unsandboxed via `NSUserAppleScriptTask`. It also installs a **NOPASSWD sudoers rule** for those two exact commands.
>
> The app has had **no update since 5.3.2 (2023-11-10)**. macOS Sonoma 14.4 → Tahoe 26 reviews report:
> - the menu flashing and closing;
> - the app not launching;
> - a dead support site;
> - triggers broken;
> - `disablesleep` left set after uninstall, so the Mac never sleeps.

---

## 1. Identity

| Item | Value | Evidence |
|---|---|---|
| Product | Amphetamine, "the most awesome keep-awake app ever created for macOS" | App Store description |
| Vendor | William Gustafson (solo developer, GitHub `x74353`, brand "iffy" / bundle prefix `com.if`) | App Store seller; Enhancer source headers ("Created by William Gustafson") |
| Bundle ID | `com.if.Amphetamine` | iTunes Lookup `bundleId` |
| Price / model | **Free.** "No advertisements, no in-app purchases, nothing to unlock/no 'pro' version, no tracking, no data-harvesting." It asks for donations ("Support Development" link) | App Store description; Enhancer `AppDelegate.m` alert |
| Distribution | Mac App Store only, sandboxed. The add-ons (Enhancer, Power Protect, Process Discovery script) are distributed separately on GitHub | Enhancer README ("All apps distributed through the Mac App Store are sandboxed") |
| Current version | **5.3.2**, released **2023-11-10** (about 3 years without an update as of this research) | iTunes Lookup `currentVersionReleaseDate` |
| First release | 2014-11-13 | iTunes Lookup `releaseDate` |
| Min macOS | Listing metadata: **10.13**. The description still says "10.11 El Capitan or higher; some features require a higher version" | iTunes Lookup `minimumOsVersion`; description |
| Size | 6.7 MB. Universal since 5.1.1 (Dec 2020) | Lookup `fileSizeBytes`; 5.1.1 notes |
| Category / age | Utilities, Productivity; 4+ | Lookup |
| Languages | EN, AR, NL, FR, DE, JA, KO, PT(-BR), ZH-Hans, VI (10) | Lookup; `x74353/Amphetamine_Localization` repo |
| Privacy label | "Data Not Linked to You: Diagnostics (Crash Data)" | App Store page |
| Ratings | **Not displayable now.** The US page says "hasn't received enough ratings or reviews to display an overview", and the Lookup API returns `averageUserRating: 0, userRatingCount: 0` in US/GB/DE/CA/AU/JP. That looks like a ratings reset or hiding, not real absence: the reviews RSS still serves hundreds of reviews. **Historical:** "over 1,400 reviews and a 4.8 out of 5.0 rating in the US Mac App Store", "downloaded over 432,800 times" (Jan 2021). The developer said "downloaded hundreds to thousands of times every day" | Lookup; `SaveAmphetamine` README; Enhancer README |
| Recent review sample | 450 most-recent US reviews from the RSS: 369×5★, 17×4★, 17×3★, 16×2★, 31×1★ (about 82% five-star). Negative reviews cluster on macOS-version breakage | RSS `customerreviews/page=1..10` |
| Support | `iffy.freshdesk.com`. Every KB URL tried returns **404** (2026-11). Reviews from 2022–2026 say support is unreachable or unresponsive | WebFetch 404s; reviews 2022-12-16, 2026-06-29, 2026-10-01 |
| Apple naming dispute | Dec 2020: Apple cited guideline 1.4.3 (drug references in name and pill icon). Reversed 2021-01-02 ("used metaphorically… in a medical sense") | `SaveAmphetamine` README |

---

## 2. Feature inventory

Legend for **How**:

- **[src]** = read in open-source code or scripts.
- **[doc]** = stated in App Store description or release notes.
- **[3p]** = third-party article or transcript.
- **[inf]** = my inference from evidence.

### 2a. Manual sessions (menu bar)

| Feature | What it does | Why (user problem) | How (mechanism + evidence) |
|---|---|---|---|
| Indefinite session | Keeps the Mac awake until ended | "Don't sleep while I'm doing X, I'll turn it off" | IOPM assertion held until ended [inf]. Enhancer greps `pmset -g assertions \| grep "Amphetamine"`, so Amphetamine holds named assertions [src: `amphetamine-enhancer-cdmManager.sh`]. 5.3.2 notes mention "creating and releasing power assertions" [doc] |
| Timed session (minutes/hours, presets + custom) | Ends after N min/h | Long download or render; forgetting to turn it off | Timer. "End-time calculation can use a timer or system time" preference [3p: Hands-On Mac #137]. AppleScript `{duration:N, interval:minutes\|hours}` [3p: Raycast, til] |
| Until a clock time | Ends at a wall-clock time (12/24 h aware) | "Stay up until my 5 pm meeting ends" | Added 4.1 ("clock-time sessions") [doc] |
| While a file is downloading | Ends when the file stops growing | Large browser downloads | Polls file size at a user-chosen "observation interval" and ends when growth stops [3p: Macworld]. A 2018 review reports early termination [doc: review] |
| While an app is running | Ends when the chosen app quits | Long export or render in a specific app | `NSWorkspace` running apps [inf]. The sandbox hides background processes. "Show helper apps/processes" option [3p: #137]. Expanded via Enhancer or Process Discovery (see §3) [src] |
| Extend session | Add time to a running timed session | Task ran longer than expected | Added 5.2 [doc]. A reviewer praised it [App Store review 2021-04-06] |
| Quick start / default session | Right-click (or a hotkey) starts a session with **Session Defaults** | One-click use without the menu | Session Defaults preference (duration, display sleep, etc.) [3p: #137]. AppleScript `start new session` with no options uses defaults [3p: til] |
| Start session at launch / on wake | Auto-start a default session when the app launches or the Mac wakes | Always-on users | General prefs [3p: #137]. Fixed in 5.3.2: "sessions that start at app launch don't enable Closed-Display Mode" [doc] |
| Force sleep at session end | Puts the Mac to sleep when a session ends | "Stay awake for the render, then sleep" | General pref [3p: #137]. Likely `IOPMSleepSystem` or AppleScript System Events [inf] |
| End session on user switch | Ends the session on fast-user-switch | Shared Macs | Pref [3p: #137]. Likely `NSWorkspaceSessionDidResignActiveNotification` [inf] |

### 2b. Per-session behavior options (also per Trigger)

| Feature | What it does | Why | How |
|---|---|---|---|
| Allow display sleep | System stays awake while the display may sleep | Saves power and burn-in for overnight jobs or media servers | Choice between a system-idle-only assertion and an additional display assertion [inf]. AppleScript `displaySleepAllowed`, `allow display sleep`, `prevent display sleep` [3p: amphetamine-cli handoff]. Reviews: "allows me to still let the display sleep" [review 2026-09-05] |
| Allow screen saver (after N min) | Lets the screensaver run during a session after a configurable idle time | Privacy and burn-in without system sleep | Pref "Allow screensaver after…" [3p: #137]. 5.0 hotkey "toggle screen saver" [doc] |
| Screen Saver Exceptions | Exceptions list that **prevents** the screensaver for listed apps or for Screen Sharing/VNC/Remote Desktop connections | Presentations; remote sessions dropping when the screensaver kicks in | 4.1 "exceptions list to prevent screen saver activation"; 4.1.6 "Screen Saver Exception for Screen Sharing/VNC/Remote Desktop" [doc] |
| **Allow system sleep when display is closed** (Closed-Display Mode) | When **unchecked**, the Mac stays awake with the lid closed, **including on battery and without an external display** | Apple's clamshell mode requires AC + external display + external input. Users want music, agents or backups with the lid shut | 5.0+. `IOPMrootDomain` → `kPMSetClamshellSleepState` (see §3) [src: CDMManager]. AppleScript `enable closed display mode`, `disable closed display mode`, `closed display mode enabled` [3p: amphetamine-cli, botfiles] |
| Move cursor periodically | Moves the mouse every N min while idle, and stops after a longer idle period | Apps that use **user idle** (Slack/Teams "away", VPN or remote-session timeouts) ignore power assertions | 5.0 [doc]. Interval and "stop after" prefs [3p: #137]. Likely `CGWarpMouseCursorPosition` or a posted `CGEvent` [inf]. A 2022 review says Slack still went away, so the movement may be insufficient [review 2022-05-17] |
| Lock screen after inactivity | Locks the screen after N min idle **during a session** | Keeping the Mac awake removes the usual sleep → lock security | 5.0 [doc]. Mechanism unknown (`SACLockScreenImmediate` or a screensaver with password) [inf] |
| Lock screen when display closes | Locks on lid close during a CDM session | A Mac awake in a bag or on a desk is otherwise unlocked | Pref [3p: #137] |
| Allow display sleep while locked | Display may sleep once locked (10.14+) | Combines lock with power saving | 5.0.2 [doc] |

### 2c. Automation, power, drives

| Feature | What it does | Why | How |
|---|---|---|---|
| **Triggers** | Rules that auto-start a session **while** criteria hold. ~17 criterion types; multiple criteria per Trigger; multiple, reorderable Triggers; master "Enable Triggers" toggle | "Stay awake whenever I'm docked / on VPN / exporting" without remembering | See §4. Polling plus notifications [inf]. Requires the app to be running ("launch at login"). Each Trigger carries its own session options (display sleep, CDM) [3p: classmethod.jp; KB snippet "Each trigger has its own display sleep setting"] |
| **Drive Alive** | Keeps selected internal or external drives from idling, at a custom interval | HDD spin-up delays; "Disk Not Ejected Properly" errors; backups and photo libraries on external disks | Reads or writes "a tiny bit of data every X seconds" to each selected drive [3p: MacRumors via search, PressReader/Mac\|Life]. Custom interval since 4.0 [doc]. "Requires additional permissions to enable" (user-selected volume access in the sandbox) [3p: #137; inf]. Unclear whether it needs an active session (Apple Communities thread unanswered) |
| Low-battery auto-end | Ends the session when the battery drops below N% (default 10%), optionally with a prompt | Don't drain to 0% and lose work; protects a closed-lid MacBook in a bag | Pref [3p: #137, maketecheasier]. Battery via `IOPSCopyPowerSourcesInfo` [inf] |
| Power-adapter override | Ignore battery rules on AC, or re-start a session when AC is connected | "Suspend at 10%, resume when plugged in" | Pref [3p: maketecheasier] |
| CDM failure handling / auto-end | Detects that a CDM session failed or became unsafe, shows a "Closed-Display Mode Failure" dialog, and auto-ends CDM "under certain conditions". The dialog has an opt-out | Apple Silicon power-source transitions broke CDM | 5.2 / 5.2.1 [doc]. Conditions not published |
| Power Protect (Apple Silicon) | Makes CDM survive plugging or unplugging power or a PD display | `kPMSetClamshellSleepState` alone was unreliable on M-series laptops during power changes | Separate installer: AppleScript in the Application Scripts folder plus a sudoers rule, then `pmset -a disablesleep 1/0` (see §3) [src] |
| Process Discovery (5.3+) | Lets App Triggers and app-based sessions see **all** processes | The sandbox hides daemons and non-app processes | User installs `processDiscovery.scpt` into `~/Library/Application Scripts/com.if.Amphetamine/`. Amphetamine calls `getAllRunningProcs()` → `ps ax -c` [src]. Replaces Enhancer's LaunchAgent |

### 2d. Control surfaces, notifications, appearance, stats, misc

| Feature | What it does | Why | How |
|---|---|---|---|
| Hotkeys | Toggle session, start, end, open/close the menu, toggle display sleep, toggle screensaver | Keyboard users | 5.0 added the display-sleep and screensaver hotkeys [doc, 3p: #137]. Carbon `RegisterEventHotKey` likely [inf]. Bugs: "ToggleStatusItemMenu" sample repo about toggling the status menu via hotkey [src: GitHub repo list] |
| AppleScript | `start new session [with options {duration, interval, displaySleepAllowed}]`, `end session`, `session is active`, `session time remaining` (sentinels: `0` indefinite, `-1` Trigger, `-2` until-time or app, `-3` none), `session is Trigger`, `display sleep allowed`, `allow display sleep`, `prevent display sleep`, `enable/disable closed display mode`, `closed display mode enabled`, `give molecule` (easter egg) | Scripting, Raycast/Alfred/Stream Deck/CLI wrappers, agents | `Amphetamine.sdef` [3p: amphetamine-cli HANDOFF lists the dictionary and path; Raycast `remaining.ts` sentinels]. Gotchas: the options record is all-or-nothing; a new session replaces the running one; `allow/prevent display sleep` write global prefs when no session is active [3p: til, amphetamine-cli] |
| Shortcuts | **No evidence of native App Intents / Shortcuts actions.** Users go through AppleScript ("Run AppleScript") | — | Absent from every release note and description [doc] |
| URL scheme | No evidence found | — | Unknown |
| Notifications | Session start/end notifications; sound on state change; **custom notification sounds**; **repeating reminders** during long sessions ("every 45 minutes") | Forgotten indefinite sessions drain the battery | 4.1 sound option; 5.2.1 sounds follow the "Sound Effects" output device [doc]; reminders [3p: #137]; "Use your own notification sounds" [doc] |
| Menu-bar icon customization | Pill (default), molecule, coffee carafe, caffeine, coffee cup, tea kettle, owl, eye, sun/moon, emoji, "Zzz!!!", **custom images (separate active/inactive)**, reduce opacity when inactive, padding | Dislike of the drug imagery; menu-bar aesthetics | [3p: classmethod.jp, #137, Macworld; doc "Use your own menu bar icons"] |
| Menu-bar countdown | Time remaining next to the icon (12/24 h), customizable text; show session and Drive Alive details in the menu | Glanceable state | [doc; 3p: #137]. 5.3.2 fixed overlap with the icon [doc] |
| Quick Preferences menu | Common options in the status menu | Change options without opening Preferences | 5.0 redesign [doc] |
| Statistics | Total time kept awake, average session length, reset | Curiosity, "value proof" | 4.1 "Statistics section" [doc]; [3p: #137] |
| Launch at login | Starts with macOS | Triggers only work while the app runs | 5.3 moved to the macOS 13+ API (`SMAppService`), fixing a years-long "won't launch at login on Ventura" complaint [doc; reviews 2022-11 → 2023-11] |
| Hide Dock icon, reduce motion | Agent-style app; accessibility | — | [3p: #137] |
| Debug Mode | Diagnostic logging | Support | 5.3.2 [doc] |
| Uninstall Scripts… | Menu → Feedback & Support → Uninstall Scripts | Remove the Application Scripts helpers | 5.3.2 [doc]. It does **not** obviously revert `disablesleep` or the sudoers file. See the §7 complaints |
| Rosetta warning | Warns when running translated | Wrong arch made CDM and Apple Silicon detection misbehave | 5.3.2 [doc] |
| Localization | 10 languages; community translation repo | Reach | [doc; src] |

---

## 3. Sleep-prevention mechanism(s) and privilege model

### 3.1 Normal (lid-open) keep-awake: IOPM power assertions

- Amphetamine creates and releases **IOKit power assertions** under its own name, so they show in `pmset -g assertions`. The Enhancer CDM script decides "Amphetamine has an active session" by grepping that output for "Amphetamine", which is strong indirect evidence [src].
- "Allow display sleep" maps to holding only a system-idle assertion versus additionally holding a display assertion. The likely assertion types are `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep` [inf; the competitor blog lists the caffeinate equivalents].
- Assertions **die with the process**, so the lid-open path is crash-safe.
- Cursor movement exists because assertions don't reset **user idle time**. Apps like Slack and Teams, and lock policies, read HID idle, not power state.

### 3.2 Closed-display mode (CDM): an in-kernel flag, reachable from the sandbox

**Before 5.0** this was impossible without meeting Apple's clamshell requirements (AC + external display + keyboard/mouse), a kext, or `sudo pmset disablesleep` [src: CDMManager-Sample README].

**5.0 (2020-02-20):** with help from Phil Dennis-Jordan (the StackOverflow question "enabling-closed-display-mode-w-o-meeting-apples-requirements"), Gustafson found that any process can do this:

```objc
io_service_t pmRootDomain = IOServiceGetMatchingService(kIOMasterPortDefault, IOServiceMatching("IOPMrootDomain"));
IOServiceOpen(pmRootDomain, current_task(), 0, &connection);
uint64_t input[1] = { disable ? 1 : 0 };
IOConnectCallScalarMethod(connection, kPMSetClamshellSleepState, input, 1, NULL, &num_outputs);
```

[src: `Amphetamine-Enhancer/Xcode Project/CDMManager/CDMManager/AppDelegate.m`]

- The public `CDMManager-Sample` project ships with `com.apple.security.app-sandbox = true` and only `files.user-selected.read-only`. So **this call works from a sandboxed App Store app with no root, no helper and no special IOKit entitlement** [src]. That is how the App Store build does CDM.
- **Caveat:** the flag is **global kernel state, not owned by the process.** If Amphetamine crashes, is force-quit or is uninstalled mid-session, the Mac keeps ignoring lid close until something clears it. The Enhancer fail-safe exists for this reason, and so does Clamshell.app's watchdog layer (see `clamshell.md`).
- **Caveat (Apple Silicon):** Gustafson filed **FB9101664** (2021-05). On M1 MacBooks with a PD external display and an external keyboard and mouse, calling this method makes the Mac **sleep unexpectedly**. Intel doesn't do this [src: `IOConnectCallScalarMethod_Issue_AppleFB` README]. Separately, on Apple Silicon, connecting or disconnecting power during a CDM session caused "unexpected session behavior" [doc 5.3–5.3.2]. Workarounds came in 5.2 (failure dialog, auto-end) and 5.3 (pmset).

### 3.3 Apple Silicon power-transition fix: `pmset disablesleep` via Application Scripts + sudoers ("Power Protect")

- **5.3 (2023-08):** CDM on Apple Silicon required a user-installed script plus admin authentication (Touch ID or password) at each CDM start and end [doc].
- **5.3.1/5.3.2 (2023-11):** "Power Protect" made it password-less [doc; src].
- **Files installed** (by a separate `Power Protect for Amphetamine.dmg` installer, authenticated with Touch ID or an admin password, or by hand):
  - `~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt`
  - `/private/etc/sudoers.d/amphetamine_PowerProtect` containing:

    ```
    Cmnd_Alias PMSET_AMPHETAMINE= /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
    %admin ALL=(ALL) NOPASSWD: PMSET_AMPHETAMINE
    ```

  - Step 3 of the manual install: `defaults write com.if.Amphetamine 'Enable Power Protect Install' -bool TRUE` [src: `x74353/Amphetamine` README].
- **Why the Application Scripts folder:** a sandboxed app can't spawn `sudo` or `pmset`. It **can** run scripts the *user* placed in `~/Library/Application Scripts/<bundle-id>/` via `NSUserAppleScriptTask`, and those run **outside** the sandbox. The app cannot write into that folder itself, which is why the user must install it. Gustafson: "Apple won't allow Amphetamine to directly install the script and configuration file."
- **Script logic** [src: `powerProtect.scpt`]:
  - `enableDisablePowerProtect("enable")` → `do shell script "sudo pmset -a disablesleep 1"` if the sudoers file exists, else `"pmset -a disablesleep 1" with administrator privileges`.
  - `"disable"` → reads `pmset -g | awk '/SleepDisabled/{print $2}'` and, if 1, runs `disablesleep 0`.
  - `installPowerProtectSudoOverride()` writes the sudoers file with admin privileges.
- **Trade-offs:**
  - `disablesleep` is a **persistent, system-wide** setting that also blocks *menu* Sleep and idle sleep. It survives app quit, crash, uninstall and reboot.
  - The sudoers rule lets **any process running as an admin-group user** toggle it without a password. That is narrow in command scope but broad in caller scope.
  - The installer is a DMG from GitHub, outside App Store review.
- 5.3.2 notes say CDM "will still work without the script, but you will experience a Closed-Display Mode session failure if you connect/disconnect … power." So the IOKit flag (3.2) is still the base mechanism and Power Protect is belt-and-braces [doc].

### 3.4 Amphetamine Enhancer (2020): exactly what it installs

Enhancer is a **non-sandboxed, Developer-ID-signed, hardened-runtime, notarized** app.

- Its entitlements file is empty, `MACOSX_DEPLOYMENT_TARGET = 10.11`, it uses `CODE_SIGN_IDENTITY = "Developer ID Application"` and `ENABLE_HARDENED_RUNTIME = YES`.
- It auto-updates with Sparkle (appcast on GitHub, v1.0, 2020-01-30) and moves itself to /Applications with LetsMove.
- It requires `/Applications/Amphetamine.app`.
- MIT license, about 1.15k stars, last pushed 2020-07-06 [src].

**Privilege model: per-user LaunchAgents only. No LaunchDaemon, no root, no SMJobBless, no privileged helper.**

- The Install button:
  1. copies a plist from the bundle to `~/Library/LaunchAgents/`;
  2. runs `/bin/launchctl load -w <path>`.
- Uninstall runs `launchctl unload -w` and deletes the plist [src: `AppDelegate.m installUninstallEnhancement:`].
- At launch, Enhancer runs `xattr -r -d com.apple.quarantine` on its embedded `CDMManager.app` so the agent can open it silently [src].

| Enhancement | LaunchAgent | Runs | What it does |
|---|---|---|---|
| **Closed-Display Mode Fail-Safe** (only offered when `hw.model` contains "Book") | `com.if.AmphetamineEnhancer-CDMManager`, file `amphetamine-enhancer-cdmManager.plist` | `/bin/sh …/Resources/amphetamine-enhancer-cdmManager.sh` every **10 s** (`StartInterval`) | Reads `defaults read com.if.Amphetamine cdmEnabled`. If it is 1 **and** (Amphetamine isn't running **or** `pmset -g assertions` has no "Amphetamine" entry), it opens the embedded `CDMManager.app` (`LSUIElement`). That app calls `kPMSetClamshellSleepState(0)` (re-enables lid-close sleep) and quits. The script then runs `defaults write com.if.Amphetamine cdmEnabled -bool false`. The protocol is a **shared-defaults handshake**: the app writes `cdmEnabled=YES` when it sets the flag |
| **Enhanced App & Process Monitoring** | `com.if.AmphetamineHelper-AllProcesses`, file `amphetamine-enhancer-allProcesses.plist` | Same 10 s cadence | If Amphetamine is running, writes `ps ax -c` command names to `~/Library/Containers/com.if.Amphetamine/Data/Library/Application Support/Amphetamine/Processes/ProcessList.txt`. Then **creates or deletes** a sentinel `Processes.amphetamine`, because "Amphetamine does not always pick up file content changes, but does pick up on file create/delete reliably" (FSEvents in the container) |

A third plist in the source (`amphetamine-enhancer-closedDisplaySleep.plist`, using `WatchPaths` on a container folder) is **not** in the build's Copy Resources phase. It looks like an abandoned design [src: `project.pbxproj`].

**Why it exists:**

- The sandbox can't enumerate all processes.
- The sandbox can't run a watchdog that outlives the app.
- Gustafson refused to leave the App Store for cost and visibility reasons ("I don't have … the financial resources to pay … for the bandwidth and web hosting", and App Store rank drove growth) [src: README].

**Status:** effectively superseded in 5.3 by the Application Scripts approach (Process Discovery, Power Protect). The 10 s polling agent (`fork` + `sh` + `ps` + `pmset` every 10 s, forever) is wasteful, and the shared-defaults flag can go stale.

---

## 4. Triggers & automation

**Model.** A Trigger is a named rule with **one or more criteria**. Each Trigger also carries its own session options:

- allow display sleep;
- allow system sleep when the display is closed (CDM);
- probably screensaver.

These come from per-trigger checkboxes [3p: classmethod.jp] and the KB: "each trigger has its own display sleep setting… Triggers created before 5.0 must be edited."

Semantics:

- A session runs **while** the Trigger's criteria are satisfied.
- **All criteria within a Trigger must match (AND).** Multiple Triggers are effectively **OR**. Macworld's example: "drive mounted **and** battery > 50 %, **or** plugged in."
- Triggers are **reorderable** (4.1), presumably for priority when several match [doc].
- A Trigger session reports `session time remaining = -1` and `session is Trigger = true` via AppleScript [3p].
- Manual sessions and Triggers interact. When a manual session ends while a Trigger matches, the trigger behavior isn't documented.

**Criteria (union of App Store description, release notes and transcripts):**

| # | Criterion | Parameters / notes | Evidence |
|---|---|---|---|
| 1 | External display connected | Possibly by count. "Trigger does not fire when lid is closed" report predates 5.0 | [doc; 3p] |
| 2 | Display mirrored | — | [doc] |
| 3 | USB device connected | Pick a device. 4.0.x crash fixes with USB hubs (`usbDeviceWatcher` sample repo) | [doc; src repo list] |
| 4 | Bluetooth device connected | Needs Bluetooth privacy permission. 5.3.2 fixed a Sonoma crash | [doc; 3p: #137] |
| 5 | App running | Picked from running apps; helper and processes shown via Process Discovery or Enhancer. Can't add a process that isn't running at config time | [doc; src: EPD README] |
| 6 | App running **and frontmost** | — | [doc] |
| 7 | Battery charging and/or above N % | — | [doc] |
| 8 | Power adapter connected / disconnected | — | [doc] |
| 9 | IP address | 5.3.2 fixed "IP address-based Trigger sessions would not end" | [doc] |
| 10 | Wi-Fi network (SSID) | Sonoma+ needs **Location Services** permission for the SSID | [doc 5.3.2] |
| 11 | VPN (Cisco AnyConnect) | Specifically AnyConnect, added 4.1 | [doc] |
| 12 | DNS server(s) | Proxy for "on corp network" | [doc] |
| 13 | Audio output in use (headphones, other device) | Added 4.0 | [doc] |
| 14 | Drive / volume mounted | — | [doc] |
| 15 | CPU utilization ≥ threshold | "Busy machine stays awake" | [doc] |
| 16 | Idle time ≥ threshold | Odd inversion: becomes active after N idle minutes. Fixed in 5.2.2 | [doc] |
| 17 | Schedule (days/time window) | Fixed in 4.0.x and 5.2.2 | [doc 5.2.2; 3p: #137] |

**Other automation:** start session on launch or on wake; launch at login; AppleScript (§2d); hotkeys. There are no native Shortcuts actions and no URL scheme found.

**Known Trigger reliability complaints:**

- 5.3 broke Triggers for some users ("NO triggers will work anymore", "Citrix Viewer" app trigger) [reviews 2023-09-05].
- Triggered sessions ignore the CDM option while manual ones honor it [review 2024-12-18].
- "Set triggers, they don't work" [review 2026-06-26].

---

## 5. Safety features

| Safety feature | Detail | Gap |
|---|---|---|
| Low-battery auto-end | Default 10 %, adjustable, optional prompt; AC override | Battery-only; no thermal guard |
| CDM fail-safe (Enhancer) | 10 s LaunchAgent clears the clamshell flag when Amphetamine is gone or idle | Optional, outside the App Store, MacBook-only, stale since 2020; doesn't cover Power Protect's `disablesleep` |
| CDM failure dialog + auto-end | Detects a broken CDM session (Apple Silicon power transitions), alerts and ends it | Conditions undocumented; can be disabled |
| Lock screen after inactivity / on lid close | Restores the security that sleep normally provides | — |
| Repeating session reminders | Nags about long or indefinite sessions | Opt-in |
| Timed sessions as default | Session Defaults can be a fixed duration | Default is indefinite |
| Power Protect revert | `disable` checks `SleepDisabled` and resets it to 0 | Runs only when Amphetamine ends CDM cleanly. Crash or uninstall leaves `disablesleep 1`. "Uninstall Scripts…" removes scripts but there's no evidence it clears `SleepDisabled` or deletes the sudoers file |
| Rosetta warning | Avoids wrong-arch CDM behavior | — |
| **Missing** | Thermal monitoring and auto-stop, "in a bag" detection (lid-closed + no display + on battery + rising temperature), a crash-proof watchdog in the main product, explicit `pmset` state restore on launch | Reviews: "nearly fried … put it in my backpack with it on" [2026-06-22]; "battery keeps draining with the lid closed" after uninstall [2023-11-17]; "script it made me download keeps my Mac awake … can't find it to delete it" [2023-10-23] |

---

## 6. UI/UX

**Surfaces.**

1. **Status-item menu.** Left click opens the menu; right click quick-starts a default session. The menu holds:
   - the session types (submenus for durations, until time, while app, while file);
   - the Quick Preferences submenu;
   - session info (countdown, Drive Alive details);
   - Statistics;
   - Feedback & Support (including Uninstall Scripts).
2. **Preferences window**, with tabs: **General**, **Session Defaults**, **Triggers**, **Drive Alive**, **Hotkeys**, **Notifications**, **Appearance**. Triggers has a master "Enable Triggers" checkbox, a `+` button and a criteria editor. Sources: [3p: classmethod.jp, #137]. Exact tab names are partly inferred.
3. Floating alert windows ("all alerts are floating windows", 5.3.2) for CDM failures, the Power Protect "Learn More" link and permissions.

**Strengths:**

- Simple path: the one right-click start.
- Rich icon set and custom icons.
- Countdown in the menu bar.
- Free, no nags (no review prompts).
- Many reviews praise it as "simple and powerful".

**Complexity complaints:**

- "Far too complicated… couldn't even get past the concept of a 'session', which was never explained" (1★, 2026-06-19).
- Macworld: answers the question "with an essay-long response instead of multiple choice".
- 9to5Mac (2026): "can be overkill" if you just want a toggle.
- The "Allow system sleep when display is closed" checkbox is a **double negative**. Guides disagree on whether to check or uncheck it (maketecheasier says to *activate* it; classmethod.jp says leave it *unchecked*). A 2026 1★ review wanted the *opposite* behavior and found the selector confusing.
- CDM on Apple Silicon requires reading a GitHub page, downloading a DMG, and trusting a sudoers edit. Earlier it meant Terminal `defaults write`. The README apologizes: "To get things to 'just work' nowadays, you have to do it yourself."

**Reliability and UX regressions (dominant in 2024–2026 reviews):**

- Since macOS 14.4 Sonoma, and worse on Sequoia and Tahoe 26, the **status menu flashes and closes immediately** unless Amphetamine is activated first. One reviewer: "status menu dismisses immediately if another application is frontmost; explicitly activating Amphetamine from the Dock first makes the status menu function normally."
- The app hangs or doesn't appear.
- The icon is hidden behind the notch ("blocked behind the physical camera").
- External displays black-screen or flash on connect.
- The keyboard backlight stays on with the lid closed.
- Bluetooth stutter after wake.
- A 2.46 GB RAM report.
- "Golden Gate 27" breakage (2026-10).

---

## 7. Ideas worth borrowing, and weaknesses or complaints

### Borrow

1. **Session types beyond a timer:** until-clock-time, while-app-running (with full process visibility), **while-file-downloading** (size-stall detection), and **extend running session**.
2. **Per-session option bundle:** display sleep, screensaver, lid-closed, cursor jiggle and lock-after-idle as orthogonal toggles. Session Defaults back a one-click quick start (right-click = default session).
3. **Trigger model:** AND within a rule, OR across rules, reorderable, and **each rule carrying its own session options**. Criteria with the most user value: external display, power adapter, battery threshold, app running/frontmost, Wi-Fi/VPN/DNS ("on work network"), USB/Bluetooth device, drive mounted, CPU load, audio output, schedule.
4. **Lock-after-idle during a session, and lock on lid close.** It restores the security that sleep provides. That's cheap to build and a real differentiator.
5. **Repeating reminders** for long sessions, plus menu-bar countdown text.
6. **Low-battery auto-end with an AC override and an optional prompt.** Extend it with **thermal** and **"lid closed + on battery + no display"** guards (Amphetamine lacks these).
7. **Drive Alive:** periodic tiny I/O to chosen volumes, independent of system sleep. Users with HDD backups love it.
8. **Scripting surface with sentinel semantics** (`session time remaining` = 0/-1/-2/-3) makes Raycast, Alfred, Stream Deck and agent wrappers trivial. Ship **App Intents/Shortcuts plus a CLI plus a URL scheme**, which Amphetamine lacks.
9. **The sandbox-friendly CDM primitive:** `IOPMrootDomain` + `kPMSetClamshellSleepState` works without root or entitlements, which keeps the Mac App Store open as a channel.
10. **The `NSUserAppleScriptTask` / Application Scripts escape hatch** for optional privileged extras in an App Store build. Copy the pattern if we go the MAS route, with better onboarding.
11. Icon customization (custom active/inactive images, reduced opacity when inactive) and a neutral default icon. Amphetamine's name and pill drew an App Store removal threat.

### Avoid / weaknesses to exploit

1. **Abandonment.** No update in 3 years. Broken status menu on Sonoma 14.4+ through Tahoe 26; support site 404s. The big audience of "keep my AI agents running with the lid closed" reviewers (2025–2026) is underserved.
2. **The global kernel flag and `disablesleep` are not process-owned.** Crashes or uninstall leave the Mac unable to sleep, and that showed up in reviews. Our app needs:
   - a **watchdog that outlives the app** (`SMAppService` LaunchAgent or daemon);
   - **restore-on-launch** (read `SleepDisabled` and `AppleClamshellCausesSleep` and clean up stale state);
   - **clean uninstall** that reverts the flags and removes any sudoers or helper files.
3. **Power-source transitions on Apple Silicon** break the IOKit-only approach (FB9101664). We need event handling on power-source change and re-apply logic, or `disablesleep` via a properly installed privileged helper (`SMAppService.daemon`) instead of a hand-installed sudoers rule granting the whole admin group password-less `pmset`.
4. **Fragmented helper story.** Three separate GitHub add-ons (Enhancer, Process Discovery, Power Protect), each with manual or Terminal steps. Use one installer or helper with one in-app consent screen, or ship outside the App Store with Developer ID.
5. **Double-negative setting names** ("Allow system sleep when display is closed"). Use positive phrasing ("Keep awake with lid closed").
6. **"Session" jargon** confused new users. Lead with verbs ("Keep awake for 1 h", "Keep awake while lid closed").
7. **Polling.** Enhancer forks shell scripts every 10 s. Use notifications instead (IOKit power-source and display notifications, `NSWorkspace`, `SCDynamicStore` for network, `IOServiceAddMatchingNotification` for USB).
8. **Cursor jiggle doesn't defeat every presence detector** (Slack report). If we offer anti-idle, consider posting real HID activity (`IOPMAssertionDeclareUserActivity`) and be honest about limits.
9. **No thermal or bag safety** despite heat reports.
10. **VPN criterion is AnyConnect-only.** Generalize it (any `utun` / `NEVPNManager` status, or interface-based).
11. Trigger sessions not honoring the CDM option (2024 report) shows the risk of two code paths for manual and trigger sessions. Keep one session model.

---

## 8. Evidence, confidence & unknowns

**High confidence (primary source read):**

- Identity, version, dates, price, languages, bundle ID (iTunes Lookup).
- The full App Store description and 5.3.x notes.
- Enhancer's exact install mechanism: per-user LaunchAgents, 10 s `StartInterval`, shell script contents, `launchctl load -w`, quarantine stripping, no root, Developer ID, hardened runtime, Sparkle.
- CDMManager's `kPMSetClamshellSleepState` call and that it works sandboxed (sample entitlements).
- Power Protect's script, sudoers contents and install paths.
- Process Discovery script content.
- FB9101664 description.
- The Apple naming dispute.
- Review texts and the star distribution of the 450-review RSS sample.

**Medium confidence (release-note headlines or third-party descriptions):**

- The full Trigger criteria list and AND/OR semantics (Macworld example plus App Store list).
- Per-Trigger session options.
- Preference names (General, Session Defaults, low-battery 10% default, end-on-user-switch, force sleep, start on wake, reminders, statistics fields, icon list), which come from the Hands-On Mac #137 transcript and classmethod.jp.
- The AppleScript dictionary terms. These come from the third-party amphetamine-cli handoff, which says it read the local `Amphetamine.sdef`, and from Raycast code.
- That Amphetamine's own lid-open keep-awake uses named IOPM assertions (inferred from the Enhancer grep and 5.3.2 notes; the assertion *types* are inferred).

**Unknown / not verified:**

- **Ratings now:** the App Store and Lookup show 0 or "not enough ratings". The cause is unknown (reset or suppression). The historical figure is 4.8★ from 1,400+ reviews (Jan 2021).
- Exact Drive Alive I/O: whether it writes a file and its name, reads only, or uses raw block reads; whether it requires an active session; which permission it asks for.
- Mechanisms for cursor movement (warp vs posted event; Accessibility permission?), screen locking, and force-sleep.
- The exact conditions for CDM "auto-end" (5.2) and what the CDM failure detection checks.
- Whether "Uninstall Scripts…" reverts `SleepDisabled` or removes `/etc/sudoers.d/amphetamine_PowerProtect`. Reviews suggest not.
- Whether CDM on Intel or Apple Silicon also takes extra assertions (e.g. `PreventSystemSleep`) to survive lid-close on battery, or relies solely on the clamshell flag.
- The full AppleScript dictionary: Drive Alive, Trigger enable or disable, and other verbs beyond those listed. The `.sdef` was not available without installing.
- The official user guide. The Freshdesk KB (AppleScript docs, troubleshooting, CDM guide) now returns 404, and web.archive.org and stackoverflow.com were not fetchable from this environment.
- The developer's current status. GitHub repos were last pushed 2023–2024 (Process Detection 2024-08), and nothing has shipped since 5.3.2.

**Key URLs:**

- App Store: https://apps.apple.com/us/app/amphetamine/id937984704?mt=12 · Lookup: https://itunes.apple.com/lookup?id=937984704 · Reviews RSS: https://itunes.apple.com/us/rss/customerreviews/id=937984704/sortBy=mostRecent/json
- Enhancer: https://github.com/x74353/Amphetamine-Enhancer (README, `AppDelegate.m`, `Launch Agents/*.plist`, `Scripts/*.sh`, `CDMManager/AppDelegate.m`, `project.pbxproj`)
- Power Protect: https://github.com/x74353/Amphetamine (README, `Files/powerProtect.scpt`, `Files/amphetamine_PowerProtect`) · https://github.com/x74353/Amphetamine-Power-Protect · https://x74353.github.io/Amphetamine-Power-Protect/
- Process Discovery: https://github.com/x74353/Amphetamine-Expanded-Process-Detection
- CDM primitive: https://github.com/x74353/CDMManager-Sample · Apple Silicon bug: https://github.com/x74353/IOConnectCallScalarMethod_Issue_AppleFB
- Naming dispute: https://github.com/x74353/SaveAmphetamine
- AppleScript usage: https://github.com/raycast/extensions/tree/main/extensions/amphetamine · https://github.com/jbranchaud/til/blob/master/mac/start-amphetamine-session-with-applescript.md · https://github.com/kennymcavoy/amphetamine-cli (HANDOFF.md)
- Reviews and articles: https://www.macworld.com/article/548594/amphetamine-review.html · https://9to5mac.com/?p=1056493 · https://twit.tv/posts/transcripts/hands-mac-137-transcript · https://dev.classmethod.jp/en/articles/amphetamine-keep-mac-awake-for-claude/ · https://gettimex.app/blog/amphetamine-for-mac (competitor) · https://maketecheasier.com/prevent-mac-from-sleeping/
