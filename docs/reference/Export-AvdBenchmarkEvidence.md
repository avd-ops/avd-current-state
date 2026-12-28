# Export-AvdBenchmarkEvidence.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Exports collected read-only AVD Insights / Log Analytics telemetry into a redacted Contract C25 (avd-benchmark-result/v2) Tier 2 observational benchmark JSON bundle.

Pure, offline-testable exporter for Tier 2 observational benchmarks (avd-ops docs/benchmark-platform-spec.md). Reads WVDConnections, WVDConnectionNetworkData, Perf, and WVDAgentHealthStatus over a 7-to-30-day lookback window (filtered to working hours), computes aggregate percentile distributions (p50, p90, p95, p99), bands host and session counts (1-2, 3-9, 10-25, 26-100, 100+), evaluates the experience gate against baseline thresholds (RTT < 150ms, session input delay < 150ms), and runs a strict leak scan before writing the Contract C25 JSON file. Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-InputPath` | string | no | `''` | Optional collector directory containing exported AVD Insights telemetry JSON files (aliases: PackagePath, Directory). |
| `-OutputPath` | string | no | `''` | Optional output path to write the redacted Contract C25 JSON bundle. |
| `-Connections` | object[] | no | `@()` | Optional in-memory WVDConnections row array. |
| `-NetworkData` | object[] | no | `@()` | Optional in-memory WVDConnectionNetworkData row array. |
| `-Perf` | object[] | no | `@()` | Optional in-memory Perf row array. |
| `-AgentHealth` | object[] | no | `@()` | Optional in-memory WVDAgentHealthStatus row array. |
| `-Source` | string | no | `'estate'` | Benchmark source classification: estate (default), lab, or sandbox. |
| `-Consent` | bool | no | `$true` | Boolean flag indicating operator consent for benchmark export (default: $true). |
| `-VmSku` | string | no | `''` | Session host VM SKU name (for example, Standard_D4ads_v5). |
| `-Vcpu` | int | no | `0` | Session host vCPU count. |
| `-MemoryGiB` | double | no | `0` | Session host memory in GiB. |
| `-OsDiskType` | string | no | `'Premium_LRS'` | OS disk storage SKU (default: Premium_LRS). |
| `-JoinType` | string | no | `''` | Session host identity join type label. |
| `-ProfileStorageSku` | string | no | `''` | FSLogix profile storage SKU label. |
| `-ProfileAuth` | string | no | `''` | FSLogix profile storage authentication method label. |
| `-SmbChannelEncryption` | string | no | `''` | SMB channel encryption level label. |
| `-NetworkEgress` | string | no | `''` | Network egress topology label. |
| `-WorkloadClass` | string | no | `''` | Workload classification label. |
| `-WindowDays` | int | no | `7` | Lookback window in days (1-365, default: 7). |
| `-WorkingHoursStart` | string | no | `'07:00'` | Start of working hours in HH:mm format (default: 07:00). |
| `-WorkingHoursEnd` | string | no | `'19:00'` | End of working hours in HH:mm format (default: 19:00). |
| `-WorkingDays` | string[] | no | `@('Mon', 'Tue', 'Wed', 'Thu', 'Fri')` | Array of working day abbreviations (default: Mon-Fri). |
| `-IntakePath` | string | no | `''` | Optional C19 intake.json path supplying workingHours overrides and redaction names. |
| `-FilterWorkingHours` | bool | no | `$true` | Boolean flag controlling working-hours filtering (default: $true). |
| `-ReferenceTime` | nullable[datetime] | no | `$null` | Optional anchor timestamp for deterministic lookback evaluation. |
| `-Date` | string | no | `''` | Optional report date string (yyyy-MM-dd). |
| `-AssessCommit` | string | no | `''` | Optional avd-assess commit SHA recorded in provenance metadata. |
| `-PredicatesSha256` | string | no | `''` | Optional SHA-256 digest of benchmark predicates recorded in provenance metadata. |
| `-BatchId` | string | no | `''` | Optional sandbox or benchmark batch identifier. |
| `-RunRecordRef` | string | no | `''` | Optional reference to the benchmark run record. |
| `-RawArtifactSha256` | string | no | `''` | Optional SHA-256 digest of the raw input telemetry artifact. |
| `-LifecycleAttestation` | hashtable | no | `$null` | Optional hashtable carrying lifecycle attestation metadata. |
| `-TelemetryIntegrity` | hashtable | no | `$null` | Optional hashtable carrying telemetry integrity metadata. |
| `-PassThru` | switch | no |  | Return the generated Contract C25 bundle object in addition to writing -OutputPath. |
