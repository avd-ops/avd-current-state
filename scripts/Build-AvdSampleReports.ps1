# Personal project, not for production, as is, not affiliated with the author's employer, Liquidware or Microsoft.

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
    Verifies that examples/sample-summary.html and examples/sample-status-report.html match the
    deterministic generator output byte-for-byte without modifying files. Exits non-zero if
    missing or out of date.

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

$outputs = [ordered]@{
    'examples/sample-summary.html'       = ((ConvertTo-AvdcsReportHtml -Markdown $summaryMd -Asset $asset -Kind 'Collector') + "`n").Replace("`r`n", "`n")
    'examples/sample-status-report.html' = ((ConvertTo-AvdcsReportHtml -Markdown $statusMd -Asset $asset -Kind 'Estate status') + "`n").Replace("`r`n", "`n")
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
