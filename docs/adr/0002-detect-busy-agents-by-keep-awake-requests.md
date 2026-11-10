---
status: superseded by ADR-0009
---

# Detect busy agents by their keep-awake requests, not by process presence

A watched agent counts as busy while its process tree holds a macOS keep-awake request (power assertion), with CPU activity as a fallback for agents that never make one. Process presence alone was rejected: desktop agent apps (Claude.app, ChatGPT/Codex) stay resident for days holding long-lived assertions, and CLI agents sit idle at prompts. Arming on presence would keep the Mac awake in a bag all day. Observed on the dev Mac: Claude Code spawns `caffeinate -i -t 300` as its own child while working. Reading assertions and their owners needs no privileges. Agent lifecycle hooks (Claude Code `UserPromptSubmit`/`Stop`) are more precise but need per-agent setup, so they are deferred to a later CLI-driven integration.

## Consequences

- The default watched-agent list covers CLI agents only. Desktop apps are excluded because their assertions don't reflect work.
- The proof spike must confirm that Claude Code stops renewing its assertion when idle, and establish what Codex CLI holds.
