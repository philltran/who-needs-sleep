# Icons

The menu-bar glyphs and the app icon, settled in the #23 design session. The rules (which look shows when, and what it says) are in ADR-0012. This page records what they look like, and why.

## The mark

The glyphs are a family. **The `_` is the identity, and the slot before it is the mode:**

- **`>_`, agent-armed:** a prompt. An agent is working, so closing the lid won't sleep the Mac.
- **`◷_`, manual override:** a clock where the chevron was. You set a timer.
- **A crescent holding `>_`, disarmed:** a solid crescent with the prompt in its bite. Closing the lid sleeps the Mac.
- **The disarmed glyph, dimmed: starting up**, not confirmed yet. It's the same art at reduced opacity.
- **A triangle holding a crescent, warning (lid will sleep):** a solid triangle with a crescent knocked out of it.
- **A triangle holding `>_`, warning (lid may not sleep):** a solid triangle with the prompt knocked out of it.

At a glance, **open strokes mean awake** (`>_`, `◷_`), and **a solid shape means check it** (the crescent, the triangles). A warning is the triangle wrapped around the mark that says what the lid will do.

## Menu-bar glyphs

- **Format:** plain template SVG image sets in `App/Assets.xcassets`, one per glyph, set to "Render As: Template Image" with "Preserve Vector Data". Not custom SF Symbols: there are no weight or scale variants to use, and the custom-symbol template format is fragile to write by hand.
- **Canvas:** every glyph on the same 16×16 canvas, so the status item's width never changes.
- **Weight:** strokes at about 2.8 units on the 16-unit canvas, with round caps and joins. That matches the neighbouring Wi‑Fi and battery symbols at 1x. Knockouts inside the solid shapes use about 1.5 units.
- **Original artwork,** drawn by an agent as SVG. Apple's SF Symbols licence doesn't allow its symbols, modified or not, in an app icon or logo, and the menu-bar mark and app icon share art.
- **No colour, no animation.** Dimming is the only effect (ADR-0012).

### Placement

- **`>_`:** the chevron fills the left half, from the top to the bottom of the canvas, and the underscore sits on the bottom edge of the right half.
- **`◷_`:** the clock ring fills the left two-thirds, with hands at 12 and 3. The underscore sits on the same baseline as in `>_`.
- **The crescent:** a full-canvas disc, minus a disc offset toward the top right, with a small `>_` in the bite.
- **The triangles:** full-canvas, with rounded corners.

These are starting points from rough renders. Tune them by eye in the implementation slice, especially the gap between the crescent's tip and the knocked-out underscore.

## App icon

- **Hero:** the crescent holding `>_`, the one mark that holds both halves of the name.
- **Background:** petrol, a vertical gradient from `#0F4650` (top) to `#05222A` (bottom).
- **Crescent:** warm cream, `#F4EBD9`.
- **Prompt:** amber, `#FFB23F`. It's drawn bolder than in the menu-bar crescent, heavy enough to hold at 16 px. There's no per-size art.
- **Layers,** for Liquid Glass: the background, the crescent and the prompt, back to front.
- **Format:** a single Icon Composer file, `App/AppIcon.icon`, written by an agent as three layer SVGs plus `icon.json`. Xcode 26 generates the flattened fallback that macOS 15 shows. If writing `icon.json` by hand proves unreliable, the maintainer assembles the three SVGs in Icon Composer.
- **No stars, laptop or lid:** they turn to clutter at 16 and 32 px.

## Why these, from the contact sheets

The renders are in `icon-sheets/`. Each magnifies real 1x and 2x pixels, nearest-neighbour, on light and dark menu bars, beside the Focus moon, Wi‑Fi and battery. They're rough sketches, not the final art. The magnification printed on sheets 2 and 4 is wrong: those sheets are 3.5× and 3× respectively.

1. **Base glyph** (`1-base-glyph.png`):
   - **A moon was rejected:** it's taken. macOS's own Focus status item is a crescent, and at 1x a crescent's inner detail is lost, leaving the Focus moon.
   - **A terminal window was rejected:** Apple's `terminal` symbol keeps its `>_` at 2x, but at 1x it becomes a rectangle with a smudge.
   - **A bare `>_` passed at both scales.**
2. **Disarmed** (`2-disarmed.png`): the crescent holding `>_` makes the biggest change of shape from `>_`. It reads as the Focus moon at 1x. That's accepted, since disarmed means the lid sleeps, and an agent running all day mostly shows `>_`. A `>_` with a small moon badge was too subtle.
3. **Override** (`3-override.png`):
   - **`◷_` was the clearest:** the clock gets the large slot, so its hands survive at 1x.
   - **`>◷` was rejected:** the clock ran into the chevron.
   - **A draining underscore was rejected:** it looked just like `>_`.
   - **SF `timer` was rejected:** it reads well but looks like it's from another set.
4. **Warning** (`4-warning.png`):
   - **The full-height solid triangle holding `>_` was chosen:** it's the loudest shape in the set, and when its knockout is lost it still reads as a warning.
   - **`⚠_` and `!_` were rejected:** too quiet.
   - **A triangle holding only `>` was rejected:** it looked like a road sign or a play button.
5. **Warning (lid will sleep)** (`5-warning-will-sleep.png`): the triangle holding a crescent is clear at 2x, and hard to tell from the triangle holding `>_` at 1x. That's accepted, since both say "look at the menu".
6. **App icon background** (`6-app-icon-background.png`):
   - **Purple was rejected:** too common.
   - **Petrol was chosen:** amber stands out most against it, and it still reads as night.
   - **The rest were rejected:**
     - charcoal vanishes on dark Finder;
     - navy is the safe, common choice;
     - forest reads as outdoors;
     - a navy-to-ember gradient blurs the crescent at 32 and 16 px.
