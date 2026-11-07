---
status: accepted
---

# Thin Xcode project over a local Swift package

The app is a thin Xcode project: the app, watchdog and `wns` CLI targets, plus entitlements, assets and bundle embedding. All logic lives in a local Swift package (`Packages/WhoNeedsSleepCore`) and is tested with `swift test`. Xcode buys correct bundle assembly, signing and notarization, debugging of the real registered `.app` (`SMAppService`, notifications and Location need it) and Instruments energy profiling. Keeping source out of the `.xcodeproj` keeps that file small enough for agents to edit safely without a generator like XcodeGen or Tuist. A pure SwiftPM build with a bundle-assembly script (Insomnia, Sleepless) was the alternative: no Xcode required, but hand-rolled bundling, harder debugging and no App Intents metadata later.
