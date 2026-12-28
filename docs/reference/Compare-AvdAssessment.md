# Compare-AvdAssessment.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Compares two C21 assessment reports (avd-assessment-*.json) for H1.3 / H1.4 score parity.

Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author's employer or Microsoft. Offline, read-only tool. Reads two avd-assessment/v1 or avd-assessment/v2 JSON files, compares method metadata, pillar scores and coverage, plane coverage and scores, and every per-check outcome, and prints any divergent check IDs. Exit codes: 0 = exact parity across method, pillars, planes, and every check outcome 1 = score, coverage, or per-check divergence found 2 = invalid input or unreadable report

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-ReferencePath` | string | yes |  | Path to the baseline/reference avd-assessment-*.json (C21) file. |
| `-CandidatePath` | string | yes |  | Path to the second/replicated avd-assessment-*.json (C21) file. |
| `-Json` | switch | no |  | Emit the structured parity diff as JSON instead of human-readable text. |
| `-PassThru` | switch | no |  | Return the parity diff object in addition to printing the summary. |

## Examples

```powershell
.\Compare-AvdAssessment.ps1 -ReferencePath .\run1\avd-assessment-1.json -CandidatePath .\run2\avd-assessment-2.json
```
