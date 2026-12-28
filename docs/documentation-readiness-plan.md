# Documentation and Brownfield Readiness Plan (`avd-current-state`)

> Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.

**Status:** Phases 1–3 and the Community-Showcase Readiness Gate complete on `main` (2026-12-22).

This plan turns `avd-current-state` into a self-contained, community-ready Azure Virtual Desktop documentation and validation toolkit—matching the usability, defensive hygiene, and report polish practitioners expect from mature infrastructure documentation scripts—while preserving `Reader`-only posture, redacted `C11` facts, and zero-install Azure Cloud Shell execution.

Each item is scoped as a single, reviewable pull request with an explicit verification check.

---

## Phase 1 — Offline Hygiene, Help & Report Polish (ASAP, `$0`, no Half A blocker)

**Who:** `anyone`. All items are strictly offline, reversible, and require no Azure spend.

- [x] **1.1 UTF-8 and mojibake cleanup + centralized guard**
  - Fix corrupted em-dash and middle-dot sequences (double-encoded UTF-8 em-dashes and middle dots) in `README.md` (lines 73–89, 127–345) and scan all `.md`, `.ps1`, `.psm1`, `.psd1`, `.json`, `.js`, `.mjs`, `.html`, `.css`, `.yml`, `.yaml`, `.py`, `.bicep`, and `.bicepparam` files for UTF-8 mojibake.
  - Enforced centrally via `.github/workflows/hygiene.yml` calling `avd-ops/.github/workflows/reusable-hygiene.yml` (`avd-ops` ADR 0046) instead of a repo-local `tests/EncodingGuard.Tests.ps1`.
  - **Verify:** `hygiene` CI workflow (or `python3 scripts/ops/check_hygiene.py --root .` from `avd-ops`).

- [x] **1.2 Complete `Get-Help -Full` comment-based help + centralized guard**
  - Document all 8 parameters of `avd_current_state_collector.ps1` (currently only `-SubscriptionNames` and `-OutputPath` have `.PARAMETER` entries; add `-Planes`, `-Cloud`, `-Mode`, `-Light`, `-Stamp`, and `-IncludeIds`).
  - Audit and align parameter help across `avd_deployment_validator.ps1`, `avd_current_state_facts.ps1`, `avd_current_state_drift.ps1`, and `avd_current_state.ps1`.
  - Enforced centrally via `.github/workflows/hygiene.yml` calling `avd-ops/.github/workflows/reusable-hygiene.yml` (`avd-ops` ADR 0046) instead of a repo-local `tests/HelpParityGuard.Tests.ps1`.
  - **Verify:** `pwsh -c "Get-Help .\avd_current_state_collector.ps1 -Full"` shows every parameter, and the `hygiene` CI workflow passes.

- [x] **1.3 Report provenance footer, empty-section clarity, and optional transcript (`-Log`)**
  - Upgrade `summary.md`, `summary.html` (`lib/AvdReport.psm1`), and `-StatusReport` (`avd_current_state_facts.ps1`) with a structured provenance footer: script version/commit, start/end UTC timestamps, elapsed duration, PowerShell edition/version, execution host (`CloudShell` vs `Local`), Az module version summary, warning count, and an explicit `Report Complete` trailer.
  - Ensure empty datasets render clean empty-state copy rather than empty or broken tables.
  - Add an opt-in `-Log` switch that starts a PowerShell transcript inside `-OutputPath` (never the script directory) and always stops it inside a `finally` block.
  - **Verify:** Updated/new Pester assertions in `tests/Report.Tests.ps1` and `tests/CollectorRun.Tests.ps1` pass.

- [x] **1.4 Committed synthetic redacted sample reports**
  - Generate and commit 100% synthetic, redacted `examples/sample-summary.html` and `examples/sample-status-report.html` (plus a deterministic generator script/test guard) so reviewers can inspect report polish, layout, and print-to-PDF output in 30 seconds without running against a subscription.
  - Link both samples from `README.md`.
  - **Verify:** `tests/ReadOnlyGuard.Tests.ps1` and leak checks pass (zero real IDs, domains, or names), and rendered pages look clean on desktop, mobile, and print-to-PDF.

- [x] **1.5 Unified front-door (`avd_current_state.ps1`) clarity**
  - Either wire `avd_current_state.ps1` to invoke the selected routine with passthrough parameters (keeping zero-arg discovery strictly local and read-only) or explicitly document its return-object contract in `README.md` so first-time reviewers are not surprised by a returned hashtable.
  - **Verify:** Pester test covering routine dispatch and `README.md` alignment.

---

## Phase 2 — Brownfield & Any-Estate Coverage (Post-Decision 0034 Half A)

**Who:** `anyone` (after `avd-ops` Decision 0034 Half A completes). Implements [`any-estate-current-state-spec.md`](https://github.com/avd-ops/avd-ops/blob/main/docs/any-estate-current-state-spec.md).

- [x] **2.1 Dual-tier discovery and paginated Azure Resource Graph**
  - Keep Tier A native AVD host pools (`Microsoft.DesktopVirtualization/*`) and add Tier B non-AVD VDI VM/VMSS/Azure Local cluster discovery using server-side paginated Resource Graph queries (`$skipToken` in `lib/AvdRebuild.psm1`).
  - Emit subscription-level `unattributedVmCount` alongside confirmed `vdiClusters` (`Get-AvdVdiClusterSummary` in `lib/AvdAnyEstate.psm1`) to avoid misreporting ordinary IaaS servers.
  - **Verify:** `tests/AnyEstate.Tests.ps1`, `tests/ScaleAndThrottle.Tests.ps1`, and `tests/ReadOnlyGuard.Tests.ps1`.

- [x] **2.2 Identity and network brownfield generalization**
  - Classify `joinModel` (`entra-id`, `adds`, `hybrid-entra`, `entra-ds`, `mixed`, `unknown`) via `Get-AvdJoinModel` (`lib/AvdAnyEstate.psm1`) while stripping `JsonADDomainExtension` settings on ingestion.
  - Generalize `lib/AvdRebuildMap.psm1` for explicit brownfield mode (`HubPeered`, `VirtualWan`, `ExpressRoute`, `AzureFirewallDirect`, multi-prefix VNets, optional Private Link, custom naming) while preserving exact backward compatibility with `H1.2`'s frozen greenfield manifest.
  - **Verify:** `tests/RebuildMap.Tests.ps1` covers both default greenfield LZA parity and brownfield cases.

- [x] **2.3 Declarative read-only vendor signatures (`signatures/vendors.json`) and `C11` v1.1**
  - Classify observable overlays (Citrix, Nerdio, Omnissa, Parallels, Login Enterprise, Liquidware, Microsoft Linux Broker) strictly from ARM/Resource Graph/VM metadata with zero vendor API calls or bundled proprietary binaries.
  - Enforce small-cell privacy floors (`clusterHostsBand >= "3-9"` for `source: estate`) in `ConvertTo-AvdClusterBand` (`lib/AvdAnyEstate.psm1`).
  - **Verify:** `tests/AnyEstate.Tests.ps1`, `tests/Facts.Tests.ps1`, and schema validation.

- [x] **2.4 Validator and drift brownfield adjustments**
  - Gate Entra-only checks in `avd_deployment_validator.ps1` on join posture and add `Reader`-only custom DNS configuration checks for `adds` / `hybrid-entra` (without claiming in-VNet DNS resolution from a `Reader` token).
  - Report missing native AVD scaling plans as `INFO` when verified third-party autoscaling is present.
  - Promote `-ProposeBaseline` / `-BaselinePath` and digest-approved `vendorActors` rules in `avd_current_state_drift.ps1`.
  - **Verify:** `tests/Drift.Tests.ps1` and validator offline tests.

- [x] **2.5 Operator-run companion docs (links only, zero code reuse)**
  - Documented optional user-run companion discovery workflows for on-premises AD/DNS/GPO and non-Azure VDI brokers in [`docs/companion-discovery.md`](companion-discovery.md), noting strict MIT vs. GPL-2.0 / unlicensed reference boundaries.
  - **Verify:** Links verified and `README.md` updated to reference `docs/companion-discovery.md`.

---

## Phase 3 — Defensive Scale, Partial-RBAC & Cross-Runtime Proof

**Who:** `anyone` for offline mocks (3.1–3.2); `owner` for live Azure proof runs (3.3).

- [x] **3.1 Large-subscription and throttle resilience**
  - Add offline mock tests simulating >1,000 VMs / multi-page ARG `skipToken` pagination and ARM HTTP `429` retry/backoff behavior.
  - Verify `-Mode Summary` / `-Light` keeps runtime and ZIP package size bounded on large estates.
  - **Verify:** Offline scale and throttle Pester test suite passes.

- [x] **3.2 Partial-RBAC and missing-module degradation matrix**
  - Add Pester coverage proving zero unhandled red console errors when running with `Reader`-only (without `Desktop Virtualization Reader`), unconsented Microsoft Graph planes, or missing optional Az modules.
  - Every degraded check emits an explicit `SKIP` or `unknown` row with clear remediation guidance.
  - **Verify:** Degradation matrix assertions pass under `pwsh -c "Invoke-Pester -Path ./tests -CI"`.

- [x] **3.3 Cross-runtime live proof (`owner`)**
  - Execute clean end-to-end runs on Windows PowerShell 5.1, PowerShell 7+, and Azure Cloud Shell against at least one real non-greenfield AVD environment (written cost estimate and explicit `go batch <id> $<total>` required if any new Azure resources are deployed).
  - Record every discrepancy discovered as a lesson in `avd-second-brain` and a Pester guard test in this repo.
  - **Verify:** Completed on `v1.3.0` (`2026-12-22`) across Windows PowerShell 5.1, PowerShell 7+, and Azure Cloud Shell against a standalone `lab.bicepparam` deployment (`1x Standard_D2as_v6`, `centralus`), followed by teardown verification; follow-up fixes landed in PR #176 (PS 5.1 >260-char path IO) and this PR (collector stdout row-count suppression and `kerberosStoragePrincipalsReady` admin-consent / cloud-group-SID checks).

---

## Community-Showcase Readiness Gate (Exit Checklist)

Do not treat `avd-current-state` as ready for broad community promotion until every line below passes:

- [x] Phase 1 items 1.1–1.5 merged (clean encoding, full `Get-Help -Full`, provenance footer + `Report Complete` trailer, synthetic sample HTML reports, unambiguous front-door behavior).
- [x] Phase 2 items 2.1–2.5 merged (dual-tier discovery, brownfield `AvdRebuildMap`, `signatures/vendors.json`, validator/drift brownfield checks, and `docs/companion-discovery.md`).
- [x] Phase 3 items 3.1–3.3 verified (large-sub pagination, zero red-wall degradation on partial RBAC, live proof on PS 5.1 + PS 7+ + Cloud Shell).
- [x] CI green on `main`:
  - `pwsh -c "Invoke-ScriptAnalyzer -Path ./avd_current_state_facts.ps1 -Settings ./PSScriptAnalyzerSettings.psd1 -EnableExit"`
  - `pwsh -c "Invoke-Pester -Path ./tests -CI"`
  - `node --test "tests/portal/*.test.mjs"`
