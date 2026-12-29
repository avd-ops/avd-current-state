# Export-AvdInsightsUsage.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Read-only AVD Insights / Log Analytics KQL exporter that emits a pseudonymous Contract C27 (avd-measured-usage/v1) Tier 2 measured-usage JSON document.

Queries bounded Analytics-only Log Analytics tables (WVDConnections, WVDConnectionNetworkData, WVDCheckpoints, Perf, WVDAgentHealthStatus, and _LogOperation) or reads collected telemetry packages over a 7-to-90-day lookback window (or runs in -SyntheticMode for offline validation), enforces k >= 10 privacy and complementary suppression, computes linear R-7 inclusive percentiles (including memoryPerUserGiB.p99 when samples exist), runs the strict leak guard (Find-AvdBenchmarkLeak), validates against the target Contract C27 schema, and writes the JSON document. Strictly read-only; never modifies any Azure resource and never exports user, machine, domain, IP, ARM ID, or subscription names or IDs.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-OutputPath` | string | no | `''` | Optional output path to write the Contract C27 JSON document. |
| `-InputPath` | string | no | `''` | Optional directory containing exported AVD Insights telemetry JSON files (aliases: PackagePath, Directory). |
| `-Connections` | object[] | no | `@()` | Optional in-memory WVDConnections row array. |
| `-NetworkData` | object[] | no | `@()` | Optional in-memory WVDConnectionNetworkData row array. |
| `-Perf` | object[] | no | `@()` | Optional in-memory Perf row array. |
| `-Checkpoints` | object[] | no | `@()` | Optional in-memory WVDCheckpoints row array. |
| `-EstateId` | string | no | `'est-3fa2c1d0'` | Pseudonymous estate identifier matching ^est-[0-9a-f]{8}$ (default: est-3fa2c1d0). |
| `-SourcePoolId` | string | no | `'hp-89ab12cd'` | Pseudonymous source host pool identifier matching ^(hp\|src)-[0-9a-f]{8}$ (default: hp-89ab12cd). |
| `-Region` | string | no | `'eastus2'` | Lowercase Azure region name (default: eastus2). |
| `-LookbackDays` | int | no | `21` | Telemetry lookback window in days (7-90, default: 21). |
| `-WorkspaceId` | string | no | `''` | Optional Log Analytics workspace GUID when querying live Azure Monitor telemetry. |
| `-SyntheticMode` | switch | no |  | Generate synthetic offline telemetry instead of reading files or querying Azure. |
| `-GpuRequired` | switch | no |  | Flag indicating the measured workload group requires GPU-capable session hosts. |
| `-VmSizes` | string[] | no | `@()` | Optional array of observed or candidate VM sizes. |
| `-PassThru` | switch | no |  | Return the generated Contract C27 document object in addition to writing -OutputPath. |
| `-MaxRows` | int | no | `50000` | Maximum KQL row cap per query via '\| take <MaxRows>' (100-500000, default: 50000). |
| `-KqlInvoker` | scriptblock | no | `$null` | Optional scriptblock accepting ($laBase, $workspaceId, $kqlQuery) for offline or custom Log Analytics KQL execution. |
| `-SchemaPath` | string | no | `''` | Optional path to a Contract C27 measured-usage.schema.json file used to gate additive Wave 1 fields (hasSuppressedSmallCohorts, measurementGate metadata, and per-metric n/quantileMethod). Defaults to contracts/measured-usage.schema.json. |
| `-KeyPath` | string | no | `''` | Optional path to the estate's 32-byte base64 pseudonymization key used for deterministic sourcePoolId hashing. |
| `-ReferenceUtc` | nullable[datetime] | no | `$null` | Optional UTC reference timestamp for deterministic generatedUtc, windowStartUtc, and windowEndUtc calculation. |

## Examples

```powershell
.\Export-AvdInsightsUsage.ps1 -SyntheticMode -OutputPath .\measured-usage.json -ReferenceUtc '2026-12-28T00:00:00Z'
```
```powershell
.\Export-AvdInsightsUsage.ps1 -InputPath .\avd-insights-pkg -KeyPath .\estate.key -OutputPath .\measured-usage.json
```
```powershell
.\Export-AvdInsightsUsage.ps1 -WorkspaceId '00000000-0000-0000-0000-000000000001' -LookbackDays 21 -MaxRows 50000 -OutputPath .\measured-usage.json
```
