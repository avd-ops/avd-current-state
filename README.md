# AVD Current State Toolkit

Part of [avd-ops](https://avd-ops.dev/), the open toolkit for Azure Virtual Desktop.

Read-only PowerShell tooling for Azure Virtual Desktop (AVD) and Windows 365 environments
(**Azure Commercial verified; Azure US Government Preview**). The collector and validator read
configuration through Azure Resource Manager, Azure Resource Graph, and optional read-only
Microsoft Graph endpoints, and write nothing to your cloud estate. Their redacted `C11` facts
and `C21`/`C25` outputs feed active downstream workflows in [avd-swarm](https://github.com/avd-ops/avd-swarm)
and [avd-benchmark](https://github.com/avd-ops/avd-benchmark).

<!-- generated:disclaimer begin -->
> [!WARNING]
> **Read-only community tool. Use at your own risk. No warranty.**
>
> - Built on my own time as an open-source community tool. Not affiliated with, endorsed by or supported by my employer or Microsoft.
> - Designed for read-only inspection of live or lab AVD estates. This output is read-only evidence, not a production-readiness certification, a compliance attestation or a security audit.
> - Provided "as is", without warranty of any kind, under the [MIT License](LICENSE). You use it at your own risk and own any Azure charges incurred.
> - Reports hold details read from your subscription. Share or store them only where that subscription's details may go.
> - **Contributions and forks are welcome and encouraged.** See [Contributing](#contributing).
<!-- generated:disclaimer end -->

## How it connects

| Direction | Repo | Relationship |
|---|---|---|
| Front door | [avd-ops](https://github.com/avd-ops/avd-ops#readme) | Overview, [repo page](https://avd-ops.dev/docs/repos/avd-current-state.html), and [portal](https://avd-ops.app/assess/) |
| Standards | [avd-assess](https://github.com/avd-ops/avd-assess#readme) | Supplies `method.json`, `index.json`, schemas, and `interrogation-pack.json` at a pinned release |
| Downstream | [avd-swarm](https://github.com/avd-ops/avd-swarm#readme) | Consumes redacted `C11` facts through human-approved triage and governance gates |
| Downstream | [avd-benchmark](https://github.com/avd-ops/avd-benchmark#readme) | Pairs live `C25`/`C27` observational exports with controlled synthetic benchmarks |
| Drift target | [avd-landing-zone](https://github.com/avd-ops/avd-landing-zone#readme) | Drift check compares live state against what the landing zone deployed (maintenance mode) |

> **Historical note:** Earlier contract specs (`C1`, `C11`, `C14`) originated in archived read-only
> reference repositories. Active orchestration and benchmarking live in `avd-swarm` and `avd-benchmark`.

### Hero vs. Secondary / Preview Capabilities

- **Hero (core read-only path):** `avd_current_state_collector.ps1` (Commercial verified), `avd_deployment_validator.ps1`, `avd_current_state_facts.ps1` (`-Assess` / `-StatusReport`), `Export-AvdAsBuiltReport.ps1`, and `Export-AvdDiagram.ps1`.
- **Secondary / companion tools:** `avd_current_state.ps1` (unified front door), `avd_current_state_drift.ps1`, `avd_ops_reader.ps1`, `avd_portal_publish.ps1`, `Compare-AvdAssessment.ps1`, `Export-AvdBenchmarkEvidence.ps1`, `Export-AvdInsightsUsage.ps1`, `Export-AvdNetworkingOutputs.ps1`, `Export-AvdSecurityPosture.ps1`, and `Test-AvdPlantedDrift.ps1`.
- **Preview:** `-Cloud usgov` (Azure US Government) support and optional multi-plane Entra/Intune/M365/Power Platform reads beyond Azure ARM.

### Credits

The As-Built documentation generator (`Export-AvdAsBuiltReport.ps1`) draws conceptual inspiration from
**Carl Webster**'s long-running community documentation scripts for Active Directory, Citrix, DNS, and DHCP
(concept-only, zero third-party code reuse). Thank you to Carl Webster and the EUC community for setting the
bar for thorough, operator-ready documentation.

| Script | When to run | What it answers |
|---|---|---|
| [`avd_current_state_collector.ps1`](#current-state-collector) | Any time | *What is in this environment today?* Produces a portable evidence package (add `-AsBuilt` in Full mode to generate offline As-Built docs). |
| [`Export-AvdAsBuiltReport.ps1`](#as-built-documentation-report) | After a collector run | *How do we hand operators and stakeholders a full As-Built document?* Offline Markdown, strict zero-JS HTML, and pure-PowerShell Word (`.docx`) report generator with inline architecture diagrams. |
| `Export-AvdDiagram.ps1` | After a collector run | *How do we draw shareable or editable AVD architecture diagrams offline?* Multi-view static SVG, editable `.drawio`, Mermaid `.mmd`, and 7-state coverage report (redacted by default via `lib/AvdPseudonym.psm1`). |
| [`avd_deployment_validator.ps1`](#deployment-validator) | Before and after an AVD deployment | *Is this subscription ready to deploy, and did the deployment land correctly?* Produces a pass/fail report. |
| [`avd_current_state_facts.ps1`](#facts-snapshot-for-the-brain-and-avd-swarm) | After a collector or validator run | *What can the brain's agents know about this estate?* Turns the packages into one redacted facts snapshot: counts, public values and pseudonyms, no names or IDs. |
| [`avd_current_state_drift.ps1`](#drift-check) | On a schedule, from a private repository | *Does the estate still match what the landing zone deployed, and who changed what?* Reports drift and unexplained changes; changes nothing. |

### Unified Front Door (`avd_current_state.ps1`)

`avd_current_state.ps1` provides one entry point across all routines:

- **Zero arguments (read-only discovery):** returns a hashtable listing `SuggestedRoutines`, `DefaultLocalMode`, `Note`, and ready-to-run `Commands` with zero network calls or sign-in.
- **Resolve without executing:** passing `-Routine collect|validate|facts|assess|asbuilt` returns `@{ Routine; Script; Hint }` so callers can inspect which script will run before invoking it.
- **Direct execution (`-Invoke`):** add `-Invoke` (plus optional `-RoutineArgs @{ ... }`) to execute the target script directly; `-Routine assess -Invoke` automatically adds `-Assess`.
- **Local collector:** `-Routine local -Mode Preflight|Host|Session|Device` runs `Invoke-AvdLocalCollector` directly.

```powershell
# Inspect suggested routines and commands (local, read-only)
./avd_current_state.ps1

# Run the collector directly via the front door
./avd_current_state.ps1 -Routine collect -Invoke -RoutineArgs @{ OutputPath = './out' }
```

## Read-Only by Design

The collector and validator perform discovery only (the facts script reads only local files):

- They call `Get-*` and `Test-*` cmdlets exclusively, and never invoke `New-*`, `Set-*`,
  `Update-*`, `Add-*`, `Remove-*`, `Restart-*`, `Start-*` or `Stop-*` against an Azure resource.
- The collector reads through Azure Resource Graph and REST `GET` requests with
  `Invoke-AzRestMethod`. A Resource Graph query is sent as a `POST`, the one exception, and it
  only reads. Every request the collector makes is listed in [`rebuild/scope.json`](rebuild/scope.json).
- The one `Set-AzContext` call selects the target subscription. It changes local PowerShell
  session state, not Azure.
- Files are written only inside the local output folder.
- The validator's opt-in `-IncludeNetworkProbe` opens a TCP socket to each AVD required
  endpoint and closes it immediately. No payload is sent.

Neither script is a production-readiness certification, a compliance attestation, or a
security audit.

## Prerequisites

- **PowerShell 5.1+** (Windows PowerShell) or **PowerShell 7+** (cross-platform)
- **Azure identity** with at least **Reader** on the target subscriptions
  - `Desktop Virtualization Reader` is recommended for full AVD session host enumeration
  - No write role is needed by either script
- **Azure CLI (`az`)** (optional): used as a fallback for `az rest` in lightweight `-Mode Summary` / `-Light` runs when no `Az.Accounts` session is active, and for local release verification with `gh`
- **Internet access** to the PowerShell Gallery, only if the Az modules are not pre-installed

## Az and Optional Graph Modules

Missing Az modules are installed from PSGallery automatically in current v1.x releases. The exact versions used are
recorded in every output package. (Planned for v2.0.0: explicit opt-in `-AutoInstallModules`.)

| Module | Collector | Validator | Purpose |
|---|---|---|---|
| Az.Accounts | Required | Required | Authentication, subscription and context management; the collector's Resource Graph and REST reads (`Invoke-AzRestMethod`) |
| Az.Resources | Required | Required | Policy and role assignments (collector); resource groups, ARM resources, locks, providers (validator) |
| Az.Compute | — | Required | Virtual machines and extensions; VM SKU catalog and gallery images |
| Az.Network | — | Required | VNets, subnets, NSGs, route tables, public IPs, private endpoints |
| Az.Storage | — | Required | Storage accounts; Azure Files shares |
| Az.DesktopVirtualization | — | Required | Host pools, workspaces, application groups, session hosts |
| Az.OperationalInsights | — | Optional | Log Analytics workspaces |
| Az.RecoveryServices | — | Optional | Recovery Services vaults; backup coverage |
| Az.Monitor | — | Optional | Diagnostic settings |
| Microsoft.Graph.Authentication | Optional | Optional | Multi-plane Entra ID, Intune, and M365 read-only discovery (`-Planes entra,intune,m365`) |

### Optional Microsoft Graph Read-Only Scopes

When collecting Entra ID, Intune, or M365 planes (`rebuild/scope.json`), connect using strictly **read-only** delegated or app scopes. Core scopes include:

- `Directory.Read.All`
- `Policy.Read.All`
- `DeviceManagementConfiguration.Read.All`
- `DeviceManagementManagedDevices.Read.All`

Additional plane-specific read-only scopes listed in [`rebuild/scope.json`](rebuild/scope.json) are `Group.Read.All`, `Application.Read.All`, `RoleManagement.Read.Directory`, `DeviceManagementServiceConfig.Read.All`, `CloudPC.Read.All`, `Organization.Read.All`, and `SharePointTenantSettings.Read.All`.

**Strict write-scope ban:** `Test-AvdReadOnlyToken` refuses tokens carrying any `.ReadWrite.*`, `.Write.*`, `.Manage.*`, or `Directory.AccessAsUser.All` scope or role.

If one of the validator's **optional** modules is unavailable, only its own checks report
`SKIP` and the run continues.

## Quickstart (Pinned Release ZIP)

Do **not** upload a single `.ps1` file on its own: the collector unconditionally imports
`lib/AvdRebuild.psm1`, `lib/AvdPortalState.psm1`, `lib/AvdRebuildMap.psm1`, and `rebuild/scope.json`
from the toolkit directory. Download and verify the full pinned Release ZIP instead.

### Windows (PowerShell 7+) — verify before unblock

```powershell
$tag = 'v1.7.0'
$base = "https://github.com/avd-ops/avd-current-state/releases/download/$tag"
Invoke-WebRequest -Uri "$base/avd-current-state-toolkit.zip" -OutFile './avd-current-state-toolkit.zip'
Invoke-WebRequest -Uri "$base/avd-current-state-toolkit.zip.sha256" -OutFile './avd-current-state-toolkit.zip.sha256'

# 1. Verify GitHub build provenance attestation (requires GitHub CLI `gh`)
gh attestation verify './avd-current-state-toolkit.zip' -R avd-ops/avd-current-state

# 2. Verify SHA-256 checksum
$expected = ((Get-Content -LiteralPath './avd-current-state-toolkit.zip.sha256' -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
$actual = (Get-FileHash -LiteralPath './avd-current-state-toolkit.zip' -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) { throw "SHA-256 mismatch: expected $expected, got $actual" }

# 3. Unblock and extract only after verification passes
Unblock-File -LiteralPath './avd-current-state-toolkit.zip'
Expand-Archive -LiteralPath './avd-current-state-toolkit.zip' -DestinationPath './avd-current-state' -Force
Set-Location './avd-current-state'
./avd_current_state_collector.ps1
```

### Azure Cloud Shell (`curl` + `unzip`)

Both scripts detect Cloud Shell automatically:

- **Output defaults to `~/clouddrive/`** so the package survives the session. Override with `-OutputPath`.
- **Authentication is pre-established** — the existing context is detected and the login prompt skipped.
- **Az modules are pre-installed** — already-available modules are not reinstalled.

```bash
TAG="v1.7.0"
BASE="https://github.com/avd-ops/avd-current-state/releases/download/$TAG"
mkdir -p ~/clouddrive/avd-current-state && cd ~/clouddrive/avd-current-state
curl -fsSL "$BASE/avd-current-state-toolkit.zip" -o avd-current-state-toolkit.zip
curl -fsSL "$BASE/avd-current-state-toolkit.zip.sha256" -o avd-current-state-toolkit.zip.sha256
sha256sum -c avd-current-state-toolkit.zip.sha256
unzip -o avd-current-state-toolkit.zip -d toolkit
cd toolkit
pwsh -NoProfile -File ./avd_current_state_collector.ps1
```

Output appears under `~/clouddrive/`, downloadable from the Cloud Shell file browser or via
the `download` command.

> **Timeout note:** Cloud Shell sessions idle-timeout after 20 minutes. Collection activity
> keeps the session alive, but avoid backgrounding the browser tab mid-run.

---

## Current State Collector

`avd_current_state_collector.ps1` inventories an Azure environment from an **AVD
perspective** and produces a portable evidence package with a stakeholder-ready summary.

### What It Does

Authenticates, discovers subscriptions, validates read access, and inventories AVD workload
resources plus supporting platform infrastructure. It produces:

- Per-subscription **CSV and JSON** evidence files for every collected dataset
- Per-subscription **`rebuild/`** folder: the full Azure objects a landing zone rebuild needs, one JSON file per resource type (`rebuild/resources/`) and per REST read (`rebuild/rest/`), as listed in [`rebuild/scope.json`](rebuild/scope.json). The CSV and JSON datasets are built from the same rows. Secrets (registration tokens, keys, signed URLs, protected parameters) are never written; a rebuild recreates them, and a final scan refuses to write a file that still looks like one. `rebuild/rebuild-map.json` maps each host pool onto the avd-landing-zone parameters (pinned in [`rebuild/lz-parameters.json`](rebuild/lz-parameters.json)), each with a status (found, derived, secret, deployTime, ambiguous, unexpressible, unknown), its value and its evidence; it holds names and IDs, so it stays in the private package. See [docs/rebuild-fidelity-spec.md](docs/rebuild-fidelity-spec.md)
- A **summary.md** with executive summary, AVD workload overview, architecture observations, and stakeholder takeaways, and **summary.html**, the same summary as one page in the avd-ops look (see [HTML reports](#html-reports))
- A **manifest.json** documenting package contents, subscription outcomes, and collection metadata
- Az module version records (**az-module-versions.csv** / **az-module-versions.json**)
- A final **ZIP archive** of the entire evidence package

For resources outside Azure `Reader` scope (on-premises Active Directory, DNS, GPOs, and non-Azure VDI broker internals), see [docs/companion-discovery.md](docs/companion-discovery.md) for optional operator-run companion discovery references (links only, zero third-party code reuse).

It is a current-state inventory tool, not a target-state gap analysis or design
recommendation engine.

### Usage

#### Default — all subscriptions

```powershell
.\avd_current_state_collector.ps1
```

Discovers and inventories **every enabled subscription** visible to the authenticated
identity. No subscription names are required.

#### Filter by subscription name

```powershell
.\avd_current_state_collector.ps1 -SubscriptionNames "Subscription-A", "Subscription-B"
```

Names that are not found or not enabled produce a warning and are skipped.

#### Custom output location

```powershell
.\avd_current_state_collector.ps1 -OutputPath "C:\Evidence"
```

#### Combined

```powershell
.\avd_current_state_collector.ps1 -SubscriptionNames "Subscription-A" -OutputPath "D:\Assessments"
```

#### Lightweight daily snapshot (`-Mode Summary` / `-Light`)

```powershell
.\avd_current_state_collector.ps1 -Mode Summary -OutputPath "D:\Snapshots"
# or:
.\avd_current_state_collector.ps1 -Light -Stamp "2026-11-13" -OutputPath "D:\Snapshots"
```

Uses Azure Resource Graph and ARM REST (`Invoke-AzRestMethod`, or `az rest` when no `Az.Accounts`
session is active) to emit compact `<stamp>-inventory.md` and `<stamp>-inventory.json` files
with a one-line summary (`"<N> host pool(s), <N> session host(s), <N> ARM resource(s)"`) while
skipping heavy per-resource exports, role/policy enumerations, and ZIP packaging. Subscription and
tenant IDs are omitted by default unless `-IncludeIds` is passed.

### Run Sequence

1. Detects Azure Cloud Shell and defaults output to `~/clouddrive/` for persistence
2. Authenticates to Azure Commercial (`AzureCloud`) — prompts for login only if no active context exists
3. Discovers all enabled subscriptions visible to the identity
4. Validates lightweight read access per subscription before full collection
5. Skips inaccessible subscriptions with a warning, without halting the run
6. Collects all datasets per accessible subscription
7. Generates the summary, manifest and ZIP

### Output Package

```
avd-current-state-20260617T143022/
├── az-module-versions.csv
├── az-module-versions.json
├── summary.md
├── summary.html
├── manifest.json
├── Subscription_A/
│   ├── resource-groups.csv / .json
│   ├── arm-resources.csv / .json
│   ├── virtual-networks.csv / .json
│   ├── subnets.csv / .json
│   ├── nsgs.csv / .json
│   ├── nsg-rules.csv / .json
│   ├── route-tables.csv / .json
│   ├── public-ips.csv / .json
│   ├── virtual-machines.csv / .json
│   ├── vm-extensions.csv / .json
│   ├── storage-accounts.csv / .json
│   ├── key-vaults.csv / .json
│   ├── log-analytics-workspaces.csv / .json
│   ├── recovery-services-vaults.csv / .json
│   ├── private-endpoints.csv / .json
│   ├── policy-assignments.csv / .json
│   ├── role-assignments.csv / .json
│   ├── avd-host-pools.csv / .json
│   ├── avd-workspaces.csv / .json
│   ├── avd-application-groups.csv / .json
│   └── avd-session-hosts.csv / .json
├── Subscription_B/
│   └── (same structure)
└── avd-current-state-20260617T143022.zip
```

### Collected Datasets

#### AVD workload (primary)

| Dataset | Description |
|---|---|
| avd-host-pools | Host pool type, load balancer, session limits, validation flag, Start VM on Connect, RDP properties |
| avd-workspaces | Workspace names, friendly names, linked application groups |
| avd-application-groups | App group type, linked host pool, friendly name |
| avd-session-hosts | Per-host-pool session hosts with status, agent version, OS version, heartbeat, assigned user |

#### Supporting platform

| Dataset | Description |
|---|---|
| resource-groups | All resource groups with location, state, tags |
| arm-resources | Full ARM resource inventory (type, location, resource group, tags) |
| virtual-networks | Address spaces, DNS, subnet count, DDoS protection |
| subnets | Address prefixes, NSG/route table associations, service endpoints, delegations |
| nsgs | Network security groups with rule counts |
| nsg-rules | Individual security rules (direction, priority, access, protocol, source/destination) |
| route-tables | UDR configuration including BGP propagation and route summaries |
| public-ips | Allocation method, SKU, associated resource |
| virtual-machines | Size, OS, image reference, power state, data disks, extensions, tags |
| vm-extensions | Per-VM extensions with publisher, type, version, provisioning state |
| storage-accounts | Kind, SKU, access tier, TLS, public access, network rules, large file shares |
| key-vaults | Soft delete, purge protection, SKU |
| log-analytics-workspaces | SKU, retention, customer ID |
| recovery-services-vaults | Vault type, provisioning state |
| private-endpoints | Subnet, VNet, target resource, group IDs, connection status |
| policy-assignments | Display name, definition, scope, enforcement mode |
| role-assignments | Principal, role, scope, object type |

---

## Deployment Validator

`avd_deployment_validator.ps1` answers two questions with a structured pass/fail report:

- **Preflight** — is this subscription, region, network, storage, image and policy posture
  ready to *receive* an AVD deployment? Run it **before** you deploy.
- **PostDeployment** — did the deployment actually land correctly? Run it **after** you deploy.

Both modes live in one script so they share the same check framework, report format and
evidence package. Use `-Mode Both` to run them back to back.

The checks are becoming one definition that avd-landing-zone carries as a pinned copy and adds its
fixes to, with the avd-assess method running through the same evaluator
([spec](docs/checks-spec.md)).

Every parameter except `-Mode` is optional. Checks whose inputs are missing report `SKIP`
with a note on what to supply, so a bare `.\avd_deployment_validator.ps1` still runs and
tells you what it could not evaluate.

### Usage

#### Preflight — before deploying

```powershell
.\avd_deployment_validator.ps1 -Mode Preflight `
    -Location eastus2 `
    -ResourceGroupName rg-avd-prod `
    -VirtualNetworkName vnet-avd -SubnetName snet-avd-hosts `
    -SessionHostCount 20 -SessionHostVmSize Standard_D4ads_v5 `
    -StorageAccountName stavdfslogix01 -FileShareName profiles `
    -LogAnalyticsWorkspaceName law-avd `
    -DomainName contoso.com
```

#### Post-deployment — after deploying

```powershell
.\avd_deployment_validator.ps1 -Mode PostDeployment `
    -ResourceGroupName rg-avd-prod `
    -HostPoolName hp-avd-prod `
    -SessionHostCount 20 `
    -StorageAccountName stavdfslogix01 -FileShareName profiles `
    -SubnetName snet-avd-hosts
```

Omit `-HostPoolName` to validate **every** host pool in the subscription.

#### Both phases from a config file

```powershell
.\avd_deployment_validator.ps1 -ConfigPath .\avd-validation.config.json
```

Copy [`avd-validation.config.example.json`](avd-validation.config.example.json) as a
starting point. Any config key can be overridden on the command line — explicit parameters
always win. Keys beginning with `_` are treated as comments.

### Parameters

| Parameter | Mode | Purpose |
|---|---|---|
| `-Mode` | both | `Preflight` (default), `PostDeployment`, or `Both` |
| `-SubscriptionName` / `-SubscriptionId` | both | Subscription to validate. Defaults to the current context |
| `-Location` | preflight | Session host region. Drives region, SKU, quota and image replication checks |
| `-MetadataLocation` | preflight | AVD control plane region. Defaults to `-Location` |
| `-ResourceGroupName` | both | Target resource group / host pool resource group |
| `-VirtualNetworkName`, `-VirtualNetworkResourceGroup`, `-SubnetName` | preflight | Session host network |
| `-SessionHostCount` | both | Planned (preflight) or expected (post-deployment) host count |
| `-SessionHostVmSize` | preflight | Planned VM size, e.g. `Standard_D4ads_v5` |
| `-HostPoolName`, `-WorkspaceName`, `-ApplicationGroupName` | both | Naming collision check (preflight); validation scope (post-deployment) |
| `-StorageAccountName`, `-StorageAccountResourceGroup`, `-FileShareName` | both | FSLogix profile storage |
| `-LogAnalyticsWorkspaceName`, `-LogAnalyticsResourceGroup` | preflight | Expected diagnostics destination |
| `-ImageId` | preflight | Compute Gallery image version or definition resource ID |
| `-DomainName` | both | AD DS domain. Enables DNS and LDAP checks |
| `-MaxHeartbeatAgeMinutes` | post | Heartbeat staleness threshold. Default `30` |
| `-IpBufferPercent` | preflight | Subnet IP headroom on top of `-SessionHostCount`. Default `20` |
| `-IncludeNetworkProbe` | both | Opt in to outbound TCP endpoint probes |
| `-ConfigPath` | both | JSON file supplying any of the above |
| `-OutputPath` | both | Report package parent directory |
| `-SkipZip` | both | Do not create a ZIP archive |
| `-FailOnWarning` | both | Return exit code 1 on `WARN` as well as `FAIL` |
| `-PassThru` | both | Emit result objects to the pipeline |

### Result Statuses

| Status | Meaning |
|---|---|
| `FAIL` | Will block deployment, or is actively broken |
| `WARN` | Works, but carries operational or resilience risk |
| `PASS` | Validated as expected |
| `INFO` | Recorded for context; no action implied |
| `SKIP` | Not evaluated — a required input or optional module is missing |

**Exit codes:** `0` = no failures · `1` = one or more `FAIL` (or `WARN` with `-FailOnWarning`)
· `2` = the validator could not run (authentication or subscription resolution failed).

### Preflight Checks

| Category | Checks |
|---|---|
| Identity | Azure Commercial environment, subscription state, Reader access, deployment role coverage, Desktop Virtualization power management role |
| Providers | Registration state of the required and recommended resource providers |
| Region | Target region availability, AVD metadata region support (read live from the resource provider) |
| Capacity | VM SKU availability and restrictions, availability zone support, Hyper-V generation, per-family vCPU quota, total regional vCPU quota, network interface quota. On a family quota failure it names the families in the region that do have headroom, and it warns when the regional ceiling is passed by less than one more host |
| Resource group | Existence, and `ReadOnly` locks that would block deployment |
| Policy | Allowed-locations and allowed-SKU policies compared against the target, deny-effect sweep that expands initiatives and resolves parameterized effects, DoNotEnforce assignments reported apart |
| Network | VNet existence and region match, custom DNS for domain join, peering health, subnet existence, usable IP capacity vs. host count plus buffer, subnet delegation, outbound egress path (NAT gateway / forced tunneling / no default route), NSG rules that would block outbound 443 to the AVD control plane |
| Storage | Account existence, premium tier, identity-based authentication, minimum TLS, large file shares, storage firewall reachability from the session host subnet, file share existence and quota |
| Image | Gallery image version existence, replication into the target region, end-of-life date, generalized OS state, and the [WDOT](https://github.com/The-Virtual-Desktop-Team/Windows-Desktop-Optimization-Tool) pin the version records (the `avdlz-wdot` tag the landing zone's image pipeline writes; INFO when absent) |
| Monitoring | Log Analytics workspace existence and retention |
| Naming | Host pool / workspace / application group name collisions |
| Endpoints | Outbound TCP reachability to the AVD required endpoints (opt-in) |

### Post-Deployment Checks

| Category | Checks |
|---|---|
| Host pool | Type and load balancing (Personal pools must be Persistent), max session limit, validation environment flag, Start VM on Connect, custom RDP properties |
| Registration | Registration token presence and expiry, flagged as a security exposure while live |
| App groups | Application groups linked to the host pool, published to exactly one workspace, `Desktop Virtualization User` role assigned, preferred app group type alignment |
| Session hosts | Registered count vs. expected, availability status, drain mode, heartbeat freshness, agent / SxS stack / OS version drift, agent update state, pool utilization |
| Session host VMs | VM correlation, power state, provisioning state, image consistency (one image per pool; WARN when hosts run different images, which is expected only mid-rotation), availability zone spread, extension provisioning failures, domain join method, monitoring agent coverage, and for Microsoft Entra joined hosts a `Virtual Machine User Login` role assignment |
| Storage | Everything in the preflight storage set, plus SMB data-plane role assignments |
| Scaling | Scaling plan attached and enabled, Start VM on Connect consistency |
| Identity | Desktop Virtualization power management role, graded by whether Start VM on Connect or a scaling plan is actually in use, plus whether a scaling plan has only `Power On` when it needs `Power On Off` |
| Diagnostics | Host pool diagnostic settings and the enabled AVD log categories |
| Resilience | Azure Backup coverage for personal session host VMs |
| Sessions | Active vs. disconnected user sessions |

### Output Package

```
avd-validation-20260919T141120/
├── validation-report.md      # Executive report: summary, failures, warnings, all checks
├── validation-report.html    # The same report as one page in the avd-ops look
├── validation-results.csv    # One row per check
├── validation-results.json   # Same data, structured
├── manifest.json             # Run inputs, verdict and counts, for reproducibility
├── az-module-versions.csv    # Tooling provenance
└── run-log.txt               # Full run log
avd-validation-20260919T141120.zip
```

### HTML reports

The collector and the validator also write their report as one HTML file (`summary.html`, `validation-report.html`) in the avd-ops look: the brand bar, the research notice, results as labeled pills, the verdict as a banner, light and dark following the system, and a light layout when printed or saved as PDF. The page holds exactly what the Markdown report holds. It is built by `lib/AvdReport.psm1` from the pinned design system copy in `site/assets/` (`design-system.lock.json`): the stylesheets, fonts and logo are inlined, it has no script, and its Content-Security-Policy allows nothing from the network, so it opens offline from Cloud Shell (download it), Windows or macOS. A copy of a script run on its own, without `lib/` and `site/` beside it, writes only the Markdown. Like the Markdown report, it names the subscription and the identity that ran it: share it only where those may go.

**Synthetic sample previews** (100% synthetic, zero tenant data, open offline in any browser):

- [`examples/sample-summary.html`](examples/sample-summary.html) — collector summary report with workload overview, `Azure/FederalAVD` accelerator indicators, empty-state warnings, and full provenance footer.
- [`examples/sample-status-report.html`](examples/sample-status-report.html) — redacted `-StatusReport` dashboard built from synthetic `C11` facts and `C21` assessment outcomes with keyed pseudonyms only.
- [`examples/sample-as-built.html`](examples/sample-as-built.html) — full multi-plane As-Built documentation preview (dual-subscription `contoso` estate, embedded multi-view SVG diagrams, sticky TOC, collapsible sections, strict zero-JS CSP, print-to-PDF layout).
- [`examples/sample-diagrams/`](examples/sample-diagrams/) — synthetic multi-view offline diagrams (`sample-avd-logical.svg`, `sample-network-topology.svg`, `sample-estate-hierarchy.svg`, `sample-estate-diagrams.drawio`, and `.mmd` sources).

Regenerate or verify all three previews offline with:

```powershell
pwsh -NoProfile -File ./scripts/Build-AvdSampleReports.ps1 -Check
```

---

## Downstream Consumption (`avd-swarm` and `avd-benchmark`)

This repository is the read-only **sensor** layer for the active `avd-ops` workflow:

- **[avd-swarm](https://github.com/avd-ops/avd-swarm)** consumes redacted `C11` facts (`avd-current-state-facts/v1`) and `C21` assessments (`avd-assessment/v2`) strictly through human-approved triage and governance gates — it never receives raw unredacted collector packages.
- **[avd-benchmark](https://github.com/avd-ops/avd-benchmark)** consumes redacted observational exports from `Export-AvdBenchmarkEvidence.ps1` (`C25`) and `Export-AvdInsightsUsage.ps1` (`C27`) to compare live estate metrics against synthetic baselines.

Earlier estate-vault tooling is retained only as archived read-only reference history. Keep raw unredacted collector/validator packages in your own approved **private** storage.

---

## Drift check

`avd_current_state_drift.ps1` compares a landing zone with what [avd-landing-zone](https://github.com/avd-ops/avd-landing-zone) last deployed and reports, in plain language, what drifted and who changed what ([docs/drift-spec.md](docs/drift-spec.md)). It only reads: the subscription's deployment records, the same Resource Graph and REST reads as the collector, the Resource Graph change log (14 days) and the Activity Log. Fixes go through the landing zone's deploy workflow after a person approves.

- **Declared state:** the parameters of the landing zone's last successful `avdlz-*` subscription deployment (needs Reader on the subscription), or a committed baseline (`-BaselinePath`; `-ProposeBaseline` writes one to review).
- **Attribution:** a change is a landing zone deployment (same correlation ID), the landing zone's own automation ([drift/expected-actors.json](drift/expected-actors.json)), run-time state ([drift/runtime-paths.json](drift/runtime-paths.json)), or unexplained. A user is said as "a user" with the correlation ID, never by name.
- **Rules need approval:** a rule in those two files hides changes only while its exact digest is approved in the operator's private `drift-approvals.json`, for at most 90 days. `-ShowSuppressionDigest` prints each digest and a ready-to-paste approval line; `-Digest` adds a weekly digest of what each rule hid.
- **Exit codes:** 2 couldn't check (never clean), 1 findings, 0 clean. Only 0 may close the drift issue.
- **Schedule:** [samples/drift.yml](samples/drift.yml) is a daily GitHub Actions workflow for the operator's **private** repository: OIDC sign-in as the read-only reader, one issue per environment, no artifacts.

```powershell
git -C ~/avd-current-state pull 2>$null; if (-not $?) { git clone https://github.com/avd-ops/avd-current-state ~/avd-current-state }
Set-Location ~/avd-current-state
pwsh -NoLogo -File ./avd_current_state_drift.ps1 -Environment dev -ConfigPath ~/avd-private/drift
```

## Facts snapshot for avd-swarm and assessment

The packages hold tenant data: subscription and object IDs, resource and user names, IP
addresses, tags. They belong in approved private storage. `avd_current_state_facts.ps1`
produces the redacted form defined as contract `C11` (`avd-current-state-facts/v1`) that
[avd-swarm](https://github.com/avd-ops/avd-swarm) and automated assessment pipelines can safely read.
`avd-swarm` never consumes a raw collector package directly; its governance gate re-reads live
state before any human-approved change.

```powershell
# First run for an estate: -NewKey creates the estate's pseudonymization key
.\avd_current_state_facts.ps1 -PackagePath .\avd-current-state-20261015T091500, .\avd-validation-20261016T100000.zip `
    -KeyPath ..\avd-brain\.brain\facts.key -NewKey

# Later runs: the same key gives the same pseudonyms, so the brain sees trends
.\avd_current_state_facts.ps1 -PackagePath D:\Assessments -KeyPath ..\avd-brain\.brain\facts.key
```

It reads the latest collector run per subscription and the latest validator run per
subscription and mode, offline, and writes `avd-current-state-facts-<timestamp>.json`.

| Kept | Never kept |
|---|---|
| Counts, booleans, regions, VM sizes, marketplace images, SKUs, agent and OS versions, built-in role names, validator check names and statuses | Names, resource and object IDs, user names, IP addresses, tags, RDP property values, check scopes, details and recommendations |
| Subscriptions, host pools and storage accounts as keyed pseudonyms (`hp-3fa2c1d0`) | Custom role names (counted as `other`) |

- **Pseudonyms** are HMAC-SHA256 of the resource ID with the estate's key. Keep the key with
  the vault, never in a repository. Without the key and the IDs, a pseudonym can't be reversed.
- **Fail closed.** A value that doesn't match its field's pattern becomes `other`; a check
  name that contains a collected name becomes `redacted`. If anything that looks like a GUID,
  an email address, a UNC path or an IP address still gets through, the script refuses to
  write the snapshot.
- **One tenant per snapshot.** Packages from two tenants are refused.

The brain checks the snapshot again and files it in the vault:
`scripts/Import-CurrentStateFacts.ps1 -FactsPath <snapshot> -VaultPath <vault> -Apply`.

`contracts/current-state-facts.schema.json` is pinned from [avd-assess](https://github.com/avd-ops/avd-assess) (`contracts/PINS.json`). The tests (`tests/Facts.Tests.ps1`, Pester, offline) build packages full of
names, IDs and addresses and check that none reach the snapshot.

### From inventory to a deployment-ready manifest

After writing the snapshot, the script prints its **manifest coverage**: how many of the
design decisions in a target-state manifest (contract `C14`) this estate's
Azure-side facts can support, and which ones can't be decided from Azure at all:

```
[INFO] Manifest coverage: 5 of 10 design decisions can come from this snapshot (region, network mode, host pool type, application group, power settings).
[INFO]   Identity lane, VM size, Sessions per host, Host count, Profile share quota need measured usage: a Stratusphere UX assessment ...
```

Configuration says what someone set, not what users do. Sizing (VM size, sessions per host,
host count), the profile share and the identity lane need measured demand, concurrency, profile
sizes and app dependencies. An assessment collects them with Liquidware
Stratusphere UX over a 2 to 4 week window (appliances and a license for the window, so it is
priced before it starts), and turns them, together with this snapshot and the collector
package, into a manifest that [avd-landing-zone](https://github.com/avd-ops/avd-landing-zone) deploys. It uses the same estate
key, so its host pool pseudonyms match this snapshot's.

The decisions and facts come from `contracts/fact-register.json`, a byte-identical copy of
avd-assess's fact register (contract C15), pinned with the schema in `contracts/PINS.json`.

### The assessment method

`assess/` holds byte-identical copies of [avd-assess](https://github.com/avd-ops/avd-assess)'s
`method.json` and `index.json` (contract C20), pinned in `assess/PINS.json` to a published avd-assess
release (`release`, its commit, and `manifest`, the SHA-256 of the release's `datapackage.json`,
vendored beside them), with `contracts/` at the same release. `lib/AvdAssess.psm1` runs the method's checks over a snapshot
and an optional `intake.json` (C19) and builds the assessment report (C21): one row per check
(`pass`, `warn`, `gap` or `unknown`, with the pseudonyms it looked at), the pillar scores with
their coverage, and each design decision's readiness. A missing fact makes a subject `unknown`,
never a failure. Nothing is fetched at run time, and none of it needs the brain or avd-swarm. A
method update is a PR that copies the files from a new attested release (avd-assess
`docs/distribution-spec.md` section 9) and updates both PINS files; `tests/Assess.Tests.ps1` fails if a
copy drifts, and runs the vendored bundle verifier (`assess/AvdAssessBundle.psm1`) over every copy
against the manifest. CI also checks the release is published and attested; the run itself never
needs the network or assess.avd-ops.dev.

Run it with the facts script's `-Assess` switch, and give the Discover stage's `intake.json` when
you have one:

```powershell
./avd_current_state_facts.ps1 -PackagePath $out -KeyPath (Join-Path $out 'estate.key') -OutputPath $out -Assess -IntakePath (Join-Path $out 'intake.json')
```

It writes `avd-assessment-<timestamp>.json` beside the snapshot with the same timestamp, and
prints one line per pillar, the count of checks by outcome, and which design decisions the
inputs support, in place of the manifest coverage line above. Before it reads any package, it
refuses a pinned copy in `assess/` or `contracts/` that doesn't match its hash and an intake that
isn't valid C19; an intake for another estate is refused before anything is written, and so is a
report the leak scan flags. The script's output is still the snapshot's path; the report's file
name is in the log and the state line (`assessment`).

---

### As-Built documentation report & architecture diagrams

[`Export-AvdAsBuiltReport.ps1`](docs/reference/Export-AvdAsBuiltReport.md) turns an existing collector directory or `.zip` archive into stakeholder- and operations-ready As-Built documentation across **Markdown** (`as-built.md`), **strict zero-JS offline HTML** (`as-built.html`), and **editable Word (`.docx`)** (`as-built.docx`) with zero external PowerShell modules, zero Word COM automation, and zero Azure or network calls ([spec](docs/as-built-report-spec.md)). By default when the `topology` section is included, it also stages and embeds multi-view static SVGs (`avd-logical`, `network-topology`, and conditional `estate-hierarchy`) inline in HTML and Word (DrawingML `asvg:svgBlip` + pure-PowerShell PNG fallback) alongside companion `diagrams/*.svg`, `diagrams/*.mmd`, `diagrams/estate-diagrams.drawio`, and `diagrams/diagram-report.json` (opt out with `-NoDiagram`, or pass `-DiagramSvgPath` and optional `-DiagramPngPath`).

`Export-AvdDiagram.ps1` generates those offline multi-view diagrams standalone ([diagram spec](docs/diagram-spec.md)) and defaults to **`-Mode Redacted`** using `lib/AvdPseudonym.psm1` (`-KeyPath` matches C11 `facts.json` pseudonyms; omitted `-KeyPath` uses an ephemeral CSPRNG key) with a fail-closed redaction leak scanner across every output file.

> **Private, unredacted deliverable:** As-Built reports intentionally render real resource names, prefixes, and decoded settings and carry a prominent `PRIVATE / UNREDACTED` banner on every format. Keep outputs inside approved private storage; for external or AI sharing, use `avd_current_state_facts.ps1 -StatusReport` or `Export-AvdDiagram.ps1 -Mode Redacted`.

```powershell
# Standalone redacted architecture diagrams (safe default; pass -KeyPath to match C11 facts.json)
./Export-AvdDiagram.ps1 -PackagePath ./avd-current-state-20261227T120000.zip -KeyPath ../avd-brain/.brain/facts.key

# Standalone As-Built report against an existing collector ZIP (includes auto-generated diagrams/)
./Export-AvdAsBuiltReport.ps1 -PackagePath ./avd-current-state-20261227T120000.zip

# As-Built report without auto-generated diagrams/
./Export-AvdAsBuiltReport.ps1 -PackagePath ./avd-current-state-20261227T120000.zip -NoDiagram

# Opt-in during a Full collector run (writes after manifest.json and ZIP creation)
./avd_current_state_collector.ps1 -AsBuilt

# Dispatch via the unified front door
./avd_current_state.ps1 -Routine asbuilt -Invoke -RoutineArgs @{ PackagePath = './pkg'; OutputPath = './out' }
```

Preview the layouts offline with [`examples/sample-as-built.html`](examples/sample-as-built.html) and [`examples/sample-diagrams/`](examples/sample-diagrams/).

---

## Assessment portal

[`site/portal/`](site/portal/) is one static page that walks an assessment stage by stage, the way the landing zone's deployment portal walks a deployment ([spec](docs/assessment-portal-spec.md)). It gives a self-contained Cloud Shell block for each stage, reads the output you paste back, and keeps your progress in your browser. It makes no network request and every command only reads.

| Stage | What you do | What it writes |
|---|---|---|
| 1. Collect | Run the collector and the facts script, paste the output | Nothing new; the estate gets its `est-` pseudonym, and its key stays beside the packages in Cloud Shell |
| 2. Discover | Answer the discovery interview | `intake.json` (contract C19 in [avd-assess](https://github.com/avd-ops/avd-assess/tree/main/contracts)), written into Cloud Shell by a block that holds no names, and `discovery-notes.md`, your private narrative, downloaded to your device |
| 3. Analyze | Run the validator, paste the output | Nothing new |
| 4. Review | Load `assessment.json` (and an earlier `review.json` to carry decisions forward), decide each finding: fix, accept or defer, with a reason | `review.json` (contract C23), pinned to the report by its SHA-256 and holding only check IDs and reason codes; private notes per finding go into `discovery-notes.md` |
| 5. Plan | Read the ordered plan: the Fix rows and every finding nobody reviewed, worst first, each with what good is (avd-assess citations) and the landing zone parameter or setting that changes it, or why it is manual | `plan.json` (contract C24), pinned to the report and the review by their SHA-256 and holding only check IDs, citations and public values, and `plan.md` for people. The method's titles and hints come from `site/portal/assess-catalog.js`, a copy of the pinned `assess/method.json` that a test keeps equal |

Each script ends with one line the page reads, `<<<AVDCS-STATE {...} AVDCS-STATE>>>`, built by `lib/AvdPortalState.psm1`. It holds counts, the package folder's name and the estate pseudonym, never a name or an ID. The page uses the [avd-ops design system](https://github.com/avd-ops/avd-ops/blob/main/docs/design-system.md), vendored in `site/assets/`. Run it locally with `python3 -m http.server -d site` and open `http://localhost:8000/portal/`.

**Report a problem** opens a public GitHub issue with what you were doing and, if you want, the output you pasted at that stage. The page redacts it first, in your browser, with the avd-ops portal engine's `redact.js` (vendored in `site/assets/engine/`, pinned by `site/assets/engine.lock.json`): secrets, emails, tenant, domain, subscription and resource group names, resource names in Azure resource IDs, IDs, public IP addresses and the words you add. Read it before you submit it.

**Your own copy.** [`avd_portal_publish.ps1`](docs/reference/avd_portal_publish.md) publishes the page into your own subscription: Azure Static Web Apps on the Free plan by default ($0; `-RequireSignIn` limits it to operators you invite), or a storage static website with `-Hosting Storage` (cents a month). It checks your allowed-locations policies first, pins the repo and the tag or commit the page's commands run (`-RepoUrl`, `-Ref`), and `-Remove` deletes the resource group it made and nothing else. You never need it: the copy on GitHub Pages works for everyone.

```powershell
$repo = Join-Path $HOME 'avd-current-state'
if (Test-Path (Join-Path $repo '.git')) { git -C $repo pull --ff-only --quiet } else { git clone --quiet https://github.com/avd-ops/avd-current-state.git $repo }
Set-Location $repo
./avd_portal_publish.ps1 -Location eastus2
```

## Unattended runs: the optional reader

Nothing here needs an app registration: Cloud Shell is already signed in, and Az remembers your sign-in elsewhere. For runs with nobody signed in, such as a weekly collection from GitHub Actions in your private repo, [`avd_ops_reader.ps1`](avd_ops_reader.ps1) sets up `avd-ops-reader`, an optional app-only identity that only reads: single tenant, no secret (an app management policy blocks passwords; the check fails on any certificate), a federated credential per private repo bound by GitHub's immutable subject, and Reader on the scopes you name. `-Mode Test` checks it and `-Mode Remove` takes it all away. One reader serves every private repo that runs reads; writes never use it. The guide, the red team and a sample workflow: [docs/reader-identity.md](docs/reader-identity.md), [samples/avd-ops-reader.yml](samples/avd-ops-reader.yml).

## Limitations

### Both scripts

- **Cloud API scope only.** On-premises Active Directory, Group Policy, FSLogix registry values inside guest OSes, and local client health require companion or local collection. (FSLogix settings applied through managed Run Commands on Azure session hosts are read when visible.)
- **Optional non-ARM planes need read-only Graph consent.** Entra ID Conditional Access, Intune policies, M365 settings, and Power Platform reads run only when `-Planes` includes them and an authenticated read-only session (such as `Microsoft.Graph.Authentication`) is present with the scopes listed in [`rebuild/scope.json`](rebuild/scope.json); otherwise those planes report `skipped` / `unknown`.
- **Network effective state is not evaluated.** NSG effective rules, NVA and firewall inspection, and DNS resolution behavior require separate validation from inside the session host subnet.
- **US Government (`-Cloud usgov`) is Preview.** Azure Commercial is verified; US Government parity awaits live sovereign-cloud validation.
- **Read-only.** No Azure or Microsoft Entra resource is created, modified, or deleted.

### Current State Collector

- **Session host detail depends on the AVD control plane.** Powered-off or unregistered hosts may show limited metadata.
- **Single tenant per run.** Multi-tenant collection requires separate authenticated runs.

### Deployment Validator

- **Endpoint probes reflect the machine running the script**, not a session host, unless you run it on one.
- **Policy effects are read, not simulated.** Initiatives are expanded and parameterized effects are resolved, but policy conditions, exemptions and effects set by other template expressions are not evaluated, so a deny listed here may not apply to this deployment.
- **Quota reflects the moment of the run.** Another deployment can consume the headroom reported here.
- **Single subscription per run.** Deployments spanning subscriptions need one run per subscription.

---

## Troubleshooting

### Current State Collector

| Symptom | Likely cause | Resolution |
|---|---|---|
| Subscription skipped with "AccessDenied" | Identity lacks Reader on that subscription | Grant at least Reader, then re-run |
| AVD host pools show 0 | No AVD deployed, or missing `Desktop Virtualization Reader` | Verify AVD exists; check RBAC |
| Session hosts empty for a host pool | Hosts powered off, or agent not registered | Check the host pool in the portal |
| A `rebuild/` read shows `failed` in summary.md | The identity can't read that resource type (budgets need Cost Management Reader or Reader on the subscription) | The error line in the log has the HTTP status and body. Grant the read, or accept the gap |
| "not written, the final scan found ..." | A value shaped like a secret got past the scrubber | The file is withheld on purpose. Report the resource type (never the value) so the scrubber learns the property |
| Module install fails | No PSGallery access, or execution policy restriction | Pre-install the Az modules or adjust execution policy |
| Output missing after the Cloud Shell session ends | Files written outside `~/clouddrive/` are ephemeral | Re-run without `-OutputPath` so Cloud Shell detection defaults to `~/clouddrive/` |
| Cloud Shell disconnected mid-run | Idle timeout while the tab was backgrounded | Keep the tab active; use `-SubscriptionNames` to scope to fewer subscriptions per run |

### Deployment Validator

| Symptom | Likely cause | Resolution |
|---|---|---|
| Many checks report `SKIP` | Optional parameters not supplied | Supply the parameters named in each `SKIP` recommendation, or use `-ConfigPath` |
| `Host pool discovery` fails | Identity lacks `Desktop Virtualization Reader` | Grant the role at subscription or resource group scope |
| `Deployment role coverage` reports `INFO` | Role assignment enumeration needs Microsoft Graph read | Expected for a read-only identity. Confirm the deploying identity's roles separately |
| `AVD metadata region` reports `INFO` | The resource provider did not return a location list | Check the metadata region against the AVD documentation |
| A check reports "Check could not complete" | Az module output shape differs from what the check expects | The run continues. Report the check name so the property accessor can be widened |
| Diagnostics check reports `SKIP` | `Az.Monitor` is unavailable | Install `Az.Monitor`, or accept the gap |
| Endpoint probes all fail | Running from a machine without internet egress | Expected. Re-run from a session host, or ignore the probe results |

---

## Entry points

Each links its reference page under `docs/reference/`, generated from the script's own comment-based help. Edit the script help, not the generated page. Changes are in [CHANGELOG.md](CHANGELOG.md).

<!-- generated:entry-points begin -->
| Script | What it does |
|---|---|
| [`avd_current_state.ps1`](docs/reference/avd_current_state.md) | Unified front door for avd-current-state (`collect`, `validate`, `facts`, `assess`, `asbuilt`, `local`). |
| [`avd_current_state_collector.ps1`](docs/reference/avd_current_state_collector.md) | Read-only collector across Azure Commercial (verified) and US Gov (Preview) with optional multi-plane discovery. |
| [`avd_current_state_drift.ps1`](docs/reference/avd_current_state_drift.md) | Compares a live landing zone with what `avd-landing-zone` last deployed, attributes every change, and reports drift. |
| [`avd_current_state_facts.ps1`](docs/reference/avd_current_state_facts.md) | Turns collector and validator evidence packages into one redacted `C11` facts snapshot (plus optional `C21` assessment and status report). |
| [`avd_deployment_validator.ps1`](docs/reference/avd_deployment_validator.md) | Read-only preflight and post-deployment validation for AVD estates. |
| [`avd_ops_reader.ps1`](docs/reference/avd_ops_reader.md) | Sets up, checks, or removes the optional read-only federated identity for unattended runs. |
| [`avd_portal_publish.ps1`](docs/reference/avd_portal_publish.md) | Publishes a copy of the assessment portal into your own subscription (optional), or removes it. |
| [`Compare-AvdAssessment.ps1`](docs/reference/Compare-AvdAssessment.md) | Compares two `C21` assessment reports for pillar, plane, and per-check parity. |
| [`Export-AvdAsBuiltReport.ps1`](docs/reference/Export-AvdAsBuiltReport.md) | Generates offline As-Built documentation (HTML, Markdown, and editable Word `.docx`) from an existing collector package. |
| [`Export-AvdBenchmarkEvidence.ps1`](docs/reference/Export-AvdBenchmarkEvidence.md) | Exports collected AVD Insights / Log Analytics telemetry into a redacted `C25` Tier 2 observational benchmark JSON bundle. |
| [`Export-AvdDiagram.ps1`](docs/reference/Export-AvdDiagram.md) | Generates offline multi-view architecture diagrams (SVG, Draw.io, Mermaid, JSON report), redacted by default. |
| [`Export-AvdInsightsUsage.ps1`](docs/reference/Export-AvdInsightsUsage.md) | Exports pseudonymous `C27` (`avd-measured-usage/v1`) Tier 2 measured-usage metrics from AVD Insights / Log Analytics. |
| [`Export-AvdNetworkingOutputs.ps1`](docs/reference/Export-AvdNetworkingOutputs.md) | Exports redacted `C31` (`avd-networking-outputs/v1`) hub networking outputs from a collector package. |
| [`Export-AvdSecurityPosture.ps1`](docs/reference/Export-AvdSecurityPosture.md) | Exports redacted `C34` (`avd-security-posture/v1`) security posture checks from a `C11` facts bundle. |
| [`Test-AvdPlantedDrift.ps1`](docs/reference/Test-AvdPlantedDrift.md) | Offline planner and cycle scorer for the H1.5 5-fault planted-drift verification protocol. |
<!-- generated:entry-points end -->

## Contributing

Contributions and forks are welcome and encouraged. Fork it and make it your own, or send back what you learn: open an issue for a bug, a question or an idea, or a pull request with a fix, a test, a doc or a lesson from a real run. Small pull requests are easiest to review.

Before you open one, run the Pester tests in `tests/` and PSScriptAnalyzer as the [test workflow](.github/workflows/test.yml) does. Keep tenant data, IDs and secrets out of the repo, issues and pull requests. By contributing, you agree your contributions are licensed under the repo's [MIT License](LICENSE).

## License

This project is licensed under the [MIT License](LICENSE), provided "as is", without warranty of any kind.
