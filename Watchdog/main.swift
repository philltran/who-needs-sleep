import WhoNeedsSleepCore

// The watchdog (ADR-0003), started and kept alive by launchd once the user
// turns it on. All of its logic lives in WhoNeedsSleepCore.
WatchdogRunner.standard().run()
