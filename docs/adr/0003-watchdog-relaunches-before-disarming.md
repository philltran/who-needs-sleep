---
status: accepted
---

# The watchdog relaunches the app before disarming, and holds no policy

A crashed app would leave the lid-sleep flag set with every safety rule dead. A separate per-user LaunchAgent watchdog (`SMAppService`, no root) watches a heartbeat from the armed app. On a missed heartbeat it kills a hung app and relaunches it, gives it a 20 s grace period, and only then disarms. After a crash loop (3 relaunches in 5 minutes) it disarms outright. We chose relaunch-first over immediate disarm because, with the lid closed, disarming sleeps the Mac at once and strands a mid-task agent, while a dead app holding the flag for a few more seconds is harmless (kernel emergency sleep still works under ADR-0001). The watchdog only relaunches or disarms; every arming and safety decision lives in the app, so there is one source of truth. The app refuses to arm unless the watchdog is registered and running.
