# avd_deployment_validator.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

AVD Deployment Validator -- read-only preflight and post-deployment validation for Azure Virtual Desktop on Azure Commercial.

Runs a structured set of validation checks against an Azure subscription and reports each one as PASS / WARN / FAIL / INFO / SKIP, with a remediation hint where relevant. Two modes are available (and can be combined): Preflight Validates that a subscription, region, network, storage, image and policy posture are ready to RECEIVE an AVD deployment. Run this BEFORE deploying. PostDeployment Validates that an AVD deployment actually landed correctly -- host pool wiring, app group RBAC, session host registration and health, FSLogix storage, scaling plans, diagnostics and backup. Run this AFTER deploying. READ-ONLY GUARANTEE ------------------------------------------------------------------ This script performs discovery only. It calls Get-* / Test-* cmdlets exclusively and never invokes New-*, Set-*, Update-*, Add-*, Remove-*, Restart-*, Start-* or Stop-* against any Azure resource. It creates files only inside the local output folder. The only network traffic it originates beyond ARM reads is an optional outbound TCP connect test (-IncludeNetworkProbe), which opens and immediately closes a socket and sends no payload. The minimum Azure role required is Reader. Desktop Virtualization Reader is recommended for full session host enumeration. No write role is needed. This is a readiness and health validation tool. It is NOT a production-readiness certification, a compliance attestation, or a security audit.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-Mode` | string | no | `'Preflight'` | Preflight (default), PostDeployment, or Both. |
| `-Cloud` | string | no |  | Optional. Target Azure cloud (commercial or usgov). Auto-detected from the active Az context when omitted. |
| `-Planes` | string[] | no | `@('all')` | Optional. Control planes to validate (all, azure, entra, intune, m365, power-platform). Defaults to @('all'). |
| `-ManifestPath` | string | no |  | Optional. Path to a stage handoff manifest file or directory (entra-manifest.json, intune-manifest.json, m365-manifest.json, azure-outputs.json, power-platform-manifest.json) used to populate post-deployment expectations. |
| `-SubscriptionName` | string | no |  | Display name of the subscription to validate. Ignored if -SubscriptionId is supplied. |
| `-SubscriptionId` | string | no |  | GUID of the subscription to validate. Defaults to the current Az context subscription. |
| `-Location` | string | no |  | Azure region the session hosts will be (or were) deployed into. Required for most preflight checks (quota, SKU availability, image replication). |
| `-MetadataLocation` | string | no |  | Region hosting the AVD control plane objects (host pool / workspace / app group). Defaults to -Location. AVD metadata is only supported in a subset of regions. |
| `-ResourceGroupName` | string | no |  | Target resource group for the deployment, or the resource group holding the host pool. |
| `-VirtualNetworkName` | string | no |  | VNet the session host NICs attach to. |
| `-VirtualNetworkResourceGroup` | string | no |  | Resource group of the VNet. Defaults to -ResourceGroupName. |
| `-SubnetName` | string | no |  | Subnet the session host NICs attach to. Drives the IP capacity, NSG and UDR checks. |
| `-SessionHostCount` | int | no | `0` | Number of session hosts planned (preflight) or expected (post-deployment). Drives quota, subnet capacity and host count parity checks. |
| `-SessionHostVmSize` | string | no |  | Planned VM size, e.g. Standard_D4ads_v5. Drives SKU availability and vCPU quota checks. |
| `-HostPoolName` | string | no |  | Host pool name. Preflight uses it for a naming collision check; PostDeployment scopes validation to this host pool. Omit in PostDeployment to validate every host pool in the subscription. |
| `-WorkspaceName` | string | no |  | AVD workspace name (preflight naming collision check). |
| `-ApplicationGroupName` | string | no |  | AVD application group name (preflight naming collision check). |
| `-StorageAccountName` | string | no |  | Storage account backing FSLogix profile containers or MSIX app attach. |
| `-StorageAccountResourceGroup` | string | no |  | Resource group of the storage account. Defaults to -ResourceGroupName. |
| `-FileShareName` | string | no |  | Azure Files share used for FSLogix profiles. |
| `-AppAttachStorageAccountName` | string | no |  | Optional second storage account backing MSIX app attach (for example in AVD Accelerator dual-storage layouts). |
| `-AppAttachStorageAccountResourceGroup` | string | no |  | Resource group of the App Attach storage account. Defaults to -StorageAccountResourceGroup or -ResourceGroupName. |
| `-AppAttachFileShareName` | string | no |  | Azure Files share used for MSIX app attach packages. |
| `-LogAnalyticsWorkspaceName` | string | no |  | Log Analytics workspace expected to receive AVD diagnostics. |
| `-LogAnalyticsResourceGroup` | string | no |  | Resource group of the Log Analytics workspace. Defaults to -ResourceGroupName. |
| `-ImageId` | string | no |  | Resource ID of the session host image -- an Azure Compute Gallery image version or image definition, or a managed image. Marketplace URNs are reported as INFO only. |
| `-DomainName` | string | no |  | AD DS domain the session hosts will join. Enables DNS configuration checks. |
| `-MaxHeartbeatAgeMinutes` | int | no | `30` | PostDeployment. Session hosts whose last heartbeat is older than this are flagged. Default 30. |
| `-IpBufferPercent` | int | no | `20` | Preflight. Headroom required on top of -SessionHostCount when evaluating free subnet IPs, to allow for reimaging and scale-out. Default 20. |
| `-IncludeNetworkProbe` | switch | no |  | Opt in to outbound TCP connect tests against the AVD required endpoints. These run from the machine executing the script, which is usually NOT a session host -- treat the result as indicative, not authoritative. |
| `-ConfigPath` | string | no |  | Optional JSON file supplying any of the above parameters. Explicit command line parameters always win over config file values. |
| `-OutputPath` | string | no | `(Get-Location).Path` | Parent directory for the report package. Defaults to the current directory, or ~/clouddrive when running in Azure Cloud Shell. |
| `-AutoInstallModules` | switch | no |  | Opt in to installing missing required/optional Az modules from PSGallery using pinned -MinimumVersion and -MaximumVersion bounds (without -Force, -AllowClobber, or -SkipPublisherCheck). By default the validator is check-only and fails fast with copy-paste installation and air-gapped offline guidance. |
| `-Log` | switch | no |  | Write a PowerShell transcript (validator-transcript.log) strictly inside -OutputPath's report package folder with Stop-Transcript guaranteed in finally and token/header redaction applied to logged messages. |
| `-SkipZip` | switch | no |  | Do not produce a ZIP archive of the report package. |
| `-FailOnWarning` | switch | no |  | Return a non-zero exit code when any check reports WARN (by default only FAIL does). |
| `-PassThru` | switch | no |  | Emit the check result objects to the pipeline in addition to writing the report. |

## Examples

```powershell
.\avd_deployment_validator.ps1 -Mode Preflight -Location eastus2 `
    -ResourceGroupName rg-avd-prod -VirtualNetworkName vnet-avd -SubnetName snet-avd-hosts `
    -SessionHostCount 20 -SessionHostVmSize Standard_D4ads_v5
```
```powershell
.\avd_deployment_validator.ps1 -Mode PostDeployment -ResourceGroupName rg-avd-prod `
    -HostPoolName hp-avd-prod -SessionHostCount 20 `
    -StorageAccountName stavdfslogix01 -FileShareName profiles
```
```powershell
.\avd_deployment_validator.ps1 -Mode Both -ConfigPath .\avd-validation.config.json
```
