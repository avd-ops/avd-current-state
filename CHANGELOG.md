# Changelog

All notable changes, in the format of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). New lines come from the `Changelog:` line in each merged pull request's body; earlier history is in the merged pull requests.

## Unreleased

### Breaking (planned for v2.0.0)

- Planned safety default changes for v2.0.0:
  - Replace automatic PowerShell module installation with explicit opt-in `-AutoInstallModules` (fail-clear guidance by default when required modules are missing).
  - Document and treat `-Cloud usgov` explicitly as Preview until live US Government validation completes.
  - Replace the GitHub Pages root redirect stub behavior with the consolidated portal redirect posture.

### Added

- Single-source root `VERSION` file consumed by `avd_current_state_collector.ps1`, `avd_current_state_facts.ps1`, `avd_deployment_validator.ps1`, and `avd_current_state_drift.ps1`, plus `tests/Version.Tests.ps1`.
- Reference documentation (`docs/reference/*.md`) for all 15 top-level PowerShell scripts and automatic discovery in `.github/workflows/hygiene.yml`.
- GitHub community profile files (`CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `.github/ISSUE_TEMPLATE/bug_report.yml`, `.github/ISSUE_TEMPLATE/feature_request.yml`, and `.github/PULL_REQUEST_TEMPLATE.md`).

### Changed

- Updated `.github/workflows/release-local.yml` to `Release toolkit` with $0/mo unsigned-with-attestation releases (removed `azure/artifact-signing-action`, scoped `id-token: write` to the attestation job only, added `retention-days: 14` on `upload-artifact`, and added `--prerelease` handling for prerelease tags).
- Replaced remaining retired disclaimer wording in repo-owned scripts, docs, portal files, and tests with `profiles.readonly` wording aligned with `site/assets/disclaimer.json`.
- Updated `README.md` Quickstart to use pinned Release ZIP downloads with `gh attestation verify` and SHA-256 verification, fixed all 37 box-drawing mojibake lines, removed archived repo promotions in favor of active `avd-swarm` and `avd-benchmark`, clarified Hero vs. Secondary/Preview features, and documented optional `Microsoft.Graph.Authentication` read-only scopes and `az` CLI prerequisites.

### Removed

- Deleted `.github/workflows/dependabot-auto-merge.yml` to enforce owner-merge-only governance and eliminate `startup_failure` checks.

### Fixed

- Fixed CodeQL `js/incomplete-multi-character-sanitization` alert in `tests/portal/site.test.mjs` without weakening assertions.

## [1.7.0] - 2026-12-28

### Added

- Offline AVD As-Built documentation report engine (`Export-AvdAsBuiltReport.ps1`, `lib/AvdAsBuilt.psm1`, `lib/AvdDocx.psm1`, `lib/report/as-built.css`) generating Markdown (`as-built.md`), strict zero-JS offline HTML (`as-built.html`), and pure-PowerShell OOXML Word (`as-built.docx`) with fail-closed secret scrubbing, streaming ZIP/SVG containment, and zero external modules (`docs/as-built-report-spec.md`) (#210, #213).
- Collector integration (`avd_current_state_collector.ps1 -AsBuilt` invoked after `manifest.json` and ZIP creation with single non-duplicate output placement and fail-loud exit, plus `$script:CollectorVersion` provenance), unified front-door dispatch (`avd_current_state.ps1 -Routine asbuilt`), deterministic synthetic sample preview (`examples/sample-as-built.html` with automated leak scan), reference doc (`docs/reference/Export-AvdAsBuiltReport.md`), and threat-model coverage (`docs/threat-model.md`) (#210, #213).
- Phase 2 offline multi-view architecture diagrams (`Export-AvdDiagram.ps1`, `lib/AvdDiagram.psm1`, shared C11 pseudonymization in `lib/AvdPseudonym.psm1`), Word DrawingML `asvg:svgBlip` with pure-PowerShell PNG fallback (`lib/AvdDocx.psm1`), auto-diagram embedding in `Export-AvdAsBuiltReport.ps1`, and deterministic diagram samples (`examples/sample-diagrams/`) (#217, #218).
- Wave 2A Azure Local and AVD Hybrid support (ADR 0069): 4-way `hostPlacement` in C11/C20 facts (`avd_current_state_facts.ps1`), `standing: guarded` RBAC collector helper (`avd_current_state_collector.ps1`), six hybrid validator checks (`avd_deployment_validator.ps1`), Arc compute classification (`lib/AvdAnyEstate.psm1`), and hybrid status surface (`site/status/status.js`) (#220).
- Built-in AVD Azure Policy name capture in collector/facts and coverage checks in `avd_deployment_validator.ps1` (`tests/AvdPolicyBuiltIns.Tests.ps1`) (#222).
- Portal and status UI coverage for ADR 0061 design scopes and ADR 0067 governance surfaces (`site/portal/`, `site/status/`, `tests/portal/adr0061-ui.test.mjs`) (#212).
- Guidance triad, `changeImpact` badge, and `disables` callouts in the interrogation UI (`site/interrogate/`) (#215).

### Changed

- Re-pinned vendored `assess/` and `contracts/` bundles to `avd-assess@v5.8.0` (commit `10ac7885`, interrogation pack v1.1.0) (#215, #216).
- Adopted vendored `site/assets/disclaimer.json` `readonly` notice profile across static pages, reports, docs, and samples with `scripts/sync-disclaimer.mjs` and `hygiene.yml` enforcement (#214).
- Documented `Invoke-ScriptAnalyzer` single-string `-Path` usage in `AGENTS.md` (#219) and added retry/advisory handling to `lz-parameters` checks in `.github/workflows/test.yml` (#221).

### Fixed

- Packaged `Export-AvdAsBuiltReport.ps1` in `scripts/Build-AvdToolkitRelease.ps1` and fixed a Windows PowerShell 5.1 single-subnet `StrictMode` edge case in `lib/AvdAnyEstate.psm1` (#213).
- Widened diagram channels, rendered edge labels as top-layer pills, and fixed gateway transit and management group ordering in `lib/AvdDiagram.psm1` (#218).

## [1.6.0] - 2026-12-27

### Added

- Presence-only C37 governance tags in `avd_current_state_facts.ps1` and `avd-assess@v5.6.0` pin (#209).
- `entra.subscribedSkus`, `vmSkuMixed`, and 7-surface `isolationEdges` emission in `avd_current_state_collector.ps1` (#208).
- Root `llms.txt` for agent-readiness parity (#207).

### Changed

- Hardened Assess and Status portals for Workbench Eligible #2 fold (#206).
- Extracted `site/interrogate/interrogate.css`, dropped `unsafe-inline` from CSP, and updated the header switcher (#205).
- Synced `avd-assess` pin to `v5.5.0` and `reusable-docs-check` pin to `ec800dea` (#204).

## [1.5.0] - 2026-12-24

### Added

- Wired C19 v2, Mode B workbench parity, and `avd-assess@v5.4.0` pin for interrogation and assessment (#203).
- Added Deploy tab to the 6-tab header switcher in the portal (#201).

### Changed

- Synced reusable workflow pins, hardened checkout credentials, and enabled `check-workflows` (#202).
- Simplified affiliation disclaimer to employer or Microsoft (#200).

## [1.4.0] - 2026-12-23

### Added

- Deterministic AVD design interrogation engine Mode A (`lib/AvdInterrogation.psm1`, `tests/Interrogation.Tests.ps1`), vendored interrogation pack, pure ES module `site/interrogate/interrogate-core.mjs` with bit-identical RFC 8785 (JCS) parity to Python, SRI/WebCrypto-hardened `site/interrogate/` UI with strict CSP and volatile-only storage (`tests/portal/interrogate.test.mjs`, Gate 13), and `.mjs`/`.sha256`/`_headers` MIME mappings in `lib/AvdPortalPublish.psm1`.
- The assessment portal's phase 4: a Report a problem button that redacts in the browser with the avd-ops portal engine's `redact.js` (engine 1.1, vendored with `site/assets/engine.lock.json`) and opens GitHub's new-issue form, and `avd_portal_publish.ps1`, which publishes your own copy of the page to Static Web Apps Free or a storage static website after checking allowed-locations policy, pins the repo and ref its commands run (`site/portal/portal-config.js`), and removes only what it made.
- `avd_current_state_drift.ps1`, the read-only drift check (docs/drift-spec.md phase 1): compares the landing zone's last deployment with its rebuild map, attributes every change from the Resource Graph change log and the Activity Log (deployment correlation ID, reviewed automation and run-time rules, or unexplained), and writes `drift-report.md`, `drift-results.json` and `manifest.json` with exit codes 2, 1, 0. Suppression rules hide changes only while their exact digest is approved (at most 90 days), with a weekly digest. `lib/AvdDrift.psm1` (pure functions), `drift/` rules, `checks/catalog.json` with the drift checks against avd-assess's C22 schema (pinned in `checks/PINS.json`), and `samples/drift.yml` for a private repository.
- The assessment portal's Plan stage (phase 3): from the report, the built review and the pinned method's remediation hints (`site/portal/assess-catalog.js`, kept equal to `assess/method.json`), an ordered plan of the Fix rows and every finding nobody reviewed, each citing what good is and naming the landing zone parameter or setting that changes it, or why it is manual; written as `plan.json` (avd-assess contract C24) into Cloud Shell and as `plan.md` for people.
- The collector and the validator also write their report as one offline HTML page in the avd-ops look (`summary.html`, `validation-report.html`; `lib/AvdReport.psm1`, `lib/report/report.css`): inlined design system, fonts and logo, no script, a CSP that allows no network request, light and dark, print and PDF friendly, and the same content as the Markdown. `Get-AvdcsMermaidTheme` gives the estate diagram writer the same look from the tokens (docs/diagram-spec.md section 5.3).
- `avd_current_state_facts.ps1 -Assess [-IntakePath]` runs the pinned avd-assess method over the snapshot and writes `avd-assessment-<timestamp>.json` (C21) beside it, prints the pillar scores, outcome counts and decision readiness, and names the report in the state line (`assessment`).
- The assessment method runner (avd-assess phase 4, first part): `assess/` with avd-assess's `method.json` and `index.json` pinned in `assess/PINS.json`, and `lib/AvdAssess.psm1`, the pure evaluator (`pass`, `warn`, `gap`, `unknown`), pillar scoring and decision readiness that build the C21 assessment report. Offline tests cover all four outcomes and validate the report against C21.
- The assessment portal's Review stage (phase 2): load an `assessment.json`, decide each finding (fix, accept or defer, with a reason code), carry forward decisions from an earlier review whose outcome didn't change, and write `review.json` (avd-assess contract C23) into Cloud Shell; private notes per finding go into the notes file.
- The assessment portal (`site/portal/`, phase 1 of `docs/assessment-portal-spec.md`): Collect, Discover (writes `intake.json`, C19, and private discovery notes) and Analyze, published to GitHub Pages; the collector, the facts script and the validator end with an `AVDCS-STATE` line the page reads (`lib/AvdPortalState.psm1`).
- The validator's post-deployment session host VM checks report image consistency: PASS when every host in a pool runs one image (gallery version, or marketplace build by its exact version), WARN when they differ, which is expected only while a blue/green rotation is in progress.
- The validator's image checks report the Windows Desktop Optimization Tool (WDOT) pin a gallery image version records (`avdlz-wdot`, `avdlz-wdot-profile` tags), and recommend WDOT when none is recorded.
- The second brain's docs consistency check on every PR (`.github/workflows/docs.yml`, pinned), reference pages for the entry points in `docs/reference/`, and the README's entry point table.

### Changed

- The vendored contracts and the assess method move from a commit pin to avd-assess's first release, `v1.0.0` (commit `052c6ea`): both PINS files gain `release` and `manifest` (the SHA-256 of the release's `datapackage.json`, vendored in `assess/`), the release's PowerShell bundle verifier is vendored as `assess/AvdAssessBundle.psm1`, and a test checks every copy against the manifest. The method gains the operations pillar's two policy checks, the fact register gains 100 specified facts (none removed, register version 1), and every schema gains its `$id`. Nothing is fetched at run time.
- The vendored avd-ops design system moves to 2.2.0 (`ds-v2.2.0`, avd-ops commit `78af4f2`), adding the lockup SVGs.
- The vendored contracts and the assess method are re-pinned to avd-assess commit `a5f4df1`: the fact register gains the map's 31 specified facts and marks `c11.hostPool.loadBalancer` and `c11.logAnalytics.retentionDays` built (the snapshot already carries both, and the tests now check them), and `index.json` gains the map index. `method.json` and the schemas are unchanged.
- The vendored contracts (`contracts/`) are pinned to avd-assess commit `a4e5827` (source now `avd-ops/avd-assess`) and gain the C19 intake, C20 method and C21 assessment schemas; the fact register and the C11 schema are unchanged.
- The validator's policy checks expand initiative (policy set) assignments: each member's effect is resolved through the initiative and assignment parameters, allowed-locations and allowed-SKU members are compared against the target like direct assignments, deny effects in DoNotEnforce assignments are reported apart as not blocking, and parameterized effects on direct assignments are now resolved too (before, only a hard-coded `deny` was found).
- The vendored contracts (`contracts/`) move to avd-second-brain commit `fccd644`: the fact register gains the group-behavior privacy class and its facts.
