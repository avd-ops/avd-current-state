<#
.SYNOPSIS
    Offline, read-only planner and cycle scorer for the H1.5 5-fault planted-drift protocol.

.DESCRIPTION
    Read-only community tool, provided as is without warranty (MIT License,
    see LICENSE); not affiliated with the author's employer or Microsoft.

    Read-only tool: makes zero Azure or network calls.
      -Plan    Reads a proposed drift baseline (-BaselinePath from avd_current_state_drift.ps1 -ProposeBaseline)
               and emits the exact deterministic, non-destructive 5-fault inject and revert az rest commands
               defined in drift/h15-planted-faults.json.
      -Verify  Reads one or more drift-results.json files from faulted and clean/reverted cycles and checks
               5/5 detection recall and 0 parameter false alarms across every cycle.

    Exit codes:
      0 = plan generated or all cycles passed (5/5 recall, 0 parameter false alarms, 0 post-revert drift)
      1 = one or more verification cycles missed a planted fault or reported a parameter false alarm
      2 = invalid input or unreadable file

.PARAMETER Plan
    Generate deterministic inject and revert az rest commands for the H1.5 5-fault protocol.

.PARAMETER BaselinePath
    Path to a proposed drift baseline JSON file produced by avd_current_state_drift.ps1 -ProposeBaseline.

.PARAMETER SubscriptionId
    Subscription ID placeholder or target value inserted into generated plan commands (default: <subscription-id>).

.PARAMETER NamePrefix
    Landing zone resource naming prefix (default: avdlz).

.PARAMETER Environment
    Landing zone environment name: dev (default), test, or prod.

.PARAMETER Verify
    Score one or more faulted and clean/reverted drift-results.json files for recall and false alarms.

.PARAMETER FaultedResultsPath
    Paths to drift-results.json files collected during faulted cycles.

.PARAMETER CleanResultsPath
    Optional paths to drift-results.json files collected during clean or post-revert cycles.

.PARAMETER Json
    Emit the plan or verification summary as JSON instead of human-readable text.

.EXAMPLE
    .\Test-AvdPlantedDrift.ps1 -Plan -BaselinePath .\drift-baseline.proposed.vdpool-avdlz-dev.json -SubscriptionId <sub-id>

.EXAMPLE
    .\Test-AvdPlantedDrift.ps1 -Verify -FaultedResultsPath .\c1-faulted\drift-results.json,.\c2-faulted\drift-results.json -CleanResultsPath .\c0-clean\drift-results.json,.\c1-reverted\drift-results.json,.\c2-reverted\drift-results.json
#>
[CmdletBinding(DefaultParameterSetName = 'Plan')]
param(
    [Parameter(Mandatory = $true, ParameterSetName = 'Plan')][switch]$Plan,
    [Parameter(Mandatory = $true, ParameterSetName = 'Plan')][string]$BaselinePath,
    [Parameter(ParameterSetName = 'Plan')][string]$SubscriptionId = '<subscription-id>',
    [Parameter(ParameterSetName = 'Plan')][string]$NamePrefix = 'avdlz',
    [Parameter(ParameterSetName = 'Plan')][ValidateSet('dev', 'test', 'prod')][string]$Environment = 'dev',

    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')][switch]$Verify,
    [Parameter(Mandatory = $true, ParameterSetName = 'Verify')][string[]]$FaultedResultsPath,
    [Parameter(ParameterSetName = 'Verify')][string[]]$CleanResultsPath = @(),

    [switch]$Json
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib/AvdRebuild.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/AvdDrift.psm1') -Force

$specPath = Join-Path $PSScriptRoot 'drift/h15-planted-faults.json'
if (-not (Test-Path -LiteralPath $specPath -PathType Leaf)) {
    Write-Host "[h15] ERROR: Fault spec not found at $specPath" -ForegroundColor Red
    exit 2
}
$faultSpec = Get-Content -LiteralPath $specPath -Raw | ConvertFrom-Json
$plantedParams = @($faultSpec.faults | ForEach-Object { "$($_.parameter)" })

if ($Plan -and $PSCmdlet.ParameterSetName -eq 'Plan') {
    try {
        if (-not (Test-Path -LiteralPath $BaselinePath -PathType Leaf)) {
            throw "Baseline file not found: $BaselinePath"
        }
        $baseline = Get-Content -LiteralPath $BaselinePath -Raw | ConvertFrom-Json
        $planDoc = Get-DriftPlantedFaultPlan -FaultSpec $faultSpec -Baseline $baseline -SubscriptionId $SubscriptionId -NamePrefix $NamePrefix -Environment $Environment
    } catch {
        Write-Host "[h15] ERROR: $($_.Exception.Message)" -ForegroundColor Red
        exit 2
    }

    if ($Json) {
        $planDoc | ConvertTo-Json -Depth 10
    } else {
        Write-Host "H1.5 Planted-Drift Protocol Plan ($($planDoc.faultCount) non-destructive faults)" -ForegroundColor White
        Write-Host "  Host pool : $($planDoc.hostPool)"
        Write-Host ''
        Write-Host '1. Pre-fault clean check:' -ForegroundColor Cyan
        Write-Host "   pwsh -NoLogo -File ./avd_current_state_drift.ps1 -BaselinePath '$BaselinePath' -OutputPath ./h15-cycle0-clean"
        Write-Host ''
        Write-Host '2. Inject the 5 faults (deploy identity):' -ForegroundColor Cyan
        foreach ($s in $planDoc.steps) {
            Write-Host "   # [$($s.id)] $($s.parameter): $($s.baselineValue | ConvertTo-Json -Compress) -> $($s.plantedValue | ConvertTo-Json -Compress)"
            Write-Host "   $($s.injectCommand)"
        }
        Write-Host ''
        Write-Host '3. Measure detection (Reader identity):' -ForegroundColor Cyan
        Write-Host "   pwsh -NoLogo -File ./avd_current_state_drift.ps1 -BaselinePath '$BaselinePath' -OutputPath ./h15-cycle1-faulted"
        Write-Host ''
        Write-Host '4. Revert all 5 faults (deploy identity):' -ForegroundColor Cyan
        foreach ($s in $planDoc.steps) {
            Write-Host "   # Revert $($s.parameter)"
            Write-Host "   $($s.revertCommand)"
        }
        Write-Host ''
        Write-Host '5. Verify reset (Reader identity) and score:' -ForegroundColor Cyan
        Write-Host "   pwsh -NoLogo -File ./avd_current_state_drift.ps1 -BaselinePath '$BaselinePath' -OutputPath ./h15-cycle1-reverted"
        Write-Host "   pwsh -NoLogo -File ./Test-AvdPlantedDrift.ps1 -Verify -FaultedResultsPath ./h15-cycle1-faulted/drift-results.json -CleanResultsPath ./h15-cycle0-clean/drift-results.json,./h15-cycle1-reverted/drift-results.json"
    }
    exit 0
}

if ($Verify -and $PSCmdlet.ParameterSetName -eq 'Verify') {
    $cycleMeasures = New-Object System.Collections.Generic.List[object]
try {
    foreach ($p in $FaultedResultsPath) {
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "FaultedResultsPath not found: $p" }
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ("$(Get-RebuildValue $doc 'schema' '')" -ne 'avd-current-state-drift-results/v1') { throw "$p is not avd-current-state-drift-results/v1." }
        $m = Get-DriftPlantedFaultMeasure -Findings @($doc.findings) -PlantedParameters $plantedParams -Mode 'Faulted'
        $m['path'] = $p
        $cycleMeasures.Add($m)
    }
    foreach ($p in $CleanResultsPath) {
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw "CleanResultsPath not found: $p" }
        $doc = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ("$(Get-RebuildValue $doc 'schema' '')" -ne 'avd-current-state-drift-results/v1') { throw "$p is not avd-current-state-drift-results/v1." }
        $m = Get-DriftPlantedFaultMeasure -Findings @($doc.findings) -PlantedParameters $plantedParams -Mode 'Clean'
        $m['path'] = $p
        $cycleMeasures.Add($m)
    }
} catch {
    Write-Host "[h15] ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 2
}

$cycles = $cycleMeasures.ToArray()
$cycleCount = $cycleMeasures.Count
$allPassed = (@($cycles | Where-Object { -not $_.passed }).Count -eq 0)
$report = [ordered]@{
    schema = 'avd-current-state-h15-verification/v1'
    passed = $allPassed
    cycles = $cycles
}

if ($Json) {
    $report | ConvertTo-Json -Depth 10
} else {
    Write-Host "H1.5 Planted-Drift Verification ($cycleCount run(s))" -ForegroundColor White
    foreach ($c in $cycles) {
        $tag = if ($c.passed) { 'PASS' } else { 'FAIL' }
        if ($c.mode -eq 'Faulted') {
            Write-Host ("  [{0}] Faulted {1}: recall={2} ({3}/{4}), falseAlarms={5}, cantTell={6}" -f $tag, $c.path, $c.recall, $c.detectedCount, $c.plantedCount, @($c.falseAlarmParameters).Count, @($c.cantTellParameters).Count)
            if (@($c.missedParameters).Count -gt 0) { Write-Host "         missed: $($c.missedParameters -join ', ')" -ForegroundColor Red }
            if (@($c.falseAlarmParameters).Count -gt 0) { Write-Host "         false alarms: $($c.falseAlarmParameters -join ', ')" -ForegroundColor Red }
        } else {
            Write-Host ("  [{0}] Clean   {1}: falseAlarms={2}, cantTell={3}" -f $tag, $c.path, @($c.falseAlarmParameters).Count, @($c.cantTellParameters).Count)
            if (@($c.falseAlarmParameters).Count -gt 0) { Write-Host "         unexpected drift: $($c.falseAlarmParameters -join ', ')" -ForegroundColor Red }
        }
    }
    if ($allPassed) {
        Write-Host "RESULT PASS h15_cycles=$cycleCount" -ForegroundColor Green
    } else {
        Write-Host "RESULT FAIL h15_cycles=$cycleCount" -ForegroundColor Red
    }
}

    if ($allPassed) { exit 0 }
    exit 1
}
