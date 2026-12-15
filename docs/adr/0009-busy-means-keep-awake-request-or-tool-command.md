---
status: accepted
---

# A watched agent is busy while it holds a keep-awake request or runs a tool command, with a per-agent hold-off

#3 test 7 (M4, macOS 26) showed that a keep-awake request can't be the busy signal on its own. ADR-0002 assumed it could:
- Claude Code's `caffeinate` released during a 4-minute single command, and again about 30 s after the agent went idle.
- Codex v0.145.0 held nothing at any point.
- CPU, ADR-0002's fallback, can't see either case: a sleeping command and an agent waiting on a streamed model response both use almost no CPU.
- Process presence still fails. CLI agents idle at prompts, and some keep long-lived children for days (a Claude Code CLI on the dev Mac has held an MCP server child for 6 days).

So a watched agent is **busy** while either:
- its process tree holds a keep-awake request (as in ADR-0002), or
- a **tool command** is running: a descendant that matches the agent's **command signature**, a per-agent pattern in the watched-agent definition.

It stops being busy only after neither has been seen for the agent's **hold-off**. This supersedes ADR-0002.

## Decision

- **Command signatures.** A signature takes one of two forms, depending on how the agent launches commands:
  - **Name the commands to count.** Claude Code runs each tool command as a `sh`/`bash`/`zsh -c` child, so only those count. Long-lived children that don't match never count, e.g. MCP servers, `npm exec` and `node`.
  - **Count every child except known helpers.** Codex (0.167.0, #3 test 7b) runs tool commands bare, as direct children of its `codex app-server` process, with no shell or `sandbox-exec` wrapper. So every child of the app-server counts except its long-lived helpers, `codex-code-mode-host` and `node_repl`. The app-server is found by its arguments, not its position, because a Codex self-update moved it from under the CLI to under its update loop. The update loop's own children (`sh`, `curl`) don't count.
- **Agents are matched by executable path and arguments, never by a substring such as "codex".** Unrelated processes carried that substring: Claude Code shells with Codex plugin variables in their command lines, the ChatGPT app's own app-server, and the Codex plugin's background app-servers.
- **Per-agent hold-offs.** The hold-off lives in the watched-agent definition and can be configured:
  - **Claude Code: 90 s.** Its request covers model activity and its commands cover tool runs, so the hold-off only bridges the hand-off between them.
  - **Codex: 5 min.** It makes no request, so the hold-off is the only cover for its reasoning between commands.
- **The hold-off applies whether the lid is open or closed,** so the decision doesn't change at the moment the lid closes.
- **The CPU fallback is dropped.**

Amended in #7: the `node_repl` helper has two shapes. On one recorded Mac it ran as the ChatGPT app's bundled `cua_node/bin/node` running `cua-repl.mjs`, not as `node_repl`. Both shapes are in Codex's default helper list. It is the same helper, not a new kind of exclusion: every other child of the app-server still counts.

Amended in #22: Claude Code installed with npm is also a watched agent. Current npm releases (2.1.325, recorded on macOS 15) run a native binary, `…/node_modules/@anthropic-ai/claude-code/bin/claude.exe`, not a Node script. Claude Code's default process pattern now matches that executable path too. The recorded npm copy runs tool commands as `zsh -c` children and holds its request through `caffeinate`, exactly like the native install, so its command signature and 90 s hold-off are unchanged. When npm skips the package's install script, `node` runs a fallback launcher that starts a platform binary named `claude`. That binary counts; the `node` process never does, because agents are still matched by executable path. **Known limitation:** older npm releases that ran Claude Code as a Node script (`node …/cli.js`, reached through the `bin/claude` link) are deliberately not watched, since matching `node` would also match MCP servers and unrelated scripts. Such a copy looks idle, and with the lid closed the Mac sleeps: the false-idle direction this ADR counts as the expensive one. Updating Claude Code to a native npm release, or the native installer, is the fix.

Amended in #42: for the "every child except helpers" signature (Codex), a child that ended since the last snapshot also counts as a tool command. A command shorter than the poll interval is rarely caught running, so a turn of short commands could otherwise outlast the hold-off and look idle. The signal is the app-server's reaped-children elapsed time (`proc_pid_rusage`, `ri_child_elapsed_abstime`), readable without privileges for a same-user process: when it grows between two consecutive readings of the same app-server, a child ended in between. Only the app-server's own value counts, not the CLI's or its update loop's. A first reading, including one from a new process on a reused pid, is only a baseline, and a value that can't be read counts as no growth. It isn't the rejected CPU fallback: it shows that a command ended, not how hard anything worked, and it has no threshold. A helper restarting counts once, the safe direction. Claude Code's signature is unchanged, since its own reaped children include its `caffeinate` restarts and would keep it busy all the time. The existing limitation, Codex reasoning with no command for longer than the hold-off, still stands.

Amended in #19: the Settings window shows a checkbox and a hold-off for each built-in agent; process patterns and command signatures aren't editable there. The stored list (`watchedAgents`) holds each checked built-in as its name and hold-off only, resolved against the app's current definition when it's read. A stored copy of a built-in definition would otherwise mask a later fix to its patterns, such as a new Codex helper. A full definition, which only a hand edit writes (a custom agent, or a hand-edited helper list), still passes through untouched. Settings gives every full definition a row of its own, "set outside Settings", even when several share a name; unchecking one drops only that one, and saving never drops one that wasn't unchecked. A built-in's own row shows only when no full definition carries its name. No migration was needed: every list stored before reads as it did, unless a hold-off is out of range.

The list is unreadable, so nothing is watched and the menu warns (fail closed), when:
- a name-and-hold-off entry names no built-in agent;
- its name appears anywhere else in the list, as another such entry or a full definition. Settings never writes that shape, and these entries are new in #19, so no older list changes meaning;
- it has any key besides `name` and `holdOff`, such as a mistyped `proces`;
- any entry's hold-off is outside 10 s to 1 h.

The app reads the list again at every poll, so a change needs no relaunch. A list that turns unreadable disarms as an ordinary disarm, "no watched agent is busy", which ends the lid-closed session, so if it turns readable again with the lid still shut, the battery cap starts over. It takes a hand edit to get there, so this is accepted.

## Consequences

- **The two kinds of error cost very different amounts.** A false idle with the lid closed sleeps the Mac and strands the agent; that is the failure this app exists to prevent. A false busy keeps the Mac awake a little longer, bounded by the battery cap, battery floor and hot bag rule. The hold-offs lean toward busy for that reason.
- **Known limitation:** Codex reasoning that outlasts its hold-off, with no command running, looks idle. The app disarms, and with the lid closed the Mac sleeps.
- **Known limitation:** a Claude Code background shell, such as a dev server left running, has the same shape as a tool command: a `zsh -c` child of the `claude` process, with the command's own process under it. It keeps Claude Code busy while it runs, and the menu shows "agent-armed: Claude Code". The false busy is bounded by the battery cap, the battery floor and the hot bag rule. Agent lifecycle hooks are the fix. The detector test for the recorded background shell pins this behaviour. An MCP server started as `sh`/`bash`/`zsh -c` has the same shape; that case is expected, not recorded.
- **The Codex signature leans toward false busy.** It excludes known helpers rather than naming the commands to count, so a new long-lived helper in a future Codex version would count as a tool command and keep the app armed. That's the safe direction. The menu shows it as "agent-armed: Codex", and the helper list in the watched-agent definition is the fix.
- **Planned upgrade: agent lifecycle hooks.** Claude Code has `UserPromptSubmit`/`Stop`, and Codex has a turn-complete `notify`. These would report busy explicitly through the `wns` CLI. They need per-agent setup, so they stay out of v1, as ADR-0002 decided.
- **Desktop agent apps stay excluded** from the default watched-agent list, for ADR-0002's reason: their long-lived requests don't reflect work.
- **Rests on one Mac.** Test 7 is still to run on the M1 Max (macOS 15).

## Considered Options

- **Keep-awake request with a CPU fallback** (ADR-0002). Rejected on the test 7 evidence above.
- **Any child process.** Rejected: long-lived MCP servers would keep the app armed all day.
- **A single shared hold-off.** Rejected: Claude Code needs seconds, Codex needs minutes, and one value would either strand Codex or keep idle Claude Code sessions armed for minutes.
