---
status: accepted
---

# The menu-bar icon answers what closing the lid will do

The spec (#1, story 44) asks for a four-state icon, so the user can tell at a glance what closing the lid will do. By #23 the four SF Symbols (`moon.zzz`, `cup.and.heat.waves.fill`, `timer`, `exclamationmark.triangle`) had drifted from that question. The icon showed plain disarmed while the launch pass waited for the watchdog, even though a crashed run's flag might still be set. It showed plain disarmed when the watched-agent setting couldn't be read. And one warning glyph covered both "the lid will sleep, though you expect it not to" and "the flag may still be set". The glyphs shared no shape, and `moon.zzz` sat close to macOS's own Focus moon. The visual design is in `docs/design/icons.md`; this records the rules.

Detail settled in #24 (2026-11-16, the maintainer's decision): the sentence names first the warning that sets its kind. With the flag not confirmed cleared because of a warning (a failed flag clear, or a disarm because the app can't reach macOS power management), that warning comes first. Otherwise the order is a failure disarm reason, a failed flag clear, a guard failure, a display that stayed on, then an unreadable watched-agent setting. The disarm reason leads the rest because it's the one warning without a menu line of its own. When "may not sleep" comes from being armed or starting up, there's no warning to name it: while a warning takes the menu's first line, a second line gives the plain state ("Armed, Claude Code is busy.", "Still starting up.").

Built in #27 (2026-11-21): a warning is posted as a notification, once per warning episode (CONTEXT.md). Entering a warning notifies. After that, the episode notifies only when the kind differs from the previous look's and the warnings differ from those it last notified, so a standing warning whose kind flips only because the app armed or disarmed stays silent. Warnings are compared by what they are, not their words, which can follow the time zone. Starting up notifies nothing and records nothing. A notification waiting on the permission prompt is posted afterwards in the current warning's words, once, which then count as those last notified, and not at all if its episode ended. A warning flapping behind a standing one notifies each time it changes the kind (no debounce). The looks, the sentence and `indicator` are unchanged.

Amended in #70 (2026-12-05): a lid guard that can't open is no longer a disarm reason of its own, so its place first among the warnings is gone. The app shows it as the guard's lost connection ("can't reach macOS power management") with a failed clear, so the failed clear comes first and sets the kind. `flagCleared` is false "with no lid guard" through that failed clear.

Amended in #72 (2026-12-05): while starting up, a failure disarm reason is no warning. Nothing has been decided yet, or, in the watchdog wait after the lid guard's first open (ADR-0003), the reason is the lost connection that open just fixed. So the look stays starting up and the sentence gives no reason, as `wns status` gives "still starting up" (#66). Every other warning, a failed clear included, still outranks starting up. A real warning that arises during the wait shows and notifies when the wait ends, at most 5 s later, because the warning episode ignores updates while starting up.

## Decision

- **Six looks, one question.** Each look says what closing the lid will do, and whether to look at the menu first:

  | Indicator | Glyph | Closing the lid |
  |---|---|---|
  | `agentArmed` | `>_` | won't sleep the Mac |
  | `manualOverride` | `◷_` | won't sleep the Mac, until the override ends |
  | `disarmed` | crescent holding `>_` | sleeps the Mac |
  | `starting` | crescent holding `>_`, dimmed | not confirmed yet |
  | `warningWillSleep` | triangle holding a crescent | sleeps the Mac, though something is wrong |
  | `warningMayNotSleep` | triangle holding `>_` | may not sleep the Mac, and something is wrong |

- **A warning is the app failing at its job, or the lid not behaving as the user would expect.** That's a failed flag clear, a guard failure, the display staying on with the lid closed, a disarm reason that is a failure (`DisarmReason.isFailure`, which covers a watchdog that's off or unhealthy), and an unreadable watched-agent setting. The last is new: no agent is watched, so the app will never arm for one.
- **A warning outranks every other look,** armed or not, and starting up. The menu says which warnings apply, and whether the app is still armed.
- **`flagCleared` picks the warning's kind.** A warning holds the crescent only when the lid-sleep flag is confirmed cleared (`AppStatus.flagCleared`). Otherwise it holds `>_`. `flagCleared` is false while armed, before the launch pass, after a failed clear and with no lid guard, so whatever is unknown reads "may not sleep" (fail closed).
- **Starting up is dimmed, not a warning.** Until the launch pass has finished, the icon is the disarmed glyph at reduced opacity, and its sentence says the lid's behaviour isn't confirmed yet. Starting up happens on every launch, so a warning there would be noise, but the icon mustn't claim "sleeps the Mac" either.
- **An override that can't arm yet has no look of its own.** The icon shows what the lid will actually do. An override pending behind a failure is already a warning.
- **One pure source.** `MenuBarIndicator` in the core takes the inputs `AppStatus` takes, and gives both the look and one sentence. The sentence serves as:
  - the VoiceOver label;
  - the status item's tooltip, if `MenuBarExtra` allows one;
  - the menu's first line, without the app-name prefix.

  `wns status --json` gains an always-present `indicator` key holding the look's name from the table. Amended in #52: the human `wns status` headline takes its wording from the look's sentence, so it never says closing the lid sleeps the Mac while the flag isn't confirmed cleared. In desk mode it adds a `Desk mode:` line.
- **The sentence names the reason in the existing words,** from the arming and disarm reasons, for example:
  - "who-needs-sleep: armed, Claude Code is busy. Closing the lid won't sleep the Mac."
  - "who-needs-sleep: warning, the lid-sleep flag may still be set. Closing the lid may not sleep the Mac."

  When more than one warning applies, it names the first and adds "(+N more)".
- **Shape only: static and monochrome.** The glyphs are template images, so they follow light, dark and tinted menu bars. There's no colour, no animation and no pulse. With the lid closed nobody sees the menu bar, and animating the status item's layer is linked to items disappearing on macOS 26 (Sleepless [issue #2](https://github.com/Aboudjem/Sleepless/issues/2) and [PR #5](https://github.com/Aboudjem/Sleepless/pull/5)). Dimming is the only effect.
- **A fixed canvas.** Every glyph is drawn on the same 16×16 canvas, so a change of state never changes the status item's width or shifts its neighbours behind the notch.
- **No notch detection.** The app doesn't try to tell whether its item is hidden. Instead, a warning is posted as a notification, using #15's notification permission (built in #27, above).

## Consequences

- **A warning hides that the app is armed.** With the display stuck on but still armed, the icon shows the triangle, not `>_`. The menu still says it's armed.
- **The two warnings are hard to tell apart on a non-Retina display.** At 1x they're both a solid triangle with a small knockout. Either one says "look at the menu", which is the part that has to read at a glance.
- **The disarmed crescent looks like the Focus moon at 1x.** That's accepted: disarmed means the lid sleeps, and a user running agents all day mostly sees `>_`.
- **`indicator` is public contract** once the repo is public. Its six names change only with a new ADR.
- **ADR-0010's `timer` icon is replaced by `◷_`**, and ADR-0011's "The menu is unchanged" while starting up no longer holds.

## Considered Options

- **Keep one warning glyph.** Rejected: the case that matters most to a user who expects to be armed all day is "closing the lid will now sleep the Mac". It looked the same as "the flag is stuck on".
- **Show starting up as a warning.** Rejected: it fires on every login, and it would teach the user to ignore the warning glyph.
- **Tint warnings red or orange.** Rejected: a tint breaks on tinted menu bars, and the shapes already pass the glance test without colour.
- **A draining underscore for the override's remaining time.** Rejected: at a glance it looked just like `>_`, and it meant redrawing the icon as time passed.
- **Detect whether the status item is hidden** (from its window's occlusion state). Rejected: that's a heuristic, not an API, so not something to build a safety signal on.
