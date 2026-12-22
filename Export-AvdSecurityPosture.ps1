# Personal project, not for production, as is; not affiliated with the author's employer, Liquidware, ServiceNow or Microsoft.
#requires -Version 5.1

<#
.SYNOPSIS
Exports C34 (avd-security-posture/v1) from an avd-current-state C11 facts bundle.

.DESCRIPTION
Reads an avd-current-state-facts/v1 JSON file (-FactsPath) or hashtable/object (-Facts)
and emits a redacted C34 avd-security-posture/v1 report mapped to avd-assess claims.
Compatible with Windows PowerShell 5.1 and PowerShell 7+.

.PARAMETER FactsPath
Path to an avd-current-state-facts/v1 JSON file to evaluate.

.PARAMETER Facts
In-memory avd-current-state-facts/v1 hashtable or object to evaluate.

.PARAMETER OutputPath
Optional output path where the redacted C34 JSON report is written.
#>
[CmdletBinding()]
param(
    [Parameter(ParameterSetName = 'Path', Mandatory)]
    [string]$FactsPath,

    [Parameter(ParameterSetName = 'Object', Mandatory)]
    [object]$Facts,

    [string]$OutputPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Get-FactProp {
    param([object]$Obj, [string]$Name, [object]$Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function Format-PostureItem {
    param(
        [string]$Id,
        [string]$AssessCheckId,
        [string]$Pillar,
        [string]$Status,
        [string]$ClaimRef,
        [string]$Message,
        [string]$RemediationHint = ''
    )
    $item = [ordered]@{
        id       = $Id
        pillar   = $Pillar
        status   = $Status
        claimRef = $ClaimRef
        message  = $Message
    }
    if (-not [string]::IsNullOrWhiteSpace($AssessCheckId)) {
        $item.assessCheckId = $AssessCheckId
    }
    if (-not [string]::IsNullOrWhiteSpace($RemediationHint)) {
        $item.remediationHint = $RemediationHint
    }
    return $item
}

$doc = if ($PSCmdlet.ParameterSetName -eq 'Path') {
    if (-not (Test-Path $FactsPath)) {
        throw "FactsPath not found: $FactsPath"
    }
    Get-Content -Path $FactsPath -Raw | ConvertFrom-Json
}
else {
    $Facts
}

$schema = Get-FactProp -Obj $doc -Name 'schema'
if ($schema -ne 'avd-current-state-facts/v1') {
    throw "Expected C11 schema 'avd-current-state-facts/v1', got '$schema'"
}

$subs = @(Get-FactProp -Obj $doc -Name 'subscriptions' -Default @())
$hostPools = @()
foreach ($s in $subs) {
    $hps = @(Get-FactProp -Obj $s -Name 'hostPools' -Default @())
    $hostPools += $hps
}

$checks = @()

# 1. Trusted Launch
$totalHosts = 0
$trustedHosts = 0
$hasTrusted = $false
foreach ($hp in $hostPools) {
    $sh = Get-FactProp -Obj $hp -Name 'sessionHosts'
    $t = Get-FactProp -Obj $sh -Name 'total'
    $tl = Get-FactProp -Obj $sh -Name 'trustedLaunch'
    if ($null -ne $t -and $null -ne $tl) {
        $hasTrusted = $true
        $totalHosts += [int]$t
        $trustedHosts += [int]$tl
    }
}
if (-not $hasTrusted -or $totalHosts -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-host-trusted-launch' -AssessCheckId 'asm-hosts-trusted-launch' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#trusted-launch' -Message 'No session host Trusted Launch counts present in C11 facts.')
}
elseif ($trustedHosts -ge $totalHosts) {
    $checks += (Format-PostureItem -Id 'sec-host-trusted-launch' -AssessCheckId 'asm-hosts-trusted-launch' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-security-guide#trusted-launch' -Message 'All collected session hosts have Trusted Launch enabled.')
}
else {
    $checks += (Format-PostureItem -Id 'sec-host-trusted-launch' -AssessCheckId 'asm-hosts-trusted-launch' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-security-guide#trusted-launch' -Message 'One or more collected session hosts lack Trusted Launch.' -RemediationHint 'Enable Trusted Launch (Secure Boot + vTPM) on AVD session host VMs.')
}

# 2. Encryption at host
$encHosts = 0
$hasEnc = $false
foreach ($hp in $hostPools) {
    $sh = Get-FactProp -Obj $hp -Name 'sessionHosts'
    $t = Get-FactProp -Obj $sh -Name 'total'
    $eh = Get-FactProp -Obj $sh -Name 'encryptionAtHost'
    if ($null -ne $t -and $null -ne $eh) {
        $hasEnc = $true
        $encHosts += [int]$eh
    }
}
if (-not $hasEnc -or $totalHosts -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-host-encryption-at-host' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:mcsb-avd-baseline#DP-5' -Message 'No encryptionAtHost counts present in C11 facts.')
}
elseif ($encHosts -ge $totalHosts) {
    $checks += (Format-PostureItem -Id 'sec-host-encryption-at-host' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:mcsb-avd-baseline#DP-5' -Message 'All collected session hosts have encryptionAtHost enabled.')
}
else {
    $checks += (Format-PostureItem -Id 'sec-host-encryption-at-host' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:mcsb-avd-baseline#DP-5' -Message 'One or more collected session hosts lack encryptionAtHost.' -RemediationHint 'Enable encryptionAtHost on session host VM profiles.')
}

# 3. RDP device & clipboard redirection
$redirectionVals = @()
foreach ($hp in $hostPools) {
    $red = Get-FactProp -Obj $hp -Name 'redirection'
    if ($null -ne $red) {
        $redirectionVals += @(
            (Get-FactProp -Obj $red -Name 'drives'),
            (Get-FactProp -Obj $red -Name 'clipboard'),
            (Get-FactProp -Obj $red -Name 'usb')
        )
    }
}
if ($redirectionVals.Count -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-host-rdp-redirection' -AssessCheckId 'asm-drive-usb-redirection-off' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#device-redirection' -Message 'No host pool redirection properties present in C11 facts.')
}
elseif ($redirectionVals -contains 'on') {
    $checks += (Format-PostureItem -Id 'sec-host-rdp-redirection' -AssessCheckId 'asm-drive-usb-redirection-off' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-security-guide#device-redirection' -Message 'Drive, clipboard, or USB redirection is enabled on one or more host pools.' -RemediationHint 'Disable drive, clipboard, and USB redirection in host pool RDP properties.')
}
elseif ($redirectionVals -contains 'default') {
    $checks += (Format-PostureItem -Id 'sec-host-rdp-redirection' -AssessCheckId 'asm-drive-usb-redirection-off' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'ref:avd-security-guide#device-redirection' -Message 'One or more redirection properties rely on default behavior rather than explicit off.' -RemediationHint 'Explicitly set drives, clipboard, and USB redirection to off in host pool RDP properties.')
}
else {
    $checks += (Format-PostureItem -Id 'sec-host-rdp-redirection' -AssessCheckId 'asm-drive-usb-redirection-off' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-security-guide#device-redirection' -Message 'Drive, clipboard, and USB redirection are explicitly disabled across collected host pools.')
}

# 4. EDR present
$edrMissingTotal = 0
$hasEdr = $false
foreach ($hp in $hostPools) {
    $sh = Get-FactProp -Obj $hp -Name 'sessionHosts'
    $em = Get-FactProp -Obj $sh -Name 'edrMissing'
    if ($null -ne $em) {
        $hasEdr = $true
        $edrMissingTotal += [int]$em
    }
}
if (-not $hasEdr) {
    $checks += (Format-PostureItem -Id 'sec-host-edr-present' -AssessCheckId 'asm-hosts-edr-present' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#edr-microsoft-or-third-party' -Message 'No edrMissing counts present in C11 facts.')
}
elseif ($edrMissingTotal -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-host-edr-present' -AssessCheckId 'asm-hosts-edr-present' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-security-guide#edr-microsoft-or-third-party' -Message 'Zero session hosts flagged for missing EDR.')
}
else {
    $checks += (Format-PostureItem -Id 'sec-host-edr-present' -AssessCheckId 'asm-hosts-edr-present' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-security-guide#edr-microsoft-or-third-party' -Message 'One or more session hosts are missing an active EDR agent.' -RemediationHint 'Onboard missing session hosts to Microsoft Defender for Endpoint or approved EDR.')
}

# 5. Defender for Servers plan
$vmTiers = @()
foreach ($s in $subs) {
    $dp = Get-FactProp -Obj $s -Name 'defenderPlans'
    $vmPlan = Get-FactProp -Obj $dp -Name 'VirtualMachines'
    if ($null -ne $vmPlan) { $vmTiers += $vmPlan }
}
if ($vmTiers.Count -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-ctrl-defender-servers' -AssessCheckId 'asm-defender-servers' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#defender-for-cloud' -Message 'No Defender for Cloud VirtualMachines plan tier present in C11 facts.')
}
elseif ($vmTiers -contains 'Free') {
    $checks += (Format-PostureItem -Id 'sec-ctrl-defender-servers' -AssessCheckId 'asm-defender-servers' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-security-guide#defender-for-cloud' -Message 'Defender for Cloud VirtualMachines plan is Free on one or more subscriptions.' -RemediationHint 'Enable Standard Defender for Cloud (VirtualMachines P1) in enterprise deployments.')
}
else {
    $checks += (Format-PostureItem -Id 'sec-ctrl-defender-servers' -AssessCheckId 'asm-defender-servers' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-security-guide#defender-for-cloud' -Message 'Defender for Cloud VirtualMachines plan is Standard across collected subscriptions.')
}

# 6. Azure Policy guardrails
$policySubs = @()
foreach ($s in $subs) {
    $pol = Get-FactProp -Obj $s -Name 'policy'
    $asgn = Get-FactProp -Obj $pol -Name 'assignments'
    if ($null -ne $asgn) { $policySubs += $pol }
}
if ($policySubs.Count -eq 0) {
    $checks += (Format-PostureItem -Id 'sec-ctrl-policy-guardrails' -AssessCheckId 'asm-policy-guardrails-assigned' -Pillar 'governance' -Status 'unknown' -ClaimRef 'ref:mcsb-avd-baseline#PA-7' -Message 'No Azure Policy assignment counts present in C11 facts.')
}
else {
    $zeroAsgn = @($policySubs | Where-Object { [int](Get-FactProp -Obj $_ -Name 'assignments') -eq 0 })
    $dne = @($policySubs | Where-Object {
        $v = Get-FactProp -Obj $_ -Name 'doNotEnforce'
        $null -ne $v -and [int]$v -gt 0
    })
    if ($zeroAsgn.Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-ctrl-policy-guardrails' -AssessCheckId 'asm-policy-guardrails-assigned' -Pillar 'governance' -Status 'fail' -ClaimRef 'ref:mcsb-avd-baseline#PA-7' -Message 'One or more subscriptions have zero Azure Policy guardrail assignments.' -RemediationHint 'Deploy avd-security policy-assignments.bicep baseline.')
    }
    elseif ($dne.Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-ctrl-policy-guardrails' -AssessCheckId 'asm-policy-guardrails-assigned' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:mcsb-avd-baseline#PA-7' -Message 'Policy assignments exist but one or more use DoNotEnforce mode.' -RemediationHint 'Switch policy assignments to Default enforcementMode.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-ctrl-policy-guardrails' -AssessCheckId 'asm-policy-guardrails-assigned' -Pillar 'governance' -Status 'pass' -ClaimRef 'ref:mcsb-avd-baseline#PA-7' -Message 'Azure Policy guardrail assignments are active and enforced.')
    }
}

# 7. Optional Near-Zero SIEM posture checks (emitted only when new C11 SIEM fields are collected)
$nearZeroSiemSummary = $null
$laEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'logAnalytics' } | Where-Object { $null -ne $_ })
$stEntries = @($subs | ForEach-Object { @(Get-FactProp -Obj $_ -Name 'storageAccounts' -Default @()) } | Where-Object { $null -ne $_ })
$monEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'monitoring' } | Where-Object { $null -ne $_ })

$hasSiemTelemetry = (
    (@($laEntries | Where-Object {
        $null -ne (Get-FactProp -Obj $_ -Name 'dailyQuotaGb') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'uncappedWorkspaces') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'quotaQueryStatus') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'quotaSaturatedEvents') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'billingAccountHeadroomStatus')
    }).Count -gt 0) -or
    (@($stEntries | Where-Object {
        $null -ne (Get-FactProp -Obj $_ -Name 'isColdLake') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'selfTargetingDiagnostics') -or
        $null -ne (Get-FactProp -Obj $_ -Name 'sharedKeyAccess')
    }).Count -gt 0) -or
    (@($monEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'activityLogAlerts') }).Count -gt 0)
)

if ($hasSiemTelemetry) {
    $quotaSatCount = 0
    $sumPositiveQuota = 0.0
    $hasPositiveQuota = $false
    $uncappedCount = 0
    $quotaQueryStatus = 'unknown'
    $headroomStatus = 'ok'
    $sentinelOn = $null
    $defenderLinked = $null
    $dataLakeOn = $null

    foreach ($la in $laEntries) {
        $qSat = Get-FactProp -Obj $la -Name 'quotaSaturatedEvents'
        $dq = Get-FactProp -Obj $la -Name 'dailyQuotaGb'
        $uc = Get-FactProp -Obj $la -Name 'uncappedWorkspaces'
        $qs = Get-FactProp -Obj $la -Name 'quotaQueryStatus'
        $hb = Get-FactProp -Obj $la -Name 'billingAccountHeadroomStatus'

        if ($null -ne $qSat) { $quotaSatCount += [int]$qSat }
        if ($null -ne $uc) {
            $uncappedCount += [int]$uc
        }
        if ($null -ne $dq) {
            if ([double]$dq -lt 0) {
                if ($null -eq $uc) { $uncappedCount += 1 }
            }
            else {
                $sumPositiveQuota += [double]$dq
                $hasPositiveQuota = $true
            }
        }

        if ($null -ne $qs) {
            $qsStr = [string]$qs
            if ($qsStr -eq 'failed') { $quotaQueryStatus = 'failed' }
            elseif ($qsStr -eq 'skipped' -and $quotaQueryStatus -ne 'failed') { $quotaQueryStatus = 'skipped' }
            elseif ($qsStr -eq 'partial' -and $quotaQueryStatus -notin @('failed', 'skipped')) { $quotaQueryStatus = 'partial' }
            elseif ($qsStr -eq 'ok' -and $quotaQueryStatus -eq 'unknown') { $quotaQueryStatus = 'ok' }
        }

        if ($hb -eq 'exceeded') { $headroomStatus = 'exceeded' }
        elseif ($hb -eq 'warning-unverified-billing-read' -and $headroomStatus -ne 'exceeded') { $headroomStatus = 'warning-unverified-billing-read' }

        $laSent = Get-FactProp -Obj $la -Name 'sentinelEnabled'
        if ($null -ne $laSent) {
            if ($true -eq [bool]$laSent) { $sentinelOn = $true }
            elseif ($null -eq $sentinelOn) { $sentinelOn = $false }
        }
        $laDef = Get-FactProp -Obj $la -Name 'defenderPortalLinked'
        if ($null -ne $laDef) {
            if ($true -eq [bool]$laDef) { $defenderLinked = $true }
            elseif ($null -eq $defenderLinked) { $defenderLinked = $false }
        }
        $laLake = Get-FactProp -Obj $la -Name 'sentinelDataLakeAttached'
        if ($null -ne $laLake) {
            if ($true -eq [bool]$laLake) { $dataLakeOn = $true }
            elseif ($null -eq $dataLakeOn) { $dataLakeOn = $false }
        }
    }

    $markedColdLake = @($stEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'isColdLake') })
    $coldLakeAccounts = @(
        if ($markedColdLake.Count -gt 0) {
            $stEntries | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'isColdLake' -Default $false) }
        }
    )

    $selfLoop = $null
    $sharedKeyOn = $null
    if ($coldLakeAccounts.Count -gt 0) {
        $selfLoop = (@($coldLakeAccounts | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'selfTargetingDiagnostics' -Default $false) }).Count -gt 0)
        $sharedKeyOn = (@($coldLakeAccounts | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'sharedKeyAccess' -Default $false) }).Count -gt 0)
    }
    elseif (@($stEntries | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'selfTargetingDiagnostics' -Default $false) }).Count -gt 0) {
        $selfLoop = $true
    }

    $alertTotal = 0
    foreach ($m in $monEntries) {
        $ac = Get-FactProp -Obj $m -Name 'activityLogAlerts'
        if ($null -ne $ac) { $alertTotal += [int]$ac }
    }

    $dailyQuotaOut = if ($uncappedCount -gt 0 -and -not $hasPositiveQuota) {
        $null
    }
    elseif ($hasPositiveQuota) {
        [Math]::Round($sumPositiveQuota, 4)
    }
    else {
        $null
    }

    $quotaSaturatedOut = if ($quotaSatCount -gt 0) {
        $true
    }
    elseif ($quotaQueryStatus -eq 'ok') {
        $false
    }
    else {
        $null
    }

    $nearZeroSiemSummary = [ordered]@{
        sentinelEnabled              = $sentinelOn
        defenderPortalLinked         = $defenderLinked
        sentinelDataLakeAttached     = $dataLakeOn
        dailyQuotaGb                 = $dailyQuotaOut
        uncappedWorkspaces           = $uncappedCount
        quotaQueryStatus             = $quotaQueryStatus
        quotaSaturatedDetected       = $quotaSaturatedOut
        billingAccountHeadroomStatus = $headroomStatus
        activityLogAlertCount        = $alertTotal
        lakeSelfLoggingDetected      = $selfLoop
    }

    if ($uncappedCount -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-siem-near-zero-cap' -AssessCheckId '' -Pillar 'cost' -Status 'fail' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message "$uncappedCount Log Analytics workspace(s) are uncapped (dailyQuotaGb = -1)." -RemediationHint 'Set dailyQuotaGb to 0.05 in lab (<= 0.02 if Billing Account Reader is unavailable).')
    }
    elseif ($null -eq $dailyQuotaOut) {
        $checks += (Format-PostureItem -Id 'sec-siem-near-zero-cap' -AssessCheckId '' -Pillar 'cost' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Log Analytics dailyQuotaGb telemetry not collected.' -RemediationHint 'Run avd-current-state C11 collector against Log Analytics workspaces.')
    }
    elseif ($dailyQuotaOut -gt 0.05) {
        $checks += (Format-PostureItem -Id 'sec-siem-near-zero-cap' -AssessCheckId '' -Pillar 'cost' -Status 'warn' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message "Combined Log Analytics dailyQuotaGb ($dailyQuotaOut GB/day) exceeds the 0.05 GB/day lab baseline." -RemediationHint 'Verify 5 GB/mo billing-account headroom or lower dailyQuotaGb.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-siem-near-zero-cap' -AssessCheckId '' -Pillar 'cost' -Status 'pass' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message "All Log Analytics workspaces are capped (combined dailyQuotaGb = $dailyQuotaOut GB/day).")
    }

    if ($quotaSatCount -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-siem-quota-saturation' -AssessCheckId '' -Pillar 'operations' -Status 'fail' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message "Log Analytics workspace hit dailyQuotaGb saturation ($quotaSatCount _LogOperation events)." -RemediationHint 'Inspect ingested tables or raise dailyQuotaGb within the billing-account 5 GB/mo headroom.')
    }
    elseif ($quotaQueryStatus -in @('failed', 'skipped', 'unknown')) {
        $checks += (Format-PostureItem -Id 'sec-siem-quota-saturation' -AssessCheckId '' -Pillar 'operations' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message "_LogOperation OverQuota telemetry unavailable (status: $quotaQueryStatus)." -RemediationHint 'Grant Log Analytics Reader on the workspace and re-run C11 collection.')
    }
    elseif ($quotaQueryStatus -eq 'partial') {
        $checks += (Format-PostureItem -Id 'sec-siem-quota-saturation' -AssessCheckId '' -Pillar 'operations' -Status 'warn' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message '_LogOperation OverQuota telemetry was partial across workspaces.' -RemediationHint 'Verify workspace query permissions on every SIEM workspace.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-siem-quota-saturation' -AssessCheckId '' -Pillar 'operations' -Status 'pass' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Zero _LogOperation daily quota saturation events observed.')
    }

    if ($true -eq $selfLoop -or $true -eq $sharedKeyOn) {
        $checks += (Format-PostureItem -Id 'sec-siem-cold-lake-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Cold-lake storage has sharedKeyAccess enabled or a self-targeting diagnostic setting.' -RemediationHint 'Disable allowSharedKeyAccess and remove self-targeting StorageRead/Write/Delete diagnostics.')
    }
    elseif ($coldLakeAccounts.Count -eq 0) {
        $checks += (Format-PostureItem -Id 'sec-siem-cold-lake-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'No storage account marked as cold-lake (isColdLake=true) in C11 telemetry.' -RemediationHint 'Tag the cold-lake account with avd-siem-role=cold-lake and collect C11 storageAccounts.isColdLake.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-siem-cold-lake-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Cold-lake storage enforces sharedKeyAccess=false with zero self-targeting diagnostic settings.')
    }

    if ($headroomStatus -eq 'exceeded') {
        $checks += (Format-PostureItem -Id 'sec-siem-billing-headroom' -AssessCheckId '' -Pillar 'cost' -Status 'fail' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Billing-account PAYG Log Analytics ingestion exceeds the 5 GB/mo free allowance.' -RemediationHint 'Lower dailyQuotaGb or register explicit go batch budget approval.')
    }
    elseif ($headroomStatus -eq 'warning-unverified-billing-read') {
        $checks += (Format-PostureItem -Id 'sec-siem-billing-headroom' -AssessCheckId '' -Pillar 'cost' -Status 'warn' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Billing Account Reader access unavailable; 5 GB/mo PAYG headroom unverified.' -RemediationHint 'Lower dailyQuotaGb to 0.02 or grant read-only Billing Account Reader for preflight.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-siem-billing-headroom' -AssessCheckId '' -Pillar 'cost' -Status 'pass' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Billing-account PAYG Log Analytics headroom is within the 5 GB/mo allowance.')
    }
}

# Optional AOF defensible-architecture checks (ADR 0047). Emitted only when at least one
# additive C11 telemetry field is present so existing 6-check and 10-check outputs stay unchanged.
$netEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'network' } | Where-Object { $null -ne $_ })
$kvEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'keyVaults' } | Where-Object { $null -ne $_ })

$hasEgressField = (@($netEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'sessionHostEgressRestricted') }).Count -gt 0)
$hasEastWestField = (@($netEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'sessionHostEastWestDenied') }).Count -gt 0)
$hasMiBroadField = (@($hostPools | Where-Object {
            $sh = Get-FactProp -Obj $_ -Name 'sessionHosts'
            $null -ne (Get-FactProp -Obj $sh -Name 'managedIdentityBroadRbac')
        }).Count -gt 0)
$hasCanaryKvField = (@($kvEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'canaryCount') }).Count -gt 0)
$hasCanaryHpField = (@($monEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'canaryHostPoolCount') }).Count -gt 0)
$hasGhostTrapField = (@($monEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'ghostTrapCount') }).Count -gt 0)
$hasCanaryField = ($hasCanaryKvField -or $hasCanaryHpField -or $hasGhostTrapField)
$hasContainmentField = (@($monEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'preauthorizedContainmentEnabled') }).Count -gt 0)
$hasOverQuotaAlertField = (@($monEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'overQuotaAlertConfigured') }).Count -gt 0)

$hasAofTelemetry = ($hasEgressField -or $hasEastWestField -or $hasMiBroadField -or $hasCanaryField -or $hasContainmentField -or $hasOverQuotaAlertField)

if ($hasAofTelemetry) {
    # 1. Session-host outbound egress restriction
    if (-not $hasEgressField) {
        $checks += (Format-PostureItem -Id 'sec-host-egress-default-deny' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:lasr#starting-points' -Message 'No sessionHostEgressRestricted telemetry present in C11 facts.')
    }
    elseif (@($netEntries | Where-Object { $false -eq (Get-FactProp -Obj $_ -Name 'sessionHostEgressRestricted') }).Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-host-egress-default-deny' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:lasr#starting-points' -Message 'One or more session-host subnets lack default-deny outbound egress or firewall routing.' -RemediationHint 'Enable restrictSessionHostEgress (Standalone) or route 0.0.0.0/0 through a hub firewall (HubPeered).')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-host-egress-default-deny' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:lasr#starting-points' -Message 'All collected session-host subnets restrict outbound egress explicitly.')
    }

    # 2. Session-host intra-subnet east-west isolation
    if (-not $hasEastWestField) {
        $checks += (Format-PostureItem -Id 'sec-host-east-west-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No sessionHostEastWestDenied telemetry present in C11 facts.')
    }
    elseif (@($netEntries | Where-Object { $false -eq (Get-FactProp -Obj $_ -Name 'sessionHostEastWestDenied') }).Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-host-east-west-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'gap:aof-defensible-architecture' -Message 'One or more session-host subnets permit intra-subnet east-west traffic.' -RemediationHint 'Set denySessionHostEastWest = true in avd-landing-zone network.bicep.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-host-east-west-isolation' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'All collected session-host subnets deny intra-subnet east-west traffic.')
    }

    # 3. Session-host managed identity least privilege (requires totalHosts > 0 so empty pools never false-pass)
    if (-not $hasMiBroadField -or $totalHosts -eq 0) {
        $checks += (Format-PostureItem -Id 'sec-host-mi-least-privilege' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:lasr#starting-points' -Message 'No session-host managedIdentityBroadRbac counts present (or zero session hosts in scope).')
    }
    else {
        $broadMiTotal = 0
        foreach ($hp in $hostPools) {
            $sh = Get-FactProp -Obj $hp -Name 'sessionHosts'
            $bm = Get-FactProp -Obj $sh -Name 'managedIdentityBroadRbac'
            if ($null -ne $bm) { $broadMiTotal += [int]$bm }
        }
        if ($broadMiTotal -gt 0) {
            $checks += (Format-PostureItem -Id 'sec-host-mi-least-privilege' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:lasr#starting-points' -Message "$broadMiTotal session host(s) carry managed identities with broad Azure RBAC reachable over IMDS." -RemediationHint 'Remove broad/write RBAC from session-host VM managed identities.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-host-mi-least-privilege' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:lasr#starting-points' -Message 'Zero collected session hosts carry broad managed-identity RBAC assignments.')
        }
    }

    # 4. Canary deception presence (opt-in Honey Key Vault, Honey Host Pool, or Ghost Trap, excluded from data-plane probes)
    if (-not $hasCanaryField) {
        $checks += (Format-PostureItem -Id 'sec-canary-deception' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No canary deception telemetry (canaryCount, canaryHostPoolCount, or ghostTrapCount) present in C11 facts.')
    }
    else {
        $canaryTotal = 0
        foreach ($kv in $kvEntries) {
            $cc = Get-FactProp -Obj $kv -Name 'canaryCount'
            if ($null -ne $cc) { $canaryTotal += [int]$cc }
        }
        foreach ($mon in $monEntries) {
            $hpc = Get-FactProp -Obj $mon -Name 'canaryHostPoolCount'
            if ($null -ne $hpc) { $canaryTotal += [int]$hpc }
            $gtc = Get-FactProp -Obj $mon -Name 'ghostTrapCount'
            if ($null -ne $gtc) { $canaryTotal += [int]$gtc }
        }
        if ($canaryTotal -gt 0) {
            $checks += (Format-PostureItem -Id 'sec-canary-deception' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message "$canaryTotal canary-tagged deception resource(s) present (excluded from data-plane sweeps).")
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-canary-deception' -AssessCheckId '' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No canary-tagged deception resource deployed.' -RemediationHint 'Optionally enable enableCanaryDeception = true (and/or enableHoneyHostPool = true) in avd-landing-zone/planes/security/ for $0 control-plane decoy alerts.')
        }
    }

    # 5. Pre-authorized deterministic L1 single-host containment
    if (-not $hasContainmentField) {
        $checks += (Format-PostureItem -Id 'sec-preauthorized-containment' -AssessCheckId '' -Pillar 'operations' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No preauthorizedContainmentEnabled telemetry present in C11 facts.')
    }
    elseif (@($monEntries | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'preauthorizedContainmentEnabled') }).Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-preauthorized-containment' -AssessCheckId '' -Pillar 'operations' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'Deterministic non-LLM L1 single-host containment is enabled.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-preauthorized-containment' -AssessCheckId '' -Pillar 'operations' -Status 'warn' -ClaimRef 'gap:aof-defensible-architecture' -Message 'Deterministic L1 single-host containment is disabled (manual L2 response only).' -RemediationHint 'Optionally enable enablePreauthorizedContainment = true in avd-landing-zone/planes/security/.')
    }

    # 6. Real-time OverQuota spike paging
    if (-not $hasOverQuotaAlertField) {
        $checks += (Format-PostureItem -Id 'sec-siem-overquota-paging' -AssessCheckId '' -Pillar 'operations' -Status 'unknown' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'No overQuotaAlertConfigured telemetry present in C11 facts.')
    }
    elseif (@($monEntries | Where-Object { $true -eq (Get-FactProp -Obj $_ -Name 'overQuotaAlertConfigured') }).Count -gt 0) {
        $checks += (Format-PostureItem -Id 'sec-siem-overquota-paging' -AssessCheckId '' -Pillar 'operations' -Status 'pass' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'Real-time alert rule is configured for unexpected _LogOperation OverQuota spikes.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-siem-overquota-paging' -AssessCheckId '' -Pillar 'operations' -Status 'warn' -ClaimRef 'ref:avd-security-guide#audit-logs' -Message 'No real-time _LogOperation OverQuota spike alert configured (relies on daily C11 check).' -RemediationHint 'Optionally configure a Scheduled Query Alert wired to an Azure Monitor Action Group for unexpected OverQuota spikes.')
    }
}

# 9. Optional DART 4582026 control-plane & Tier 0 hygiene posture checks (emitted only when additive C11 fields are collected)
$dartKvEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'keyVaults' } | Where-Object { $null -ne $_ })
$dartMonEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'monitoring' } | Where-Object { $null -ne $_ })
$dartNetEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'network' } | Where-Object { $null -ne $_ })
$dartRvEntries = @($subs | ForEach-Object { Get-FactProp -Obj $_ -Name 'recoveryVaults' } | Where-Object { $null -ne $_ })

$hasTenantRootKvSpField = (@($dartKvEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'tenantRootServicePrincipalRoles') }).Count -gt 0)
$hasAutomationAccountsField = (@($dartMonEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'automationAccounts') }).Count -gt 0)
$hasAutomationLocalAuthField = (@($dartMonEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'automationLocalAuthEnabled') }).Count -gt 0)
$hasBastionHostsField = (@($dartNetEntries | Where-Object { $null -ne (Get-FactProp -Obj $_ -Name 'bastionHosts') }).Count -gt 0)
$hasRecoveryVaultsField = ($dartRvEntries.Count -gt 0)

if ($hasTenantRootKvSpField -or $hasAutomationAccountsField -or $hasAutomationLocalAuthField -or $hasBastionHostsField -or $hasRecoveryVaultsField) {
    # 1. Tenant Root Key Vault service principal role assignments
    if (-not $hasTenantRootKvSpField) {
        $checks += (Format-PostureItem -Id 'sec-dart-tenant-root-kv-sp' -AssessCheckId '' -Pillar 'identity' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No tenantRootServicePrincipalRoles telemetry present in C11 facts.')
    }
    else {
        $kvSpSum = 0
        foreach ($kv in $dartKvEntries) {
            $v = Get-FactProp -Obj $kv -Name 'tenantRootServicePrincipalRoles'
            if ($null -ne $v) { $kvSpSum += [int]$v }
        }
        if ($kvSpSum -eq 0) {
            $checks += (Format-PostureItem -Id 'sec-dart-tenant-root-kv-sp' -AssessCheckId '' -Pillar 'identity' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'Zero service principal assignments hold Key Vault Administrator or Key Vault Secrets User at Tenant Root scope.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-dart-tenant-root-kv-sp' -AssessCheckId '' -Pillar 'identity' -Status 'fail' -ClaimRef 'gap:aof-defensible-architecture' -Message "$kvSpSum service principal assignment(s) hold privileged Key Vault roles at Tenant Root scope." -RemediationHint 'Remove service principal assignments from Key Vault Administrator and Key Vault Secrets User at Tenant Root per DART 4582026.')
        }
    }

    # 2. Azure Automation local authentication disabled
    if (-not $hasAutomationLocalAuthField) {
        $checks += (Format-PostureItem -Id 'sec-dart-automation-local-auth' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No automationLocalAuthEnabled telemetry present in C11 facts.')
    }
    else {
        $localAuthSum = 0
        foreach ($mon in $dartMonEntries) {
            $v = Get-FactProp -Obj $mon -Name 'automationLocalAuthEnabled'
            if ($null -ne $v) { $localAuthSum += [int]$v }
        }
        if ($localAuthSum -eq 0) {
            $checks += (Format-PostureItem -Id 'sec-dart-automation-local-auth' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'Zero Azure Automation accounts have local authentication enabled.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-dart-automation-local-auth' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'gap:aof-defensible-architecture' -Message "$localAuthSum Azure Automation account(s) allow local authentication." -RemediationHint 'Set disableLocalAuth: true on Azure Automation accounts and audit runbooks, webhooks, and RBAC per DART 4582026.')
        }
    }

    # 3. Azure Bastion host inventory for C2 review
    if (-not $hasBastionHostsField) {
        $checks += (Format-PostureItem -Id 'sec-dart-bastion-inventory' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No bastionHosts telemetry present in C11 facts.')
    }
    else {
        $bastionSum = 0
        foreach ($net in $dartNetEntries) {
            $v = Get-FactProp -Obj $net -Name 'bastionHosts'
            if ($null -ne $v) { $bastionSum += [int]$v }
        }
        if ($bastionSum -eq 0) {
            $checks += (Format-PostureItem -Id 'sec-dart-bastion-inventory' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No Azure Bastion hosts deployed in collected subscriptions.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-dart-bastion-inventory' -AssessCheckId '' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'gap:aof-defensible-architecture' -Message "$bastionSum Azure Bastion host(s) deployed." -RemediationHint 'Verify every Azure Bastion host and its RBAC ACLs are authorized per DART 4582026 C2 audit guidance.')
        }
    }

    # 4. Recovery Services vault immutability for Tier 0 cloud assets
    if (-not $hasRecoveryVaultsField) {
        $checks += (Format-PostureItem -Id 'sec-dart-recovery-vault-immutability' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No recoveryVaults telemetry present in C11 facts.')
    }
    else {
        $rvTotal = 0
        $rvImmutable = 0
        foreach ($rv in $dartRvEntries) {
            $t = Get-FactProp -Obj $rv -Name 'total'
            $imm = Get-FactProp -Obj $rv -Name 'immutableVaults'
            if ($null -ne $t) { $rvTotal += [int]$t }
            if ($null -ne $imm) { $rvImmutable += [int]$imm }
        }
        if ($rvTotal -eq 0) {
            $checks += (Format-PostureItem -Id 'sec-dart-recovery-vault-immutability' -AssessCheckId '' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'gap:aof-defensible-architecture' -Message 'No Recovery Services vaults collected.' -RemediationHint 'Verify Tier 0 cloud assets have immutable Recovery Services vault backups per DART 4582026.')
        }
        elseif ($rvImmutable -ge $rvTotal) {
            $checks += (Format-PostureItem -Id 'sec-dart-recovery-vault-immutability' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'gap:aof-defensible-architecture' -Message 'All collected Recovery Services vaults have immutability enabled.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-dart-recovery-vault-immutability' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'gap:aof-defensible-architecture' -Message 'One or more Recovery Services vaults lack immutability.' -RemediationHint 'Enable immutability on Recovery Services vaults protecting Tier 0 cloud assets per DART 4582026.')
        }
    }
}

$passCount = @($checks | Where-Object { $_.status -eq 'pass' }).Count
$warnCount = @($checks | Where-Object { $_.status -eq 'warn' }).Count
$failCount = @($checks | Where-Object { $_.status -eq 'fail' }).Count
$unknownCount = @($checks | Where-Object { $_.status -eq 'unknown' }).Count

$checkMap = @{}
foreach ($chk in $checks) { $checkMap[$chk.id] = $chk.status }
function ConvertTo-DefensibleBool {
    param([string]$CheckId)
    if (-not $checkMap.ContainsKey($CheckId)) { return $null }
    switch ($checkMap[$CheckId]) {
        'pass' { return $true }
        'fail' { return $false }
        default { return $null }
    }
}
$aofCheckIds = @(
    'sec-host-egress-default-deny', 'sec-host-east-west-isolation', 'sec-host-mi-least-privilege',
    'sec-canary-deception', 'sec-preauthorized-containment', 'sec-siem-overquota-paging',
    'sec-dart-tenant-root-kv-sp', 'sec-dart-automation-local-auth', 'sec-dart-recovery-vault-immutability'
)
$defensibleSummary = $null
if (@($aofCheckIds | Where-Object { $checkMap.ContainsKey($_) }).Count -gt 0) {
    $defensibleSummary = [ordered]@{
        egressRestricted              = ConvertTo-DefensibleBool 'sec-host-egress-default-deny'
        eastWestIsolated              = ConvertTo-DefensibleBool 'sec-host-east-west-isolation'
        hostMiLeastPrivilege          = ConvertTo-DefensibleBool 'sec-host-mi-least-privilege'
        canaryDeployed                = ConvertTo-DefensibleBool 'sec-canary-deception'
        preauthorizedContainmentReady = ConvertTo-DefensibleBool 'sec-preauthorized-containment'
        overQuotaPagingReady          = ConvertTo-DefensibleBool 'sec-siem-overquota-paging'
        tenantRootKvSpClean           = ConvertTo-DefensibleBool 'sec-dart-tenant-root-kv-sp'
        automationLocalAuthClean      = ConvertTo-DefensibleBool 'sec-dart-automation-local-auth'
        tier0BackupImmutable          = ConvertTo-DefensibleBool 'sec-dart-recovery-vault-immutability'
    }
}

$report = [ordered]@{
    schema    = 'avd-security-posture/v1'
    checkedAt = (Get-Date).ToUniversalTime().ToString('o')
    mode      = 'c11-facts'
    summary   = [ordered]@{
        total   = $checks.Count
        pass    = $passCount
        warn    = $warnCount
        fail    = $failCount
        unknown = $unknownCount
    }
    checks    = $checks
}
if ($null -ne $nearZeroSiemSummary) {
    $report.nearZeroSiem = $nearZeroSiemSummary
}
if ($null -ne $defensibleSummary) {
    $report.defensibleArchitecture = $defensibleSummary
}

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    $dir = Split-Path -Parent $OutputPath
    if ($dir -and -not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $report | ConvertTo-Json -Depth 6 | Set-Content -Path $OutputPath -Encoding UTF8
}

return $report
