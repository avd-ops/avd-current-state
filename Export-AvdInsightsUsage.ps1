#requires -Version 5.1
# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.

<#
.SYNOPSIS
    Read-only AVD Insights / Log Analytics KQL exporter that emits a pseudonymous Contract C27
    (avd-measured-usage/v1) Tier 2 measured-usage JSON document.
.DESCRIPTION
    Queries bounded Analytics-only Log Analytics tables (WVDConnections, WVDConnectionNetworkData,
    WVDCheckpoints, Perf, WVDAgentHealthStatus, and _LogOperation) or reads collected telemetry
    packages over a 7-to-90-day lookback window (or runs in -SyntheticMode for offline validation),
    enforces k >= 10 privacy and complementary suppression, computes linear R-7 inclusive percentiles
    (including memoryPerUserGiB.p99 when samples exist), runs the strict leak guard
    (Find-AvdBenchmarkLeak), validates against the target Contract C27 schema, and writes the JSON
    document. Strictly read-only; never modifies any Azure resource and never exports user, machine,
    domain, IP, ARM ID, or subscription names or IDs.

.PARAMETER OutputPath
    Optional output path to write the Contract C27 JSON document.
.PARAMETER InputPath
    Optional directory containing exported AVD Insights telemetry JSON files (aliases: PackagePath, Directory).
.PARAMETER Connections
    Optional in-memory WVDConnections row array.
.PARAMETER NetworkData
    Optional in-memory WVDConnectionNetworkData row array.
.PARAMETER Perf
    Optional in-memory Perf row array.
.PARAMETER Checkpoints
    Optional in-memory WVDCheckpoints row array.
.PARAMETER EstateId
    Pseudonymous estate identifier matching ^est-[0-9a-f]{8}$ (default: est-3fa2c1d0).
.PARAMETER SourcePoolId
    Pseudonymous source host pool identifier matching ^(hp|src)-[0-9a-f]{8}$ (default: hp-89ab12cd).
.PARAMETER Region
    Lowercase Azure region name (default: eastus2).
.PARAMETER LookbackDays
    Telemetry lookback window in days (7-90, default: 21).
.PARAMETER WorkspaceId
    Optional Log Analytics workspace GUID when querying live Azure Monitor telemetry.
.PARAMETER SyntheticMode
    Generate synthetic offline telemetry instead of reading files or querying Azure.
.PARAMETER GpuRequired
    Flag indicating the measured workload group requires GPU-capable session hosts.
.PARAMETER VmSizes
    Optional array of observed or candidate VM sizes.
.PARAMETER PassThru
    Return the generated Contract C27 document object in addition to writing -OutputPath.
.PARAMETER MaxRows
    Maximum KQL row cap per query via '| take <MaxRows>' (100-500000, default: 50000).
.PARAMETER KqlInvoker
    Optional scriptblock accepting ($laBase, $workspaceId, $kqlQuery) for offline or custom Log Analytics KQL execution.
.PARAMETER SchemaPath
    Optional path to a Contract C27 measured-usage.schema.json file used to gate additive Wave 1 fields
    (hasSuppressedSmallCohorts, measurementGate metadata, and per-metric n/quantileMethod). Defaults to
    contracts/measured-usage.schema.json.
.PARAMETER KeyPath
    Optional path to the estate's 32-byte base64 pseudonymization key used for deterministic sourcePoolId hashing.
.PARAMETER ReferenceUtc
    Optional UTC reference timestamp for deterministic generatedUtc, windowStartUtc, and windowEndUtc calculation.

.EXAMPLE
    .\Export-AvdInsightsUsage.ps1 -SyntheticMode -OutputPath .\measured-usage.json -ReferenceUtc '2026-12-28T00:00:00Z'

.EXAMPLE
    .\Export-AvdInsightsUsage.ps1 -InputPath .\avd-insights-pkg -KeyPath .\estate.key -OutputPath .\measured-usage.json

.EXAMPLE
    .\Export-AvdInsightsUsage.ps1 -WorkspaceId '00000000-0000-0000-0000-000000000001' -LookbackDays 21 -MaxRows 50000 -OutputPath .\measured-usage.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputPath = '',

    [Parameter(Mandatory = $false)]
    [Alias('PackagePath', 'Directory')]
    [string]$InputPath = '',

    [Parameter(Mandatory = $false)]
    [object[]]$Connections = @(),

    [Parameter(Mandatory = $false)]
    [object[]]$NetworkData = @(),

    [Parameter(Mandatory = $false)]
    [object[]]$Perf = @(),

    [Parameter(Mandatory = $false)]
    [object[]]$Checkpoints = @(),

    [Parameter(Mandatory = $false)]
    [ValidatePattern('^est-[0-9a-f]{8}$')]
    [string]$EstateId = 'est-3fa2c1d0',

    [Parameter(Mandatory = $false)]
    [ValidatePattern('^(hp|src)-[0-9a-f]{8}$')]
    [string]$SourcePoolId = 'hp-89ab12cd',

    [Parameter(Mandatory = $false)]
    [ValidatePattern('^[a-z0-9]{2,40}$')]
    [string]$Region = 'eastus2',

    [Parameter(Mandatory = $false)]
    [ValidateRange(7, 90)]
    [int]$LookbackDays = 21,

    [Parameter(Mandatory = $false)]
    [string]$WorkspaceId = '',

    [Parameter(Mandatory = $false)]
    [switch]$SyntheticMode,

    [Parameter(Mandatory = $false)]
    [switch]$GpuRequired,

    [Parameter(Mandatory = $false)]
    [string[]]$VmSizes = @(),

    [Parameter(Mandatory = $false)]
    [switch]$PassThru,

    [Parameter(Mandatory = $false)]
    [ValidateRange(100, 500000)]
    [int]$MaxRows = 50000,

    [Parameter(Mandatory = $false)]
    [scriptblock]$KqlInvoker = $null,

    [Parameter(Mandatory = $false)]
    [string]$SchemaPath = '',

    [Parameter(Mandatory = $false)]
    [string]$KeyPath = '',

    [Parameter(Mandatory = $false)]
    [nullable[datetime]]$ReferenceUtc = $null
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib/AvdBenchmark.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/AvdInsightsDiagnostics.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/AvdPseudonym.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/AvdRebuild.psm1') -Force

function Get-UsageProp {
    param(
        [AllowNull()] $Object,
        [Parameter(Mandatory)] [string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            if ($null -ne $Object[$Name]) { return $Object[$Name] }
            return $Default
        }
        foreach ($k in $Object.Keys) {
            if ("$k" -ieq $Name) {
                if ($null -ne $Object[$k]) { return $Object[$k] }
                return $Default
            }
        }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop -and $null -ne $prop.Value) { return $prop.Value }
    foreach ($p in $Object.PSObject.Properties) {
        if ($p.Name -ieq $Name -and $null -ne $p.Value) { return $p.Value }
    }
    return $Default
}

function Test-SchemaPropertyPath {
    param(
        [AllowNull()] $Root,
        [Parameter(Mandatory)] [string[]]$Segments
    )
    $node = $Root
    foreach ($seg in $Segments) {
        if ($null -eq $node) { return $false }
        if ($node -is [System.Collections.IDictionary]) {
            if (-not $node.Contains($seg) -or $null -eq $node[$seg]) { return $false }
            $node = $node[$seg]
        } else {
            $p = $node.PSObject.Properties[$seg]
            if ($null -eq $p -or $null -eq $p.Value) { return $false }
            $node = $p.Value
        }
    }
    return $true
}

function Get-AvdMeasuredUsageSchemaCapability {
    param([string]$Path)
    $caps = [ordered]@{
        HasSuppressedSmallCohorts = $false
        GateHasN                  = $false
        GateHasQuantileMethod     = $false
        GateHasWindowDays         = $false
        GateHasWindowStartUtc     = $false
        GateHasWindowEndUtc       = $false
        MetricHasN                = $false
        MetricHasQuantileMethod   = $false
    }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $caps
    }
    try {
        $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
        if ([string]::IsNullOrWhiteSpace($text)) { return $caps }
        $schemaObj = $text | ConvertFrom-Json
        $caps.HasSuppressedSmallCohorts = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'hasSuppressedSmallCohorts')
        $caps.GateHasN              = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'measurementGate', 'properties', 'n')
        $caps.GateHasQuantileMethod = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'measurementGate', 'properties', 'quantileMethod')
        $caps.GateHasWindowDays     = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'measurementGate', 'properties', 'windowDays')
        $caps.GateHasWindowStartUtc = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'measurementGate', 'properties', 'windowStartUtc')
        $caps.GateHasWindowEndUtc   = Test-SchemaPropertyPath -Root $schemaObj -Segments @('properties', 'measurementGate', 'properties', 'windowEndUtc')
        $caps.MetricHasN            = Test-SchemaPropertyPath -Root $schemaObj -Segments @('$defs', 'percentiles', 'properties', 'n')
        $caps.MetricHasQuantileMethod = Test-SchemaPropertyPath -Root $schemaObj -Segments @('$defs', 'percentiles', 'properties', 'quantileMethod')
    } catch {
        Write-Verbose "Unable to inspect Contract C27 schema capabilities at '$Path': $($_.Exception.Message)"
    }
    return $caps
}

function ConvertFrom-AvdKqlResponse {
    param(
        [AllowNull()] $Response,
        [Parameter(Mandatory)] [string]$TableName
    )
    if ($null -eq $Response) { return @() }
    $payloadObj = $Response
    if ($Response -is [System.Collections.IDictionary] -or ($Response -is [psobject] -and $null -ne $Response.PSObject.Properties['StatusCode'])) {
        $statusCode = Get-UsageProp -Object $Response -Name 'StatusCode' -Default 200
        if ([int]$statusCode -ge 400) {
            throw "Log Analytics KQL query for '$TableName' failed with HTTP $statusCode."
        }
        $content = Get-UsageProp -Object $Response -Name 'Content' -Default $null
        if ($null -eq $content) {
            $rowsDirect = Get-UsageProp -Object $Response -Name 'Rows' -Default $null
            if ($null -ne $rowsDirect) { return @($rowsDirect) }
            return @()
        }
        if ($content -is [string]) {
            if ([string]::IsNullOrWhiteSpace($content)) { return @() }
            $payloadObj = $content | ConvertFrom-Json
        } else {
            $payloadObj = $content
        }
    } elseif ($Response -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Response)) { return @() }
        $payloadObj = $Response | ConvertFrom-Json
    }

    $tables = Get-UsageProp -Object $payloadObj -Name 'tables' -Default $null
    if ($null -ne $tables) {
        $tableArr = @($tables)
        if ($tableArr.Count -eq 0) { return @() }
        $tbl = $tableArr[0]
        $rawCols = @(Get-UsageProp -Object $tbl -Name 'columns' -Default @())
        $rawRows = @(Get-UsageProp -Object $tbl -Name 'rows' -Default @())
        $cols = @($rawCols | ForEach-Object { "$(Get-UsageProp -Object $_ -Name 'name' -Default '')" })
        $outRows = New-Object 'System.Collections.Generic.List[object]'
        foreach ($r in $rawRows) {
            $rowVals = @($r)
            $rowObj = [ordered]@{}
            for ($i = 0; $i -lt $cols.Count; $i++) {
                $rowObj[$cols[$i]] = if ($i -lt $rowVals.Count) { $rowVals[$i] } else { $null }
            }
            $outRows.Add([pscustomobject]$rowObj)
        }
        return @($outRows.ToArray())
    }

    return @($payloadObj)
}

function Get-AvdSensitiveName {
    param(
        [AllowEmptyCollection()][object[]]$Rows = @()
    )
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($r in @($Rows | Where-Object { $null -ne $_ })) {
        foreach ($col in @('SessionHostName', 'Computer', 'UserName', 'UserPrincipalName', 'CorrelationId', 'SessionId', '_ResourceId', 'ResourceId', 'ClientSideIPAddress', 'TenantId', 'SubscriptionId')) {
            $val = "$(Get-UsageProp -Object $r -Name $col -Default '')".Trim()
            if ($val -eq '') { continue }
            if ($val.Length -ge 3) { $names.Add($val) }
            if ($col -in @('SessionHostName', 'Computer')) {
                $shortHost = (($val -split '/')[-1] -split '\.')[0]
                if ($shortHost.Length -ge 3) { $names.Add($shortHost) }
            }
            if ($col -in @('UserName', 'UserPrincipalName') -and $val -match '^([^@\\]+)') {
                $userPart = $Matches[1]
                if ($userPart.Length -ge 3) { $names.Add($userPart) }
            }
            if ($col -in @('_ResourceId', 'ResourceId') -and $val -match '/hostPools/([^/]+)') {
                $poolName = $Matches[1]
                if ($poolName.Length -ge 3) { $names.Add($poolName) }
            }
        }
    }
    return @($names.ToArray())
}

function Resolve-AvdRowTimestamp {
    param([AllowNull()] $Row)
    $rawTs = Get-UsageProp -Object $Row -Name 'TimeGenerated' -Default $null
    if ($null -eq $rawTs -or "$rawTs".Trim() -eq '') { return $null }
    if ($rawTs -is [datetime]) { return $rawTs.ToUniversalTime() }
    $parsed = [datetime]::MinValue
    if ([datetime]::TryParse("$rawTs", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$parsed)) {
        return $parsed.ToUniversalTime()
    }
    return $null
}

function Resolve-AvdHostShortKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    return (($Value.Trim() -split '/')[-1] -split '\.')[0].ToLowerInvariant()
}

$resolvedSchemaPath = if ([string]::IsNullOrWhiteSpace($SchemaPath)) {
    Join-Path $PSScriptRoot 'contracts/measured-usage.schema.json'
} else {
    $SchemaPath
}
$schemaCaps = Get-AvdMeasuredUsageSchemaCapability -Path $resolvedSchemaPath

$versionFile = Join-Path $PSScriptRoot 'VERSION'
$producerVersion = if (Test-Path -LiteralPath $versionFile -PathType Leaf) {
    $rawVer = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8)).Trim()
    if ($rawVer -match '^[0-9]+\.[0-9]+\.[0-9]+$') { $rawVer } else { '1.0.0' }
} else {
    '1.0.0'
}

# Bounded Analytics-only KQL pack (WVDConnections, WVDConnectionNetworkData, WVDCheckpoints, Perf, WVDAgentHealthStatus, _LogOperation)
$usageQueries = Get-AvdInsightsUsageQuerySet -LookbackDays $LookbackDays -MaxRows $MaxRows

$extraNamesSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$connRows = @($Connections)
$netRows  = @($NetworkData)
$perfRows = @($Perf)
$cpRows   = @($Checkpoints)
$ahRows   = @()
$hasOverQuotaEvent = $false

if ($InputPath -ne '') {
    if (-not (Test-Path -LiteralPath $InputPath)) {
        throw "InputPath not found: $InputPath"
    }
    $resolvedInput = (Resolve-Path -LiteralPath $InputPath).ProviderPath
    if ($connRows.Count -eq 0) { $connRows = @(Read-AvdTelemetryTable -Directory $resolvedInput -TableName 'WVDConnections') }
    if ($netRows.Count -eq 0)  { $netRows  = @(Read-AvdTelemetryTable -Directory $resolvedInput -TableName 'WVDConnectionNetworkData') }
    if ($perfRows.Count -eq 0) { $perfRows = @(Read-AvdTelemetryTable -Directory $resolvedInput -TableName 'Perf') }
    if ($cpRows.Count -eq 0)   { $cpRows   = @(Read-AvdTelemetryTable -Directory $resolvedInput -TableName 'WVDCheckpoints') }
    $ahRows = @(Read-AvdTelemetryTable -Directory $resolvedInput -TableName 'WVDAgentHealthStatus')

    if ($connRows.Count -eq 0 -and $netRows.Count -eq 0 -and $perfRows.Count -eq 0 -and $cpRows.Count -eq 0 -and $ahRows.Count -eq 0) {
        foreach ($child in @(Get-ChildItem -LiteralPath $resolvedInput -Directory -ErrorAction SilentlyContinue)) {
            $connRows += @(Read-AvdTelemetryTable -Directory $child.FullName -TableName 'WVDConnections')
            $netRows  += @(Read-AvdTelemetryTable -Directory $child.FullName -TableName 'WVDConnectionNetworkData')
            $perfRows += @(Read-AvdTelemetryTable -Directory $child.FullName -TableName 'Perf')
            $cpRows   += @(Read-AvdTelemetryTable -Directory $child.FullName -TableName 'WVDCheckpoints')
            $ahRows   += @(Read-AvdTelemetryTable -Directory $child.FullName -TableName 'WVDAgentHealthStatus')
        }
    }

    $manifestPath = Join-Path $resolvedInput 'manifest.json'
    if (Test-Path -LiteralPath $manifestPath) {
        $manifest = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json
        foreach ($mProp in @('TenantId', 'Identity', 'SubscriptionName', 'SubscriptionId')) {
            $p = $manifest.PSObject.Properties[$mProp]
            if ($p -and "$($p.Value)".Length -ge 3) { [void]$extraNamesSet.Add("$($p.Value)") }
        }
    }
}

if (-not $SyntheticMode -and -not [string]::IsNullOrWhiteSpace($WorkspaceId)) {
    $wsGuid = $WorkspaceId.Trim()
    if ($wsGuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        throw "WorkspaceId '$WorkspaceId' must be a valid Log Analytics workspace GUID."
    }
    [void]$extraNamesSet.Add($wsGuid)

    $laCloud = if ($Region -match '^usgov') { 'usgov' } else { 'commercial' }
    $laBase = Resolve-AvdScopeUri -UriPattern 'https://{logAnalyticsHost}' -Cloud $laCloud

    $effectiveInvoker = $KqlInvoker
    if ($null -eq $effectiveInvoker) {
        if (-not (Get-Command Get-AzAccessToken -ErrorAction SilentlyContinue)) {
            throw 'Get-AzAccessToken is unavailable and no -KqlInvoker was supplied for live Log Analytics querying.'
        }
        $kqlToken = $null
        $kqlBstr = [IntPtr]::Zero
        try {
            $tokObj = Get-AzAccessToken -ResourceUrl $laBase -ErrorAction Stop
            if ($tokObj.Token -is [System.Security.SecureString]) {
                $kqlBstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($tokObj.Token)
                $kqlToken = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($kqlBstr)
            } elseif ($tokObj.Token) {
                $kqlToken = "$($tokObj.Token)"
            }
        } finally {
            if ($kqlBstr -ne [IntPtr]::Zero) {
                [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($kqlBstr)
            }
        }
        if ([string]::IsNullOrWhiteSpace($kqlToken)) {
            throw 'Unable to acquire a Log Analytics access token for live workspace query.'
        }
        $effectiveInvoker = {
            param($baseUrl, $wsId, $kqlQuery)
            $laBase = $baseUrl
            $hdr = @{ Authorization = "Bearer $kqlToken"; 'Content-Type' = 'application/json' }
            $body = (@{ query = $kqlQuery } | ConvertTo-Json -Compress)
            $r = Invoke-RestMethod -Method POST -Uri "$laBase/v1/workspaces/$wsId/query" -Headers $hdr -Body $body -ErrorAction Stop
            return @{ StatusCode = 200; Content = ($r | ConvertTo-Json -Depth 12 -Compress) }
        }.GetNewClosure()
    }

    Write-Verbose "Querying Log Analytics workspace (read-only Analytics tables, MaxRows=$MaxRows)..."
    if ($connRows.Count -eq 0) {
        $connResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['WVDConnections']
        $connRows = @(ConvertFrom-AvdKqlResponse -Response $connResp -TableName 'WVDConnections')
    }
    if ($netRows.Count -eq 0) {
        $netResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['WVDConnectionNetworkData']
        $netRows = @(ConvertFrom-AvdKqlResponse -Response $netResp -TableName 'WVDConnectionNetworkData')
    }
    if ($cpRows.Count -eq 0) {
        $cpResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['WVDCheckpoints']
        $cpRows = @(ConvertFrom-AvdKqlResponse -Response $cpResp -TableName 'WVDCheckpoints')
    }
    if ($perfRows.Count -eq 0) {
        $perfResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['Perf']
        $perfRows = @(ConvertFrom-AvdKqlResponse -Response $perfResp -TableName 'Perf')
    }
    if ($ahRows.Count -eq 0) {
        $ahResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['WVDAgentHealthStatus']
        $ahRows = @(ConvertFrom-AvdKqlResponse -Response $ahResp -TableName 'WVDAgentHealthStatus')
    }
    $logOpResp = & $effectiveInvoker $laBase $wsGuid $usageQueries['_LogOperation']
    $logOpRows = @(ConvertFrom-AvdKqlResponse -Response $logOpResp -TableName '_LogOperation')
    foreach ($lo in $logOpRows) {
        $qEvt = Get-UsageProp -Object $lo -Name 'QuotaEventCount' -Default 0
        if ([int]$qEvt -gt 0) { $hasOverQuotaEvent = $true }
    }
}

$allInputRows = @($connRows) + @($netRows) + @($perfRows) + @($cpRows) + @($ahRows)
foreach ($sn in @(Get-AvdSensitiveName -Rows $allInputRows)) {
    [void]$extraNamesSet.Add($sn)
}

$nowUtc = if ($null -ne $ReferenceUtc) {
    ([datetime]$ReferenceUtc).ToUniversalTime()
} else {
    [datetime]::UtcNow
}

$latestTs = [datetime]::MinValue
foreach ($r in $allInputRows) {
    $ts = Resolve-AvdRowTimestamp -Row $r
    if ($null -ne $ts -and $ts -gt $latestTs) {
        $latestTs = $ts
    }
}

$windowEndDt = if ($null -ne $ReferenceUtc) {
    $nowUtc
} elseif ($latestTs -gt [datetime]::MinValue) {
    $latestTs
} else {
    $nowUtc
}
$windowStartDt = $windowEndDt.AddDays(-1 * $LookbackDays)

$defaultHourlyCurve = @(
    0.02, 0.01, 0.01, 0.01, 0.02, 0.05, 0.15, 0.45,
    0.82, 0.95, 1.00, 0.96, 0.85, 0.94, 0.98, 0.92,
    0.75, 0.40, 0.18, 0.08, 0.05, 0.03, 0.02, 0.02
)

$hasSuppressedSmallCohorts = $false
$groupsOut = New-Object 'System.Collections.Generic.List[object]'
$gateDaysObserved = $LookbackDays
$gateCoveragePct = 96.5
$gatePeakIncluded = $true
$gatePassed = $true
$gateSampleN = 0

$isGpuFromSizes = (@($VmSizes | Where-Object { $_ -match '^Standard_(NV|NC|ND)' }).Count -gt 0)
$resolvedSkuSpec = if (@($VmSizes).Count -gt 0) {
    Resolve-AvdPublicVmSku -VmSku "$($VmSizes[0])"
} else {
    Resolve-AvdPublicVmSku -VmSku 'Standard_D8s_v5'
}

if ($SyntheticMode) {
    $synCpu = @(0.25, 0.30, 0.35, 0.45, 0.85, 0.90)
    $synMem = @(1.80, 2.20, 2.40, 3.60, 4.20, 4.60)
    $synSteady = @(5.0, 7.0, 8.0, 14.0, 18.0, 20.0)
    $synStorm = @(24.0, 32.0, 35.0, 52.0, 65.0, 72.0)
    $synProf = @(4.8, 6.0, 6.6, 9.8, 12.0, 13.5)
    $synLogon = @(10.0, 13.0, 14.0, 22.0, 26.0, 29.0)
    $synRtt = @(16.0, 20.0, 22.0, 31.0, 36.0, 40.0)

    $useMeta = ($schemaCaps.MetricHasN -and $schemaCaps.MetricHasQuantileMethod)
    $rttMap = [ordered]@{}
    $rttMap[$Region] = Get-AvdUsageDistribution -Values $synRtt -IncludeMetadata:$useMeta

    $groupsOut.Add([ordered]@{
        id                       = 'grp-01'
        sourcePoolId             = $SourcePoolId
        userCount                = 150
        peakConcurrency          = 123
        hourlyConcurrency        = $defaultHourlyCurve
        cpuPerUserCores          = Get-AvdUsageDistribution -Values $synCpu -IncludeMetadata:$useMeta
        memoryPerUserGiB         = Get-AvdUsageDistribution -Values $synMem -IncludeP99 -IncludeMetadata:$useMeta
        steadyStateIopsPerUser   = Get-AvdUsageDistribution -Values $synSteady -IncludeMetadata:$useMeta
        logonStormIopsPerUser    = Get-AvdUsageDistribution -Values $synStorm -IncludeMetadata:$useMeta
        profileSizeGiB           = Get-AvdUsageDistribution -Values $synProf -IncludeMetadata:$useMeta
        dailyProfileChurnPercent = 8.0
        logonDurationSeconds     = Get-AvdUsageDistribution -Values $synLogon -IncludeMetadata:$useMeta
        gpuRequired              = ($GpuRequired.IsPresent -or $isGpuFromSizes)
        needsLocalAdmin          = $false
        rttMsByRegion            = $rttMap
        sharedBackendIds         = @('dep-01')
    })
    $gateSampleN = 150
} else {
    $filtConn = @($connRows | Where-Object { $null -ne $_ -and (Test-AvdTelemetryRowInWindow -Row $_ -WindowStartUtc $windowStartDt -WindowEndUtc $windowEndDt -FilterWorkingHours $false) })
    $filtNet  = @($netRows  | Where-Object { $null -ne $_ -and (Test-AvdTelemetryRowInWindow -Row $_ -WindowStartUtc $windowStartDt -WindowEndUtc $windowEndDt -FilterWorkingHours $false) })
    $filtPerf = @($perfRows | Where-Object { $null -ne $_ -and (Test-AvdTelemetryRowInWindow -Row $_ -WindowStartUtc $windowStartDt -WindowEndUtc $windowEndDt -FilterWorkingHours $false) })
    $filtCp   = @($cpRows   | Where-Object { $null -ne $_ -and (Test-AvdTelemetryRowInWindow -Row $_ -WindowStartUtc $windowStartDt -WindowEndUtc $windowEndDt -FilterWorkingHours $false) })
    $filtAh   = @($ahRows   | Where-Object { $null -ne $_ -and (Test-AvdTelemetryRowInWindow -Row $_ -WindowStartUtc $windowStartDt -WindowEndUtc $windowEndDt -FilterWorkingHours $false) })

    if ($filtConn.Count -eq 0 -and $filtNet.Count -eq 0 -and $filtPerf.Count -eq 0 -and $filtCp.Count -eq 0 -and $filtAh.Count -eq 0) {
        throw 'No AVD Insights telemetry rows found in the lookback window in non-synthetic mode. Provide -InputPath, telemetry row arrays, -WorkspaceId, or pass -SyntheticMode.'
    }

    # Group connections by normalized _ResourceId (or single default pool when _ResourceId is absent)
    $poolBuckets = [ordered]@{}
    foreach ($c in $filtConn) {
        $rawResId = "$(Get-UsageProp -Object $c -Name '_ResourceId' -Default '')".Trim()
        $bucketKey = if ($rawResId -ne '') { $rawResId.ToLowerInvariant() } else { '__default__' }
        if (-not $poolBuckets.Contains($bucketKey)) {
            $poolBuckets[$bucketKey] = New-Object 'System.Collections.Generic.List[object]'
        }
        $poolBuckets[$bucketKey].Add($c)
    }
    if ($poolBuckets.Count -eq 0) {
        $poolBuckets['__default__'] = New-Object 'System.Collections.Generic.List[object]'
    }

    $estateKeyObj = $null
    if (-not [string]::IsNullOrWhiteSpace($KeyPath)) {
        $estateKeyObj = Resolve-AvdcsEstateKey -KeyPath $KeyPath
    } elseif ($poolBuckets.Count -gt 1) {
        $estateKeyObj = Resolve-AvdcsEstateKey -Ephemeral
    }
    $explicitSourcePoolId = $PSBoundParameters.ContainsKey('SourcePoolId')

    # Index auxiliary tables
    $netByCorr = @{}
    foreach ($n in $filtNet) {
        $cid = "$(Get-UsageProp -Object $n -Name 'CorrelationId' -Default '')".Trim().ToLowerInvariant()
        if ($cid -ne '') {
            if (-not $netByCorr.ContainsKey($cid)) { $netByCorr[$cid] = New-Object 'System.Collections.Generic.List[object]' }
            $netByCorr[$cid].Add($n)
        }
    }
    $cpByCorr = @{}
    foreach ($cp in $filtCp) {
        $cid = "$(Get-UsageProp -Object $cp -Name 'CorrelationId' -Default '')".Trim().ToLowerInvariant()
        if ($cid -ne '') {
            if (-not $cpByCorr.ContainsKey($cid)) { $cpByCorr[$cid] = New-Object 'System.Collections.Generic.List[object]' }
            $cpByCorr[$cid].Add($cp)
        }
    }
    $perfByHost = @{}
    foreach ($p in $filtPerf) {
        $hk = Resolve-AvdHostShortKey -Value "$(Get-UsageProp -Object $p -Name 'Computer' -Default (Get-UsageProp -Object $p -Name 'SessionHostName' -Default ''))"
        $perfKey = if ($hk -ne '') { $hk } else { '__all__' }
        if (-not $perfByHost.ContainsKey($perfKey)) { $perfByHost[$perfKey] = New-Object 'System.Collections.Generic.List[object]' }
        $perfByHost[$perfKey].Add($p)
    }
    $ahByHost = @{}
    foreach ($ah in $filtAh) {
        $hk = Resolve-AvdHostShortKey -Value "$(Get-UsageProp -Object $ah -Name 'SessionHostName' -Default (Get-UsageProp -Object $ah -Name 'Computer' -Default ''))"
        $ahKey = if ($hk -ne '') { $hk } else { '__all__' }
        if (-not $ahByHost.ContainsKey($ahKey)) { $ahByHost[$ahKey] = New-Object 'System.Collections.Generic.List[object]' }
        $ahByHost[$ahKey].Add($ah)
    }

    $rawGroups = New-Object 'System.Collections.Generic.List[object]'
    $isSinglePool = ($poolBuckets.Count -eq 1)

    foreach ($bucketKey in $poolBuckets.Keys) {
        $gConns = @($poolBuckets[$bucketKey].ToArray())
        $userSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $corrSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $hostSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($c in $gConns) {
            $u = "$(Get-UsageProp -Object $c -Name 'UserName' -Default (Get-UsageProp -Object $c -Name 'UserPrincipalName' -Default ''))".Trim()
            if ($u -ne '') { [void]$userSet.Add($u) }
            $cid = "$(Get-UsageProp -Object $c -Name 'CorrelationId' -Default '')".Trim().ToLowerInvariant()
            if ($cid -ne '') { [void]$corrSet.Add($cid) }
            $hk = Resolve-AvdHostShortKey -Value "$(Get-UsageProp -Object $c -Name 'SessionHostName' -Default '')"
            if ($hk -ne '') { [void]$hostSet.Add($hk) }
        }

        $gPoolId = if ($bucketKey -eq '__default__' -or ($isSinglePool -and $explicitSourcePoolId)) {
            $SourcePoolId
        } elseif ($null -ne $estateKeyObj) {
            Get-AvdcsPseudonym -Kind 'hp' -Value $bucketKey -Key $estateKeyObj.Key
        } else {
            $SourcePoolId
        }

        $rawGroups.Add([pscustomobject]@{
            BucketKey = $bucketKey
            PoolId    = $gPoolId
            UserCount = [int]$userSet.Count
            Conns     = $gConns
            CorrSet   = $corrSet
            HostSet   = $hostSet
        })
    }

    $smallGroups = @($rawGroups | Where-Object { $_.UserCount -lt 10 })
    $largeGroups = @($rawGroups | Where-Object { $_.UserCount -ge 10 })
    if ($smallGroups.Count -gt 0) {
        $hasSuppressedSmallCohorts = $true
        if ($largeGroups.Count -eq 1) {
            # Complementary suppression: a single surviving group alongside suppressed <10 groups would allow subtraction recovery.
            $largeGroups = @()
        }
    }

    if ($largeGroups.Count -eq 0) {
        throw 'Privacy floor (k >= 10 with complementary suppression) left 0 surviving cohorts; refusing to export measured usage.'
    }

    $survivingSorted = @($largeGroups | Sort-Object -Property PoolId)
    $useMeta = ($schemaCaps.MetricHasN -and $schemaCaps.MetricHasQuantileMethod)

    $survivingDistinctDays = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $survivingPeakHourSeen = $false
    $survivingRowCount = 0

    $grpIndex = 0
    foreach ($g in $survivingSorted) {
        $grpIndex++
        $grpId = ('grp-{0:d2}' -f $grpIndex)
        $gConns = @($g.Conns)
        $survivingRowCount += $gConns.Count

        # Gather group-scoped NetworkData, Checkpoints, Perf, and AgentHealth
        $gNet = New-Object 'System.Collections.Generic.List[object]'
        $gCp  = New-Object 'System.Collections.Generic.List[object]'
        if ($isSinglePool -and $g.CorrSet.Count -eq 0) {
            foreach ($n in $filtNet) { $gNet.Add($n) }
            foreach ($cp in $filtCp) { $gCp.Add($cp) }
        } else {
            foreach ($cid in $g.CorrSet) {
                if ($netByCorr.ContainsKey($cid)) {
                    foreach ($n in $netByCorr[$cid]) { $gNet.Add($n) }
                }
                if ($cpByCorr.ContainsKey($cid)) {
                    foreach ($cp in $cpByCorr[$cid]) { $gCp.Add($cp) }
                }
            }
            if ($isSinglePool -and $gNet.Count -eq 0 -and $filtNet.Count -gt 0) {
                foreach ($n in $filtNet) { $gNet.Add($n) }
            }
            if ($isSinglePool -and $gCp.Count -eq 0 -and $filtCp.Count -gt 0) {
                foreach ($cp in $filtCp) { $gCp.Add($cp) }
            }
        }

        $gPerf = New-Object 'System.Collections.Generic.List[object]'
        $gAh   = New-Object 'System.Collections.Generic.List[object]'
        if ($isSinglePool -and $g.HostSet.Count -eq 0) {
            foreach ($p in $filtPerf) { $gPerf.Add($p) }
            foreach ($ah in $filtAh) { $gAh.Add($ah) }
        } else {
            foreach ($hk in $g.HostSet) {
                if ($perfByHost.ContainsKey($hk)) {
                    foreach ($p in $perfByHost[$hk]) { $gPerf.Add($p) }
                }
                if ($ahByHost.ContainsKey($hk)) {
                    foreach ($ah in $ahByHost[$hk]) { $gAh.Add($ah) }
                }
            }
            if ($isSinglePool) {
                if ($perfByHost.ContainsKey('__all__')) {
                    foreach ($p in $perfByHost['__all__']) { $gPerf.Add($p) }
                }
                if ($ahByHost.ContainsKey('__all__')) {
                    foreach ($ah in $ahByHost['__all__']) { $gAh.Add($ah) }
                }
                if ($gPerf.Count -eq 0 -and $filtPerf.Count -gt 0) {
                    foreach ($p in $filtPerf) { $gPerf.Add($p) }
                }
            }
        }

        $survivingRowCount += $gNet.Count + $gCp.Count + $gPerf.Count + $gAh.Count

        # Hourly concurrency & peak concurrency from distinct users per UTC (date, hour) bucket
        $usersByDateHour = @{}
        foreach ($c in $gConns) {
            $ts = Resolve-AvdRowTimestamp -Row $c
            if ($null -eq $ts) { continue }
            [void]$survivingDistinctDays.Add($ts.ToString('yyyy-MM-dd'))
            if ($ts.Hour -ge 7 -and $ts.Hour -le 19) { $survivingPeakHourSeen = $true }
            $uKey = "$(Get-UsageProp -Object $c -Name 'UserName' -Default (Get-UsageProp -Object $c -Name 'UserPrincipalName' -Default (Get-UsageProp -Object $c -Name 'CorrelationId' -Default '')))".Trim().ToLowerInvariant()
            if ($uKey -eq '') { continue }
            $dhKey = $ts.ToString('yyyy-MM-ddTHH')
            if (-not $usersByDateHour.ContainsKey($dhKey)) {
                $usersByDateHour[$dhKey] = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            }
            [void]$usersByDateHour[$dhKey].Add($uKey)
        }
        $allAuxRows = New-Object 'System.Collections.Generic.List[object]'
        foreach ($n in $gNet) { $allAuxRows.Add($n) }
        foreach ($p in $gPerf) { $allAuxRows.Add($p) }
        foreach ($cp in $gCp) { $allAuxRows.Add($cp) }
        foreach ($ah in $gAh) { $allAuxRows.Add($ah) }
        foreach ($r in $allAuxRows) {
            $ts = Resolve-AvdRowTimestamp -Row $r
            if ($null -ne $ts) {
                [void]$survivingDistinctDays.Add($ts.ToString('yyyy-MM-dd'))
                if ($ts.Hour -ge 7 -and $ts.Hour -le 19) { $survivingPeakHourSeen = $true }
            }
        }

        $peakConcurrency = 0
        $maxByHourOfDay = New-Object int[] 24
        foreach ($dhKey in $usersByDateHour.Keys) {
            $cnt = [int]$usersByDateHour[$dhKey].Count
            if ($cnt -gt $peakConcurrency) { $peakConcurrency = $cnt }
            $hr = [int]$dhKey.Substring(11, 2)
            if ($cnt -gt $maxByHourOfDay[$hr]) { $maxByHourOfDay[$hr] = $cnt }
        }

        if ($peakConcurrency -le 0) {
            $peakConcurrency = [Math]::Max(1, $g.UserCount)
            $hourlyCurve = $defaultHourlyCurve
        } else {
            $hourlyCurve = @()
            for ($h = 0; $h -lt 24; $h++) {
                $ratio = [Math]::Min(1.0, ([double]$maxByHourOfDay[$h] / [double]$peakConcurrency))
                $hourlyCurve += [Math]::Round($ratio, 2)
            }
        }

        # Active sessions per host lookup for host-level Perf normalization
        $activeSessionsByHost = @{}
        foreach ($ah in $gAh) {
            $hk = Resolve-AvdHostShortKey -Value "$(Get-UsageProp -Object $ah -Name 'SessionHostName' -Default '')"
            $act = Get-UsageProp -Object $ah -Name 'ActiveSessions' -Default $null
            if ($hk -ne '' -and $null -ne $act -and "$act" -match '^\d+$' -and [int]"$act" -gt 0) {
                $activeSessionsByHost[$hk] = [int]"$act"
            }
        }
        $defaultSessionsPerHost = [Math]::Max(1.0, [double]$peakConcurrency / [double][Math]::Max(1, $g.HostSet.Count))

        # Logon duration (Started -> ShellReady/RdpShellAppExecuted, fallback TimeToConnectMs)
        $startedByCorr = @{}
        $directTtcSec = New-Object 'System.Collections.Generic.List[double]'
        foreach ($c in $gConns) {
            $cid = "$(Get-UsageProp -Object $c -Name 'CorrelationId' -Default '')".Trim().ToLowerInvariant()
            $state = "$(Get-UsageProp -Object $c -Name 'State' -Default '')".Trim()
            $ts = Resolve-AvdRowTimestamp -Row $c
            if ($cid -ne '' -and $state -ieq 'Started' -and $null -ne $ts) {
                if (-not $startedByCorr.ContainsKey($cid) -or $ts -lt $startedByCorr[$cid]) {
                    $startedByCorr[$cid] = $ts
                }
            }
            $ttcMsRaw = Get-UsageProp -Object $c -Name 'TimeToConnectMs' -Default (Get-UsageProp -Object $c -Name 'ConnectDurationMs' -Default $null)
            if ($null -ne $ttcMsRaw -and "$ttcMsRaw" -ne '') {
                $ttcD = 0.0
                if ([double]::TryParse("$ttcMsRaw", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$ttcD) -and $ttcD -ge 0) {
                    $directTtcSec.Add($ttcD / 1000.0)
                }
            }
        }
        $cpTtcSec = New-Object 'System.Collections.Generic.List[double]'
        foreach ($cp in $gCp) {
            $cid = "$(Get-UsageProp -Object $cp -Name 'CorrelationId' -Default '')".Trim().ToLowerInvariant()
            $cpName = "$(Get-UsageProp -Object $cp -Name 'Name' -Default '')".Trim()
            if ($cpName -notin @('ShellReady', 'RdpShellAppExecuted')) { continue }
            $cpTs = Resolve-AvdRowTimestamp -Row $cp
            if ($cid -ne '' -and $null -ne $cpTs -and $startedByCorr.ContainsKey($cid)) {
                $deltaSec = ($cpTs - $startedByCorr[$cid]).TotalSeconds
                if ($deltaSec -ge 0) { $cpTtcSec.Add($deltaSec) }
            }
        }
        $logonValues = if ($cpTtcSec.Count -gt 0) { $cpTtcSec.ToArray() } else { $directTtcSec.ToArray() }
        $logonDist = Get-AvdUsageDistribution -Values $logonValues -IncludeMetadata:$useMeta

        # RTT from WVDConnectionNetworkData (fallback WVDConnections)
        $rttSamples = New-Object 'System.Collections.Generic.List[double]'
        foreach ($n in $gNet) {
            $rv = Get-UsageProp -Object $n -Name 'EstRoundTripTimeInMs' -Default (Get-UsageProp -Object $n -Name 'RoundTripTimeMs' -Default $null)
            if ($null -ne $rv -and "$rv" -ne '') {
                $rd = 0.0
                if ([double]::TryParse("$rv", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$rd) -and $rd -ge 0) {
                    $rttSamples.Add($rd)
                }
            }
        }
        if ($rttSamples.Count -eq 0) {
            foreach ($c in $gConns) {
                $rv = Get-UsageProp -Object $c -Name 'EstRoundTripTimeInMs' -Default (Get-UsageProp -Object $c -Name 'RoundTripTimeMs' -Default $null)
                if ($null -ne $rv -and "$rv" -ne '') {
                    $rd = 0.0
                    if ([double]::TryParse("$rv", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$rd) -and $rd -ge 0) {
                        $rttSamples.Add($rd)
                    }
                }
            }
        }
        $rttMap = [ordered]@{}
        if ($rttSamples.Count -gt 0) {
            $rttMap[$Region] = Get-AvdUsageDistribution -Values $rttSamples.ToArray() -IncludeMetadata:$useMeta
        }

        # Perf metrics: CPU cores/user, Memory GiB/user (ALWAYS p99 when samples exist), Steady IOPS/user, Storm IOPS/user, Profile Size GiB
        $cpuSamples    = New-Object 'System.Collections.Generic.List[double]'
        $memSamples    = New-Object 'System.Collections.Generic.List[double]'
        $steadySamples = New-Object 'System.Collections.Generic.List[double]'
        $stormSamples  = New-Object 'System.Collections.Generic.List[double]'
        $profSamples   = New-Object 'System.Collections.Generic.List[double]'

        $totalMemMiB = [double]$resolvedSkuSpec.memoryGiB * 1024.0
        $hostVcpu = [double]$resolvedSkuSpec.vcpu

        foreach ($p in $gPerf) {
            $hk = Resolve-AvdHostShortKey -Value "$(Get-UsageProp -Object $p -Name 'Computer' -Default (Get-UsageProp -Object $p -Name 'SessionHostName' -Default ''))"
            $sessOnHost = $defaultSessionsPerHost
            $rowSessRaw = Get-UsageProp -Object $p -Name 'ActiveSessions' -Default (Get-UsageProp -Object $p -Name 'SessionCount' -Default $null)
            if ($null -ne $rowSessRaw -and "$rowSessRaw" -match '^\d+$' -and [int]"$rowSessRaw" -gt 0) {
                $sessOnHost = [double]"$rowSessRaw"
            } elseif ($hk -ne '' -and $activeSessionsByHost.ContainsKey($hk)) {
                $sessOnHost = [double]$activeSessionsByHost[$hk]
            }

            $cntName = "$(Get-UsageProp -Object $p -Name 'CounterName' -Default '')".Trim()
            $valRaw = Get-UsageProp -Object $p -Name 'CounterValue' -Default $null
            $valNum = 0.0
            $hasVal = ($null -ne $valRaw -and [double]::TryParse("$valRaw", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$valNum))

            if ($hasVal -and $cntName -ne '') {
                if ($cntName -eq '% Processor Time' -or $cntName -ieq 'CpuPct') {
                    if ($valNum -ge 0 -and $valNum -le 100) {
                        $cpuSamples.Add((($valNum / 100.0) * $hostVcpu) / $sessOnHost)
                    }
                } elseif ($cntName -in @('Memory Per Session MBytes', 'MemoryPerSessionMiB', 'Working Set - Private')) {
                    if ($valNum -ge 0) {
                        $memSamples.Add($valNum / 1024.0)
                    }
                } elseif ($cntName -in @('Available MBytes', 'Available MBytes Memory')) {
                    if ($valNum -ge 0) {
                        $usedMiB = [Math]::Max(0.0, $totalMemMiB - $valNum)
                        $memSamples.Add(($usedMiB / 1024.0) / $sessOnHost)
                    }
                } elseif ($cntName -in @('Disk Reads/sec', 'Disk Writes/sec', 'ReadIops', 'WriteIops')) {
                    if ($valNum -ge 0) {
                        $steadySamples.Add($valNum / $sessOnHost)
                    }
                }
            }

            # Direct per-user properties if supplied
            foreach ($directMap in @(
                    @{ Prop = 'CpuPerUserCores'; List = $cpuSamples; Scale = 1.0 },
                    @{ Prop = 'MemoryPerUserGiB'; List = $memSamples; Scale = 1.0 },
                    @{ Prop = 'MemoryPerSessionMiB'; List = $memSamples; Scale = (1.0 / 1024.0) },
                    @{ Prop = 'SteadyStateIopsPerUser'; List = $steadySamples; Scale = 1.0 },
                    @{ Prop = 'LogonStormIopsPerUser'; List = $stormSamples; Scale = 1.0 },
                    @{ Prop = 'ProfileSizeGiB'; List = $profSamples; Scale = 1.0 }
                )) {
                $dv = Get-UsageProp -Object $p -Name $directMap.Prop -Default $null
                if ($null -ne $dv -and "$dv" -ne '') {
                    $dd = 0.0
                    if ([double]::TryParse("$dv", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$dd) -and $dd -ge 0) {
                        $directMap.List.Add($dd * $directMap.Scale)
                    }
                }
            }
        }

        $cpuDist    = Get-AvdUsageDistribution -Values $cpuSamples.ToArray() -IncludeMetadata:$useMeta
        $memDist    = Get-AvdUsageDistribution -Values $memSamples.ToArray() -IncludeP99 -IncludeMetadata:$useMeta
        $steadyDist = Get-AvdUsageDistribution -Values $steadySamples.ToArray() -IncludeMetadata:$useMeta
        $stormDist  = Get-AvdUsageDistribution -Values $stormSamples.ToArray() -IncludeMetadata:$useMeta
        $profDist   = Get-AvdUsageDistribution -Values $profSamples.ToArray() -IncludeMetadata:$useMeta

        $groupsOut.Add([ordered]@{
            id                     = $grpId
            sourcePoolId           = $g.PoolId
            userCount              = $g.UserCount
            peakConcurrency        = $peakConcurrency
            hourlyConcurrency      = $hourlyCurve
            cpuPerUserCores        = $cpuDist
            memoryPerUserGiB       = $memDist
            steadyStateIopsPerUser = $steadyDist
            logonStormIopsPerUser  = $stormDist
            profileSizeGiB         = $profDist
            logonDurationSeconds   = $logonDist
            gpuRequired            = ($GpuRequired.IsPresent -or $isGpuFromSizes)
            needsLocalAdmin        = $false
            rttMsByRegion          = $rttMap
        })
    }

    $gateDaysObserved = [Math]::Max(1, [Math]::Min($LookbackDays, $survivingDistinctDays.Count))
    $gateCoveragePct = [Math]::Round([Math]::Min(100.0, ($gateDaysObserved * 100.0) / [double]$LookbackDays), 1)
    $gatePeakIncluded = $survivingPeakHourSeen
    $gateSampleN = [int]$survivingRowCount
    $gatePassed = ($gateDaysObserved -ge 14 -and $gateCoveragePct -ge 80.0 -and $gatePeakIncluded -and (-not $hasOverQuotaEvent) -and ($gateSampleN -gt 0))
}

$measurementGate = [ordered]@{
    windowStart     = $windowStartDt.ToString('yyyy-MM-dd')
    windowEnd       = $windowEndDt.ToString('yyyy-MM-dd')
    daysObserved    = [int]$gateDaysObserved
    coveragePercent = [double]$gateCoveragePct
    peakIncluded    = [bool]$gatePeakIncluded
    passed          = [bool]$gatePassed
}
if ($schemaCaps.GateHasN) {
    $measurementGate['n'] = [int]$gateSampleN
}
if ($schemaCaps.GateHasQuantileMethod) {
    $measurementGate['quantileMethod'] = 'linear-r7-inclusive'
}
if ($schemaCaps.GateHasWindowDays) {
    $measurementGate['windowDays'] = [int]$LookbackDays
}
if ($schemaCaps.GateHasWindowStartUtc) {
    $measurementGate['windowStartUtc'] = $windowStartDt.ToString('yyyy-MM-ddTHH:mm:ssZ')
}
if ($schemaCaps.GateHasWindowEndUtc) {
    $measurementGate['windowEndUtc'] = $windowEndDt.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

$payload = [ordered]@{
    schema       = 'avd-measured-usage/v1'
    estate       = $EstateId
    generatedUtc = $nowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
    tier         = 'tier-2-insights'
    producer     = [ordered]@{
        name    = 'Export-AvdInsightsUsage.ps1'
        version = $producerVersion
    }
    measurementGate = $measurementGate
    groups          = @($groupsOut.ToArray())
}
if ($schemaCaps.HasSuppressedSmallCohorts) {
    $payload['hasSuppressedSmallCohorts'] = [bool]$hasSuppressedSmallCohorts
}

$knownNamesList = New-Object 'System.Collections.Generic.List[string]'
foreach ($kn in $extraNamesSet) { $knownNamesList.Add("$kn") }
$leaks = @(Find-AvdBenchmarkLeak -Node $payload -KnownNames $knownNamesList.ToArray())
if ($leaks.Count -gt 0) {
    throw "Exported measured-usage JSON failed leak check: $($leaks -join '; ')"
}

$jsonText = $payload | ConvertTo-Json -Depth 10

if ((Test-Path -LiteralPath $resolvedSchemaPath) -and (Get-Command Test-Json -ErrorAction SilentlyContinue)) {
    $schemaErrs = $null
    if (-not (Test-Json -Json $jsonText -SchemaFile $resolvedSchemaPath -ErrorVariable schemaErrs -ErrorAction SilentlyContinue)) {
        throw "Exported measured-usage JSON failed Contract C27 schema validation: $schemaErrs"
    }
}

if ($OutputPath -ne '') {
    $outFull = [System.IO.Path]::GetFullPath($OutputPath)
    $parentDir = Split-Path -Parent $outFull
    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
        $null = New-Item -ItemType Directory -Path $parentDir -Force
    }
    [System.IO.File]::WriteAllText($outFull, ($jsonText -replace "`r`n", "`n") + "`n", (New-Object System.Text.UTF8Encoding $false))
    if (-not $PassThru) {
        Write-Output $outFull
    }
}

if ($PassThru -or $OutputPath -eq '') {
    Write-Output ([pscustomobject]$payload)
}
