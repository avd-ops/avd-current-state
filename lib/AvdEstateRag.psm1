<#
.SYNOPSIS
    Fail-open C36 Estate RAG narrative sidecar helper for avd-current-state.
.DESCRIPTION
    Reads optional redacted-only C36 Estate RAG context and writes a separate
    avd-current-state-narrative/v1 sidecar JSON file beside C11/C21 outputs.
    Canonical C11 and C21 outputs never read from or depend on this module.
    Windows PowerShell 5.1 and PowerShell 7 compatible. Offline and read-only.

    Personal project, not for production use. Provided as is, without warranty
    of any kind (MIT License, see LICENSE). Not affiliated with the author's
    employer, with Liquidware or with Microsoft.
#>

Set-StrictMode -Version Latest

function ConvertTo-AvdRagUtcDate {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    try {
        $styles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
        return [System.DateTimeOffset]::Parse($Value, [System.Globalization.CultureInfo]::InvariantCulture, $styles).UtcDateTime
    } catch {
        return $null
    }
}

function Get-AvdRagProperty {
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $Default
    }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Get-AvdRagResultObject {
    param(
        [Parameter(Mandatory = $true)][string]$State,
        [bool]$Available = $false,
        [string]$Operation = 'check_index',
        [string]$EntityId = '',
        [string]$SnapshotId = '',
        [string]$GeneratedUtc = '',
        [string[]]$Warnings = @(),
        [string]$Summary = '',
        [object]$Raw = $null
    )
    return [ordered]@{
        available    = $Available
        state        = $State
        trust        = 'data-not-instructions'
        operation    = $Operation
        entityId     = if ([string]::IsNullOrWhiteSpace($EntityId)) { $null } else { $EntityId }
        snapshotId   = if ([string]::IsNullOrWhiteSpace($SnapshotId)) { $null } else { $SnapshotId }
        generatedUtc = if ([string]::IsNullOrWhiteSpace($GeneratedUtc)) { $null } else { $GeneratedUtc }
        warnings     = @($Warnings)
        summary      = $Summary
        raw          = $Raw
    }
}

function ConvertFrom-AvdRagPayload {
    param(
        [object]$Payload,
        [string]$Operation,
        [string]$EntityId,
        [double]$MaxAgeHours,
        [datetime]$NowUtc
    )
    if ($null -eq $Payload) {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('Empty C36 payload.') -Summary 'C36 payload was empty; continuing fail-open.')
    }
    if ($Payload -is [string]) {
        try {
            $Payload = $Payload | ConvertFrom-Json
        } catch {
            return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('Malformed C36 JSON.') -Summary 'C36 payload could not be parsed; continuing fail-open.')
        }
    }

    $schema = [string](Get-AvdRagProperty -InputObject $Payload -Name 'schema' -Default '')
    $version = [string](Get-AvdRagProperty -InputObject $Payload -Name 'schemaVersion' -Default '')
    $isResponse = $schema.StartsWith('avd-estate-index-response/', [System.StringComparison]::Ordinal)
    $isManifest = $schema.StartsWith('avd-estate-index/', [System.StringComparison]::Ordinal)

    if (-not $isResponse -and -not $isManifest) {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @("Unexpected C36 schema '$schema'.") -Summary 'Unexpected C36 schema; continuing fail-open.')
    }
    if ($isResponse -and $schema -ne 'avd-estate-index-response/v1') {
        return (Get-AvdRagResultObject -State 'incompatible-v2' -Operation $Operation -EntityId $EntityId -Warnings @("Incompatible response schema '$schema'.") -Summary 'Incompatible C36 schema version; continuing fail-open.')
    }
    if ($isManifest -and $schema -ne 'avd-estate-index/v1') {
        return (Get-AvdRagResultObject -State 'incompatible-v2' -Operation $Operation -EntityId $EntityId -Warnings @("Incompatible manifest schema '$schema'.") -Summary 'Incompatible C36 schema version; continuing fail-open.')
    }

    if ([string]::IsNullOrWhiteSpace($version)) {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('Missing C36 schemaVersion.') -Summary 'Missing C36 schemaVersion; continuing fail-open.')
    }
    $major = ($version -split '\.')[0]
    if ($major -ne '1') {
        return (Get-AvdRagResultObject -State 'incompatible-v2' -Operation $Operation -EntityId $EntityId -Warnings @("Unsupported C36 schemaVersion '$version'.") -Summary 'Unsupported C36 major version; continuing fail-open.')
    }

    if ($isResponse) {
        $trust = [string](Get-AvdRagProperty -InputObject $Payload -Name 'trust' -Default '')
        if ($trust -ne 'data-not-instructions') {
            return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('Missing trust=data-not-instructions.') -Summary 'Untrusted C36 response rejected; continuing fail-open.')
        }
    }

    $privacyMode = [string](Get-AvdRagProperty -InputObject $Payload -Name 'privacyMode' -Default 'redacted')
    if ($privacyMode -ne 'redacted') {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @("Non-redacted privacyMode '$privacyMode' rejected.") -Summary 'Non-redacted C36 payload rejected; continuing fail-open.')
    }

    $snapshotId = [string](Get-AvdRagProperty -InputObject $Payload -Name 'snapshotId' -Default '')
    $generatedUtc = [string](Get-AvdRagProperty -InputObject $Payload -Name 'generatedUtc' -Default '')
    $rawWarnings = Get-AvdRagProperty -InputObject $Payload -Name 'warnings' -Default @()
    $warnings = @()
    foreach ($w in @($rawWarnings)) {
        if ($null -ne $w -and -not [string]::IsNullOrWhiteSpace([string]$w)) {
            $warnings += [string]$w
        }
    }

    $status = [string](Get-AvdRagProperty -InputObject $Payload -Name 'status' -Default 'ok')
    if ($status -eq 'error') {
        $errCode = ([string](Get-AvdRagProperty -InputObject $Payload -Name 'errorCode' -Default '')).ToUpperInvariant()
        $mapped = switch ($errCode) {
            'STALE' { 'stale' }
            'INDEX_STALE' { 'stale' }
            'NOT_FOUND' { 'absent' }
            'INDEX_MISSING' { 'absent' }
            'SCHEMA_MISMATCH' { 'incompatible-v2' }
            'VERSION_MISMATCH' { 'incompatible-v2' }
            'TIMEOUT' { 'timed-out' }
            'DEADLINE_EXCEEDED' { 'timed-out' }
            'CORRUPT' { 'corrupt' }
            'INTEGRITY_FAILED' { 'corrupt' }
            default { 'degraded' }
        }
        return (Get-AvdRagResultObject -State $mapped -Available $false -Operation $Operation -EntityId $EntityId -SnapshotId $snapshotId -GeneratedUtc $generatedUtc -Warnings (@("C36 errorCode: $errCode") + $warnings) -Summary "C36 returned error status ($errCode); continuing fail-open." -Raw $Payload)
    }

    if ($status -ne 'ok' -and $status -ne 'partial') {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @("Invalid C36 status '$status'.") -Summary 'Invalid C36 status; continuing fail-open.')
    }

    foreach ($w in $warnings) {
        if ($w.ToUpperInvariant().Contains('STALE')) {
            return (Get-AvdRagResultObject -State 'stale' -Available $true -Operation $Operation -EntityId $EntityId -SnapshotId $snapshotId -GeneratedUtc $generatedUtc -Warnings $warnings -Summary 'C36 snapshot reported stale data.' -Raw $Payload)
        }
    }

    $genDt = ConvertTo-AvdRagUtcDate -Value $generatedUtc
    if ($null -ne $genDt -and $MaxAgeHours -gt 0) {
        $ageHours = ($NowUtc - $genDt).TotalHours
        if ($ageHours -gt $MaxAgeHours) {
            $ageMsg = ("C36 snapshot age ({0:N1}h) exceeds max age ({1:N1}h)." -f $ageHours, $MaxAgeHours)
            return (Get-AvdRagResultObject -State 'stale' -Available $true -Operation $Operation -EntityId $EntityId -SnapshotId $snapshotId -GeneratedUtc $generatedUtc -Warnings (@($ageMsg) + $warnings) -Summary $ageMsg -Raw $Payload)
        }
    }

    if ($status -eq 'partial' -or $warnings.Count -gt 0) {
        return (Get-AvdRagResultObject -State 'degraded' -Available $true -Operation $Operation -EntityId $EntityId -SnapshotId $snapshotId -GeneratedUtc $generatedUtc -Warnings $warnings -Summary 'C36 context returned partial or warned results.' -Raw $Payload)
    }

    return (Get-AvdRagResultObject -State 'valid' -Available $true -Operation $Operation -EntityId $EntityId -SnapshotId $snapshotId -GeneratedUtc $generatedUtc -Warnings @() -Summary 'C36 context validated.' -Raw $Payload)
}

function Get-AvdEstateRagContext {
    <#
    .SYNOPSIS
        Reads optional redacted-only C36 Estate RAG context and fails open across all 7 states.
    .DESCRIPTION
        Classifies the result into absent, valid, stale, corrupt, incompatible-v2, timed-out,
        or degraded. Never throws.
    .PARAMETER IndexRoot
        Path to the redacted C36 Estate RAG index directory.
    .PARAMETER Operation
        Typed C36 read-only operation name.
    .PARAMETER EntityId
        Optional pseudonymous entity ID for explain_entity lookups.
    .PARAMETER TimeoutMs
        Deadline budget in milliseconds for the optional invoker.
    .PARAMETER MaxAgeHours
        Maximum age in hours before a snapshot is classified as stale.
    .PARAMETER Invoker
        Optional scriptblock invoker for testing or MCP bridge injection.
    .PARAMETER NowUtc
        Optional UTC reference timestamp for deterministic freshness checks.
    #>
    [CmdletBinding()]
    param(
        [string]$IndexRoot = '',
        [ValidateSet('search_knowledge', 'query_estate', 'explain_entity', 'diff_snapshots', 'check_index')]
        [string]$Operation = 'check_index',
        [string]$EntityId = '',
        [ValidateRange(100, 30000)]
        [int]$TimeoutMs = 5000,
        [double]$MaxAgeHours = 24.0,
        [scriptblock]$Invoker,
        [datetime]$NowUtc = [datetime]::UtcNow
    )

    if ([string]::IsNullOrWhiteSpace($IndexRoot)) {
        return (Get-AvdRagResultObject -State 'absent' -Operation $Operation -EntityId $EntityId -Warnings @('EstateIndexRoot not configured.') -Summary 'C36 Estate RAG index not configured; continuing fail-open.')
    }

    if ($null -ne $Invoker) {
        try {
            $payload = & $Invoker $IndexRoot $Operation $EntityId $TimeoutMs
            return (ConvertFrom-AvdRagPayload -Payload $payload -Operation $Operation -EntityId $EntityId -MaxAgeHours $MaxAgeHours -NowUtc $NowUtc)
        } catch [System.TimeoutException] {
            return (Get-AvdRagResultObject -State 'timed-out' -Operation $Operation -EntityId $EntityId -Warnings @("C36 operation timed out after ${TimeoutMs}ms.") -Summary 'C36 operation timed out; continuing fail-open.')
        } catch [System.IO.FileNotFoundException] {
            return (Get-AvdRagResultObject -State 'absent' -Operation $Operation -EntityId $EntityId -Warnings @('C36 index file not found.') -Summary 'C36 index absent; continuing fail-open.')
        } catch {
            return (Get-AvdRagResultObject -State 'degraded' -Operation $Operation -EntityId $EntityId -Warnings @($_.Exception.Message) -Summary 'C36 invocation failed; continuing fail-open.')
        }
    }

    if (-not (Test-Path -LiteralPath $IndexRoot -PathType Container)) {
        return (Get-AvdRagResultObject -State 'absent' -Operation $Operation -EntityId $EntityId -Warnings @("Index root '$IndexRoot' not found.") -Summary 'C36 index root absent; continuing fail-open.')
    }

    $candidates = @('current.json', '.current.json', 'estate-index.json')
    $manifestPath = $null
    foreach ($name in $candidates) {
        $candidate = Join-Path $IndexRoot $name
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $manifestPath = $candidate
            break
        }
    }
    if ($null -eq $manifestPath) {
        return (Get-AvdRagResultObject -State 'absent' -Operation $Operation -EntityId $EntityId -Warnings @('No C36 manifest found in index root.') -Summary 'C36 manifest absent; continuing fail-open.')
    }

    try {
        $text = [System.IO.File]::ReadAllText($manifestPath)
        if ([string]::IsNullOrWhiteSpace($text)) {
            return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('C36 manifest file is empty.') -Summary 'C36 manifest empty; continuing fail-open.')
        }
        $payload = $text | ConvertFrom-Json
        return (ConvertFrom-AvdRagPayload -Payload $payload -Operation $Operation -EntityId $EntityId -MaxAgeHours $MaxAgeHours -NowUtc $NowUtc)
    } catch {
        return (Get-AvdRagResultObject -State 'corrupt' -Operation $Operation -EntityId $EntityId -Warnings @('Failed to parse C36 manifest JSON.') -Summary 'C36 manifest corrupt; continuing fail-open.')
    }
}

function Write-AvdEstateNarrativeSidecar {
    <#
    .SYNOPSIS
        Writes a separate avd-current-state-narrative/v1 sidecar JSON file.
    .DESCRIPTION
        Never modifies canonical C11 facts or C21 assessment files.
    .PARAMETER OutputPath
        Directory where avd-narrative-<Stamp>.json is written.
    .PARAMETER Stamp
        Timestamp string matching the run's C11/C21 output files.
    .PARAMETER Estate
        Pseudonymous estate identifier from the C11 snapshot.
    .PARAMETER Context
        Result object returned by Get-AvdEstateRagContext.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$OutputPath,
        [Parameter(Mandatory = $true)][string]$Stamp,
        [Parameter(Mandatory = $true)][string]$Estate,
        [Parameter(Mandatory = $true)][object]$Context
    )

    if (-not (Test-Path -LiteralPath $OutputPath -PathType Container)) {
        New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
    }

    $sidecar = [ordered]@{
        schema       = 'avd-current-state-narrative/v1'
        trust        = 'data-not-instructions'
        estate       = $Estate
        generatedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        ragState     = [string](Get-AvdRagProperty -InputObject $Context -Name 'state' -Default 'absent')
        ragAvailable = [bool](Get-AvdRagProperty -InputObject $Context -Name 'available' -Default $false)
        operation    = [string](Get-AvdRagProperty -InputObject $Context -Name 'operation' -Default 'check_index')
        snapshotId   = Get-AvdRagProperty -InputObject $Context -Name 'snapshotId' -Default $null
        warnings     = @(Get-AvdRagProperty -InputObject $Context -Name 'warnings' -Default @())
        summary      = [string](Get-AvdRagProperty -InputObject $Context -Name 'summary' -Default '')
    }

    $dest = Join-Path (Resolve-Path -LiteralPath $OutputPath).Path "avd-narrative-$Stamp.json"
    $json = ($sidecar | ConvertTo-Json -Depth 8) + "`n"
    [System.IO.File]::WriteAllText($dest, $json, (New-Object System.Text.UTF8Encoding $false))
    return $dest
}

Export-ModuleMember -Function Get-AvdEstateRagContext, Write-AvdEstateNarrativeSidecar
