# CPU-activity busy detection

who-needs-sleep does not treat CPU activity as a sign that a watched agent is busy, either alone or as a fallback for agents that make no keep-awake requests.

## Why this is out of scope

- **CPU can't see the work that matters.** #3 test 7 found two cases that use almost no CPU: a long tool command that sleeps or waits, and an agent waiting on a streamed model response. A CPU threshold would call both idle. With the lid closed, a false idle sleeps the Mac and strands the agent, which is the failure this app exists to prevent.
- **The agents it was meant for are covered another way.** ADR-0009 judges agents that make no keep-awake requests, such as Codex, by tool commands that match the agent's command signature. It also holds each agent busy for a per-agent hold-off. That replaced ADR-0002's CPU fallback, and ADR-0009 drops the fallback explicitly.
- **The planned upgrade is lifecycle hooks, not heuristics.** Agent hooks (Claude Code `UserPromptSubmit`/`Stop`, Codex's turn-complete `notify`) reporting through the `wns` CLI are the more precise path. A better CPU heuristic is not.

Revisit only with new evidence that CPU tells real work from idle better than command signatures and hold-offs do.

## Prior requests

- #13 — "CPU-activity fallback for watched agents that make no keep-awake requests"
