# Read-only offline AVD architecture diagram generator (MIT License, see LICENSE).

<#
.SYNOPSIS
    Generates offline AVD architecture diagrams (static SVG, editable Draw.io XML, Mermaid, and
    JSON report) from an existing avd-current-state collector package.

.DESCRIPTION
    Reads a local collector output directory or .zip archive (zero live Azure or Microsoft Graph
    calls, zero external modules, zero JavaScript) and emits multi-view architecture diagrams:
    avd-logical, network-topology, and conditional estate-hierarchy.

    Defaults to -Mode Redacted (safe-by-default), projecting names onto deterministic HMAC-SHA256
    pseudonyms matching C11 facts.json when -KeyPath is provided (or an ephemeral CSPRNG key when
    omitted) and enforcing a fail-closed redaction leak scanner over every output file and optional
    structured log. Use -Mode Unredacted explicitly for private unredacted diagrams.

    Read-only community tool. Provided as is, without warranty of any kind (MIT License, see
    LICENSE). Not affiliated with the author's employer or with Microsoft.

.PARAMETER PackagePath
    Path to an existing avd-current-state collector output directory or .zip archive.

.PARAMETER OutputPath
    Destination directory for generated diagram artifacts (and optional diagram.log).
    Defaults to '<PackagePath>\diagrams' for a directory package, or '<zip-dir>\<zip-name>-diagrams'
    for a .zip package. Never writes inside the script directory.

.PARAMETER Mode
    Redaction mode: Redacted (default, safe for external/AI review) or Unredacted (private).

.PARAMETER KeyPath
    Path to an existing 32-byte+ base64 estate pseudonymization key (matching avd_current_state_facts.ps1)
    or a new key path when combined with -NewKey. Only valid with -Mode Redacted.

.PARAMETER NewKey
    Creates a new 32-byte CSPRNG estate key at -KeyPath with owner-only permissions. Refuses to
    overwrite an existing key file. Only valid with -Mode Redacted and -KeyPath.

.PARAMETER Views
    One or more diagram views to emit: All (default), avd-logical, network-topology, or
    estate-hierarchy. 'All' emits avd-logical, network-topology, and estate-hierarchy when multiple
    subscriptions or management group ancestor chains are present.

.PARAMETER Format
    One or more output formats to emit: All (default), Svg, Drawio, Mermaid, or Json.
    Canonicalized and deduplicated; 'All' overrides explicit entries. diagram-report.json is
    emitted only when Json is included.

.PARAMETER Deterministic
    Pins fixed UTC timestamps across SVG footers, Draw.io metadata, diagram-report.json, and
    optional diagram.log for byte-reproducible builds and tests.

.PARAMETER Log
    Writes a bounded, structured UTF-8 no-BOM event log (diagram.log, max 5 MiB) inside staging,
    scans it for secrets and (in Redacted mode) raw-name/PII leaks before publication, and
    publishes it with the diagram bundle.

.EXAMPLE
    .\Export-AvdDiagram.ps1 -PackagePath .\avd-current-state-20261227T120000.zip

    Generates redacted SVG, Draw.io, Mermaid, and JSON diagram artifacts beside the collector ZIP.

.EXAMPLE
    .\Export-AvdDiagram.ps1 -PackagePath .\pkg -OutputPath .\out -KeyPath .\estate.key -Views All -Format Svg,Drawio,Json -Deterministic

    Generates redacted SVG, Draw.io, and JSON outputs using the C11 estate key for matching pseudonyms.

.NOTES
    Windows PowerShell 5.1 (.NET Framework 4.8) and PowerShell 7+ (Windows, Linux, Cloud Shell).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$PackagePath,

    [string]$OutputPath = '',

    [ValidateSet('Redacted', 'Unredacted')]
    [string]$Mode = 'Redacted',

    [string]$KeyPath = '',

    [switch]$NewKey,

    [ValidateSet('All', 'avd-logical', 'network-topology', 'estate-hierarchy')]
    [string[]]$Views = @('All'),

    [ValidateSet('Svg', 'Drawio', 'Mermaid', 'Json', 'All')]
    [string[]]$Format = @('All'),

    [switch]$Deterministic,

    [switch]$Log
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ScriptRoot = $PSScriptRoot
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdPseudonym.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdAsBuilt.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdReport.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdDiagram.psm1') -Force -DisableNameChecking -ErrorAction Stop

$hasKeyPath = -not [string]::IsNullOrWhiteSpace($KeyPath)
if ($Mode -eq 'Unredacted' -and ($hasKeyPath -or $NewKey)) {
    throw '-KeyPath and -NewKey are only valid with -Mode Redacted.'
}
if ($NewKey -and -not $hasKeyPath) {
    throw '-NewKey requires -KeyPath.'
}

Assert-NoReparseChain -Path $PackagePath
$resolvedPkg = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).ProviderPath
$isZip = (Test-Path -LiteralPath $resolvedPkg -PathType Leaf) -and $resolvedPkg.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)

if (-not $isZip -and -not (Test-Path -LiteralPath $resolvedPkg -PathType Container)) {
    throw "PackagePath must be an existing collector directory or .zip archive: $PackagePath"
}
Assert-NoReparseChain -Path $resolvedPkg

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    if ($isZip) {
        $zipParent = Split-Path -Parent $resolvedPkg
        $zipBase = [System.IO.Path]::GetFileNameWithoutExtension($resolvedPkg)
        $OutputPath = Join-Path $zipParent "$zipBase-diagrams"
    } else {
        $OutputPath = Join-Path $resolvedPkg 'diagrams'
    }
}

$resolvedOut = [System.IO.Path]::GetFullPath($OutputPath)
$scriptDirFull = [System.IO.Path]::GetFullPath($script:ScriptRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
if (($resolvedOut.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar).StartsWith($scriptDirFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'OutputPath must not reside inside the script directory.'
}
Assert-NoReparseChain -Path $resolvedOut

$keyBytes = $null
$keySource = 'none'
if ($Mode -eq 'Redacted') {
    if ($hasKeyPath) {
        Assert-NoReparseChain -Path $KeyPath
        $keyRes = Resolve-AvdcsEstateKey -KeyPath $KeyPath -NewKey:$NewKey
        $keyBytes = $keyRes.Key
        $keySource = $keyRes.Source
        if ($keySource -eq 'created') {
            Write-Warning "Created a new estate key at $KeyPath. Keep it private."
        }
    } else {
        $keyRes = Resolve-AvdcsEstateKey -Ephemeral
        $keyBytes = $keyRes.Key
        $keySource = $keyRes.Source
    }
}

$bundle = Export-AvdDiagramBundle `
    -PackagePath $resolvedPkg `
    -OutputPath $resolvedOut `
    -Mode $Mode `
    -Key $keyBytes `
    -KeySource $keySource `
    -Views $Views `
    -Format $Format `
    -Deterministic:$Deterministic `
    -Log:$Log `
    -RepoRoot $script:ScriptRoot

Write-Output $bundle
