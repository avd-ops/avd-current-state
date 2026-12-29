#requires -Version 5.1
# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.
<#
.SYNOPSIS
    Phase 0 read-only AVD Insights correlation KQL pack, KQL input validation,
    quota-headroom checks, and deterministic multi-factor attribution helpers.
#>

Set-StrictMode -Version Latest

function Get-DiagProp {
    param(
        [AllowNull()] $Object,
        [Parameter(Mandatory)] [string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        foreach ($k in $Object.Keys) {
            if ("$k" -ieq $Name) { return $Object[$k] }
        }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    foreach ($p in $Object.PSObject.Properties) {
        if ($p.Name -ieq $Name) { return $p.Value }
    }
    return $Default
}

function Test-AvdKqlFilterValue {
    <#
    .SYNOPSIS
        Validates a KQL filter value before base64 literal encoding or GUID equality check.
    #>
    param(
        [Parameter(Mandatory)] [string]$Value,
        [ValidateSet('CorrelationId', 'Identifier')] [string]$Kind = 'Identifier'
    )
    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw "KQL filter value ($Kind) cannot be empty."
    }
    if ($Value.Length -gt 256) {
        throw "KQL filter value ($Kind) exceeds 256 characters."
    }
    if ($Value -match '[\x00-\x1F\x7F]') {
        throw "KQL filter value ($Kind) contains disallowed control characters."
    }
    if ($Kind -eq 'CorrelationId') {
        if ($Value -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
            throw "CorrelationId '$Value' is not a valid GUID."
        }
    } else {
        if ($Value -match "['"";]|//|\|\s*(?:union|search|invoke|evaluate|externaldata)\b") {
            throw "KQL filter value '$Value' contains disallowed KQL syntax characters."
        }
    }
    return $true
}

function ConvertTo-AvdKqlBase64Filter {
    <#
    .SYNOPSIS
        Validates a filter string and emits a safe KQL base64_decode_tostring('<b64>') comparison expression.
    #>
    param(
        [Parameter(Mandatory)] [string]$Column,
        [Parameter(Mandatory)] [string]$Value,
        [ValidateSet('Equals', 'EqualsInsensitive', 'ContainsInsensitive')] [string]$Operator = 'EqualsInsensitive'
    )
    if ($Column -notmatch '^[A-Za-z_][A-Za-z0-9_]{0,63}$') {
        throw "Invalid KQL column name: $Column"
    }
    $null = Test-AvdKqlFilterValue -Value $Value -Kind 'Identifier'
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Value))
    $opToken = switch ($Operator) {
        'Equals' { '==' }
        'EqualsInsensitive' { '=~' }
        'ContainsInsensitive' { 'contains' }
    }
    return "$Column $opToken base64_decode_tostring('$b64')"
}

function Get-AvdInsightsDiagnosticQuerySet {
    <#
    .SYNOPSIS
        Returns the 3 consolidated read-only Analytics-plan KQL queries for Phase 0 AVD Insights triage.
    #>
    param(
        [ValidateRange(1, 90)] [int]$LookbackDays = 7,
        [string]$HostPoolResourceId = '',
        [string]$UserName = '',
        [string]$CorrelationId = '',
        [switch]$IncludePerf,
        [ValidateRange(0, 500000)] [int]$MaxRows = 0
    )

    $poolClause = ''
    if (-not [string]::IsNullOrWhiteSpace($HostPoolResourceId)) {
        $poolExpr = ConvertTo-AvdKqlBase64Filter -Column '_ResourceId' -Value $HostPoolResourceId -Operator 'EqualsInsensitive'
        $poolClause = "`n| where $poolExpr"
    }
    $userClause = ''
    if (-not [string]::IsNullOrWhiteSpace($UserName)) {
        $userExpr = ConvertTo-AvdKqlBase64Filter -Column 'UserName' -Value $UserName -Operator 'EqualsInsensitive'
        $userClause = "`n| where $userExpr"
    }
    $corrClause = ''
    if (-not [string]::IsNullOrWhiteSpace($CorrelationId)) {
        $null = Test-AvdKqlFilterValue -Value $CorrelationId -Kind 'CorrelationId'
        $corrClause = "`n| where CorrelationId == '$($CorrelationId.ToLowerInvariant())'"
    }

    $q1 = @"
let lookback = ago($($LookbackDays)d);
let quotaEvents = _LogOperation
| where TimeGenerated > ago(24h)
| where Category =~ 'Ingestion' and (Detail contains 'OverQuota' or Operation == 'Data collection stopped')
| summarize QuotaEventCount = count();
let started = WVDConnections
| where TimeGenerated > lookback$poolClause$userClause$corrClause
| where State == 'Started'
| summarize StartTime = min(TimeGenerated), UserName = take_any(UserName), SessionHostName = take_any(SessionHostName), HostPoolResourceId = take_any(_ResourceId), ClientType = take_any(ClientType), ClientVersion = take_any(ClientVersion), ClientOS = take_any(ClientOS) by CorrelationId;
let connected = WVDConnections
| where TimeGenerated > lookback$poolClause$userClause$corrClause
| where State == 'Connected'
| summarize ConnectedTime = min(TimeGenerated), TransportType = take_any(TransportType), UdpUse = take_any(UdpUse) by CorrelationId;
let completed = WVDConnections
| where TimeGenerated > lookback$poolClause$userClause$corrClause
| where State == 'Completed'
| summarize CompletedTime = max(TimeGenerated) by CorrelationId;
let checkpoints = WVDCheckpoints
| where TimeGenerated > lookback$corrClause
| where Name in ('ShellReady', 'RdpShellAppExecuted')
| summarize CheckpointTime = min(TimeGenerated), CheckpointName = take_any(Name) by CorrelationId;
let errs = WVDErrors
| where TimeGenerated > lookback$corrClause
| summarize HasError = count() > 0, ServiceError = max(toint(ServiceError)) == 1, CodeSymbolic = take_any(CodeSymbolic) by CorrelationId;
started
| join kind=leftouter connected on CorrelationId
| join kind=leftouter completed on CorrelationId
| join kind=leftouter checkpoints on CorrelationId
| join kind=leftouter errs on CorrelationId
| extend TimeToConnectMs = iff(isnotempty(CheckpointTime) and CheckpointTime >= StartTime, datetime_diff('millisecond', CheckpointTime, StartTime), real(null)),
         SessionStatus = case(isnotempty(CompletedTime), 'completed', isnotempty(ConnectedTime), 'active', coalesce(HasError, false), 'failed', datetime_diff('minute', now(), StartTime) >= 15, 'connect_not_established', 'connecting'),
         QuotaEventCount = toscalar(quotaEvents)
| project CorrelationId, HostPoolResourceId, SessionHostName, UserName, ClientType, ClientVersion, ClientOS, TransportType, UdpUse, StartTime, ConnectedTime, CompletedTime, CheckpointName, TimeToConnectMs, SessionStatus, HasError, ServiceError, CodeSymbolic, QuotaEventCount
"@

    $perfBlock = if ($IncludePerf) {
        @"
let hostPerf = Perf
| where TimeGenerated > lookback
| where (ObjectName =~ 'User Input Delay per Session' and CounterName =~ 'Max Input Delay')
     or (ObjectName =~ 'User Input Delay per Process' and CounterName =~ 'Max Input Delay')
     or (ObjectName =~ 'Processor Information' and CounterName =~ '% Processor Time' and InstanceName == '_Total')
     or (ObjectName =~ 'Memory' and CounterName =~ 'Available MBytes')
     or (ObjectName =~ 'LogicalDisk' and CounterName =~ 'Avg. Disk Queue Length' and InstanceName == 'C:')
| summarize InputDelayMaxMs = maxif(CounterValue, ObjectName =~ 'User Input Delay per Session'),
            CpuMaxPct = maxif(CounterValue, CounterName =~ '% Processor Time'),
            AvailMemMinMb = minif(CounterValue, CounterName =~ 'Available MBytes'),
            DiskQueueMax = maxif(CounterValue, CounterName =~ 'Avg. Disk Queue Length') by HostKey = tolower(tostring(split(Computer, '.')[0])), bin(TimeGenerated, 1m);
"@
    } else {
        @"
let hostPerf = datatable(HostKey:string, TimeGenerated:datetime, InputDelayMaxMs:real, CpuMaxPct:real, AvailMemMinMb:real, DiskQueueMax:real)[];
"@
    }

    $q2 = @"
let lookback = ago($($LookbackDays)d);
let conns = WVDConnections
| where TimeGenerated > lookback$poolClause$userClause$corrClause
| where State == 'Connected'
| summarize StartTime = min(TimeGenerated), UserName = take_any(UserName), SessionHostName = take_any(SessionHostName), HostPoolResourceId = take_any(_ResourceId), TransportType = take_any(TransportType), UdpUse = take_any(UdpUse), HostKey = tolower(tostring(split(split(take_any(SessionHostName), '/')[-1], '.')[0])) by CorrelationId;
let net = WVDConnectionNetworkData
| where TimeGenerated > lookback$corrClause
| summarize RttP95Ms = percentile(EstRoundTripTimeInMs, 95), BandwidthMinKBps = min(EstAvailableBandwidthKBps) by CorrelationId;
let gfx = WVDConnectionGraphicsDataPreview
| where TimeGenerated > lookback$corrClause
| summarize EndToEndDelayMaxMs = max(EndToEndDelayInMs), EncodingDelayMaxMs = max(EncodingDelayOnServerInMs), ClientDecodeRenderMaxMs = max(DecodingTimeOnClientInMs + RenderingTimeOnClientInMs), ServerSkippedMaxPct = max(ServerSkippedFramesPercentage), NetworkSkippedMaxPct = max(NetworkSkippedFramesPercentage), ClientSkippedMaxPct = max(ClientSkippedFramesPercentage) by CorrelationId;
let errs = WVDErrors
| where TimeGenerated > lookback$corrClause
| summarize ErrorCount = count(), ServiceError = max(toint(ServiceError)) == 1, CodeSymbolic = take_any(CodeSymbolic) by CorrelationId;
$perfBlock
conns
| join kind=leftouter net on CorrelationId
| join kind=leftouter gfx on CorrelationId
| join kind=leftouter errs on CorrelationId
| extend TimeBin = bin(StartTime, 1m)
| join kind=leftouter hostPerf on HostKey, `$left.TimeBin == `$right.TimeGenerated
| project CorrelationId, HostPoolResourceId, SessionHostName, UserName, TransportType, UdpUse, RttP95Ms, BandwidthMinKBps, EndToEndDelayMaxMs, EncodingDelayMaxMs, ClientDecodeRenderMaxMs, ServerSkippedMaxPct, NetworkSkippedMaxPct, ClientSkippedMaxPct, ErrorCount, ServiceError, CodeSymbolic, InputDelayMaxMs, CpuMaxPct, AvailMemMinMb, DiskQueueMax
"@

    $q3 = @"
let lookback = ago($($LookbackDays)d);
union isfuzzy=false
  (WVDConnections | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDCheckpoints | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDErrors | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDConnectionNetworkData | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDConnectionGraphicsDataPreview | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDAgentHealthStatus | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = '')
| summarize BillableBytes = sum(_BilledSize), RecordCount = count() by Type, CounterName
| extend IngestedGbPerDay = round((BillableBytes / 1073741824.0) / $($LookbackDays).0, 4)
| sort by BillableBytes desc
"@

    if ($IncludePerf) {
        $q3 = @"
let lookback = ago($($LookbackDays)d);
union isfuzzy=false
  (WVDConnections | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDCheckpoints | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDErrors | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDConnectionNetworkData | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDConnectionGraphicsDataPreview | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (WVDAgentHealthStatus | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = ''),
  (Perf | where TimeGenerated > lookback | where _IsBillable == true | project Type, _BilledSize, CounterName = strcat(ObjectName, '\\', CounterName))
| summarize BillableBytes = sum(_BilledSize), RecordCount = count() by Type, CounterName
| extend IngestedGbPerDay = round((BillableBytes / 1073741824.0) / $($LookbackDays).0, 4)
| sort by BillableBytes desc
"@
    }

    if ($MaxRows -gt 0) {
        $q1 = "$q1`n| take $MaxRows"
        $q2 = "$q2`n| take $MaxRows"
        $q3 = "$q3`n| take $MaxRows"
    }

    return [ordered]@{
        TimeToConnectAndCoverage = $q1
        AttributionAndClustering = $q2
        IngestionCostAudit       = $q3
    }
}

function Get-AvdInsightsUsageQuerySet {
    <#
    .SYNOPSIS
        Returns bounded, parameterized read-only Analytics-plan KQL queries for Export-AvdInsightsUsage.ps1.
    #>
    param(
        [ValidateRange(7, 90)] [int]$LookbackDays = 21,
        [ValidateRange(100, 500000)] [int]$MaxRows = 50000,
        [string]$HostPoolResourceId = ''
    )

    $poolClause = ''
    if (-not [string]::IsNullOrWhiteSpace($HostPoolResourceId)) {
        $poolExpr = ConvertTo-AvdKqlBase64Filter -Column '_ResourceId' -Value $HostPoolResourceId -Operator 'EqualsInsensitive'
        $poolClause = "`n| where $poolExpr"
    }

    $d = "$($LookbackDays)d"
    return [ordered]@{
        WVDConnections = @"
WVDConnections
| where TimeGenerated >= ago($d)$poolClause
| project TimeGenerated, CorrelationId, State, SessionHostName, UserName, TransportType, UdpUse, TimeToConnectMs, _ResourceId
| take $MaxRows
"@
        WVDConnectionNetworkData = @"
WVDConnectionNetworkData
| where TimeGenerated >= ago($d)
| project TimeGenerated, CorrelationId, EstRoundTripTimeInMs, EstAvailableBandwidthKBps
| take $MaxRows
"@
        WVDCheckpoints = @"
WVDCheckpoints
| where TimeGenerated >= ago($d)
| where Name in ('ShellReady', 'RdpShellAppExecuted')
| project TimeGenerated, CorrelationId, Name
| take $MaxRows
"@
        Perf = @"
Perf
| where TimeGenerated >= ago($d)
| where ObjectName in ('Processor Information', 'Processor', 'Memory', 'LogicalDisk', 'PhysicalDisk', 'User Input Delay per Session', 'User Input Delay per Process')
| project TimeGenerated, Computer, ObjectName, CounterName, InstanceName, CounterValue
| take $MaxRows
"@
        WVDAgentHealthStatus = @"
WVDAgentHealthStatus
| where TimeGenerated >= ago($d)$poolClause
| project TimeGenerated, SessionHostName, Status, ActiveSessions, _ResourceId
| take $MaxRows
"@
        _LogOperation = @"
_LogOperation
| where TimeGenerated >= ago($d)
| where Category =~ 'Ingestion' and (Detail contains 'OverQuota' or Operation == 'Data collection stopped')
| summarize QuotaEventCount = count()
| take $MaxRows
"@
    }
}

function Test-AvdInsightsPerfQuotaHeadroom {
    <#
    .SYNOPSIS
        Computes pinned Learn Perf ingestion (hosts * 90-130 MB/day) + measured WVD* volume against dailyQuotaGb.
    #>
    param(
        [Parameter(Mandatory)] [ValidateRange(0, 100000)] [int]$HostCount,
        [AllowNull()] [nullable[double]]$DailyQuotaGb = $null,
        [ValidateRange(0.0, 10000.0)] [double]$MeasuredWvdGbPerDay = 0.0
    )
    $perfLowGb = [math]::Round(($HostCount * 90.0) / 1024.0, 4)
    $perfHighGb = [math]::Round(($HostCount * 130.0) / 1024.0, 4)
    $totalHighGb = [math]::Round($perfHighGb + $MeasuredWvdGbPerDay, 4)

    if ($null -eq $DailyQuotaGb) {
        return [ordered]@{
            status             = 'unknown'
            exceeds80PctCap    = $false
            perfEstimateLowGb  = $perfLowGb
            perfEstimateHighGb = $perfHighGb
            totalEstimateGb    = $totalHighGb
            dailyQuotaGb       = $null
        }
    }
    if ([double]$DailyQuotaGb -lt 0) {
        return [ordered]@{
            status             = 'uncapped'
            exceeds80PctCap    = $false
            perfEstimateLowGb  = $perfLowGb
            perfEstimateHighGb = $perfHighGb
            totalEstimateGb    = $totalHighGb
            dailyQuotaGb       = [double]$DailyQuotaGb
        }
    }
    $capThreshold = [double]$DailyQuotaGb * 0.80
    $exceeds80 = ($totalHighGb -gt $capThreshold)
    $status = if ($totalHighGb -gt [double]$DailyQuotaGb) { 'exceeds-cap' } elseif ($exceeds80) { 'warn-above-80pct' } else { 'within-cap' }
    return [ordered]@{
        status             = $status
        exceeds80PctCap    = $exceeds80
        perfEstimateLowGb  = $perfLowGb
        perfEstimateHighGb = $perfHighGb
        totalEstimateGb    = $totalHighGb
        dailyQuotaGb       = [double]$DailyQuotaGb
    }
}

function Get-AvdMedianAndMad {
    param([double[]]$Values)
    $sorted = @($Values | Sort-Object)
    $n = $sorted.Count
    if ($n -eq 0) { return $null }
    $mid = [int][math]::Floor($n / 2)
    $median = if (($n % 2) -eq 1) { [double]$sorted[$mid] } else { ([double]$sorted[$mid - 1] + [double]$sorted[$mid]) / 2.0 }
    $devs = @($sorted | ForEach-Object { [math]::Abs($_ - $median) } | Sort-Object)
    $mad = if (($n % 2) -eq 1) { [double]$devs[$mid] } else { ([double]$devs[$mid - 1] + [double]$devs[$mid]) / 2.0 }
    $p95 = if ($n -ge 100) {
        $idx = [math]::Min($n - 1, [int][math]::Ceiling(0.95 * $n) - 1)
        [math]::Round([double]$sorted[$idx], 2)
    } else {
        $null
    }
    return [ordered]@{
        n      = $n
        median = [math]::Round($median, 2)
        mad    = [math]::Round($mad, 2)
        p95    = $p95
    }
}

function Resolve-AvdInsightsAttribution {
    <#
    .SYNOPSIS
        Deterministic Phase 0 analyzer implementing ordered multi-factor lag attribution,
        telemetryCoverage, baseline floor checks, and blast-radius clustering over synthetic or exported rows.
    #>
    param(
        [object[]]$Connections = @(),
        [object[]]$Checkpoints = @(),
        [object[]]$Errors = @(),
        [object[]]$NetworkData = @(),
        [object[]]$GraphicsData = @(),
        [object[]]$AgentHealth = @(),
        [object[]]$Autoscale = @(),
        [object[]]$Perf = @(),
        [AllowNull()] $LogOperation = $null,
        [AllowNull()] $ControlPlaneFacts = $null,
        [bool]$ShortpathExpected = $false,
        [bool]$LowFrameRate = $true,
        [nullable[datetime]]$ReferenceUtc = $null
    )

    $nowUtc = if ($null -ne $ReferenceUtc) { ([datetime]$ReferenceUtc).ToUniversalTime() } else { [datetime]::UtcNow }

    # 1. Coverage & quotaState
    $quotaState = 'unknown'
    $wvdDiag = if (@($Connections).Count -gt 0 -or @($Errors).Count -gt 0 -or @($NetworkData).Count -gt 0) { 'ok' } else { 'missing' }
    if ($null -ne $LogOperation) {
        $readable = Get-DiagProp $LogOperation 'readable' $true
        $overQuota = Get-DiagProp $LogOperation 'overQuota' $false
        $events = Get-DiagProp $LogOperation 'events' 0
        if ($readable -eq $false) {
            $quotaState = 'unknown'
        } elseif ($overQuota -eq $true -or [int]$events -gt 0) {
            $quotaState = 'over_quota'
            $wvdDiag = 'over_quota'
        } else {
            $quotaState = 'ok'
        }
    }

    $hasInputDelay = $false
    $hasDiskOrCpu = $false
    foreach ($p in @($Perf | Where-Object { $null -ne $_ })) {
        $obj = "$(Get-DiagProp $p 'ObjectName' '')".Trim()
        $cnt = "$(Get-DiagProp $p 'CounterName' '')".Trim()
        if ($obj -match '(?i)User Input Delay' -or $cnt -match '(?i)Input Delay') { $hasInputDelay = $true }
        if ($cnt -in @('% Processor Time', 'Available MBytes', 'Avg. Disk Queue Length')) { $hasDiskOrCpu = $true }
    }
    $amaHostPerf = if (@($Perf).Count -eq 0) { 'missing' } elseif ($hasInputDelay -and $hasDiskOrCpu) { 'ok' } else { 'partial' }

    $graphicsCategoryConfirmed = $false
    if ($null -ne $ControlPlaneFacts) {
        $gEnabled = Get-DiagProp $ControlPlaneFacts 'graphicsDiagnosticsEnabled' $false
        $cats = @(Get-DiagProp $ControlPlaneFacts 'enabledLogCategories' @())
        if ($gEnabled -eq $true -or ($cats -contains 'ConnectionGraphicsData') -or ($cats -contains 'allLogs')) {
            $graphicsCategoryConfirmed = $true
        }
    }
    $graphicsPreview = if (@($GraphicsData).Count -gt 0) {
        'active'
    } elseif ($graphicsCategoryConfirmed) {
        'no_degraded_events_observed'
    } else {
        'disabled_unverified'
    }

    $coverage = [ordered]@{
        wvdDiagnostics    = $wvdDiag
        amaHostPerf       = $amaHostPerf
        graphicsPreview   = $graphicsPreview
        quotaState        = $quotaState
        controlPlaneFacts = if ($null -ne $ControlPlaneFacts) { 'attached' } else { 'none' }
    }

    # Index auxiliary tables by CorrelationId
    $netByCorr = @{}
    foreach ($n in @($NetworkData | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-DiagProp $n 'CorrelationId' '')".Trim().ToLowerInvariant()
        if ($cid) {
            if (-not $netByCorr.ContainsKey($cid)) { $netByCorr[$cid] = New-Object System.Collections.Generic.List[object] }
            $netByCorr[$cid].Add($n)
        }
    }
    $gfxByCorr = @{}
    foreach ($g in @($GraphicsData | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-DiagProp $g 'CorrelationId' '')".Trim().ToLowerInvariant()
        if ($cid) {
            if (-not $gfxByCorr.ContainsKey($cid)) { $gfxByCorr[$cid] = New-Object System.Collections.Generic.List[object] }
            $gfxByCorr[$cid].Add($g)
        }
    }
    $errByCorr = @{}
    foreach ($e in @($Errors | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-DiagProp $e 'CorrelationId' '')".Trim().ToLowerInvariant()
        if ($cid) {
            if (-not $errByCorr.ContainsKey($cid)) { $errByCorr[$cid] = New-Object System.Collections.Generic.List[object] }
            $errByCorr[$cid].Add($e)
        }
    }
    $cpByCorr = @{}
    foreach ($cp in @($Checkpoints | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-DiagProp $cp 'CorrelationId' '')".Trim().ToLowerInvariant()
        $cpName = "$(Get-DiagProp $cp 'Name' '')".Trim()
        if ($cid -and $cpName -in @('ShellReady', 'RdpShellAppExecuted')) {
            if (-not $cpByCorr.ContainsKey($cid)) { $cpByCorr[$cid] = New-Object System.Collections.Generic.List[object] }
            $cpByCorr[$cid].Add($cp)
        }
    }

    $unhealthyHosts = @{}
    foreach ($ah in @($AgentHealth | Where-Object { $null -ne $_ })) {
        $status = "$(Get-DiagProp $ah 'Status' (Get-DiagProp $ah 'HealthStatus' ''))".Trim()
        $hn = (("$(Get-DiagProp $ah 'SessionHostName' '')".Trim() -split '/')[-1] -split '\.')[0].ToLowerInvariant()
        if ($hn -and $status -in @('Unavailable', 'Shutdown', 'Disconnected', 'Upgrading', 'UpgradeFailed', 'Unhealthy')) {
            $unhealthyHosts[$hn] = $true
        }
    }

    $hasAutoscaleShortfall = $false
    foreach ($as in @($Autoscale | Where-Object { $null -ne $_ })) {
        $shortfall = Get-DiagProp $as 'InsufficientCapacity' $false
        $msg = "$(Get-DiagProp $as 'ResultType' (Get-DiagProp $as 'Message' ''))"
        if ($shortfall -eq $true -or $msg -match '(?i)insufficient|capacity') {
            $hasAutoscaleShortfall = $true
        }
    }

    # Build session map by CorrelationId
    $sessions = @{}
    foreach ($c in @($Connections | Where-Object { $null -ne $_ })) {
        $cid = "$(Get-DiagProp $c 'CorrelationId' '')".Trim().ToLowerInvariant()
        if (-not $cid) { continue }
        if (-not $sessions.ContainsKey($cid)) {
            $sessions[$cid] = [ordered]@{
                correlationId      = $cid
                hostPoolResourceId = "$(Get-DiagProp $c '_ResourceId' '')".Trim()
                sessionHostName    = "$(Get-DiagProp $c 'SessionHostName' '')".Trim()
                userName           = "$(Get-DiagProp $c 'UserName' '')".Trim()
                transportType      = "$(Get-DiagProp $c 'TransportType' '')".Trim()
                startTime          = $null
                hasStarted         = $false
                hasConnected       = $false
                hasCompleted       = $false
                isReconnect        = [bool](Get-DiagProp $c 'IsReconnect' $false)
                timeToConnectMs    = $null
            }
        }
        $s = $sessions[$cid]
        $st = "$(Get-DiagProp $c 'State' '')".Trim()
        $tsRaw = Get-DiagProp $c 'TimeGenerated'
        $ts = [datetime]::MinValue
        if ($tsRaw -is [datetime]) {
            $ts = $tsRaw.ToUniversalTime()
        } elseif ($null -ne $tsRaw -and [datetime]::TryParse("$tsRaw", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$ts)) {
            $ts = $ts.ToUniversalTime()
        }
        if ($st -ieq 'Started') {
            $s.hasStarted = $true
            if ($ts -gt [datetime]::MinValue -and ($null -eq $s.startTime -or $ts -lt $s.startTime)) { $s.startTime = $ts }
        } elseif ($st -ieq 'Connected') {
            $s.hasConnected = $true
        } elseif ($st -ieq 'Completed') {
            $s.hasCompleted = $true
        }
        $tr = "$(Get-DiagProp $c 'TransportType' '')".Trim()
        if ($tr) { $s.transportType = $tr }
        $sh = "$(Get-DiagProp $c 'SessionHostName' '')".Trim()
        if ($sh) { $s.sessionHostName = $sh }
        $hp = "$(Get-DiagProp $c '_ResourceId' '')".Trim()
        if ($hp) { $s.hostPoolResourceId = $hp }
        $un = "$(Get-DiagProp $c 'UserName' '')".Trim()
        if ($un) { $s.userName = $un }
    }

    # Include standalone error correlations even if WVDConnections row is missing
    foreach ($cid in $errByCorr.Keys) {
        if (-not $sessions.ContainsKey($cid)) {
            $firstErr = $errByCorr[$cid][0]
            $sessions[$cid] = [ordered]@{
                correlationId      = $cid
                hostPoolResourceId = "$(Get-DiagProp $firstErr '_ResourceId' '')".Trim()
                sessionHostName    = "$(Get-DiagProp $firstErr 'SessionHostName' '')".Trim()
                userName           = "$(Get-DiagProp $firstErr 'UserName' '')".Trim()
                transportType      = ''
                startTime          = $null
                hasStarted         = $true
                hasConnected       = $false
                hasCompleted       = $false
                isReconnect        = $false
                timeToConnectMs    = $null
            }
        }
    }

    # Host-level Perf rollups
    $hostPerf = @{}
    foreach ($p in @($Perf | Where-Object { $null -ne $_ })) {
        $comp = (("$(Get-DiagProp $p 'Computer' '')".Trim() -split '/')[-1] -split '\.')[0].ToLowerInvariant()
        if (-not $comp) { continue }
        if (-not $hostPerf.ContainsKey($comp)) {
            $hostPerf[$comp] = @{ inputDelayMax = $null; cpuMax = $null; availMemMin = $null; diskQueueMax = $null }
        }
        $hp = $hostPerf[$comp]
        $obj = "$(Get-DiagProp $p 'ObjectName' '')".Trim()
        $cnt = "$(Get-DiagProp $p 'CounterName' '')".Trim()
        $valRaw = Get-DiagProp $p 'CounterValue'
        $val = 0.0
        if ($null -eq $valRaw -or -not [double]::TryParse("$valRaw", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$val)) { continue }
        if ($obj -match '(?i)User Input Delay per Session' -or $cnt -ieq 'InputDelayMs') {
            if ($null -eq $hp.inputDelayMax -or $val -gt $hp.inputDelayMax) { $hp.inputDelayMax = $val }
        } elseif ($cnt -eq '% Processor Time') {
            if ($null -eq $hp.cpuMax -or $val -gt $hp.cpuMax) { $hp.cpuMax = $val }
        } elseif ($cnt -in @('Available MBytes', 'Available MBytes Memory')) {
            if ($null -eq $hp.availMemMin -or $val -lt $hp.availMemMin) { $hp.availMemMin = $val }
        } elseif ($cnt -eq 'Avg. Disk Queue Length') {
            if ($null -eq $hp.diskQueueMax -or $val -gt $hp.diskQueueMax) { $hp.diskQueueMax = $val }
        }
    }

    $dropThreshold = if ($LowFrameRate) { 10.0 } else { 20.0 }
    $ttcNewSamples = New-Object System.Collections.Generic.List[double]
    $sessionVerdicts = New-Object System.Collections.Generic.List[object]

    foreach ($cid in @($sessions.Keys | Sort-Object)) {
        $s = $sessions[$cid]
        $hostKey = (($s.sessionHostName -split '/')[-1] -split '\.')[0].ToLowerInvariant()

        # Time to connect via WVDCheckpoints (Started -> ShellReady / RdpShellAppExecuted)
        if ($cpByCorr.ContainsKey($cid) -and $null -ne $s.startTime) {
            foreach ($cp in $cpByCorr[$cid]) {
                $cpRaw = Get-DiagProp $cp 'TimeGenerated'
                $cpTs = [datetime]::MinValue
                if ($cpRaw -is [datetime]) { $cpTs = $cpRaw.ToUniversalTime() }
                elseif ($null -ne $cpRaw -and [datetime]::TryParse("$cpRaw", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$cpTs)) { $cpTs = $cpTs.ToUniversalTime() }
                if ($cpTs -ge $s.startTime) {
                    $ms = ($cpTs - $s.startTime).TotalMilliseconds
                    if ($null -eq $s.timeToConnectMs -or $ms -lt $s.timeToConnectMs) { $s.timeToConnectMs = [math]::Round($ms, 2) }
                }
            }
            if ($null -ne $s.timeToConnectMs -and -not $s.isReconnect) {
                $ttcNewSamples.Add([double]$s.timeToConnectMs)
            }
        }

        $hasErr = $errByCorr.ContainsKey($cid)
        $sessionStatus = if ($s.hasCompleted) {
            'completed'
        } elseif ($s.hasConnected) {
            'active'
        } elseif ($hasErr) {
            'failed'
        } elseif ($s.hasStarted -and $null -ne $s.startTime -and ($nowUtc - $s.startTime).TotalMinutes -ge 15.0) {
            'connect_not_established'
        } else {
            'connecting'
        }

        $pinnedBuckets = New-Object System.Collections.Generic.List[string]
        $secondary = New-Object System.Collections.Generic.List[string]

        # 1. ControlPlaneOrService
        $codeSymbolic = ''
        $serviceError = $false
        if ($hasErr) {
            [void]$pinnedBuckets.Add('ControlPlaneOrService')
            $e0 = $errByCorr[$cid][0]
            $codeSymbolic = "$(Get-DiagProp $e0 'CodeSymbolic' '')".Trim()
            $serviceError = [bool](Get-DiagProp $e0 'ServiceError' $false)
            [void]$secondary.Add("pinned:WVDErrors($codeSymbolic,ServiceError=$serviceError)")
        }
        if ($hostKey -and $unhealthyHosts.ContainsKey($hostKey)) {
            if ($pinnedBuckets -notcontains 'ControlPlaneOrService') { [void]$pinnedBuckets.Add('ControlPlaneOrService') }
            [void]$secondary.Add('pinned:WVDAgentHealthStatus(unhealthy)')
        }
        if ($sessionStatus -eq 'connect_not_established') {
            [void]$secondary.Add('assumption:connect_not_established(>15m_without_Connected)')
        }
        if ($hasAutoscaleShortfall) {
            [void]$secondary.Add('assumption:WVDAutoscaleEvaluationPooled(capacity_shortfall)')
        }

        # 2. NetworkBound (evaluated before HostBound)
        $maxRtt = 0.0
        $minBw = $null
        if ($netByCorr.ContainsKey($cid)) {
            foreach ($n in $netByCorr[$cid]) {
                $rRaw = Get-DiagProp $n 'EstRoundTripTimeInMs'
                $rVal = 0.0
                if ($null -ne $rRaw -and [double]::TryParse("$rRaw", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$rVal)) {
                    if ($rVal -gt $maxRtt) { $maxRtt = $rVal }
                }
                $bRaw = Get-DiagProp $n 'EstAvailableBandwidthKBps'
                $bVal = 0.0
                if ($null -ne $bRaw -and [double]::TryParse("$bRaw", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$bVal)) {
                    if ($null -eq $minBw -or $bVal -lt $minBw) { $minBw = $bVal }
                }
            }
        }
        $maxNetDrop = 0.0
        $maxSrvDrop = 0.0
        $maxCliDrop = 0.0
        $maxE2E = 0.0
        $maxEnc = 0.0
        $maxCliDecRend = 0.0
        if ($gfxByCorr.ContainsKey($cid)) {
            foreach ($g in $gfxByCorr[$cid]) {
                $nd = [double](Get-DiagProp $g 'NetworkSkippedFramesPercentage' 0)
                $sd = [double](Get-DiagProp $g 'ServerSkippedFramesPercentage' 0)
                $cd = [double](Get-DiagProp $g 'ClientSkippedFramesPercentage' 0)
                $e2e = [double](Get-DiagProp $g 'EndToEndDelayInMs' 0)
                $enc = [double](Get-DiagProp $g 'EncodingDelayOnServerInMs' 0)
                $cdr = [double](Get-DiagProp $g 'DecodingTimeOnClientInMs' 0) + [double](Get-DiagProp $g 'RenderingTimeOnClientInMs' 0)
                if ($nd -gt $maxNetDrop) { $maxNetDrop = $nd }
                if ($sd -gt $maxSrvDrop) { $maxSrvDrop = $sd }
                if ($cd -gt $maxCliDrop) { $maxCliDrop = $cd }
                if ($e2e -gt $maxE2E) { $maxE2E = $e2e }
                if ($enc -gt $maxEnc) { $maxEnc = $enc }
                if ($cdr -gt $maxCliDecRend) { $maxCliDecRend = $cdr }
            }
        }

        if ($maxRtt -gt 200.0) {
            if ($pinnedBuckets -notcontains 'NetworkBound') { [void]$pinnedBuckets.Add('NetworkBound') }
            [void]$secondary.Add("pinned:EstRoundTripTimeInMs($maxRtt>200)")
        } elseif ($maxRtt -gt 150.0) {
            [void]$secondary.Add("pinned:EstRoundTripTimeInMs_warning($maxRtt>150)")
        }
        if ($maxNetDrop -ge $dropThreshold) {
            if ($pinnedBuckets -notcontains 'NetworkBound') { [void]$pinnedBuckets.Add('NetworkBound') }
            [void]$secondary.Add("pinned:NetworkSkippedFramesPercentage($maxNetDrop>=$dropThreshold)")
        }
        if ($null -ne $minBw -and $minBw -lt 1500.0) {
            [void]$secondary.Add("assumption:EstAvailableBandwidthKBps($minBw<1500)")
        }
        if ($ShortpathExpected -and $s.transportType -and $s.transportType -notmatch '(?i)Shortpath') {
            [void]$secondary.Add("assumption:TransportFallback($($s.transportType))")
        }

        # 3. HostBound (Mode B when Perf present, Mode A WVD*-only fallback)
        $hpData = if ($hostKey -and $hostPerf.ContainsKey($hostKey)) { $hostPerf[$hostKey] } else { $null }
        if ($amaHostPerf -ne 'missing' -and $null -ne $hpData -and $null -ne $hpData.inputDelayMax -and $hpData.inputDelayMax -ge 500.0) {
            $hostPressured = ($maxSrvDrop -ge $dropThreshold) -or ($maxEnc -ge 100.0) -or `
                ($null -ne $hpData.cpuMax -and $hpData.cpuMax -ge 85.0) -or `
                ($null -ne $hpData.availMemMin -and $hpData.availMemMin -lt 1024.0) -or `
                ($null -ne $hpData.diskQueueMax -and $hpData.diskQueueMax -ge 2.0)
            if ($hostPressured) {
                if ($pinnedBuckets -notcontains 'HostBound') { [void]$pinnedBuckets.Add('HostBound') }
                [void]$secondary.Add("pinned:UserInputDelay($($hpData.inputDelayMax)>=500)")
                if ($null -ne $hpData.cpuMax -and $hpData.cpuMax -ge 85.0) { [void]$secondary.Add("assumption:CpuPct($($hpData.cpuMax)>=85)") }
                if ($null -ne $hpData.availMemMin -and $hpData.availMemMin -lt 1024.0) { [void]$secondary.Add("assumption:AvailableMBytes($($hpData.availMemMin)<1024)") }
                if ($null -ne $hpData.diskQueueMax -and $hpData.diskQueueMax -ge 2.0) { [void]$secondary.Add("assumption:DiskQueueLength($($hpData.diskQueueMax)>=2.0)") }
            }
        } elseif ($amaHostPerf -eq 'missing' -and $maxSrvDrop -ge $dropThreshold -and ($pinnedBuckets -notcontains 'NetworkBound')) {
            if ($pinnedBuckets -notcontains 'HostBound') { [void]$pinnedBuckets.Add('HostBound') }
            [void]$secondary.Add("pinned:ServerSkippedFramesPercentage_ModeA($maxSrvDrop>=$dropThreshold)")
        } elseif ($maxEnc -ge 100.0) {
            [void]$secondary.Add("assumption:EncodingDelayOnServerInMs($maxEnc>=100)")
        }

        # 4. ClientBound
        if ($maxCliDrop -ge $dropThreshold) {
            if ($pinnedBuckets -notcontains 'ClientBound') { [void]$pinnedBuckets.Add('ClientBound') }
            [void]$secondary.Add("pinned:ClientSkippedFramesPercentage($maxCliDrop>=$dropThreshold)")
        } elseif ($maxE2E -ge 150.0 -and $maxCliDecRend -ge (0.6 * $maxE2E)) {
            if ($pinnedBuckets -notcontains 'ClientBound') { [void]$pinnedBuckets.Add('ClientBound') }
            [void]$secondary.Add("pinned:EndToEndDelayInMs($maxE2E>=150)+assumption:ClientDecodeShare")
        }

        $primary = if ($pinnedBuckets.Count -gt 0) { $pinnedBuckets[0] } else { 'unattributed' }
        $sessionVerdicts.Add([ordered]@{
            correlationId      = $cid
            hostPoolResourceId = $s.hostPoolResourceId
            sessionHostName    = $s.sessionHostName
            userName           = $s.userName
            sessionStatus      = $sessionStatus
            timeToConnectMs    = $s.timeToConnectMs
            primaryAttribution = $primary
            secondaryFactors   = $secondary.ToArray()
            codeSymbolic       = $codeSymbolic
            serviceError       = $serviceError
        })
    }

    # Baseline status (n >= 30 for median/MAD, n >= 100 for P95)
    $baseline = if ($ttcNewSamples.Count -ge 30) {
        $stats = Get-AvdMedianAndMad -Values $ttcNewSamples.ToArray()
        [ordered]@{
            status = 'ok'
            n      = $stats.n
            median = $stats.median
            mad    = $stats.mad
            p95    = $stats.p95
        }
    } else {
        [ordered]@{
            status = 'insufficient_baseline'
            n      = $ttcNewSamples.Count
            median = $null
            mad    = $null
            p95    = $null
        }
    }

    # Blast-radius clustering for degraded/failed sessions
    $clusters = @{}
    foreach ($v in $sessionVerdicts) {
        $isDegraded = ($v.primaryAttribution -ne 'unattributed') -or ($v.sessionStatus -in @('failed', 'connect_not_established'))
        if (-not $isDegraded) { continue }
        $key = "$($v.hostPoolResourceId)|$($v.sessionHostName)|$($v.codeSymbolic)|$($v.primaryAttribution)"
        if (-not $clusters.ContainsKey($key)) {
            $clusters[$key] = @{
                hostPoolResourceId = $v.hostPoolResourceId
                sessionHostName    = $v.sessionHostName
                codeSymbolic       = $v.codeSymbolic
                primaryAttribution = $v.primaryAttribution
                users              = New-Object 'System.Collections.Generic.HashSet[string]'
                count              = 0
            }
        }
        $clusters[$key].count++
        if ($v.userName) { [void]$clusters[$key].users.Add($v.userName.ToLowerInvariant()) }
    }

    $rankedClusters = @($clusters.Values | ForEach-Object {
        $impacted = [math]::Max($_.users.Count, $_.count)
        [ordered]@{
            hostPoolResourceId  = $_.hostPoolResourceId
            sessionHostName     = $_.sessionHostName
            codeSymbolic        = $_.codeSymbolic
            primaryAttribution  = $_.primaryAttribution
            impactedUsers       = $_.users.Count
            degradedSessions    = $_.count
            sampleFlag          = if ($_.count -lt 5) { 'low_sample_n' } else { 'ok' }
            sortScore           = $impacted
        }
    } | Sort-Object -Property @{ Expression = { $_.impactedUsers }; Descending = $true }, @{ Expression = { $_.degradedSessions }; Descending = $true })

    return [ordered]@{
        telemetryCoverage = $coverage
        baseline          = $baseline
        sessions          = $sessionVerdicts.ToArray()
        incidents         = $rankedClusters
    }
}

Export-ModuleMember -Function Test-AvdKqlFilterValue, ConvertTo-AvdKqlBase64Filter, Get-AvdInsightsDiagnosticQuerySet, Get-AvdInsightsUsageQuerySet, Test-AvdInsightsPerfQuotaHeadroom, Resolve-AvdInsightsAttribution
