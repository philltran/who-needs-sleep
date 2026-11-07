# Competitive research: LidRun (lidrun.com)

> Researched 2026-11-06. Sources: lidrun.com (home, pricing, download, changelog, safety, privacy, about, guide/install, upgrade, FAQ JSON-LD, blog posts), `appcast.xml`, GitHub `aibrickai/lidrun` (marketing repo only, no source code), Product Hunt, SaaSHub. **I also inspected v1.2.31 statically** (DMG downloaded from `lidrun.com/download/LidRun.dmg`, SHA-256 `36872a28…c6c5ed49` matches the published checksum, mounted read-only, never launched).
> Evidence tags: **[BIN]** = from the shipped binary or bundle (strings, imports, plists, codesign). **[WEB]** = the vendor's own site, docs or blog. **[3P]** = third-party sources. **[INF]** = my inference.

---

## 1. Identity

| Item | Value | Evidence |
|---|---|---|
| Vendor | LidRun, "a product by BrickAI" (Singapore-based AI lab), built by "Henry AGI". The code-signing identity is **Developer ID Application: Thanh Le (2CNFB8Z8RA)**. Sister product: Mxterm (a terminal app). | [WEB] about page, [BIN] `codesign -dvvv` |
| Bundle ID | `com.lidrun.app`; helper `com.lidrun.app.helper` | [BIN] Info.plist |
| Version | 1.2.31 (build 256), released 2026-10-23. Embedded helper is 1.1.41 (build 179). | [BIN] [WEB] download page / appcast |
| Cadence | The site claims 105 releases since 2026-04-01. Several builds often ship on the same day. | [WEB] |
| Price model | Freemium with one-time payments and no subscription. **Free** $0. **Pro** $9.90 for 1 Mac (launch price, struck through from $19), $14.90 for 2, $19.90 for 3. **Startup** $59.90 for 10 Macs. **Pro+** is a $4.50 upgrade from Pro that adds fan control ("Smart Cooling"); it is not on the pricing page and is only reachable from `/upgrade` and in-app. Refund window is 14 days. Merchant of record is Polar. Redeem codes are supported. | [WEB] pricing, upgrade, privacy |
| Free trial of paid features | A limited number of **free Closed-Lid runs** (`closedLidFreeRunsAllowance`) and **free fan boosts** (`fanFreeRunsAllowance`), shown as "Closed-Lid: %d free runs left". | [BIN] |
| Distribution | Direct DMG (6.1 MB), Homebrew cask `aibrickai/lidrun/lidrun`, and GitHub Releases. **Not on the Mac App Store.** Their stated reason: "pmset toggle needs admin authorization and is not sandbox-safe". | [WEB] FAQ JSON-LD, GitHub README |
| Min macOS | 13.0 (Ventura) (`LSMinimumSystemVersion`) | [BIN] |
| Arch | Universal (x86_64 + arm64), for both the app and the helper | [BIN] `file` |
| Toolchain | Built with Xcode 27 against the macOS 27 SDK. Swift, SwiftUI and AppKit. Agent app (`LSUIElement=1`, menu bar only). | [BIN] |
| Signing | Developer ID, Hardened Runtime (`flags=0x10000(runtime)`), notarized with the ticket stapled. `spctl` reports "accepted, Notarized Developer ID". | [BIN] |
| Sandbox | **Not sandboxed**: the only entitlement is `com.apple.security.app-sandbox = false`. | [BIN] |
| Updates | Sparkle 2.9.3 with an EdDSA key. Feed is `https://lidrun.com/appcast.xml`, with `SUAutomaticallyUpdate=1` and `SUEnableAutomaticChecks=1`. Updates are **deferred while Closed-Lid or a job is running**, and Closed-Lid is re-armed after an update installs. | [BIN] [WEB] changelog |
| Localization | 15 locales: de, es, fr, id, ja, ko, nl, pl, pt-BR, th, tr, vi, zh-Hans, zh-Hant, en. Most UI strings are inline in SwiftUI; `.strings` only covers the helper and shortcut UI. | [BIN] |
| Open source? | No. The GitHub repo `aibrickai/lidrun` (17 stars, created 2026-07-19) holds only a README, marketing docs, assets and the Homebrew tap. | [3P] `gh api` |

---

## 2. Feature inventory

| Feature | What it does | Why (user problem) | How (mechanism + evidence) |
|---|---|---|---|
| **Keep Awake** (Free) | Manual toggle that prevents idle sleep with the lid open. It can optionally prevent display sleep too ("Also Prevent Display Sleep"). | Long jobs die when the Mac idles to sleep. | `IOPMAssertionCreateWithName` with `PreventUserIdleSystemSleep`, plus optional `PreventUserIdleDisplaySleep` / `NoDisplaySleepAssertion` (`PowerAssertionManager`). Log strings include "Failed to create system-sleep assertion". [BIN] |
| **Timer** (Free) | Caps a session at 30 minutes to 8 hours, then auto-releases. | Users forget to turn keep-awake off. | `_timerExpiresAt`, `lidrun timer <seconds>`. [BIN] [WEB] |
| **Only When Charging** (Free) | Holds the Mac awake only while it is on AC power. | Avoids draining the battery. | `IOPSCopyPowerSourcesInfo` and `IOPSNotificationCreateRunLoopSource`. UI string: "Charging Only: waiting for AC power before keeping awake." [BIN] |
| **Closed-Lid Mode** (Pro; limited free runs) | Keeps the Mac running with the lid shut, on battery, with **no external display**. | The core problem: an AI agent, build or model run is killed when you close the lid to leave. | `pmset -a disablesleep 1`, set as root through either the privileged helper or an AppleScript admin prompt. It is always paired with `disablesleep 0` on stop, quit, and next launch (crash-guard). See §3. [BIN] [WEB] blog `clamshell-mode-on-mac` |
| **Closed-Lid hotkey** | ⌥L toggles Closed-Lid globally. | Arm it in one keystroke while closing the lid. | Carbon `RegisterEventHotKey` / `InstallEventHandler` (`GlobalHotKey`), so no Accessibility permission is needed. Shortcuts can be re-recorded (`ShortcutRecorder`). [BIN] |
| **Caps Lock as the Closed-Lid switch** (opt-in) | Caps Lock toggles Closed-Lid instead of typing capitals, including on external keyboards. | A big, easy key that is unused on a shut-lid Mac. | `IOHIDGetModifierLockState` / `IOHIDSetModifierLockState` (`CapsLockWatcher`) reset the lock state and LED. Marketed as "needs no extra permissions". [BIN] [WEB] changelog 1.2.3 |
| **Auto Mode / Auto-Watch** (Pro) | Holds the Mac awake only while a known workload runs, then releases it. A known agent counts as active even at 0% CPU. | Avoids a blind wake lock while staying awake exactly as long as needed. | Polls the process table with `proc_listallpids`, `proc_pidpath`, `proc_name`, `proc_pid_rusage` for CPU, and `sysctl` (KERN_PROCARGS2, for command lines). Node-based CLIs are matched by **path inside `node_modules`**: `@anthropic-ai/claude-code`, `@openai/codex`, `@google/gemini-cli`, `@github/copilot`, `@sourcegraph/amp`, `@qwen-code`, `opencode-ai`, `cline`, `@kilocode/cli`, `@augmentcode/auggie`, `@charmland/crush`, `codebuff`, `openclaw`, `@xai-official/grok`, and others. About 90 built-in names cover Cursor, Windsurf, Docker/Podman, Ollama, LM Studio, llama.cpp, torchrun, xcodebuild, cargo, gradle, ffmpeg, HandBrake, Blender, Resolve and FCP. Options: `useCpuDetection`/`cpuThresholdPercent` ("Only keep awake when the task is actually busy") and `idleHoldoffSeconds` ("smooths over brief pauses (ollama between tokens)"). VS Code is an opt-in chip because extensions have no process of their own. [BIN] [WEB] changelog |
| **Custom watch patterns** | Users add a program (e.g. blender, vllm). A dotted pattern matches inside interpreter command lines (`train.py`). | Cover workloads outside the built-in list. | `lidrun watch <pattern>`. Patterns that are too short or generic are refused ("would match too many processes"), with a 3-character minimum. [BIN] |
| **Agent Continuity / stuck-agent detection** | Shows which agents are running and for how long. Alerts when an agent has been quiet for 20+ minutes, and releases the hold after 30 minutes idle. | An agent waiting on a permission prompt would otherwise hold the Mac awake forever. | Strings: "%@ has been quiet for 20+ minutes", "will release the hold after 30 minutes idle". The alert is only sent when the user is away. [BIN] [WEB] changelog 1.2.2 |
| **Scheduled-agent pre-wake** | Wakes or holds the Mac before a locally scheduled agent task is due (OpenClaw, Hermes Agent). | Cron-like agent jobs that fire while the Mac is asleep. | Reads `~/.openclaw` (incl. `state/openclaw.sqlite`) and `~/.hermes` schedule metadata (`AgentScheduleDetector`, `agentPreRunMinutes`). The helper calls `IOPMSchedulePowerEvent` with id prefix `com.lidrun.app.agentwake.` (`scheduleWakeAtUnix:id:`, `cancelWakeWithId:`, `listWakesWithReply:`). Caveat string: "LidRun cannot wake your Mac if it has already entered deep sleep." [BIN] |
| **Run Command** (Pro) and **CLI wrapper** | Runs a command in the GUI or with `lidrun -- python train.py`. The Mac stays awake until the command exits, then can sleep. | caffeinate-style scoping with logging and notifications. | `CommandRunner` (`NSTask`) and `CLIPowerAssertion`. The `~/.local/bin/lidrun` shell shim `exec`s the app binary in CLI mode. The wrapper is self-contained (it holds its own assertion); other subcommands talk to the running app over a **local Unix socket** (`IPCServer`). [BIN] |
| **CLI subcommands** | `status [--json]`, `start`, `stop`, `timer N`, `autowatch on/off`, `watch`/`unwatch`/`patterns`, `sleep [--force]`, `notify "<title>" "<body>"`, `fan <off/auto/boost/high/max>` (Pro+). | Scripting and agent control. | Embedded usage text. [BIN] |
| **AI-agent skill install** | Writes a `SKILL.md` to `~/.claude/skills/lidrun` and `~/.agents/skills/lidrun` so Claude Code or Codex can call `lidrun`. | Lets the agent itself keep the Mac awake or sleep it when finished. | The full skill text is embedded. Guardrails are aimed at agents: `lidrun sleep` is **refused if a display is lit or there was user input N seconds ago, even with `--force`**. `--force` only overrides "tracked work still running". Agent-issued notifications are capped at 5 per 10 minutes, and every agent action is logged with the agent's name. [BIN] [WEB] changelog 1.2.19/1.2.21 |
| **Smart Rules** (Pro) | IF/THEN rules with built-in presets plus custom rules. | Automation beyond Auto Mode. | Conditions decoded from Codable types: `ProcessRunning`, `NoMatchingWorkloadFor`, `BatteryBelow`/`BatteryAbove`, `OnACPower`/`OnBatteryPower`, `LidClosed`, `TemperatureAbove`, `TimeWindow`. Actions: `StartKeepAwake`/`StopKeepAwake`, `StartClamshell`/`StopClamshell`, `SleepMac`, `SetCoolingPreset`, `Notify`, `AppendActivityLog`. Presets include "Temperature > 90 → max fans" (a safety rule that overrides user choice). [BIN] |
| **Auto-sleep when no work** | On battery, when offline or unattended with no tracked task for N minutes, asks the Mac to sleep. | Avoids an awake but useless Mac draining in a bag. | `autoSleepNoWork*`, `autoSleepOffline*` (via `NWPathMonitor`, Network framework), and `unattendedIdleGuard`, using `CGEventSourceSecondsSinceLastEventType`. [BIN] |
| **Awake Radar ("Why is my Mac awake?")** | Lists **every** process holding a sleep assertion, not just LidRun's. Detects when another app has set `disablesleep` and offers a restore. Can pause other apps' holds during a forced sleep. | Users can't tell why the Mac won't sleep. | `IOPMCopyAssertionsByProcess`, `pmset -g`, `sleepDisabledOrphaned`. Strings: "An app has fully disabled sleep", "LidRun can only release its own wake lock". [BIN] |
| **Why Awake / Why Stopped + Activity Log** | Timestamped log of every keep-awake decision and safety intervention, newest first. | Trust: know why the Mac slept or stayed up while you were away. | `ActivityLog`, `SafetyLog`, and `libsqlite3` (local SQLite). [BIN] [WEB] |
| **Welcome-back recap / away briefing** | When the lid closes with work running, sends a plan to the phone. Gives a short recap when the lid reopens, skipped for quick lid flips. | Peace of mind while away. | `welcomeBackMinAwayMinutes`, `notifyAwayEvents`. [BIN] |
| **Notifications and alerts** | Local notifications. Remote push via **Telegram** (shared vendor bot or your own bot), **ntfy**, and **Pushover**. Webhooks for Discord, Slack and custom JSON (`{title, body, event, app}`). Events: agent stuck, battery/thermal critical, auto-sleep, session finished. | Learn about trouble while away from the Mac. | `UserNotifications`, `URLSession`, `api.telegram.org`, `api.pushover.net`. Critical safety pushes bypass the notification-level setting. [BIN] |
| **Dashboard / Weekly report** | Hours the AI worked this week, "workstation score", and a shareable card ("My AI worked %.0f hours this week"). | Engagement and virality. | [BIN] [WEB] |
| **System Health** | Top CPU/RAM/GPU processes. Finds **orphaned runaway processes** (parent gone, still burning CPU) and can end them with one click (SIGTERM). | Throttling and heat caused by leftover processes. | `host_statistics64`, `proc_*`, `kill`. [BIN] [WEB] changelog |
| **Power Saver** | Dims the display and keyboard backlight while keeping the Mac awake on battery with the lid open, and restores them on stop. | Battery life during lid-open sessions. | **Private APIs**: `DisplayServicesGetBrightness`/`SetBrightness` and CoreBrightness `KeyboardBrightnessClient`. Labelled "best-effort". [BIN] |
| **Smart Cooling / fan control** (Pro+, $4.50; limited free tries) | Fan modes Off, Automatic (temperature-driven ramp), Boost 50%, High 70%, Max 100%. Ramps over seconds. A safety rule can max the fans at critical temperatures. | Hot closed-lid runs. | The helper writes **SMC** directly over `IOServiceOpen("AppleSMC")` + `IOConnectCallStructMethod` (`kSMCCmdWriteBytes`, the `Ftst` unlock, per-fan mode keys). It uses a **fan lease and a watchdog** that restore firmware auto control on missed heartbeats. It detects conflicts with Macs Fan Control and smcFanControl. Writes are gated server-side by `https://lidrun.com/api/app/fan-policy` (per-chip rollout and kill switch). Some arches are "probe-only", with an env override `LIDRUN_FAN_FORCE_ACTUATE`. [BIN] |
| **Shortcuts (App Intents)** | Toggle AI Workload Mode, Get Status, Open Dashboard, Start/Stop Keep Awake. | Automation via Shortcuts. | `Metadata.appintents/extract.actionsdata`. [BIN] |
| **Licensing** | Key format `LIDRUN-XXXX-XXXX-XXXX-XXXX`, a per-Mac seat count, and a seat-release flow. | Monetization. | A signed token is verified offline (Ed25519 per the SaaSHub Q&A, plus the CryptoKit import) and stored in the Keychain with a cache fallback. The machine fingerprint is a hash of the `IOPlatformExpertDevice` identifier. [BIN] [WEB] privacy, [3P] SaaSHub |
| **Telemetry and diagnostics** | Anonymous install ID, version, OS, model and chip, plus usage counts. A minimal safety report on risky events. Manual feedback and diagnostics export. On by default, with an opt-out. | Vendor analytics, and the live counters on the website. | `lidrun.com/api/app/{check,events,diagnostic-feedback}`. [BIN] [WEB] privacy |

---

## 3. Sleep-prevention mechanisms and privilege model

**Two distinct layers**, and the vendor explains this clearly in `blog/clamshell-mode-on-mac`:

1. **Lid open: power assertions.** An IOKit assertion (`PreventUserIdleSystemSleep`, optionally `PreventUserIdleDisplaySleep`) is used for Keep Awake, Timer, Charging-only, Auto Mode and the CLI wrapper. No privileges are needed. The vendor states correctly that this **cannot** stop the lid-close (clamshell) sleep when no external display is attached.
2. **Lid closed with no display, on battery: `pmset -a disablesleep 1`.** This global, persistent SleepDisabled flag is the only lever they use. [BIN] strings: `/usr/bin/pmset -a disablesleep `, "pmset disablesleep set to %{public}s", "pmset disablesleep %s via helper". Two root paths:
   - **Without the helper**, they use `NSAppleScript` `do shell script "…" with administrator privileges`, which shows an **admin password prompt on every toggle**. [BIN] strings: `" with administrator privileges`, "Closed-Lid mode stops asking for your admin password every single time."
   - **With the helper**, an `SMAppService` LaunchDaemon (`Contents/Library/LaunchDaemons/com.lidrun.app.helper.plist`: `BundleProgram=Contents/Library/HelperTools/LidRunHelper`, `MachServices=com.lidrun.app.helper`, `AssociatedBundleIdentifiers=[com.lidrun.app]`) is approved once in **System Settings → Login Items & Extensions**. The helper runs as root, exposes an `NSXPCListener`, and runs `pmset` itself via `NSTask` (it contains the strings `disablesleep` and `sleepnow`).
     - XPC methods: `setDisableSleep:`, `forceSleepWithReply:`, `heartbeatWithReply:`, `safeResetWithReply:`, `scheduleWakeAtUnix:id:`, `cancelWakeWithId:`, `listWakes`, `prepareUninstall`, `restartForUpdate`, `protocolVersion`/`version`, and the fan methods.
     - **Client validation:** `SecCodeCopyGuestWithAttributes(kSecGuestAttributeAudit)` plus `SecCodeCheckValidity` against `anchor apple generic and certificate leaf[subject.OU] = "2CNFB8Z8RA" and identifier "com.lidrun.app"`. It logs "rejected untrusted XPC client pid=%d".
     - **Helper watchdog:** "watchdog: no heartbeat" leads to "restoring safe state", so if the app crashes or is killed, the root helper puts sleep back (and fans to auto) on its own [INF from strings]. The app nags the user to enable the helper: "Tip: turn on the LidRun helper … so the Mac can auto-restore sleep if LidRun ever quits unexpectedly."
     - **Versioning and repair:** there is a helper protocol version, "Helper needs updating", a "Repair helper" action, and "re-linking helper without dropping approval". After updates macOS may ask the user to re-approve.
3. **Forced sleep** (safety, `lidrun sleep`, rules): the app clears `disablesleep` first, then runs `pmset sleepnow` through the helper. Without the helper it falls back to System Events or other routes (`helper-pmset-and-system-events-failed`). The binary admits the gap: *"LidRun can't force sleep with the lid shut. Turn on the LidRun helper in Settings for safe away runs."* and *"If macOS needs administrator approval while you're away, that may not complete until a privileged helper is available."*
4. **Crash-guard and reconciliation:**
   - At launch: "Crash-guard recovering leftover closed-lid state at launch", "Stale crash-guard state found (pid %d)", `leftover-disablesleep`, `emergency-clear-disablesleep`.
   - Desync detection: "Closed-Lid desync (clamshellActive but disablesleep=0)".
   - "helper setDisableSleep didn't take effect (ack without apply?)": they read state back after writing.
   - Manual escape hatch shown to users: `sudo pmset -a disablesleep 0`.
5. **Lid and presence sensing:**
   - `AppleClamshellState` read from `IOPMrootDomain` (`IORegistryEntryCreateCFProperty`).
   - `CGDisplayIsBuiltin` / `CGDisplayIsAsleep` ("a Mac nobody is looking at").
   - `CGEventSourceSecondsSinceLastEventType` for unattended or idle state.
   - `NSWorkspaceWillSleep`/`DidWake` notifications.
   - "Your Mac woke itself up %d times in the last 15 minutes" (wake-storm detection).
   - Changelog 1.2.19: *"Auto Mode no longer keeps the Mac awake during a background maintenance wake with the lid shut."* This handles the DarkWake trap: an assertion taken during a dark wake can keep a bagged Mac running.

Overall privilege model: the app is not sandboxed and runs as the user. A single root LaunchDaemon (SMAppService, macOS 13+) handles power and SMC fan control. The fallback is per-action AppleScript admin auth. There is no kext and no SMJobBless.

---

## 4. Triggers and automation

- **Manual:** menu toggles, ⌥L, Caps Lock, menu shortcuts (⌘A Auto, ⌘S Keep Awake, ⌘X Stop, ⌘I Status, ⌘N Notifications), App Intents / Shortcuts.
- **Process-driven (Auto Mode):** built-in agent and dev-tool list, user patterns, VS Code opt-in, CPU-busy option with hold-off, auto-release when work ends ("All watched tasks finished → let the Mac sleep").
- **Command-scoped:** Run Command in the GUI, `lidrun -- <cmd>`.
- **Schedule-driven:** OpenClaw and Hermes agent schedules lead to a pre-run hold or a scheduled wake (`IOPMSchedulePowerEvent`).
- **Smart Rules:** process, no-workload-for-N, battery thresholds, AC/battery, lid closed, temperature, time window → keep-awake, closed-lid, sleep, cooling, notify, log.
- **Closed-Lid session options:** fixed duration ("How long should Closed-Lid stay on?") or **"sleep when done"** (`closedLidSmartSleep`, `closedLidIdleMinutes`), plus "Apply auto-sleep to Closed-Lid Mode".
- **Agent-driven:** coding agents call the `lidrun` CLI through the installed skill.
- **Resume:** "LidRun resumed your keep-awake session from last time"; Closed-Lid is re-armed after an auto-update.

---

## 5. Safety features

| Safety net | Detail | Evidence |
|---|---|---|
| **Low-battery auto-stop** | Releases the hold below a threshold. Default 20%, adjustable 15–50% in steps of 5. On by default and free. | [WEB] blog `macbook-auto-sleep-low-battery` |
| **Low-battery warning** | Default 15%, once per discharge cycle. The custom level is Pro. There is also an early-warning threshold. | [WEB] [BIN] `warnBatteryThreshold`, `warnEarlyBatteryThreshold` |
| **Survival auto-sleep floor** | Default 4% (Pro can raise it to 8%). **Actively requests sleep**, overriding Closed-Lid and its own assertion. Always on, even when the other settings are off. Hardcoded backstop. Marketed as "low-battery rescues" (3,544 claimed). | [WEB] [BIN] `forceSleepBatteryThreshold`, `criticalBatteryThreshold` |
| **Thermal watch** | Follows `ProcessInfo.thermalState` (nominal/fair/serious/critical, `NSProcessInfoThermalStateDidChangeNotification`) **and** reads SMC temperature sensors directly ("discovered %ld cluster temp sensors"). Since 1.2.20 it **debounces**: it waits for the signal to hold and checks the real temperature before alarming. Intel false positives from PLimit / power-adapter throttling were fixed: "Capped clocks now only count as heat when the Mac is genuinely warm". | [BIN] [WEB] changelog |
| **Hot-bag detection** | Event IDs `in-bag-serious-release`, `in-bag-critical-sleep`, `in-bag-thermal-critical`, `thermal_serious_clamshell`, `thermal_critical_sustained`. Heuristic: **lid closed + on battery + unattended + thermal pressure**. Serious drops Closed-Lid, critical forces sleep. Message: "Slept for safety: your Mac was closed, on battery, unattended, and showing thermal pressure." There is an opt-in "Tolerate more heat before sleeping" (`closedLidExtraHeatTolerance`, 1.2.30) that delays action only in the warm-not-dangerous band. | [BIN] |
| **No forced sleep while in use** | Thermal or agent-requested sleep is never forced while the lid is open and the user is active ("LidRun won't let your Mac sleep while you're using it with the lid open"). | [BIN] |
| **Pre-sleep warning** | Warns before a safety sleep, giving the reason and the readings. | [WEB] changelog 1.2.0 |
| **Auto-revert of `disablesleep`** | Reverted on stop, quit, next launch, and by the helper watchdog when heartbeats stop. Desync detection and read-back. "Safe reset" button. | [BIN] [WEB] |
| **Auto-release** | Timer expiry, work done, no work for N minutes on battery, offline and idle, unattended and idle. | [BIN] |
| **Stuck-agent cap** | Releases after 30 minutes of agent idle. | [BIN] |
| **Fan safety** | Lease plus watchdog revert to firmware auto, verified "fans returned to Auto", server kill switch, conflict detection with other fan apps, ramped changes. | [BIN] |
| **First-run Closed-Lid briefing** | A safety sheet is shown once ("The first time still asks, so the safety notes get read once"). There is a "Don't ask again" option, but the user is still warned if hot. | [BIN] [WEB] |
| **Honest copy** | "Guardrails, not guarantees." They state plainly that they cannot control fans on Apple Silicon. | [WEB] safety page |

---

## 6. UI/UX

- **Menu-bar-only** app (no Dock icon) with a custom borderless panel (`MenuPanelWindowController`, `BorderlessPanel`) rather than an `NSMenu`. Light, Dark and Auto appearance.
  - The header shows live readouts: battery %, temperature °C, CPU %, fan RPM, cooling mode.
  - Rows: Auto Mode (⌘A) with an Agent Continuity line ("Claude ×2 · Cursor (idle) · 12m"), Keep Awake (⌘S), Only When Charging, Timer, Closed-Lid Mode (⌥L), Cooling, Stop (⌘X), Status (⌘I), Tasks & Reports, Notifications & Alerts (⌘N), Settings (⌘,).
- **Status window:** a process table (Process / PID / CPU / Status: Watching, Idle, Background) plus tabs for Status, Tasks & Reports, Notifications and Settings.
- **Windows:** Awake Radar, Rules, Closed-Lid configuration, Dashboard and Weekly Report (shareable card), System Health with an Activity Monitor link.
- **Onboarding:** safety guardrails → notifications → launch at login → Auto-Watch. There is a "Show Welcome & Setup Guide" action.
- **Upsell surfaces:** free-run counters, locked Smart Rules, webhooks and weekly report, Pro and Pro+ upgrade prompts.
- **UX polish visible in the changelog:**
  - The panel opens on the current Space and over full-screen apps.
  - The icon returns if it is dragged off the menu bar.
  - Notification de-duplication and cooldowns.
  - The app warns when run from Downloads or the DMG (App Translocation blocks Sparkle updates).

---

## 7a. Ideas worth borrowing

1. **The two-layer model:** an assertion for lid-open use, and `disablesleep` only for the explicit lid-closed mode. It comes with plain-language copy explaining why caffeinate/Amphetamine-style assertions don't survive a lid close.
2. **Root helper watchdog with heartbeat:** the helper restores `disablesleep 0` (and fans to auto) on its own if the app dies. Add crash-guard state on launch, desync detection, and read-back after every write. This is the single most important robustness feature.
3. **SMAppService daemon with audit-token code-requirement checks** on XPC, a protocol version handshake, and a "Repair helper" flow. Fall back to a one-shot admin prompt when the helper isn't approved.
4. **Hot-bag heuristic:** lid closed + battery + unattended + thermal ≥ serious leads to release, and critical leads to forced sleep. **Debounce** thermal state and cross-check with a real temperature reading.
5. **Ignore assertions during DarkWake** with the lid shut, and detect wake storms.
6. **Survival floor that actively sleeps** (not just releasing the hold), separate from the user's auto-stop threshold and always on.
7. **Workload detection by `node_modules` path** for Node-based agent CLIs. Add an "agent counts even at 0% CPU" rule, a stuck-agent timeout (20-minute alert, 30-minute release), and a refusal of over-broad watch patterns.
8. **Awake Radar:** show every assertion holder (`IOPMCopyAssertionsByProcess`) and detect a stray `SleepDisabled` left by other tools.
9. **Agent-facing CLI and skill file**, with safety rules aimed at agents: never sleep a Mac with a lit screen or recent input, even with `--force`, plus rate limits and attributed logging.
10. **Defer auto-updates during active sessions,** and re-arm the mode after an update.
11. **Caps Lock / ⌥L arm-and-close gesture** with no Accessibility permission (Carbon hotkey, IOHID modifier lock).
12. **Away briefing and welcome-back recap.** Push via ntfy, Pushover or Telegram, or a webhook.

## 7b. Weaknesses and complaints

- **No independent reviews found.** Product Hunt has 9 upvotes and 2 five-star reviews (likely friendly), and SaaSHub has 0 reviews. There are no Reddit or HN threads. The website's live counters are self-reported. [3P]
- **Safety depends on the helper.** Without the helper, a safety sleep while away **can fail**, because clearing `disablesleep` needs an admin prompt nobody is there to answer. The app admits this in its own strings, and a crash leaves the global flag set until the next launch. Because the helper is optional, a new user can end up with an unsafe default. [BIN]
- **`disablesleep` is global and persistent** and blocks *every* kind of sleep, including the power button and lid ("not by lid, menu or power button"). If anything goes wrong the user is left with a Mac that cannot sleep. [BIN]
- **Marketing is inconsistent with the binary:**
  - FAQ JSON-LD and the README say lid-closed works by holding "an IOKit power assertion". The blog and binary show it is `pmset disablesleep`.
  - The safety page says LidRun "does not promise to spin your fans" on Apple Silicon, yet a Pro+ SMC fan-write feature ships (rolled out per chip, sometimes probe-only).
  - Pro+ is not on the pricing page.
- **Secret embedded in the bundle:** `Info.plist` contains a plaintext **Telegram Bot API token** (`LidRunTelegramBotToken`) for the shared alerts bot `@Libruntest_bot`. Anyone can extract it and impersonate the bot or read its updates, which may include other users' chat IDs and messages. (The token is deliberately not reproduced here.) [BIN]
- **Private APIs:** DisplayServices and CoreBrightness for brightness, and direct SMC writes (`Ftst` unlock) for fans. These are fragile across macOS releases and contribute to the App Store ineligibility.
- **Telemetry on by default.** It includes the Mac model and, for fan users, temperature and fan data. Opt-out exists. [WEB] privacy
- **High churn:** 105 releases in about 7 months, many reading only "Fixes and reliability improvements". The changelog shows regressions: false "critically hot" sleeps, Intel 62 °C false positives, the menu not appearing, and Keep Awake turning itself back on.
- **Feature sprawl and upsell density:** free-run counters, locked rules and webhooks, Pro vs Pro+, and a "workstation score".
- **Not sandboxed, root daemon:** a larger trust surface for a $10 utility. The XPC check does mitigate this.

---

## 8. Evidence, confidence and unknowns

**High confidence [BIN]:**
- The `pmset -a disablesleep` mechanism, through either the SMAppService root helper or AppleScript admin auth.
- IOPM assertions for lid-open use.
- Helper XPC API and code-signing check.
- SMC fan writes in the helper.
- Process detection lists.
- Rule condition and action types.
- CLI, skill file and Unix socket.
- Sparkle, macOS 13+, universal binary, Hardened Runtime, not sandboxed, notarized.
- Telegram token present.

**Medium confidence:**
- **Default thresholds** (20% auto-stop, 15% warning, 4% floor, 30-minute agent idle release) come from the blog and strings. I did not decompile the defaults.
- **The helper watchdog restoring `disablesleep 0`** is inferred from the strings "watchdog: no heartbeat" and "restoring safe state", which sit next to the fan code. It is certain for fans, likely for sleep.

**Unknowns (needs dynamic testing, which I did not do):**
- Exact poll intervals.
- Heartbeat period.
- Whether `PreventSystemSleep` is ever taken (the string is present, possibly only for Awake Radar classification).
- How "unattended" is scored.
- Behavior on macOS 26/27 with the lid closed on battery. One third-party blog claims `disablesleep` is insufficient on newer Apple Silicon without a display; the page I checked did not actually say that, and LidRun's existence suggests it still works.
- Number of free Closed-Lid runs.
- Which chips get fan actuation.

**Not done:** launching the app, any `pmset` write, any purchase. The DMG was mounted read-only and detached. An inspected copy of the app bundle was kept in a temporary scratch directory, not in this repo.

**Related open-source competitors** listed in LidRun's own README, worth a separate look: modafinil, Lidless, aquarium, cc-caffeine, Awayke, StayAwake, Macchiato, Sleepless, eclam, plus LidAwake and LidLock (Product Hunt).

### Sources
- https://lidrun.com/ (and `/pricing`, `/download`, `/changelog`, `/safety`, `/privacy`, `/about`, `/guide/install`, `/upgrade`, `/appcast.xml`)
- https://lidrun.com/blog/clamshell-mode-on-mac
- https://lidrun.com/blog/macbook-auto-sleep-low-battery
- https://github.com/aibrickai/lidrun
- https://www.producthunt.com/products/lidrun
- https://www.saashub.com/lidrun
