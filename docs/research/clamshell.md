# Competitive research: Clamshell (clamshell.dev)

Researched 2026-11-06. Sources: the website (clamshell.dev, its `/changelog`, `/pricing`, `/2`, `/guides`, and two guide pages), the Setapp listing, Product Hunt via hunted.space, and **static-only** inspection of `~/Downloads/Clamshell.dmg`. The DMG was mounted read-only with `-nobrowse`. No binary was executed and the DMG was detached afterwards.

> TL;DR: Clamshell keeps a MacBook awake with the lid closed **without root**. It opens a user client on `IOPMrootDomain` and calls selector **12 (`kPMSetClamshellSleepState`)** with `IOConnectCallScalarMethod`, which sets the kernel's "clamshell sleep disabled" flag. That is the same in-kernel switch `powerd` uses. Power assertions cover idle sleep and power-source transitions. `pmset displaysleepnow` turns the screen off, or, in "agents can use the screen" mode, DisplayServices sets panel brightness to 0. The kernel flag is **not tied to the process**, so the developer built a large reliability layer around it. That layer includes a pid-file and recovery marker, an `SMAppService` LaunchAgent watchdog that relaunches the app after a crash, retries with visible warnings, re-applying the flag after wake, display, or power events, and thermal and low-battery auto-disarm. The headline UX is the gesture: **hold Option while closing the lid**, detected by reading the Apple lid-angle HID sensor.

---

## 1. Identity

| Item | Value | Evidence |
|---|---|---|
| Product | Clamshell for Mac, "Close the lid. Keep your agents running." | clamshell.dev |
| Vendor | Matyas Rathonyi (solo dev, "a one-person app"). Bundle prefix `com.rathonyi` | `codesign`: `Developer ID Application: Matyas Rathonyi (JFQ7SS546W)`. String "It helps a one-person app know what works." Product Hunt hunter "Matyas" |
| Bundle ID | `com.rathonyi.clamshell` | Info.plist |
| Version inspected | **1.4.24 (build 228)**, signed and timestamped 2026-10-18 | Info.plist, codesign Timestamp, appcast |
| First release | 1.0.0 on 2026-05-29. About 35 releases in about 5 months (very active) | /changelog |
| Upcoming | "Clamshell v2", free upgrade for all licenses, announced for **2026-11-09**. No features disclosed | clamshell.dev/2 |
| Price | **$9.99 one-time for 1 Mac**, **$19.99 for 3 Macs**. 7-day trial with no card. 14-day money-back guarantee. Also in **Setapp** (subscription). Time-limited discounts are shown in-app ("%@ off for a limited time", countdown). | /pricing. Strings `Buy Clamshell · %@ once`, `offerCountdownTimer` |
| Licensing backend | Lemon Squeezy (`clamshell.lemonsqueezy.com`, `LemonSqueezyLicensing`) through a worker at `https://api.clamshell.dev`. Signed entitlement token (CryptoKit plus an embedded base64 public key). Machine fingerprint from `IOPlatformExpertDevice` with a Keychain fallback ID. Trial and license record kept in Keychain plus a file. Online at activation, then offline verification. Seat deactivation in Settings. | strings: `entitlementToken`, `MachineFingerprint`, `ClamshellFallbackMachineID`, `TrialStore: Keychain…`, `activation_limit`, `Deactivate on this Mac` |
| Distribution | **Developer ID, notarized and stapled**, direct download (3.6 MB DMG), Homebrew cask (`brew install --cask clamshell`), Setapp. **Not on the Mac App Store** (and could not be, see sandbox below). | `spctl`: `source=Notarized Developer ID`. `stapler validate` passed. Website |
| Updates | Sparkle 2.9.6, `SUFeedURL=https://clamshell.dev/appcast.xml`, EdDSA key, `SUAutomaticallyUpdate=1` ("Install updates automatically" toggle) | Info.plist, Sparkle Info.plist |
| Min macOS | **14.0 (Sonoma)** | `LSMinimumSystemVersion` |
| Architecture | **arm64 only** (Apple Silicon laptops) | `lipo -info` on both binaries. Appcast requires arm64 |
| Sandbox / entitlements | **Not sandboxed. No entitlements at all.** Hardened runtime is on (`flags=0x10000(runtime)`). | `codesign -d --entitlements` returned empty |
| Agent app | `LSUIElement=1` (menu-bar only, no Dock icon) | Info.plist |
| Localizations | en, de, es, fr, pt-BR (263 keys) | `*.lproj/Localizable.strings` |
| Bundle contents | `MacOS/Clamshell` (1.08 MB main), `MacOS/ClamshellWatchdog` (116 KB helper), `Library/LaunchAgents/com.rathonyi.clamshell.agent.plist`, `Frameworks/Sparkle.framework`, `Metadata.appintents`, onboarding `.mov` clips, 3 lid-close `.mp3` sounds, menu-bar PDFs `clam-active`/`clam-inactive` | `find` on bundle |
| Analytics | Opt-in (consent step in onboarding, withdraw and delete supported) to `api.clamshell.dev/analytics/events`. Tracks trial and purchase funnel plus safety events (`low_battery_disarm`, `thermal_arm_blocked`, `kernel_restore_failed`, …). Post-purchase "How did you find Clamshell?" survey. | strings `analytics/events`, `analytics/withdraw`, event names |

---

## 2. Feature inventory

| Feature | What it does | Why (user problem) | How (mechanism + evidence) |
|---|---|---|---|
| **Lid-closed awake, no external display, no root** | Mac keeps running with the lid shut, on battery or AC | macOS only allows closed-lid use with power, an external display, and a keyboard/mouse. caffeinate and Amphetamine-style assertions do not stop lid sleep. `pmset disablesleep` needs root and is sticky. | `IOServiceOpen(IOPMrootDomain)` then `IOConnectCallScalarMethod(conn, 12, &val, 1, NULL, NULL)`. Selector `0xc` at 7 call sites in disassembly = `kPMSetClamshellSleepState` (xnu `IOPMLibDefs.h`). Log strings "clearing clamshell kernel flag", "launch ABORTED: could not open IOPMrootDomain connection". Site: "no admin rights, sudo, kernel extension, driver, or privileged helper." |
| **Idle-sleep assertion while armed** | Prevents ordinary idle sleep during the session | The lid flag alone does not stop idle sleep | `IOPMAssertionCreateWithName` `PreventUserIdleSystemSleep`, name "Clamshell: keeping Mac awake" |
| **Power-transition protection** | Survives plug and unplug with the lid closed | Lid-closed sessions used to drop when the power source changed (fixed in 1.4.16) | `PreventSystemSleep` assertion "Clamshell: protecting closed-lid power transitions". `IOPSNotificationCreateRunLoopSource`. Log "re-applied clamshell flag after power-source change" |
| **Re-apply flag after system events** | Re-asserts the kernel flag after wake, display sleep, display wake, or power change | The kernel or `powerd` may reset clamshell state across transitions | `NSWorkspaceDidWake`, `ScreensDidSleep`, `ScreensDidWake` notifications. Logs "re-applied clamshell flag after system wake / display sleep / display wake". If re-apply fails, "power re-apply FAILED while armed; disarming to avoid false-armed" |
| **Screen off when lid closes** (default when agent mode is off) | Built-in display sleeps while the system runs | Saves battery and heat, and keeps content private | `NSTask` runs `pmset displaysleepnow` (no root needed). Logs "pmset displaysleepnow completed / failed … twice". Notification "Clamshell could not turn off the screen" |
| **"Let agents use the screen while the lid is closed"** (default ON since 1.4.21) | Display stays logically on, so window server, computer-use, and iOS Simulator keep rendering, but the panel is black | AI "computer use" agents and screenshots fail when the display sleeps | `dlopen` of private `DisplayServices.framework`, `DisplayServicesSetBrightness(builtInID, 0)` with verification, plus a black overlay window ("Solid black background"). A recovery JSON `display-brightness-recovery.json` restores brightness after a crash, and it "refuses to darken" if the marker can't be persisted. Setting copy: "This uses more battery and makes your Mac warmer than turning the display off." |
| **Lock on lid open** | Opening the lid locks the Mac. The display stays dark until the lock is confirmed. | Privacy: the panel was "on" (brightness 0) the whole time | AppleEvent to `com.apple.loginwindow` (`NSAppleEventDescriptor`, `sendEventWithOptions:timeout:error:`) with `/usr/bin/osascript` present (fallback, inferred). Confirms via `CGSessionCopyCurrentDictionary` key `CGSSessionScreenIsLocked`. Fail-safe: "Screen lock could not be confirmed … Lock your Mac manually." |
| **Option + close lid gesture** | Hold Option while closing the lid to arm for that one close. An animated "void" overlay follows the lid. | One-motion arming with no menu trip. Discoverable and delightful. | Reads the **Apple lid-angle sensor** over IOHIDManager: VID `0x05AC`, PID `0x8104`, UsagePage `0x20` (Sensor), Usage `0x8A` (Orientation), with `IOHIDDeviceGetReport` (feature report). Option is read via `CGEventSourceFlagsState`. Classes `LidAngleSensor`, `LidAngleObserver`, `AngleSampleFilter`, `OptionGateFilter`, `LidProgressDriver`. Needs a closing motion and a steady hold (1.4.4). Stall grace: "lid stream stalled mid-close; holding arm". Requires an M2 Air or 2021+ 14/16" MBP. Otherwise "Not supported on this Mac". |
| **Arm for Next Close** (menu) | Arms only for the next close. The session ends when the lid reopens. | Avoids forgetting it's on (accidental bag-heat) | `ArmSessionMode`. Log "one-close session ended on lid open". Changed to next-close-only in 1.4.20 |
| **Right-click menu bar icon to toggle** | Right-click, Ctrl-click, or Option-click on the clam toggles arming | Fastest toggle | Global and local `NSEvent` monitors, `RightClickDeduper`. Setting `armWithRightClick` |
| **Global hotkey ⌃⌥⌘L** | Toggles arming | Keyboard users | Carbon `RegisterEventHotKey`. Warns when another app owns the combo ("Another app is using ⌃⌥⌘L") |
| **Pause for external display, auto re-arm** | If a display is connected, the session goes into a yellow "Paused" state and re-arms when all external displays disconnect | macOS already handles closed-lid use with an external display. Avoids fighting it. | `CGGetOnlineDisplayList` and `CGDisplayIsBuiltin`, `NSApplicationDidChangeScreenParametersNotification`. Strings "Paused for External Display", "Cancel Automatic Re-arm" |
| **Low-battery auto-disarm** | Optional, off by default. Disarms at 5–50% in 5% steps. | Prevents running flat in a bag | `IOPSCopyPowerSourcesInfo` "Current Capacity". Settings `lowBatteryDisarm`, `lowBatteryThreshold`. Also disarms if battery % becomes unavailable twice ("battery telemetry") |
| **Thermal safety (always on)** | Disarms at serious or critical thermal pressure and blocks arming until the Mac cools | Lid closed reduces cooling. Bag use is a heat risk. | `NSProcessInfoThermalStateDidChangeNotification` / `thermalState`. Strings "Clamshell disarmed to let your Mac cool". Website: "serious or critical" |
| **Crash recovery watchdog** | Relaunches the app after a crash or forced kill, then recovers the kernel flag | The kernel flag outlives the process. A crash would leave lid sleep disabled. | `SMAppService.agentServiceWithPlistName` registers the LaunchAgent (`KeepAlive{SuccessfulExit:false}`, `RunAtLoad`, `AssociatedBundleIdentifiers`) running `ClamshellWatchdog`. The watchdog watches a pid file and relaunches on unclean exit, with a crash-loop guard (`maxRelaunches`/`window`, `relaunch-history`). It ignores pid files from before boot. Needs Login Items approval. App launch: "recovering from unclean exit of pid …; clearing clamshell kernel flag". `alarm(5)` around the one-shot clear is a hang guard. |
| **Kernel restore retry plus warning icon** | If disarm can't confirm the flag cleared, the menu shows a warning state and retries with backoff | Users would otherwise unknowingly lose lid sleep | Strings "Lid sleep could not be restored … restarting the Mac always resets this setting", "kernel flag clear failed on primary connection; trying fresh connection", "Retry Now" |
| **External-sleep detection** | Explains when another app or automation slept the Mac while armed | Support load, confusion | Reads `IOPMrootDomain` properties "Last Sleep Reason" and `SleepRequestedByPID`, then `proc_pidpath`. Notification "Clamshell session interrupted" |
| **Single-instance guard** | A second instance exits without touching state | Prevents two processes fighting over the global flag | `flock` on a lock file, pid file. "launch ABORTED: another live Clamshell instance is running" |
| **Lid-close sounds** | Optional Chime, Latch, or Shell sound on close when armed | Audible confirmation that it's armed when you can't see the screen | `close-sound-*.mp3`, `NSSound`. Setting `lidCloseSoundName` (off by default) |
| **Closing animation** | Full-screen animated overlay tracking lid angle during the gesture | Feedback and delight. Signals "armed". | `VoidKit`/`VoidOverlay`, `CADisplayLink`, CAShapeLayer. Setting `playCloseAnimation` |
| **URL scheme** | `clamshell://arm`, `disarm`, `toggle`, `configure?…`, `activate?key=…` | Scripts and AI agents can control it | `CFBundleURLSchemes=clamshell`. Strings `arm/disarm/toggle/configure/activate`. Configure keys: `lowBatteryDisarm`, `lowBatteryThreshold`, `lidCloseArming`, `rightClickArming`, `shortcutArming`, with validation errors (`duplicateKey`, `invalidBoolean`, `invalidThreshold`). `ClamshellAutomationVersion=2` |
| **Shortcuts / Siri / Spotlight** | App Intents: Arm, Disarm, Toggle, Status | Automation without URL hacks | `Metadata.appintents`: `ArmClamshellIntent`, `DisarmClamshellIntent`, `ToggleClamshellIntent`, `ClamshellStatusIntent`, with AppShortcut phrases "Arm ${applicationName}" etc. (`openAppWhenRun: false`) |
| **Open at login** | Starts at login | Always available | `SMAppService.mainAppService` (inferred from selector plus "Open at login" string) |
| **Copy diagnostics** | Copies logs, model, and state to the clipboard. Nothing is sent. | Support | `DiagnosticLog` (`diagnostics.1.log`), `hw.model` via `sysctlbyname`, `NSPasteboard` |
| **Onboarding** | 4-ish step animated walkthrough with video clips: "Hold Option, close the lid", "The screen goes dark", analytics consent, trial or paywall | Teach the non-obvious gesture | `OnboardingFlow`, `clamshell-option.mov`, `clamshell-lidclose.mov`, `clamshell-closed.mov` |
| **Settings window** | Tabs: General, Arming (gesture), License, About. Original or "solid black" appearance. | Configuration | `GeneralPane`, `GesturePane`, `LicensePane`, `AboutPane` view controllers |

---

## 3. Sleep-prevention mechanism(s)

**Primary: the in-kernel clamshell-sleep-disable flag via `RootDomainUserClient`. No root needed.**

1. At launch the app gets `IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))` and calls `IOServiceOpen(…, type 0, &conn)`. If this fails, it aborts launch ("launch ABORTED: could not open IOPMrootDomain connection").
2. To arm, it calls `IOConnectCallScalarMethod(conn, 0xC /* kPMSetClamshellSleepState */, &1, 1, NULL, NULL)`. To disarm, it passes `0`. Disassembly shows `mov w1,#0xc; mov w3,#0x1; mov x4,#0; mov x5,#0` before each of 7 calls. In xnu this maps to `IOPMrootDomain::setClamShellSleepDisable(bool, kClamshellSleepDisablePowerd)`, the same bit `powerd` uses internally. While it is set, `shouldSleepOnClamshellEvent()` returns false and closing the lid does not trigger sleep, **on battery and without an external display**.
3. The flag is kernel state, **not** a per-process assertion, so it survives the app dying. That is why the app has:
   - a pid file plus recovery marker, and a clear on next launch,
   - a `ClamshellWatchdog` LaunchAgent that relaunches the app after an unclean exit,
   - a retry loop with a "fresh connection" fallback and a visible warning icon,
   - copy telling users a reboot always resets it.
4. Supporting assertions: `PreventUserIdleSystemSleep` (idle) and `PreventSystemSleep` (power-transition protection). `PreventSystemSleep` is only honored on AC, which matches its use around plug and unplug.
5. Lid state is observed via `IOServiceAddInterestNotification(IOPMrootDomain, "IOGeneralInterest")` plus the `AppleClamshellState` registry property (`LidObserver`, `LidStateTransitionFilter`).
6. The display is darkened by `pmset displaysleepnow` (default) or brightness 0 plus a black overlay (agent-screen mode).

**Privilege model:** user-level only. There is no privileged helper, no `SMJobBless`, no `AuthorizationExecuteWithPrivileges`, no sudoers rule, and no `pmset disablesleep`. None of these appear in imports or strings. The only helper is a **user LaunchAgent** (watchdog) registered with `SMAppService`, and it needs approval under Login Items. Contrast this with LidAwake, LidRun, Sleepless, and the unrelated OSS `jtc268/clamshell`, which use `pmset disablesleep` (root, a global sticky `SleepDisabled` flag).

**Display guard:** it refuses or pauses arming if any non-built-in display is online, because macOS's own closed-display mode applies then.

---

## 4. Triggers & automation

| Trigger | Present? | Notes |
|---|---|---|
| Menu "Arm for Next Close" | Yes | One-shot, ends on lid open |
| Option + lid-close gesture | Yes | One-shot. Needs the lid-angle sensor. |
| Right-click, Ctrl-click, or Option-click on the menu icon | Yes | Toggle |
| Global hotkey ⌃⌥⌘L | Yes | Not rebindable (fixed combo, inferred from strings) |
| URL scheme `clamshell://` | Yes | arm, disarm, toggle, configure (settings), activate (license) |
| App Intents (Shortcuts, Spotlight, Siri) | Yes | Arm, Disarm, Toggle, Status |
| AppleScript dictionary | No `.sdef` found | Callers can use URL or Shortcuts. Bundle IDs `com.apple.Shortcuts`, `ScriptEditor2`, `Automator`, `systemevents` appear in strings, probably for caller identification or allow-listing of automation (inferred). |
| CLI | No | |
| Timers / durations | **No** | No "for 1 hour" or "until time" |
| App / process triggers ("while X runs", "until process exits") | **No** | Explicitly requested by a Product Hunt commenter: "arm it until a given process exits". The vendor's own guide says it "doesn't detect agents … or end sessions when a task finishes." It has a Claude Code hooks guide that uses the URL scheme instead. |
| Power / battery triggers | Only the low-battery **disarm** | No "arm when on AC" |
| Display triggers | Auto-pause and re-arm around external displays | |
| Wi‑Fi / location / schedule | No | No CoreWLAN or calendar |

---

## 5. Safety features

- **Thermal:** always on. At serious or critical `ProcessInfo.thermalState` it disarms while armed and blocks new arming. There are notifications for both cases.
- **Low battery:** optional 5–50% disarm. It disarms "as a precaution" if battery % telemetry is missing twice in a row. A low battery during a paused session cancels auto re-arm.
- **Revert on quit:** a clean termination clears the flag and confirms it. On failure, a pid recovery marker is intentionally preserved for the next launch. `NSSupportsSuddenTermination=0` and `NSSupportsAutomaticTermination=0`. SIGTERM is handled ("termination signal received; quitting cleanly").
- **Revert on crash:** the watchdog relaunches the app, and the relaunched app clears the flag. A crash-loop guard stops relaunching after repeated crashes. If Login Items approval is missing, it warns "Crash recovery is not active".
- **Fail closed:** if the flag can't be re-applied after a power or wake event, it disarms rather than showing a false "armed" state. If display topology is unknown, it does not arm. If lid or power monitoring is unavailable, it does not arm.
- **Brightness recovery file:** written before darkening and restored at next launch if needed.
- **Logout hazard mitigation:** if a closed-lid agent-screen session ended in a logout or signal, it auto-switches to display-off mode and notifies the user (1.4.21).
- **Privacy:** lock on lid open, and the display stays black until the lock is confirmed.
- **External sleep explanation:** reports which PID requested sleep.

---

## 6. UI/UX

- Menu-bar-only app (clam glyph: `clam-inactive.pdf`, `clam-active.pdf`). The icon is tinted blue when armed, yellow when paused for a display, and shows a warning state when restore is pending. The armed row appears in the menu only while armed. The menu shows a trial countdown ("Trial: %d days left") and Buy items.
- Menu items (from strings): Arm for Next Close / Armed for Next Close, Paused for External Display / Cancel Automatic Re-arm, Lid sleep restoration pending / Retry Now, Settings…, Buy Clamshell…, Quit Clamshell.
- Settings (General): Open at login, Play lid-close sound (Chime, Latch, Shell), Disarm on low battery plus threshold slider, Let agents use the screen while the lid is closed, Solid black background (appearance), Install updates automatically, Analytics, Copy diagnostics for support. Settings (Arming): Option + close lid, Right-click menu bar icon, Keyboard shortcut ⌃⌥⌘L, Play the closing animation. Settings (License, About).
- Notifications (UserNotifications) for every safety and failure event, each with a specific, actionable message. These are some of the best-written error strings in the category.
- Onboarding with looping video clips and a "Clamshell lives up here" pointer to the menu bar. A popover warning appears for an external display, with "Don't show again".
- Accessibility announcements (`NSAccessibilityAnnouncementRequestedNotification`) on state changes.
- Monetization UI: paywall step, trial-expiry notifications at 3 days, 1 day, and ended, discount countdown, post-purchase survey.

---

## 7. Ideas worth borrowing, and weaknesses or complaints

**Borrow:**
1. **The no-root kernel-flag path** (`IOPMrootDomain` selector 12) is the core differentiator. Pair it with a robust "flag is global, so treat it like a resource" lifecycle: pid file, launch recovery, a watchdog LaunchAgent via `SMAppService`, and retry plus a visible warning.
2. **Fail-closed design:** disarm when you can't verify. Never show "armed" falsely.
3. **External-display pause and auto re-arm** instead of an error.
4. **Option + close-lid gesture** via the lid-angle HID sensor (0x05AC/0x8104). Memorable, but hardware-limited.
5. **One-shot "next close" arming** by default, so users don't forget it's on.
6. **Agent-screen mode:** brightness 0 plus a black overlay instead of display sleep, so computer-use and Simulator keep working, then lock on open.
7. **Safety telemetry gaps treated as unsafe:** battery % unavailable twice leads to disarm.
8. **"Who slept my Mac?"** explanation using `SleepRequestedByPID`.
9. **Automation surface:** URL scheme with a `configure` verb plus App Intents with Status. Agent-friendly, so an agent can arm its own Mac.
10. **Lid-close confirmation sound.** Cheap, useful feedback when the screen is off.

**Weaknesses / complaints / gaps:**
- **No external-display support.** It pauses by design. Setapp review: "one shortcoming is that it cannot operate when using external displays."
- **Heat in bags.** Setapp review: "it can get HOT!" Thermal disarm only kicks in at "serious".
- **No duration timers, no process or app triggers, no "until task finishes".** Explicitly requested on Product Hunt. Our app could own "keep awake until PID or command exits, then sleep".
- **Apple Silicon only, macOS 14+.** The gesture needs an M2 Air or 2021+ MBP. Intel is unsupported.
- **The kernel flag outlives crashes.** Recovery depends on the user approving a Login Item. Without it, a forced kill leaves lid sleep disabled until the next launch or a reboot.
- **Uses private SPI:** the `RootDomainUserClient` selector, private `DisplayServices`, and the lid-angle HID. Any of these could break in a macOS update. Changelog churn on betas (1.4.5–1.4.10) suggests fragility.
- **Agent-screen mode has caused macOS logouts** on some Macs (1.4.21 fix and vendor guide caveat).
- **Fixed hotkey** (⌃⌥⌘L), with no rebinding found.
- **Monetization heavy for a $10 utility:** trial nags, countdown discounts, survey, analytics (opt-in). Online license activation with machine fingerprinting.
- **Not on the App Store and can't be:** unsandboxed, private SPI.
- Little independent review coverage. Community signals are limited to Setapp (96% of 25 ratings) and Product Hunt (91 upvotes, #11, 2026-08-15).

---

## 8. Evidence, confidence & unknowns

**Confirmed (static evidence):**
- Signing, notarization, team ID, arm64-only, macOS 14 minimum, no sandbox or entitlements, Sparkle 2.9.6 and appcast URL (codesign, spctl, stapler, lipo, Info.plists).
- `IOConnectCallScalarMethod` selector `0xC` with 1 scalar input on an `IOPMrootDomain` connection (disassembly plus strings).
- Assertion types and names, `pmset displaysleepnow`, DisplayServices brightness, lid-angle HID IDs, `AppleClamshellState` observation, thermal and power-source APIs (imports plus strings plus immediates).
- The watchdog LaunchAgent plist and its pid-file and crash-loop logic (plist plus watchdog strings).
- The URL verbs and settings keys, and the App Intents list (strings plus `Metadata.appintents`).
- The full UI string set (Localizable.strings keys).

**Inferred (high confidence):**
- Selector 12 = `kPMSetClamshellSleepState` → `setClamShellSleepDisable`. This is based on xnu's `IOPMLibDefs.h` numbering, not a symbol in the binary.
- The lock is via an AppleEvent to loginwindow, with osascript as fallback. The exact event and script were not extracted.
- The exact URL syntax (`clamshell://configure?lowBatteryThreshold=20&…`) is reconstructed from parameter names. Host vs path form was not verified.
- Automation bundle IDs are probably used to identify or allow-list callers.
- The hotkey is not rebindable.

**Unknown / needs dynamic analysis (on a test Mac, not this one):**
- Whether `kPMSetClamshellSleepState` is enforced for non-admin standard users. Check with `ioreg -l -w0 | grep -i clamshell` and `pmset -g` while armed.
- Whether macOS resets the flag on wake or display changes (the app's re-apply logic suggests yes).
- Real battery drain and thermal behavior lid-closed. Thermal threshold timing.
- The exact parameters of the AppleEvent lock, and the black-overlay window level.
- Runtime network calls (license revalidation cadence, analytics payloads).
- What v2 (2026-11-09) adds.

**Sources:** https://clamshell.dev/ · https://clamshell.dev/changelog · https://clamshell.dev/pricing · https://clamshell.dev/2 · https://clamshell.dev/guides · https://clamshell.dev/guides/how-keep-awake-apps-work-lid-closed · https://clamshell.dev/guides/agents-use-screen-lid-closed · https://clamshell.dev/appcast.xml · https://setapp.com/apps/clamshell · https://hunted.space/product/clamshell · (unrelated namesake) https://github.com/jtc268/clamshell
