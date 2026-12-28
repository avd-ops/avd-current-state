# avd_current_state_collector.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

AVD Current State Collector -- inventories Azure Commercial environments from an Azure Virtual Desktop perspective and produces a portable evidence package.

Discovers all enabled Azure subscriptions (or a filtered subset), validates read access, and collects AVD workload resources plus supporting platform infrastructure. Outputs per-subscription CSV/JSON evidence, a stakeholder-ready summary, a manifest, and a final ZIP archive. This is a current-state inventory tool. It is NOT a production-readiness certification, compliance attestation, or target-state gap analysis.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-SubscriptionNames` | string[] | no |  | Optional. One or more subscription display names to limit scope. When omitted the collector inventories every enabled subscription visible to the authenticated identity. |
| `-OutputPath` | string | no | `(Get-Location).Path` | Optional. Parent directory for the evidence package. Defaults to the current directory. |
| `-Planes` | string[] | no | `@('all')` | Optional. Control planes to collect (all, azure, entra, intune, m365, power-platform). Defaults to @('all'). |
| `-Cloud` | string | no |  | Optional. Target Azure cloud (commercial or usgov). Auto-detected from the active Az context when omitted. |
| `-Mode` | string | no | `'Full'` | Optional. Collection depth: Full (complete evidence package and rebuild artifacts) or Summary (lightweight inventory summary). Defaults to Full. |
| `-Light` | switch | no |  | Optional. Shorthand switch equivalent to -Mode Summary. |
| `-Stamp` | string | no | `''` | Optional. Package date stamp (yyyy-MM-dd) used for summary output naming and status lines. Defaults to today's date. |
| `-IncludeIds` | switch | no |  | Optional. Include Azure resource IDs in summary inventory exports. |
| `-Log` | switch | no |  | Optional. Start a PowerShell transcript (collection-transcript.log) inside the evidence package output folder (never the script directory) and stop it in finally. |
| `-AsBuilt` | switch | no |  | Optional. In Full mode, runs Export-AvdAsBuiltReport.ps1 after manifest.json and the ZIP archive are written to produce offline As-Built documentation (HTML, Markdown, and DOCX). Outputs to '<RootDir>-as-built' beside the ZIP archive (or '<RootDir>/as-built' if no ZIP was created) so files are never duplicated inside the archive. Ignored with a warning in Summary/-Light mode. Exits non-zero on report generation failure while leaving the collected package and ZIP intact. |
| `-AutoInstallModules` | switch | no |  | Optional. When set, permits pinned module installation from PSGallery (Az.Accounts and Az.Resources, without -Force, -AllowClobber, or -SkipPublisherCheck) if a required module is missing. Defaults to check-only mode, which fails fast with copy-paste install commands and air-gapped offline guidance. |

## Examples

```powershell
.\avd_current_state_collector.ps1
```
```powershell
.\avd_current_state_collector.ps1 -SubscriptionNames "Sub-A","Sub-B"
```
```powershell
.\avd_current_state_collector.ps1 -OutputPath "C:\Evidence"
```
