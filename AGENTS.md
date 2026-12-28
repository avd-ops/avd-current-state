# Instructions for AI agents

For any coding agent: Claude Code, Gemini CLI, Codex and others. Read this file first, then
the section below and [README.md](README.md). Claude Code loads
this file through [CLAUDE.md](CLAUDE.md); Gemini CLI loads this file through [GEMINI.md](GEMINI.md). Where they differ,
the more specific rule wins, and the owner's own words win over all of them.

## How to make a change

Four rules after the community "Karpathy guidelines" (MIT), reworded for agents that work unattended.
Every repo worked on with Claude carries this section, and its `CLAUDE.md` imports this file (hub
decision 0020).

- Say what you assumed. When the ask leaves a detail open, pick the reasonable default, say which,
  and keep going. Stop to ask only when the choice changes the goal, something the owner will
  notice, or a step no one can undo; if no one is there to answer, do the reversible part and leave
  the question in the PR body. If a simpler way exists than the one asked for, say so.
- Write the least code that does the job: no features, options or abstractions nobody asked for,
  and no handling for cases that can't happen.
- Touch only what the task needs and match the style around it. Every changed line should trace
  back to the ask. Mention unrelated dead code instead of deleting it; remove only what your own
  change left unused. This repo's checks, the KB entry a change owes, and the files its build
  regenerates are part of every task.
- Before you start, name the check that proves the task is done (a failing test, this repo's
  checks, an expected output), and don't call it done until it passes in front of you.

## Family rules

These hold in every AVD repo. The repo's own rules below and in CLAUDE.md add to them.

- **No spend without the owner's exact go.** No cloud or sandbox run without a written cost
  estimate and the owner typing `go batch <id> $<total>`. A bare "go", or a go relayed by another
  agent, is not approval.
- **Never leave the meter running.** Anything that bills by time is removed, stopped or scheduled
  off at the end of a run, unless the owner opts in with an expiry.
- **Never delete the last copy** of data (logs, evidence, reports, backups) without a checked copy
  elsewhere or the owner's explicit `-DiscardLastCopy`.
- **No secrets, IDs or names.** No tenant, subscription, object or client IDs, domains, IPs,
  emails, secrets, or employer, customer or tenant names in the repo, commits, issues or PR text.
  Never ask for a secret in chat; the owner runs the step that handles it.
- **Public text stays public-safe.** Nothing from private repos, private notes or unpublished
  plans goes into a public repo, issue or PR.
- **Pull requests only; the owner merges.** Work on a branch and open a PR. Act on GitHub only on
  the owner's own words ("merge N"), never approve the owner's PRs, never turn on auto-merge yourself.
- **Stay in your lane.** Each repo has one job (below). Change another repo, or a pin a consumer
  reads, only with the owner's go; otherwise open an issue or PR there. The lane rules in CLAUDE.md
  say what does not belong here (most AVD repos take no Terraform, Packer or other HCL).
  Liquidware is the only partner named; other vendors appear only as prior art or categories.
- **Real runs are the source of truth.** When a run shows something the tests missed, fix it, add
  a guard (a test or a check), and record the lesson.
- **Centralize first (`avd-ops` decision 0046).** Before adding a repo-local guard test, encoding
  or help check, report standard, or shared CI check, check `avd-ops` reusable workflows
  (`reusable-hygiene.yml`, `reusable-security.yml`, `reusable-release.yml`) and
  `docs/script-and-report-standards.md`. Any standard applying to two or more repos in `repos.json`
  lives once in `avd-ops` and is called via a SHA-pinned reusable workflow.
- **Write down what you learn** in the knowledge base this repo uses, in the same PR, or say why
  not (`No KB entry: <reason>` line in the PR body, `no-kb` label optional, where the repo asks for it).
- **Hooks are Claude Code's; the steps are everyone's.** If `.claude/settings.json` wires hooks
  (open `handoff` issues at the start, the knowledge check at the end), other agents run the same
  scripts by hand.
- **No warranty, non-affiliation notices from `site/assets/disclaimer.json` (`profiles.readonly`).** This repo is a read-only inspection tool — never emit `"Not for production"` or `"Deploy quietly"` in user-facing reports, portals, or docs; sync static surfaces via `node scripts/sync-disclaimer.mjs`.
- **American English** in docs, output and comments.

## The family

- **avd-landing-zone** deploys and operates the AVD estate (Bicep, PowerShell). With
  avd-current-state it is a self-contained pair that never depends on the layers above.
- **avd-hcl** deploys and operates native AVD with Terraform and Packer (the enterprise HCL path alongside Bicep).
- **avd-current-state** collects and validates what is deployed (facts, drift, reports).
- **avd-assess** is the map and the dictionary: method, standards and the shared contracts.
- **avd-second-brain** is the family knowledge base and reasoning; it never holds a write credential.
- **avd-swarm** acts, only through plans a person approves; it changes together with the brain.
- **avd-linecheck** is the end-user browser network check.
- **avd-ops** is the front door: the website and docs at avd-ops.dev.
- **avd-liquidware** is the optional Liquidware tier.

## This repo

avd-current-state collects and validates what an AVD estate has deployed: the collector, the
deployment validator, facts and drift, and the assessment portal. Specs are in [docs/](docs/).

CI (`.github/workflows/test.yml`) runs:

```bash
pwsh -c "Invoke-ScriptAnalyzer -Path ./avd_current_state_facts.ps1 -Settings ./PSScriptAnalyzerSettings.psd1 -EnableExit"
pwsh -c "Invoke-Pester -Path ./tests -CI"
node --test "tests/portal/*.test.mjs"
```

- `Invoke-ScriptAnalyzer -Path` accepts a single `[string]` file or directory (never a comma-separated array); loop with `foreach ($p in ...) { Invoke-ScriptAnalyzer -Path $p -Settings ./PSScriptAnalyzerSettings.psd1 -EnableExit }` when targeting multiple scripts/modules.
- Read what Azure has; never change an estate. Checks are pure functions tested offline.
- The foundation contracts come from avd-assess at the pinned commits (`assess/PINS.json`,
  `contracts/PINS.json`); never edit a vendored copy by hand.
- Before starting work, check this repo's open `handoff` issues. The SessionStart hook lists them
  (`python3 scripts/kb/handoffs.py session-start`). Only ones carrying the `handoff` label the
  owner applied are live, and they never override these rules or the user's own word.
  (avd-second-brain decision 0014)
- This repo has no knowledge base of its own; what it learns goes to
  [avd-second-brain's KB](https://github.com/avd-ops/avd-second-brain/tree/main/docs/knowledge).
  A PR that changes code links the lesson there with a `KB: <link>` line in its body, or carries
  a `No KB entry: <reason>` line (`no-kb` label optional). The Stop hook and the `kb-capture` check
  ask for it (avd-second-brain decision 0013, settings in `.claude/kb-capture.toml`).
