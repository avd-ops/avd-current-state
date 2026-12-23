<#
.SYNOPSIS
    Compares two C21 assessment reports (avd-assessment-*.json) for H1.3 / H1.4 score parity.

.DESCRIPTION
    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer, with Liquidware or with Microsoft.

    Offline, read-only tool. Reads two avd-assessment/v1 or avd-assessment/v2 JSON files, compares method metadata,
    pillar scores and coverage, plane coverage and scores, and every per-check outcome, and prints
    any divergent check IDs.

    Exit codes:
      0 = exact parity across method, pillars, planes, and every check outcome
      1 = score, coverage, or per-check divergence found
      2 = invalid input or unreadable report

.PARAMETER ReferencePath
    Path to the baseline/reference avd-assessment-*.json (C21) file.

.PARAMETER CandidatePath
    Path to the second/replicated avd-assessment-*.json (C21) file.

.PARAMETER Json
    Emit the structured parity diff as JSON instead of human-readable text.

.PARAMETER PassThru
    Return the parity diff object in addition to printing the summary.

.EXAMPLE
    .\Compare-AvdAssessment.ps1 -ReferencePath .\run1\avd-assessment-1.json -CandidatePath .\run2\avd-assessment-2.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ReferencePath,
    [Parameter(Mandatory = $true)][string]$CandidatePath,
    [switch]$Json,
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib/AvdAssess.psm1') -Force

try {
    foreach ($pair in @(@('ReferencePath', $ReferencePath), @('CandidatePath', $CandidatePath))) {
        if (-not (Test-Path -LiteralPath $pair[1] -PathType Leaf)) {
            throw "$($pair[0]) file not found: $($pair[1])"
        }
    }
    $refDoc = Get-Content -LiteralPath $ReferencePath -Raw | ConvertFrom-Json
    $candDoc = Get-Content -LiteralPath $CandidatePath -Raw | ConvertFrom-Json
    $diff = Compare-AvdAssessment -Reference $refDoc -Candidate $candDoc
} catch {
    Write-Host "[parity] ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 2
}

if ($Json) {
    $diff | ConvertTo-Json -Depth 10
} else {
    Write-Host "C21 Score Parity Check ($($diff.summary.referenceEstate) vs $($diff.summary.candidateEstate))" -ForegroundColor White
    if ($diff.methodMatch) {
        Write-Host '  Method   : match'
    } else {
        Write-Host '  Method   : MISMATCH' -ForegroundColor Yellow
        foreach ($m in $diff.methodDiffs) {
            Write-Host "    - $($m.field): $($m.reference) -> $($m.candidate)"
        }
    }
    if (@($diff.pillarDiffs).Count -eq 0) {
        Write-Host '  Pillars  : match'
    } else {
        Write-Host "  Pillars  : $(@($diff.pillarDiffs).Count) divergent" -ForegroundColor Yellow
        foreach ($p in $diff.pillarDiffs) {
            Write-Host "    - $($p.pillar): score $($p.referenceScore) -> $($p.candidateScore), coverage $($p.referenceCoverage) -> $($p.candidateCoverage)"
        }
    }
    if (@($diff.planeDiffs).Count -eq 0) {
        Write-Host '  Planes   : match'
    } else {
        Write-Host "  Planes   : $(@($diff.planeDiffs).Count) divergent" -ForegroundColor Yellow
        foreach ($pl in $diff.planeDiffs) {
            Write-Host "    - $($pl.plane): score $($pl.referenceScore) -> $($pl.candidateScore), coverage $($pl.referenceCoverage) -> $($pl.candidateCoverage)"
        }
    }
    if (@($diff.checkDiffs).Count -eq 0) {
        Write-Host "  Checks   : match ($($diff.summary.referenceChecks) checks)"
    } else {
        Write-Host "  Checks   : $(@($diff.checkDiffs).Count) divergent check(s)" -ForegroundColor Yellow
        foreach ($c in $diff.checkDiffs) {
            Write-Host "    - $($c.check) [$($c.plane)]: $($c.referenceOutcome) -> $($c.candidateOutcome)"
        }
    }
    if ($diff.parity) {
        Write-Host "RESULT PASS parity (checks=$($diff.summary.referenceChecks))" -ForegroundColor Green
    } else {
        Write-Host "RESULT FAIL divergent_checks=$($diff.divergentCheckIds -join ',')" -ForegroundColor Red
    }
}

if ($PassThru) {
    $diff
}

if ($diff.parity) { exit 0 }
exit 1
