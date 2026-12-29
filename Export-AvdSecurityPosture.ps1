# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.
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

.PARAMETER IncludeStaffAiPosture
Optional switch to evaluate and emit the five Plane B Staff AI Governance posture checks (Decision 0057). Omitted by default to preserve existing summary counts.

.PARAMETER StaffAiGraphPosture
Optional read-only Graph, Intune, Entra, or Purview posture object or hashtable for Plane B Staff AI checks. Passing this object enables Plane B evaluation; omitted or null fields report unknown (never false-pass).

.PARAMETER DeployConfigPath
Optional path to a local deploy-config/v2 JSON file. When supplied (or when C11 subscriptions[].counts carries isLabDeployment/waiver telemetry), emits additive aggregate-only C34 checks (sec-deploy-is-lab and sec-security-waivers-summary) without leaking controlId, threatId, approvedBy, reason, or IDs.

.PARAMETER NowUtc
Optional ISO-8601 UTC timestamp string used for deterministic offline securityWaivers[] evaluation when -DeployConfigPath is supplied. Defaults to the current UTC clock when omitted.
#>
[CmdletBinding()]
param(
    [Parameter(ParameterSetName = 'Path', Mandatory)]
    [string]$FactsPath,

    [Parameter(ParameterSetName = 'Object', Mandatory)]
    [object]$Facts,

    [string]$OutputPath = '',

    [switch]$IncludeStaffAiPosture,

    [object]$StaffAiGraphPosture = $null,

    [string]$DeployConfigPath = '',

    [object]$NowUtc = $null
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

function ConvertTo-PostureWaiverUtc {
    param([object]$Value)
    if ($null -eq $Value -or $Value -isnot [string]) { return $null }
    $s = [string]$Value
    if ($s -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$') { return $null }
    $dt = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]([System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal)
    $formats = [string[]]@(
        "yyyy-MM-dd'T'HH:mm:ss'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.f'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ffffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'"
    )
    if ([datetime]::TryParseExact($s, $formats, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$dt)) {
        return $dt.ToUniversalTime()
    }
    return $null
}

function Test-PostureWaiverReasonClean {
    param([object]$ReasonValue)
    if ($ReasonValue -isnot [string]) { return $false }
    $reason = [string]$ReasonValue
    if ($reason.Length -lt 12 -or $reason.Length -gt 480) { return $false }
    if ($reason -notmatch '\S') { return $false }
    $runeCount = 0
    for ($idx = 0; $idx -lt $reason.Length; $idx++) {
        $ch = $reason[$idx]
        if ([char]::IsHighSurrogate($ch)) {
            if (($idx + 1) -lt $reason.Length -and [char]::IsLowSurrogate($reason[$idx + 1])) {
                $cp = [char]::ConvertToUtf32($reason, $idx)
                $idx++
            }
            else {
                return $false
            }
        }
        elseif ([char]::IsLowSurrogate($ch)) {
            return $false
        }
        else {
            $cp = [int]$ch
        }
        $runeCount++
        if (
            ($cp -ge 0x0000 -and $cp -le 0x001F) -or
            ($cp -ge 0x007F -and $cp -le 0x009F) -or
            $cp -eq 0x00AD -or
            $cp -eq 0x034F -or
            $cp -eq 0x061C -or
            ($cp -ge 0x200B -and $cp -le 0x200F) -or
            ($cp -ge 0x2028 -and $cp -le 0x202E) -or
            ($cp -ge 0x2060 -and $cp -le 0x2064) -or
            ($cp -ge 0x2066 -and $cp -le 0x2069) -or
            ($cp -ge 0xFE00 -and $cp -le 0xFE0F) -or
            $cp -eq 0xFEFF -or
            $cp -eq 0xFFFD -or
            ($cp -ge 0xFFF9 -and $cp -le 0xFFFB) -or
            ($cp -ge 0xE0000 -and $cp -le 0xE007F) -or
            ($cp -ge 0xE0100 -and $cp -le 0xE01EF)
        ) {
            return $false
        }
    }
    if ($runeCount -lt 12 -or $runeCount -gt 240) { return $false }
    return $true
}

function Get-PostureDeployConfigWaiverSummary {
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$ThreatRegisterPath,
        [object]$EvaluationNowUtc = $null
    )
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "DeployConfigPath not found: $ConfigPath"
    }
    if (-not (Test-Path -LiteralPath $ThreatRegisterPath -PathType Leaf)) {
        throw "Threat register not found: $ThreatRegisterPath"
    }
    $nowDt = if ($null -eq $EvaluationNowUtc -or ($EvaluationNowUtc -is [string] -and [string]::IsNullOrWhiteSpace($EvaluationNowUtc))) {
        [datetime]::UtcNow
    }
    elseif ($EvaluationNowUtc -is [datetime]) {
        $EvaluationNowUtc.ToUniversalTime()
    }
    elseif ($EvaluationNowUtc -is [DateTimeOffset]) {
        $EvaluationNowUtc.UtcDateTime
    }
    else {
        $parsedNow = ConvertTo-PostureWaiverUtc -Value $EvaluationNowUtc
        if ($null -eq $parsedNow) {
            throw "Invalid NowUtc timestamp: '$EvaluationNowUtc'"
        }
        $parsedNow
    }

    $cfgText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $ConfigPath).ProviderPath, [System.Text.Encoding]::UTF8)
    $jsonParseParams = @{ ErrorAction = 'Stop' }
    if ($PSVersionTable.PSVersion.Major -ge 7) { $jsonParseParams['DateKind'] = 'String' }
    $cfg = $cfgText | ConvertFrom-Json @jsonParseParams
    if ($null -eq $cfg) { throw "DeployConfigPath parsed to null: $ConfigPath" }
    $cfgSchema = "$(Get-FactProp -Obj $cfg -Name 'schema' -Default '')".Trim()
    if ($cfgSchema -and $cfgSchema -cne 'deploy-config/v2') {
        throw "Expected deploy-config/v2 schema, got '$cfgSchema'"
    }

    $trText = [System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $ThreatRegisterPath).ProviderPath, [System.Text.Encoding]::UTF8)
    $tr = $trText | ConvertFrom-Json -ErrorAction Stop
    $c38Controls = @{}
    foreach ($t in @(Get-FactProp -Obj $tr -Name 'threats' -Default @())) {
        $tid = "$(Get-FactProp -Obj $t -Name 'id' -Default '')".Trim()
        foreach ($c in @(Get-FactProp -Obj $t -Name 'controls' -Default @())) {
            $cid = "$(Get-FactProp -Obj $c -Name 'controlId' -Default '')".Trim()
            if ($tid -and $cid) {
                $wVal = Get-FactProp -Obj $c -Name 'waivable' -Default $false
                $c38Controls["$tid|$cid"] = [bool]($wVal -eq $true -or "$wVal" -eq 'True' -or "$wVal" -eq '1')
            }
        }
    }

    $rawIsLab = Get-FactProp -Obj $cfg -Name 'isLab' -Default $null
    $isLabBool = if ($null -eq $rawIsLab) { $null } else { [bool]($rawIsLab -eq $true -or "$rawIsLab" -eq 'True' -or "$rawIsLab" -eq '1') }

    $waiversRaw = Get-FactProp -Obj $cfg -Name 'securityWaivers' -Default $null
    $waivers = @(if ($null -ne $waiversRaw) { $waiversRaw })
    $activeCount = 0
    $expiredCount = 0
    $invalidCount = 0
    $seenPairs = @{}

    $allowedWaiverProps = @('controlId', 'threatId', 'reason', 'issuedUtc', 'expiresUtc', 'approvedBy')
    for ($idx = 0; $idx -lt $waivers.Count; $idx++) {
        $w = $waivers[$idx]
        if ($null -eq $w -or $w -is [string] -or $w -is [ValueType] -or $w -is [System.Collections.IList]) {
            $invalidCount++
            continue
        }
        if ($idx -ge 25) {
            $invalidCount++
            continue
        }
        $wPropNames = if ($w -is [System.Collections.IDictionary]) {
            @($w.Keys | ForEach-Object { "$_" })
        } else {
            @($w.PSObject.Properties | ForEach-Object { $_.Name })
        }
        $hasDisallowedProp = $false
        if ($wPropNames.Count -gt 6) {
            $hasDisallowedProp = $true
        } else {
            foreach ($pName in $wPropNames) {
                if ($allowedWaiverProps -cnotcontains $pName) {
                    $hasDisallowedProp = $true
                    break
                }
            }
        }
        if ($hasDisallowedProp) {
            $invalidCount++
            continue
        }
        $cid = Get-FactProp -Obj $w -Name 'controlId' -Default $null
        $tid = Get-FactProp -Obj $w -Name 'threatId' -Default $null
        $rawApprover = Get-FactProp -Obj $w -Name 'approvedBy' -Default $null
        $rawReason = Get-FactProp -Obj $w -Name 'reason' -Default $null
        $issuedRaw = Get-FactProp -Obj $w -Name 'issuedUtc' -Default $null
        $expiresRaw = Get-FactProp -Obj $w -Name 'expiresUtc' -Default $null

        if ($cid -isnot [string] -or $cid.Length -lt 1 -or $cid.Length -gt 64 -or $cid -cnotmatch '^[A-Za-z0-9._-]+$') {
            $invalidCount++
            continue
        }
        if ($tid -isnot [string] -or $tid.Length -lt 1 -or $tid.Length -gt 16 -or $tid -cnotmatch '^AVD-T\d{2}$') {
            $invalidCount++
            continue
        }
        $pairKey = "$tid|$cid"
        if ($seenPairs.ContainsKey($pairKey)) {
            $invalidCount++
            continue
        }
        $seenPairs[$pairKey] = $true

        if ($rawApprover -isnot [string] -or $rawApprover -cnotmatch '^[a-z0-9][a-z0-9._-]{1,63}$') {
            $invalidCount++
            continue
        }
        if (-not (Test-PostureWaiverReasonClean -ReasonValue $rawReason)) {
            $invalidCount++
            continue
        }
        $issuedDt = ConvertTo-PostureWaiverUtc -Value $issuedRaw
        $expiresDt = ConvertTo-PostureWaiverUtc -Value $expiresRaw
        if ($null -eq $issuedDt -or $null -eq $expiresDt) {
            $invalidCount++
            continue
        }
        if ($expiresDt -lt $issuedDt) {
            $invalidCount++
            continue
        }
        if (($expiresDt - $issuedDt).TotalDays -gt 180) {
            $invalidCount++
            continue
        }
        if ($issuedDt -gt $nowDt) {
            $invalidCount++
            continue
        }
        if (-not $c38Controls.ContainsKey($pairKey) -or -not $c38Controls[$pairKey]) {
            $invalidCount++
            continue
        }
        if ($expiresDt -lt $nowDt) {
            $expiredCount++
            continue
        }
        $activeCount++
    }

    return [pscustomobject]@{
        IsLab              = $isLabBool
        ActiveWaiverCount  = [int]$activeCount
        ExpiredWaiverCount = [int]$expiredCount
        InvalidWaiverCount = [int]$invalidCount
    }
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

# 9. Optional Plane B Staff AI Governance posture checks (Decision 0057)
if ($IncludeStaffAiPosture.IsPresent -or $null -ne $StaffAiGraphPosture) {
    $dirClipOff = Get-FactProp -Obj $StaffAiGraphPosture -Name 'directionalClipboardServerToClientDisabled'

    # 9.1 RDP exfiltration redirection lockdown (drives, usb, comPorts, printers, clipboard)
    $staffAiRedObjects = @()
    foreach ($hp in $hostPools) {
        $red = Get-FactProp -Obj $hp -Name 'redirection'
        if ($null -ne $red) { $staffAiRedObjects += $red }
    }
    if ($staffAiRedObjects.Count -eq 0) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-rdp-exfil-lockdown' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:avd-clipboard-direction#directional-clipboard-policy' -Message 'No host pool redirection properties present in C11 facts.')
    }
    else {
        $hasExfilOn = $false
        $hasExfilGap = $false
        foreach ($red in $staffAiRedObjects) {
            foreach ($propName in @('drives', 'usb', 'comPorts', 'printers')) {
                $val = Get-FactProp -Obj $red -Name $propName
                if ($val -eq 'on') { $hasExfilOn = $true }
                elseif ($null -eq $val -or $val -eq 'default') { $hasExfilGap = $true }
            }
            $clipVal = Get-FactProp -Obj $red -Name 'clipboard'
            if ($clipVal -eq 'on' -and $dirClipOff -ne $true) { $hasExfilGap = $true }
            elseif (($clipVal -eq 'default' -or $null -eq $clipVal) -and $dirClipOff -ne $true) { $hasExfilGap = $true }
        }
        if ($hasExfilOn) {
            $checks += (Format-PostureItem -Id 'sec-staff-ai-rdp-exfil-lockdown' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:avd-clipboard-direction#directional-clipboard-policy' -Message 'Drive, USB, COM port, or printer redirection is enabled on one or more host pools.' -RemediationHint 'Disable drive, USB, COM port, and printer redirection and set directional clipboard server-to-client disabled (SCClipLevel = 0) or redirectclipboard:i:0.')
        }
        elseif ($hasExfilGap) {
            $checks += (Format-PostureItem -Id 'sec-staff-ai-rdp-exfil-lockdown' -AssessCheckId '' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'ref:avd-clipboard-direction#directional-clipboard-policy' -Message 'One or more exfiltration redirection controls rely on default/unset values or bidirectional clipboard.' -RemediationHint 'Disable drive, USB, COM port, and printer redirection and set directional clipboard server-to-client disabled (SCClipLevel = 0) or redirectclipboard:i:0.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-staff-ai-rdp-exfil-lockdown' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:avd-clipboard-direction#directional-clipboard-policy' -Message 'Drive, USB, COM port, and printer redirection are disabled and clipboard egress is restricted.')
        }
    }

    # 9.2 Screen Capture Protection
    $scpEnabled = Get-FactProp -Obj $StaffAiGraphPosture -Name 'screenCaptureProtectionEnabled'
    if ($null -eq $scpEnabled) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-screen-capture-protection' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:screen-capture-protection#host-policy' -Message 'No read-only Intune or host policy signal for Screen Capture Protection (fEnableScreenCaptureProtection) was supplied.')
    }
    elseif ([bool]$scpEnabled -eq $true) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-screen-capture-protection' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:screen-capture-protection#host-policy' -Message 'Screen Capture Protection (fEnableScreenCaptureProtection) is enabled on session hosts.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-screen-capture-protection' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:screen-capture-protection#host-policy' -Message 'Screen Capture Protection is disabled on one or more session hosts.' -RemediationHint 'Enable fEnableScreenCaptureProtection on AVD session hosts and verify Teams VDI 2.0 screen-sharing compatibility.')
    }

    # 9.3 Edge for Business work-profile lock
    $edgeSignin = Get-FactProp -Obj $StaffAiGraphPosture -Name 'edgeBrowserSigninForced'
    $edgePattern = Get-FactProp -Obj $StaffAiGraphPosture -Name 'edgeRestrictSigninPatternSet'
    $edgeDohOff = Get-FactProp -Obj $StaffAiGraphPosture -Name 'edgeDnsOverHttpsOff'
    $edgeExtBlock = Get-FactProp -Obj $StaffAiGraphPosture -Name 'edgeExtensionBlocklistAll'
    $edgeUrlBlock = Get-FactProp -Obj $StaffAiGraphPosture -Name 'edgeConsumerAiUrlBlocklistSet'
    $edgeAll = @($edgeSignin, $edgePattern, $edgeDohOff, $edgeExtBlock, $edgeUrlBlock)
    $edgePresent = @($edgeAll | Where-Object { $null -ne $_ }).Count
    if ($edgePresent -eq 0) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-edge-work-profile-lock' -AssessCheckId '' -Pillar 'security-posture' -Status 'unknown' -ClaimRef 'ref:m365-copilot-edp#edp-commercial-protection' -Message 'Read-only Graph DeviceManagementConfiguration.Read.All signal for Edge for Business hardening is absent (cant-tell).')
    }
    elseif ($edgeSignin -eq $true -and $edgePattern -eq $true -and $edgeDohOff -eq $true -and $edgeExtBlock -eq $true -and $edgeUrlBlock -eq $true) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-edge-work-profile-lock' -AssessCheckId '' -Pillar 'security-posture' -Status 'pass' -ClaimRef 'ref:m365-copilot-edp#edp-commercial-protection' -Message 'Edge for Business enforces work-account sign-in, tenant pattern lock, DoH off, extension blocklist, and consumer-AI URLBlocklist.')
    }
    elseif ($edgeSignin -eq $false -or $edgePattern -eq $false) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-edge-work-profile-lock' -AssessCheckId '' -Pillar 'security-posture' -Status 'fail' -ClaimRef 'ref:m365-copilot-edp#edp-commercial-protection' -Message 'Edge for Business does not enforce work-account sign-in and tenant account restriction.' -RemediationHint 'Configure Edge BrowserSignin = 2 (Forced) and RestrictSigninToPattern for your verified tenant domain(s).')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-edge-work-profile-lock' -AssessCheckId '' -Pillar 'security-posture' -Status 'warn' -ClaimRef 'ref:m365-copilot-edp#edp-commercial-protection' -Message 'Edge for Business hardening is incomplete.' -RemediationHint 'Configure DnsOverHttpsMode = off, ExtensionInstallBlocklist = ["*"], and consumer-AI URLBlocklist in Edge for Business.')
    }

    # 9.4 Windows Tenant Restrictions v2 (TRv2)
    $trv2Configured = Get-FactProp -Obj $StaffAiGraphPosture -Name 'trv2PolicyConfigured'
    $trv2MsaBlocked = Get-FactProp -Obj $StaffAiGraphPosture -Name 'trv2ConsumerMsaBlocked'
    if ($null -eq $trv2Configured -and $null -eq $trv2MsaBlocked) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-tenant-restrictions-v2' -AssessCheckId '' -Pillar 'identity' -Status 'unknown' -ClaimRef 'ref:entra-tenant-restrictions-v2#block-consumer-msa' -Message 'Read-only Graph signal for Windows Tenant Restrictions v2 policy assignment is absent (cant-tell).')
    }
    elseif ($trv2Configured -eq $true -and $trv2MsaBlocked -eq $true) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-tenant-restrictions-v2' -AssessCheckId '' -Pillar 'identity' -Status 'pass' -ClaimRef 'ref:entra-tenant-restrictions-v2#block-consumer-msa' -Message 'Client-side Windows Tenant Restrictions v2 is configured and blocks the consumer MSA tenant.')
    }
    elseif ($trv2Configured -eq $false) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-tenant-restrictions-v2' -AssessCheckId '' -Pillar 'identity' -Status 'fail' -ClaimRef 'ref:entra-tenant-restrictions-v2#block-consumer-msa' -Message 'Client-side Windows Tenant Restrictions v2 is not configured.' -RemediationHint 'Deploy Windows TRv2 Cloud Policy Details (TenantRestrictions.admx) and block the consumer MSA tenant in cross-tenant access policy.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-tenant-restrictions-v2' -AssessCheckId '' -Pillar 'identity' -Status 'warn' -ClaimRef 'ref:entra-tenant-restrictions-v2#block-consumer-msa' -Message 'Windows Tenant Restrictions v2 consumer MSA tenant block is not confirmed.' -RemediationHint 'Verify the consumer MSA tenant block in your Entra cross-tenant access partner policy referenced by TRv2.')
    }

    # 9.5 Optional Tier 1 Purview M365 Copilot DLP and Edge inline DLP
    $purviewCopilotDlp = Get-FactProp -Obj $StaffAiGraphPosture -Name 'purviewCopilotDlpEnabled'
    $purviewEdgeDlp = Get-FactProp -Obj $StaffAiGraphPosture -Name 'purviewEdgeInlineDlpEnabled'
    if ($null -eq $purviewCopilotDlp -and $null -eq $purviewEdgeDlp) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-purview-copilot-dlp' -AssessCheckId '' -Pillar 'governance' -Status 'unknown' -ClaimRef 'ref:purview-m365-copilot-dlp#copilot-dlp-location' -Message 'Optional Tier 1 Purview Copilot DLP and Edge inline DLP signals are absent (cant-tell). Note: AVD Endpoint DLP cannot monitor browser clipboard or uploads (ref:purview-edge-inline-dlp#unmanaged-app-scope-limits).')
    }
    elseif ($purviewCopilotDlp -eq $true -and $purviewEdgeDlp -eq $true) {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-purview-copilot-dlp' -AssessCheckId '' -Pillar 'governance' -Status 'pass' -ClaimRef 'ref:purview-m365-copilot-dlp#copilot-dlp-location' -Message 'Purview Microsoft 365 Copilot DLP location and Edge inline DLP are enabled.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-staff-ai-purview-copilot-dlp' -AssessCheckId '' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:purview-m365-copilot-dlp#copilot-dlp-location' -Message 'Tier 1 Purview DLP coverage is partial.' -RemediationHint 'Enable both the M365 Copilot DLP location and Edge for Business inline DLP, and retain hostname blocking for non-listed services such as claude.ai.')
    }
}

# 10. Optional deploy-config/v2 isLab & aggregate securityWaivers[] posture checks (ADR 0079 Wave 1B)
# Emitted ONLY when -DeployConfigPath is passed or C11 subscriptions[].counts carries waiver/isLab telemetry.
$hasCountsLab = $false
$countsAnyLab = $false
$hasCountsWaivers = $false
$countsActiveWaivers = 0
$countsExpiredWaivers = 0
$countsInvalidWaivers = 0
$hasTagDerivedWaivers = $false
$countsTagDerivedWaivers = 0

foreach ($s in $subs) {
    $subCounts = Get-FactProp -Obj $s -Name 'counts' -Default $null
    if ($null -eq $subCounts) { continue }
    $vLab = Get-FactProp -Obj $subCounts -Name 'isLabDeployment' -Default $null
    if ($null -ne $vLab) {
        $hasCountsLab = $true
        if ([int]$vLab -gt 0) { $countsAnyLab = $true }
    }
    $vAct = Get-FactProp -Obj $subCounts -Name 'activeWaiverCount' -Default $null
    $vExp = Get-FactProp -Obj $subCounts -Name 'expiredWaiverCount' -Default $null
    $vInv = Get-FactProp -Obj $subCounts -Name 'invalidWaiverCount' -Default $null
    if ($null -ne $vAct -or $null -ne $vExp -or $null -ne $vInv) {
        $hasCountsWaivers = $true
        if ($null -ne $vAct) { $countsActiveWaivers += [int]$vAct }
        if ($null -ne $vExp) { $countsExpiredWaivers += [int]$vExp }
        if ($null -ne $vInv) { $countsInvalidWaivers += [int]$vInv }
    }
    $vTag = Get-FactProp -Obj $subCounts -Name 'tagDerivedWaiverCount' -Default $null
    if ($null -ne $vTag) {
        $hasTagDerivedWaivers = $true
        $countsTagDerivedWaivers += [int]$vTag
    }
}

$deployEval = $null
if (-not [string]::IsNullOrWhiteSpace($DeployConfigPath)) {
    $threatRegPath = Join-Path $PSScriptRoot 'contracts/threat-register.json'
    $deployEval = Get-PostureDeployConfigWaiverSummary -ConfigPath $DeployConfigPath -ThreatRegisterPath $threatRegPath -EvaluationNowUtc $NowUtc
}

if ($null -ne $deployEval -or $hasCountsLab -or $hasCountsWaivers -or $hasTagDerivedWaivers) {
    $effectiveIsLab = if ($null -ne $deployEval) { $deployEval.IsLab } elseif ($hasCountsLab) { $countsAnyLab } else { $null }
    if ($null -eq $effectiveIsLab) {
        $checks += (Format-PostureItem -Id 'sec-deploy-is-lab' -AssessCheckId '' -Pillar 'governance' -Status 'unknown' -ClaimRef 'ref:avd-threat-register#is-lab' -Message 'No isLab deployment flag present in deploy-config or C11 counts.')
    }
    elseif ($effectiveIsLab -eq $true) {
        $checks += (Format-PostureItem -Id 'sec-deploy-is-lab' -AssessCheckId '' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:avd-threat-register#is-lab' -Message 'Deployment is marked isLab=true (sandbox exemptions limited to Key Vault purge protection, <=31-day audit retention, and prod-only RSV immutability lock).' -RemediationHint 'Keep sandbox subscriptions isolated from production and verify teardownDeadlineUtc.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-deploy-is-lab' -AssessCheckId '' -Pillar 'governance' -Status 'pass' -ClaimRef 'ref:avd-threat-register#is-lab' -Message 'Deployment is marked isLab=false (full production secure-defaults floor applies).')
    }

    if ($null -ne $deployEval -or $hasCountsWaivers) {
        $actTotal = if ($null -ne $deployEval) { $deployEval.ActiveWaiverCount } else { $countsActiveWaivers }
        $expTotal = if ($null -ne $deployEval) { $deployEval.ExpiredWaiverCount } else { $countsExpiredWaivers }
        $invTotal = if ($null -ne $deployEval) { $deployEval.InvalidWaiverCount } else { $countsInvalidWaivers }
        if ($invTotal -gt 0) {
            $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'fail' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message "Security waivers summary: $actTotal active, $expTotal expired, $invTotal invalid waiver(s)." -RemediationHint 'Remove or fix invalid securityWaivers entries in deploy-config/v2 before deployment.')
        }
        elseif ($expTotal -gt 0) {
            $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message "Security waivers summary: $actTotal active, $expTotal expired, 0 invalid waiver(s)." -RemediationHint 'Renew or remove expired security waivers and re-verify controls.')
        }
        elseif ($actTotal -gt 0) {
            $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message "Security waivers summary: $actTotal active, 0 expired, 0 invalid waiver(s)." -RemediationHint 'Review active time-bounded waivers before expiry.')
        }
        else {
            $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'pass' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message 'Zero active, expired, or invalid security waivers recorded.')
        }
    }
    elseif ($hasTagDerivedWaivers) {
        $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'warn' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message "Tag-derived unverified security waiver count reported ($countsTagDerivedWaivers); supply -DeployConfigPath for authoritative validation." -RemediationHint 'Pass -DeployConfigPath to evaluate securityWaivers[] offline against contracts/threat-register.json.')
    }
    else {
        $checks += (Format-PostureItem -Id 'sec-security-waivers-summary' -AssessCheckId '' -Pillar 'governance' -Status 'unknown' -ClaimRef 'ref:avd-threat-register#security-waivers' -Message 'No security waiver counts present in C11 facts or -DeployConfigPath.')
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
