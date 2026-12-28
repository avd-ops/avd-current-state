# Export-AvdSecurityPosture.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Exports C34 (avd-security-posture/v1) from an avd-current-state C11 facts bundle.

Reads an avd-current-state-facts/v1 JSON file (-FactsPath) or hashtable/object (-Facts) and emits a redacted C34 avd-security-posture/v1 report mapped to avd-assess claims. Compatible with Windows PowerShell 5.1 and PowerShell 7+.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-FactsPath` | string | yes |  | Path to an avd-current-state-facts/v1 JSON file to evaluate. |
| `-Facts` | object | yes |  | In-memory avd-current-state-facts/v1 hashtable or object to evaluate. |
| `-OutputPath` | string | no | `''` | Optional output path where the redacted C34 JSON report is written. |
| `-IncludeStaffAiPosture` | switch | no |  | Optional switch to evaluate and emit the five Plane B Staff AI Governance posture checks (Decision 0057). Omitted by default to preserve existing summary counts. |
| `-StaffAiGraphPosture` | object | no | `$null` | Optional read-only Graph, Intune, Entra, or Purview posture object or hashtable for Plane B Staff AI checks. Passing this object enables Plane B evaluation; omitted or null fields report unknown (never false-pass). |
