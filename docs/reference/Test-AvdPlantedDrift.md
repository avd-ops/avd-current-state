# Test-AvdPlantedDrift.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Offline, read-only planner and cycle scorer for the H1.5 5-fault planted-drift protocol.

Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author's employer or Microsoft. Read-only tool: makes zero Azure or network calls. -Plan Reads a proposed drift baseline (-BaselinePath from avd_current_state_drift.ps1 -ProposeBaseline) and emits the exact deterministic, non-destructive 5-fault inject and revert az rest commands defined in drift/h15-planted-faults.json. -Verify Reads one or more drift-results.json files from faulted and clean/reverted cycles and checks 5/5 detection recall and 0 parameter false alarms across every cycle. Exit codes: 0 = plan generated or all cycles passed (5/5 recall, 0 parameter false alarms, 0 post-revert drift) 1 = one or more verification cycles missed a planted fault or reported a parameter false alarm 2 = invalid input or unreadable file

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-Plan` | switch | yes |  | Generate deterministic inject and revert az rest commands for the H1.5 5-fault protocol. |
| `-BaselinePath` | string | yes |  | Path to a proposed drift baseline JSON file produced by avd_current_state_drift.ps1 -ProposeBaseline. |
| `-SubscriptionId` | string | no | `'<subscription-id>'` | Subscription ID placeholder or target value inserted into generated plan commands (default: <subscription-id>). |
| `-NamePrefix` | string | no | `'avdlz'` | Landing zone resource naming prefix (default: avdlz). |
| `-Environment` | string | no | `'dev'` | Landing zone environment name: dev (default), test, or prod. |
| `-Verify` | switch | yes |  | Score one or more faulted and clean/reverted drift-results.json files for recall and false alarms. |
| `-FaultedResultsPath` | string[] | yes |  | Paths to drift-results.json files collected during faulted cycles. |
| `-CleanResultsPath` | string[] | no | `@()` | Optional paths to drift-results.json files collected during clean or post-revert cycles. |
| `-Json` | switch | no |  | Emit the plan or verification summary as JSON instead of human-readable text. |

## Examples

```powershell
.\Test-AvdPlantedDrift.ps1 -Verify -FaultedResultsPath .\c1-faulted\drift-results.json,.\c2-faulted\drift-results.json -CleanResultsPath .\c0-clean\drift-results.json,.\c1-reverted\drift-results.json,.\c2-reverted\drift-results.json
```
