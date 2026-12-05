# who-needs-sleep — agent guide

A personal, open-source (MIT) macOS menu-bar app that keeps a lid-closed MacBook awake while a coding agent is busy. It lets the Mac sleep normally otherwise.

## Read first

- **`CONTEXT.md`:** the domain glossary. Use its terms (armed, watched agent, busy, lid-closed session, battery cap, hot bag, watchdog, switch-back…) in code, tests, UI text and commits.
- **`docs/adr/`:** settled decisions. Don't re-litigate them; propose a new ADR if one must change.
- **Spec: GitHub issue #1.** Slices are #2–#21; each names its `## Parent`, `## Blocked by` and `## Seams under test`.
- **`docs/user/`:** the user guide. The project website (`philltran/who-needs-sleep-site`) renders these pages at the latest release tag, so keep to the page rules:
  - A single `# Title` as the first line, and no frontmatter.
  - Relative links between `docs/user/` pages; absolute `https://github.com/philltran/who-needs-sleep/...` links for anything outside it.
  - Images under `docs/user/` (in `docs/user/images/`).
- **`docs/research/`:** competitor and mechanism research (start with `README.md`). It's gitignored and kept on the maintainer's Macs only, so a fresh clone doesn't have it. Don't cite it from tracked files.

## Hard constraints

- **No root, ever, in v1.** Lid-close sleep is suppressed via the unprivileged clamshell flag (`IOPMrootDomain` selector `kPMSetClamshellSleepState`) — ADR-0001. Never use `pmset disablesleep`, `sudo`, a sudoers rule or a privileged helper.
- **Fail closed.** If a condition can't be read, or arming can't be confirmed, disarm.
- **Platform:** macOS 15+, Apple Silicon only. `swift-tools-version` **6.2**: don't use Swift features newer than 6.2.4 (the M1 Max dev machine is on Xcode 26.3). Gate macOS 26 APIs with `#available`.
- **Never run the app's arm path in a way that leaves the flag set.** Always disarm on exit, signal or test teardown. Tests use fakes at the protocol boundary and never touch the real kernel flag.
- **Agents never launch the built app.** It arms the real flag whenever a watched agent is busy, which includes the agent doing the launching. Building it is fine. The maintainer runs it by hand.
- **Never change power settings with `pmset` writes on the dev machine.**

## Architecture (ADR-0004)

- **Thin Xcode project:** app, watchdog and `wns` CLI targets, plus entitlements, assets and embedding.
  - **App sources live in `App/`.** It's a group synchronized with the file system, so adding a file there needs no `project.pbxproj` edit.
  - **Build-only check:** `xcodebuild build -project WhoNeedsSleep.xcodeproj -scheme WhoNeedsSleep -derivedDataPath <scratch>`. There's no shared scheme; xcodebuild generates one.
  - **Make targets** (`Makefile`, run with `/usr/bin/make`): `build`, `test`, `app` (to `build/WhoNeedsSleep.app`) and `clean`. Agents never run a real `make notarize`: it uploads to Apple with the maintainer's credentials. Check it with `make -n notarize`, or its refusal on an ad-hoc build.
  - **Icons and glyphs** (design and geometry: `docs/design/icons.md`). The menu-bar glyphs are template SVG image sets in `App/Assets.xcassets`; the code loads them through the generated asset symbols (`NSImage(resource: .menuBarDisarmed)` and so on), never by string name. The app icon is the hand-written Icon Composer file `App/AppIcon.icon`:
    - **The asset name comes from the file name,** so `AppIcon.icon` is `AppIcon`. The app target's `ASSETCATALOG_COMPILER_APPICON_NAME` must match.
    - **Write stroke coordinates in the layer's native 1024 space.** The icon renderer (actool and `ictool`) clips a stroke under a scaling `transform` or `viewBox` to the path's un-stroked bounds. Fills are unaffected.
    - **Check without launching the app:** run `xcrun assetutil --info` on the built `Assets.car`, and render from the built bundle with `Bundle(url:).image(forResource:)` or `NSWorkspace.shared.icon(forFile:)`. `ictool`, inside Icon Composer.app, previews the macOS 26 appearances on macOS 15. For colours, read the raw `.icns` or `Assets.car` pixels: an NSImage → TIFF conversion shifts them.
    - **Visual changes get a contact sheet in `docs/design/icon-sheets/`** for the maintainer to judge by eye.
- **All logic lives in the local package `WhoNeedsSleepCore`** (`Packages/WhoNeedsSleepCore`), tested with `swift test` using Swift Testing, not XCTest.
  - **`swift build` works with only the Command Line Tools; `swift test` needs Xcode.** The Command Line Tools 26.3 ship an incomplete Swift Testing (`_Testing_Foundation.framework` has no `Modules`), and SwiftPM doesn't find their `Testing.framework`. Don't work around this in code or flags.
  - **Run tests through the guard, never bare `swift test`:** `make test`, or `scripts/guarded-swift-test.sh <swift test args>` for a filter or a `--scratch-path`. It kills a run after `WNS_TEST_TIME_LIMIT` seconds (default 300) or past `WNS_TEST_MEMORY_LIMIT` MB (default 8192), and takes the `swiftpm-testing-helper` down with it. Killing `swift test` alone leaves that helper running: an unbounded RED test once grew two of them to ~95 GB and crashed WindowServer.
    - Give the Bash tool a timeout above the guard's limit, so the guard is what stops the run.
    - Never run a RED test that might not finish (a loop over input that could cycle) without the guard. Lower `WNS_TEST_TIME_LIMIT` for it.
    - After any run that was killed or timed out, check `pgrep -fl swiftpm-testing-helper` before running again, and end any leftover.
  - **Swift 6.2.4 compiler crash:** `catch let error as NSError` inside a typed-throws function (`throws(SomeError)`) crashes SILGen ("Found ownership error?!"). Use a plain `catch` and bridge inside it: `catch { let error = error as NSError; throw … }`.
- **Pure cores, the test seams:**
  - Policy decision function
  - AgentDetector
  - Watchdog state machine
  - NetworkFailover state machine
  - Journal / SessionLog
  - CLI ↔ app protocol
- **macOS-specific code** (IOKit, CoreWLAN, SMAppService, notifications) stays in thin adapters behind protocols.

## Working conventions

- **Test-first** with `/tdd` at the seams each issue names. Refactoring belongs to review (`/two-axis-code-review`).
- **Commit only when asked or as part of `/ship-issues`.** Never push; the maintainer pushes. No `Co-Authored-By` trailers. Commit messages must not contain local paths, hostnames or secrets.
- **The repo is public.** Everything committed, and every issue and comment, can be read by anyone.
