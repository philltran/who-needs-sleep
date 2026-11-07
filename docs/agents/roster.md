# Agent roster

The curated list of installable domain-specialist agents this repo routes issues to.
Seeded by `triage --setup` (a scan of the installed agent plugins) and **hand-curated
after seeding** — trimmed to agents relevant to a native Swift macOS app. Re-running
`triage --setup` re-seeds the file from the current set of installed agents; re-trim
after a re-scan.

## agents:code-reviewer

Use proactively after writing or modifying general application code, scripts, or library code, or when the user asks to review, audit, or sanity-check code that isn't Drupal- or WordPress-specific.

## agents:github-actions-developer

Use when the user asks to build, write, add, or change a custom GitHub Action in Node/JavaScript/TypeScript, an `action.yml`, a `github-script` step, a Node script that runs in a workflow, a `.github/workflows/*.yml` or `*.yaml` workflow file or one of its CI jobs — including a CI workflow that installs browsers and runs a test suite — the `@actions/*` toolkit, ncc/`dist` bundling, or to harden an Action against script injection or token over-privilege (GitHub Actions, workflow, workflow file, CI job, `action.yml`, `@actions/core`, `@actions/github`, Octokit, github-script, ncc, dist, JS action, runner). What a workflow *runs* is not this agent's: a test suite's own code — `playwright.config`, fixtures, specs, storage-state setup, workers/sharding/retries policy, and trace and artifact production — belongs to the test-automation-developer agent. For general application Node that is not a GitHub Action, this is not the agent.

## agents:mac-developer

Use when the user asks to build, implement, add, or change a native macOS / Mac app feature, window, or menu; fix a SwiftUI/AppKit, lifecycle, sandbox/entitlements, or concurrency issue; wire up Keychain or Core Data/SwiftData; or set up signing, notarization, or Mac distribution (Swift, SwiftUI, AppKit, macOS, Xcode). Mobile apps — iOS, iPadOS, Android, and cross-platform — go to mobile-developer, not here; this agent owns native desktop macOS.

## agents:project-manager

Use proactively when work needs planning or sequencing, or when the user asks to scope a project, break work down, write a work breakdown or roadmap, estimate effort, plan a timeline or milestones, assess project risk and dependencies, prioritise a backlog, or produce a status report.

## agents:qa

Use proactively before or after a change to plan what needs testing, or when the user asks for a test plan, test cases, QA pass, coverage assessment, exploratory charter, regression strategy, or help reproducing/triaging a bug.
