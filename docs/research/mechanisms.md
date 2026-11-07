# macOS keep-awake mechanisms: a primer

Last researched: 2026-11-06. Verified against the macOS 15.5 SDK headers on this machine (macOS 15.7.4, Apple Silicon), Apple open source (`PowerManagement-1846.120.8.0.1`, `IOKitUser-100231.120.3`, `xnu-12377.121.6`), and the local `man caffeinate` / `man pmset`.

Companion file: [landscape.md](./landscape.md).

> **Bottom line**
> 1. Public **IOPM assertions** prevent *idle* sleep (system and/or display). They do **not** prevent lid-close sleep, Apple-menu sleep, low-battery sleep or thermal-emergency sleep, and they have no effect in Dark Wake. They need no privileges, work inside the App Sandbox, and are released automatically when the owning process dies.
> 2. The kernel lets a closed lid keep the Mac awake in only three cases:
>    - **Clamshell mode**: an external display is attached *and* AC power is connected.
>    - **A private-entitlement assertion** (`com.apple.private.iokit.assertonlidclose`), which only Apple binaries can hold.
>    - **`SleepDisabled`** (`pmset disablesleep 1`), which needs **root**.
> 3. `SleepDisabled` is a global kill switch, not a polite request. It **persists across crashes and reboots**, blocks Apple-menu Sleep, and according to xnu source it is checked *before* the low-battery and thermal-emergency exceptions. While it is on, **the app is the safety system**.

---

## 1. Kinds of sleep (vocabulary)

| Kind | Cause | Stopped by public assertions? | Stopped by `SleepDisabled`? |
|---|---|---|---|
| **Idle system sleep** | Idle timer expires (`pmset sleep N`) | Yes (`PreventUserIdleSystemSleep`, `PreventUserIdleDisplaySleep`, `PreventSystemSleep` on AC) | Yes |
| **Idle display sleep** | Display timer expires (`displaysleep`) | Yes (`PreventUserIdleDisplaySleep`, `UserIsActive`) | No. `SleepDisabled` is about the system, not the display |
| **Demand / software sleep** | Apple menu > Sleep, `pmset sleepnow`, power button | Generally no. Exception: per the header, `IOPMDeclareNetworkClientActivity` on AC "prevents system from idle sleeping and from demand sleeping" for one sleep-timer period | Yes. `privateSleepSystem()` returns `kIOReturnNotPermitted` |
| **Clamshell (lid) sleep** | Lid closed and not in clamshell mode | **No** (private entitlement required) | Yes |
| **Low-battery sleep / hibernate** | Battery at the emergency level | No | **Yes, per xnu** (see §3.3) |
| **Thermal-emergency sleep** | Over-temperature | No | **Yes, per xnu** (see §3.3) |
| **Dark Wake / Power Nap** | Maintenance wake with display off | Header: idle assertions "have no effect if the system is in Dark Wake" | n/a |

---

## 2. IOPM assertions (the public, unprivileged layer)

API: `IOPMAssertionCreateWithName` / `IOPMAssertionCreateWithDescription` / `IOPMAssertionCreateWithProperties` + `IOPMAssertionRelease` (IOKit `pwr_mgt/IOPMLib.h`). The Foundation wrapper is `-[NSProcessInfo beginActivityWithOptions:reason:]`. The CLI wrapper is `/usr/bin/caffeinate`.

### 2.1 Assertion types

| Type (string shown in `pmset -g assertions`) | Constant | What it does | What it does **not** do | `caffeinate` flag |
|---|---|---|---|---|
| `PreventUserIdleSystemSleep` | `kIOPMAssertPreventUserIdleSystemSleep` (alias `kIOPMAssertionTypePreventUserIdleSystemSleep`) | Stops **idle** system sleep. The display may still dim and sleep | Header: "The system may still sleep for lid close, Apple menu, low battery, or other sleep reasons." No effect in Dark Wake | `-i` (default) |
| `PreventUserIdleDisplaySleep` | `kIOPMAssertPreventUserIdleDisplaySleep` | Stops the display dimming or sleeping from idleness, and so also stops idle system sleep | Doesn't light a display that is already off. The display still sleeps on lid close or system sleep. No effect in Dark Wake | `-d` |
| `PreventSystemSleep` | `kIOPMAssertionTypePreventSystemSleep` | Stops system sleep **while on AC power**. Used by Apple daemons (this machine shows `screensharingd` holding it: "Remote user is connected") | The public header marks it "Deprecated in 10.9… not supported", but powerd still implements it (`kPreventSleepType`). It is **ignored on battery** unless the caller sets private `AppliesToLimitedPower`, which needs the `com.apple.private.iokit.assertonbattery` entitlement. It doesn't stop lid sleep for third parties: on arm64, powerd only counts it for clamshell when it carries a private lid modifier | `-s` ("valid only when system is running on AC power") |
| `PreventDiskIdle` | `kIOPMAssertPreventDiskIdle` | Keeps disks from idling | "The system may still sleep while this assertion is active." | `-m` |
| `UserIsActive` | `IOPMAssertionDeclareUserActivity(name, kIOPMUserActiveLocal/Remote, &id)` | Acts like a user touch: **turns the display on** and postpones display sleep "up to the user's display sleep Energy Saver settings". Needs no privileges | Applies only while the lid is open by default. `AppliesOnLidClose` needs the private `com.apple.private.iokit.assertonlidclose` entitlement | `-u` (5 s default timeout) |
| `NetworkClientActive` | `IOPMDeclareNetworkClientActivity` / `kIOPMAssertNetworkClientActive` | Serving remote clients. On AC it prevents idle **and demand** sleep for one sleep-timer period. On battery, idle only. "Keeps the system awake in dark or full wake" | "IOKit power assertions are suggestions and OS X may not honor them under battery, thermal, or user circumstances." | — |
| `NoIdleSleepAssertion` / `NoDisplaySleepAssertion` | `kIOPMAssertionTypeNoIdleSleep` / `…NoDisplaySleep` | Legacy names, **deprecated in 10.7**, still honored (Electron apps hold `NoIdleSleepAssertion` on this machine) | Same limits as the modern equivalents | — |
| `BackgroundTask`, `ApplePushServiceTask`, `ExternalMedia`, `InternalPreventSleep`, `DisplayWake`… | private / system | System use, several entitlement-gated (`com.apple.private.iokit.darkwake-control`, etc.) | Not usable by third parties | — |

**`NSProcessInfo` mapping** (`NSProcessInfo.h`):
- `NSActivityIdleSystemSleepDisabled` is the idle-system assertion.
- `NSActivityIdleDisplaySleepDisabled` is the idle-display assertion.
- `NSActivityUserInitiated` includes `IdleSystemSleepDisabled`.
- `NSActivityUserInitiatedAllowingIdleSystemSleep` excludes it.

### 2.2 Lifetime, timeouts, crash behavior
- **Process exit releases assertions.** powerd installs a `DISPATCH_PROC_EXIT` source and calls `HandleProcessExit()` (PowerManagement `pmconfigd/PMAssertions.c`). An assertion-only app is therefore crash-safe by construction. `caffeinate -w <pid>` uses the same idea for a *different* process, and KeepingYouAwake uses it on itself.
- **Timeouts**: set `kIOPMAssertionTimeoutKey` ("TimeoutSeconds") with action `TimeoutActionTurnOff` (default), `TimeoutActionRelease` or `TimeoutActionLog`. The header suggests timeouts as protection "if your application hangs". `pmset -g assertions` shows `Timeout will fire in N secs Action=…`.
- **Name and details**: `IOPMAssertionCreateWithDescription` takes `Name`, `Details` and `HumanReadableReason`. These show up in `pmset -g assertions` and may be shown to users, so make them descriptive.
- Assertions do **not** persist across reboot.

### 2.3 Verifying
```
pmset -g assertions        # system-wide totals + per-process owners, timeouts
pmset -g assertionslog     # live creation/release log
pmset -g                   # "sleep 0 (sleep prevented by …)" + "SleepDisabled 1|0"
pmset -g log | grep -E "Sleep|Wake|DarkWake"   # history of sleep/wake and reasons
ioreg -r -k AppleClamshellState -d 1 | grep Clamshell
#   AppleClamshellState       = Yes/No   (lid closed?)
#   AppleClamshellCausesSleep = Yes/No   (will closing the lid sleep right now?)
```
`AppleClamshellCausesSleep` is the most direct, unprivileged way to confirm that lid-close prevention is actually in effect. The keys `kAppleClamshellStateKey` / `kAppleClamshellCausesSleepKey` are public in `IOPM.h`, and changes arrive as `kIOPMMessageClamshellStateChange` interest notifications on `IOPMrootDomain`.

---

## 3. Lid-closed ("clamshell") sleep

### 3.1 What the kernel actually checks
From `xnu/iokit/Kernel/IOPMrootDomain.cpp`:

```cpp
bool IOPMrootDomain::shouldSleepOnClamshellClosed(void) {
    if (!clamshellExists) return false;
    return !clamshellDisabled && !(desktopMode && acAdaptorConnected) && !clamshellSleepDisableMask;
}
```

So closing the lid sleeps the Mac unless one of these holds:
- **Clamshell mode**: `desktopMode && acAdaptorConnected`, meaning an external display is attached and AC is present. The kernel gets `kIOPMDisableClamshell` "when an external display appeared".
- **`clamshellSleepDisableMask`**: set by powerd (`setClamshellSleepState()` in `PMAssertions.c`) only when there is a `UserIsActive` / tickle assertion carrying `AppliesOnLidClose`, or, on arm64, a `PreventSystemSleep` assertion carrying the WindowServer hot-plug flag. **Both properties are entitlement-gated** in `callerIsEntitledToAssertion()`:
  - `com.apple.private.iokit.assertonlidclose`
  - the display-service entitlement
- **System sleep disabled entirely** (`SleepDisabled`, §3.2). In that case `privateSleepSystem(kIOPMSleepReasonClamshell)` is refused.

Apple's user-facing requirements for closed-display mode: the Mac "is connected to power and using an external keyboard and mouse" (Apple Support 102501). On Apple silicon laptops you may need to approve the display and accessories once under Privacy & Security (Apple Support 102282). The keyboard/mouse requirement is not in the kernel predicate above. It matters for usability and wake, not for the sleep decision. **On Apple silicon, unplugging AC while in clamshell mode makes `desktopMode && acAdaptorConnected` false, and the Mac sleeps.** Ordinary clamshell users meet this all the time.

History: Fermata 1.0 used `kIOPMAssertionAppliesOnLidClose` with `IOPMAssertionDeclareUserActivity` until Apple "protected [it] with the `com.apple.private.iokit.assertonlidclose` restricted entitlement" in a 10.13 update (Fermata README; rdar://35954315 asked for a public API). Kernel-extension approaches (InsomniaX, NoSleep) are dead on current macOS.

### 3.2 `SleepDisabled` / `pmset disablesleep`
- **What it is.** `pmset -a disablesleep 1` writes the **system-wide** setting `kIOPMSleepDisabledKey` ("SleepDisabled") through `IOPMSetSystemPowerSetting()` (`pmset/pmset.m`). It is not per power source, even though `-a/-b/-c` are accepted. powerd pushes it to `IOPMrootDomain` (`PMActivateSystemPowerSettings()` in `PMSettings.m`), which sets `userDisabledAllSleep`.
- **Undocumented.** `disablesleep` does not appear in `man pmset`. The function `IOPMSetSystemPowerSetting` is private SPI (`IOKitUser/pwr_mgt.subproj/IOPMLibPrivate.h`); Fermata declares it itself in `AppleSPI.h`.
- **Requires root.** "pmset must be run as root in order to modify any settings" (`man pmset`).
- **Readable without root**: `pmset -g` prints `SleepDisabled 0|1`.
- **Persists.** "All changes made through pmset are saved in a persistent preferences file… `/Library/Preferences/SystemConfiguration/com.apple.PowerManagement.plist`" (`man pmset`), and powerd re-applies system settings at startup. **It survives app crashes, logouts and reboots.** The common failure: a keep-awake app crashes with `disablesleep 1` set and the Mac never sleeps again until someone runs `sudo pmset -a disablesleep 0` (Macchiato README).
- **Blocks everything**, including Apple menu > Sleep. `IOPMrootDomain::privateSleepSystem()` returns `kIOReturnNotPermitted` when `checkSystemSleepEnabled()` fails.
- **Apple Silicon status (2026).** Several 2026 apps (Sleepless, Lidless, StayAwake, LidAwake, Macchiato, Capsomnia, Adrafinil) report that it works on Apple Silicon through macOS 26.x. One guide (pasqualepillitteri.it) claims otherwise for "Ventura onwards". StayAwake notes reliability is "highest on power and/or with an external display". **Treat it as working but unsupported SPI-level behavior, and test on every macOS release.**
- **Display.** With the lid closed and sleep disabled, the internal panel is off but the system stays in full wake. Several apps also run `pmset displaysleepnow` on lid close to blank external displays (LidAwake, Hold My Lid). Check whether that particular command needs privileges before relying on it; we did not test it, to avoid changing state on this machine.

### 3.3 `SleepDisabled` overrides emergency sleep (important)
In `IOPMrootDomain::checkSystemSleepAllowed()` (xnu, around line 7666 in `xnu-12377.121.6`), the checks run in this order:

```cpp
if (gSleepDisabledFlag)      { err = kPMConfigPreventSystemSleep; break; }
if (userDisabledAllSleep)    { err = kPMUserDisabledAllSleep;     break; } // 1. user-space sleep kill switch
...
if (lowBatteryCondition || thermalWarningState || thermalEmergencyState) {
    break; // always sleep on low battery or when in thermal warning/emergency state
}
```

The "always sleep on low battery / thermal" exception comes **after** the `userDisabledAllSleep` check. So with `SleepDisabled` set, the kernel **refuses** `privateSleepSystem(kIOPMSleepReasonLowPower)` and `(kIOPMSleepReasonThermalEmergency)`.

*Inference (not tested):*
- What remains is hardware/firmware protection: SMC/PMU thermal shutdown and battery under-voltage cutoff.
- On arm64 there is a power-emergency path that can ask userspace to shut down (`kIOPMMessageRequestSystemShutdown`).

Either way, a `SleepDisabled` app **must** implement its own thermal and battery cutoffs. The better 2026 apps do this (Adrafinil and Lidless thermal cutouts; Hold My Lid and Lidless battery floors).

### 3.4 How apps get root, and the trade-offs

| Approach | How | UX | Security trade-offs | Status |
|---|---|---|---|---|
| **Scoped sudoers rule** | One-time admin install of `/etc/sudoers.d/<app>` with `NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1`, validated with `visudo -c`. App runs `sudo -n pmset …` | No prompts after setup. Recovery works without a password (LidAwake makes it mandatory for that reason) | Small surface *if exact arguments are listed*. A wildcard (`pmset *`) would let any process running as the user change `hibernatefile`, schedules and so on. **Any process running as that user can toggle sleep** (low impact, but it is a heat/battery denial-of-service). The file outlives app deletion unless the uninstaller removes it. Editing sudoers is an admin-level change that some MDM policies flag | Used by StayAwake, LidAwake, Capsomnia, crafter `awake` |
| **`SMAppService.daemon(plistName:)` + XPC** | Ship a LaunchDaemon plist in `Contents/Library/LaunchDaemons` with `BundleProgram`; `register()`; the user approves in System Settings > Login Items. The daemon runs as root and exposes a minimal XPC API (`setSleepDisabled(Bool)`, `status`) | One approval; the helper is removed with the app bundle | The daemon is a root process. You **must** authenticate clients: `NSXPCConnection.setCodeSigningRequirement(_:)` (macOS 13+) or an audit-token code-signing check. Unauthenticated helpers are a classic local privilege-escalation bug class. Keep the API to "set SleepDisabled true/false" with no arbitrary commands. The header says "Apps that contain LaunchDaemons must be notarized" and the daemon "will not be bootstrapped until an admin approves" it. Allows a **watchdog**: the root side can restore sleep if the client stops sending heartbeats (Lidless: 90 s) | macOS 13+; Apple's recommended path (Macchiato, Lidless, Adrafinil-style) |
| **`SMJobBless`** | Legacy privileged-helper install into `/Library/PrivilegedHelperTools` | One admin prompt | Same XPC-auth concerns. The helper is left behind after the app is deleted | `__OSX_DEPRECATED(10.6, 13.0, "Please use SMAppService instead")` |
| **`AuthorizationExecuteWithPrivileges`** | Runs a tool as root after an auth dialog | Prompts often | Deprecated since **10.7** (`Authorization.h`). Known to be abused (path/TOCTOU) | Avoid |
| **AppleScript `do shell script … with administrator privileges`** | Admin prompt for each call | A prompt on every toggle. Can't run unattended crash recovery | No persistent privileged surface (a plus), but it trains users to type their password into prompts | Fine as a fallback "no helper" mode |
| **Kernel extension** | Patch lid handling in the kernel | — | Huge risk; user-approved kext loading; reduced security on Apple Silicon | Dead (InsomniaX, NoSleep) |

### 3.5 App Store / App Sandbox constraints
Mac App Store Review Guideline **2.4.5**:
- (i) apps "must be appropriately sandboxed";
- (ii) apps "cannot install code or resources in shared locations";
- (iii) apps may not run code at login "without consent nor spawn processes that continue to run without consent after a user has quit the app";
- **(v) apps "may not request escalation to root privileges or use setuid attributes."**

Guideline **2.4.2**: apps "should not rapidly drain battery, generate excessive heat… should not encourage placing the device under a mattress or pillow".

Consequences:
- An App Store build can use **public assertions** (sandbox-safe, no entitlement; Lungo, Owly and Theine ship this way) and can spawn `/usr/bin/caffeinate` as a child, since the child inherits the sandbox. KeepingYouAwake ships sandboxed and does exactly this.
- It **cannot** set `SleepDisabled`, install a sudoers rule, or register a root daemon. Lid-closed operation is limited to Apple's clamshell mode. The Lungo FAQ says this explicitly.
- A realistic plan is **two editions**:
  - an App Store "lite" with assertions, triggers and Shortcuts;
  - a Developer ID / notarized build with the `SMAppService` helper for lid-closed use.

  Or ship Developer ID only.

---

## 4. Risks and operational behavior

| Risk | What happens | Mitigation |
|---|---|---|
| **Heat in a bag** | A closed lid reduces cooling, and fanless Airs throttle. With `SleepDisabled`, the kernel won't take thermal-emergency sleep (§3.3). Community reports of "blazing hot in bag" are common (MacRumors, Apple Community). Fermata's README warns it "makes it easier to accidentally toss a running laptop into your bag" | Watch `ProcessInfo.thermalState` and `NSProcessInfoThermalStateDidChangeNotification`; drop `SleepDisabled` at `.serious` or `.critical`. Optionally allow lid-closed only on AC. Detect "lid closed + no external display + on battery" and warn or auto-expire |
| **Battery drain** | Assertions can drain to 0%: the Claude Code `caffeinate -i -t 300` loop drained a laptop to hard shutdown (#21432). `SleepDisabled` also overrides low-battery sleep | Battery floor via `IOPSCopyPowerSourcesInfo` / `IOPSNotificationCreateRunLoopSource` plus `kIOPSNotifyLowBattery`; AC-only option; `NSProcessInfo.isLowPowerModeEnabled` (macOS 12+) |
| **Persistence after crash/reboot** | Assertions die with the process (crash-safe). **`SleepDisabled` persists** across crash and reboot | Root-side watchdog/heartbeat (Lidless); write a recovery marker before enabling and reconcile on launch and login (StayAwake, LidAwake); show a "your Mac can't sleep" warning whenever `SleepDisabled == 1` and we don't own it |
| **Apple-menu Sleep disabled** | With `SleepDisabled`, Apple menu > Sleep and `pmset sleepnow` silently do nothing | Watch `NSWorkspaceWillSleepNotification` (won't fire); offer "Sleep now", which clears the flag and then sleeps |
| **Wi‑Fi / network while "dark"** | In full wake with the lid closed (`SleepDisabled`), networking stays up like a normal awake Mac, so SSH and agents keep working. In **Dark Wake / Power Nap**, idle assertions "have no effect"; network is available only for system maintenance. `tcpkeepalive` and `womp` (Wake for network access) affect reachability *while asleep* | Use full-wake approaches for real work. Optionally take `NetworkClientActive` when serving remote clients. Capsomnia's "keep hotspot connected" probes the gateway, which shows real-world flakiness exists (inferred) |
| **Power Nap** | On Intel, scheduled maintenance wakes. Apple's docs now present the toggle as Intel-only; Apple silicon does equivalent work on efficiency cores (community reports) | Not a keep-awake mechanism. Don't rely on it for user jobs |
| **Display off but awake** | `PreventUserIdleSystemSleep` alone lets the display sleep, so the screen locks if "require password after display off" is set, while jobs keep running. `PreventUserIdleDisplaySleep` keeps it lit (and burns power). `UserIsActive` wakes a sleeping display | Offer "keep screen on" vs "allow screen off" (Lungo, PowerToys, StayAwake). Release display holds when the session locks (PowerToys) |
| **Low battery while awake** | Normal behavior: emergency sleep or hibernate. With `SleepDisabled`, refused (§3.3) | Hard battery floor that clears `SleepDisabled`, *then* sleeps |
| **False lid-close** | Magnets (headphones, speakers) can trip the lid sensor (Fermata README; Apple Support HT203315) | Optional "ignore lid while app X runs" trigger (Fermata) |
| **Clamshell surprise on unplug** | Apple silicon in clamshell sleeps when AC is removed (kernel predicate) | Detect AC loss with the lid closed and either enable the `SleepDisabled` path (if allowed) or notify |
| **Conflicting managers** | Two apps toggling `SleepDisabled` fight over one global bit (LidAwake: "Avoid using another `disablesleep` manager concurrently") | Detect a foreign owner (flag set but not by us) and don't clobber it |

---

## 5. Trigger signals (APIs, permissions, sandbox)

| Signal | API | Permission / entitlement | Sandbox OK? | Notes |
|---|---|---|---|---|
| **Power source, battery %, charging, time remaining** | `IOPSCopyPowerSourcesInfo`, `IOPSCopyPowerSourcesList`, `IOPSGetProvidingPowerSourceType`, `IOPSNotificationCreateRunLoopSource`; notify keys `kIOPSNotifyPowerSource`, `kIOPSNotifyLowBattery` (`IOKit/ps/IOPowerSources.h`) | None | Yes | KeepingYouAwake uses these |
| **Low Power Mode** | `ProcessInfo.isLowPowerModeEnabled`, `NSProcessInfoPowerStateDidChangeNotification` (macOS 12+) | None | Yes | |
| **Thermal state** | `ProcessInfo.thermalState`, `NSProcessInfoThermalStateDidChangeNotification` | None | Yes | Coarse (nominal / fair / serious / critical) but enough for cutoffs. Raw sensors need private SMC/HID access |
| **Lid state** | IORegistry `AppleClamshellState` / `AppleClamshellCausesSleep` on `IOPMrootDomain`; `kIOPMMessageClamshellStateChange` via `IOServiceAddInterestNotification` | None | Likely yes (registry reads); verify in sandbox | Also the best self-check that lid prevention works |
| **System sleep/wake events** | `IORegisterForSystemPower` (`kIOMessageSystemWillSleep`, `CanSystemSleep`); `NSWorkspaceWillSleepNotification`, `DidWake`, `ScreensDidSleep`, `ScreensDidWake` | None | Yes | `IOCancelPowerChange` can veto *idle* sleep only |
| **Displays connected** | `CGDisplayRegisterReconfigurationCallback`, `NSApplication.didChangeScreenParametersNotification`, `NSScreen.screens` | None | Yes | Use to detect clamshell eligibility |
| **Running / frontmost apps** | `NSWorkspace.runningApplications`, `didLaunchApplicationNotification`, `didTerminateApplicationNotification`, `didActivateApplicationNotification` | None | Yes | Fullscreen detection needs window info (`CGWindowListCopyWindowInfo`); window titles need Screen Recording on recent macOS |
| **Other apps' assertions** | `IOPMCopyAssertionsByProcess`, `IOPMCopyAssertionsStatus` (public in `IOPMLib.h`) | None | Likely yes; verify | Enables Fermata's "app is preventing idle sleep" trigger and a "who is keeping me awake" view |
| **Wi‑Fi SSID** | CoreWLAN `CWWiFiClient.shared().interface()?.ssid()` | **Location Services authorization** (`CWInterface.h`: "SSID information is not available unless Location Services is enabled and the user has authorized the calling app"); enforced for the current network since macOS 14 | Yes, with `com.apple.security.personal-information.location` | Forum reports: nil for CLI tools and root daemons, so query from the GUI app or agent. Alternative: match gateway or router MAC without location (weaker) |
| **CPU / process activity** | `host_processor_info`, `proc_pid_rusage`, `libproc` | None for own user's processes | Mostly; restricted for other users' processes | "Stay awake while CPU > X% / process P runs" |
| **Network throughput** | `getifaddrs` byte counters (`if_data`), `NWPathMonitor` for reachability | None | Yes | "Stay awake while downloading > X KB/s" |
| **Downloads** | FSEvents / `DispatchSource` on `~/Downloads` watching `.download`, `.crdownload`, `.part` | Downloads folder access (TCC prompt; sandbox `com.apple.security.files.downloads.read-only`) | Yes, with entitlement | Heuristic |
| **Audio playing** | CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere`; most media apps already hold assertions (see `coreaudiod` in `pmset -g assertions`) | None | Yes | GNOME Caffeine's MPRIS equivalent |
| **Bluetooth devices** | IOBluetooth (`IOBluetoothDevice.pairedDevices`, connect notifications) or CoreBluetooth | Bluetooth TCC (`NSBluetoothAlwaysUsageDescription`); sandbox `com.apple.security.device.bluetooth` | Yes, with entitlement | "Stay awake while headset connected" |
| **USB devices** | `IOServiceAddMatchingNotification` (`kIOFirstMatchNotification` / `kIOTerminatedNotification`) | None | `com.apple.security.device.usb` for device access; matching notifications generally OK | |
| **Schedules** | Timers + `NSBackgroundActivityScheduler`; wake from sleep via `IOPMSchedulePowerEvent` ("Must be called as root") or `pmset schedule` | Root for wake schedules | Timers yes; wake schedules no | |
| **Focus mode** | `INFocusStatusCenter` (macOS 12+): only `isFocused`, not *which* Focus; App Intents `SetFocusFilterIntent` (macOS 13+) lets users attach per-Focus settings in System Settings > Focus | Focus-status authorization; Focus Filter needs App Intents | Yes | Focus Filters are the clean way to do "Work Focus → keep awake" |
| **Shortcuts / automation** | App Intents (macOS 13+), URL scheme, CLI, AppleScript | None | Yes | Lungo, Theine and Coca expose Shortcuts actions |
| **Presence / idle time** | IORegistry `IOHIDSystem` → `HIDIdleTime` | None to read. **Posting** synthetic input (`CGEvent.post`) needs **Accessibility** | Read yes; posting not in App Store builds in practice | Caffeine and Coca "keep status green" |
| **AI-agent activity** | Agent lifecycle hooks (e.g., Claude Code hooks invoking a CLI or URL scheme) or process detection | None | CLI/URL yes | Adrafinil, Hold My Lid |

---

## 6. Design implications for our app (summary)

1. **Default to assertions.** `PreventUserIdleSystemSleep`, plus optional `PreventUserIdleDisplaySleep`, always with a timeout. They are crash-safe and sandbox-safe.
2. **Lid-closed is an opt-in "Power mode".** Use an `SMAppService` root daemon with an XPC API that does only two things (set `SleepDisabled`, report status), strict code-signing checks on clients, and a **root-side heartbeat watchdog** that clears `SleepDisabled` if the app disappears. Offer a scoped sudoers rule only as an alternative.
3. **Treat `SleepDisabled` as dangerous state.**
   - Persist an ownership marker and reconcile it on launch, login and wake.
   - Show a persistent indicator.
   - Enforce thermal, battery and AC guards in the app, because the kernel won't (§3.3).
   - Provide "Sleep now".
4. **Verify, don't assume.** Read `AppleClamshellCausesSleep`, `SleepDisabled` and our own assertion back, and show them in the UI (the Sleep Aid / Macchiato idea).

---

## Canonical references

**Apple headers (macOS 15.5 SDK, `/Library/Developer/CommandLineTools/SDKs/MacOSX15.5.sdk`)**
- `IOKit.framework/Headers/pwr_mgt/IOPMLib.h`: assertion types, `IOPMAssertionDeclareUserActivity`, `IOPMDeclareNetworkClientActivity`, timeout keys, `IOPMCopyAssertionsByProcess`, `IORegisterForSystemPower`, `IOPMSchedulePowerEvent`. Online: https://developer.apple.com/documentation/iokit/iopmlib_h
- `IOKit.framework/Headers/pwr_mgt/IOPM.h`: `kAppleClamshellStateKey`, `kAppleClamshellCausesSleepKey`, `kIOPMMessageClamshellStateChange`
- `IOKit.framework/Headers/ps/IOPowerSources.h`: https://developer.apple.com/documentation/iokit/iopowersources_h
- `Foundation.framework/Headers/NSProcessInfo.h`: `NSActivityOptions`, `thermalState`, `isLowPowerModeEnabled`. https://developer.apple.com/documentation/foundation/processinfo
- `ServiceManagement.framework/Headers/SMAppService.h` (macOS 13+; daemon notarization and approval notes) and `ServiceManagement.h` (`SMJobBless` deprecated 13.0). https://developer.apple.com/documentation/servicemanagement/smappservice
- `Security.framework/Headers/Authorization.h`: `AuthorizationExecuteWithPrivileges` deprecated 10.7
- `Foundation.framework/Headers/NSXPCConnection.h`: `setCodeSigningRequirement:` (macOS 13+)
- `CoreWLAN.framework/Headers/CWInterface.h`: SSID requires Location Services authorization
- `Intents.framework/Headers/INFocusStatusCenter.h` (macOS 12+); AppIntents `SetFocusFilterIntent` (macOS 13+)

**Man pages**
- `man caffeinate` (caffeinate(8)): flags `-d -i -m -s -u -t -w`. https://ss64.com/mac/caffeinate.html (mirror)
- `man pmset` (pmset(1)): settings, `-g assertions`, persistence file, root requirement. `disablesleep` is undocumented. https://ss64.com/mac/pmset.html (mirror)

**Apple open source**
- PowerManagement (powerd, pmset, caffeinate): https://github.com/apple-oss-distributions/PowerManagement (`pmconfigd/PMAssertions.c`: `setClamshellSleepState`, `callerIsEntitledToAssertion`, `HandleProcessExit`; `pmconfigd/PMSettings.m`: `PMActivateSystemPowerSettings`; `pmset/pmset.m`: `disablesleep`; `caffeinate/caffeinate.c`)
- IOKitUser private header: https://github.com/apple-oss-distributions/IOKitUser/blob/main/pwr_mgt.subproj/IOPMLibPrivate.h (`kIOPMAssertionAppliesOnLidClose`, `kIOPMAssertionAppliesToLimitedPowerKey`, `com.apple.private.iokit.assertonlidclose`, `com.apple.private.iokit.assertonbattery`, `IOPMSetSystemPowerSetting`)
- xnu IOPMrootDomain: https://github.com/apple-oss-distributions/xnu/blob/main/iokit/Kernel/IOPMrootDomain.cpp (`shouldSleepOnClamshellClosed`, `checkSystemSleepAllowed`, `privateSleepSystem`, low-battery and thermal handling)

**Apple documentation and support**
- App Review Guidelines 2.4.2 and 2.4.5: https://developer.apple.com/app-store/review/guidelines/
- External display dark / closed-lid requirements (power + external keyboard and mouse): https://support.apple.com/en-us/102501
- Allow accessories to connect (Apple silicon approval): https://support.apple.com/en-us/102282
- Power Nap: https://support.apple.com/guide/mac-help/mh40773/mac and https://support.apple.com/guide/mac-help/mh40774/mac
- App Sandbox: https://developer.apple.com/documentation/security/app_sandbox

**Credible secondary sources**
- Fermata README (history of `AppliesOnLidClose` and the 10.13 entitlement lock): https://github.com/iccir/Fermata
- Apple Developer Forums on CoreWLAN SSID + location: https://developer.apple.com/forums/thread/732431
- Apple Developer Forums on migrating from SMJobBless to SMAppService: https://developer.apple.com/forums/thread/725811
- SMAppService internals (theevilbit): https://theevilbit.github.io/posts/smappservice
- Eclectic Light on insomniac Macs: https://eclecticlight.co/2022/06/30/dealing-with-the-insomniac-mac/
- Claude Code `caffeinate` loop / battery-drain issue: https://github.com/anthropics/claude-code/issues/21432
- Windows analog: https://learn.microsoft.com/en-us/windows/powertoys/awake ; Linux analog: https://www.freedesktop.org/software/systemd/man/latest/systemd-inhibit.html

---

## Addendum (2026-11-06): an unprivileged lid-close path exists

§3.1 above says `clamshellSleepDisableMask` is only set by powerd for entitled assertions. That's incomplete. Any process can set the `kClamshellSleepDisablePowerd` bit directly, and Clamshell and Amphetamine (sandboxed) both do:

- `xnu/iokit/IOKit/pwr_mgt/IOPMLibDefs.h`: `kPMSetClamshellSleepState` = 12 (`0xC`).
- `xnu/iokit/Kernel/RootDomainUserClient.cpp`: that selector's dispatch entry has `.checkEntitlement = NULL`, and the handler calls `setClamShellSleepDisable(arg, kClamshellSleepDisablePowerd)` with no `clientHasPrivilege` check.
- `PowerManagement/pmconfigd/PMAssertions.c` `setClamshellSleepState()`: powerd writes the same selector on its own state transitions, so a third-party value can be overwritten. Re-apply after wake, display and power events.

Unlike `SleepDisabled`, the flag lives in kernel memory (so it shouldn't survive a reboot), and it only gates the lid-close decision, so low-battery and thermal emergency sleep should still fire. Both points are inferred from source and untested. See [README.md §2](./README.md#2-the-three-lid-closed-mechanisms).
