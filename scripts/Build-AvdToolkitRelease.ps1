# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.

<#
.SYNOPSIS
    Stages and packages the full avd-current-state toolkit ZIP with post-signing SHA-256 checksums.

.DESCRIPTION
    Supports two-phase signed release builds for Azure Artifact Signing:
    1. -StageOnly copies user-facing root PowerShell scripts, the optional standalone local collector,
       supporting directories (lib, assess, checks, contracts, drift, examples, local, rebuild,
       signatures, site/assets, site/interrogate, site/portal), and root docs/manifests into -StageDir.
    2. After signing all .ps1, .psm1, and .psd1 files recursively inside -StageDir, -PackOnly writes
       SHA256SUMS.txt covering the post-signing bytes, compresses -StageDir into -ZipPath, and writes
       <ZipPath>.sha256.
    Running without -StageOnly or -PackOnly performs both phases sequentially.

.PARAMETER Root
    Repository root directory containing the toolkit scripts and supporting folders.

.PARAMETER StageDir
    Target staging directory. Defaults to <Root>/dist/toolkit.

.PARAMETER ZipPath
    Output ZIP archive path. Defaults to <Root>/dist/avd-current-state-toolkit.zip.

.PARAMETER LocalScriptPath
    Optional assembled standalone local collector script path. Copied into the staging root when
    present. Defaults to <Root>/dist/avd_current_state_local.ps1.

.PARAMETER StageOnly
    Stage files into -StageDir and exit without creating SHA256SUMS.txt or the ZIP archive.

.PARAMETER PackOnly
    Generate SHA256SUMS.txt inside an existing -StageDir, pack -ZipPath, and write <ZipPath>.sha256.

.EXAMPLE
    pwsh -NoProfile -File ./scripts/Build-AvdToolkitRelease.ps1 -StageOnly

.EXAMPLE
    pwsh -NoProfile -File ./scripts/Build-AvdToolkitRelease.ps1 -PackOnly
#>
[CmdletBinding()]
param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot),
    [string]$StageDir = '',
    [string]$ZipPath = '',
    [string]$LocalScriptPath = '',
    [switch]$StageOnly,
    [switch]$PackOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($StageOnly -and $PackOnly) {
    throw 'Specify at most one of -StageOnly or -PackOnly.'
}

$resolvedRoot = (Resolve-Path -LiteralPath $Root).ProviderPath
if ([string]::IsNullOrWhiteSpace($StageDir)) {
    $StageDir = Join-Path $resolvedRoot 'dist/toolkit'
}
if ([string]::IsNullOrWhiteSpace($ZipPath)) {
    $ZipPath = Join-Path $resolvedRoot 'dist/avd-current-state-toolkit.zip'
}
if ([string]::IsNullOrWhiteSpace($LocalScriptPath)) {
    $LocalScriptPath = Join-Path $resolvedRoot 'dist/avd_current_state_local.ps1'
}

$rootScripts = @(
    'avd_current_state.ps1',
    'avd_current_state_collector.ps1',
    'avd_deployment_validator.ps1',
    'avd_current_state_facts.ps1',
    'avd_current_state_drift.ps1',
    'avd_ops_reader.ps1',
    'avd_portal_publish.ps1',
    'Compare-AvdAssessment.ps1',
    'Export-AvdAsBuiltReport.ps1',
    'Export-AvdDiagram.ps1',
    'Export-AvdBenchmarkEvidence.ps1',
    'Export-AvdInsightsUsage.ps1',
    'Export-AvdNetworkingOutputs.ps1',
    'Export-AvdSecurityPosture.ps1'
)
$supportDirs = @(
    'lib',
    'assess',
    'checks',
    'contracts',
    'drift',
    'examples',
    'local',
    'rebuild',
    'signatures',
    'site/assets',
    'site/interrogate',
    'site/portal'
)
$rootDocs = @(
    'LICENSE',
    'README.md',
    'SECURITY.md',
    'CHANGELOG.md',
    'VERSION',
    'platforms.json'
)

if (-not $PackOnly) {
    if (Test-Path -LiteralPath $StageDir) {
        Remove-Item -LiteralPath $StageDir -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $StageDir -Force

    foreach ($name in ($rootScripts + $rootDocs)) {
        $src = Join-Path $resolvedRoot $name
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $StageDir $name) -Force
        }
    }

    if (Test-Path -LiteralPath $LocalScriptPath -PathType Leaf) {
        Copy-Item -LiteralPath $LocalScriptPath -Destination (Join-Path $StageDir (Split-Path -Leaf $LocalScriptPath)) -Force
    }

    foreach ($relDir in $supportDirs) {
        $srcDir = Join-Path $resolvedRoot $relDir
        if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) {
            continue
        }
        $dstDir = Join-Path $StageDir $relDir
        $null = New-Item -ItemType Directory -Path $dstDir -Force
        Copy-Item -Path (Join-Path $srcDir '*') -Destination $dstDir -Recurse -Force
    }
}

$stageResolved = (Resolve-Path -LiteralPath $StageDir).ProviderPath
$stagePrefix = $stageResolved.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
$stagedFiles = @(Get-ChildItem -LiteralPath $stageResolved -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' })
$signedCandidates = @($stagedFiles | Where-Object { $_.Extension.ToLowerInvariant() -in @('.ps1', '.psm1', '.psd1') }).Count

if ($StageOnly) {
    return @{
        StageDir         = $stageResolved
        ZipPath          = $ZipPath
        ZipSha256Path    = "$ZipPath.sha256"
        ZipSha256        = ''
        FileCount        = $stagedFiles.Count
        SignedCandidates = $signedCandidates
    }
}

$sumEntries = [System.Collections.Generic.List[object]]::new()
foreach ($f in $stagedFiles) {
    $relPosix = $f.FullName.Substring($stagePrefix.Length).Replace('\', '/')
    $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $sumEntries.Add([pscustomobject]@{ Rel = $relPosix; Line = "$hash  $relPosix" })
}
$sortedSums = @($sumEntries | Sort-Object -Property Rel | ForEach-Object { $_.Line })
$sumsPath = Join-Path $stageResolved 'SHA256SUMS.txt'
[System.IO.File]::WriteAllText($sumsPath, (($sortedSums -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))

$zipParent = Split-Path -Parent $ZipPath
if ($zipParent -and (-not (Test-Path -LiteralPath $zipParent -PathType Container))) {
    $null = New-Item -ItemType Directory -Path $zipParent -Force
}
if (Test-Path -LiteralPath $ZipPath) {
    Remove-Item -LiteralPath $ZipPath -Force
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($stageResolved, $ZipPath)

$zipHash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$zipLeaf = Split-Path -Leaf $ZipPath
[System.IO.File]::WriteAllText("$ZipPath.sha256", "$zipHash  $zipLeaf`n", [System.Text.Encoding]::ASCII)

return @{
    StageDir         = $stageResolved
    ZipPath          = $ZipPath
    ZipSha256Path    = "$ZipPath.sha256"
    ZipSha256        = $zipHash
    FileCount        = $stagedFiles.Count
    SignedCandidates = $signedCandidates
}
