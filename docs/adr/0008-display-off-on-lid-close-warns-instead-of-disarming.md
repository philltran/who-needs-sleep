---
status: accepted
---

# Turn the display off with `pmset displaysleepnow` on lid close, and warn rather than disarm if it stays on

Arming leaves the built-in display on, and the Mac unlocked, after the lid closes. #3 test 6 on the M4 (macOS 26) showed that `pmset displaysleepnow`, run as the user with no root, turns it off. macOS then locks through the user's own "require password after the display turns off" setting. So while armed and not in desk mode, the app runs `pmset displaysleepnow` on every lid close, and again whenever the screens wake with the lid still closed. About 2 s later it checks `CGDisplayIsAsleep` for the built-in display and retries once. If the display is still on, the app **stays armed and warns** (warning icon, plus a menu line saying the display couldn't be turned off) and keeps retrying on each screens-wake. This is a deliberate exception to fail closed. Disarming here would sleep the Mac at once and strand a mid-task agent. A lit panel in a bag costs privacy and heat, but the hot bag, thermal and battery rules still bound the heat, and the user chose the agent over the screen.

Amended in #11 (2026-11-14), filling gaps found while building it:
- **An external display stands in for desk mode.** Until #10 gives Policy its desk-mode input, display-off is skipped whenever any display other than the built-in one is online (`CGGetOnlineDisplayList`), asleep or not, read fresh at each lid close, screens-wake and retry. Online rather than active, so a sleeping external monitor isn't woken and blanked, perhaps in a loop. Virtual displays (Sidecar, AirPlay, DisplayLink) also suppress display-off; that cost is accepted. #10 decides whether Policy's desk-mode input reuses this test.
- **An unreadable display list doesn't blank, but warns.** Armed with the lid closed, the app leaves the displays alone and shows the "display couldn't be turned off" warning. An unknown lid state stays silent, since the lid may be open.
- **Checks and retries need the lid closed.** Opening the lid, or disarming, drops a pending check. A check that reads the lid as open or unknown neither retries nor warns.
- **The warning lasts through lid open and disarming,** like a guard failure, until a later check finds the built-in display asleep or the user dismisses it.

## Consequences

- **Never in desk mode.** `displaysleepnow` sleeps every display, including the external one the user is working on.
- **The app doesn't enforce the lock.** It relies on "require password after the display turns off". First run explains this.
- **Conditional on macOS 15.** Test 6 is still to run on the M1 Max. If `displaysleepnow` fails there, revisit the method for macOS 15.

## Considered Options

- **Disarm when the display can't be turned off** (strict fail closed). Rejected: a stranded agent is the failure this app exists to prevent. The other safety rules already bound the heat cost.
- **Brightness 0 plus a black overlay** (Clamshell's "agents can use the screen" mode), which keeps the window server rendering for computer-use agents. Out of v1: private DisplayServices SPI, more battery and heat, and a recovery path to restore brightness after a crash. A future option if computer-use agents need it.
