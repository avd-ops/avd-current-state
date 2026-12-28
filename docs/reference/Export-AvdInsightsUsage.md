# Export-AvdInsightsUsage.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Read-only AVD Insights / Log Analytics KQL exporter that emits a pseudonymous Contract C27 (avd-measured-usage/v1) Tier 2 measured-usage JSON document.

Queries or reads collected WVDConnections, WVDConnectionNetworkData, WVDCheckpoints, and Perf telemetry over a 7-to-90-day lookback window (or runs in -SyntheticMode for offline validation), computes pseudonymous per-group concurrency, CPU, memory, IOPS, logon duration, and regional RTT percentiles, runs the strict leak guard (Find-AvdBenchmarkLeak), validates against contracts/measured-usage.schema.json, and writes the Contract C27 JSON document. Strictly read-only; never writes or modifies any Azure resource and never exports user, machine, domain, IP, or subscription names or IDs.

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
| `-WorkspaceId` | string | no | `''` | Optional Log Analytics workspace ID when querying live Azure Monitor telemetry. |
| `-SyntheticMode` | switch | no |  | Generate synthetic offline telemetry instead of reading files or querying Azure. |
| `-GpuRequired` | switch | no |  | Flag indicating the measured workload group requires GPU-capable session hosts. |
| `-VmSizes` | string[] | no | `@()` | Optional array of observed or candidate VM sizes. |
| `-PassThru` | switch | no |  | Return the generated Contract C27 document object in addition to writing -OutputPath. |
