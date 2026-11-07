# Keep-awake / lid-closed app research — synthesis

Last researched: 2026-11-06. Input for the `/grill-with-docs:grilling` session that will settle our feature set and requirements.

## Files in this folder

| File | What it covers | Source quality |
|---|---|---|
| [clamshell.md](./clamshell.md) | Clamshell (clamshell.dev) — static inspection of the v1.4.24 DMG + site | Binary evidence (imports, disassembly, strings) |
| [lidrun.md](./lidrun.md) | LidRun (lidrun.com) — static inspection of the v1.2.31 DMG + site | Binary evidence |
| [amphetamine.md](./amphetamine.md) | Amphetamine + Enhancer + Power Protect — feature-completeness benchmark | Docs, reviews, Enhancer source; app not installed |
| [insomnia.md](./insomnia.md) | krishhgg/Insomnia — full source read | Source (`file:line`) |
| [sleepless.md](./sleepless.md) | Aboudjem/Sleepless — full source read | Source (`file:line`) |
| [landscape.md](./landscape.md) | ~30 other apps incl. the 2025–26 AI-agent wave; market feature catalogue | Mixed: source for OSS, listings for closed |
| [mechanisms.md](./mechanisms.md) | How macOS sleep prevention works; privilege options; risks; trigger APIs | Apple OSS (xnu, PowerManagement), SDK headers, man pages |

---

## 1. Executive summary

1. **The market split in two.** Classic keep-awake apps (KeepingYouAwake, Lungo, Theine, Owly, Amphetamine) prevent *idle* sleep with public power assertions. A 2025–26 wave (Clamshell, LidRun, Insomnia, Sleepless, Adrafinil, Capsomnia, Lidless…) exists so **AI coding agents keep running with the lid closed, on battery, in a bag**. That wave is where the energy, stars and money are.
2. **Lid-closed is the hard problem, and there are exactly three ways to do it** (§2). Two need no root. The choice drives distribution, security, crash behaviour and what safety features are mandatory.
3. **Crash recovery is the real engineering.** Every lid-closed technique leaves state behind if the app dies. The apps that are trusted (Clamshell, LidRun, Insomnia, Lidless) all have a watchdog; the ones that don't (Sleepless, Amphetamine's Power Protect, Macchiato) generate "my Mac never sleeps / battery dead" complaints.
4. **Safety is the differentiator for lid-closed apps:** battery floor, thermal cut-out, "hot bag" detection, forced sleep at critical levels. LidRun is the most complete; Amphetamine has almost none.
5. **Amphetamine is the scope benchmark but abandoned** (no update since Nov 2023, support site 404s, menu bug on macOS 14.4–26). Its trigger engine (~17 criteria, AND within a rule / OR across rules) is still unmatched.
6. **Gaps nobody fills well:** a "why is my Mac awake / did it actually sleep" transparency panel; Wi‑Fi/CPU/network/download triggers outside Amphetamine; trustworthy, notarized, no-telemetry lid-closed with a clean uninstaller; Shortcuts + URL + CLI all together.

---

## 2. The three lid-closed mechanisms

| | **A. Power assertions** | **B. `kPMSetClamshellSleepState` (IOPMrootDomain user client)** | **C. `SleepDisabled` (`pmset disablesleep 1`)** |
|---|---|---|---|
| Who uses it | KYA, Lungo, Theine, Owly, Caffeine, lid-open mode of everyone | **Clamshell, Amphetamine** | Sleepless, Insomnia, LidRun, Adrafinil, Capsomnia, Lidless, StayAwake, LidAwake, Macchiato, Amphetamine "Power Protect" |
| Prevents lid-close sleep? | **No** (only in Apple clamshell mode: AC + external display) | Yes, on battery, no display | Yes — prevents *all* sleep, incl. Apple menu > Sleep |
| Privilege | None; works in App Sandbox | **None** — no entitlement or root check on that selector; Amphetamine does it from the App Store sandbox | **Root** (sudoers rule, `SMAppService` daemon, or admin prompt per toggle) |
| API status | Public, documented | Private/undocumented SPI | Private/undocumented (`disablesleep` absent from `man pmset`) |
| Survives app crash? | No — released automatically on process exit (safe) | **Yes** — kernel flag has no owner | **Yes** |
| Survives reboot? | No | No (kernel memory) — *inferred from source* | **Yes** — written to `com.apple.PowerManagement.plist` |
| Kernel still forces sleep on low battery / thermal emergency? | Yes | Yes — the flag only gates the lid decision — *from source, untested* | **No** — `userDisabledAllSleep` is checked *before* the low-battery/thermal exception (mechanisms.md §3.3) |
| Fragility | None | **powerd overwrites the same bit** on its own transitions (display hot-plug, AC change, arm64 `PreventSystemSleep` assertions), so apps must re-apply after wake/display/power events — explains Clamshell's re-apply logic and Amphetamine's Apple Silicon plug/unplug bug | Other tools/scripts can reset it; Insomnia re-reads it 5 s after setting |
| App Store? | Yes | Evidently tolerated (Amphetamine) but fragile ground | **No** (Guideline 2.4.5(v)) |

### Mechanism B — verified against Apple source (this session)

The mechanisms agent concluded that only Apple-entitled assertions or root can stop lid-close sleep. The Clamshell and Amphetamine reports contradicted that, so I checked xnu directly:

- `xnu/iokit/IOKit/pwr_mgt/IOPMLibDefs.h`: `#define kPMSetClamshellSleepState 12` — i.e. selector `0xC`, matching Clamshell's seven `IOConnectCallScalarMethod` call sites.
- `xnu/iokit/Kernel/RootDomainUserClient.cpp`: the dispatch entry for `kPMSetClamshellSleepState` has `.checkEntitlement = NULL`, and the handler calls `fOwner->setClamShellSleepDisable(arg != 0, kClamshellSleepDisablePowerd)` with **no `clientHasPrivilege` check** (contrast `kPMSleepWakeWatchdogEnable`, which checks for admin).
- `xnu/iokit/Kernel/IOPMrootDomain.cpp` `shouldSleepOnClamshellClosed()` returns false whenever `clamshellSleepDisableMask` is non-zero.
- `PowerManagement/pmconfigd/PMAssertions.c` `setClamshellSleepState()`: powerd calls the **same selector** when *its* computed state changes (desktop mode, entitled lid assertions, arm64 WindowServer hot-plug assertions). It only pushes on transitions, and skips updates during dark wake. So a third-party "disable" can be cleared by powerd's next 1→0 transition — hence the need to re-apply.

Still unverified: whether it works for a **standard (non-admin) user**, and behaviour on macOS 27 betas. Needs a hands-on test on a spare Mac.

### Ways to get root for mechanism C (if we ever need it)

| Approach | Used by | Trade-off |
|---|---|---|
| Scoped NOPASSWD sudoers rule | Sleepless, Insomnia, StayAwake, LidAwake, Capsomnia, Amphetamine Power Protect | Simple; but **any process running as the user** can flip the setting; install scripts are an attack surface (Sleepless runs a script from a user-writable bundle as root) |
| `SMAppService` LaunchDaemon + XPC with code-signing checks | LidRun, Macchiato, Lidless, Adrafinil | Most secure and modern; one-time approval in Login Items; can host a root-side heartbeat watchdog |
| Admin password prompt per toggle | StayAwake, LidRun fallback | No persistent privilege; annoying; safety actions can't run unattended (LidRun admits a safety sleep can fail) |

---

## 3. Primary-target comparison

| | Clamshell | LidRun | Amphetamine | Insomnia | Sleepless |
|---|---|---|---|---|---|
| Price | $9.99 one-time ($19.99 / 3 Macs); Setapp | Free / Pro $9.90 (+$4.50 fan add-on) | Free | Free, MIT | Free, MIT |
| Distribution | Developer ID, notarized, not sandboxed | Developer ID, notarized, not sandboxed, Sparkle | Mac App Store, sandboxed | Ad-hoc signed, not notarized | Ad-hoc signed, not notarized |
| Platform | macOS 14+, Apple Silicon | macOS 13+, Universal | Older macOS → 26 (buggy) | macOS 26+, Apple Silicon | macOS 26+, Apple Silicon |
| Status | Active; v2 announced 2026‑11‑09 | Very frequent releases, regressions | **Abandoned** since 2023‑11 | 8 weeks old, ~2k★, "experimental" | Stalled since 2026‑06 |
| Lid-closed mechanism | **B** (+ assertions) | **C** via SMAppService helper | **B** (+ C via Power Protect) | **C** via sudoers | **C** via sudoers |
| Crash recovery | pid file + recovery marker + `SMAppService` watchdog LaunchAgent; re-apply on wake/display/power; disarm if state unknown | Helper heartbeat watchdog; reset at next launch | Enhancer LaunchAgents (10 s) / Application Scripts — separate installs | Write-ahead journal + launchd agent every 60 s (signature-checked); verify agent before arming | **None** |
| Battery safety | Optional 5–50% disarm | 20% stop / 15% warn / 4% forced sleep | Low-battery end | Low Power Mode / end session | 5–50% (fails open on parse error) |
| Thermal safety | Always-on thermal disarm | Thermal state + sensor temps, debounced; **hot-bag rule**; optional fan control via SMC | None | Low Power Mode / end on heat | None |
| Display on lid close | `pmset displaysleepnow`, or brightness 0 + black overlay ("agents can use the screen" mode) | — | Display-sleep option per session | Brightness + keyboard backlight to 0 (private frameworks) | — (screen may stay lit) |
| Lock when lid opens | Yes | — | Lock after idle | — | — |
| Arming UX | **Hold ⌥ while closing the lid** (lid-angle sensor); "next close only"; right-click icon; ⌃⌥⌘L | Toggle; Smart Rules | 5 session types; triggers | Timed sessions only | Toggle + 1h/2h timer |
| Automation surfaces | `clamshell://` URL scheme, Shortcuts (Arm/Disarm/Toggle/Status) | `lidrun` CLI, Smart Rules, Claude skill, notifications (Telegram/ntfy/Pushover/webhook) | ~17 trigger criteria, AppleScript, hotkeys | (PRs open for CLI/URL) | — |
| AI-agent features | Agent screen mode | Detects ~90 dev/AI tools; pre-wakes for scheduled agent runs | — | Chrome anti-throttle relaunch, iPhone-hotspot failover, tmux "continue" | — |
| Notable flaws | Private API; Apple Silicon only; heat complaints; no timers / no "until process exits" | Telemetry on by default; plaintext bot token in Info.plist; marketing contradicts binary | Abandoned; trigger regressions; double-negative settings; three separate add-ons | 56k LOC; stays awake if session ends lid-closed; external display mis-read as "bag"; 47% CPU bug | No revert on quit/crash; root script injection; Low Power Mode cutoff never fires |

Notable others from [landscape.md](./landscape.md): **KeepingYouAwake** (best-in-class simple, `caffeinate -w <pid>` so it dies with the app), **Lungo** (Shortcuts + URL + CLI + Raycast, App Store), **Adrafinil** (agent lifecycle hooks, MCP server, abandoned-hold cleanup), **Capsomnia** (Caps Lock as physical switch, notarized), **Lidless** (90 s root heartbeat watchdog), **Sleep Aid** ($25 "why is my Mac awake" diagnostics).

---

## 4. Feature catalogue (union of everything seen)

Tags: **C**=Clamshell, **L**=LidRun, **A**=Amphetamine, **I**=Insomnia, **S**=Sleepless, others named. ★ = rare/differentiating.

### 4.1 Sessions / activation
- Toggle on/off — all
- Preset & custom durations; extend running session — A, KYA, Lungo, Owly, S, Lidless
- Until a clock time — A, PowerToys
- While a file downloads — A ★
- While an app/process runs; until a PID/command exits — A, Owly, Vorssaint, `caffeinate -w`, PowerToys; *requested of C*
- Arm for **next lid close only** — C ★
- Gesture arm (hold ⌥ while closing lid) — C ★
- Pause 30 min / 1 h — Hold My Lid
- Countdown in menu bar — Owly, LennardKittner

### 4.2 Triggers (automatic)
- Rule engine: AND within rule, OR across rules, per-rule session options, reorderable — A ★
- Criteria seen: external display / mirrored; USB / Bluetooth device; app running / frontmost; battery level / charging; AC connect/disconnect; IP / Wi‑Fi SSID / VPN / DNS; audio output in use; drive mounted; CPU ≥ N; idle ≥ N; schedule — A (all), Owly, Vorssaint, LidAwake (separate AC vs battery policy)
- AI-agent lifecycle hooks (Claude Code, Codex, Cursor…) with overlapping per-session holds — Adrafinil, Hold My Lid, L (process detection) ★
- Focus mode — Coca
- Physical switch (Caps Lock) — Capsomnia ★

### 4.3 Lid-closed behaviour
- Stay awake lid-closed on battery without display — C, L, I, S, A(CDM), AI-wave
- Blank internal/external display on lid close — C, I, LidAwake, Hold My Lid
- "Agent can use the screen" (brightness 0 + overlay instead of display sleep) — C ★
- Keyboard backlight off — I
- Mute audio / pause chat apps on lid close — I
- Lock screen when lid opens — C, Capsomnia
- Auto-pause while external display connected (Apple clamshell handles it) — C
- Ignore brief dark-wakes with lid shut — L
- Lid-close audio confirmation; lid-open summary of what ran + temps — Adrafinil, Hold My Lid ★

### 4.4 Safety
- Battery floor (stop), warn, forced sleep at critical — L (20/15/4%), C, S, KYA, Lidless
- Respect Low Power Mode — KYA, Hold My Lid, I
- AC-only mode — Hold My Lid, Lidless, LidAwake, Lungo
- Thermal cut-out (debounced) — C, L, Adrafinil, Lidless
- **Hot-bag rule** (lid closed + battery + idle + hot → drop, then force sleep) — L ★
- Fan control via SMC — L (paid add-on)
- Fail **closed** when a reading is unavailable — *nobody does this explicitly; S fails open*

### 4.5 Crash recovery / state integrity
- Watchdog outside the app process (LaunchAgent / root helper heartbeat) — C, L, I, Lidless, LidAwake, A(Enhancer)
- Write-ahead journal / recovery marker; reconcile at launch, login, wake — I, C, StayAwake, LidAwake
- Re-apply after wake / display / power events — C (needed for mechanism B)
- Read-back verification of the setting — I (5 s), Macchiato (documented)
- Disarm (not show "armed") when state can't be confirmed — C
- Clean uninstaller that removes helpers/sudoers and verifies — S, LidAwake

### 4.6 Display / presence
- Keep display on vs allow display sleep while system awake — A, Lungo, Caffeinated, StayAwake, PowerToys
- Screen-saver control — A
- Cursor-jiggle / synthetic input to keep Teams/Slack "Available" — Caffeine, Coca, Jiggler, A (cursor movement)
- Drive Alive (keep external disks spinning) — A ★

### 4.7 Integrations
- URL scheme — C, Lungo, KYA
- Shortcuts / App Intents — C, Lungo, Theine, Coca
- AppleScript — A
- CLI — L, Lungo, Capsomnia, Adrafinil
- MCP server for agents — Adrafinil ★
- Agent skill file — L, Capsomnia, I
- Raycast commands — Lungo
- Remote notifications (Telegram / ntfy / Pushover / webhook) — L ★
- Pre-wake for scheduled agent tasks — L ★
- Wi‑Fi hotspot failover / keep hotspot alive — I, Capsomnia
- Chrome background-throttle workaround — I

### 4.8 Transparency
- Notifications on start/stop/limit — KYA, Hold My Lid, A
- Stats — A
- "What is keeping my Mac awake / why didn't it sleep" panel (assertion owners, sleep/wake timeline) — **Sleep Aid only ($25)** ★ gap
- Show live `SleepDisabled` / `AppleClamshellCausesSleep` / own assertions in UI — *nobody* ★ gap

### 4.9 UX / trust
- Menu-bar icon states (off / on / lid-closed armed / warning) — C, S, all
- Plain positive setting names (Amphetamine's double negatives are a known complaint)
- Launch at login — all
- Notarized + Homebrew cask — C, L, KYA, Capsomnia, Adrafinil
- No / opt-in telemetry — Capsomnia, Adrafinil (L is on by default — complaint)
- Single installer (vs Amphetamine's three add-ons)

---

## 5. Opportunities (where we could be best-in-class)

1. **Lid-closed without root** (mechanism B) with Clamshell-grade recovery — no sudoers, no daemon, nothing persistent across reboot, kernel emergency sleep still works. Keep mechanism C only as an opt-in fallback if B breaks on a future macOS.
2. **Safety that fails closed:** LidRun-style battery tiers + debounced thermal + hot-bag rule, defaulting to *stop* when sensors can't be read.
3. **Transparency panel** — live status of every relevant flag and assertion (ours and others'), sleep/wake history, "why didn't my Mac sleep". Sleep Aid charges $25 for this alone.
4. **Amphetamine-class trigger engine, but reliable and readable** — the abandoned leader leaves its users stranded.
5. **Agent-native without lock-in** — "keep awake until this process/PID/command exits", CLI + URL + Shortcuts, optional agent hooks; no telemetry.
6. **Trust & install quality** — notarized, Homebrew cask, one installer, verifying uninstaller.

---

## 6. Decisions for the grilling session

> **Resolved 2026-11-06.** The grilling session settled every branch below. Outcomes are in [`CONTEXT.md`](../../CONTEXT.md) (glossary), [`docs/adr/0001–0006`](../adr/) (decisions) and the v1 spec (GitHub issue #1). The list is kept as the original question set.

These are the branches the grill needs to resolve (roughly in dependency order):

1. **Who is it for?** AI-agent runners (lid-closed, in a bag) vs. general "don't sleep during my download/presentation" users vs. both.
2. **Lid-closed: in or out?** If in — mechanism **B only**, **B with C fallback**, or **C only**?
3. **Distribution:** Developer ID + Homebrew only, App Store edition, or both (App Store = no root; B is grey-zone)?
4. **Privilege model** (only if C is in): `SMAppService` daemon + XPC vs scoped sudoers.
5. **Crash-recovery design:** watchdog LaunchAgent vs root heartbeat; journal/marker; re-apply events; fail-closed rules.
6. **Safety defaults:** battery tiers, thermal thresholds, hot-bag rule, Low Power Mode, AC-only option — which on by default and which configurable?
7. **Session model:** toggle / duration / until-time / until-process / next-lid-close-only — which ship in v1?
8. **Triggers:** none, a short list (app running, AC, battery, display, schedule), or a full rule engine?
9. **Display & presence on lid close:** blank display, brightness-0 "agent screen" mode, lock on open, cursor jiggle (Teams presence) — which, if any?
10. **Integrations:** URL scheme, Shortcuts, CLI, AppleScript, MCP, agent hooks, remote notifications — v1 set?
11. **Transparency:** status panel / history in v1 or later?
12. **Platform floor:** macOS version minimum; Apple Silicon only or Universal?
13. **Tech stack & licence:** SwiftUI menu-bar app; open source or commercial; whether to borrow MIT code (Insomnia/Sleepless are MIT — attribution required).
14. **Non-goals:** fan control, Chrome throttling hacks, hotspot failover, Drive Alive, telemetry…

## 7. Unknowns that need a hands-on test Mac (not this machine)

- Mechanism B as a **standard (non-admin) user**, and on macOS 27 betas.
- Exactly which powerd transitions clear our B flag (AC unplug, display unplug, wake from dark wake) — drives the re-apply event list.
- Whether the B flag is really cleared on reboot (inferred from it living in kernel memory).
- Low-battery / thermal emergency sleep actually firing while B is set (source says yes).
- `pmset displaysleepnow` privilege requirement; private DisplayServices brightness API stability.
- Lid-angle sensor access (Clamshell's ⌥-close gesture) and its permission prompts.
