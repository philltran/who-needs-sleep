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

- **Format:** plain template SVG image sets in `App/Assets.xcassets`, one per glyph, set to "Render As: Template Image" with "Preserve Vector Data". Not custom SF Symbols: there are no weight or scale variants to use, and the custom-symbol template format is fragile to write by hand. The sets are `MenuBarAgentArmed`, `MenuBarManualOverride`, `MenuBarDisarmed` (also starting up, dimmed), `MenuBarWarningWillSleep` and `MenuBarWarningMayNotSleep`.
- **Canvas:** every glyph on the same 16×16 canvas, so the status item's width never changes.
- **Weight:** strokes at about 2.8 units on the 16-unit canvas, with round caps and joins. That matches the neighbouring Wi‑Fi and battery symbols at 1x. Knockouts inside the solid shapes use about 1.5 units. Two exceptions, so the detail survives: the clock ring is 2.2 with 1.6 hands, and the `>_` in the crescent's bite is 1.8.
- **Knockouts are cut, not painted:** each solid shape and its knockouts are one path, filled even-odd, with the knocked-out `>_` drawn as its outline. That keeps the hole transparent, so the menu bar shows through it.
- **Original artwork,** drawn by an agent as SVG. Apple's SF Symbols licence doesn't allow its symbols, modified or not, in an app icon or logo, and the menu-bar mark and app icon share art.
- **No colour, no animation.** Dimming is the only effect (ADR-0012).

### Starting points

These were the starting points from the design session's rough renders, to be tuned by eye. They aren't the spec; the final geometry below is.

- **`>_`:** the chevron fills the left half, from the top to the bottom of the canvas, and the underscore sits on the bottom edge of the right half.
- **`◷_`:** the clock ring fills the left two-thirds, with hands at 12 and 3. The underscore sits on the same baseline as in `>_`.
- **The crescent:** a full-canvas disc, minus a disc offset toward the top right, with a small `>_` in the bite.
- **The triangles:** full-canvas, with rounded corners.

### Final geometry

Tuned by eye from the pixels at 1x and 2x (sheet 7). Coordinates are on the 16×16 canvas, y down:

- **`>_`:** chevron (2.2, 3) → (7, 7.8) → (2.2, 12.6); underscore 9.4 → 14.2 at y 12.6. Its bottom edge lands on the pixel row at 14, so it's crisp at 1x, and the chevron's ends share that baseline.
- **`◷_`:** ring centred at (5.6, 7.4), radius 4.5; hands 2.4 up and 2 right from the centre; underscore 11.6 → 14.2 at y 12.6, the same baseline and right end as `>_`. The ring is as big as it can be and still leave a gap before the underscore.
- **The crescent:** a true crescent, after concept E on sheet 2: disc centred at (7.6, 8), radius 6.8, minus a disc centred at (10.4, 6.6), radius 6.2. The bite opens to the right, the horns end near (7.3, 1.2) and (12.9, 12.3), and the crescent is about 3.7 units at its thickest. The `>_` sits at mid-height in the bite: chevron (6.6, 4.7) → (8.6, 6.7) → (6.6, 8.7) and underscore 10 → 13.4 at y 8.7, at 1.8. It keeps about 1 unit clear of the bite's edge. A fuller disc with a shallow bite at the top right was tried first and rejected: at 2x it read as a pac-man or a pie chart.
- **The triangles:** corners at (8, −0.4), (15.4, 15) and (0.6, 15), rounded at radius 1.6. The apex corner sits above the canvas so that, once rounded, the top lands near `>_`'s top. The base lands on the pixel row at 15, crisp at 1x.
  - **Holding a crescent:** disc centred at (7.7, 10.4), radius 3.4, minus a disc centred at (9.1, 9.7), radius 3.1. It's the disarmed glyph's crescent at half the size, so its bite also opens to the right, cut into the triangle's wide lower half. Its thickest part is about 1.9, near a knockout's weight.
  - **Holding `>_`:** chevron (5.5, 8.8) → (7.5, 10.8) → (5.5, 12.8) and underscore 8.8 → 10.8 at y 12.8. The chevron keeps about 1 unit of solid between it and the triangle's left edge. Any closer and it broke through at 2x.

At 1x the knockouts in both triangles, and the `>_` in the crescent's bite, blur into a smudge, as the contact sheets from the design session predicted. ADR-0012 accepts that: the shape alone says what to do.

## App icon

- **Hero:** the crescent holding `>_`, the one mark that holds both halves of the name.
- **Background:** petrol, a vertical gradient from `#0F4650` (top) to `#05222A` (bottom).
- **Crescent:** warm cream, `#F4EBD9`.
- **Prompt:** amber, `#FFB23F`. It's drawn bolder than in the menu-bar crescent, heavy enough to hold at 16 px. There's no per-size art.
- **Layers,** for Liquid Glass: the background, the crescent and the prompt, back to front.
- **Format:** a single Icon Composer file, `App/AppIcon.icon`, written by hand by an agent as three layer SVGs plus `icon.json`. Xcode 26 compiles it as written and generates the flattened fallback that macOS 15 shows, so it never needed assembling in Icon Composer.
- **No stars, laptop or lid:** they turn to clutter at 16 and 32 px.

### How the icon is made

`App/AppIcon.icon` is `icon.json` plus three SVGs in `Assets/`, each on Icon Composer's 1024×1024 canvas. The app target's `ASSETCATALOG_COMPILER_APPICON_NAME` is `AppIcon`, so actool compiles it into `Assets.car` (with `CFBundleIconName`) and an `AppIcon.icns` (with `CFBundleIconFile`). The macOS 15 fallback renditions in `Assets.car` are generated from the same file.

- **Mapping:** the disarmed glyph is scaled 58× and centred on the mark's visible extent, so (x, y) on its 16-unit canvas is (71.2 + 58x, 48 + 58y) on the icon. That extent, the crescent plus the prompt, runs from x 0.8 to 14.4 and y 1.2 to 14.8. The mark spans about 77% of the canvas, which is also the tile the system masks. The sheet-6 concept spans about 69%, and a first build at 48× spanned 65% and sat 14 px left of centre, because it was centred on the glyph's canvas rather than on the mark.
- **Background (`background.svg`):** a full-bleed square with the petrol gradient. No rounded corners: the system masks the shape. Its layer has Liquid Glass off.
- **Crescent (`crescent.svg`):** `MenuBarDisarmed.svg`'s crescent path, copied unchanged, under `translate(71.2 48) scale(58)`.
- **Prompt (`prompt.svg`):** `MenuBarDisarmed.svg`'s chevron (6.6, 4.7) → (8.6, 6.7) → (6.6, 8.7) and underscore 10 → 13.4 at y 8.7, with the same mapping, at 2 units instead of the menu bar's 1.8. Its coordinates are pre-scaled: chevron (454, 320.6) → (570, 436.6) → (454, 552.6), underscore 651.2 → 848.4 at y 552.6, stroke 116. That's because Icon Composer's renderer, which also renders the fallback, clips a stroke under a scaling transform (a `transform` or a scaled `viewBox`) to the path's un-stroked bounds. The chevron comes out cut flat, and the underscore keeps only its top half. The fill-only crescent is unaffected.
- **Weight:** 2 units, a little bolder than the menu bar's 1.8, as the notes ask. It was picked by eye from 1.8, 2.0 and 2.2 at this scale, after the maintainer asked for a lighter prompt than 2.2. At 2.2 the amber crowds the cream crescent at large sizes. At 16 px, 2.0 and 1.8 render the same handful of amber pixels, and at 32 px both still read as `>_`. 1.8 would no longer be bolder than the menu bar. At 2.8 and above (tried at 48×), the round join closes the chevron's notch. At 2 the chevron's ends keep about 0.9 unit clear of the bite.
- **Liquid Glass:** the crescent and prompt layers have `glass` on. Their groups keep the default neutral shadow, with translucency off. With translucency on (the default), the background showed through and turned the cream to pewter. With it off, the fallback's colours come within a few levels of the notes' colours.
- **Checked on macOS 15 with Xcode 26.3:** `xcodebuild build` compiles it, and the built app shows it (sheet 8). Icon Composer's command-line renderer, `ictool`, renders the macOS 26 default, dark, tinted and clear appearances without error. The Liquid Glass appearances are still to be checked on macOS 26 hardware.

## Why these, from the contact sheets

The renders are in `icon-sheets/`. Each magnifies real 1x and 2x pixels, nearest-neighbour, on light and dark menu bars, beside the Focus moon, Wi‑Fi and battery. Sheets 1 to 6 are rough sketches, not the final art. The magnification printed on sheets 2 and 4 is wrong: those sheets are 3.5× and 3× respectively. Sheets 7 and 8 are the final art.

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
7. **Final glyphs** (`7-final-glyphs.png`): all six looks, rasterised by AppKit from the built app's asset catalog as template images, with starting up dimmed the way the app dims it. The last row puts the six side by side, each in the same 16-point slot. The sheet prints its true magnification: 4× per point, so a 1x pixel is 4×4 sheet pixels and a 2x pixel 2×2. Still to check on hardware: each look in light and dark mode, the width staying steady across changes of state, and whether the status item shows the sentence as a tooltip.
8. **App icon** (`8-app-icon.png`): the final app icon, rasterised by AppKit from the built app's compiled icon (the macOS 15 fallback), at 512, 64, 32 and 16 px on light and dark, with 16 px magnified 4× and 32 px 2×, nearest-neighbour.
