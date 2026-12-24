<#
    The avd-assess method runner (avd-assess phase 4; docs/checks-spec.md, section 2): runs the pinned
    method's checks (assess/method.json, contract C20) over a C11 facts snapshot and an optional C19
    intake, scores the pillars and reports each target-state decision's readiness, as one C21
    assessment report.

    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    Pure functions over data already read: no Azure call, no network, no file reads. The rules are data
    (each, where, expect), never code from the method. The report carries only outcomes, pseudonyms and
    fact IDs, so it passes the same guard as the snapshot. Windows PowerShell 5.1 and PowerShell 7.
#>

Set-StrictMode -Version Latest

$script:Rank = @{ gap = 3; warn = 2; unknown = 1; pass = 0; 'not-applicable' = -1 }
$script:SubjectId = '^(est|sub|hp|st)-[0-9a-f]{8}\z'

function Get-AssessProp {
    # StrictMode-safe property read on PSCustomObjects and hashtables; $null when absent.
    param([object]$InputObject, [string]$Name)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $null }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-AssessStep {
    # One property step, as Found and Value: wrapping the value keeps a list of one a list and an
    # empty list a value (collected, none), where a function's plain return would unroll them.
    param([object]$Node, [string]$Name)
    $v = $null; $found = $false
    if ($Node -is [System.Collections.IDictionary]) { if ($Node.Contains($Name)) { $v = $Node[$Name]; $found = $true } }
    elseif ($null -ne $Node -and $Node -isnot [string] -and $Node -isnot [ValueType]) {
        $prop = $Node.PSObject.Properties[$Name]
        if ($null -ne $prop) { $v = $prop.Value; $found = $true }
    }
    [pscustomobject]@{ Found = ($found -and $null -ne $v); Value = $v }
}

function Get-AssessDateText {
    # A date as the contracts write it. PowerShell 7's ConvertFrom-Json turns ISO date strings into
    # DateTime values, so a value read back from JSON may be either.
    param($Value, [string]$Format)
    if ($Value -is [datetime]) {
        # A date with no zone (an intake's answeredOn) stays the date it says.
        if ($Value.Kind -ne [DateTimeKind]::Unspecified) { $Value = $Value.ToUniversalTime() }
        return $Value.ToString($Format, [System.Globalization.CultureInfo]::InvariantCulture)
    }
    return "$Value"
}

function Get-AssessPointerValue {
    # Every value a JSON pointer names, with * for every array item, one per output item (wrap the call
    # in @()). Missing steps give nothing. The method's pointer format allows only letters and digits in
    # a step, so there are no ~0 or ~1 escapes to decode.
    param([object]$Node, [string]$Pointer)
    $current = @(, $Node)
    foreach ($seg in ($Pointer.Trim('/') -split '/')) {
        if ($seg -eq '') { continue }
        $next = New-Object System.Collections.Generic.List[object]
        foreach ($n in $current) {
            if ($null -eq $n) { continue }
            if ($seg -eq '*') {
                foreach ($item in @($n)) { if ($null -ne $item) { $next.Add($item) } }
            } else {
                $step = Get-AssessStep $n $seg
                if ($step.Found) { $next.Add($step.Value) }
            }
        }
        $current = $next.ToArray()
    }
    return $current
}

function Get-AssessSubjectList {
    # Like Get-AssessPointerValue, but pairs each subject with its nearest ancestor's pseudonym ID
    # (starting from $Estate), so /subscriptions/*/powerPlatform inherits sub-xxxxxxxx and /entra uses est-xxxxxxxx,
    # while array items (*) always take their own item's id property so invalid pseudonyms are still caught.
    param([object]$Node, [string]$Pointer, [string]$Estate)
    $current = @([pscustomobject]@{ Value = $Node; Id = $Estate })
    foreach ($seg in ($Pointer.Trim('/') -split '/')) {
        if ($seg -eq '') { continue }
        $next = New-Object System.Collections.Generic.List[object]
        foreach ($n in $current) {
            if ($null -eq $n.Value) { continue }
            if ($seg -eq '*') {
                foreach ($item in @($n.Value)) {
                    if ($null -ne $item) {
                        $next.Add([pscustomobject]@{ Value = $item; Id = "$(Get-AssessProp $item 'id')" })
                    }
                }
            } else {
                $step = Get-AssessStep $n.Value $seg
                if ($step.Found) {
                    $ownId = Get-AssessProp $step.Value 'id'
                    $id = if ($null -ne $ownId) { "$ownId" } else { $n.Id }
                    $next.Add([pscustomobject]@{ Value = $step.Value; Id = $id })
                }
            }
        }
        $current = $next.ToArray()
    }
    return $current
}

function Get-AssessPropertyValue {
    # A subject's property by a relative path (a/b), and whether it was there at all.
    param([object]$Subject, [string]$Path)
    $step = [pscustomobject]@{ Found = $true; Value = $Subject }
    foreach ($seg in ($Path -split '/')) {
        $step = Get-AssessStep $step.Value $seg
        if (-not $step.Found) { break }
    }
    $step
}

function Test-AssessNumber {
    param($Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single] -or $Value -is [int16] -or $Value -is [byte])
}

function Test-AssessEqual {
    # Equality between a fact value and a rule scalar: booleans only equal booleans (or enabled/disabled enums),
    # numbers compare as numbers, strings compare ignoring case (Azure's enums are case-insensitive).
    param($Actual, $Expected)
    if ($null -eq $Expected) { return $null -eq $Actual }
    if ($Expected -is [bool]) {
        if ($Actual -is [bool]) { return $Actual -eq $Expected }
        if ($Actual -is [string] -and $Actual -in @('enabled', 'disabled')) { return ($Actual -eq 'enabled') -eq $Expected }
        return $false
    }
    if (Test-AssessNumber $Expected) { return (Test-AssessNumber $Actual) -and ([double]$Actual -eq [double]$Expected) }
    if ($Actual -is [string]) { return [string]::Equals($Actual, [string]$Expected, [System.StringComparison]::OrdinalIgnoreCase) }
    return $false
}

function Get-AssessTestResult {
    # One test (eq, ne, min, max, in) on one value: $true, $false, or $null when it can't be applied
    # (a list or an object where a scalar belongs, a non-number for min or max).
    param($Actual, [object]$Test)
    if ($Actual -is [System.Collections.IEnumerable] -and $Actual -isnot [string]) { return $null }
    if ($null -ne $Actual -and -not ($Actual -is [string] -or $Actual -is [bool] -or (Test-AssessNumber $Actual))) { return $null }
    $op = @(if ($Test -is [System.Collections.IDictionary]) { $Test.Keys } else { $Test.PSObject.Properties.Name })
    $arg = Get-AssessProp $Test $op[0]
    switch ($op[0]) {
        'eq' { return [bool](Test-AssessEqual $Actual $arg) }
        'ne' { return -not (Test-AssessEqual $Actual $arg) }
        'min' { if (-not (Test-AssessNumber $Actual)) { return $null }; return [double]$Actual -ge [double]$arg }
        'max' { if (-not (Test-AssessNumber $Actual)) { return $null }; return [double]$Actual -le [double]$arg }
        'in' { foreach ($a in @($arg)) { if (Test-AssessEqual $Actual $a) { return $true } }; return $false }
        default { throw "Unknown rule test '$($op[0])'." }
    }
}

function Test-AssessRuleTest {
    # Whether a rule test is one the method format has: one operator, a number for min and max, a list
    # for in. Returns the reason it isn't, or nothing.
    param([object]$Test)
    $op = @(if ($Test -is [System.Collections.IDictionary]) { $Test.Keys } elseif ($null -ne $Test) { $Test.PSObject.Properties.Name })
    if ($op.Count -ne 1) { return "a test has $($op.Count) operators; it needs exactly one" }
    $arg = Get-AssessProp $Test $op[0]
    switch ($op[0]) {
        { $_ -in @('eq', 'ne') } { return }
        { $_ -in @('min', 'max') } { if (-not (Test-AssessNumber $arg)) { return "$($op[0]) needs a number" }; return }
        'in' { if (@($arg).Count -lt 1) { return 'in needs a list' }; return }
        default { return "'$($op[0])' isn't a rule test" }
    }
}

function Get-AssessTestSet {
    # A rule's where or expect object as (property, test) pairs, in the method's order.
    param([object]$Tests)
    if ($null -eq $Tests) { return @() }
    if ($Tests -is [System.Collections.IDictionary]) { return @($Tests.Keys | ForEach-Object { [pscustomobject]@{ Property = $_; Test = $Tests[$_] } }) }
    return @($Tests.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Property = $_.Name; Test = $_.Value } })
}

function Get-AssessFactPath {
    # The register's fact IDs to their paths (C15), for the facts that have one.
    param([object]$Register)
    $paths = @{}
    foreach ($f in @(Get-AssessProp $Register 'facts')) { $p = Get-AssessProp $f 'path'; if ($p) { $paths["$(Get-AssessProp $f 'id')"] = "$p" } }
    return $paths
}

function Test-AssessFactPresent {
    # Whether the inputs hold a fact: its register path names at least one value in the C11 snapshot
    # (c11.*) or the intake (intake.*). Other tiers (c12, partner facts) are never in these inputs.
    param([string]$Fact, [hashtable]$Path, [object]$Snapshot, [object]$Intake)
    if (-not $Path.ContainsKey($Fact)) { return $false }
    $from = if ($Fact -like 'intake.*') { $Intake } elseif ($Fact -like 'c11.*') { $Snapshot } else { $null }
    if ($null -eq $from) { return $false }
    return [bool]@(Get-AssessPointerValue -Node $from -Pointer $Path[$Fact]).Count
}

function Get-AssessWorst {
    param([string[]]$Outcome)
    $worst = $null
    foreach ($o in $Outcome) { if ($null -eq $worst -or $script:Rank[$o] -gt $script:Rank[$worst]) { $worst = $o } }
    if ($null -eq $worst) { return 'unknown' }
    return $worst
}

function Test-AssessIntakeOnly {
    # A check reads the intake when every fact it cites is an intake fact, the snapshot otherwise.
    param([object]$Check)
    $facts = @(Get-AssessProp $Check 'facts')
    return ($facts.Count -gt 0 -and @($facts | Where-Object { "$_" -notlike 'intake.*' }).Count -eq 0)
}

function Test-AssessSingleWaiverActive {
    # Fail-closed single-waiver check: requires valid approvedOn, closed-enum approverRole, closed-enum
    # expiryDays, sha256 evidenceHash, optional snapshot scopeId membership, and approvedOn + expiryDays >= evalDate.
    param(
        [object]$Waiver,
        [string]$EvaluationDate,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds = $null
    )
    if ($null -eq $Waiver -or -not $EvaluationDate) { return $false }
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    $evalDt = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($EvaluationDate, 'yyyy-MM-dd', $ci, [System.Globalization.DateTimeStyles]::None, [ref]$evalDt)) {
        return $false
    }
    $scopeId = "$(Get-AssessProp $Waiver 'scopeId')"
    if ($scopeId -cnotmatch '^(est|sub|hp|st)-[0-9a-f]{8}\z') { return $false }
    if ($null -ne $ValidScopeIds -and -not $ValidScopeIds.Contains($scopeId)) { return $false }

    $approvedRaw = Get-AssessDateText (Get-AssessProp $Waiver 'approvedOn') 'yyyy-MM-dd'
    if ($approvedRaw -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}\z') { return $false }
    $approvedDt = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($approvedRaw, 'yyyy-MM-dd', $ci, [System.Globalization.DateTimeStyles]::None, [ref]$approvedDt)) {
        return $false
    }

    $approverRole = "$(Get-AssessProp $Waiver 'approverRole')"
    if ($approverRole -cnotin @('security-architect', 'cloud-platform-lead', 'compliance-officer', 'risk-owner')) {
        return $false
    }

    $expiryDays = Get-AssessProp $Waiver 'expiryDays'
    if (($expiryDays -is [bool]) -or -not (Test-AssessNumber $expiryDays)) { return $false }
    $expDouble = [double]$expiryDays
    if ([double]::IsNaN($expDouble) -or [double]::IsInfinity($expDouble) -or $expDouble -lt 30 -or $expDouble -gt 365 -or [Math]::Truncate($expDouble) -ne $expDouble) {
        return $false
    }
    $expInt = [int]$expDouble
    if ($expInt -notin @(30, 90, 180, 365)) { return $false }

    $evidenceHash = "$(Get-AssessProp $Waiver 'evidenceHash')"
    if ($evidenceHash -cnotmatch '^sha256:[0-9a-f]{64}\z') { return $false }

    if ($approvedDt -gt $evalDt) { return $false }
    try {
        return ($approvedDt.AddDays($expInt) -ge $evalDt)
    } catch [System.ArgumentOutOfRangeException] {
        return $false
    }
}

function Test-AssessWaiverActive {
    # Returns $true when intake.waivers carries an active, fail-closed waiver for the check on $EvaluationDate.
    param(
        [object]$Intake,
        [string]$CheckId,
        [string]$EvaluationDate,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds = $null
    )
    if ($null -eq $Intake -or -not $CheckId -or -not $EvaluationDate) { return $false }
    $waivers = @(Get-AssessProp $Intake 'waivers' | Where-Object { $null -ne $_ })
    if (-not $waivers.Count) { return $false }
    foreach ($w in $waivers) {
        if ("$(Get-AssessProp $w 'checkId')" -cne $CheckId) { continue }
        if (Test-AssessSingleWaiverActive -Waiver $w -EvaluationDate $EvaluationDate -ValidScopeIds $ValidScopeIds) {
            return $true
        }
    }
    return $false
}

function Get-AssessSnapshotScopeSet {
    # Returns the set of 8-hex est-*, sub-*, hp-*, and st-* scope IDs discovered in a C11 snapshot.
    param([object]$Snapshot)
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    if ($null -eq $Snapshot) { return , $set }
    $est = "$(Get-AssessProp $Snapshot 'estate')"
    if ($est -cmatch '^est-[0-9a-f]{8}\z') { $null = $set.Add($est) }
    foreach ($sub in @(Get-AssessProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })) {
        $sid = "$(Get-AssessProp $sub 'id')"
        if ($sid -cmatch '^sub-[0-9a-f]{8}\z') { $null = $set.Add($sid) }
        foreach ($hp in @(Get-AssessProp $sub 'hostPools' | Where-Object { $null -ne $_ })) {
            $hid = "$(Get-AssessProp $hp 'id')"
            if ($hid -cmatch '^hp-[0-9a-f]{8}\z') { $null = $set.Add($hid) }
        }
        foreach ($sa in @(Get-AssessProp $sub 'storageAccounts' | Where-Object { $null -ne $_ })) {
            $stid = "$(Get-AssessProp $sa 'id')"
            if ($stid -cmatch '^st-[0-9a-f]{8}\z') { $null = $set.Add($stid) }
        }
    }
    return , $set
}

function Get-AssessSubjectOwnerMap {
    # Maps every 8-hex subject ID in a C11 snapshot to its owning sub-* subscription ID (or est-*).
    param([object]$Snapshot)
    $map = @{}
    if ($null -eq $Snapshot) { return $map }
    $est = "$(Get-AssessProp $Snapshot 'estate')"
    if ($est) { $map[$est] = $est }
    foreach ($sub in @(Get-AssessProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })) {
        $sid = "$(Get-AssessProp $sub 'id')"
        if (-not $sid) { continue }
        $map[$sid] = $sid
        foreach ($entry in @(Get-AssessEntryList $sub)) {
            $v = $entry.Value
            if ($null -eq $v -or $v -is [string] -or $v -is [ValueType]) { continue }
            if ($v -is [System.Collections.IEnumerable] -and $v -isnot [System.Collections.IDictionary]) {
                foreach ($item in $v) {
                    $cid = "$(Get-AssessProp $item 'id')"
                    if ($cid -cmatch '^(est|sub|hp|st)-[0-9a-f]{8}\z') { $map[$cid] = $sid }
                }
            } else {
                $cid = "$(Get-AssessProp $v 'id')"
                if ($cid -cmatch '^(est|sub|hp|st)-[0-9a-f]{8}\z') { $map[$cid] = $sid }
            }
        }
    }
    return $map
}

function Get-AssessWaivedScopeSet {
    # Returns the HashSet of active fail-closed waiver scopeIds for $CheckId on $EvaluationDate.
    param(
        [object]$Intake,
        [string]$CheckId,
        [string]$EvaluationDate,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds = $null
    )
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    if ($null -eq $Intake -or -not $CheckId -or -not $EvaluationDate) { return , $set }
    foreach ($w in @(Get-AssessProp $Intake 'waivers' | Where-Object { $null -ne $_ })) {
        if ("$(Get-AssessProp $w 'checkId')" -cne $CheckId) { continue }
        if (Test-AssessSingleWaiverActive -Waiver $w -EvaluationDate $EvaluationDate -ValidScopeIds $ValidScopeIds) {
            $null = $set.Add("$(Get-AssessProp $w 'scopeId')")
        }
    }
    return , $set
}

function Test-AssessIntakeScope {
    # Emits a diagnostic Write-Warning for any scopeDeclarations[], controlSubstitutes[], or waivers[]
    # scopeId not present in the C11 snapshot's 8-hex {est, sub, hp} IDs.
    param(
        [object]$Intake,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds
    )
    if ($null -eq $Intake -or $null -eq $ValidScopeIds) { return }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($section in @('scopeDeclarations', 'controlSubstitutes', 'waivers')) {
        foreach ($entry in @(Get-AssessProp $Intake $section | Where-Object { $null -ne $_ })) {
            $sid = "$(Get-AssessProp $entry 'scopeId')"
            if (-not $sid) { continue }
            if (-not $ValidScopeIds.Contains($sid)) {
                $key = "${section}|${sid}"
                if ($seen.Add($key)) {
                    Write-Warning "Intake $section references scopeId '$sid' which does not match any 8-hex scope in the C11 snapshot; ignoring for C21 output."
                }
            }
        }
    }
}

function Get-AssessThirdPartySubstitute {
    # Resolves coarse thirdPartySubstitutes with est-* scopeDeclarations[] precedence over top-level intake.
    param([object]$Intake, [string]$EstateId)
    if ($null -eq $Intake) { return @() }
    foreach ($decl in @(Get-AssessProp $Intake 'scopeDeclarations' | Where-Object { $null -ne $_ })) {
        if ("$(Get-AssessProp $decl 'scopeId')" -ceq $EstateId) {
            $step = Get-AssessStep $decl 'thirdPartySubstitutes'
            if ($step.Found) {
                return @($step.Value | Where-Object { $_ -and "$_" -ne 'none' } | ForEach-Object { "$_" })
            }
        }
    }
    return @(Get-AssessProp $Intake 'thirdPartySubstitutes' | Where-Object { $_ -and "$_" -ne 'none' } | ForEach-Object { "$_" })
}

function Get-AssessExemptE5ControlSet {
    # Returns a HashSet of E5 control IDs exempted by coarse thirdPartySubstitutes (est-* precedence)
    # or corroborated/estate-wide controlSubstitutes[], preventing EAR_E5 double-counting.
    param(
        [object]$Intake,
        [string]$EstateId,
        [string[]]$SubIds,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds
    )
    $exempt = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    if ($null -eq $Intake) { return , $exempt }

    $catToControls = @{
        'siem'                = @('sentinel-e5-data-grant')
        'edr'                 = @('mde-p2-vdi')
        'dlp'                 = @('purview-dlp-dspm-ai')
        'identity-governance' = @('entra-p2-pim', 'entra-suite-id-governance')
    }
    $checkToControls = @{
        'asm-sentinel-workspace' = @('sentinel-e5-data-grant')
        'asm-sentinel-grant'     = @('sentinel-e5-data-grant')
        'asm-defender-servers'   = @('mde-p2-vdi')
        'asm-purview-dlp'        = @('purview-dlp-dspm-ai')
        'asm-entra-pim'          = @('entra-p2-pim', 'entra-suite-id-governance')
    }

    foreach ($cat in @(Get-AssessThirdPartySubstitute -Intake $Intake -EstateId $EstateId)) {
        if ($catToControls.ContainsKey($cat)) {
            foreach ($cid in $catToControls[$cat]) { $null = $exempt.Add($cid) }
        }
    }

    $scopesByControl = @{}
    foreach ($cs in @(Get-AssessProp $Intake 'controlSubstitutes' | Where-Object { $null -ne $_ })) {
        $chk = "$(Get-AssessProp $cs 'checkId')"
        $sid = "$(Get-AssessProp $cs 'scopeId')"
        if (-not $chk -or -not $sid) { continue }
        if ($null -ne $ValidScopeIds -and -not $ValidScopeIds.Contains($sid)) { continue }
        $corr = "$(Get-AssessProp $cs 'corroboratedBy')"
        if (-not $corr -or $corr -ceq 'attested-only') { continue }
        if (-not $checkToControls.ContainsKey($chk)) { continue }
        foreach ($ctrlId in $checkToControls[$chk]) {
            if (-not $scopesByControl.ContainsKey($ctrlId)) {
                $scopesByControl[$ctrlId] = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
            }
            $null = $scopesByControl[$ctrlId].Add($sid)
        }
    }

    foreach ($ctrlId in @($scopesByControl.Keys)) {
        $covered = $scopesByControl[$ctrlId]
        if ($covered.Contains($EstateId)) {
            $null = $exempt.Add($ctrlId)
            continue
        }
        if ($SubIds.Count -gt 0) {
            $allSubsCovered = $true
            foreach ($subId in $SubIds) {
                if (-not $covered.Contains($subId)) { $allSubsCovered = $false; break }
            }
            if ($allSubsCovered) { $null = $exempt.Add($ctrlId) }
        }
    }
    return , $exempt
}

function Get-AssessCheckThirdPartySubstitute {
    # Separates estate-level and subject-scoped corroborated third-party substitutes for $CheckId.
    param(
        [object]$Snapshot,
        [object]$Intake,
        [string]$CheckId,
        [System.Collections.Generic.HashSet[string]]$ValidScopeIds
    )
    $subScopes = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    if ($null -eq $Intake -or -not $CheckId) {
        return [ordered]@{ EstateMatched = $false; EstateProvenance = $null; SubjectScopeIds = $subScopes }
    }
    $estateId = "$(Get-AssessProp $Snapshot 'estate')"
    $estateMatched = $false
    $estateProv = $null
    foreach ($cs in @(Get-AssessProp $Intake 'controlSubstitutes' | Where-Object { $null -ne $_ })) {
        if ("$(Get-AssessProp $cs 'checkId')" -cne $CheckId) { continue }
        $sid = "$(Get-AssessProp $cs 'scopeId')"
        if (-not $sid -or ($null -ne $ValidScopeIds -and -not $ValidScopeIds.Contains($sid))) { continue }
        $corr = "$(Get-AssessProp $cs 'corroboratedBy')"
        if (-not $corr -or $corr -ceq 'attested-only') { continue }
        if ($sid -ceq $estateId) {
            $estateMatched = $true
            $estateProv = 'declared-confirmed'
        } else {
            $null = $subScopes.Add($sid)
        }
    }
    if (-not $estateMatched) {
        $effSubs = @(Get-AssessThirdPartySubstitute -Intake $Intake -EstateId $estateId)
        if ($CheckId -ceq 'asm-defender-servers' -and ($effSubs -contains 'edr')) {
            if (Test-AssessNearZeroAlternate -Snapshot $Snapshot -Intake $Intake -CheckId 'asm-defender-servers') {
                $estateMatched = $true
                $estateProv = 'mixed'
            }
        }
    }
    return [ordered]@{ EstateMatched = $estateMatched; EstateProvenance = $estateProv; SubjectScopeIds = $subScopes }
}

function Test-AssessNearZeroAlternate {
    # Checks whether C11/C19 telemetry corroborates Near-Zero compensating controls for exemptible checks.
    param([object]$Snapshot, [object]$Intake, [string]$CheckId)
    $subs = @(Get-AssessProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })
    if ($CheckId -eq 'asm-files-private-endpoint') {
        foreach ($sub in $subs) {
            $net = Get-AssessProp $sub 'network'
            if ($true -eq (Get-AssessProp $net 'sessionHostEgressRestricted')) { return $true }
            $subnets = Get-AssessProp $net 'subnets'
            $subnetsNsg = Get-AssessProp $net 'subnetsWithNsg'
            $hasNsgCoverage = (Test-AssessNumber $subnets) -and (Test-AssessNumber $subnetsNsg) -and ([int]$subnets -gt 0) -and ([int]$subnetsNsg -ge [int]$subnets)
            $hasSharedKeyOff = (@(Get-AssessProp $sub 'storageAccounts' | Where-Object { $false -eq (Get-AssessProp $_ 'sharedKeyAccess') }).Count -gt 0)
            if ($hasNsgCoverage -and $hasSharedKeyOff) { return $true }
        }
        return $false
    }
    if ($CheckId -eq 'asm-defender-servers') {
        $hostAgents = @(if ($null -ne $Intake) { Get-AssessProp $Intake 'hostAgents' | Where-Object { $_ } | ForEach-Object { "$_" } })
        if ($hostAgents -contains 'defender-endpoint' -or $hostAgents -contains 'third-party-edr') { return $true }
        $totalHosts = 0; $edrMissing = 0; $sawEdr = $false
        foreach ($sub in $subs) {
            foreach ($hp in @(Get-AssessProp $sub 'hostPools' | Where-Object { $null -ne $_ })) {
                $sh = Get-AssessProp $hp 'sessionHosts'
                $t = Get-AssessProp $sh 'total'
                $em = Get-AssessProp $sh 'edrMissing'
                if (Test-AssessNumber $t) { $totalHosts += [int]$t }
                if (Test-AssessNumber $em) { $sawEdr = $true; $edrMissing += [int]$em }
            }
        }
        if ($sawEdr -and $totalHosts -gt 0 -and $edrMissing -eq 0) { return $true }
        return $false
    }
    return $false
}

function Invoke-AvdAssessCheck {
    <#
    .SYNOPSIS
        Runs one method check (C20) over a C11 snapshot, or over the C19 intake when the check cites only
        intake facts, and returns its C21 result row.
    .DESCRIPTION
        The check's `each` pointer names the subjects. A subject the `where` tests exclude is not one of
        the check's subjects; a subject missing a `where` or `expect` property is unknown, never a failure.
        A subject passes when every `expect` test holds, and otherwise takes the check's `onFail` (gap
        unless the method says warn). The check's outcome is its subjects' worst: gap, then warn, then
        unknown, then pass; with no subjects it is unknown. Only builds data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Check,
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [object]$Intake,
        [object]$Register,
        [string]$EvaluationDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd')
    )
    $rule = Get-AssessProp $Check 'rule'
    $onFail = "$(Get-AssessProp $rule 'onFail')"
    if (-not $onFail) { $onFail = 'gap' }
    if ($onFail -notin @('gap', 'warn')) { throw "Check $(Get-AssessProp $Check 'id') has onFail '$onFail'; it can only be gap or warn." }

    $where = @(Get-AssessTestSet (Get-AssessProp $rule 'where'))
    $expect = @(Get-AssessTestSet (Get-AssessProp $rule 'expect'))
    foreach ($t in @($where + $expect)) {
        $why = Test-AssessRuleTest $t.Test
        if ($why) { throw "Check $(Get-AssessProp $Check 'id'), property $($t.Property): $why." }
    }

    $checkId = "$(Get-AssessProp $Check 'id')"
    $plane = "$(Get-AssessProp $Check 'plane')"
    $validScopeIds = Get-AssessSnapshotScopeSet -Snapshot $Snapshot
    $hasIntakeCloud = ($null -ne $Intake -and [bool]"$(Get-AssessProp $Intake 'cloud')")
    $hasIntakeProfile = ($null -ne $Intake -and [bool]"$(Get-AssessProp $Intake 'complianceProfile')")
    $targetCloud = if ($hasIntakeCloud) { "$(Get-AssessProp $Intake 'cloud')" } elseif ("$(Get-AssessProp $Snapshot 'cloud')") { "$(Get-AssessProp $Snapshot 'cloud')" } else { 'commercial' }
    $targetProfile = if ($hasIntakeProfile) { "$(Get-AssessProp $Intake 'complianceProfile')" } else { $null }
    $checkClouds = @(Get-AssessProp $Check 'clouds' | Where-Object { $null -ne $_ })
    $checkProfiles = @(Get-AssessProp $Check 'complianceProfiles' | Where-Object { $null -ne $_ })
    $cloudInapplicable = ($checkClouds.Count -gt 0 -and $targetCloud -notin $checkClouds) -or
        ($checkId -in @('asm-gov-allowed-locations', 'asm-gov-private-dns-zones') -and $targetCloud -ne 'usgov')
    $profileInapplicable = ($checkProfiles.Count -gt 0 -and (-not $targetProfile -or $targetProfile -notin $checkProfiles)) -or
        ($checkId -in @('asm-gov-itar-redirection-lockdown', 'asm-gov-fips-tls-baseline') -and $targetCloud -ne 'usgov' -and $targetProfile -notin @('itar-cui', 'itar_cui', 'cmmc-l2'))
    $planeOptOut = (
        ($plane -eq 'm365' -and "$(Get-AssessProp $Intake 'm365PlaneScope')" -eq 'not-used') -or
        ($plane -eq 'power-platform' -and "$(Get-AssessProp $Intake 'powerPlatformPlaneScope')" -eq 'not-used') -or
        ($checkId -like 'asm-win365-*' -and "$(Get-AssessProp $Intake 'win365Scope')" -eq 'not-used')
    )
    if ($cloudInapplicable -or $profileInapplicable -or $planeOptOut) {
        $prov = if ($planeOptOut -or ($cloudInapplicable -and $hasIntakeCloud) -or ($profileInapplicable -and $hasIntakeProfile)) { 'declared-confirmed' } else { 'observed' }
        $row = [ordered]@{ check = $checkId }
        if ($plane) { $row.plane = $plane }
        $row.outcome = 'not-applicable'
        $row.inputProvenance = $prov
        $row.facts = [string[]]@()
        $row.subjects = @()
        return $row
    }

    $estate = "$(Get-AssessProp $Snapshot 'estate')"
    $waivedScopes = Get-AssessWaivedScopeSet -Intake $Intake -CheckId $checkId -EvaluationDate $EvaluationDate -ValidScopeIds $validScopeIds
    if ($waivedScopes.Contains($estate)) {
        $row = [ordered]@{ check = $checkId }
        if ($plane) { $row.plane = $plane }
        $row.outcome = 'not-applicable'
        $row.reason = 'waived'
        $row.inputProvenance = 'declared-confirmed'
        $row.facts = [string[]]@()
        $row.subjects = @()
        return $row
    }

    $subMatch = Get-AssessCheckThirdPartySubstitute -Snapshot $Snapshot -Intake $Intake -CheckId $checkId -ValidScopeIds $validScopeIds
    if ($subMatch.EstateMatched) {
        $row = [ordered]@{ check = $checkId }
        if ($plane) { $row.plane = $plane }
        $row.outcome = 'not-applicable'
        $row.reason = 'substituted-third-party'
        $row.inputProvenance = $subMatch.EstateProvenance
        $row.facts = [string[]]@()
        $row.subjects = @()
        return $row
    }

    $infraPosture = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'infraPosture')" } else { '' }
    $licenseSku = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'licenseSku')" } else { '' }
    $m365Snap = Get-AssessProp $Snapshot 'm365'
    $naReason = $null
    $naProv = 'declared-confirmed'
    if ($infraPosture -eq 'near-zero' -and $checkId -eq 'asm-defender-servers') {
        if (Test-AssessNearZeroAlternate -Snapshot $Snapshot -Intake $Intake -CheckId $checkId) { $naReason = 'satisfied-by-alternate'; $naProv = 'mixed' }
        else { $naReason = 'not-applicable-declared'; $naProv = 'declared-confirmed' }
    } elseif ($infraPosture -eq 'near-zero' -and $checkId -eq 'asm-files-private-endpoint' -and $targetCloud -ne 'usgov' -and $targetProfile -notin @('itar-cui', 'itar_cui', 'cmmc-l2')) {
        if (Test-AssessNearZeroAlternate -Snapshot $Snapshot -Intake $Intake -CheckId $checkId) { $naReason = 'satisfied-by-alternate'; $naProv = 'mixed' }
        else { $naReason = 'not-applicable-declared'; $naProv = 'declared-confirmed' }
    } elseif ($licenseSku -eq 'm365-f3' -and $checkId -eq 'asm-m365-shared-computer-activation' -and $true -ne (Get-AssessProp $m365Snap 'm365AppsSharedComputerActivation')) {
        $naReason = 'not-applicable-structural'
        $naProv = 'observed'
    }
    if ($naReason) {
        $row = [ordered]@{ check = $checkId }
        if ($plane) { $row.plane = $plane }
        $row.outcome = 'not-applicable'
        $row.reason = $naReason
        $row.inputProvenance = $naProv
        $row.facts = [string[]]@()
        $row.subjects = @()
        return $row
    }

    $planesCollected = Get-AssessProp $Snapshot 'planesCollected'
    if ($plane -and $null -ne $planesCollected) {
        $planeState = Get-AssessProp $planesCollected $plane
        if ($null -ne $planeState -and "$(Get-AssessProp $planeState 'status')" -in @('skipped', 'unconsented')) {
            $row = [ordered]@{ check = "$(Get-AssessProp $Check 'id')" }
            $row.plane = $plane
            $row.outcome = 'unknown'
            $row.inputProvenance = 'observed'
            $row.facts = [string[]]@()
            $row.subjects = @()
            return $row
        }
    }

    $intakeOnly = Test-AssessIntakeOnly $Check
    $root = if ($intakeOnly) { $Intake } else { $Snapshot }
    $paths = Get-AssessFactPath $Register
    $ownerMap = Get-AssessSubjectOwnerMap -Snapshot $Snapshot
    $subOverrideScopes = $subMatch.SubjectScopeIds
    $sawSubjectWaiver = $false
    $sawSubjectSubstitute = $false

    $subjects = New-Object System.Collections.Generic.List[object]
    if ($null -ne $root) {
        foreach ($entry in @(Get-AssessSubjectList -Node $root -Pointer "$(Get-AssessProp $rule 'each')" -Estate $estate)) {
            $s = $entry.Value
            # Every where test runs, so a test that excludes the subject wins over one that can't be
            # applied, whatever the order of the tests.
            $outcome = $null
            foreach ($w in $where) {
                $v = Get-AssessPropertyValue -Subject $s -Path $w.Property
                $t = if ($v.Found) { Get-AssessTestResult -Actual $v.Value -Test $w.Test } else { $null }
                if ($false -eq $t) { $outcome = 'excluded'; break }
                if ($null -eq $t) { $outcome = 'unknown' }
            }
            if ($outcome -eq 'excluded') { continue }
            $id = if ($intakeOnly) { $estate } else { $entry.Id }
            $ownerSub = if ($ownerMap.ContainsKey($id)) { $ownerMap[$id] } else { "$(Get-AssessProp $s 'subscription')" }
            if ($waivedScopes.Contains($id) -or ($ownerSub -and $waivedScopes.Contains($ownerSub))) {
                $outcome = 'not-applicable'
                $sawSubjectWaiver = $true
            } elseif ($subOverrideScopes.Contains($id) -or ($ownerSub -and $subOverrideScopes.Contains($ownerSub))) {
                $outcome = 'not-applicable'
                $sawSubjectSubstitute = $true
            } else {
                if (-not $outcome -and -not $expect.Count) { $outcome = 'unknown' }
                if (-not $outcome) {
                    $results = foreach ($e in $expect) {
                        $v = Get-AssessPropertyValue -Subject $s -Path $e.Property
                        if (-not $v.Found) { 'unknown'; continue }
                        $t = Get-AssessTestResult -Actual $v.Value -Test $e.Test
                        if ($null -eq $t) { 'unknown' } elseif ($t) { 'pass' } else { $onFail }
                    }
                    $outcome = Get-AssessWorst @($results)
                }
            }
            $subjects.Add([ordered]@{ id = $id; outcome = $outcome })
        }
    }

    # The check's facts that the inputs actually had, found by the register's paths.
    $had = New-Object System.Collections.Generic.List[string]
    $checkFacts = @(Get-AssessProp $Check 'facts')
    foreach ($f in $checkFacts) {
        if (Test-AssessFactPresent -Fact "$f" -Path $paths -Snapshot $Snapshot -Intake $Intake) { $had.Add("$f") }
    }
    $citesC11 = @($checkFacts | Where-Object { "$_" -like 'c11.*' }).Count -gt 0
    $citesIntake = @($checkFacts | Where-Object { "$_" -like 'intake.*' }).Count -gt 0
    $checkOutcome = Get-AssessWorst @($subjects | ForEach-Object { $_.outcome })
    $usedSubjectOverride = $sawSubjectWaiver -or $sawSubjectSubstitute
    $rowProv = if ($citesC11 -and ($citesIntake -or $usedSubjectOverride)) { 'mixed' } elseif ($intakeOnly -or $citesIntake -or $usedSubjectOverride) { 'declared-confirmed' } else { 'observed' }

    $outRow = [ordered]@{ check = "$(Get-AssessProp $Check 'id')" }
    if ($plane) { $outRow.plane = $plane }
    $outRow.outcome = $checkOutcome
    if ($checkOutcome -eq 'not-applicable' -and $usedSubjectOverride) {
        $outRow.reason = if ($sawSubjectWaiver) { 'waived' } else { 'substituted-third-party' }
    }
    $outRow.inputProvenance = $rowProv
    $outRow.facts = $had.ToArray()
    $outRow.subjects = $subjects.ToArray()
    return $outRow
}

function Get-AvdAssessScore {
    <#
    .SYNOPSIS
        The method's scoring (severity-weighted/v1) over C21 result rows: per pillar, the passing severity
        weight over the assessed weight (a warn counts warnFactor) and coverage, the share of checks that
        aren't unknown or not-applicable. A pillar with nothing assessed scores null. The same rules as the
        brain's Get-AssessScore, so its Test-AssessmentReport recomputes the same numbers. Only builds data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Method,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result
    )
    $outcome = @{}
    foreach ($r in $Result) { $outcome["$(Get-AssessProp $r 'check')"] = "$(Get-AssessProp $r 'outcome')" }
    $scoring = Get-AssessProp $Method 'scoring'
    $weights = Get-AssessProp $scoring 'weights'
    $warnFactor = [double](Get-AssessProp $scoring 'warnFactor')
    foreach ($g in @(@(Get-AssessProp $Method 'checks') | Group-Object { Get-AssessProp $_ 'pillar' } | Sort-Object Name)) {
        $assessed = 0; $notApplicable = 0; $weight = 0.0; $passed = 0.0
        foreach ($c in $g.Group) {
            $o = $outcome["$(Get-AssessProp $c 'id')"]
            if ($o -eq 'not-applicable') { $notApplicable++; continue }
            if (-not $o -or $o -eq 'unknown') { continue }
            $w = [double](Get-AssessProp $weights "$(Get-AssessProp $c 'severity')")
            $assessed++; $weight += $w
            if ($o -eq 'pass') { $passed += $w } elseif ($o -eq 'warn') { $passed += $w * $warnFactor }
        }
        $denom = $g.Count - $notApplicable
        [ordered]@{
            pillar   = $g.Name
            checks   = [int]$g.Count
            assessed = [int]$assessed
            score    = if ($weight) { [Math]::Round($passed / $weight, 3) } else { $null }
            coverage = if ($denom -gt 0) { [Math]::Round($assessed / $denom, 3) } else { $null }
        }
    }
}

function Get-AvdAssessPlaneScore {
    <#
    .SYNOPSIS
        Secondary rollup by target-state control plane (methods/scoring.md) over C21 result rows.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Method,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Result
    )
    $outcome = @{}
    foreach ($r in $Result) { $outcome["$(Get-AssessProp $r 'check')"] = "$(Get-AssessProp $r 'outcome')" }
    $scoring = Get-AssessProp $Method 'scoring'
    $weights = Get-AssessProp $scoring 'weights'
    $warnFactor = [double](Get-AssessProp $scoring 'warnFactor')
    $planes = [ordered]@{}
    foreach ($p in @('azure', 'entra', 'intune', 'm365', 'power-platform')) {
        $group = @(@(Get-AssessProp $Method 'checks') | Where-Object { "$(Get-AssessProp $_ 'plane')" -eq $p })
        $pass = 0; $warn = 0; $gap = 0; $unknown = 0; $notApplicable = 0
        $assessed = 0; $weight = 0.0; $passed = 0.0
        foreach ($c in $group) {
            $o = $outcome["$(Get-AssessProp $c 'id')"]
            if ($o -eq 'not-applicable') { $notApplicable++; continue }
            if (-not $o -or $o -eq 'unknown') { $unknown++; continue }
            $w = [double](Get-AssessProp $weights "$(Get-AssessProp $c 'severity')")
            $assessed++; $weight += $w
            if ($o -eq 'pass') { $pass++; $passed += $w }
            elseif ($o -eq 'warn') { $warn++; $passed += $w * $warnFactor }
            elseif ($o -eq 'gap') { $gap++ }
        }
        $denom = $group.Count - $notApplicable
        $planes[$p] = [ordered]@{
            checks        = [int]$group.Count
            assessed      = [int]$assessed
            score         = if ($weight) { [Math]::Round($passed / $weight, 3) } else { $null }
            coverage      = if ($denom -gt 0) { [Math]::Round($assessed / $denom, 3) } else { $null }
            pass          = [int]$pass
            warn          = [int]$warn
            gap           = [int]$gap
            unknown       = [int]$unknown
            notApplicable = [int]$notApplicable
        }
    }
    return $planes
}

function Get-AvdAssessDecision {
    <#
    .SYNOPSIS
        Each target-state decision's readiness from the method (C20 readiness rows) and whether this
        estate's inputs supply what it needs, as C21 decision rows.
    .DESCRIPTION
        needs-measurement stays needs-measurement until measured use (C12) replaces the priors.
        decidable-with-intake without an intake is needs-intake. Otherwise a decision is supported when
        each input it draws on (the C11 snapshot, the intake) has at least one of its listed facts, and
        missing-facts when one doesn't. A collected empty list counts where it is the fact itself (no
        host pools is a host pool count); a per-pool fact needs a pool, so an estate with none is
        missing-facts for the decisions that read one. Only builds data.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Method,
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [object]$Intake,
        [Parameter(Mandatory = $true)][object]$Register
    )
    $paths = Get-AssessFactPath $Register
    foreach ($row in @(Get-AssessProp $Method 'readiness')) {
        $readiness = "$(Get-AssessProp $row 'readiness')"
        if ($readiness -notin @('decidable', 'decidable-with-intake', 'needs-measurement')) { throw "Decision $(Get-AssessProp $row 'decision') has readiness '$readiness', which the method format doesn't have." }
        $status = 'supported'
        if ($readiness -eq 'needs-measurement') { $status = 'needs-measurement' }
        # Without an intake, C21 allows only needs-intake here, even when C11 facts are missing too.
        elseif ($readiness -eq 'decidable-with-intake' -and $null -eq $Intake) { $status = 'needs-intake' }
        else {
            foreach ($prefix in @('c11.*', 'intake.*')) {
                $listed = @(@(Get-AssessProp $row 'facts') | Where-Object { "$_" -like $prefix })
                if (-not $listed.Count) { continue }
                if (-not @($listed | Where-Object { Test-AssessFactPresent -Fact "$_" -Path $paths -Snapshot $Snapshot -Intake $Intake }).Count) { $status = 'missing-facts' }
            }
        }
        [ordered]@{ decision = "$(Get-AssessProp $row 'decision')"; readiness = $readiness; status = $status }
    }
}

function Get-AssessEntryList {
    # StrictMode-safe (Key, Value) iteration over IDictionary or PSCustomObject.
    param([object]$InputObject)
    if ($null -eq $InputObject) { return @() }
    if ($InputObject -is [System.Collections.IDictionary]) {
        return @($InputObject.Keys | ForEach-Object { [pscustomobject]@{ Key = "$_"; Value = $InputObject[$_] } })
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return @() }
    return @($InputObject.PSObject.Properties | ForEach-Object { [pscustomobject]@{ Key = $_.Name; Value = $_.Value } })
}

function Get-AvdDesignTrack {
    <#
    .SYNOPSIS
        Evaluates the two-axis AVD design track (licenseTier x infraPosture), EAR_E5 shelfware metric,
        Fixed Overhead Ratio (FOR), and deterministic licensing/boundary traps (avd-assess v5.0.0
        methods/design-tracks.md and gap:design-tracks).
    .DESCRIPTION
        Pure function over already-read C11 snapshot, optional C19 intake, and optional caller-supplied
        E5 control state or standing-cost ledger summaries. Emits a C21 designTrack object strictly
        conforming to contracts/assessment.schema.json (avd-assessment/v2).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [object]$Intake,
        [object]$E5ControlState,
        [object]$StandingCost
    )

    $licenseSku = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'licenseSku')" } else { '' }
    $licenseTier = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'licenseTier')" } else { '' }
    if (-not $licenseTier -or $licenseTier -eq 'unknown') {
        $licenseTier = switch ($licenseSku) {
            'm365-e5' { 'e5' }
            'm365-e7' { 'e7' }
            { $_ -in @('m365-f1', 'm365-f3', 'm365-business-premium', 'm365-e3', 'windows-enterprise-or-vda', 'rds-cal-sa', 'per-user-access') } { 'floor' }
            default { 'unknown' }
        }
    }

    $infraPosture = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'infraPosture')" } else { '' }
    if (-not $infraPosture) { $infraPosture = 'undecided' }
    $complianceProfile = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'complianceProfile')" } else { '' }
    $estateId = "$(Get-AssessProp $Snapshot 'estate')"
    $hostAgents = @(if ($null -ne $Intake) {
            Get-AssessProp $Intake 'hostAgents' | Where-Object { $_ } | ForEach-Object { "$_" }
        })

    $quadrant = if ($licenseTier -eq 'floor' -and $infraPosture -eq 'near-zero') { 'q1-pure-near-zero' }
    elseif ($licenseTier -in @('e5', 'e7') -and $infraPosture -eq 'near-zero') { 'q2-e5-near-zero' }
    elseif ($licenseTier -eq 'floor' -and $infraPosture -eq 'enterprise') { 'q3-cost-risk-inversion' }
    elseif ($licenseTier -in @('e5', 'e7') -and $infraPosture -eq 'enterprise') { 'q4-full-enterprise-e5' }
    else { 'unclassified' }

    $subs = @(Get-AssessProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })
    $hostPools = New-Object System.Collections.Generic.List[object]
    $hasPooledHosts = $false
    $totalHosts = 0
    $hasEdrMissing = $false
    $edrMissingTotal = 0
    $m365 = Get-AssessProp $Snapshot 'm365'
    $entra = Get-AssessProp $Snapshot 'entra'

    $laWorkspaceTotal = 0
    $uncappedLaCount = 0
    $maxDailyQuotaGb = $null
    $anySentinelEnabled = $false
    $anySentinelDisabled = $false
    $anyDefenderPortalLinked = $false
    $anySentinelDataLakeAttached = $false
    $hasStandingTelemetry = $false
    $hasStandingPaidMeter = $false
    $estimatedStandingUsd = 0.0

    foreach ($sub in $subs) {
        $subHostCount = 0
        $subHostPools = @(Get-AssessProp $sub 'hostPools' | Where-Object { $null -ne $_ })
        foreach ($hp in $subHostPools) {
            $hostPools.Add($hp)
            if ("$(Get-AssessProp $hp 'type')" -ieq 'Pooled') { $hasPooledHosts = $true }
            $sh = Get-AssessProp $hp 'sessionHosts'
            $shTotal = Get-AssessProp $sh 'total'
            if (Test-AssessNumber $shTotal) {
                $totalHosts += [int]$shTotal
                $subHostCount += [int]$shTotal
            }
            $shEdrMissing = Get-AssessProp $sh 'edrMissing'
            if (Test-AssessNumber $shEdrMissing) {
                $hasEdrMissing = $true
                $edrMissingTotal += [int]$shEdrMissing
            }
        }

        $subStorage = @(Get-AssessProp $sub 'storageAccounts' | Where-Object { $null -ne $_ })
        $subNet = Get-AssessProp $sub 'network'
        $subDef = Get-AssessProp $sub 'defenderPlans'
        $subLa = Get-AssessProp $sub 'logAnalytics'
        if ($null -ne $subDef -or $null -ne $subNet -or $subStorage.Count -gt 0 -or $null -ne $subLa) {
            $hasStandingTelemetry = $true
        }

        if ($null -ne $subLa) {
            $laTotal = Get-AssessProp $subLa 'total'
            $laUc = Get-AssessProp $subLa 'uncappedWorkspaces'
            $laDq = Get-AssessProp $subLa 'dailyQuotaGb'
            $laSent = Get-AssessProp $subLa 'sentinelEnabled'
            $laDefPortal = Get-AssessProp $subLa 'defenderPortalLinked'
            $laLake = Get-AssessProp $subLa 'sentinelDataLakeAttached'

            if (Test-AssessNumber $laTotal) { $laWorkspaceTotal += [int]$laTotal }
            elseif ($null -ne $laDq -or $null -ne $laUc -or $null -ne $laSent) { $laWorkspaceTotal += 1 }

            if (Test-AssessNumber $laUc) { $uncappedLaCount += [int]$laUc }
            elseif ((Test-AssessNumber $laDq) -and [double]$laDq -lt 0) { $uncappedLaCount += 1 }

            if ((Test-AssessNumber $laDq) -and [double]$laDq -ge 0) {
                $dqVal = [double]$laDq
                if ($null -eq $maxDailyQuotaGb -or $dqVal -gt $maxDailyQuotaGb) { $maxDailyQuotaGb = $dqVal }
            }

            if ($laSent -is [bool]) {
                if ($laSent) { $anySentinelEnabled = $true } else { $anySentinelDisabled = $true }
            }
            if ($true -eq $laDefPortal) { $anyDefenderPortalLinked = $true }
            if ($true -eq $laLake) { $anySentinelDataLakeAttached = $true }
        }

        if ($null -ne $subDef) {
            foreach ($entry in @(Get-AssessEntryList $subDef)) {
                if ("$($entry.Value)" -ieq 'Standard') {
                    $hasStandingPaidMeter = $true
                    if ($entry.Key -ieq 'VirtualMachines') {
                        $estimatedStandingUsd += (15.00 * [Math]::Max(1, $subHostCount))
                    } else {
                        $estimatedStandingUsd += (10.00 * [Math]::Max(1, $subStorage.Count))
                    }
                }
            }
        }

        $peCountFromNet = 0
        if ($null -ne $subNet) {
            $peRaw = Get-AssessProp $subNet 'privateEndpoints'
            if ($null -ne $peRaw) {
                if (Test-AssessNumber $peRaw) {
                    $peCountFromNet = [int]$peRaw
                } else {
                    foreach ($entry in @(Get-AssessEntryList $peRaw)) {
                        if (Test-AssessNumber $entry.Value) { $peCountFromNet += [int]$entry.Value }
                    }
                }
            }
            $bastionHosts = Get-AssessProp $subNet 'bastionHosts'
            if ((Test-AssessNumber $bastionHosts) -and [int]$bastionHosts -gt 0) {
                $hasStandingPaidMeter = $true
                $estimatedStandingUsd += (138.70 * [int]$bastionHosts)
            }
            $defaultRoutes = Get-AssessProp $subNet 'defaultRoutes'
            if ($null -ne $defaultRoutes -and -not (Test-AssessNumber $defaultRoutes)) {
                foreach ($entry in @(Get-AssessEntryList $defaultRoutes)) {
                    if ($entry.Key -ieq 'VirtualAppliance' -and (Test-AssessNumber $entry.Value) -and [int]$entry.Value -gt 0) {
                        $hasStandingPaidMeter = $true
                        $estimatedStandingUsd += 912.50
                    }
                }
            }
        }

        $peCountFromStorage = @($subStorage | Where-Object { $true -eq (Get-AssessProp $_ 'privateEndpoint') }).Count
        $subPeCount = [Math]::Max($peCountFromNet, $peCountFromStorage)
        if ($subPeCount -gt 0) {
            $hasStandingPaidMeter = $true
            $estimatedStandingUsd += (7.30 * $subPeCount)
        }
    }

    $traps = New-Object System.Collections.Generic.List[string]
    $addTrap = {
        param([string]$TrapId)
        if ($TrapId -and -not $traps.Contains($TrapId)) { $traps.Add($TrapId) }
    }

    # 1. f1-ineligible
    if ($licenseSku -eq 'm365-f1' -and
        "$(Get-AssessProp $Intake 'userLicense')" -notin @('rds-cal', 'per-user-access') -and
        ($hostPools.Count -gt 0 -or "$(Get-AssessProp $Intake 'avdScope')" -ne 'not-used')) {
        & $addTrap 'f1-ineligible'
    }
    # 2. f3-desktop-apps
    if ($licenseSku -eq 'm365-f3' -and
        ($true -eq (Get-AssessProp $m365 'm365AppsSharedComputerActivation') -or $true -eq (Get-AssessProp $m365 'outlookCachedModeConfigured'))) {
        & $addTrap 'f3-desktop-apps'
    }
    # 3. e5-sentinel-grant-misuse
    if ($anySentinelDataLakeAttached -or
        ($anySentinelDisabled -and $anyDefenderPortalLinked) -or
        ($licenseTier -in @('e5', 'e7') -and $laWorkspaceTotal -gt 0 -and $anySentinelDisabled -and -not $anySentinelEnabled -and
            ($uncappedLaCount -gt 0 -or ($null -ne $maxDailyQuotaGb -and $maxDailyQuotaGb -gt 0.05)))) {
        & $addTrap 'e5-sentinel-grant-misuse'
    }
    # 4. e7-gsa-multisession
    if (($licenseTier -eq 'e7' -or $licenseSku -eq 'm365-e7') -and $hasPooledHosts -and ($hostAgents -contains 'sse-ztna-client')) {
        & $addTrap 'e7-gsa-multisession'
    }
    # 5. q3-cost-risk-inversion
    if ($quadrant -eq 'q3-cost-risk-inversion' -and $complianceProfile -notin @('itar-cui', 'itar_cui', 'cmmc-l2')) {
        & $addTrap 'q3-cost-risk-inversion'
    }

    $result = [ordered]@{
        quadrant     = $quadrant
        licenseTier  = $licenseTier
        infraPosture = $infraPosture
    }

    # EAR_E5 (tracks.yaml v5.0.0 e5Controls)
    if ($licenseTier -in @('e5', 'e7')) {
        $controls = @(
            @{ id = 'entra-p2-risk-ca'; tier = 'e5'; plane = 'entra'; substituteCategory = $null }
            @{ id = 'entra-p2-pim'; tier = 'e5'; plane = 'entra'; substituteCategory = 'identity-governance' }
            @{ id = 'mde-p2-vdi'; tier = 'e5'; plane = 'intune'; substituteCategory = 'edr' }
            @{ id = 'mdca-mde-integration'; tier = 'e5'; plane = 'm365'; substituteCategory = $null }
            @{ id = 'purview-dlp-dspm-ai'; tier = 'e5'; plane = 'm365'; substituteCategory = 'dlp' }
            @{ id = 'security-copilot-governance'; tier = 'e5'; plane = 'm365'; substituteCategory = $null }
            @{ id = 'sentinel-e5-data-grant'; tier = 'e5'; plane = 'azure'; substituteCategory = 'siem' }
        )
        if ($licenseTier -eq 'e7') {
            $controls += @(
                @{ id = 'm365-copilot-sam'; tier = 'e7'; plane = 'm365'; substituteCategory = $null }
                @{ id = 'entra-suite-id-governance'; tier = 'e7'; plane = 'entra'; substituteCategory = 'identity-governance' }
                @{ id = 'agent-365-governance'; tier = 'e7'; plane = 'm365'; substituteCategory = $null }
            )
        }

        $observed = 0
        $active = 0
        $notApplicable = 0
        $explicitSentinel = Get-AssessStep $E5ControlState 'sentinel-e5-data-grant'
        $validScopeIds = Get-AssessSnapshotScopeSet -Snapshot $Snapshot
        $subIds = @($subs | ForEach-Object { "$(Get-AssessProp $_ 'id')" } | Where-Object { $_ })
        $exemptE5 = Get-AssessExemptE5ControlSet -Intake $Intake -EstateId $estateId -SubIds $subIds -ValidScopeIds $validScopeIds

        foreach ($ctrl in $controls) {
            if ($exemptE5.Contains($ctrl.id)) {
                $notApplicable++
                continue
            }
            if ($ctrl.id -eq 'sentinel-e5-data-grant' -and $infraPosture -eq 'near-zero' -and -not $anySentinelEnabled -and
                -not $traps.Contains('e5-sentinel-grant-misuse') -and -not $explicitSentinel.Found) {
                $notApplicable++
                continue
            }
            if ($ctrl.plane -eq 'm365' -and "$(Get-AssessProp $Intake 'm365PlaneScope')" -eq 'not-used') {
                $notApplicable++
                continue
            }

            $state = $null
            $override = Get-AssessStep $E5ControlState $ctrl.id
            if ($override.Found -and $override.Value -is [bool]) {
                $state = $override.Value
            } else {
                switch ($ctrl.id) {
                    'mde-p2-vdi' {
                        if ($hasEdrMissing -and $edrMissingTotal -gt 0) { $state = $false }
                        elseif ($hostAgents -contains 'defender-endpoint') { $state = $true }
                        elseif ($hasEdrMissing -and $totalHosts -gt 0 -and $edrMissingTotal -eq 0 -and -not ($hostAgents -contains 'third-party-edr')) { $state = $true }
                        elseif ($hostAgents.Count -gt 0 -and -not ($hostAgents -contains 'defender-endpoint') -and -not ($hostAgents -contains 'unknown')) { $state = $false }
                    }
                    'sentinel-e5-data-grant' {
                        if ($traps.Contains('e5-sentinel-grant-misuse')) { $state = $false }
                        elseif ($anySentinelEnabled) { $state = $true }
                        elseif ($infraPosture -eq 'enterprise' -and $anySentinelDisabled) { $state = $false }
                    }
                    'entra-p2-risk-ca' {
                        if ("$(Get-AssessProp $entra 'caAvdRequiresMfa')" -eq 'none') { $state = $false }
                    }
                }
            }

            if ($state -is [bool]) {
                $observed++
                if ($state) { $active++ }
            }
        }

        $applicable = $controls.Count - $notApplicable
        $coverage = if ($applicable -gt 0) { [Math]::Round($observed / [double]$applicable, 3) } else { $null }
        $earScore = if ($applicable -gt 0 -and $observed -gt 0) { [Math]::Round($active / [double]$applicable, 3) } else { $null }
        if ($applicable -gt 0 -and $null -ne $coverage -and $coverage -ge 0.70 -and $earScore -lt 0.80) { & $addTrap 'e5-shelfware' }
        $result.earE5 = [ordered]@{
            score         = $earScore
            active        = [int]$active
            applicable    = [int]$applicable
            notApplicable = [int]$notApplicable
            standing      = 'prior'
        }
    }

    # Fixed Overhead Ratio (FOR) and Near-Zero idle floor checks
    if ($infraPosture -eq 'near-zero' -or $null -ne $StandingCost -or $hasStandingTelemetry) {
        $idleMonthlyUsd = $null
        $scIdle = Get-AssessProp $StandingCost 'idleMonthlyUsd'
        $scIdleSiem = Get-AssessProp $StandingCost 'idleSiemMonthlyUsd'
        $scIdlePaging = Get-AssessProp $StandingCost 'idlePagingMonthlyUsd'
        $scIdleRecovery = Get-AssessProp $StandingCost 'idleRecoveryMonthlyUsd'

        if (Test-AssessNumber $scIdle) {
            $idleMonthlyUsd = [Math]::Round([double]$scIdle, 2)
        } elseif ((Test-AssessNumber $scIdleSiem) -or (Test-AssessNumber $scIdlePaging) -or (Test-AssessNumber $scIdleRecovery)) {
            $idleSum = 0.0
            if (Test-AssessNumber $scIdleSiem) { $idleSum += [double]$scIdleSiem }
            if (Test-AssessNumber $scIdlePaging) { $idleSum += [double]$scIdlePaging }
            if (Test-AssessNumber $scIdleRecovery) { $idleSum += [double]$scIdleRecovery }
            $idleMonthlyUsd = [Math]::Round($idleSum, 2)
        } elseif ($hasStandingTelemetry) {
            $idleMonthlyUsd = [Math]::Round($estimatedStandingUsd, 2)
        }

        $forRatio = $null
        $scStanding = Get-AssessProp $StandingCost 'standingMonthlyUsd'
        $scActive = Get-AssessProp $StandingCost 'activeMonthlyUsd'
        $scRatio = Get-AssessProp $StandingCost 'ratio'
        if ((Test-AssessNumber $scStanding) -and (Test-AssessNumber $scActive)) {
            $sUsd = [double]$scStanding
            $aUsd = [double]$scActive
            $tot = $sUsd + $aUsd
            $forRatio = if ($tot -gt 0) { [Math]::Round($sUsd / $tot, 4) } else { 0.0 }
        } elseif (Test-AssessNumber $scRatio) {
            $forRatio = [Math]::Round([double]$scRatio, 4)
        } elseif ($null -ne $idleMonthlyUsd -and $idleMonthlyUsd -eq 0.0 -and $uncappedLaCount -eq 0) {
            $forRatio = 0.0
        }

        if ($null -ne $forRatio) {
            if ($forRatio -lt 0.0) { $forRatio = 0.0 }
            if ($forRatio -gt 1.0) { $forRatio = 1.0 }
        }

        if ($infraPosture -eq 'near-zero') {
            if ($uncappedLaCount -gt 0) { & $addTrap 'near-zero-uncapped-la' }
            $idleFloorBreached = (
                ((Test-AssessNumber $scIdleSiem) -and [double]$scIdleSiem -gt 1.0) -or
                ((Test-AssessNumber $scIdlePaging) -and [double]$scIdlePaging -gt 2.0) -or
                ((Test-AssessNumber $scIdleRecovery) -and [double]$scIdleRecovery -gt 10.0)
            )
            if ($hasStandingPaidMeter -or ($null -ne $forRatio -and $forRatio -gt 0.05) -or $idleFloorBreached -or ($null -ne $idleMonthlyUsd -and $idleMonthlyUsd -gt 13.0)) {
                & $addTrap 'near-zero-standing-meter-leak'
            }
        }

        $result.fixedOverheadRatio = [ordered]@{
            ratio          = $forRatio
            idleMonthlyUsd = $idleMonthlyUsd
            standing       = 'prior'
        }
    }

    $result.trapsTriggered = [string[]]@($traps.ToArray())
    return $result
}

function Test-AssessConstraintPredicate {
    # Evaluates one predicate ({ field, op, value }) matching avd-assess/tests/check_constraints.py.
    # Returns $true, $false, or $null when the fact is absent or incompatible.
    param([object]$Predicate, [object]$Facts)
    $field = "$(Get-AssessProp $Predicate 'field')"
    $op = "$(Get-AssessProp $Predicate 'op')"
    $expected = Get-AssessProp $Predicate 'value'
    $step = Get-AssessStep $Facts $field
    if (-not $step.Found) { return $null }
    $actual = $step.Value
    switch ($op) {
        'eq' { return [bool](Test-AssessEqual $actual $expected) }
        'ne' { return -not [bool](Test-AssessEqual $actual $expected) }
        'in' {
            foreach ($item in @($expected)) {
                if (Test-AssessEqual $actual $item) { return $true }
            }
            return $false
        }
        { $_ -in @('gt', 'gte', 'lt', 'lte') } {
            if ($actual -is [bool] -or $expected -is [bool] -or -not (Test-AssessNumber $actual) -or -not (Test-AssessNumber $expected)) { return $null }
            $a = [double]$actual
            $b = [double]$expected
            switch ($op) {
                'gt' { return ($a -gt $b) }
                'gte' { return ($a -ge $b) }
                'lt' { return ($a -lt $b) }
                'lte' { return ($a -le $b) }
            }
        }
        default { throw "Unknown constraint operator '$op'." }
    }
}

function Invoke-AvdConstraintTable {
    <#
    .SYNOPSIS
        Generic data-driven evaluator for avd-assess constraints.yaml rule tables (ADR 0061).
    .DESCRIPTION
        Pure function: returns defaultOutcome when all predicates match, 'allowed' when any predicate
        is false, and 'unresolved' when no predicate is false and at least one fact is missing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object]$ConstraintRules,
        [Parameter(Mandatory = $true)][object]$Facts,
        [Parameter(Mandatory = $true)][string]$ScopeId,
        [string]$ScopeFilter
    )
    $rules = if ($null -ne (Get-AssessProp $ConstraintRules 'rules')) {
        @(Get-AssessProp $ConstraintRules 'rules')
    } else {
        @($ConstraintRules)
    }
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($rule in $rules) {
        if ($null -eq $rule) { continue }
        $rScope = "$(Get-AssessProp $rule 'scope')"
        if ($ScopeFilter -and $rScope -ne $ScopeFilter) { continue }
        $hasUnknown = $false
        $blockedFalse = $false
        foreach ($pred in @(Get-AssessProp $rule 'when')) {
            $res = Test-AssessConstraintPredicate -Predicate $pred -Facts $Facts
            if ($false -eq $res) { $blockedFalse = $true; break }
            if ($null -eq $res) { $hasUnknown = $true }
        }
        $outcome = if ($blockedFalse) { 'allowed' } elseif ($hasUnknown) { 'unresolved' } else { "$(Get-AssessProp $rule 'defaultOutcome')" }
        $resolutions = [string[]]@(Get-AssessProp $rule 'resolutions' | Where-Object { $_ } | ForEach-Object { "$_" })
        $out.Add([ordered]@{
            ruleId      = "$(Get-AssessProp $rule 'id')"
            scopeId     = $ScopeId
            class       = "$(Get-AssessProp $rule 'class')"
            outcome     = $outcome
            waivable    = [bool](Get-AssessProp $rule 'waivable')
            resolutions = $resolutions
        })
    }
    return $out.ToArray()
}

function Get-AssessSubscribedLicenseTier {
    # Derives highest license tier from C11 entra.subscribedSkus when intake omits licenseTier/licenseSku.
    param([object]$Entra)
    $skus = Get-AssessProp $Entra 'subscribedSkus'
    if ($null -eq $skus) { return 'unknown' }
    $tier = 'unknown'
    foreach ($entry in @(Get-AssessEntryList $skus)) {
        if (-not (Test-AssessNumber $entry.Value) -or [int]$entry.Value -le 0) { continue }
        $k = "$($entry.Key)".ToUpperInvariant()
        if ($k -match 'E7|FRONTIER') { return 'e7' }
        if ($k -match 'E5') { $tier = 'e5' }
        elseif ($tier -eq 'unknown' -and $k -match 'E3|F3|SPB|BUSINESS_PREMIUM') { $tier = 'floor' }
    }
    return $tier
}

function Get-AssessPresetLabel {
    param([string]$LicenseTier, [string]$InfraPosture)
    if ($LicenseTier -eq 'floor' -and $InfraPosture -eq 'near-zero') { return 'q1-pure-near-zero' }
    if ($LicenseTier -in @('e5', 'e7') -and $InfraPosture -eq 'near-zero') { return 'q2-e5-near-zero' }
    if ($LicenseTier -eq 'floor' -and $InfraPosture -eq 'enterprise') { return 'q3-cost-risk-inversion' }
    if ($LicenseTier -in @('e5', 'e7') -and $InfraPosture -eq 'enterprise') { return 'q4-full-enterprise-e5' }
    return 'unclassified'
}

function Get-AssessStringSha256 {
    param([string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    return ('sha256:' + ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant())
}

function ConvertTo-AvdJcsString {
    # RFC 8785 section 3.2.2 string escaping with zero Unicode NFC/NFD normalization.
    param([AllowEmptyString()][string]$Value)
    $sb = New-Object System.Text.StringBuilder
    $null = $sb.Append('"')
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        $code = [int][char]$ch
        switch ($code) {
            0x08 { $null = $sb.Append('\b'); break }
            0x09 { $null = $sb.Append('\t'); break }
            0x0A { $null = $sb.Append('\n'); break }
            0x0C { $null = $sb.Append('\f'); break }
            0x0D { $null = $sb.Append('\r'); break }
            0x22 { $null = $sb.Append('\"'); break }
            0x5C { $null = $sb.Append('\\'); break }
            default {
                if ([char]::IsHighSurrogate($ch)) {
                    if (($i + 1) -lt $Value.Length -and [char]::IsLowSurrogate($Value[$i + 1])) {
                        $null = $sb.Append($ch)
                        $null = $sb.Append($Value[$i + 1])
                        $i++
                    } else {
                        throw ("Lone UTF-16 high surrogate U+{0:X4} is invalid in RFC 8785 JCS." -f $code)
                    }
                } elseif ([char]::IsLowSurrogate($ch)) {
                    throw ("Lone UTF-16 low surrogate U+{0:X4} is invalid in RFC 8785 JCS." -f $code)
                } elseif ($code -lt 0x20) {
                    $null = $sb.Append('\u' + $code.ToString('x4', [System.Globalization.CultureInfo]::InvariantCulture))
                } else {
                    $null = $sb.Append($ch)
                }
            }
        }
    }
    $null = $sb.Append('"')
    return $sb.ToString()
}

function Format-AvdJcsNumber {
    # ECMAScript / RFC 8785 section 3.2.2 number serialization with 2^53-1 safe-integer guard.
    param([Parameter(Mandatory = $true)][object]$Value)
    if ($Value -is [bool]) { throw 'Boolean is not a JSON number.' }
    $maxSafeLong = [long]9007199254740991
    $ci = [System.Globalization.CultureInfo]::InvariantCulture
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte] -or $Value -is [sbyte] -or $Value -is [uint16] -or $Value -is [uint32]) {
        $lv = [long]$Value
        if ([Math]::Abs($lv) -gt $maxSafeLong) {
            throw "Integer $lv exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return $(if ($lv -eq 0) { '0' } else { $lv.ToString($ci) })
    }
    if ($Value -is [uint64]) {
        if ($Value -gt [uint64]9007199254740991) {
            throw "Integer $Value exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return $(if ($Value -eq 0) { '0' } else { $Value.ToString($ci) })
    }
    if ($Value -is [decimal]) {
        if ([Math]::Truncate($Value) -eq $Value -and [Math]::Abs($Value) -gt [decimal]9007199254740991) {
            throw "Integer $Value exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        $Value = [double]$Value
    }
    $dv = [double]$Value
    if ([double]::IsNaN($dv) -or [double]::IsInfinity($dv)) {
        throw "Non-finite float '$Value' is invalid in RFC 8785 JCS."
    }
    if ($dv -eq 0.0) { return '0' }
    if ([Math]::Truncate($dv) -eq $dv) {
        if ([Math]::Abs($dv) -gt [double]$maxSafeLong) {
            throw "Integer $dv exceeds RFC 8785 / JS safe integer range [-(2^53-1), +(2^53-1)]."
        }
        return ([long]$dv).ToString($ci)
    }
    $s = $dv.ToString('R', $ci)
    if ($s -match '^(-?)([0-9]+(?:\.[0-9]+)?)[Ee]([+-]?[0-9]+)\z') {
        $sign = $Matches[1]
        $mant = $Matches[2]
        $exp = [int]$Matches[3]
        if ($mant.Contains('.')) { $mant = $mant.TrimEnd('0').TrimEnd('.') }
        if ($exp -ge -6 -and $exp -lt 21) {
            $dotIdx = $mant.IndexOf('.')
            $digits = $mant.Replace('.', '')
            $dotPos = $(if ($dotIdx -ge 0) { $dotIdx } else { $digits.Length }) + $exp
            if ($dotPos -le 0) {
                return ($sign + '0.' + ('0' * (-$dotPos)) + $digits)
            }
            if ($dotPos -ge $digits.Length) {
                return ($sign + $digits + ('0' * ($dotPos - $digits.Length)))
            }
            return ($sign + $digits.Substring(0, $dotPos) + '.' + $digits.Substring($dotPos))
        }
        $expSign = if ($exp -ge 0) { '+' } else { '' }
        return ($sign + $mant + 'e' + $expSign + $exp.ToString($ci))
    }
    if ($s.Contains('.')) { $s = $s.TrimEnd('0').TrimEnd('.') }
    return $s
}

function ConvertTo-AvdJcsJson {
    <#
    .SYNOPSIS
        Serializes an object to canonical RFC 8785 (JCS) JSON on Windows PowerShell 5.1 and PowerShell 7+.
    .DESCRIPTION
        Sorts object keys by UTF-16 code-unit order ([StringComparer]::Ordinal) without Unicode NFC/NFD
        normalization, normalizes -0 to 0, enforces the 2^53-1 safe-integer guard, and rejects NaN/Infinity.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)][AllowNull()][object]$InputObject
    )
    if ($null -eq $InputObject) { return 'null' }
    if ($InputObject -is [bool]) { return $(if ($InputObject) { 'true' } else { 'false' }) }
    if ($InputObject -is [string]) { return (ConvertTo-AvdJcsString $InputObject) }
    if (Test-AssessNumber $InputObject) { return (Format-AvdJcsNumber $InputObject) }
    if ($InputObject -is [datetime]) {
        return (ConvertTo-AvdJcsString (Get-AssessDateText $InputObject "yyyy-MM-dd'T'HH:mm:ss'Z'"))
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $keys = New-Object 'System.Collections.Generic.List[string]'
        foreach ($k in $InputObject.Keys) { $keys.Add("$k") }
        $keys.Sort([System.StringComparer]::Ordinal)
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($k in $keys) {
            $parts.Add((ConvertTo-AvdJcsString $k) + ':' + (ConvertTo-AvdJcsJson $InputObject[$k]))
        }
        return ('{' + ($parts -join ',') + '}')
    }
    if ($InputObject -is [System.Collections.IEnumerable]) {
        $items = New-Object System.Collections.Generic.List[string]
        foreach ($item in $InputObject) {
            $items.Add((ConvertTo-AvdJcsJson $item))
        }
        return ('[' + ($items -join ',') + ']')
    }
    if ($InputObject -is [psobject]) {
        $props = @($InputObject.PSObject.Properties)
        $keys = New-Object 'System.Collections.Generic.List[string]'
        $byName = New-Object 'System.Collections.Generic.Dictionary[string, object]' ([System.StringComparer]::Ordinal)
        foreach ($p in $props) {
            $keys.Add($p.Name)
            $byName[$p.Name] = $p.Value
        }
        $keys.Sort([System.StringComparer]::Ordinal)
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($k in $keys) {
            $parts.Add((ConvertTo-AvdJcsString $k) + ':' + (ConvertTo-AvdJcsJson $byName[$k]))
        }
        return ('{' + ($parts -join ',') + '}')
    }
    throw "Unsupported type for RFC 8785 JCS serialization: $($InputObject.GetType().FullName)"
}

function Get-AvdJcsSortedItem {
    param([AllowEmptyCollection()][object[]]$Items)
    $arr = @($Items)
    if ($arr.Count -le 1) { return $arr }
    $pairs = New-Object 'System.Collections.Generic.List[object]'
    for ($i = 0; $i -lt $arr.Count; $i++) {
        $pairs.Add([pscustomobject]@{ Key = (ConvertTo-AvdJcsJson $arr[$i]); Val = $arr[$i] })
    }
    $cmp = [System.StringComparer]::Ordinal
    for ($i = 1; $i -lt $pairs.Count; $i++) {
        $cur = $pairs[$i]
        $j = $i - 1
        while ($j -ge 0 -and $cmp.Compare($pairs[$j].Key, $cur.Key) -gt 0) {
            $pairs[$j + 1] = $pairs[$j]
            $j--
        }
        $pairs[$j + 1] = $cur
    }
    $out = New-Object 'System.Collections.Generic.List[object]'
    foreach ($p in $pairs) { $out.Add($p.Val) }
    return $out.ToArray()
}

function Get-AvdScopedDesignAnalysis {
    <#
    .SYNOPSIS
        Evaluates three observable scopes (est-*, sub-*, hp-*), coverage-bounded EAR_E5, per-landing-zone
        FOR, flat constraints.yaml rule evaluations, and RFC 8785 assessmentScopeDigest (ADR 0061).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [object]$Intake,
        [object]$DesignConstraints,
        [object]$E5ControlState,
        [object]$StandingCost,
        [string]$EvaluationDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd'),
        [bool]$WarnUnmatchedScopes = $true
    )
    $estateId = "$(Get-AssessProp $Snapshot 'estate')"
    $entra = Get-AssessProp $Snapshot 'entra'
    $m365 = Get-AssessProp $Snapshot 'm365'
    $subs = @(Get-AssessProp $Snapshot 'subscriptions' | Where-Object { $null -ne $_ })
    $validScopeIds = Get-AssessSnapshotScopeSet -Snapshot $Snapshot
    if ($WarnUnmatchedScopes) {
        Test-AssessIntakeScope -Intake $Intake -ValidScopeIds $validScopeIds
    }

    $declByScope = @{}
    foreach ($decl in @(if ($null -ne $Intake) { Get-AssessProp $Intake 'scopeDeclarations' | Where-Object { $null -ne $_ } })) {
        $sid = "$(Get-AssessProp $decl 'scopeId')"
        if ($sid -and $validScopeIds.Contains($sid)) { $declByScope[$sid] = $decl }
    }

    $baseIsolation = if ($null -ne $Intake -and "$(Get-AssessProp $Intake 'isolationClass')") { "$(Get-AssessProp $Intake 'isolationClass')" } else { 'standard' }
    $baseAvailability = if ($null -ne $Intake -and "$(Get-AssessProp $Intake 'availabilityClass')") { "$(Get-AssessProp $Intake 'availabilityClass')" } else { $null }
    $baseLegacyAuth = if ($null -ne $Intake -and "$(Get-AssessProp $Intake 'legacyAuthRequired')") { "$(Get-AssessProp $Intake 'legacyAuthRequired')" } else { $null }
    $baseInfraPosture = if ($null -ne $Intake -and "$(Get-AssessProp $Intake 'infraPosture')") { "$(Get-AssessProp $Intake 'infraPosture')" } else { 'undecided' }
    $baseLicenseSku = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'licenseSku')" } else { '' }
    $baseLicenseTier = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'licenseTier')" } else { '' }
    if (-not $baseLicenseTier -or $baseLicenseTier -eq 'unknown') {
        $baseLicenseTier = switch ($baseLicenseSku) {
            'm365-e5' { 'e5' }
            'm365-e7' { 'e7' }
            { $_ -in @('m365-f1', 'm365-f3', 'm365-business-premium', 'm365-e3', 'windows-enterprise-or-vda', 'rds-cal-sa', 'per-user-access') } { 'floor' }
            default { Get-AssessSubscribedLicenseTier -Entra $entra }
        }
    }
    $hostAgents = @(if ($null -ne $Intake) { Get-AssessProp $Intake 'hostAgents' | Where-Object { $_ } | ForEach-Object { "$_" } })
    $identityLane = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'identityConstraints')" } else { '' }
    $subIds = @($subs | ForEach-Object { "$(Get-AssessProp $_ 'id')" } | Where-Object { $_ })
    $exemptE5 = Get-AssessExemptE5ControlSet -Intake $Intake -EstateId $estateId -SubIds $subIds -ValidScopeIds $validScopeIds

    $getScopeVal = {
        param([string]$ScopeId, [string]$Field, [string]$Fallback)
        if ($declByScope.ContainsKey($ScopeId)) {
            $v = "$(Get-AssessProp $declByScope[$ScopeId] $Field)"
            if ($v) { return $v }
        }
        return $Fallback
    }

    $scopes = New-Object System.Collections.Generic.List[object]
    $subScopes = New-Object System.Collections.Generic.List[object]
    $hpScopes = New-Object System.Collections.Generic.List[object]
    $isoByScope = @{}
    $isoByScope[$estateId] = $baseIsolation
    $subPresetSet = New-Object System.Collections.Generic.List[string]
    $anyProvisional = $false
    $constraintResults = New-Object System.Collections.Generic.List[object]

    $estTier = & $getScopeVal $estateId 'licenseTier' $baseLicenseTier
    $estSku = & $getScopeVal $estateId 'licenseSku' $baseLicenseSku
    $estIso = & $getScopeVal $estateId 'isolationClass' $baseIsolation

    # Per-subscription landing zone scopes (FOR computed strictly per sub-*).
    foreach ($sub in $subs) {
        $subId = "$(Get-AssessProp $sub 'id')"
        if (-not $subId) { continue }
        $subIso = & $getScopeVal $subId 'isolationClass' $baseIsolation
        $subAvail = & $getScopeVal $subId 'availabilityClass' $baseAvailability
        $subPosture = & $getScopeVal $subId 'infraPosture' $baseInfraPosture
        $subTier = & $getScopeVal $subId 'licenseTier' $estTier
        $isoByScope[$subId] = $subIso
        $subPreset = Get-AssessPresetLabel -LicenseTier $subTier -InfraPosture $subPosture
        if ($subPreset -ne 'unclassified' -and -not $subPresetSet.Contains($subPreset)) {
            $subPresetSet.Add($subPreset)
        }

        $subObj = [ordered]@{
            scopeId        = $subId
            scopeKind      = 'sub'
            presetLabel    = $subPreset
            isolationClass = $subIso
        }
        if ($subAvail) { $subObj.availabilityClass = $subAvail }

        $subStanding = 0.0
        $subHasTelemetry = $false
        $subHostCount = 0
        foreach ($hp in @(Get-AssessProp $sub 'hostPools' | Where-Object { $null -ne $_ })) {
            $ht = Get-AssessProp (Get-AssessProp $hp 'sessionHosts') 'total'
            if (Test-AssessNumber $ht) { $subHostCount += [int]$ht }
        }
        $subStorage = @(Get-AssessProp $sub 'storageAccounts' | Where-Object { $null -ne $_ })
        $subDef = Get-AssessProp $sub 'defenderPlans'
        $subNet = Get-AssessProp $sub 'network'
        $subLa = Get-AssessProp $sub 'logAnalytics'
        if ($null -ne $subDef -or $null -ne $subNet -or $subStorage.Count -gt 0 -or $null -ne $subLa) {
            $subHasTelemetry = $true
        }
        if ($null -ne $subDef) {
            foreach ($entry in @(Get-AssessEntryList $subDef)) {
                if ("$($entry.Value)" -ieq 'Standard') {
                    if ($entry.Key -ieq 'VirtualMachines') { $subStanding += (15.00 * [Math]::Max(1, $subHostCount)) }
                    else { $subStanding += (10.00 * [Math]::Max(1, $subStorage.Count)) }
                }
            }
        }
        $peNet = 0
        if ($null -ne $subNet) {
            $peRaw = Get-AssessProp $subNet 'privateEndpoints'
            if (Test-AssessNumber $peRaw) { $peNet = [int]$peRaw }
            elseif ($null -ne $peRaw) {
                foreach ($entry in @(Get-AssessEntryList $peRaw)) {
                    if (Test-AssessNumber $entry.Value) { $peNet += [int]$entry.Value }
                }
            }
            $bastion = Get-AssessProp $subNet 'bastionHosts'
            if ((Test-AssessNumber $bastion) -and [int]$bastion -gt 0) { $subStanding += (138.70 * [int]$bastion) }
            $dr = Get-AssessProp $subNet 'defaultRoutes'
            if ($null -ne $dr -and -not (Test-AssessNumber $dr)) {
                foreach ($entry in @(Get-AssessEntryList $dr)) {
                    if ($entry.Key -ieq 'VirtualAppliance' -and (Test-AssessNumber $entry.Value) -and [int]$entry.Value -gt 0) {
                        $subStanding += 912.50
                    }
                }
            }
        }
        $peStore = @($subStorage | Where-Object { $true -eq (Get-AssessProp $_ 'privateEndpoint') }).Count
        $subPe = [Math]::Max($peNet, $peStore)
        if ($subPe -gt 0) { $subStanding += (7.30 * $subPe) }

        $idleUsd = if ($subHasTelemetry) { [Math]::Round($subStanding, 2) } else { $null }
        $forRatio = $null
        if ($null -ne $StandingCost) {
            $scS = Get-AssessProp $StandingCost 'standingMonthlyUsd'
            $scA = Get-AssessProp $StandingCost 'activeMonthlyUsd'
            $scI = Get-AssessProp $StandingCost 'idleMonthlyUsd'
            if (Test-AssessNumber $scI) { $idleUsd = [Math]::Round([double]$scI, 2) }
            if ((Test-AssessNumber $scS) -and (Test-AssessNumber $scA)) {
                $tot = [double]$scS + [double]$scA
                $forRatio = if ($tot -gt 0) { [Math]::Round([double]$scS / $tot, 4) } else { 0.0 }
            }
        } elseif ($null -ne $idleUsd -and $idleUsd -eq 0.0) {
            $forRatio = 0.0
        }
        if ($null -ne $forRatio) {
            if ($forRatio -lt 0.0) { $forRatio = 0.0 }
            if ($forRatio -gt 1.0) { $forRatio = 1.0 }
        }
        if ($subPosture -eq 'near-zero' -or $subHasTelemetry -or $null -ne $StandingCost) {
            $subObj.fixedOverheadRatio = [ordered]@{
                ratio          = $forRatio
                idleMonthlyUsd = $idleUsd
                standing       = 'prior'
            }
        }
        $subScopes.Add($subObj)

        # Host pool scopes under this subscription
        foreach ($hp in @(Get-AssessProp $sub 'hostPools' | Where-Object { $null -ne $_ })) {
            $hpId = "$(Get-AssessProp $hp 'id')"
            if (-not $hpId) { continue }
            $hpIso = & $getScopeVal $hpId 'isolationClass' $subIso
            $hpAvail = & $getScopeVal $hpId 'availabilityClass' $subAvail
            $hpLegacy = & $getScopeVal $hpId 'legacyAuthRequired' $baseLegacyAuth
            $hpSku = & $getScopeVal $hpId 'licenseSku' $estSku
            $isoByScope[$hpId] = $hpIso

            $hpObj = [ordered]@{
                scopeId        = $hpId
                scopeKind      = 'hp'
                isolationClass = $hpIso
            }
            if ($hpAvail) { $hpObj.availabilityClass = $hpAvail }
            $hpScopes.Add($hpObj)

            if ($null -ne $DesignConstraints) {
                $hpSh = Get-AssessProp $hp 'sessionHosts'
                $gpuHosts = Get-AssessProp $hpSh 'gpuHosts'
                $gpuVendor = if ((Test-AssessNumber $gpuHosts) -and [int]$gpuHosts -gt 0) { 'nvidia' } else { 'none' }
                $hpFacts = @{
                    hostPlacement        = "$(Get-AssessProp $hp 'hostPlacement')"
                    poolType             = "$(Get-AssessProp $hp 'type')".ToLowerInvariant()
                    maxSessionLimit      = Get-AssessProp $hp 'maxSessionLimit'
                    gpuVendor            = $gpuVendor
                    identityLane         = $identityLane
                    legacyAuthRequired   = $hpLegacy
                    licenseSku           = $hpSku
                    desktopOfficeDeployed = if ($null -ne $m365 -and $null -ne (Get-AssessProp $m365 'm365AppsSharedComputerActivation')) { [bool](Get-AssessProp $m365 'm365AppsSharedComputerActivation') } else { $null }
                    hostAgent            = if ($hostAgents -contains 'sse-ztna-client') { 'sse-ztna-client' } elseif ($hostAgents.Count -gt 0) { $hostAgents[0] } else { $null }
                }
                if (-not $hpFacts.hostPlacement) { $hpFacts.hostPlacement = $null }
                if (-not $hpFacts.identityLane) { $hpFacts.identityLane = $null }
                if (-not $hpFacts.licenseSku) { $hpFacts.licenseSku = $null }
                if (-not $hpFacts.legacyAuthRequired) { $hpFacts.legacyAuthRequired = $null }
                foreach ($cr in @(Invoke-AvdConstraintTable -ConstraintRules $DesignConstraints -Facts $hpFacts -ScopeId $hpId -ScopeFilter 'hp')) {
                    $constraintResults.Add($cr)
                }
            }
        }

        if ($null -ne $DesignConstraints) {
            $laSent = if ($null -ne $subLa) { Get-AssessProp $subLa 'sentinelEnabled' } else { $null }
            $laLake = if ($null -ne $subLa) { Get-AssessProp $subLa 'sentinelDataLakeAttached' } else { $null }
            $laUc = if ($null -ne $subLa) { Get-AssessProp $subLa 'uncappedWorkspaces' } else { $null }
            $misuse = ($true -eq $laLake) -or ($false -eq $laSent -and $subTier -in @('e5', 'e7') -and (Test-AssessNumber $laUc) -and [int]$laUc -gt 0)
            $subFacts = @{
                isolationClass              = $subIso
                licenseTier                 = $subTier
                infraPosture                = $subPosture
                availabilityClass           = $subAvail
                cloudOnlyServiceEnabled     = if ($true -eq $laLake) { $true } else { $null }
                sentinelGrantMisuseDetected = if ($null -ne $subLa) { [bool]$misuse } else { $null }
            }
            foreach ($cr in @(Invoke-AvdConstraintTable -ConstraintRules $DesignConstraints -Facts $subFacts -ScopeId $subId -ScopeFilter 'sub')) {
                $constraintResults.Add($cr)
            }
        }
    }

    # Tenant / Identity scope (est-*) with coverage-bounded EAR_E5
    $estPreset = if ($subPresetSet.Count -gt 1) { 'mixed' } elseif ($subPresetSet.Count -eq 1) { $subPresetSet[0] } else { Get-AssessPresetLabel -LicenseTier $estTier -InfraPosture $baseInfraPosture }
    $estObj = [ordered]@{
        scopeId        = $estateId
        scopeKind      = 'est'
        presetLabel    = $estPreset
        isolationClass = $estIso
    }
    if ($estTier -in @('e5', 'e7')) {
        $controls = @(
            @{ id = 'entra-p2-risk-ca'; plane = 'entra'; substituteCategory = $null }
            @{ id = 'entra-p2-pim'; plane = 'entra'; substituteCategory = 'identity-governance' }
            @{ id = 'mde-p2-vdi'; plane = 'intune'; substituteCategory = 'edr' }
            @{ id = 'mdca-mde-integration'; plane = 'm365'; substituteCategory = $null }
            @{ id = 'purview-dlp-dspm-ai'; plane = 'm365'; substituteCategory = 'dlp' }
            @{ id = 'security-copilot-governance'; plane = 'm365'; substituteCategory = $null }
            @{ id = 'sentinel-e5-data-grant'; plane = 'azure'; substituteCategory = 'siem' }
        )
        if ($estTier -eq 'e7') {
            $controls += @(
                @{ id = 'm365-copilot-sam'; plane = 'm365'; substituteCategory = $null }
                @{ id = 'entra-suite-id-governance'; plane = 'entra'; substituteCategory = 'identity-governance' }
                @{ id = 'agent-365-governance'; plane = 'm365'; substituteCategory = $null }
            )
        }
        $observed = 0; $active = 0; $notApplicable = 0
        $explicitSent = Get-AssessStep $E5ControlState 'sentinel-e5-data-grant'
        foreach ($ctrl in $controls) {
            if ($exemptE5.Contains($ctrl.id)) { $notApplicable++; continue }
            if ($ctrl.id -eq 'sentinel-e5-data-grant' -and $baseInfraPosture -eq 'near-zero' -and -not $explicitSent.Found) { $notApplicable++; continue }
            if ($ctrl.plane -eq 'm365' -and "$(Get-AssessProp $Intake 'm365PlaneScope')" -eq 'not-used') { $notApplicable++; continue }
            $override = Get-AssessStep $E5ControlState $ctrl.id
            if ($override.Found -and $override.Value -is [bool]) {
                $observed++
                if ($override.Value) { $active++ }
            }
        }
        $applicable = $controls.Count - $notApplicable
        $coverage = if ($applicable -gt 0) { [Math]::Round($observed / [double]$applicable, 3) } else { $null }
        $score = if ($applicable -gt 0 -and $observed -gt 0) { [Math]::Round($active / [double]$applicable, 3) } else { $null }
        $insufficient = ($applicable -lt 4)
        $isProv = ($null -ne $coverage -and $coverage -lt 0.70)
        if ($isProv) { $anyProvisional = $true }
        $estObj.earE5 = [ordered]@{
            score         = $score
            coverage      = $coverage
            active        = [int]$active
            applicable    = [int]$applicable
            notApplicable = [int]$notApplicable
            insufficient  = [bool]$insufficient
            provisional   = [bool]$isProv
            standing      = 'prior'
        }
    }
    $scopes.Add($estObj)
    foreach ($s in $subScopes) { $scopes.Add($s) }
    foreach ($h in $hpScopes) { $scopes.Add($h) }

    if ($null -ne $DesignConstraints) {
        $userLicense = if ($null -ne $Intake) { "$(Get-AssessProp $Intake 'userLicense')" } else { '' }
        $hasAddon = ($userLicense -in @('rds-cal', 'per-user-access'))
        $estFacts = @{
            licenseSku            = if ($estSku) { $estSku } else { $null }
            hasWindowsClientAddOn = if ($estSku -eq 'm365-f1') { [bool]$hasAddon } else { $false }
        }
        foreach ($cr in @(Invoke-AvdConstraintTable -ConstraintRules $DesignConstraints -Facts $estFacts -ScopeId $estateId -ScopeFilter 'est')) {
            $constraintResults.Add($cr)
        }

        # Cross-scope isolationEdges integrity check
        $edges = @(Get-AssessProp $Snapshot 'isolationEdges' | Where-Object { $null -ne $_ })
        $sharedByCleanroom = @{}
        foreach ($edge in $edges) {
            $a = "$(Get-AssessProp $edge 'scopeId')"
            $b = "$(Get-AssessProp $edge 'sharedWithScopeId')"
            $aIso = if ($isoByScope.ContainsKey($a)) { $isoByScope[$a] } else { 'standard' }
            $bIso = if ($isoByScope.ContainsKey($b)) { $isoByScope[$b] } else { 'standard' }
            if ($aIso -eq 'cleanroom' -and $bIso -ne 'cleanroom') { $sharedByCleanroom[$a] = $true }
            if ($bIso -eq 'cleanroom' -and $aIso -ne 'cleanroom') { $sharedByCleanroom[$b] = $true }
        }
        foreach ($sid in @($isoByScope.Keys | Sort-Object)) {
            if ($isoByScope[$sid] -eq 'cleanroom' -and $sid -ne $estateId) {
                $xFacts = @{
                    isolationClass             = 'cleanroom'
                    sharesBoundaryWithStandard = [bool]$sharedByCleanroom.ContainsKey($sid)
                }
                foreach ($cr in @(Invoke-AvdConstraintTable -ConstraintRules $DesignConstraints -Facts $xFacts -ScopeId $sid -ScopeFilter 'cross-scope')) {
                    $constraintResults.Add($cr)
                }
            }
        }
    }

    # Deterministic RFC 8785 JCS assessmentScopeDigest over sorted resolved scope vectors + active unexpired waivers.
    $fpScopes = @($scopes | ForEach-Object {
        $item = [ordered]@{
            scopeId        = $_.scopeId
            scopeKind      = $_.scopeKind
            presetLabel    = if ($_.Contains('presetLabel')) { $_.presetLabel } else { '' }
            isolationClass = if ($_.Contains('isolationClass')) { $_.isolationClass } else { '' }
        }
        if ($_.Contains('availabilityClass') -and $_.availabilityClass) {
            $item.availabilityClass = $_.availabilityClass
        } else {
            $item.availabilityClass = ''
        }
        $item
    })
    $fpScopes = @(Get-AvdJcsSortedItem -Items $fpScopes)

    $fpWaivers = @(if ($null -ne $Intake) {
        Get-AssessProp $Intake 'waivers' | Where-Object { $null -ne $_ } | Where-Object {
            Test-AssessSingleWaiverActive -Waiver $_ -EvaluationDate $EvaluationDate -ValidScopeIds $validScopeIds
        } | ForEach-Object {
            [ordered]@{
                checkId      = "$(Get-AssessProp $_ 'checkId')"
                scopeId      = "$(Get-AssessProp $_ 'scopeId')"
                reasonCode   = "$(Get-AssessProp $_ 'reasonCode')"
                evidenceHash = "$(Get-AssessProp $_ 'evidenceHash')"
            }
        }
    })
    $fpWaivers = @(Get-AvdJcsSortedItem -Items $fpWaivers)
    $fpPayload = ConvertTo-AvdJcsJson ([ordered]@{ scopes = @($fpScopes); waivers = @($fpWaivers) })
    $scopeDigest = Get-AssessStringSha256 -Text $fpPayload

    return [ordered]@{
        designScopes          = $scopes.ToArray()
        constraintResults     = $constraintResults.ToArray()
        assessmentScopeDigest = $scopeDigest
        provisional           = [bool]$anyProvisional
    }
}

function Get-AvdAssessment {
    <#
    .SYNOPSIS
        One C21 assessment report (avd-assessment/v2): every method check run over the snapshot and the
        optional intake, the pillar scores and the decisions' readiness.
    .DESCRIPTION
        Refuses to build a report that would carry anything but pseudonyms, fact IDs and outcomes: a
        subject without a pseudonym, or a method whose register version differs from the register given.
        Only builds data; the caller writes it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Method,
        [Parameter(Mandatory = $true)][string]$MethodCommit,
        [Parameter(Mandatory = $true)][string]$MethodSha256,
        [Parameter(Mandatory = $true)][object]$Register,
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [Parameter(Mandatory = $true)][string]$SnapshotSha256,
        [object]$Intake,
        [string]$IntakeSha256,
        [object]$DesignConstraints,
        [object]$E5ControlState,
        [object]$StandingCost,
        [Parameter(Mandatory = $true)][string]$ProducerName,
        [Parameter(Mandatory = $true)][string]$ProducerVersion,
        [string]$GeneratedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    )
    if ("$(Get-AssessProp $Method 'schema')" -ne 'avd-assess-method/v1') { throw "The method isn't avd-assess-method/v1." }
    if ([int](Get-AssessProp $Method 'factRegister') -ne [int](Get-AssessProp $Register 'version')) {
        throw "The method cites fact register v$(Get-AssessProp $Method 'factRegister'); the register given is v$(Get-AssessProp $Register 'version'). Re-pin assess/ and contracts/ together."
    }
    $estate = "$(Get-AssessProp $Snapshot 'estate')"
    if ($estate -cnotmatch '^est-[0-9a-f]{8}\z') { throw 'The snapshot has no estate pseudonym.' }
    $factsUtc = Get-AssessDateText (Get-AssessProp $Snapshot 'generatedUtc') "yyyy-MM-dd'T'HH:mm:ss'Z'"
    if ($factsUtc -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z') { throw 'The snapshot has no generatedUtc in UTC (yyyy-MM-ddTHH:mm:ssZ).' }
    $answeredOn = if ($null -ne $Intake) { Get-AssessDateText (Get-AssessProp $Intake 'answeredOn') 'yyyy-MM-dd' } else { $null }
    if ($null -ne $Intake -and $answeredOn -cnotmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}\z') { throw 'The intake has no answeredOn date (yyyy-MM-dd).' }
    if ($null -ne $Intake -and -not $IntakeSha256) { throw 'An intake needs its SHA-256.' }
    if ($null -ne $Intake -and "$(Get-AssessProp $Intake 'estate')" -ne $estate) { throw "The intake is for another estate than the snapshot ($estate)." }

    $evalDate = $GeneratedUtc.Substring(0, 10)
    $validScopeIds = Get-AssessSnapshotScopeSet -Snapshot $Snapshot
    Test-AssessIntakeScope -Intake $Intake -ValidScopeIds $validScopeIds
    $results = @(foreach ($c in @(Get-AssessProp $Method 'checks')) { Invoke-AvdAssessCheck -Check $c -Snapshot $Snapshot -Intake $Intake -Register $Register -EvaluationDate $evalDate })
    foreach ($r in $results) {
        foreach ($s in $r.subjects) {
            if ("$($s.id)" -cnotmatch $script:SubjectId) { throw "Refusing the report: a subject of $($r.check) has no pseudonym. Report the check ID, never the value." }
        }
    }
    $inputs = [ordered]@{ facts = [ordered]@{ generatedUtc = $factsUtc; sha256 = $SnapshotSha256.ToLowerInvariant() } }
    $inputs.intake = if ($null -ne $Intake) { [ordered]@{ answeredOn = $answeredOn; sha256 = $IntakeSha256.ToLowerInvariant() } } else { $null }

    $report = [ordered]@{
        schema       = 'avd-assessment/v2'
        estate       = $estate
        generatedUtc = $GeneratedUtc
        producer     = [ordered]@{ name = $ProducerName; version = $ProducerVersion }
        method       = [ordered]@{
            version      = [int](Get-AssessProp $Method 'version')
            commit       = $MethodCommit.ToLowerInvariant()
            sha256       = $MethodSha256.ToLowerInvariant()
            factRegister = [int](Get-AssessProp $Method 'factRegister')
        }
        inputs       = $inputs
        results      = $results
        pillars      = @(Get-AvdAssessScore -Method $Method -Result $results)
        planes       = Get-AvdAssessPlaneScore -Method $Method -Result $results
        decisions    = @(Get-AvdAssessDecision -Method $Method -Snapshot $Snapshot -Intake $Intake -Register $Register)
    }
    $hasDesignTrackInput = (
        $null -ne $E5ControlState -or
        $null -ne $StandingCost -or
        ($null -ne $Intake -and (
            $null -ne (Get-AssessProp $Intake 'licenseTier') -or
            $null -ne (Get-AssessProp $Intake 'licenseSku') -or
            $null -ne (Get-AssessProp $Intake 'infraPosture') -or
            $null -ne (Get-AssessProp $Intake 'thirdPartySubstitutes') -or
            $null -ne (Get-AssessProp $Intake 'controlSubstitutes') -or
            $null -ne (Get-AssessProp $Intake 'useCases') -or
            $null -ne (Get-AssessProp $Intake 'isolationClass') -or
            $null -ne (Get-AssessProp $Intake 'availabilityClass') -or
            $null -ne (Get-AssessProp $Intake 'legacyAuthRequired') -or
            $null -ne (Get-AssessProp $Intake 'scopeDeclarations') -or
            $null -ne (Get-AssessProp $Intake 'waivers')
        ))
    )
    if ($hasDesignTrackInput) {
        $report.designTrack = Get-AvdDesignTrack -Snapshot $Snapshot -Intake $Intake -E5ControlState $E5ControlState -StandingCost $StandingCost
        $scoped = Get-AvdScopedDesignAnalysis -Snapshot $Snapshot -Intake $Intake -DesignConstraints $DesignConstraints -E5ControlState $E5ControlState -StandingCost $StandingCost -EvaluationDate $evalDate -WarnUnmatchedScopes $false
        $report.designScopes = $scoped.designScopes
        $report.assessmentScopeDigest = $scoped.assessmentScopeDigest
        $report.provisional = $scoped.provisional
        if ($null -ne $DesignConstraints) {
            $report.constraintResults = $scoped.constraintResults
        }
    }
    $interrogation = if ($null -ne $Intake) { Get-AssessProp $Intake 'interrogation' } else { $null }
    if ($null -ne $interrogation) {
        $report.interrogation = [ordered]@{
            ruleSetSha256     = "$(Get-AssessProp $interrogation 'ruleSetSha256')"
            designFingerprint = "$(Get-AssessProp $interrogation 'designFingerprint')"
            status            = "$(Get-AssessProp $interrogation 'status')"
            costGuardOutcome  = "$(Get-AssessProp $interrogation 'costGuardOutcome')"
        }
    }
    return $report
}

function Test-AssessOptionalEqual {
    # Compares two nullable scalar/numeric values cleanly under StrictMode.
    param($Left, $Right, [switch]$AsNumber)
    if ($null -eq $Left -and $null -eq $Right) { return $true }
    if ($null -eq $Left -or $null -eq $Right) { return $false }
    if ($AsNumber) { return ([double]$Left -eq [double]$Right) }
    return ("$Left" -eq "$Right")
}

function Compare-AvdAssessment {
    <#
    .SYNOPSIS
        Compares two C21 assessment reports (avd-assessment/v1) for H1.3 / H1.4 score parity across
        method metadata, pillar scores/coverage, plane coverage/scores, and per-check outcomes.
    .DESCRIPTION
        Pure function over two parsed C21 reports; no file I/O or network calls. Returns an ordered
        summary with `parity` ($true only when method, pillars, planes, and every check outcome match)
        and `divergentCheckIds` listing every check ID whose outcome or scope diverged.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Reference,
        [Parameter(Mandatory = $true)][object]$Candidate
    )
    foreach ($pair in @(@('Reference', $Reference), @('Candidate', $Candidate))) {
        if ("$(Get-AssessProp $pair[1] 'schema')" -notin @('avd-assessment/v1', 'avd-assessment/v2')) {
            throw "$($pair[0]) report isn't avd-assessment/v1 or avd-assessment/v2."
        }
    }

    $methodDiffs = New-Object System.Collections.Generic.List[object]
    $refMethod = Get-AssessProp $Reference 'method'
    $candMethod = Get-AssessProp $Candidate 'method'
    foreach ($mf in @('version', 'commit', 'sha256', 'factRegister')) {
        $rv = Get-AssessProp $refMethod $mf
        $cv = Get-AssessProp $candMethod $mf
        if (-not (Test-AssessOptionalEqual $rv $cv)) {
            $methodDiffs.Add([ordered]@{ field = $mf; reference = $rv; candidate = $cv })
        }
    }

    $refPillars = @{}
    foreach ($p in @(Get-AssessProp $Reference 'pillars')) { $refPillars["$(Get-AssessProp $p 'pillar')"] = $p }
    $candPillars = @{}
    foreach ($p in @(Get-AssessProp $Candidate 'pillars')) { $candPillars["$(Get-AssessProp $p 'pillar')"] = $p }
    $allPillars = @(@($refPillars.Keys) + @($candPillars.Keys) | Where-Object { $_ } | Sort-Object -Unique)
    $pillarDiffs = New-Object System.Collections.Generic.List[object]
    foreach ($pk in $allPillars) {
        $rp = if ($refPillars.ContainsKey($pk)) { $refPillars[$pk] } else { $null }
        $cp = if ($candPillars.ContainsKey($pk)) { $candPillars[$pk] } else { $null }
        $rScore = if ($null -ne $rp) { Get-AssessProp $rp 'score' } else { $null }
        $cScore = if ($null -ne $cp) { Get-AssessProp $cp 'score' } else { $null }
        $rCov = if ($null -ne $rp) { Get-AssessProp $rp 'coverage' } else { $null }
        $cCov = if ($null -ne $cp) { Get-AssessProp $cp 'coverage' } else { $null }
        $rChecks = if ($null -ne $rp) { Get-AssessProp $rp 'checks' } else { $null }
        $cChecks = if ($null -ne $cp) { Get-AssessProp $cp 'checks' } else { $null }
        $rAssessed = if ($null -ne $rp) { Get-AssessProp $rp 'assessed' } else { $null }
        $cAssessed = if ($null -ne $cp) { Get-AssessProp $cp 'assessed' } else { $null }
        $rNa = if ($null -ne $rp -and $null -ne (Get-AssessProp $rp 'notApplicable')) { [int](Get-AssessProp $rp 'notApplicable') } else { 0 }
        $cNa = if ($null -ne $cp -and $null -ne (Get-AssessProp $cp 'notApplicable')) { [int](Get-AssessProp $cp 'notApplicable') } else { 0 }
        $same = ($null -ne $rp) -and ($null -ne $cp) -and
            (Test-AssessOptionalEqual $rScore $cScore -AsNumber) -and
            (Test-AssessOptionalEqual $rCov $cCov -AsNumber) -and
            (Test-AssessOptionalEqual $rChecks $cChecks -AsNumber) -and
            (Test-AssessOptionalEqual $rAssessed $cAssessed -AsNumber) -and
            ($rNa -eq $cNa)
        if (-not $same) {
            $delta = if ($null -ne $rScore -and $null -ne $cScore) { [Math]::Round([double]$cScore - [double]$rScore, 3) } else { $null }
            $pillarDiffs.Add([ordered]@{
                pillar             = $pk
                referenceScore     = $rScore
                candidateScore     = $cScore
                deltaScore         = $delta
                referenceCoverage  = $rCov
                candidateCoverage  = $cCov
                referenceAssessed  = $rAssessed
                candidateAssessed  = $cAssessed
                referenceChecks    = $rChecks
                candidateChecks    = $cChecks
            })
        }
    }

    $refPlanes = Get-AssessProp $Reference 'planes'
    $candPlanes = Get-AssessProp $Candidate 'planes'
    $planeKeys = New-Object System.Collections.Generic.List[string]
    foreach ($pn in @('azure', 'entra', 'intune', 'm365', 'power-platform')) { $planeKeys.Add($pn) }
    foreach ($obj in @($refPlanes, $candPlanes)) {
        if ($null -eq $obj) { continue }
        $names = if ($obj -is [System.Collections.IDictionary]) { @($obj.Keys) } else { @($obj.PSObject.Properties | ForEach-Object { $_.Name }) }
        foreach ($n in $names) { if ($planeKeys -notcontains "$n") { $planeKeys.Add("$n") } }
    }
    $planeDiffs = New-Object System.Collections.Generic.List[object]
    foreach ($pn in $planeKeys) {
        $rp = Get-AssessProp $refPlanes $pn
        $cp = Get-AssessProp $candPlanes $pn
        if ($null -eq $rp -and $null -eq $cp) { continue }
        $rScore = if ($null -ne $rp) { Get-AssessProp $rp 'score' } else { $null }
        $cScore = if ($null -ne $cp) { Get-AssessProp $cp 'score' } else { $null }
        $rCov = if ($null -ne $rp) { Get-AssessProp $rp 'coverage' } else { $null }
        $cCov = if ($null -ne $cp) { Get-AssessProp $cp 'coverage' } else { $null }
        $countMatch = ($null -ne $rp) -and ($null -ne $cp)
        if ($countMatch) {
            foreach ($cf in @('pass', 'warn', 'gap', 'unknown', 'notApplicable')) {
                $rv = if ($null -ne (Get-AssessProp $rp $cf)) { [int](Get-AssessProp $rp $cf) } else { 0 }
                $cv = if ($null -ne (Get-AssessProp $cp $cf)) { [int](Get-AssessProp $cp $cf) } else { 0 }
                if ($rv -ne $cv) { $countMatch = $false; break }
            }
        }
        $same = $countMatch -and
            (Test-AssessOptionalEqual $rScore $cScore -AsNumber) -and
            (Test-AssessOptionalEqual $rCov $cCov -AsNumber)
        if (-not $same) {
            $planeDiffs.Add([ordered]@{
                plane             = $pn
                referenceScore    = $rScore
                candidateScore    = $cScore
                referenceCoverage = $rCov
                candidateCoverage = $cCov
                referenceCounts   = if ($null -ne $rp) { [ordered]@{ pass = (Get-AssessProp $rp 'pass'); warn = (Get-AssessProp $rp 'warn'); gap = (Get-AssessProp $rp 'gap'); unknown = (Get-AssessProp $rp 'unknown') } } else { $null }
                candidateCounts   = if ($null -ne $cp) { [ordered]@{ pass = (Get-AssessProp $cp 'pass'); warn = (Get-AssessProp $cp 'warn'); gap = (Get-AssessProp $cp 'gap'); unknown = (Get-AssessProp $cp 'unknown') } } else { $null }
            })
        }
    }

    $refResults = @{}
    foreach ($r in @(Get-AssessProp $Reference 'results')) { $refResults["$(Get-AssessProp $r 'check')"] = $r }
    $candResults = @{}
    foreach ($r in @(Get-AssessProp $Candidate 'results')) { $candResults["$(Get-AssessProp $r 'check')"] = $r }
    $allChecks = @(@($refResults.Keys) + @($candResults.Keys) | Where-Object { $_ } | Sort-Object -Unique)
    $checkDiffs = New-Object System.Collections.Generic.List[object]
    $divergentIds = New-Object System.Collections.Generic.List[string]
    foreach ($cid in $allChecks) {
        $rr = if ($refResults.ContainsKey($cid)) { $refResults[$cid] } else { $null }
        $cr = if ($candResults.ContainsKey($cid)) { $candResults[$cid] } else { $null }
        $ro = if ($null -ne $rr) { "$(Get-AssessProp $rr 'outcome')" } else { '<missing>' }
        $co = if ($null -ne $cr) { "$(Get-AssessProp $cr 'outcome')" } else { '<missing>' }
        $rp = if ($null -ne $rr) { "$(Get-AssessProp $rr 'plane')" } else { '' }
        $cp = if ($null -ne $cr) { "$(Get-AssessProp $cr 'plane')" } else { '' }
        $rReason = if ($null -ne $rr) { "$(Get-AssessProp $rr 'reason')" } else { '' }
        $cReason = if ($null -ne $cr) { "$(Get-AssessProp $cr 'reason')" } else { '' }
        if ($ro -ne $co -or $rp -ne $cp -or $rReason -ne $cReason) {
            $divergentIds.Add($cid)
            $checkDiffs.Add([ordered]@{
                check            = $cid
                plane            = if ($rp) { $rp } else { $cp }
                referenceOutcome = $ro
                candidateOutcome = $co
                referenceReason  = $rReason
                candidateReason  = $cReason
            })
        }
    }

    $parity = ($methodDiffs.Count -eq 0 -and $pillarDiffs.Count -eq 0 -and $planeDiffs.Count -eq 0 -and $checkDiffs.Count -eq 0)
    return [ordered]@{
        schema            = 'avd-assessment-parity/v1'
        parity            = $parity
        methodMatch       = ($methodDiffs.Count -eq 0)
        methodDiffs       = $methodDiffs.ToArray()
        pillarDiffs       = $pillarDiffs.ToArray()
        planeDiffs        = $planeDiffs.ToArray()
        checkDiffs        = $checkDiffs.ToArray()
        divergentCheckIds = $divergentIds.ToArray()
        summary           = [ordered]@{
            referenceEstate = "$(Get-AssessProp $Reference 'estate')"
            candidateEstate = "$(Get-AssessProp $Candidate 'estate')"
            referenceChecks = $refResults.Count
            candidateChecks = $candResults.Count
            divergentChecks = $checkDiffs.Count
            divergentPillars = $pillarDiffs.Count
            divergentPlanes  = $planeDiffs.Count
        }
    }
}

Export-ModuleMember -Function Invoke-AvdAssessCheck, Get-AvdAssessScore, Get-AvdAssessPlaneScore, Get-AvdAssessDecision, Get-AvdDesignTrack, Invoke-AvdConstraintTable, Get-AvdScopedDesignAnalysis, Get-AvdAssessment, Compare-AvdAssessment, ConvertTo-AvdJcsJson
