<#
    Offline, presence-only C37 CAF binding validation and direct resource tag compliance evaluator
    for avd_current_state_facts.ps1 (ADR 0067 Phase 3, contract C11 /governance).

    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    Pure offline evaluation over local C37 bindings (avd-caf-binding/v1) and collected subscription
    datasets. Evaluates DIRECT resource tags only (ref:avd-tagging#tags-only-direct; never inherited
    resource-group tags) and emits only integer counts and compliance percentage -- never raw tag keys,
    tag values, or C37 file paths. Windows PowerShell 5.1 and PowerShell 7.
#>

Set-StrictMode -Version Latest

$script:MaxCafFileBytes = 524288
$script:MaxCafJsonDepth = 12
$script:GuidRegex = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z'
$script:IdentifierRegex = '^[a-zA-Z][a-zA-Z0-9-]{1,15}\z'
$script:TagKeyAsciiRegex = '^[\x20-\x24\x27-\x2e\x30-\x3b=\x40-\x5b\x5d-\x7e]{1,512}\z'
$script:ScalingExclusionTagRegex = '^[\x20-\x24\x27-\x2e\x30-\x3b=\x40-\x5b\x5d-\x7e]{1,128}\z'
$script:TagValueSafeRegex = '^[^\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]{0,256}\z'
$script:SmugglingCharRegex = '[\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]'

$script:ReservedJsonKeys = @('__proto__', 'constructor', 'prototype', 'psobject', 'psbase', 'psadapted', 'psextended', 'pstypenames')
$script:ReservedLabTagKeys = @('avdops-lab-run', 'teardowndeadlineutc', 'avdops-lab-subscription')
$script:AllowedTopLevelKeys = @(
    '$schema', 'schema', 'layer', 'profileName', 'tenantId', 'approvedSubscriptions', 'targetSubscriptionId',
    'monitoringSubscription', 'privateDnsZonesSubscription', 'connectivitySubscription', 'identifier',
    'virtualMachineNamePrefix', 'naming', 'tagging', 'resourceGroups', 'platformReferences', 'subscriptionGovernance'
)
$script:AllowedTaggingKeys = @('requiredTagKeys', 'standardTags', 'customTags', 'costAllocationStrategy', 'scalingPlanExclusionTag')
$script:AllowedStandardTagKeys = @('environment', 'workload', 'owner', 'costCenter', 'dataClassification', 'criticality', 'managedBy')

function ConvertTo-GovSafeLongPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    if ($PSVersionTable.PSEdition -ne 'Desktop') { return $Path }
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal)) { return $Path }
    $normalized = $Path -replace '/', '\'
    if ($normalized.Length -lt 240) { return $Path }
    if ($normalized -match '^\\\\') { return "\\?\UNC\$($normalized.Substring(2))" }
    if ($normalized -match '^[A-Za-z]:\\') { return "\\?\$normalized" }
    return $Path
}

function Get-GovProp {
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) {
            $v = $InputObject[$Name]
            if ($v -is [System.Array]) { return , $v }
            return $v
        }
        return $Default
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $Default }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    if ($prop.Value -is [System.Array]) { return , $prop.Value }
    return $prop.Value
}

function Test-GovHasProp {
    param([object]$InputObject, [string]$Name)
    if ($null -eq $InputObject) { return $false }
    if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject.Contains($Name) }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $false }
    return ($null -ne $InputObject.PSObject.Properties[$Name])
}

function Test-GovJsonObject {
    param([object]$Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [System.Collections.IDictionary]) { return $true }
    if ($Value -is [string] -or $Value -is [ValueType] -or $Value -is [System.Array]) { return $false }
    return ($Value -is [psobject])
}

function Assert-GovJsonDepthAndSafety {
    param([string]$Text)
    $depth = 0
    $i = 0
    $len = $Text.Length
    while ($i -lt $len) {
        $ch = $Text[$i]
        if ($ch -eq '"') {
            $i++
            while ($i -lt $len) {
                $c = $Text[$i]
                if ($c -eq '\') { $i += 2; continue }
                if ($c -eq '"') { $i++; break }
                $i++
            }
            continue
        }
        if ($ch -eq '{' -or $ch -eq '[') {
            $depth++
            if ($depth -gt $script:MaxCafJsonDepth) {
                throw 'C37 CAF binding exceeds maximum allowed JSON nesting depth.'
            }
        } elseif ($ch -eq '}' -or $ch -eq ']') {
            if ($depth -gt 0) { $depth-- }
        }
        $i++
    }
}

function Assert-GovNodeClean {
    param([object]$Node, [int]$Depth = 1)
    if ($Depth -gt $script:MaxCafJsonDepth) {
        throw 'C37 CAF binding exceeds maximum allowed JSON nesting depth.'
    }
    if ($null -eq $Node) {
        throw 'C37 CAF binding must not contain explicit null values.'
    }
    if ($Node -is [string]) {
        if ($Node -cmatch $script:SmugglingCharRegex) {
            throw 'C37 CAF binding contains disallowed control or invisible characters.'
        }
        return
    }
    if ($Node -is [ValueType]) { return }
    if ($Node -is [System.Array]) {
        foreach ($item in $Node) {
            Assert-GovNodeClean -Node $item -Depth ($Depth + 1)
        }
        return
    }
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in $Node.Keys) {
            $ks = "$k"
            if ($ks -cmatch $script:SmugglingCharRegex) {
                throw 'C37 CAF binding contains disallowed control or invisible characters in key.'
            }
            if ($script:ReservedJsonKeys -contains $ks.ToLowerInvariant()) {
                throw 'C37 CAF binding contains a reserved key name.'
            }
            Assert-GovNodeClean -Node $Node[$k] -Depth ($Depth + 1)
        }
        return
    }
    if ($Node -is [psobject]) {
        foreach ($p in $Node.PSObject.Properties) {
            $ks = "$($p.Name)"
            if ($ks -cmatch $script:SmugglingCharRegex) {
                throw 'C37 CAF binding contains disallowed control or invisible characters in key.'
            }
            if ($script:ReservedJsonKeys -contains $ks.ToLowerInvariant()) {
                throw 'C37 CAF binding contains a reserved key name.'
            }
            Assert-GovNodeClean -Node $p.Value -Depth ($Depth + 1)
        }
    }
}

function Test-GovReservedLabTag {
    param([string]$TagKey)
    foreach ($reserved in $script:ReservedLabTagKeys) {
        if ([string]::Equals($TagKey, $reserved, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Assert-GovTagKeyValid {
    param([object]$KeyValue, [string]$Context)
    if ($KeyValue -isnot [string] -or [string]::IsNullOrEmpty($KeyValue)) {
        throw "C37 CAF binding $Context contains an invalid non-string or empty tag key."
    }
    if ($KeyValue -cmatch $script:SmugglingCharRegex -or $KeyValue -cnotmatch $script:TagKeyAsciiRegex) {
        throw "C37 CAF binding $Context contains an invalid tag key format."
    }
    if (Test-GovReservedLabTag -TagKey $KeyValue) {
        throw "C37 CAF binding $Context uses a reserved lab tag key that is not allowed."
    }
}

function Read-GovCafBindingDocument {
    param([Parameter(Mandatory = $true)][string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath)) {
        throw 'C37 CAF binding path must not be empty.'
    }
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw 'C37 CAF binding file was not found.'
    }
    $resolved = (Resolve-Path -LiteralPath $FilePath).ProviderPath
    $safePath = ConvertTo-GovSafeLongPath -Path $resolved
    $bytes = [System.IO.File]::ReadAllBytes($safePath)
    if ($bytes.Length -eq 0 -or $bytes.Length -gt $script:MaxCafFileBytes) {
        throw 'C37 CAF binding file size is empty or exceeds the 512 KB limit.'
    }
    $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
    Assert-GovJsonDepthAndSafety -Text $text
    try {
        $doc = $text | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw 'C37 CAF binding file is not valid JSON or contains duplicate keys.'
    }
    if (-not (Test-GovJsonObject -Value $doc)) {
        throw 'C37 CAF binding root must be a JSON object.'
    }
    Assert-GovNodeClean -Node $doc

    foreach ($p in $doc.PSObject.Properties) {
        if ($script:AllowedTopLevelKeys -cnotcontains $p.Name) {
            throw 'C37 CAF binding contains an unrecognized top-level property.'
        }
    }

    $schema = Get-GovProp $doc 'schema' ''
    if ($schema -isnot [string] -or $schema -cne 'avd-caf-binding/v1') {
        throw "C37 CAF binding schema must be 'avd-caf-binding/v1'."
    }
    $layer = Get-GovProp $doc 'layer' ''
    if ($layer -isnot [string] -or $layer -cnotin @('org', 'stamp')) {
        throw "C37 CAF binding layer must be 'org' or 'stamp'."
    }

    if ($layer -eq 'org') {
        $tenantId = Get-GovProp $doc 'tenantId' ''
        if ($tenantId -isnot [string] -or $tenantId -cnotmatch $script:GuidRegex) {
            throw "C37 CAF binding 'org' layer requires a valid GUID tenantId."
        }
        if (-not (Test-GovHasProp $doc 'approvedSubscriptions')) {
            throw "C37 CAF binding 'org' layer requires approvedSubscriptions."
        }
        $approved = Get-GovProp $doc 'approvedSubscriptions' $null
        if ($approved -isnot [System.Array] -or $approved.Count -lt 1 -or $approved.Count -gt 50) {
            throw "C37 CAF binding 'org' layer approvedSubscriptions must be an array of 1..50 GUIDs."
        }
        $seenSubs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($sub in $approved) {
            if ($sub -isnot [string] -or $sub -cnotmatch $script:GuidRegex) {
                throw "C37 CAF binding 'org' layer approvedSubscriptions contains a non-GUID entry."
            }
            if (-not $seenSubs.Add($sub)) {
                throw "C37 CAF binding 'org' layer approvedSubscriptions contains duplicate entries."
            }
        }
    } else {
        $ident = Get-GovProp $doc 'identifier' ''
        if ($ident -isnot [string] -or $ident -cnotmatch $script:IdentifierRegex) {
            throw "C37 CAF binding 'stamp' layer requires a valid identifier."
        }
        $vmPrefix = Get-GovProp $doc 'virtualMachineNamePrefix' ''
        if ($vmPrefix -isnot [string] -or $vmPrefix -cnotmatch $script:IdentifierRegex) {
            throw "C37 CAF binding 'stamp' layer requires a valid virtualMachineNamePrefix."
        }
        $targetSub = Get-GovProp $doc 'targetSubscriptionId' ''
        if ($targetSub -isnot [string] -or $targetSub -cnotmatch $script:GuidRegex) {
            throw "C37 CAF binding 'stamp' layer requires a valid GUID targetSubscriptionId."
        }
    }

    if (Test-GovHasProp $doc 'tenantId') {
        $tid = Get-GovProp $doc 'tenantId' ''
        if ($tid -isnot [string] -or $tid -cnotmatch $script:GuidRegex) {
            throw 'C37 CAF binding tenantId must be a valid GUID.'
        }
    }
    if (Test-GovHasProp $doc 'approvedSubscriptions') {
        $appSubs = Get-GovProp $doc 'approvedSubscriptions' $null
        if ($appSubs -isnot [System.Array] -or $appSubs.Count -lt 1 -or $appSubs.Count -gt 50) {
            throw 'C37 CAF binding approvedSubscriptions must be an array of 1..50 GUIDs.'
        }
        $seenApp = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($sub in $appSubs) {
            if ($sub -isnot [string] -or $sub -cnotmatch $script:GuidRegex) {
                throw 'C37 CAF binding approvedSubscriptions contains a non-GUID entry.'
            }
            if (-not $seenApp.Add($sub)) {
                throw 'C37 CAF binding approvedSubscriptions contains duplicate entries.'
            }
        }
    }

    return $doc
}

function Get-AvdCafBindingRequiredTag {
    <#
    .SYNOPSIS
        Validates 1 or 2 local C37 CAF binding files (avd-caf-binding/v1) strictly offline and extracts
        the deduplicated list of requiredTagKeys. Never emits tag keys, values, or file paths into outputs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Path
    )
    if ($null -eq $Path -or $Path.Count -lt 1 -or $Path.Count -gt 2) {
        throw 'CafBindingPath accepts 1 or 2 local avd-caf-binding/v1 files (org and/or stamp).'
    }

    $docsByLayer = @{}
    $orderedDocs = New-Object System.Collections.Generic.List[object]
    foreach ($p in $Path) {
        $doc = Read-GovCafBindingDocument -FilePath $p
        $layer = "$(Get-GovProp $doc 'layer' '')"
        if ($docsByLayer.ContainsKey($layer)) {
            throw "Multiple C37 CAF binding files declare the same '$layer' layer."
        }
        $docsByLayer[$layer] = $doc
        $orderedDocs.Add($doc)
    }

    if ($docsByLayer.ContainsKey('org') -and $docsByLayer.ContainsKey('stamp')) {
        $orgDoc = $docsByLayer['org']
        $stampDoc = $docsByLayer['stamp']
        if (Test-GovHasProp $stampDoc 'tenantId') {
            $orgTid = "$(Get-GovProp $orgDoc 'tenantId' '')"
            $stampTid = "$(Get-GovProp $stampDoc 'tenantId' '')"
            if (-not [string]::Equals($orgTid, $stampTid, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw 'C37 CAF binding org and stamp layers specify conflicting tenantId values.'
            }
        }
        if (Test-GovHasProp $stampDoc 'approvedSubscriptions') {
            $orgSubs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($s in @(Get-GovProp $orgDoc 'approvedSubscriptions' @())) { [void]$orgSubs.Add("$s") }
            foreach ($s in @(Get-GovProp $stampDoc 'approvedSubscriptions' @())) {
                if (-not $orgSubs.Contains("$s")) {
                    throw 'C37 CAF binding stamp approvedSubscriptions must be a subset of org approvedSubscriptions.'
                }
            }
        }
    }

    $stdKeysSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($doc in $orderedDocs) {
        if (-not (Test-GovHasProp $doc 'tagging')) { continue }
        $tagging = Get-GovProp $doc 'tagging' $null
        if (-not (Test-GovJsonObject -Value $tagging)) {
            throw 'C37 CAF binding tagging must be a JSON object.'
        }
        if (Test-GovHasProp $tagging 'standardTags') {
            $std = Get-GovProp $tagging 'standardTags' $null
            if (-not (Test-GovJsonObject -Value $std)) {
                throw 'C37 CAF binding tagging.standardTags must be a JSON object.'
            }
            $seenStdInLayer = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($p in $std.PSObject.Properties) {
                if ($script:AllowedStandardTagKeys -cnotcontains $p.Name) {
                    throw 'C37 CAF binding tagging.standardTags contains an unrecognized property.'
                }
                if (-not $seenStdInLayer.Add($p.Name)) {
                    throw 'C37 CAF binding tagging.standardTags contains duplicate keys (case-insensitive).'
                }
                if (Test-GovReservedLabTag -TagKey $p.Name) {
                    throw 'C37 CAF binding tagging.standardTags uses a reserved lab tag key.'
                }
                if ($p.Value -isnot [string] -or $p.Value -cnotmatch $script:TagValueSafeRegex) {
                    throw 'C37 CAF binding tagging.standardTags contains an invalid tag value.'
                }
                [void]$stdKeysSeen.Add($p.Name)
            }
        }
    }

    $reqKeyMap = New-Object 'System.Collections.Generic.Dictionary[string, string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($doc in $orderedDocs) {
        if (-not (Test-GovHasProp $doc 'tagging')) { continue }
        $tagging = Get-GovProp $doc 'tagging' $null
        foreach ($tp in $tagging.PSObject.Properties) {
            if ($script:AllowedTaggingKeys -cnotcontains $tp.Name) {
                throw 'C37 CAF binding tagging contains an unrecognized property.'
            }
        }
        if (Test-GovHasProp $tagging 'requiredTagKeys') {
            $req = Get-GovProp $tagging 'requiredTagKeys' $null
            if ($req -isnot [System.Array]) {
                throw 'C37 CAF binding tagging.requiredTagKeys must be a JSON array.'
            }
            if ($req.Count -gt 50) {
                throw 'C37 CAF binding tagging.requiredTagKeys exceeds the maximum of 50 keys.'
            }
            $seenLayerReq = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($k in $req) {
                Assert-GovTagKeyValid -KeyValue $k -Context 'tagging.requiredTagKeys'
                if (-not $seenLayerReq.Add($k)) {
                    throw 'C37 CAF binding tagging.requiredTagKeys contains a case-insensitive duplicate tag key.'
                }
                if ($reqKeyMap.ContainsKey($k)) {
                    if ($reqKeyMap[$k] -cne $k) {
                        throw 'C37 CAF binding org and stamp layers declare a tag key casing conflict in requiredTagKeys.'
                    }
                } else {
                    $reqKeyMap[$k] = $k
                }
            }
        }
        if (Test-GovHasProp $tagging 'customTags') {
            $cust = Get-GovProp $tagging 'customTags' $null
            if (-not (Test-GovJsonObject -Value $cust)) {
                throw 'C37 CAF binding tagging.customTags must be a JSON object.'
            }
            $custProps = @($cust.PSObject.Properties)
            if ($custProps.Count -gt 50) {
                throw 'C37 CAF binding tagging.customTags exceeds the maximum of 50 keys.'
            }
            $seenCust = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($cp in $custProps) {
                Assert-GovTagKeyValid -KeyValue $cp.Name -Context 'tagging.customTags'
                if (-not $seenCust.Add($cp.Name)) {
                    throw 'C37 CAF binding tagging.customTags contains a case-insensitive duplicate tag key.'
                }
                if ($stdKeysSeen.Contains($cp.Name)) {
                    throw 'C37 CAF binding tagging.customTags collides with a standardTags key.'
                }
                if ($cp.Value -isnot [string] -or $cp.Value -cnotmatch $script:TagValueSafeRegex) {
                    throw 'C37 CAF binding tagging.customTags contains an invalid tag value.'
                }
            }
        }
        if (Test-GovHasProp $tagging 'costAllocationStrategy') {
            $cas = Get-GovProp $tagging 'costAllocationStrategy' ''
            if ($cas -isnot [string] -or $cas -cnotin @('direct-tags', 'cm-resource-parent', 'both')) {
                throw 'C37 CAF binding tagging.costAllocationStrategy is invalid.'
            }
        }
        if (Test-GovHasProp $tagging 'scalingPlanExclusionTag') {
            $spet = Get-GovProp $tagging 'scalingPlanExclusionTag' ''
            if ($spet -isnot [string] -or $spet -cnotmatch $script:ScalingExclusionTagRegex -or (Test-GovReservedLabTag -TagKey $spet)) {
                throw 'C37 CAF binding tagging.scalingPlanExclusionTag is invalid.'
            }
        }
    }

    $sortedKeys = @($reqKeyMap.Values | Sort-Object)
    return [ordered]@{
        requiredTagKeys = [string[]]$sortedKeys
    }
}

function Read-GovJsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    $safePath = ConvertTo-GovSafeLongPath -Path $Path
    if (-not [System.IO.File]::Exists($safePath)) { return $null }
    try {
        $text = [System.IO.File]::ReadAllText($safePath)
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        return ($text | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Add-GovTagsToMap {
    param(
        [System.Collections.Generic.Dictionary[string, string]]$TagMap,
        [object]$RawTags
    )
    if ($null -eq $RawTags) { return }
    if ($RawTags -is [System.Collections.IDictionary]) {
        foreach ($k in $RawTags.Keys) {
            $ks = "$k"
            if ([string]::IsNullOrEmpty($ks)) { continue }
            $v = $RawTags[$k]
            $TagMap[$ks] = if ($null -eq $v) { '' } else { "$v" }
        }
        return
    }
    if ($RawTags -is [string]) {
        if ([string]::IsNullOrWhiteSpace($RawTags)) { return }
        try {
            $parsed = $RawTags | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $parsed -and $parsed -isnot [string] -and $parsed -isnot [ValueType]) {
                foreach ($p in $parsed.PSObject.Properties) {
                    if ([string]::IsNullOrEmpty($p.Name)) { continue }
                    $TagMap[$p.Name] = if ($null -eq $p.Value) { '' } else { "$($p.Value)" }
                }
            }
        } catch {
            $null = $_
        }
        return
    }
    if ($RawTags -is [psobject] -and $RawTags -isnot [ValueType]) {
        foreach ($p in $RawTags.PSObject.Properties) {
            if ([string]::IsNullOrEmpty($p.Name)) { continue }
            $TagMap[$p.Name] = if ($null -eq $p.Value) { '' } else { "$($p.Value)" }
        }
    }
}

function Get-AvdResourceDirectTagMap {
    <#
    .SYNOPSIS
        Extracts direct resource tags into a case-insensitive (OrdinalIgnoreCase) dictionary.
        Never reads resource-group tags.
    #>
    [CmdletBinding()]
    param(
        [object]$Row,
        [object]$RebuildRow = $null,
        [object]$ArmResourceRow = $null
    )
    $map = New-Object 'System.Collections.Generic.Dictionary[string, string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $ArmResourceRow) {
        Add-GovTagsToMap -TagMap $map -RawTags (Get-GovProp $ArmResourceRow 'Tags' $null)
    }
    if ($null -ne $Row) {
        Add-GovTagsToMap -TagMap $map -RawTags (Get-GovProp $Row 'Tags' $null)
    }
    if ($null -ne $RebuildRow) {
        Add-GovTagsToMap -TagMap $map -RawTags (Get-GovProp $RebuildRow 'tags' $null)
    }
    return $map
}

function Test-AvdResourceHasRequiredDirectTag {
    <#
    .SYNOPSIS
        Returns $true when every required tag key is present on the resource's direct tags with a
        non-empty, non-whitespace value (StringComparison.OrdinalIgnoreCase on keys).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.Generic.Dictionary[string, string]]$DirectTagMap,
        [AllowEmptyCollection()][string[]]$RequiredTagKeys = @()
    )
    foreach ($reqKey in @($RequiredTagKeys)) {
        if ([string]::IsNullOrEmpty($reqKey)) { continue }
        $val = ''
        if (-not $DirectTagMap.TryGetValue($reqKey, [ref]$val)) {
            return $false
        }
        if ([string]::IsNullOrWhiteSpace($val)) {
            return $false
        }
    }
    return $true
}

function Get-AvdSubscriptionDirectTagCount {
    <#
    .SYNOPSIS
        Counts direct-tag compliance across collected AVD resources in one subscription folder
        (avd-host-pools, virtual-machines, storage-accounts, virtual-networks, key-vaults,
        log-analytics-workspaces). Never reads resource-groups.json.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SubscriptionDirectory,
        [AllowEmptyCollection()][string[]]$RequiredTagKeys = @()
    )
    $datasetSpecs = @(
        @{ Dataset = 'avd-host-pools'; Rebuild = 'microsoft.desktopvirtualization-hostpools.json' }
        @{ Dataset = 'virtual-machines'; Rebuild = 'microsoft.compute-virtualmachines.json' }
        @{ Dataset = 'storage-accounts'; Rebuild = 'microsoft.storage-storageaccounts.json' }
        @{ Dataset = 'virtual-networks'; Rebuild = 'microsoft.network-virtualnetworks.json' }
        @{ Dataset = 'key-vaults'; Rebuild = 'microsoft.keyvault-vaults.json' }
        @{ Dataset = 'log-analytics-workspaces'; Rebuild = 'microsoft.operationalinsights-workspaces.json' }
    )

    $armById = @{}
    $armRaw = Read-GovJsonFile -Path (Join-Path $SubscriptionDirectory 'arm-resources.json')
    foreach ($ar in @($armRaw)) {
        if ($null -eq $ar) { continue }
        $rtype = "$(Get-GovProp $ar 'ResourceType' '')".Trim().ToLowerInvariant()
        if ($rtype -eq 'microsoft.resources/subscriptions/resourcegroups') { continue }
        $arid = "$(Get-GovProp $ar 'ResourceId' (Get-GovProp $ar 'Id' ''))".Trim().ToLowerInvariant()
        if ($arid) { $armById[$arid] = $ar }
    }

    $rebuildDir = Join-Path $SubscriptionDirectory 'rebuild/resources'
    $total = 0
    $missing = 0

    foreach ($spec in $datasetSpecs) {
        $dsRows = Read-GovJsonFile -Path (Join-Path $SubscriptionDirectory "$($spec.Dataset).json")
        if ($null -eq $dsRows) { continue }
        $rbById = @{}
        $rbRaw = Read-GovJsonFile -Path (Join-Path $rebuildDir $spec.Rebuild)
        foreach ($rr in @($rbRaw)) {
            if ($null -eq $rr) { continue }
            $rrid = "$(Get-GovProp $rr 'id' '')".Trim().ToLowerInvariant()
            if ($rrid) { $rbById[$rrid] = $rr }
        }
        foreach ($row in @($dsRows)) {
            if ($null -eq $row) { continue }
            $total++
            if (@($RequiredTagKeys).Count -eq 0) { continue }
            $rid = "$(Get-GovProp $row 'Id' (Get-GovProp $row 'ResourceId' ''))".Trim().ToLowerInvariant()
            $rbRow = if ($rid -and $rbById.ContainsKey($rid)) { $rbById[$rid] } else { $null }
            $armRow = if ($rid -and $armById.ContainsKey($rid)) { $armById[$rid] } else { $null }
            $tagMap = Get-AvdResourceDirectTagMap -Row $row -RebuildRow $rbRow -ArmResourceRow $armRow
            if (-not (Test-AvdResourceHasRequiredDirectTag -DirectTagMap $tagMap -RequiredTagKeys $RequiredTagKeys)) {
                $missing++
            }
        }
    }

    return [ordered]@{
        total   = [int]$total
        missing = [int]$missing
    }
}

function Get-AvdGovernanceTagSummary {
    <#
    .SYNOPSIS
        Builds the presence-only C11 /governance object from integer counts. Never contains tag keys,
        tag values, or file paths.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][int]$RequiredTagKeyCount,
        [Parameter(Mandatory = $true)][int]$TotalResources,
        [Parameter(Mandatory = $true)][int]$MissingResources
    )
    if ($RequiredTagKeyCount -lt 0) { throw 'RequiredTagKeyCount must be >= 0.' }
    if ($TotalResources -lt 0) { throw 'TotalResources must be >= 0.' }
    if ($MissingResources -lt 0 -or $MissingResources -gt $TotalResources) {
        throw 'MissingResources must be between 0 and TotalResources.'
    }
    $pct = if ($TotalResources -gt 0) {
        [Math]::Round((($TotalResources - $MissingResources) / [double]$TotalResources) * 100.0, 2)
    } else {
        100.0
    }
    return [ordered]@{
        requiredTagKeysChecked       = [int]$RequiredTagKeyCount
        resourcesMissingRequiredTags = [int]$MissingResources
        resourcesTotalForTagging     = [int]$TotalResources
        tagCompliancePercent         = [double]$pct
    }
}

Export-ModuleMember -Function Get-AvdCafBindingRequiredTag, Get-AvdResourceDirectTagMap, Test-AvdResourceHasRequiredDirectTag, Get-AvdSubscriptionDirectTagCount, Get-AvdGovernanceTagSummary
