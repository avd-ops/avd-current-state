# Personal project, not for production, as is, not affiliated with the author's employer or Microsoft.

<#
.SYNOPSIS
    Generates or verifies the committed 100% synthetic sample HTML reports under examples/.

.DESCRIPTION
    Builds deterministic, fully offline, zero-script HTML previews using lib/AvdReport.psm1 and
    the pinned design system assets in site/assets/. Makes zero Azure, Microsoft Graph, or
    network calls. Contains only synthetic contoso names, all-zero placeholder GUIDs (summary),
    and keyed pseudonyms (redacted status report).

.PARAMETER Root
    Repository root containing lib/AvdReport.psm1, site/assets/, and examples/.

.PARAMETER Check
    Verifies that examples/sample-summary.html, examples/sample-status-report.html, and
    examples/sample-as-built.html match the deterministic generator output byte-for-byte without
    modifying files. Exits non-zero if missing or out of date.

.EXAMPLE
    pwsh -NoProfile -File ./scripts/Build-AvdSampleReports.ps1

.EXAMPLE
    pwsh -NoProfile -File ./scripts/Build-AvdSampleReports.ps1 -Check
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [switch]$Check
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$resolvedRoot = (Resolve-Path -LiteralPath $Root).ProviderPath
$reportMod = Join-Path $resolvedRoot 'lib/AvdReport.psm1'
if (-not (Test-Path -LiteralPath $reportMod)) {
    throw "Missing lib/AvdReport.psm1 under $resolvedRoot."
}

Import-Module $reportMod -Force
$asset = Get-AvdcsReportAsset -Root $resolvedRoot
if ($null -eq $asset) {
    throw "Missing pinned design system assets under $resolvedRoot/site/assets."
}

# 1. Synthetic collector summary (matches avd_current_state_collector.ps1 output structure).
$summaryProv = @(Format-AvdcsProvenanceMarkdown `
    -ScriptName 'avd_current_state_collector.ps1' `
    -ScriptVersion 'synthetic-sample' `
    -StartUtc '2026-12-21T16:00:00Z' `
    -EndUtc '2026-12-21T16:00:18Z' `
    -ElapsedSeconds 18.42 `
    -PowerShellVersion '7.4.6' `
    -PowerShellEdition 'Core' `
    -ExecutionHost 'CloudShell' `
    -Cloud 'commercial' `
    -Planes @('azure', 'entra', 'intune') `
    -AzModuleSummary 'Az.Accounts 3.0.4; Az.Resources 7.6.0' `
    -WarningCount 0 `
    -Redacted $false)

$summaryMd = @(
    '# AVD Current State — Collection Summary'
    ''
    '**Generated:** 2026-12-21 16:00:00 UTC'
    '**Identity:** operator@contoso.com'
    '**Tenant:** 00000000-0000-0000-0000-000000000000'
    '**Subscriptions collected:** 2 of 3 targeted'
    ''
    '---'
    ''
    '## Executive Summary'
    ''
    'This synthetic sample package illustrates a point-in-time inventory of an Azure Virtual Desktop estate across 2 collected subscription(s) and its supporting platform.'
    ''
    '**Important:** This is a 100% synthetic current-state preview. It is not a live tenant export or a production-readiness assessment.'
    ''
    '## AVD Workload Overview'
    ''
    '| Component | Count |'
    '|---|---|'
    '| Host Pools | 3 |'
    '| Workspaces | 1 |'
    '| Application Groups | 4 |'
    '| Session Hosts | 18 |'
    '| Scaling Plans | 2 |'
    ''
    '## Rebuild Evidence'
    ''
    '| Reads | Failed | Files withheld by the secret scan |'
    '|---|---|---|'
    '| 64 | 0 | 2 |'
    ''
    '## Subscription Detail'
    ''
    '### contoso-avd-prod'
    '- **Subscription ID:** 00000000-0000-0000-0000-000000000000'
    '- **Status:** Collected'
    ''
    '### contoso-avd-platform'
    '- **Subscription ID:** 00000000-0000-0000-0000-000000000001'
    '- **Status:** Collected'
    ''
    '### contoso-avd-legacy *(skipped)*'
    '- **Subscription ID:** 00000000-0000-0000-0000-000000000002'
    '- **Status:** Skipped — no Reader role'
    ''
    '## Supporting Platform Inventory'
    ''
    '| Dataset | Total Across Subscriptions |'
    '|---|---|'
    '| VirtualNetworks | 4 |'
    '| PrivateEndpoints | 6 |'
    '| StorageAccounts | 3 |'
    '| NetAppVolumes | 2 |'
    '| KeyVaults | 2 |'
    '| FunctionApps | 1 |'
    '| TemplateSpecs | 2 |'
    '| Workbooks | 1 |'
    ''
    '## Architecture & Platform Observations'
    ''
    '- **Networking:** 4 virtual network(s) and 6 private endpoint(s) discovered across collected subscriptions.'
    '- **Storage:** 3 storage account(s) and 2 Azure NetApp Files volume(s) discovered for FSLogix profile storage.'
    '- **Accelerator v2 (FederalAVD) indicators:** 1 Function App(s), 2 Template Spec(s), and 2 NetApp volume(s) observed alongside native AVD host pools.'
    ''
    '## Warnings'
    ''
    'No warnings recorded.'
    ''
    '## Recommended Next Steps'
    ''
    '1. Review the AVD workload overview and skipped subscription access above.'
    '2. Generate a redacted facts snapshot (`avd_current_state_facts.ps1 -StatusReport`) to share status safely.'
    '3. Pair this inventory with `avd-assess` checks before planning remediation.'
    ''
) + $summaryProv

# 2. Synthetic redacted status report (built directly from C11/C21 shaped objects).
$sampleSnapshot = @{
    schema          = 'avd-current-state-facts/v1'
    estate          = 'est-0a1b2c3d'
    generatedUtc    = '2026-12-21T16:00:00Z'
    planesCollected = @{
        azure            = @{ status = 'collected' }
        entra            = @{ status = 'collected' }
        intune           = @{ status = 'collected' }
        m365             = @{ status = 'skipped'; reason = 'not requested' }
        'power-platform' = @{ status = 'skipped'; reason = 'module not installed' }
    }
    subscriptions   = @(
        @{
            id        = 'sub-11223344'
            hostPools = @(
                @{
                    id               = 'hp-aabbccdd'
                    type             = 'Pooled'
                    loadBalancerType = 'BreadthFirst'
                    sessionHosts     = @{ total = 10; byStatus = @{ Available = 10; Unavailable = 0 } }
                },
                @{
                    id               = 'hp-11223344'
                    type             = 'Personal'
                    loadBalancerType = 'Persistent'
                    sessionHosts     = @{ total = 4; byStatus = @{ Available = 4; Unavailable = 0 } }
                }
            )
        },
        @{
            id        = 'sub-55667788'
            hostPools = @(
                @{
                    id               = 'hp-99aabbcc'
                    type             = 'Pooled'
                    loadBalancerType = 'DepthFirst'
                    sessionHosts     = @{ total = 4; byStatus = @{ Available = 3; Unavailable = 1 } }
                }
            )
        }
    )
}

$sampleAssessment = @{
    schema    = 'avd-assessment/v1'
    estate    = 'est-0a1b2c3d'
    planes    = @{
        azure  = @{ checks = 22; assessed = 18; score = 0.89; gap = 0; warn = 2 }
        entra  = @{ checks = 8; assessed = 7; score = 1.00; gap = 0; warn = 0 }
        intune = @{ checks = 6; assessed = 5; score = 0.80; gap = 0; warn = 1 }
    }
    pillars   = @(
        @{ pillar = 'Reliability'; assessed = 8; checks = 10; coverage = 0.80; score = 0.88 }
        @{ pillar = 'Security'; assessed = 9; checks = 10; coverage = 0.90; score = 0.95 }
        @{ pillar = 'Cost Optimization'; assessed = 5; checks = 6; coverage = 0.83; score = 0.78 }
        @{ pillar = 'Operational Excellence'; assessed = 5; checks = 6; coverage = 0.83; score = 0.92 }
        @{ pillar = 'Performance Efficiency'; assessed = 0; checks = 4; coverage = 0.00; score = $null }
    )
    results   = @(
        @{ check = 'asm-files-zone-redundant'; outcome = 'warn'; subjects = @(@{ id = 'st-10203040' }) }
        @{ check = 'asm-pooled-autoscale-attached'; outcome = 'warn'; subjects = @(@{ id = 'hp-99aabbcc' }) }
        @{ check = 'asm-intune-compliance-baseline'; outcome = 'warn'; subjects = @(@{ id = 'hp-11223344' }) }
    )
    decisions = @(
        @{ decision = 'profile-storage-redundancy'; readiness = 'decidable'; status = 'supported' }
        @{ decision = 'dr-failover-target'; readiness = 'decidable-with-intake'; status = 'missing-facts' }
        @{ decision = 'host-density-sizing'; readiness = 'needs-measurement'; status = 'needs-measurement' }
    )
}

$statusMd = @(ConvertTo-AvdcsStatusMarkdown -Snapshot $sampleSnapshot -Assessment $sampleAssessment -ScriptVersion 'synthetic-sample')

# 3. Synthetic multi-plane dual-subscription As-Built report (uses lib/AvdAsBuilt.psm1 directly).
$asBuiltMod = Join-Path $resolvedRoot 'lib/AvdAsBuilt.psm1'
if (-not (Test-Path -LiteralPath $asBuiltMod)) {
    throw "Missing lib/AvdAsBuilt.psm1 under $resolvedRoot."
}
Import-Module $asBuiltMod -Force

function Write-SampleJsonUtf8 {
    param([string]$Path, $Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
    [System.IO.File]::WriteAllText($Path, ($Data | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))
}

$tmpSamplePkg = Join-Path ([System.IO.Path]::GetTempPath()) ('avdcs-sample-asbuilt-' + [guid]::NewGuid().ToString('N'))
$asBuiltHtml = ''
try {
    $prodSub = Join-Path $tmpSamplePkg 'contoso-avd-prod'
    $platSub = Join-Path $tmpSamplePkg 'contoso-avd-platform'
    $prodRes = Join-Path $prodSub 'rebuild/resources'
    $prodRest = Join-Path $prodSub 'rebuild/rest'
    $platRes = Join-Path $platSub 'rebuild/resources'
    $platRest = Join-Path $platSub 'rebuild/rest'

    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'manifest.json') -Data ([ordered]@{
        PackageName            = 'avd-current-state-20261221T160000'
        GeneratedUtc           = '2026-12-21T16:00:00Z'
        Cloud                  = 'commercial'
        CollectorVersion       = 'synthetic-sample'
        ExecutionHost          = 'CloudShell'
        Identity               = 'operator@contoso.com'
        TenantId               = '00000000-0000-0000-0000-000000000000'
        SubscriptionsTargeted  = 3
        SubscriptionsCollected = 2
        SubscriptionsSkipped   = 1
        PlanesCollected        = [ordered]@{
            azure            = @{ status = 'collected' }
            entra            = @{ status = 'collected' }
            intune           = @{ status = 'collected' }
            m365             = @{ status = 'collected' }
            'power-platform' = @{ status = 'partial' }
        }
        RebuildScope           = [ordered]@{
            LandingZoneCommit = '0000000000000000000000000000000000000000'
            Reads             = @(
                @{ name = 'file-shares'; status = 'ok' },
                @{ name = 'budgets'; status = 'ok' },
                @{ name = 'diagnostic-settings'; status = 'ok' }
            )
            Withheld          = @(
                @{ path = 'contoso-avd-prod/rebuild/example-withheld.json'; reason = 'collector-side withheld (synthetic)' }
            )
        }
        Warnings               = @('contoso-avd-legacy skipped: no Reader role (synthetic sample).')
        Files                  = @(@{ RelativePath = 'summary.md'; SizeKB = 4.2 })
    })

    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'rebuild/blueprint.json') -Data ([ordered]@{
        schema            = 'avd-current-state-rebuild-blueprint/v1'
        landingZoneCommit = '0000000000000000000000000000000000000000'
    })

    $hpPooledId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-avd-prod/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-pooled'
    $hpPersonalId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-avd-prod/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-personal'
    $vnetHubId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-net-platform/providers/Microsoft.Network/virtualNetworks/vnet-contoso-hub'
    $vnetSpokeId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-net-prod/providers/Microsoft.Network/virtualNetworks/vnet-contoso-avd'

    # Subscription 1: contoso-avd-prod
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.desktopvirtualization-hostpools.json') -Data @(
        [ordered]@{
            id         = $hpPooledId
            name       = 'hp-contoso-pooled'
            location   = 'eastus2'
            properties = [ordered]@{
                hostPoolType          = 'Pooled'
                loadBalancerType      = 'BreadthFirst'
                maxSessionLimit       = 12
                validationEnvironment = $false
                startVMOnConnect      = $true
                publicNetworkAccess   = 'Disabled'
                customRdpProperty     = 'audiocapturemode:i:1;enablerdsaadauth:i:1;redirectclipboard:i:0;use multimon:i:1;'
            }
        },
        [ordered]@{
            id         = $hpPersonalId
            name       = 'hp-contoso-personal'
            location   = 'eastus2'
            properties = [ordered]@{
                hostPoolType          = 'Personal'
                loadBalancerType      = 'Persistent'
                maxSessionLimit       = 1
                validationEnvironment = $false
                startVMOnConnect      = $true
                publicNetworkAccess   = 'Disabled'
                customRdpProperty     = 'enablerdsaadauth:i:1;drivestoredirect:s:;'
            }
        }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.desktopvirtualization-workspaces.json') -Data @(
        [ordered]@{ name = 'ws-contoso-prod'; location = 'eastus2'; properties = [ordered]@{ friendlyName = 'Contoso Virtual Desktop'; publicNetworkAccess = 'Enabled'; applicationGroupReferences = @('ag-contoso-desktop', 'ag-contoso-apps') } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.desktopvirtualization-applicationgroups.json') -Data @(
        [ordered]@{ name = 'ag-contoso-desktop'; properties = [ordered]@{ applicationGroupType = 'Desktop'; hostPoolArmPath = $hpPooledId; friendlyName = 'Pooled Desktop' } },
        [ordered]@{ name = 'ag-contoso-apps'; properties = [ordered]@{ applicationGroupType = 'RemoteApp'; hostPoolArmPath = $hpPooledId; friendlyName = 'Published Apps' } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.desktopvirtualization-scalingplans.json') -Data @(
        [ordered]@{ name = 'sp-contoso-prod'; location = 'eastus2'; properties = [ordered]@{ timeZone = 'Eastern Standard Time'; exclusionTag = 'avd-no-autoscale'; schedules = @(@{ name = 'Weekdays' }) } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodSub 'avd-session-hosts.json') -Data @(
        [ordered]@{ HostPoolName = 'hp-contoso-pooled'; Name = 'hp-contoso-pooled/sh-contoso-00'; Status = 'Available'; AllowNewSession = $true; AgentVersion = '1.0.9999.0'; AssignedUser = ''; LastHeartBeat = '2026-12-21T15:58:00Z' },
        [ordered]@{ HostPoolName = 'hp-contoso-pooled'; Name = 'hp-contoso-pooled/sh-contoso-01'; Status = 'Available'; AllowNewSession = $true; AgentVersion = '1.0.9999.0'; AssignedUser = ''; LastHeartBeat = '2026-12-21T15:58:00Z' },
        [ordered]@{ HostPoolName = 'hp-contoso-personal'; Name = 'hp-contoso-personal/sh-contoso-p0'; Status = 'Available'; AllowNewSession = $true; AgentVersion = '1.0.9999.0'; AssignedUser = 'user1@contoso.com'; LastHeartBeat = '2026-12-21T15:57:00Z' }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRest 'applications.json') -Data ([ordered]@{
        status = 'ok'
        items  = @(@{ name = 'edge'; properties = @{ friendlyName = 'Microsoft Edge'; filePath = 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'; showInPortal = $true } })
    })
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.compute-virtualmachines.json') -Data @(
        [ordered]@{ id = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-avd-prod/providers/Microsoft.Compute/virtualMachines/sh-contoso-00'; name = 'sh-contoso-00'; location = 'eastus2'; zones = @('1'); properties = [ordered]@{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' }; extended = @{ instanceView = @{ powerState = @{ code = 'PowerState/running' } } }; securityProfile = @{ securityType = 'TrustedLaunch' }; licenseType = 'Windows_Client' } },
        [ordered]@{ id = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-avd-prod/providers/Microsoft.Compute/virtualMachines/sh-contoso-01'; name = 'sh-contoso-01'; location = 'eastus2'; zones = @('2'); properties = [ordered]@{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' }; extended = @{ instanceView = @{ powerState = @{ code = 'PowerState/deallocated' } } }; securityProfile = @{ securityType = 'TrustedLaunch' }; licenseType = 'Windows_Client' } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.compute-disks.json') -Data @(
        [ordered]@{ name = 'disk-contoso-orphan-01'; sku = @{ name = 'Premium_LRS' }; managedBy = ''; properties = @{ diskState = 'Unattached'; diskSizeGB = 128; diskIOPSReadWrite = 500; diskMBpsReadWrite = 100 } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.storage-storageaccounts.json') -Data @(
        [ordered]@{ name = 'stcontosoprofiles'; sku = @{ name = 'Premium_ZRS' }; properties = @{ minimumTlsVersion = 'TLS1_2'; allowSharedKeyAccess = $false; publicNetworkAccess = 'Disabled'; azureFilesIdentityBasedAuthentication = @{ directoryServiceOptions = 'AADKERB' } } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRest 'file-services.json') -Data ([ordered]@{
        status = 'ok'
        items  = @(@{ name = 'default'; properties = @{ protocolSettings = @{ smb = @{ versions = 'SMB3.1.1'; channelEncryption = 'AES-256-GCM'; kerberosTicketEncryption = 'AES-256' } } } })
    })
    Write-SampleJsonUtf8 -Path (Join-Path $prodRest 'file-shares.json') -Data ([ordered]@{
        status = 'ok'
        items  = @(@{ name = 'profiles'; properties = @{ shareQuota = 1024; accessTier = 'Premium'; enabledProtocols = 'SMB' } })
    })
    Write-SampleJsonUtf8 -Path (Join-Path $prodRes 'microsoft.network-virtualnetworks.json') -Data @(
        [ordered]@{
            id         = $vnetSpokeId
            name       = 'vnet-contoso-avd'
            properties = [ordered]@{
                addressSpace           = @{ addressPrefixes = @('10.10.0.0/16') }
                subnets                = @(
                    @{ name = 'snet-avd-hosts'; properties = @{ addressPrefix = '10.10.1.0/24'; defaultOutboundAccess = $false } },
                    @{ name = 'snet-private-endpoints'; properties = @{ addressPrefix = '10.10.2.0/24'; defaultOutboundAccess = $false } }
                )
                virtualNetworkPeerings = @(
                    @{ name = 'peer-to-hub'; properties = @{ remoteVirtualNetwork = @{ id = $vnetHubId }; peeringState = 'Connected'; allowForwardedTraffic = $true; useRemoteGateways = $true } }
                )
            }
        }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $prodRest 'budgets.json') -Data ([ordered]@{
        status = 'ok'
        items  = @(@{ name = 'bud-contoso-avd-monthly'; withActionGroup = $true; properties = @{ amount = 2500; timeGrain = 'Monthly' } })
    })

    # Subscription 2: contoso-avd-platform
    Write-SampleJsonUtf8 -Path (Join-Path $platRes 'microsoft.network-virtualnetworks.json') -Data @(
        [ordered]@{
            id         = $vnetHubId
            name       = 'vnet-contoso-hub'
            properties = [ordered]@{
                addressSpace           = @{ addressPrefixes = @('10.20.0.0/16') }
                enableDdosProtection   = $true
                subnets                = @(
                    @{ name = 'GatewaySubnet'; properties = @{ addressPrefix = '10.20.0.0/27' } },
                    @{ name = 'AzureFirewallSubnet'; properties = @{ addressPrefix = '10.20.1.0/26' } }
                )
                virtualNetworkPeerings = @(
                    @{ name = 'peer-to-avd'; properties = @{ remoteVirtualNetwork = @{ id = $vnetSpokeId }; peeringState = 'Connected'; allowForwardedTraffic = $true; allowGatewayTransit = $true } }
                )
            }
        }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $platRes 'microsoft.network-ddosprotectionplans.json') -Data @(
        [ordered]@{ name = 'ddos-contoso-hub'; location = 'eastus2'; properties = @{ provisioningState = 'Succeeded' } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $platRes 'microsoft.operationalinsights-workspaces.json') -Data @(
        [ordered]@{ name = 'law-contoso-avd'; properties = @{ sku = @{ name = 'PerGB2018' }; retentionInDays = 90; workspaceCapping = @{ dailyQuotaGb = 10 } } }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $platRest 'siem-runtime.json') -Data ([ordered]@{
        observedUtc                  = '2026-12-21T15:59:00Z'
        uncappedWorkspaces           = 0
        quotaQueryStatus             = 'ok'
        quotaSaturatedEvents         = 0
        billingAccountReadAccess     = $true
        billingAccountHeadroomStatus = 'ok'
        projectedMonthlyGb           = 4.8
        sentinelEnabled              = $true
        defenderPortalLinked         = $true
        sentinelDataLakeAttached     = $false
    })
    Write-SampleJsonUtf8 -Path (Join-Path $platRest 'diagnostic-settings.json') -Data ([ordered]@{
        status = 'ok'
        items  = @(@{ name = 'diag-law-contoso'; properties = @{ workspaceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ops/providers/Microsoft.OperationalInsights/workspaces/law-contoso-avd' } })
    })
    Write-SampleJsonUtf8 -Path (Join-Path $platRes 'microsoft.security-pricings.json') -Data @(
        [ordered]@{ name = 'VirtualMachines'; properties = @{ pricingTier = 'Standard'; subPlan = 'P2' } }
    )

    # Additional control planes (<root>/<plane>/)
    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'entra/conditionalAccessPolicies.json') -Data @(
        [ordered]@{ displayName = 'CA-AVD-Require-MFA'; state = 'enabled' }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'intune/configurationPolicies.json') -Data @(
        [ordered]@{ name = 'AVD-FSLogix-Baseline'; status = 'assigned' }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'm365/teamsVdiPolicies.json') -Data @(
        [ordered]@{ displayName = 'Global-VDI-Optimized'; status = 'enabled' }
    )
    Write-SampleJsonUtf8 -Path (Join-Path $tmpSamplePkg 'power-platform/workflows.json') -Data @(
        [ordered]@{ name = 'flow-avd-health-digest'; state = 'Started' }
    )

    $asBuiltDoc = New-AvdAsBuiltDocument `
        -PackageRoot $tmpSamplePkg `
        -CompanyName 'Contoso (Synthetic Sample)' `
        -EnvironmentName 'AVD Production (Synthetic)' `
        -Author 'avd-current-state sample generator' `
        -DocumentVersion '1.0' `
        -DetailLevel 'Standard' `
        -Deterministic

    # Pin runtime-dependent provenance fields so Build-AvdSampleReports.ps1 -Check is byte-identical across OSes/PS versions.
    foreach ($sec in @($asBuiltDoc.sections)) {
        if ("$($sec.id)" -ne 'provenance') { continue }
        foreach ($blk in @($sec.blocks)) {
            if ("$($blk.type)" -eq 'table' -and "$($blk.title)" -eq 'Report Provenance') {
                for ($ri = 0; $ri -lt @($blk.rows).Count; $ri++) {
                    $row = @($blk.rows[$ri])
                    switch ("$($row[0])") {
                        'Generator Version'        { $blk.rows[$ri] = @('Generator Version', 'synthetic-sample') }
                        'Generator PowerShell'     { $blk.rows[$ri] = @('Generator PowerShell', '7.4.6 (Core)') }
                        'Generator Execution Host' { $blk.rows[$ri] = @('Generator Execution Host', 'CloudShell') }
                    }
                }
            }
        }
    }

    $asBuiltCss = Get-AvdcsAsBuiltCss -Root $resolvedRoot
    $asBuiltHtml = ((ConvertTo-AvdAsBuiltHtml -Document $asBuiltDoc -Asset $asset -ExtraCss $asBuiltCss) + "`n").Replace("`r`n", "`n")
} finally {
    if (Test-Path -LiteralPath $tmpSamplePkg) {
        Remove-Item -LiteralPath $tmpSamplePkg -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$outputs = [ordered]@{
    'examples/sample-summary.html'       = ((ConvertTo-AvdcsReportHtml -Markdown $summaryMd -Asset $asset -Kind 'Collector') + "`n").Replace("`r`n", "`n")
    'examples/sample-status-report.html' = ((ConvertTo-AvdcsReportHtml -Markdown $statusMd -Asset $asset -Kind 'Estate status') + "`n").Replace("`r`n", "`n")
    'examples/sample-as-built.html'      = $asBuiltHtml
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$stale = New-Object System.Collections.Generic.List[string]

foreach ($rel in $outputs.Keys) {
    $fullPath = Join-Path $resolvedRoot $rel
    $expected = $outputs[$rel]
    if ($Check) {
        if (-not (Test-Path -LiteralPath $fullPath)) {
            $stale.Add("Missing $rel")
            continue
        }
        $actual = [System.IO.File]::ReadAllText($fullPath, $utf8NoBom).Replace("`r`n", "`n")
        if ($actual -cne $expected) {
            $stale.Add("Out of date: $rel")
        }
    } else {
        $dir = Split-Path -Parent $fullPath
        if (-not (Test-Path -LiteralPath $dir)) {
            $null = New-Item -ItemType Directory -Path $dir -Force
        }
        [System.IO.File]::WriteAllText($fullPath, $expected, $utf8NoBom)
        Write-Host "Wrote $rel"
    }
}

if ($Check) {
    if ($stale.Count -gt 0) {
        $msg = ($stale -join '; ') + '. Run: pwsh -NoProfile -File ./scripts/Build-AvdSampleReports.ps1'
        throw $msg
    }
    Write-Host 'RESULT PASS sample reports are current'
}
