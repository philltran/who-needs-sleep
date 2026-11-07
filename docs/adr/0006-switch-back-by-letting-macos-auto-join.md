---
status: accepted
---

# Switch-back works by leaving the hotspot and letting macOS auto-join

During an agent-armed lid-closed session, switch-back from the configured hotspot to a known Wi‑Fi network works by disassociating from the hotspot and letting macOS auto-join its preferred saved network. We don't join the known network directly, because its password lives in the System keychain and reading it would need an admin prompt, which we rejected. If no non-hotspot network has internet within about 15 s, the app rejoins the hotspot itself (its password is in the app's own Keychain item). Hysteresis (a known network seen with good signal for about 30 s, then a cool-down of a few minutes after any switch) prevents flapping at the edge of range. If the proof spike shows macOS keeps re-choosing the hotspot, the fallback is to stop the hotspot auto-joining, not to escalate privileges.
