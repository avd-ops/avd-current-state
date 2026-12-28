# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.
<#
.SYNOPSIS
    Mode A deterministic design interrogation helpers for avd-current-state (avd-ops ADR 0062).
.DESCRIPTION
    Pure offline functions for PowerShell 5.1 and 7+: external bootstrap pre-flight checks,
    immutable C11 observed-slot pre-loading, observed-vs-declared intent diffing, and safe
    conversion from redacted avd-interrogation-bundle/v1|v2 outputs into avd-intake/v1|v2 (C19).
    Never mutates Azure, never invokes an LLM, and refuses leaked private keys or <10 cohorts.
#>

Set-StrictMode -Version Latest

function Get-InterrogationProp {
    param([object]$Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function Get-InterrogationEntryList {
    param([object]$Object)
    if ($null -eq $Object) { return @() }
    if ($Object -is [System.Collections.IDictionary]) {
        $rows = New-Object System.Collections.Generic.List[object]
        foreach ($k in @($Object.Keys)) {
            $rows.Add([pscustomobject]@{ Key = "$k"; Value = $Object[$k] })
        }
        return $rows.ToArray()
    }
    return @($Object.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Key = $_.Name; Value = $_.Value } })
}

function Test-InterrogationNumber {
    param([object]$Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single])
}

function ConvertTo-ObservedSlot {
    param([object]$Value)
    return [ordered]@{
        observed = [ordered]@{
            value     = $Value
            source    = 'c11'
            immutable = $true
        }
        declared = $null
    }
}

function Test-InterrogationBundleSafety {
    param([object]$Node, [string]$Path = '$')
    $issues = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Node) { return $issues.ToArray() }

    $forbiddenKeys = @(
        'evidenceSaltHex',
        'approverRole',
        'approvedOn',
        'quoteSpan',
        'exactUserCount',
        'sourcePoolId',
        'groupIds'
    )
    $allowedBands = @('10-25', '26-100', '100+')
    $pseudonymRe = '^(est|sub|hp|st)-[0-9a-z]{4,12}\z'

    if ($Node -is [System.Collections.IEnumerable] -and -not ($Node -is [string]) -and -not ($Node -is [System.Collections.IDictionary])) {
        $idx = 0
        foreach ($item in $Node) {
            foreach ($sub in @(Test-InterrogationBundleSafety -Node $item -Path ("{0}[{1}]" -f $Path, $idx))) {
                $issues.Add($sub)
            }
            $idx++
        }
        return $issues.ToArray()
    }

    if ($Node -is [System.Collections.IDictionary] -or ($Node -is [psobject] -and -not ($Node -is [string]) -and -not ($Node -is [ValueType]))) {
        foreach ($entry in @(Get-InterrogationEntryList -Object $Node)) {
            $k = $entry.Key
            $v = $entry.Value
            $childPath = "{0}.{1}" -f $Path, $k
            if ($forbiddenKeys -contains $k) {
                $issues.Add("${childPath}: forbidden private key '$k' in bundle")
            }
            if ($k -eq 'sampleBand' -and ($null -eq $v -or $allowedBands -notcontains "$v")) {
                $issues.Add("${childPath}: disallowed sampleBand '$v' (must suppress <10)")
            }
            if (@('cohortId', 'stampId', 'scopeId', 'storageAccountId') -contains $k -and $v -is [string]) {
                if ($v -cnotmatch $pseudonymRe) {
                    $issues.Add("${childPath}: invalid pseudonym '$v'")
                }
            }
            foreach ($sub in @(Test-InterrogationBundleSafety -Node $v -Path $childPath)) {
                $issues.Add($sub)
            }
        }
    }
    if ($Path -eq '$' -and "$(Get-InterrogationProp $Node 'schema')" -ceq 'avd-interrogation-bundle/v2') {
        $validSources = @('observed-c11', 'human', 'prior', 'gac-deduced', 'llm-proposed')
        $dIdx = 0
        foreach ($d in @(Get-InterrogationProp $Node 'decisions' | Where-Object { $null -ne $_ })) {
            $src = Get-InterrogationProp $d 'source'
            $conf = Get-InterrogationProp $d 'confirmed'
            if ($null -eq $src -or $validSources -notcontains "$src") {
                $issues.Add("$.decisions[$dIdx].source: invalid or missing decision source '$src'")
            }
            if ($conf -isnot [bool]) {
                $issues.Add("$.decisions[$dIdx].confirmed: missing boolean confirmed flag")
            } elseif ("$src" -in @('observed-c11', 'gac-deduced', 'llm-proposed') -and -not $conf) {
                $issues.Add("$.decisions[$dIdx]: source '$src' requires confirmed=true")
            }
            $dIdx++
        }
    }
    return $issues.ToArray()
}

function Test-AvdInterrogationPreflight {
    <#
    .SYNOPSIS
        Evaluates the external bootstrap pre-flight assertion before loading session files.
    .DESCRIPTION
        Fails closed (allowed = $false, exitStatus = 'unsupported-environment') on Secret/IL6,
        sovereign-enclave, air-gapped, or unknown/empty values. Disables optional LLM wrappers
        on sovereign, US Gov, cleanroom, enclave, or offline assertions.
    #>
    [CmdletBinding()]
    param(
        [string]$Cloud = '',
        [string]$IsolationClass = '',
        [switch]$Offline
    )

    $cloudNorm = "$Cloud".Trim().ToLowerInvariant()
    $isoNorm = "$IsolationClass".Trim().ToLowerInvariant()

    $supportedClouds = @('public', 'commercial', 'usgov', 'sovereign-usgov')
    $unsupportedClouds = @('secret', 'topsecret', 'il6', 'air-gapped', 'unknown')
    $supportedIso = @('standard', 'regulated-itar-cui', 'sovereign-usgov', 'cleanroom')
    $blockedIso = @('sovereign-enclave', 'secret', 'topsecret', 'il6', 'air-gapped', 'unknown')

    $allowed = $true
    $reason = 'supported'
    $exitStatus = 'ready'

    if (-not $cloudNorm -or $unsupportedClouds -contains $cloudNorm -or $supportedClouds -notcontains $cloudNorm) {
        $allowed = $false
        $exitStatus = 'unsupported-environment'
        $reason = "unsupported or unspecified cloud '$cloudNorm'"
    } elseif (-not $isoNorm -or $blockedIso -contains $isoNorm -or $supportedIso -notcontains $isoNorm) {
        $allowed = $false
        $exitStatus = 'unsupported-environment'
        $reason = "unsupported or unspecified isolationClass '$isoNorm'"
    }

    $sovereignOrCleanroom = ($cloudNorm -in @('usgov', 'sovereign-usgov')) -or ($isoNorm -in @('sovereign-usgov', 'cleanroom', 'sovereign-enclave'))
    $llmAllowed = $allowed -and (-not $Offline.IsPresent) -and (-not $sovereignOrCleanroom)

    return [ordered]@{
        allowed        = $allowed
        exitStatus     = $exitStatus
        reason         = $reason
        llmAllowed     = $llmAllowed
        cloud          = $cloudNorm
        isolationClass = $isoNorm
        offline        = [bool]$Offline.IsPresent
    }
}

function Get-InterrogationLicenseTier {
    param([object]$Entra)
    $skus = Get-InterrogationProp $Entra 'subscribedSkus'
    if ($null -eq $skus) { return $null }
    $tier = $null
    foreach ($entry in @(Get-InterrogationEntryList $skus)) {
        if (-not (Test-InterrogationNumber $entry.Value) -or [int]$entry.Value -le 0) { continue }
        $k = $entry.Key.ToUpperInvariant()
        if ($k -match 'E7|FRONTIER') { return 'e7' }
        if ($k -match 'E5') { $tier = 'e5' }
        elseif ($null -eq $tier -and $k -match 'E3|F3|SPB|BUSINESS_PREMIUM') { $tier = 'floor' }
    }
    return $tier
}

function Get-AvdInterrogationPreload {
    <#
    .SYNOPSIS
        Extracts immutable observed-c11 slot records from a C11 facts snapshot.
    .DESCRIPTION
        Maps estate (est-*), subscription (sub-*), and host pool (hp-*) facts from
        avd-current-state-facts/v1 into separate observed/declared slots so declared C19
        intent never overwrites observed C11 telemetry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Snapshot
    )

    $estateId = "$(Get-InterrogationProp $Snapshot 'estate')"
    $entra = Get-InterrogationProp $Snapshot 'entra'
    $m365 = Get-InterrogationProp $Snapshot 'm365'
    $cloudRaw = Get-InterrogationProp $Snapshot 'cloud'
    $edges = @(Get-InterrogationProp $Snapshot 'isolationEdges' | Where-Object { $null -ne $_ })
    $subs = @(Get-InterrogationProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })

    $estSlots = [ordered]@{}
    if ($cloudRaw) {
        $estSlots['est.cloud'] = ConvertTo-ObservedSlot "$cloudRaw"
    }
    $licTier = Get-InterrogationLicenseTier -Entra $entra
    if ($null -ne $licTier) {
        $estSlots['est.licenseTier'] = ConvertTo-ObservedSlot $licTier
    }
    $sca = Get-InterrogationProp $m365 'm365AppsSharedComputerActivation'
    if ($null -ne $sca) {
        $estSlots['est.desktopOfficeDeployed'] = ConvertTo-ObservedSlot ([bool]$sca)
    }
    if ($edges.Count -gt 0) {
        $estSlots['est.isolationEdges'] = ConvertTo-ObservedSlot $edges
    }

    $subOut = [ordered]@{}
    $hpOut = [ordered]@{}

    foreach ($sub in $subs) {
        $subId = "$(Get-InterrogationProp $sub 'id')"
        if (-not $subId) { continue }
        $sSlots = [ordered]@{}
        $la = Get-InterrogationProp $sub 'logAnalytics'
        if ($null -ne $la) {
            $sentOn = Get-InterrogationProp $la 'sentinelEnabled'
            if ($null -ne $sentOn) {
                $sSlots['sub.sentinelEnabled'] = ConvertTo-ObservedSlot ([bool]$sentOn)
            }
            $lakeOn = Get-InterrogationProp $la 'sentinelDataLakeAttached'
            if ($null -ne $lakeOn) {
                $sSlots['sub.sentinelDataLakeAttached'] = ConvertTo-ObservedSlot ([bool]$lakeOn)
            }
            $uc = Get-InterrogationProp $la 'uncappedWorkspaces'
            $misuse = ($true -eq $lakeOn) -or ($false -eq $sentOn -and $licTier -in @('e5', 'e7') -and (Test-InterrogationNumber $uc) -and [int]$uc -gt 0)
            $sSlots['sub.sentinelGrantMisuseDetected'] = ConvertTo-ObservedSlot ([bool]$misuse)
        }

        $storage = @(Get-InterrogationProp $sub 'storageAccounts' | Where-Object { $null -ne $_ })
        if ($storage.Count -gt 0) {
            $tiers = New-Object System.Collections.Generic.List[string]
            foreach ($sa in $storage) {
                $sku = "$(Get-InterrogationProp $sa 'sku')"
                $tier = if ($sku -match '(?i)premium|ssd') { 'ssd' } elseif ($sku -match '(?i)standard|hdd') { 'hdd' } else { '' }
                if ($tier -and -not $tiers.Contains($tier)) { $tiers.Add($tier) }
            }
            if ($tiers.Count -eq 1) {
                $sSlots['sub.mediaTier'] = ConvertTo-ObservedSlot $tiers[0]
            } elseif ($tiers.Count -gt 1) {
                $sSlots['sub.mediaTier'] = ConvertTo-ObservedSlot 'mixed'
            }
        }
        $subOut[$subId] = $sSlots

        foreach ($hp in @(Get-InterrogationProp $sub 'hostPools' | Where-Object { $null -ne $_ })) {
            $hpId = "$(Get-InterrogationProp $hp 'id')"
            if (-not $hpId) { continue }
            $hSlots = [ordered]@{}
            $hpType = "$(Get-InterrogationProp $hp 'type')".ToLowerInvariant()
            if ($hpType) { $hSlots['hp.poolType'] = ConvertTo-ObservedSlot $hpType }

            $placement = "$(Get-InterrogationProp $hp 'hostPlacement')".ToLowerInvariant()
            if ($placement) { $hSlots['hp.hostPlacement'] = ConvertTo-ObservedSlot $placement }

            $maxSess = Get-InterrogationProp $hp 'maxSessionLimit'
            if (Test-InterrogationNumber $maxSess) {
                $hSlots['hp.maxSessionLimit'] = ConvertTo-ObservedSlot ([int]$maxSess)
            }

            $sh = Get-InterrogationProp $hp 'sessionHosts'
            if ($null -ne $sh) {
                $gpuCount = Get-InterrogationProp $sh 'gpuHosts'
                if (Test-InterrogationNumber $gpuCount) {
                    $gpuVendor = if ([int]$gpuCount -gt 0) { 'nvidia' } else { 'none' }
                    $hSlots['hp.gpuVendor'] = ConvertTo-ObservedSlot $gpuVendor
                }
                $totalHosts = Get-InterrogationProp $sh 'total'
                if (Test-InterrogationNumber $totalHosts) {
                    $hSlots['hp.estimatedHosts'] = ConvertTo-ObservedSlot ([int]$totalHosts)
                }
            }
            $hpOut[$hpId] = $hSlots
        }
    }

    return [ordered]@{
        schema        = 'avd-interrogation-preload/v1'
        estate        = $estateId
        estateSlots   = $estSlots
        subscriptions = $subOut
        hostPools     = $hpOut
    }
}

function Compare-AvdInterrogationIntent {
    <#
    .SYNOPSIS
        Computes explicit observed-vs-declared diffs without mutating observed-c11 slots.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Preload,
        [object]$Intake,
        [object]$Bundle
    )

    $observedByScope = [ordered]@{}
    $estId = "$(Get-InterrogationProp $Preload 'estate')"
    $observedByScope[$estId] = [ordered]@{}
    foreach ($entry in @(Get-InterrogationEntryList (Get-InterrogationProp $Preload 'estateSlots'))) {
        $obs = Get-InterrogationProp $entry.Value 'observed'
        if ($null -ne $obs) { $observedByScope[$estId][$entry.Key] = (Get-InterrogationProp $obs 'value') }
    }
    foreach ($subEntry in @(Get-InterrogationEntryList (Get-InterrogationProp $Preload 'subscriptions'))) {
        $sMap = [ordered]@{}
        foreach ($fe in @(Get-InterrogationEntryList $subEntry.Value)) {
            $obs = Get-InterrogationProp $fe.Value 'observed'
            if ($null -ne $obs) { $sMap[$fe.Key] = (Get-InterrogationProp $obs 'value') }
        }
        $observedByScope[$subEntry.Key] = $sMap
    }
    foreach ($hpEntry in @(Get-InterrogationEntryList (Get-InterrogationProp $Preload 'hostPools'))) {
        $hMap = [ordered]@{}
        foreach ($fe in @(Get-InterrogationEntryList $hpEntry.Value)) {
            $obs = Get-InterrogationProp $fe.Value 'observed'
            if ($null -ne $obs) { $hMap[$fe.Key] = (Get-InterrogationProp $obs 'value') }
        }
        $observedByScope[$hpEntry.Key] = $hMap
    }

    $declaredByScope = [ordered]@{}
    if ($null -ne $Intake) {
        $iEst = [ordered]@{}
        foreach ($pair in @(
            @{ In = 'cloud'; Field = 'est.cloud' },
            @{ In = 'licenseTier'; Field = 'est.licenseTier' },
            @{ In = 'hostPlacement'; Field = 'hp.hostPlacement' },
            @{ In = 'isolationClass'; Field = 'est.isolationClass' },
            @{ In = 'availabilityClass'; Field = 'est.availabilityClass' },
            @{ In = 'legacyAuthRequired'; Field = 'est.legacyAuthRequired' }
        )) {
            $v = Get-InterrogationProp $Intake $pair.In
            if ($null -ne $v -and "$v") { $iEst[$pair.Field] = $v }
        }
        $declaredByScope[$estId] = $iEst
        foreach ($sd in @(Get-InterrogationProp $Intake 'scopeDeclarations' | Where-Object { $null -ne $_ })) {
            $sid = "$(Get-InterrogationProp $sd 'scopeId')"
            if (-not $sid) { continue }
            if (-not $declaredByScope.Contains($sid)) { $declaredByScope[$sid] = [ordered]@{} }
            foreach ($prop in @(Get-InterrogationEntryList $sd)) {
                if ($prop.Key -eq 'scopeId') { continue }
                $scopePrefix = ($sid -split '-')[0]
                $declaredByScope[$sid]["{0}.{1}" -f $scopePrefix, $prop.Key] = $prop.Value
            }
        }
    }

    if ($null -ne $Bundle) {
        foreach ($d in @(Get-InterrogationProp $Bundle 'decisions' | Where-Object { $null -ne $_ })) {
            $cid = "$(Get-InterrogationProp $d 'cohortId')"
            $fld = "$(Get-InterrogationProp $d 'field')"
            $val = Get-InterrogationProp $d 'value'
            if (-not $cid -or -not $fld) { continue }
            if (-not $declaredByScope.Contains($cid)) { $declaredByScope[$cid] = [ordered]@{} }
            $declaredByScope[$cid][$fld] = $val
        }
    }

    $allScopes = New-Object System.Collections.Generic.List[string]
    foreach ($k in @($observedByScope.Keys)) { if (-not $allScopes.Contains($k)) { $allScopes.Add($k) } }
    foreach ($k in @($declaredByScope.Keys)) { if (-not $allScopes.Contains($k)) { $allScopes.Add($k) } }

    $diffs = New-Object System.Collections.Generic.List[object]
    foreach ($sid in $allScopes) {
        $oMap = if ($observedByScope.Contains($sid)) { $observedByScope[$sid] } else { [ordered]@{} }
        $dMap = if ($declaredByScope.Contains($sid)) { $declaredByScope[$sid] } else { [ordered]@{} }
        $fields = New-Object System.Collections.Generic.List[string]
        foreach ($fk in @($oMap.Keys)) { if (-not $fields.Contains($fk)) { $fields.Add($fk) } }
        foreach ($fk in @($dMap.Keys)) { if (-not $fields.Contains($fk)) { $fields.Add($fk) } }
        foreach ($fk in $fields) {
            $hasO = $oMap.Contains($fk)
            $hasD = $dMap.Contains($fk)
            $ov = if ($hasO) { $oMap[$fk] } else { $null }
            $dv = if ($hasD) { $dMap[$fk] } else { $null }
            $status = if ($hasO -and $hasD) {
                if ("$ov" -ceq "$dv") { 'match' } else { 'conflict' }
            } elseif ($hasO) {
                'observed-only'
            } else {
                'declared-only'
            }
            $diffs.Add([ordered]@{
                scopeId       = $sid
                field         = $fk
                observedValue = $ov
                declaredValue = $dv
                status        = $status
            })
        }
    }

    return [ordered]@{
        observedVsDeclaredDiffs = $diffs.ToArray()
        conflictCount           = @($diffs | Where-Object { $_.status -eq 'conflict' }).Count
    }
}

function ConvertTo-AvdIntakeFromInterrogation {
    <#
    .SYNOPSIS
        Converts a validated, redacted avd-interrogation-bundle/v1 or v2 object into avd-intake/v2 (default) or v1 (C19).
    .DESCRIPTION
        Refuses any bundle carrying forbidden private keys (evidenceSaltHex, approverRole, approvedOn,
        quoteSpan, exactUserCount, sourcePoolId, groupIds) or disallowed <10 sampleBand values (1-2, 3-9).
        Refuses lossy v1 conversion whenever hasSuppressedSmallCohorts is true or any ID is non-8-hex.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Bundle,
        [Parameter(Mandatory = $true)][ValidatePattern('^est-[0-9a-z]{4,12}\z')][string]$Estate,
        [Parameter(Mandatory = $true)][ValidatePattern('^\d{4}-\d{2}-\d{2}\z')][string]$AnsweredOn,
        [Parameter(Mandatory = $true)][bool]$ResidencyRequired,
        [string[]]$ResidencyRegions = @(),
        [string[]]$PreferredRegions = @(),
        [Parameter(Mandatory = $true)][ValidateSet('none', 'azure-hub', 'vwan', 'other')][string]$ExistingHub,
        [Parameter(Mandatory = $true)][object]$WorkingHours,
        [ValidateSet('entra-only', 'hybrid-ad', 'entra-ds', 'undecided')][string]$IdentityConstraints = 'undecided',
        [ValidateSet('', 'commercial', 'usgov')][string]$Cloud = '',
        [object[]]$Waivers = @(),
        [ValidateSet('v1', 'v2')][string]$TargetVersion = 'v2',
        [string[]]$UseCases = @(),
        [object[]]$ControlSubstitutes = @(),
        [switch]$AllowLossyV1
    )

    $bundleSchema = "$(Get-InterrogationProp $Bundle 'schema')"
    if ($bundleSchema -notin @('avd-interrogation-bundle/v1', 'avd-interrogation-bundle/v2')) {
        throw "Expected bundle schema 'avd-interrogation-bundle/v1' or 'avd-interrogation-bundle/v2' (got '$bundleSchema')."
    }
    $safetyIssues = @(Test-InterrogationBundleSafety -Node $Bundle)
    if ($safetyIssues.Count -gt 0) {
        throw ("Bundle rejected by safety check: " + ($safetyIssues -join '; '))
    }

    $hasSuppressed = if ($bundleSchema -ceq 'avd-interrogation-bundle/v2') {
        [bool](Get-InterrogationProp $Bundle 'hasSuppressedSmallCohorts')
    } else {
        $supCnt = Get-InterrogationProp $Bundle 'suppressedSmallCohortCount'
        ($null -ne $supCnt -and [int]$supCnt -gt 0)
    }

    if ($TargetVersion -eq 'v1') {
        if ($hasSuppressed) {
            throw 'Refusing lossy avd-intake/v1 conversion when hasSuppressedSmallCohorts is true.'
        }
        if ($Estate -cnotmatch '^est-[0-9a-f]{8}\z') {
            throw "Refusing lossy v1 conversion: estate '$Estate' is incompatible with avd-intake/v1 8-hex estateId."
        }
        foreach ($colName in @('cohorts', 'decisions', 'conflicts', 'blockers')) {
            foreach ($item in @(Get-InterrogationProp $Bundle $colName | Where-Object { $null -ne $_ })) {
                $cid = "$(Get-InterrogationProp $item 'cohortId')"
                if ($cid -and $cid -cnotmatch '^(est|sub|hp)-[0-9a-f]{8}\z') {
                    throw "Refusing lossy v1 conversion: cohortId '$cid' is incompatible with avd-intake/v1 8-hex scopeId."
                }
            }
        }
        $hasV2Only = ($bundleSchema -ceq 'avd-interrogation-bundle/v2') -or ($UseCases.Count -gt 0) -or ($ControlSubstitutes.Count -gt 0)
        if (-not $AllowLossyV1.IsPresent -and $hasV2Only) {
            throw 'Refusing lossy v2 -> v1 conversion without -AllowLossyV1.'
        }
    }

    $cohortsList = @(Get-InterrogationProp $Bundle 'cohorts' | Where-Object { $null -ne $_ })
    $stampByCohort = @{}
    $distinctStamps = New-Object System.Collections.Generic.List[string]
    foreach ($ch in $cohortsList) {
        $chId = "$(Get-InterrogationProp $ch 'cohortId')"
        $stId = "$(Get-InterrogationProp $ch 'stampId')"
        if ($chId -and $stId) {
            $stampByCohort[$chId] = $stId
            if (-not $distinctStamps.Contains($stId)) { $distinctStamps.Add($stId) }
        }
    }

    $scopeDeclsById = [ordered]@{}
    $topMap = [ordered]@{}
    $hostAgents = New-Object System.Collections.Generic.List[string]
    $validIdentity = @('entra-only', 'hybrid-ad', 'entra-ds', 'undecided')
    $validIso = @('standard', 'regulated-itar-cui', 'sovereign-usgov', 'cleanroom', 'sovereign-enclave')
    $validAvail = @('best-effort', 'standard-business', 'mission-critical-sub-hour', 'multi-region-active')
    $validLegacy = @('none', 'entra-kerberos-only', 'ad-ds-ntlm-ldap', 'unknown')
    $validPosture = @('near-zero', 'enterprise', 'undecided')
    $validTier = @('floor', 'e5', 'e7', 'unknown')
    $validSku = @('m365-f1', 'm365-f3', 'm365-business-premium', 'm365-e3', 'm365-e5', 'm365-e7', 'windows-enterprise-or-vda', 'rds-cal-sa', 'per-user-access', 'mixed', 'unknown')
    $scopeIdRe = if ($TargetVersion -eq 'v1') { '^(est|sub|hp)-[0-9a-f]{8}\z' } else { '^(est|sub|hp)-[0-9a-z]{4,12}\z' }

    foreach ($d in @(Get-InterrogationProp $Bundle 'decisions' | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-InterrogationProp $d 'cohortId')"
        $rawField = "$(Get-InterrogationProp $d 'field')"
        $val = Get-InterrogationProp $d 'value'
        $parts = $rawField -split '\.'
        $prefix = if ($parts.Count -gt 1) { $parts[0] } else { 'hp' }
        $leaf = $parts[-1]
        if ($null -eq $val) { continue }

        if ($leaf -eq 'identityLane' -and $validIdentity -contains "$val") {
            $IdentityConstraints = "$val"
            continue
        }
        if ($leaf -eq 'cloud' -and @('commercial', 'usgov') -contains "$val") {
            $Cloud = "$val"
            continue
        }
        if ($leaf -eq 'hostAgent' -and "$val" -and -not $hostAgents.Contains("$val")) {
            $hostAgents.Add("$val")
            continue
        }

        $allowedScopeField = (
            ($leaf -eq 'isolationClass' -and $validIso -contains "$val") -or
            ($leaf -eq 'availabilityClass' -and $validAvail -contains "$val") -or
            ($leaf -eq 'legacyAuthRequired' -and $validLegacy -contains "$val") -or
            ($leaf -eq 'infraPosture' -and $validPosture -contains "$val") -or
            ($leaf -eq 'licenseTier' -and $validTier -contains "$val") -or
            ($leaf -eq 'licenseSku' -and $validSku -contains "$val")
        )
        if ($allowedScopeField) {
            $targetScopeId = $null
            if ($prefix -eq 'est') {
                if ($Estate -cmatch '^est-' -and $Estate -cmatch $scopeIdRe) { $targetScopeId = $Estate }
            } elseif ($prefix -eq 'sub') {
                $cand = if ($stampByCohort.ContainsKey($cid)) { $stampByCohort[$cid] }
                elseif ($cid -cmatch '^sub-' -and $cid -cmatch $scopeIdRe) { $cid }
                elseif ($distinctStamps.Count -eq 1) { $distinctStamps[0] }
                else { '' }
                if ($cand -cmatch '^sub-' -and $cand -cmatch $scopeIdRe) { $targetScopeId = $cand }
            } elseif ($prefix -eq 'hp') {
                if ($cid -cmatch '^hp-' -and $cid -cmatch $scopeIdRe) { $targetScopeId = $cid }
            }
            if ($targetScopeId) {
                if (-not $scopeDeclsById.Contains($targetScopeId)) {
                    $scopeDeclsById[$targetScopeId] = [ordered]@{ scopeId = $targetScopeId }
                }
                $scopeDeclsById[$targetScopeId][$leaf] = "$val"
                if (-not $topMap.Contains($leaf)) { $topMap[$leaf] = "$val" }
            }
        }
    }

    $regionsList = New-Object System.Collections.Generic.List[string]
    if ($ResidencyRequired) {
        foreach ($r in $ResidencyRegions) { if ($r) { $regionsList.Add("$r") } }
    }
    $prefList = New-Object System.Collections.Generic.List[string]
    foreach ($r in $PreferredRegions) { if ($r) { $prefList.Add("$r") } }
    $intake = [ordered]@{
        schema              = if ($TargetVersion -eq 'v2') { 'avd-intake/v2' } else { 'avd-intake/v1' }
        estate              = $Estate
        answeredOn          = $AnsweredOn
        residency           = [ordered]@{
            required = $ResidencyRequired
            regions  = $regionsList.ToArray()
        }
        preferredRegions    = $prefList.ToArray()
        existingHub         = $ExistingHub
        identityConstraints = $IdentityConstraints
        workingHours        = $WorkingHours
    }
    if ($Cloud) { $intake.cloud = $Cloud }
    foreach ($k in @('isolationClass', 'availabilityClass', 'legacyAuthRequired', 'infraPosture', 'licenseTier', 'licenseSku')) {
        if ($topMap.Contains($k)) { $intake[$k] = $topMap[$k] }
    }
    if ($hostAgents.Count -gt 0) {
        $intake.hostAgents = $hostAgents.ToArray()
    }
    if ($scopeDeclsById.Count -gt 0) {
        $intake.scopeDeclarations = @($scopeDeclsById.Values)
    }
    if ($Waivers.Count -gt 0) {
        if ($hasSuppressed) {
            $visCohorts = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
            $visStamps = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
            foreach ($ch in $cohortsList) {
                $chId = "$(Get-InterrogationProp $ch 'cohortId')"
                $stId = "$(Get-InterrogationProp $ch 'stampId')"
                if ($chId) { $null = $visCohorts.Add($chId) }
                if ($stId) { $null = $visStamps.Add($stId) }
            }
            if ($visCohorts.Count -gt 0) {
                $filteredWaivers = @(foreach ($w in @($Waivers)) {
                    $wsid = "$(Get-InterrogationProp $w 'scopeId')"
                    if ($wsid -cmatch '^est-' -or ($wsid -cmatch '^sub-' -and $visStamps.Contains($wsid)) -or ($wsid -cmatch '^hp-' -and $visCohorts.Contains($wsid))) {
                        $w
                    }
                })
                if ($filteredWaivers.Count -gt 0) { $intake.waivers = $filteredWaivers }
            }
        } else {
            $intake.waivers = @($Waivers)
        }
    }
    if ($TargetVersion -eq 'v2') {
        $uniqueUseCases = New-Object System.Collections.Generic.List[string]
        foreach ($uc in @($UseCases)) {
            $u = "$uc".Trim()
            if ($u -and -not $uniqueUseCases.Contains($u)) { $uniqueUseCases.Add($u) }
        }
        if ($uniqueUseCases.Count -gt 0) {
            $intake.useCases = $uniqueUseCases.ToArray()
        }
        if ($cohortsList.Count -gt 0) {
            $band = "$(Get-InterrogationProp $cohortsList[0] 'sampleBand')"
            if ($band) { $intake.sampleBand = $band }
        }
        $intake.hasSuppressedSmallCohorts = [bool]$hasSuppressed
        if ($ControlSubstitutes.Count -gt 0) {
            $intake.controlSubstitutes = @($ControlSubstitutes)
        }
        $designFp = "$(Get-InterrogationProp $Bundle 'designFingerprint')"
        if ($designFp -cmatch '^sha256:[0-9a-f]{64}\z') {
            $intake.interrogation = [ordered]@{
                ruleSetSha256     = "$(Get-InterrogationProp $Bundle 'ruleSetSha256')"
                designFingerprint = $designFp
                status            = "$(Get-InterrogationProp $Bundle 'status')"
                costGuardOutcome  = "$(Get-InterrogationProp $Bundle 'costGuardOutcome')"
            }
        }
    }

    return $intake
}

Export-ModuleMember -Function @(
    'Test-AvdInterrogationPreflight',
    'Get-AvdInterrogationPreload',
    'Compare-AvdInterrogationIntent',
    'ConvertTo-AvdIntakeFromInterrogation'
)
