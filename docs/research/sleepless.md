# Competitive research: Sleepless (Aboudjem/Sleepless)

- **Researched:** 2026-11-06
- **Source examined:** local checkout of `Aboudjem/Sleepless` at `2a690e5` (v1.2.7). The local `origin` is a personal fork (`philltran/Aboudjem-Sleepless`). Upstream is **github.com/Aboudjem/Sleepless**, and the fork's history is identical to upstream's v1.2.7.
- **Method:** I only read things. Nothing was built, run, or installed. The GitHub data came from `gh api` (repo, issues, PRs, discussions, releases, forks, and the Homebrew tap).
- All `file:line` references point at the v1.2.7 tree.

---

## 1. Identity

| | |
|---|---|
| Author | Adam Boudjemaa (`Aboudjem`), security contact boudjemaa.adam@gmail.com (`SECURITY.md`) |
| License | MIT (`LICENSE`; `Info.plist:15`) |
| Bundle ID | `com.aboudjem.Sleepless` (`Info.plist:7`) |
| Distribution | GitHub Releases zip, a Homebrew cask in a personal tap (`brew install --cask aboudjem/tap/sleepless`), or build from source. **Ad-hoc signed, not notarized**, with no Developer ID (`build.sh:76-79`, `SECURITY.md`). It can't ship on the Mac App Store because of §2.4.5 (root escalation, sandbox). |
| Supply chain | The release workflow builds on GitHub-hosted macOS, publishes SHA-256 sums, and adds a Sigstore SLSA build-provenance attestation (`.github/workflows/release.yml`). CI has a gate that fails on any compiler warning (`.github/workflows/ci.yml`). |
| Min macOS | `LSMinimumSystemVersion 26.0` (Tahoe) (`Info.plist:13`). It is **arm64 only** (`build.sh:21`). Release builds compile with `-target arm64-apple-macos13.0` (`release.yml`), but the plist still blocks launch below 26 (issue #10). The cask has `depends_on macos: :tahoe`. |
| Footprint | One AppKit file, `App.swift`, 705 lines. Built with `swiftc` and no Xcode project (`build.sh:59`). It is an `LSUIElement` menu-bar app (`Info.plist:14`). |
| Stars / forks | **124 stars, 20 forks** (2026-11-06) |
| Downloads | v1.2.7 zip: about 2,657. Earlier versions: under 25 each. |
| Activity | Repo created 2026-06-01. Ten releases (1.0.0 to 1.2.7) shipped in **3 days** (Jun 1-3). **No pushes since 2026-06-03.** All 7 community PRs are unmerged (2 closed, 5 open), and none of the 6 issues has a maintainer reply. In practice the project is a **dormant launch-sprint project**. Development has moved to the forks. |
| Marketing | Heavy relative to the code: six README translations, a GitHub Pages landing page (`docs/index.html`), and launch and listing playbooks (`docs/LAUNCH.md`, `docs/LISTINGS.md`). It positions itself as the "open-source, MIT alternative to Amphetamine". |

---

## 2. Feature inventory

| Feature | What it does | Why (user problem) | How (mechanism + `file:line`) |
|---|---|---|---|
| **Lid-closed keep-awake toggle** | A single NSSwitch labelled "Keep awake with lid closed" | Closing the lid sleeps the Mac even with `caffeinate` or IOPM-assertion apps (Amphetamine, KeepingYouAwake). Users want overnight builds, agent runs, downloads, a hotspot from a bag, or a reachable SSH or server with the lid shut, on battery, with no external display or dongle (README "Use it to") | Runs `sudo -n /usr/bin/pmset -a disablesleep 1/0` through a NOPASSWD sudoers rule. The switch is `App.swift:234-241`. Toggle logic is `performToggle` (`App.swift:372-388`). The privileged call is `setDisableSleep` (`App.swift:577-592`) via `runPrivileged`, which runs `/usr/bin/sudo` with an argv array and stdin set to `/dev/null` (`App.swift:597-620`) |
| **Read-back of real state** | The UI always reflects the actual kernel flag | "The menu bar never lies". It also catches external changes and reboots | `readSleepDisabled()` parses `pmset -g` for the `SleepDisabled` line without root (`App.swift:642-651`). Called on launch (`:187`), when the popover opens (`:338`), and on a 60 s poll (`:42`, `:188-189`, `:441`, `:516-520`) |
| **Auto-off timer** | Off / 1h / 2h segmented control with a live countdown. When it fires, sleep is restored and a notification is posted | Prevents "forgot it was on". Bounds unattended runs | A one-shot `Timer` (`App.swift:458-467`), set up in `autoOffChanged` (`:444-456`) and started on turn-on (`:386`). It fires `keepAwakeTimerFired` → `setDisableSleep(false)` (`:475-482`). The countdown ticks at 1 Hz only while the popover is open (`:484-499`, `:344`, `:354`). The timer lives in memory only, so it dies on quit (`:25-26`) |
| **Battery floor** | Auto-off when on battery, discharging, and at or below N% (5-50, default 15). The setting persists | Stops the battery draining flat while the Mac is forgotten in a bag | `enforceSafetyNets()` (`App.swift:623-632`) runs from `refresh()` when the flag is on (`:519`), every 60 s. Battery data comes from parsing `pmset -g batt` text (`:653-662`). Slider at `:281-286`, `:560-567`. Persisted in `UserDefaults` key `batteryFloorPercent` (`:44-47`, `:175`, `:564`) |
| **Low Power Mode auto-off** | Advertised as "Steps aside when LPM is on, on battery" | Respect the user's power-saving intent | `ProcessInfo.isLowPowerModeEnabled && !userForcedOn` (`App.swift:634-638`). **In practice this is dead code.** Every successful manual turn-on sets `userForcedOn = true` (`:384`), so the LPM check only fires when the app launches and finds the flag already on from an earlier session. The mmavko fork independently describes it as "gated behind an invisible flag that made it unreachable". This came from the v1.2.5 fix for an LPM re-prompt loop (CHANGELOG 1.2.5) |
| **Three-state menu-bar glyph** | `cup.and.saucer` (off), `cup.and.heat.waves.fill` (on), steaming cup plus a dot (on battery and discharging, so the "safety net is live") | Shows state at a glance. The v1.2.7 redesign happened because empty and filled cups looked identical at 16 px (CHANGELOG 1.2.7) | SF Symbols template images, with the dot composited in (`App.swift:59-91`). Glyph chosen in `applyUI` (`:527-537`). The tooltip text varies by state (`:538-542`) |
| **State-change pulse** | A brief opacity pulse on the status item whenever the glyph changes | Makes the change noticeable (CHANGELOG 1.2.1) | `CABasicAnimation` on the button layer (`App.swift:430-439`). PR #5 argues that touching `NSStatusBarButton`'s layer can destabilise the item on macOS 26 |
| **In-app one-time privilege setup** | On the first turn-on without the grant: an alert, then **one native auth sheet** (Touch ID or password) that installs the sudoers rule | Users shouldn't need Terminal. Added in 1.2.2, then fixed through 1.2.6 | `installGrantViaAuth()` (`App.swift:396-425`) runs `osascript -e 'do shell script "SLEEPLESS_USER=… /bin/bash <bundle>/grant.sh --yes" with administrator privileges'`. `grant.sh` writes `/etc/sudoers.d/sleepless-disablesleep` after `visudo -cf` validation (`grant.sh:49-57`). The trigger is the sudo stderr match (`App.swift:584-587`) |
| **Launch at login** | Opt-in switch, off by default. The app always starts idle and never re-arms | Convenience, without auto-enabling a risky state | `SMAppService.mainApp.register/unregister` (`App.swift:502-513`). **Conflict:** `install.sh:41-57` *also* writes a `~/Library/LaunchAgents/com.aboudjem.Sleepless.plist` with RunAtLoad, which the in-app switch can't see (issue #3) |
| **Notifications** | Toasts for auto-off, battery-low, LPM, and setup failures | Tells the user why the state changed | Shells out to `osascript display notification … sound name "Tink"` (`App.swift:665-668`). This is not `UNUserNotificationCenter` |
| **Uninstall with proof of revocation** | Restores sleep, quits the app, removes the login agent, the app, and the sudoers file, then shows that `sudo -n pmset …` now fails | Builds trust in a privileged tool | `uninstall.sh:15-41`. Note that `brew uninstall` only quits the app and deletes it. It does not revert the flag or remove the grant (the cask's `uninstall quit:`) |
| **Verifiable builds** | SHA256SUMS plus `gh attestation verify`, with reproducible-build instructions | Makes up for having no notarization | `release.yml`, `docs/AUDIT.md` |

Things it does **not** have: hotkeys, a CLI or URL scheme, app or process triggers, schedules, display-only keep-awake (no IOPM assertions at all), thermal monitoring, Wi-Fi handling, external-display awareness, localised UI, or Intel support.

---

## 3. Sleep-prevention mechanism and privilege model

### Mechanism
- **Only** `pmset -a disablesleep 1|0`. It is undocumented: it isn't in `pmset(1)`, but it sets the IORegistry/kernel `SleepDisabled` flag. The comments at `App.swift:4-12` say it disables idle sleep, Apple-menu Sleep, and lid-close (clamshell) sleep. The flag is global: AC and battery, with or without an external display. Despite the `-a`, it is not per-power-source.
- **No IOPMAssertions, no `caffeinate`, no IOKit.** I grepped for `IOPM`, `caffeinate`, `IOKit`, `beginActivity`, and `thermal`, and found nothing in `App.swift`.
- **Display vs system sleep:** the app doesn't manage the display. `disablesleep` blocks *system* sleep only. The forks report an unfixed upstream side effect (mmavko `docs/FORK.md` §4, which three forks fixed independently): with `SleepDisabled=1`, closing the lid **may leave the internal panel lit**, and because screen lock is tied to sleep or display-off, **the Mac may not lock**. That would mean an unlocked, warm laptop in a bag. The forks' fix is an unprivileged `pmset displaysleepnow` on the clamshell-state notification. I have not verified this on hardware.
- **It also blocks manual Sleep.** While on, Apple menu → Sleep does nothing (`App.swift:6`). The UI never tells the user this.
- **Reboot reset:** the project claims `disablesleep` is runtime-only and resets to 0 on reboot (`App.swift:11-12`, `SECURITY.md` "Reboot resets it"), and says this was verified on macOS 26.3. **I did not verify this.** Treat it as a claim to test ourselves.

### Privilege model
- Sudoers drop-in (`sleepless.sudoers.template:12`; inline copy at `grant.sh:36`):
  ```
  <user> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
  It is installed `root:wheel 0440` at `/etc/sudoers.d/sleepless-disablesleep`, after `visudo -cf` validation (`grant.sh:49-57`).
- The app calls `sudo -n` with an exact argv. On a non-zero exit it classifies the failure by matching **English** stderr text (`App.swift:584-587`).

### Security assessment
**What's solid**
- Arguments are fixed with no wildcards, so sudoers requires an exact argv match and `pmset -a sleep 0` and similar commands still need a password. The target `/usr/bin/pmset` is SIP-protected, so it can't be swapped. There is no shell between the app and the steady-state toggle, and no helper script executed by sudo.
- The worst case of the *rule itself* is limited to sleep on or off. It gives no root code execution and no data access.

**Real risks the project understates**
1. **The rule is bound to the user, not the app.** Any process running as that user, including malware, a compromised npm postinstall, or a browser-spawned payload, can run `sudo -n pmset -a disablesleep 1` silently. `SECURITY.md` frames the worst case as "kept awake". That leaves out (a) **heat or battery damage in a closed bag** and (b) the reported **no-lock / panel-stays-on** side effect, which together degrade physical security. Nothing tells the user when the flag is flipped from outside the app, except the 60 s poll changing the glyph.
2. **The in-app grant installer is a root-execution gadget** (`App.swift:396-425`). It runs `Contents/Resources/grant.sh` as root through `osascript … with administrator privileges`. The `.app` bundle is user-writable (a cask or drag-install in `/Applications` is owned by the user), so user-level malware can modify `grant.sh` before the user approves the auth sheet. The user believes they are authorising "Sleepless setup". This is a confused-deputy / TOCTOU path to full root. `SECURITY.md` and `AUDIT.md` don't mention it. The mmavko fork deleted this feature for exactly this reason.
3. **Shell quoting bug in that root path.** `App.swift:410-412` interpolates `NSUserName()` and the bundle path into a single-quoted shell string and escapes only `\` and `"`. A path containing `'` breaks out of the quoting inside an admin-privileged shell. The bagbag fork found and fixed this. The cancel detection there is also wrong: it checks exit `128`, but `osascript` exits `1` on error -128 (issue #3, `App.swift:421`).
4. **`grant.sh` substitutes `SLEEPLESS_USER` into sudoers without validating it** (`grant.sh:14`, `:34`). `visudo -c` would accept `ALL` or `%admin`. This only matters if an attacker can already run grant.sh as root, so it is low risk, but the forks add a `[A-Za-z0-9._-]+` and must-be-an-existing-account check.
5. **Leftover privilege.** `brew uninstall` leaves the root-owned grant in place (the cask caveat says so). The grant also outlives the app if someone just deletes it.

**Verdict:** a scoped NOPASSWD rule for exact `pmset` argv is a reasonable pattern **for the steady-state toggle**. The weak parts are how the rule gets installed (running a script from a writable bundle as root) and the lack of any lifecycle ownership of a global flag. If we use `disablesleep`, a privileged helper (SMAppService daemon or `SMJobBless`) that validates the client's code signature is the stronger design for a Developer-ID-signed app. Alternatively, keep the sudoers rule but install it from a script the user runs themselves.

### How state is reverted

| Path | Reverts `SleepDisabled`? |
|---|---|
| Switch off | Yes (`App.swift:358-362`) |
| Auto-off timer fires | Yes, but the result is ignored and the notification is unconditional (`:476`) |
| Battery floor | Yes, on the next 60 s poll, and only if `pmset -g batt` parses. It **fails open**: an unparseable result defaults to 100% and "not on battery" (`:653-662`, issue #3) |
| Low Power Mode | Effectively never (see §2) |
| **Quit button / logout** | **No.** There is no `applicationWillTerminate`, and `quit()` is a bare terminate (`:690`). Issue #8 |
| **Crash / force-quit** | **No.** Nothing survives the process |
| **`brew uninstall`** | **No.** It quits and deletes the app while the flag stays set (issue #8) |
| `uninstall.sh` | Yes (`uninstall.sh:17`) |
| Reboot | Yes, per the project's claim (not verified here) |
| Next launch | It reads the true state and shows ON, but doesn't ask whether to clear a flag the user didn't set this session |

---

## 4. Triggers and automation

Minimal:
- **Manual switch only.** There are no app or process triggers (requested in Discussion #9, "Application Trigger", with no answer), no schedules, no Wi-Fi or SSID or power-source triggers, no hotkey, and no CLI or URL scheme.
- **Automatic *off* triggers:** the timer (1h/2h only; PR #6 to add 15m/30m was closed unmerged), the battery floor, LPM (broken), and reboot.
- **Polling, not events:** a single 60 s `Timer` (`App.swift:42`, `:188`). Power-source changes aren't observed through IOKit notifications. PR #12 and the mmavko fork add IOKit power-source notifications. The poll is a plain `Timer` in an accessory app with no `ProcessInfo.beginActivity`, so App Nap or timer coalescing while the lid is closed could delay safety checks. That's my inference, not tested.
- Launch at login exists, but it never auto-arms. This is a deliberate safety choice (`App.swift:27-29`).

---

## 5. Safety features

| Safety net | Status |
|---|---|
| Battery floor (5-50%, default 15%) | Present. 60 s granularity. Fails open on a parse failure (issue #3). On an OFF failure it re-notifies every poll |
| Low Power Mode auto-off | Advertised but effectively unreachable after a manual turn-on (`App.swift:384` vs `:634`) |
| Auto-off timer | Present (1h/2h). One-shot: one transient `pmset` failure defeats it permanently (fork finding) |
| Revert on quit, crash, or uninstall | **Absent** (issue #8). PR #12 adds a per-user LaunchAgent watchdog with a lease of about 45 s. The mmavko fork has a lease plus a launchd "dead-man switch" that clears the flag within about 2.5 minutes |
| Thermal | **Absent.** No `ProcessInfo.thermalState`. The README only says "use judgement" for heavy load with the lid shut |
| Display off / lock on lid close | **Absent upstream.** Forks add `pmset displaysleepnow` on clamshell |
| Never auto re-arm | Present. It always starts idle (`App.swift:11-12`, `:27-29`) |
| Wi-Fi drop with lid closed | Absent. Issue #13 and PR #14 report that macOS doesn't rejoin Wi-Fi with the lid closed after a router drop (a 14 h outage, Mac awake but unreachable). The PR power-cycles the radio with CoreWLAN after 3 minutes with no network path |

---

## 6. UI/UX

- An `NSPopover` (320×432) on an `NSVisualEffectView` `.popover` material, with grouped "cards" in System Settings style (`App.swift:193-320`). It is laid out by hand with frames: no Auto Layout or SwiftUI.
  1. The main switch plus a two-line caption describing what will happen ("Turns off at N% battery or in Low Power Mode"). The card gets a violet wash and border when awake (`:118-138`, `:546-547`).
  2. Auto-off timer segmented control plus countdown.
  3. Battery-floor slider with min/max hints.
  4. Launch-at-login switch.
  5. A "Quit Sleepless" button, which has no warning when the app is on.
- Dismissal is `.applicationDefined` behaviour plus a global mouse-down monitor (`:182`, `:347-349`).
- Copy is clear and plain. The privileged state is the only thing shown in brand colour, following the "tint elements, not surfaces" idea.
- **Localization:** **only the READMEs** are translated (EN, zh-CN, es, ja, fr, de). **The app UI is hard-coded English**: there is no `NSLocalizedString` and no `.lproj`. Sudo error detection also depends on English stderr (`App.swift:584-587`).
- Known UX bugs: the menu-bar icon disappears or shifts (issue #2). The suggested causes are SF Symbol alignment insets changing the item width and the layer pulse; PRs #1 and #5 render to a fixed canvas and use `squareLength` plus `autosaveName`. The UI also can't explain "who will turn this off and when" in one place. The mmavko fork reworked the popover into a "Stops when: timer · battery · …" block.

---

## 7. Architecture notes

- **Structure:** a single `@MainActor AppDelegate`. Everything is synchronous `Process` calls on the main thread: `pmset -g`, `pmset -g batt`, `sudo`, and `osascript`. The entry point is `@main enum` plus an associated-object-retained delegate (`App.swift:693-705`). The build is `swiftc -parse-as-library`, with a bundle assembled by hand (`build.sh`).
- **State reading by parsing CLI text** (`pmset -g`, `pmset -g batt`) is fragile: an undocumented format, locale issues, and failing open. For our app, use IOKit instead: `IOPSCopyPowerSourcesInfo` / `IOPSNotificationCreateRunLoopSource` for power, and `IORegistryEntryCreateCFProperty(IOPMrootDomain, "AppleClamshellState" / "SleepDisabled")` for the lid and the flag.
- **Patterns worth reusing:**
  - Treat the privileged command's exit status as the source of truth for whether it ran, and the read-back as the source of truth for what the UI shows. The v1.2.3 to v1.2.6 bug saga came from mixing these two up.
  - Exact-argv sudoers rule, `visudo -cf` before install, install as `root:wheel 0440`, and an uninstaller that proves revocation.
  - Never auto re-arm on launch or login.
  - A caption that states the consequences ("Turns off at 15% or …").
  - Supply-chain transparency (SLSA attestation plus checksums) as a trust signal for unnotarized OSS.
- **License implications:** MIT. We may copy or adapt code with the copyright and permission notice kept. Studying the patterns and reimplementing them needs no attribution. Several forks and PRs (PR #12, mmavko) are also MIT and keep the same notice. The SF Symbols used for the glyph are Apple's, under Apple's terms. The brand assets (icon and art) are the author's, so don't reuse them.

---

## 8. Ideas worth borrowing

1. **Lid-closed on battery without a display** is the real differentiator, and users are asking for it. If we offer it, it's worth making a first-class mode on top of plain IOPM-assertion keep-awake rather than the only mechanism.
2. **Hard battery floor that wins over user intent**, with the threshold adjustable and persisted.
3. **Auto-off timer with a live countdown.** Users want finer steps (15m and 30m; PR #6).
4. **A three-state menu-bar icon:** off, on, and on-while-discharging ("safety net live"), using the shape rather than the colour.
5. **One native auth for setup** is good UX. Implement it safely: a signed privileged helper via `SMAppService.daemon` with code-signature-checked XPC, rather than running a bundle script as root.
6. **Proof-of-revocation uninstall** and an honest residual-risk section in SECURITY.md.
7. **Ideas from the fork ecosystem:**
   - a lease and watchdog "dead-man switch" (PR #12, mmavko);
   - `displaysleepnow` on clamshell so the panel goes off and the screen locks;
   - IOKit power-source events instead of polling;
   - a "turn off when unplugged" option;
   - Wi-Fi reconnect when lid-closed (PR #14);
   - an app or process trigger (Discussion #9) and a Claude Code / agent-idle trigger (mmavko);
   - a CLI (`on/off/status/timer`);
   - a session journal (thermal, battery, lid) to decide thresholds from data;
   - one status block showing "what will stop this, and when".

## Weaknesses, bugs, and complaints

| # | Issue | Source |
|---|---|---|
| 1 | Quit, crash, force-quit, or `brew uninstall` leave `SleepDisabled=1` with every safety net gone | `App.swift:690`; issue #8; PR #12 |
| 2 | Battery floor fails open on a parse failure. OFF results are ignored and notifications are unconditional | `App.swift:476,628,635,653-662`; issue #3 |
| 3 | The LPM auto-off can't be reached after a manual turn-on | `App.swift:384` vs `:634`; mmavko fork |
| 4 | Root execution of a script from a user-writable bundle, plus a single-quote injection, in the setup path | `App.swift:396-425`; forks bagbag and mmavko |
| 5 | Grant-missing detection depends on English stderr, so first-run setup is unreachable in other locales; cancel detected via exit 128 (wrong) | `App.swift:584-587,421`; issue #3 |
| 6 | Two sources of truth for launch at login (LaunchAgent plist vs SMAppService) | `install.sh:41-57`, `App.swift:502-513`; issue #3 |
| 7 | Menu-bar icon disappears or shifts on macOS 26 | issue #2; PRs #1, #5 |
| 8 | Refuses to launch below macOS 26 although it compiles for 13 | `Info.plist:13`; issue #10; PR #11 |
| 9 | Built-in panel may stay lit and the Mac may not lock with the lid closed (reported by forks, not filed upstream) | mmavko `docs/FORK.md` §4 |
| 10 | Wi-Fi doesn't rejoin with the lid closed, so the Mac is awake but unreachable | issue #13; PR #14 |
| 11 | `disablesleep` alone reportedly didn't keep a long Codex task alive on an M4 Air with the lid closed. A layered profile (disablesleep, idle and disk timers, network settings, `caffeinate -ims`) did | PR #7 (closed) |
| 12 | Grant string duplicated in 5 places (can drift). README wording implies "on battery, no external display" is enforced, but the flag is global | issue #4 |
| 13 | No thermal guard, and manual Sleep is silently blocked while on | code review |
| 14 | Synchronous subprocesses on the main thread. Notifications go through `osascript` | `App.swift:597-688` |
| 15 | Maintainer has been inactive since 2026-06-03. No PRs merged, no issues answered | GitHub |

---

## 9. Confidence and unknowns

- **High confidence:** the feature inventory, mechanism, sudoers scope, missing revert-on-quit, the LPM dead-code reading, and the English-stderr dependency. All come directly from reading the 705-line source and the scripts. GitHub stats as of 2026-11-06.
- **Medium:** the root-gadget risk in `installGrantViaAuth`. The reasoning is sound and the forks agree, but I didn't confirm bundle ownership on a cask install. App Nap affecting the 60 s poll while the lid is closed is my own inference and untested.
- **Unverified claims, which we should test ourselves on our target hardware and OS:**
  - whether `disablesleep` really resets on reboot on macOS 26/27, given that older community reports vary;
  - whether the internal panel stays on and the screen doesn't lock with the lid closed;
  - whether `disablesleep` alone keeps long workloads alive on M4 (PR #7 says it may not);
  - Intel behaviour.
- **Not examined in depth:** `make-icon.swift` (icon rendering only), `docs/index.html` (landing page), and the translated READMEs (spot-checked as translations only). I read the forks' code only through their README and FORK docs, not their source.
