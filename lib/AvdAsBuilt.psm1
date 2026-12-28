<#
    Core offline As-Built Documentation Report model builder, security validator, Markdown/HTML
    renderers, structured logger, and recoverable publisher for avd-current-state.

    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    Pure offline processing: zero live Azure calls, zero network APIs, zero dynamic script execution,
    and zero external module dependencies. Windows PowerShell 5.1 and PowerShell 7+ (Windows/Linux).
#>

Set-StrictMode -Version Latest

if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
}

$script:LibDir = $PSScriptRoot
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $script:LibDir 'AvdRebuild.psm1') -Global -ErrorAction Stop
Import-Module (Join-Path $script:LibDir 'AvdAnyEstate.psm1') -Global -ErrorAction Stop
Import-Module (Join-Path $script:LibDir 'AvdLocal.psm1') -Global -ErrorAction Stop
Import-Module (Join-Path $script:LibDir 'AvdReport.psm1') -Global -ErrorAction Stop

$script:GeneratorVersion = '1.0.0'
$script:FixedUtc = '2020-01-01T00:00:00Z'
$script:MiB = [long]1048576

# Binary MiB ceilings
$script:MaxArchiveEntries = 5000
$script:MaxSingleEntryBytes = 50 * $script:MiB
$script:MaxTotalExtractBytes = 250 * $script:MiB
$script:MaxDirFiles = 5000
$script:MaxAssessmentBytes = 25 * $script:MiB
$script:MaxValidationBytes = 25 * $script:MiB
$script:MaxLocalTotalBytes = 50 * $script:MiB
$script:MaxLocalFiles = 500
$script:MaxSvgBytes = 5 * $script:MiB
$script:MaxSvgDepth = 32
$script:MaxLogBytes = 5 * $script:MiB
$script:MaxFormatBytes = 50 * $script:MiB

# Document-wide complexity caps
$script:MaxDocTables = 1000
$script:MaxDocRows = 50000
$script:MaxCellChars = 4096
$script:MaxTopoElements = 250

# Reserved Windows device names (reject regardless of extension)
$script:ReservedWinNames = @('CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9', 'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9')

# Strict SVG allowlists (Section 5.4)
$script:SvgNs = 'http://www.w3.org/2000/svg'
$script:SvgAllowedElements = @(
    'svg', 'g', 'title', 'desc', 'defs', 'linearGradient', 'radialGradient', 'stop',
    'rect', 'circle', 'ellipse', 'line', 'polyline', 'polygon', 'path', 'text', 'tspan',
    'marker', 'clipPath'
)
$script:SvgAllowedAttrs = @(
    'id', 'class', 'xmlns', 'version', 'viewBox', 'width', 'height',
    'x', 'y', 'x1', 'y1', 'x2', 'y2', 'cx', 'cy', 'r', 'rx', 'ry', 'dx', 'dy',
    'd', 'points', 'transform', 'fill', 'fill-opacity', 'fill-rule',
    'stroke', 'stroke-width', 'stroke-opacity', 'stroke-linecap', 'stroke-linejoin',
    'stroke-dasharray', 'stroke-dashoffset', 'opacity',
    'font-family', 'font-size', 'font-weight', 'text-anchor', 'dominant-baseline',
    'preserveAspectRatio', 'clip-path', 'marker-start', 'marker-mid', 'marker-end',
    'markerWidth', 'markerHeight', 'refX', 'refY', 'orient',
    'offset', 'stop-color', 'stop-opacity', 'gradientUnits', 'gradientTransform', 'spreadMethod',
    'role', 'aria-label'
)

# Extended secret patterns layered over lib/AvdRebuild.psm1 Get-RebuildSecretFinding
$script:ExtraSecretPatterns = [ordered]@{
    'encoded signed URL'    = '(?i)sig%3d[A-Za-z0-9%/_+=.-]{12,}'
    'SAS query parameter'   = '(?i)\bsv=\d{4}-\d{2}-\d{2}[^"\s]{0,200}&(?:s[rps]|sig)='
    'storage conn string'   = '(?i)DefaultEndpointsProtocol\s*=\s*https?;'
    'inline conn string'    = '(?i)\bconnectionString\s*=\s*(?!<redacted>|\[removed\])[^\s|,;"'']{4,}'
    'credential assignment' = '(?i)\b(Password|ClientSecret|ApiKey|AccountKey|SharedAccessKey|SharedAccessSignature|registrationInfo\.token)\s*[:=]\s*["'']?(?!<redacted>|\[removed\]|<set>|null|none|false|true)[^\s"'',;}{]{6,}'
    'bearer/basic header'   = '(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{16,}'
    'PEM private key'       = '-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----'
    'JWT'                   = '\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b'
    'account key'           = '(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{86}==(?![A-Za-z0-9+/=])'
}

# RDP property human descriptions
$script:RdpLabels = @{
    'audiocapturemode'       = 'Audio capture redirection (1=enable)'
    'audiomode'              = 'Audio playback (0=local, 1=remote, 2=none)'
    'autoreconnection enabled' = 'Auto-reconnection (1=on)'
    'camerastoredirect'      = 'Camera redirection'
    'compression'            = 'RDP compression (1=on)'
    'devicestoredirect'      = 'PnP device redirection'
    'drivestoredirect'       = 'Local drive redirection'
    'enablecredsspsupport'   = 'CredSSP support (1=on)'
    'enablerdsaadauth'       = 'Entra ID SSO / RDS AAD Auth (1=on)'
    'full address'           = 'Remote target address'
    'keyboardhook'           = 'Windows key combos (1=remote, 2=full screen)'
    'redirectclipboard'      = 'Clipboard redirection (1=on)'
    'redirectcomports'       = 'COM port redirection (1=on)'
    'redirectlocation'       = 'Location redirection (1=on)'
    'redirectprinters'       = 'Printer redirection (1=on)'
    'redirectsmartcards'     = 'Smart card redirection (1=on)'
    'redirectwebauthn'       = 'WebAuthn/FIDO2 redirection (1=on)'
    'screen mode id'         = 'Display mode (2=full screen)'
    'selectedmonitors'       = 'Selected monitor indices'
    'smart sizing'           = 'Smart sizing (1=on)'
    'targetisaadjoined'      = 'Target is Entra ID joined (1=yes)'
    'use multimon'           = 'Multiple monitors (1=on)'
    'videoplaybackmode'      = 'Video playback redirection (1=on)'
}

$script:BlueprintSectionOrder = @(
    'executive', 'avd', 'compute', 'storage', 'networking',
    'monitoring', 'planes', 'brownfield', 'topology', 'appendices'
)

$script:AllowedFormats = @('Html', 'Markdown', 'Docx')

function Get-AvdAsBuiltGeneratorVersion {
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return $script:GeneratorVersion
}

function Get-AvdAsBuiltProp {
    param(
        [object]$InputObject,
        [Parameter(Mandatory = $true)][string]$Path,
        $Default = $null
    )
    if ($null -eq $InputObject) { return $Default }
    return (Get-RebuildValue -InputObject $InputObject -Path $Path -Default $Default)
}

function ConvertTo-AsBuiltArray {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string] -or $Value -is [ValueType]) { return @($Value) }
    if ($Value -is [System.Collections.IDictionary]) { return @($Value) }
    if ($Value -is [System.Collections.IEnumerable]) { return @($Value) }
    return @($Value)
}

function ConvertTo-AsBuiltBoundedCell {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return '' }
    $s = "$Value"
    if ($s.Length -gt $script:MaxCellChars) {
        return $s.Substring(0, $script:MaxCellChars - 14) + ' ...[truncated]'
    }
    return $s
}

function Get-AsBuiltSorted {
    param(
        [object[]]$Items,
        [scriptblock]$KeySelector
    )
    $arr = New-Object 'System.Collections.Generic.List[object]'
    foreach ($it in $Items) {
        if ($null -ne $it) { $arr.Add($it) }
    }
    if ($arr.Count -le 1) { return ,$arr.ToArray() }
    $paired = New-Object 'System.Collections.Generic.List[object]'
    foreach ($item in $arr) {
        $k = "$(& $KeySelector $item)"
        $paired.Add([pscustomobject]@{ Key = $k; Item = $item })
    }
    $paired.Sort([System.Comparison[object]]{
        param($a, $b)
        $c = [System.StringComparer]::OrdinalIgnoreCase.Compare($a.Key, $b.Key)
        if ($c -ne 0) { return $c }
        return [System.StringComparer]::Ordinal.Compare($a.Key, $b.Key)
    })
    $out = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pair in $paired) { $out.Add($pair.Item) }
    return ,$out.ToArray()
}

function Resolve-AvdAsBuiltFormats {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    [OutputType([string[]])]
    param([AllowNull()][string[]]$Format)
    $raw = @($Format | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($raw.Count -eq 0) { throw 'At least one output format must be specified.' }
    foreach ($f in $raw) {
        if ($f -ieq 'All') { return @('Html', 'Markdown', 'Docx') }
    }
    $set = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in $raw) {
        $match = $script:AllowedFormats | Where-Object { $_ -ieq $f } | Select-Object -First 1
        if (-not $match) { throw "Unsupported format '$f'." }
        if (-not $set.Contains($match)) { $set.Add($match) }
    }
    return $set.ToArray()
}

function Resolve-AvdAsBuiltSections {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    [OutputType([string[]])]
    param([AllowNull()][string[]]$Sections)
    $raw = @($Sections | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($raw.Count -eq 0) { throw 'At least one section must be specified.' }
    foreach ($s in $raw) {
        if ($s -ieq 'all') { return @($script:BlueprintSectionOrder) }
    }
    $wanted = @{}
    foreach ($s in $raw) {
        $lower = $s.ToLowerInvariant()
        if ($script:BlueprintSectionOrder -notcontains $lower) {
            throw "Unsupported section '$s'."
        }
        $wanted[$lower] = $true
    }
    $ordered = New-Object 'System.Collections.Generic.List[string]'
    foreach ($bp in $script:BlueprintSectionOrder) {
        if ($wanted.ContainsKey($bp)) { $ordered.Add($bp) }
    }
    return $ordered.ToArray()
}

function Test-AvdAsBuiltReparsePoint {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Assert-NoReparseChain {
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if (Test-Path -LiteralPath $full) {
        if (Test-AvdAsBuiltReparsePoint -Path $full) {
            throw "Refusing to access reparse point or symlink: $full"
        }
    }
    $cur = $full
    for ($i = 0; $i -lt 32; $i++) {
        $parent = Split-Path -Parent $cur
        if (-not $parent -or $parent -eq $cur) { break }
        if ((Test-Path -LiteralPath $parent) -and (Test-AvdAsBuiltReparsePoint -Path $parent)) {
            throw "Refusing path traversing reparse point or symlink: $parent"
        }
        $cur = $parent
    }
}

function New-AvdAsBuiltPrivateDir {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
[CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ParentDir,
        [string]$Prefix = 'as-built-'
    )
    if (-not (Test-Path -LiteralPath $ParentDir)) {
        [void][System.IO.Directory]::CreateDirectory($ParentDir)
    }
    Assert-NoReparseChain -Path $ParentDir
    $leaf = $Prefix + ([Guid]::NewGuid().ToString('N').Substring(0, 12))
    $target = Join-Path $ParentDir $leaf
    $safe = ConvertTo-SafeLongPath -Path $target
    [void][System.IO.Directory]::CreateDirectory($safe)
    return $target
}

function Read-AvdAsBuiltUtf8Text {
    param([Parameter(Mandatory = $true)][string]$Path)
    $safe = ConvertTo-SafeLongPath -Path $Path
    $bytes = [System.IO.File]::ReadAllBytes($safe)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
    }
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Read-AvdAsBuiltJsonFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [long]$MaxBytes = 52428800
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    if (Test-AvdAsBuiltReparsePoint -Path $Path) {
        throw "Refusing symlink/reparse JSON file: $Path"
    }
    $safe = ConvertTo-SafeLongPath -Path $Path
    $fi = New-Object System.IO.FileInfo ($safe)
    if ($fi.Length -gt $MaxBytes) {
        throw "JSON file '$($fi.Name)' exceeds size cap ($($fi.Length) > $MaxBytes bytes)."
    }
    $text = Read-AvdAsBuiltUtf8Text -Path $Path
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return ($text | ConvertFrom-Json)
}

function Read-AvdAsBuiltCsvFile {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [long]$MaxBytes = 52428800
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    if (Test-AvdAsBuiltReparsePoint -Path $Path) {
        throw "Refusing symlink/reparse CSV file: $Path"
    }
    $safe = ConvertTo-SafeLongPath -Path $Path
    $fi = New-Object System.IO.FileInfo ($safe)
    if ($fi.Length -gt $MaxBytes) {
        throw "CSV file '$($fi.Name)' exceeds size cap ($($fi.Length) > $MaxBytes bytes)."
    }
    $text = Read-AvdAsBuiltUtf8Text -Path $Path
    if ([string]::IsNullOrWhiteSpace($text)) { return @() }
    return @($text | ConvertFrom-Csv)
}

function Test-SafeArchiveEntryName {
    param([Parameter(Mandatory = $true)][string]$RawName)
    if ([string]::IsNullOrEmpty($RawName)) { throw 'Archive contains an empty entry name.' }
    if ($RawName.IndexOf([char]0) -ge 0) { throw 'Archive entry contains NUL byte.' }
    if ($RawName.StartsWith('/') -or $RawName.StartsWith('\') -or $RawName.StartsWith('\\')) {
        throw "Archive entry uses absolute or UNC path: $RawName"
    }
    if ($RawName -match ':') {
        throw "Archive entry contains forbidden colon (drive/ADS): $RawName"
    }
    $norm = $RawName -replace '\\', '/'
    foreach ($seg in $norm.Split('/')) {
        if ($seg -eq '..') { throw "Archive entry contains traversal segment: $RawName" }
        if ($seg -eq '') { continue }
        $base = $seg.Split('.')[0].TrimEnd(' ').ToUpperInvariant()
        if ($script:ReservedWinNames -contains $base) {
            throw "Archive entry uses reserved Windows device name: $RawName"
        }
    }
    return $norm
}

function Expand-AvdAsBuiltArchive {
    <#
    .SYNOPSIS
        Safely extracts a collector ZIP archive into a caller-provided private temp directory
        with Zip-Slip, POSIX symlink, duplicate-entry, ADS, reserved-name, and streaming
        decompression-bomb protections.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$ZipPath,
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [int]$MaxEntries = 5000,
        [long]$MaxSingleEntryBytes = 52428800,
        [long]$MaxTotalBytes = 262144000
    )
    Assert-NoReparseChain -Path $ZipPath
    $destFull = [System.IO.Path]::GetFullPath($DestinationDir).TrimEnd('\', '/')
    $destPrefix = $destFull + [System.IO.Path]::DirectorySeparatorChar
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $totalBytes = [long]0
    $entryCount = 0

    $fs = [System.IO.File]::OpenRead((ConvertTo-SafeLongPath -Path $ZipPath))
    try {
        $zip = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Read)
        try {
            if ($zip.Entries.Count -gt $MaxEntries) {
                throw "Archive entry count ($($zip.Entries.Count)) exceeds limit ($MaxEntries)."
            }
            $buf = New-Object byte[] 65536
            foreach ($entry in $zip.Entries) {
                $entryCount++
                if ($entryCount -gt $MaxEntries) {
                    throw "Archive entry count exceeded limit ($MaxEntries)."
                }
                # POSIX symlink mode-bit check: S_IFLNK (0xA000) in upper 16 bits of ExternalAttributes
                $posixMode = ($entry.ExternalAttributes -shr 16) -band 0xF000
                if ($posixMode -eq 0xA000) {
                    throw "Archive contains forbidden POSIX symlink entry: $($entry.FullName)"
                }
                $norm = Test-SafeArchiveEntryName -RawName $entry.FullName
                if ($norm.EndsWith('/')) { continue }

                if (-not $seen.Add($norm)) {
                    throw "Archive contains duplicate entry (case-insensitive collision): $norm"
                }

                $relOs = $norm -replace '/', [System.IO.Path]::DirectorySeparatorChar
                $targetFull = [System.IO.Path]::GetFullPath((Join-Path $destFull $relOs))
                if (-not $targetFull.StartsWith($destPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                    throw "Archive entry escapes extraction root (Zip-Slip): $($entry.FullName)"
                }

                $targetSafe = ConvertTo-SafeLongPath -Path $targetFull
                $targetParent = Split-Path -Parent $targetSafe
                if (-not (Test-Path -LiteralPath $targetParent)) {
                    [void][System.IO.Directory]::CreateDirectory($targetParent)
                }

                $inStream = $entry.Open()
                $outStream = [System.IO.File]::Create($targetSafe)
                try {
                    $entryBytes = [long]0
                    while (($n = $inStream.Read($buf, 0, $buf.Length)) -gt 0) {
                        $entryBytes += $n
                        $totalBytes += $n
                        if ($entryBytes -gt $MaxSingleEntryBytes) {
                            throw "Archive entry '$norm' exceeded single-entry inflated byte limit ($MaxSingleEntryBytes)."
                        }
                        if ($totalBytes -gt $MaxTotalBytes) {
                            throw "Archive total inflated bytes exceeded limit ($MaxTotalBytes)."
                        }
                        $outStream.Write($buf, 0, $n)
                    }
                } finally {
                    $outStream.Dispose()
                    $inStream.Dispose()
                }
            }
        } finally {
            $zip.Dispose()
        }
    } finally {
        $fs.Dispose()
    }
    return @{ Entries = $entryCount; InflatedBytes = $totalBytes; Root = $destFull }
}

function Test-CollectorRootCandidate {
    param([string]$Dir)
    if (Test-Path -LiteralPath (Join-Path $Dir 'manifest.json') -PathType Leaf) { return $true }
    if (Test-Path -LiteralPath (Join-Path $Dir 'summary.md') -PathType Leaf) { return $true }
    if (Test-Path -LiteralPath (Join-Path $Dir 'rebuild/blueprint.json') -PathType Leaf) { return $true }
    foreach ($sub in @(Get-ChildItem -LiteralPath $Dir -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($sub.Name -match '^(as-built|.*-as-built|\.as-built-staging-.*|diagrams|.*-diagrams|\.diagram-staging-.*)$') { continue }
        if (Test-Path -LiteralPath (Join-Path $sub.FullName 'avd-host-pools.json') -PathType Leaf) { return $true }
        if (Test-Path -LiteralPath (Join-Path $sub.FullName 'avd-host-pools.csv') -PathType Leaf) { return $true }
        if (Test-Path -LiteralPath (Join-Path $sub.FullName 'virtual-networks.json') -PathType Leaf) { return $true }
        if (Test-Path -LiteralPath (Join-Path $sub.FullName 'rebuild/resources') -PathType Container) { return $true }
    }
    return $false
}

function Resolve-AvdAsBuiltPackageRoot {
    <#
    .SYNOPSIS
        Deterministically resolves the collector package root across flat directory, flat ZIP,
        or single-wrapper-root ZIP layouts. Rejects ambiguous multi-root layouts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw "Collector package directory not found: $Path"
    }
    Assert-NoReparseChain -Path $Path
    if (Test-CollectorRootCandidate -Dir $Path) {
        return ([System.IO.Path]::GetFullPath($Path))
    }
    $childDirs = @(Get-ChildItem -LiteralPath $Path -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '^(as-built|.*-as-built|\.as-built-staging-.*|diagrams|.*-diagrams|\.diagram-staging-.*|__MACOSX)$' })
    $rootMatches = @($childDirs | Where-Object { Test-CollectorRootCandidate -Dir $_.FullName })
    if ($rootMatches.Count -eq 1) {
        return ([System.IO.Path]::GetFullPath($rootMatches[0].FullName))
    }
    if ($rootMatches.Count -gt 1) {
        throw "Ambiguous collector package layout: found $($rootMatches.Count) candidate roots."
    }
    throw "No recognized avd-current-state collector package layout found in: $Path"
}

function Get-AsBuiltSecretFinding {
    <#
    .SYNOPSIS
        Scans text for sensitive credentials/tokens using both lib/AvdRebuild.psm1 patterns and
        extended As-Built rules (URL-encoded SAS, non-sig SAS, connection strings, Bearer/Basic,
        PEM private keys, JWTs, account keys). Returns unique rule names only (never values).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $hits = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($baseHit in @(Get-RebuildSecretFinding -Text $Text)) {
        if ($baseHit) { [void]$hits.Add($baseHit) }
    }
    foreach ($key in $script:ExtraSecretPatterns.Keys) {
        if ([regex]::IsMatch($Text, $script:ExtraSecretPatterns[$key])) {
            [void]$hits.Add($key)
        }
    }
    return @($hits | Sort-Object)
}

function ConvertFrom-AvdHtmlEntity {
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $s = $Text
    $s = [regex]::Replace($s, '&#x([0-9a-fA-F]+);', { param($m) [char][convert]::ToInt32($m.Groups[1].Value, 16) })
    $s = [regex]::Replace($s, '&#(\d+);', { param($m) [char][int]$m.Groups[1].Value })
    $s = $s.Replace('&quot;', '"').Replace('&#39;', "'").Replace('&lt;', '<').Replace('&gt;', '>').Replace('&amp;', '&')
    return $s
}

function Test-AvdAsBuiltTextSecrets {
    <#
    .SYNOPSIS
        Scans rendered text (Markdown, HTML, log, SVG) for secrets. For HTML, strips ONLY exact
        pinned asset data URIs provided in -ExemptLiterals before scanning.
    #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyString()][AllowNull()][string]$Text,
        [string[]]$ExemptLiterals = @(),
        [switch]$DecodeHtml
    )
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $work = $Text
    foreach ($lit in @($ExemptLiterals)) {
        if (-not [string]::IsNullOrEmpty($lit)) {
            $work = $work.Replace($lit, '')
        }
    }
    $hits = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($h in @(Get-AsBuiltSecretFinding -Text $work)) { [void]$hits.Add($h) }
    if ($DecodeHtml) {
        # Strip HTML tags so secrets split across <strong>/<em>/<code> inline tags are caught.
        $plain = [regex]::Replace($work, '<style[^>]*>.*?</style>', ' ', [System.Text.RegularExpressions.RegexOptions]::Singleline -bor [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $plain = [regex]::Replace($plain, '<[^>]+>', '')
        $plain = ConvertFrom-AvdHtmlEntity -Text $plain
        foreach ($h in @(Get-AsBuiltSecretFinding -Text $plain)) { [void]$hits.Add($h) }
    }
    return @($hits | Sort-Object)
}

function Test-AvdAsBuiltDocumentSecrets {
    <#
    .SYNOPSIS
        Layer-1 fail-closed scan across every raw unformatted string inside the normalized
        document model. Returns findings with rule name and section location only.
    #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][object]$Document)
    $findings = New-Object 'System.Collections.Generic.List[object]'
    $cover = Get-AvdAsBuiltProp $Document 'cover'
    if ($null -ne $cover) {
        foreach ($prop in @($cover.PSObject.Properties)) {
            foreach ($h in @(Get-AsBuiltSecretFinding -Text "$($prop.Value)")) {
                $findings.Add(@{ Location = "cover.$($prop.Name)"; Rule = $h })
            }
        }
    }
    foreach ($sec in @(Get-AvdAsBuiltProp $Document 'sections' @())) {
        $loc = "section-$(Get-AvdAsBuiltProp $sec 'id' 'unknown')"
        foreach ($h in @(Get-AsBuiltSecretFinding -Text "$(Get-AvdAsBuiltProp $sec 'title' '')")) {
            $findings.Add(@{ Location = $loc; Rule = $h })
        }
        foreach ($blk in @(Get-AvdAsBuiltProp $sec 'blocks' @())) {
            $bType = "$(Get-AvdAsBuiltProp $blk 'type' '')"
            foreach ($field in @('text', 'title', 'caption', 'emptyText', 'truncationNote', 'mermaid')) {
                $v = Get-AvdAsBuiltProp $blk $field ''
                if ($v) {
                    foreach ($h in @(Get-AsBuiltSecretFinding -Text "$v")) {
                        $findings.Add(@{ Location = "$loc.$bType.$field"; Rule = $h })
                    }
                }
            }
            foreach ($item in @(Get-AvdAsBuiltProp $blk 'items' @())) {
                foreach ($h in @(Get-AsBuiltSecretFinding -Text "$item")) {
                    $findings.Add(@{ Location = "$loc.bullet"; Rule = $h })
                }
            }
            foreach ($row in @(Get-AvdAsBuiltProp $blk 'rows' @())) {
                $line = (@($row) | ForEach-Object { "$_" }) -join ' '
                foreach ($h in @(Get-AsBuiltSecretFinding -Text $line)) {
                    $findings.Add(@{ Location = "$loc.table.$(Get-AvdAsBuiltProp $blk 'title' 'table')"; Rule = $h })
                }
            }
        }
    }
    return $findings.ToArray()
}

function ConvertTo-SvgDimensionInt {
    param([AllowNull()][string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return 0 }
    $s = $Raw.Trim()
    if ($s.EndsWith('%')) { return 0 }
    if ($s -match '(?i)^([+-]?\d+(?:\.\d+)?)(?:px)?$') {
        $d = 0.0
        if ([double]::TryParse($Matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
            if ($d -gt 0) {
                return [int][Math]::Max(1, [Math]::Round($d))
            }
        }
    }
    return 0
}

function Test-AvdAsBuiltSvgBytes {
    <#
    .SYNOPSIS
        Validates static SVG bytes against strict namespace, element, attribute, URI-scheme,
        nesting-depth, XML reader limit, and raw + XML-decoded text/attribute secret rules.
        Returns a Base64 data URI, byte count, dimensions, and raw bytes when valid; throws on violation.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][byte[]]$Bytes,
        [string]$Name = 'diagram.svg'
    )
    if ($null -eq $Bytes -or $Bytes.Length -eq 0) {
        throw 'SVG diagram file is empty.'
    }
    if ($Bytes.Length -gt $script:MaxSvgBytes) {
        throw "SVG diagram exceeds 5 MiB limit ($($Bytes.Length) > $($script:MaxSvgBytes) bytes)."
    }
    $rawText = if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        [System.Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    } else {
        [System.Text.Encoding]::UTF8.GetString($Bytes)
    }

    # Layer-3 secret scan on raw SVG text BEFORE Base64 encoding
    $secHits = @(Get-AsBuiltSecretFinding -Text $rawText)
    if ($secHits.Count -gt 0) {
        throw "SVG diagram rejected by secret scan (rules: $($secHits -join ', '))."
    }

    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.IgnoreProcessingInstructions = $false
    $settings.MaxCharactersInDocument = $script:MaxSvgBytes
    $settings.MaxCharactersFromEntities = 1024

    $textSb = New-Object System.Text.StringBuilder
    $attrSb = New-Object System.Text.StringBuilder
    $viewBox = ''
    $widthAttr = ''
    $heightAttr = ''

    $ms = New-Object System.IO.MemoryStream (,$Bytes)
    try {
        $reader = [System.Xml.XmlReader]::Create($ms, $settings)
        try {
            $sawRoot = $false
            while ($reader.Read()) {
                if ($reader.Depth -gt $script:MaxSvgDepth) {
                    throw "SVG diagram exceeds maximum XML nesting depth ($($script:MaxSvgDepth))."
                }
                switch ($reader.NodeType) {
                    ([System.Xml.XmlNodeType]::ProcessingInstruction) {
                        throw "SVG diagram contains disallowed processing instruction: $($reader.Name)"
                    }
                    ([System.Xml.XmlNodeType]::DocumentType) {
                        throw 'SVG diagram contains disallowed DTD.'
                    }
                    ([System.Xml.XmlNodeType]::EntityReference) {
                        throw 'SVG diagram contains disallowed entity reference.'
                    }
                    ([System.Xml.XmlNodeType]::Text) {
                        [void]$textSb.Append($reader.Value)
                    }
                    ([System.Xml.XmlNodeType]::CDATA) {
                        [void]$textSb.Append($reader.Value)
                    }
                    ([System.Xml.XmlNodeType]::SignificantWhitespace) {
                        [void]$textSb.Append($reader.Value)
                    }
                    ([System.Xml.XmlNodeType]::Whitespace) {
                        [void]$textSb.Append($reader.Value)
                    }
                    ([System.Xml.XmlNodeType]::Element) {
                        $ln = $reader.LocalName
                        $ns = $reader.NamespaceURI
                        $isCurrentRoot = $false
                        if (-not $sawRoot) {
                            $sawRoot = $true
                            $isCurrentRoot = $true
                            if ($ln -cne 'svg' -or $ns -cne $script:SvgNs) {
                                throw "SVG root element must be <svg> in namespace '$($script:SvgNs)'."
                            }
                        }
                        if ($ns -cne $script:SvgNs) {
                            throw "SVG element '$ln' uses disallowed namespace '$ns'."
                        }
                        if ($script:SvgAllowedElements -cnotcontains $ln) {
                            throw "SVG element '$ln' is not in the strict allowlist."
                        }
                        if ($reader.HasAttributes) {
                            while ($reader.MoveToNextAttribute()) {
                                $aName = $reader.Name
                                $aLocal = $reader.LocalName
                                $aVal = $reader.Value
                                if ($attrSb.Length -gt 0) { [void]$attrSb.Append(' ') }
                                [void]$attrSb.Append($aVal)
                                if ($aName -eq 'xmlns' -or $aName -eq 'xmlns:svg') {
                                    if ($aVal -cne $script:SvgNs) { throw "Disallowed xmlns URI in SVG: $aVal" }
                                    continue
                                }
                                if ($aLocal -match '(?i)^on' -or $aLocal -ieq 'style' -or $aLocal -ieq 'href') {
                                    throw "SVG attribute '$aName' is not allowed."
                                }
                                if ($script:SvgAllowedAttrs -cnotcontains $aLocal) {
                                    throw "SVG attribute '$aLocal' is not in the strict allowlist."
                                }
                                $compact = [regex]::Replace($aVal, '[\x00-\x20]+', '')
                                if ($compact -match '(?i)(javascript:|vbscript:|data:|file:|ftp:|https?://|^//)') {
                                    throw "SVG attribute '$aLocal' contains disallowed URI scheme."
                                }
                                foreach ($um in [regex]::Matches($aVal, '(?i)url\(([^)]*)\)')) {
                                    $inner = $um.Groups[1].Value.Trim().Trim('"', "'")
                                    if ($inner -cnotmatch '^#[A-Za-z_][A-Za-z0-9_.-]*$') {
                                        throw "SVG attribute '$aLocal' contains non-fragment url() reference."
                                    }
                                }
                                if ($isCurrentRoot) {
                                    if ($aLocal -ceq 'viewBox') { $viewBox = $aVal }
                                    elseif ($aLocal -ceq 'width') { $widthAttr = $aVal }
                                    elseif ($aLocal -ceq 'height') { $heightAttr = $aVal }
                                }
                            }
                            [void]$reader.MoveToElement()
                        }
                    }
                }
            }
            if (-not $sawRoot) { throw 'SVG diagram has no root element.' }
        } finally {
            $reader.Dispose()
        }
    } finally {
        $ms.Dispose()
    }

    $decodedText = $textSb.ToString()
    if ($decodedText) {
        $decodedTextHits = @(Get-AsBuiltSecretFinding -Text $decodedText)
        if ($decodedTextHits.Count -gt 0) {
            throw "SVG diagram rejected by secret scan on XML-decoded text (rules: $($decodedTextHits -join ', '))."
        }
    }
    $decodedAttrs = $attrSb.ToString()
    if ($decodedAttrs) {
        $decodedAttrHits = @(Get-AsBuiltSecretFinding -Text $decodedAttrs)
        if ($decodedAttrHits.Count -gt 0) {
            throw "SVG diagram rejected by secret scan on XML-decoded attributes (rules: $($decodedAttrHits -join ', '))."
        }
    }

    $width = 0
    $height = 0
    if (-not [string]::IsNullOrWhiteSpace($viewBox)) {
        $vbTokens = @($viewBox.Trim() -split '[\s,]+' | Where-Object { $_ -ne '' })
        if ($vbTokens.Count -ge 4) {
            $vw = 0.0
            $vh = 0.0
            $okW = [double]::TryParse($vbTokens[2], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$vw)
            $okH = [double]::TryParse($vbTokens[3], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$vh)
            if ($okW -and $okH -and $vw -gt 0 -and $vh -gt 0) {
                $width = [int][Math]::Max(1, [Math]::Round($vw))
                $height = [int][Math]::Max(1, [Math]::Round($vh))
            }
        }
    }
    if ($width -le 0 -or $height -le 0) {
        $aw = ConvertTo-SvgDimensionInt -Raw $widthAttr
        $ah = ConvertTo-SvgDimensionInt -Raw $heightAttr
        if ($aw -gt 0 -and $ah -gt 0) {
            $width = $aw
            $height = $ah
        } else {
            $width = 960
            $height = 540
        }
    }

    return @{
        DataUri  = 'data:image/svg+xml;base64,' + [Convert]::ToBase64String($Bytes)
        Bytes    = [long]$Bytes.Length
        Name     = $Name
        SvgBytes = [byte[]]$Bytes
        Width    = [int]$width
        Height   = [int]$height
        ViewBox  = $viewBox
    }
}

function Test-AvdAsBuiltSvg {
    <#
    .SYNOPSIS
        Validates an operator-supplied static SVG diagram file via Test-AvdAsBuiltSvgBytes.
        Returns a Base64 data URI and metadata when valid; throws on any violation.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "SVG diagram file not found: $Path"
    }
    Assert-NoReparseChain -Path $Path
    $safe = ConvertTo-SafeLongPath -Path $Path
    $fi = New-Object System.IO.FileInfo ($safe)
    if ($fi.Length -eq 0) { throw 'SVG diagram file is empty.' }
    if ($fi.Length -gt $script:MaxSvgBytes) {
        throw "SVG diagram exceeds 5 MiB limit ($($fi.Length) > $($script:MaxSvgBytes) bytes)."
    }
    $bytes = [System.IO.File]::ReadAllBytes($safe)
    return (Test-AvdAsBuiltSvgBytes -Bytes $bytes -Name $fi.Name)
}

function Get-AvdAsBuiltVnetRole {
    <#
    .SYNOPSIS
        Classifies a VNet as 'Hub' or 'Spoke' using reserved hub subnets (GatewaySubnet,
        AzureFirewallSubnet, RouteServerSubnet) or hosted VirtualNetworkGateway / AzureFirewall
        IP configuration references.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Vnet,
        [AllowNull()][object[]]$VirtualNetworkGateways = @(),
        [AllowNull()][object[]]$AzureFirewalls = @()
    )
    $evidence = New-Object 'System.Collections.Generic.List[string]'
    $vnetId = ("$(Get-AvdAsBuiltProp $Vnet 'id' '')").Trim().ToLowerInvariant()
    $subnets = @(Get-AvdAsBuiltProp $Vnet 'properties.subnets' @())
    $subnetIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($sb in $subnets) {
        if ($null -eq $sb) { continue }
        $sbn = ("$(Get-AvdAsBuiltProp $sb 'name' '')").Trim()
        $sbid = ("$(Get-AvdAsBuiltProp $sb 'id' '')").Trim().ToLowerInvariant()
        if ($sbid) {
            [void]$subnetIds.Add($sbid)
        } elseif ($vnetId -and $sbn) {
            [void]$subnetIds.Add("$vnetId/subnets/$($sbn.ToLowerInvariant())")
        }
        if ($sbn -ieq 'GatewaySubnet' -and ($evidence -notcontains 'GatewaySubnet')) {
            $evidence.Add('GatewaySubnet')
        } elseif ($sbn -ieq 'AzureFirewallSubnet' -and ($evidence -notcontains 'AzureFirewallSubnet')) {
            $evidence.Add('AzureFirewallSubnet')
        } elseif ($sbn -ieq 'RouteServerSubnet' -and ($evidence -notcontains 'RouteServerSubnet')) {
            $evidence.Add('RouteServerSubnet')
        }
    }

    foreach ($gw in @($VirtualNetworkGateways)) {
        if ($null -eq $gw) { continue }
        $matched = $false
        foreach ($ipc in @(Get-AvdAsBuiltProp $gw 'properties.ipConfigurations' @())) {
            $ipcSubId = ("$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')").Trim().ToLowerInvariant()
            if (-not $ipcSubId) { continue }
            if ($subnetIds.Contains($ipcSubId) -or ($vnetId -and $ipcSubId.StartsWith("$vnetId/subnets/", [System.StringComparison]::OrdinalIgnoreCase))) {
                $matched = $true
                break
            }
        }
        if ($matched) {
            if ($evidence -notcontains 'VirtualNetworkGateway') { $evidence.Add('VirtualNetworkGateway') }
            break
        }
    }

    foreach ($fw in @($AzureFirewalls)) {
        if ($null -eq $fw) { continue }
        $matched = $false
        foreach ($ipc in @(Get-AvdAsBuiltProp $fw 'properties.ipConfigurations' @())) {
            $ipcSubId = ("$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')").Trim().ToLowerInvariant()
            if (-not $ipcSubId) { continue }
            if ($subnetIds.Contains($ipcSubId) -or ($vnetId -and $ipcSubId.StartsWith("$vnetId/subnets/", [System.StringComparison]::OrdinalIgnoreCase))) {
                $matched = $true
                break
            }
        }
        if ($matched) {
            if ($evidence -notcontains 'AzureFirewall') { $evidence.Add('AzureFirewall') }
            break
        }
    }

    $role = if ($evidence.Count -gt 0) { 'Hub' } else { 'Spoke' }
    return [pscustomobject]@{
        Role     = $role
        Evidence = [string[]]$evidence.ToArray()
    }
}

function Expand-AvdRdpProperties {
    <#
    .SYNOPSIS
        Decodes an AVD host pool customRdpProperty string into structured key/type/value/meaning rows.
    #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    [OutputType([object[]])]
    param([AllowEmptyString()][AllowNull()][string]$PropertyString)
    if ([string]::IsNullOrWhiteSpace($PropertyString)) { return @() }
    $rows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($part in ($PropertyString -split ';')) {
        $tok = $part.Trim()
        if (-not $tok) { continue }
        $pieces = $tok -split ':', 3
        $key = $pieces[0].Trim()
        $type = if ($pieces.Count -ge 2) { $pieces[1].Trim() } else { '' }
        $val = if ($pieces.Count -ge 3) { $pieces[2].Trim() } else { '' }
        $meaning = if ($script:RdpLabels.ContainsKey($key.ToLowerInvariant())) { $script:RdpLabels[$key.ToLowerInvariant()] } else { 'Custom RDP setting' }
        $rows.Add([pscustomobject]@{ Key = $key; Type = $type; Value = $val; Description = $meaning })
    }
    return (Get-AsBuiltSorted -Items $rows.ToArray() -KeySelector { param($x) $x.Key })
}

function ConvertTo-AsBuiltSafeText {
    param([AllowNull()][object]$Value)
    if ($null -eq $Value) { return '' }
    $s = Protect-AvdFslogixLocation -Value "$Value"
    return (ConvertTo-AsBuiltBoundedCell -Value $s)
}

function ConvertTo-AsBuiltMarkdownSafe {
    param([AllowNull()][object]$Value, [switch]$TableCell)
    if ($null -eq $Value) { return '' }
    $s = ("$Value" -replace '\r\n|\r|\n', ' ').Trim()
    $s = $s.Replace('`', "'").Replace('<', '&lt;').Replace('>', '&gt;')
    if ($TableCell) {
        $s = $s.Replace('|', '\|')
    } else {
        $s = $s.Replace('|', '/')
    }
    if ($s -match '^(#+(\s|$)|>|[-*]\s|---|\d+\.\s)') {
        $s = '\' + $s
    }
    return $s
}

function ConvertTo-AsBuiltMermaidId {
    param([string]$Prefix, [string]$Raw)
    $clean = [regex]::Replace("$Raw", '[^A-Za-z0-9_]', '_')
    if (-not $clean) { $clean = 'node' }
    if ($clean.Length -gt 32) { $clean = $clean.Substring(0, 32) }
    return "${Prefix}_$clean"
}

function ConvertTo-AsBuiltMermaidLabel {
    param([AllowNull()][object]$Raw)
    $s = ("$Raw" -replace '[\r\n"`%<>\[\]{};|]', ' ')
    $s = [regex]::Replace($s, '\s+', ' ').Trim()
    if ($s.Length -gt 64) { $s = $s.Substring(0, 61) + '...' }
    return $s
}

function ConvertTo-AsBuiltSlug {
    param([int]$Number, [string]$Title)
    $raw = "$Number-$Title".ToLowerInvariant()
    $slug = [regex]::Replace($raw, '[^a-z0-9]+', '-').Trim('-')
    if (-not $slug) { $slug = "section-$Number" }
    return "sec-$slug"
}

function ConvertTo-AsBuiltGitHubAnchor {
    param([int]$Number, [string]$Title)
    $raw = "$Number. $Title".ToLowerInvariant()
    $a = [regex]::Replace($raw, '[^a-z0-9\s-]', '')
    $a = [regex]::Replace($a, '\s+', '-').Trim('-')
    return $a
}

function Get-DirectoryMetric {
    param([string]$RootDir)
    $count = 0
    $total = [long]0
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($RootDir)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        foreach ($d in @(Get-ChildItem -LiteralPath $cur -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($d.Name -match '^(as-built|.*-as-built|\.as-built-staging-.*|diagrams|.*-diagrams|\.diagram-staging-.*)$') { continue }
            if (Test-AvdAsBuiltReparsePoint -Path $d.FullName) {
                throw "Refusing reparse point inside package directory: $($d.FullName)"
            }
            $stack.Push($d.FullName)
        }
        foreach ($f in @(Get-ChildItem -LiteralPath $cur -File -Force -ErrorAction SilentlyContinue)) {
            if (Test-AvdAsBuiltReparsePoint -Path $f.FullName) {
                throw "Refusing reparse file inside package directory: $($f.FullName)"
            }
            $count++
            $total += $f.Length
            if ($count -gt $script:MaxDirFiles) {
                throw "Package directory exceeds file count cap ($($script:MaxDirFiles))."
            }
            if ($f.Length -gt $script:MaxSingleEntryBytes) {
                throw "Package file '$($f.Name)' exceeds single-file cap ($($script:MaxSingleEntryBytes) bytes)."
            }
            if ($total -gt $script:MaxTotalExtractBytes) {
                throw "Package directory exceeds total size cap ($($script:MaxTotalExtractBytes) bytes)."
            }
        }
    }
    return @{ Files = $count; Bytes = $total }
}

function Read-SubDataset {
    param(
        [string]$SubDir,
        [string]$Name,
        [string]$RebuildType = ''
    )
    if ($RebuildType) {
        $rbFile = Join-Path $SubDir ("rebuild/resources/" + ($RebuildType.ToLowerInvariant() -replace '/', '-') + '.json')
        if (Test-Path -LiteralPath $rbFile -PathType Leaf) {
            $data = Read-AvdAsBuiltJsonFile -Path $rbFile
            $arr = @(ConvertTo-AsBuiltArray -Value $data)
            $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
            return @{ Rows = $arr; State = $state; Source = "rebuild/resources/$($RebuildType.ToLowerInvariant() -replace '/', '-').json" }
        }
    }
    $jFile = Join-Path $SubDir "$Name.json"
    if (Test-Path -LiteralPath $jFile -PathType Leaf) {
        $data = Read-AvdAsBuiltJsonFile -Path $jFile
        $arr = @(ConvertTo-AsBuiltArray -Value $data)
        $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
        return @{ Rows = $arr; State = $state; Source = "$Name.json" }
    }
    $cFile = Join-Path $SubDir "$Name.csv"
    if (Test-Path -LiteralPath $cFile -PathType Leaf) {
        $arr = @(Read-AvdAsBuiltCsvFile -Path $cFile)
        $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
        return @{ Rows = $arr; State = $state; Source = "$Name.csv" }
    }
    return @{ Rows = @(); State = 'Unknown'; Source = '' }
}

function Read-SubRestDataset {
    param(
        [string]$SubDir,
        [string]$RestName
    )
    $file = Join-Path $SubDir "rebuild/rest/$RestName.json"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        return @{ Rows = @(); State = 'Unknown'; Source = "rebuild/rest/$RestName.json"; Raw = $null }
    }
    $raw = Read-AvdAsBuiltJsonFile -Path $file
    if ($null -eq $raw) {
        return @{ Rows = @(); State = 'CollectedEmpty'; Source = "rebuild/rest/$RestName.json"; Raw = $null }
    }
    $status = "$(Get-AvdAsBuiltProp $raw 'status' '')"
    if ($status -eq 'unauthorized' -or $status -eq 'denied') {
        return @{ Rows = @(); State = 'Skipped'; Source = "rebuild/rest/$RestName.json"; Raw = $raw }
    }
    $items = Get-AvdAsBuiltProp $raw 'items' $null
    $arr = if ($null -ne $items) { @(ConvertTo-AsBuiltArray -Value $items) } else { @(ConvertTo-AsBuiltArray -Value $raw) }
    $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
    return @{ Rows = $arr; State = $state; Source = "rebuild/rest/$RestName.json"; Raw = $raw }
}

function New-AsBuiltTableBlock {
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
param(
        [string]$Title,
        [string[]]$Columns,
        [object[]]$AllRows,
        [int]$RowCap,
        [string]$SourcePath,
        [string]$DatasetState,
        [string]$EmptyCollectedText,
        [int[]]$DocTableCountRef,
        [int[]]$DocRowCountRef
    )
    if ($DocTableCountRef[0] -ge $script:MaxDocTables) {
        return [pscustomobject]@{
            type           = 'callout'
            severity       = 'warn'
            text           = "Table '$Title' omitted: document-wide table ceiling ($($script:MaxDocTables)) reached."
        }
    }
    $DocTableCountRef[0]++
    $allList = New-Object 'System.Collections.Generic.List[object]'
    if ($null -ne $AllRows) {
        foreach ($rItem in $AllRows) {
            if ($null -ne $rItem) { $allList.Add($rItem) }
        }
    }
    $total = $allList.Count
    $remainingDoc = [math]::Max(0, $script:MaxDocRows - $DocRowCountRef[0])
    $effectiveCap = [math]::Min($RowCap, $remainingDoc)
    $take = [math]::Min($total, $effectiveCap)
    $rendered = New-Object 'System.Collections.Generic.List[object]'
    for ($ri = 0; $ri -lt $take; $ri++) {
        $rendered.Add($allList[$ri])
    }
    $truncated = $total - $rendered.Count
    $DocRowCountRef[0] += $rendered.Count

    $cleanRows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($r in $rendered) {
        $vals = @($r | ForEach-Object { ConvertTo-AsBuiltSafeText $_ })
        $cleanRows.Add($vals)
    }

    $emptyText = if ($DatasetState -eq 'CollectedEmpty' -or ($DatasetState -eq 'Collected' -and $total -eq 0)) {
        $EmptyCollectedText
    } else {
        "Dataset state: $DatasetState. $EmptyCollectedText"
    }
    $truncNote = if ($truncated -gt 0) {
        "Showing $($rendered.Count) of $total rows (capped by -MaxRows / document budget). Full dataset: $SourcePath"
    } else { '' }

    return [pscustomobject]@{
        type           = 'table'
        title          = $Title
        columns        = $Columns
        rows           = $cleanRows.ToArray()
        totalRows      = $total
        renderedRows   = $rendered.Count
        truncatedRows  = $truncated
        sourcePath     = $SourcePath
        datasetState   = $DatasetState
        emptyText      = $emptyText
        truncationNote = $truncNote
    }
}

function Get-ManifestStatus {
    param($Manifest)
    if ($null -eq $Manifest) { return 'AbsentLegacy' }
    $hasPkg = -not [string]::IsNullOrWhiteSpace("$(Get-AvdAsBuiltProp $Manifest 'PackageName' '')")
    $hasGen = -not [string]::IsNullOrWhiteSpace("$(Get-AvdAsBuiltProp $Manifest 'GeneratedUtc' '')")
    $files = Get-AvdAsBuiltProp $Manifest 'Files' $null
    if ($hasPkg -and $hasGen -and $null -ne $files) { return 'PresentNotVerified' }
    return 'Incomplete'
}

function Get-TypedQuotaState {
    param($WorkspaceObj, [bool]$ReadFailed = $false)
    if ($ReadFailed) { return 'Not evaluated' }
    $dq = Get-AvdAsBuiltProp $WorkspaceObj 'properties.workspaceCapping.dailyQuotaGb' $null
    if ($null -eq $dq) {
        $dq = Get-AvdAsBuiltProp $WorkspaceObj 'DailyQuotaGb' $null
    }
    if ($null -eq $dq -or "$dq" -eq '') { return 'Unknown' }
    $val = 0.0
    if (-not [double]::TryParse("$dq", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$val)) {
        return 'Unknown'
    }
    if ($val -eq -1) { return 'Uncapped (governance setting; not a spend ceiling)' }
    if ($val -gt 0) { return "$val GB/day (governance cap)" }
    return 'Unknown'
}

function Get-PolicyParamSummary {
    param($ParamsObj)
    if ($null -eq $ParamsObj) { return '0 keys' }
    $props = @($ParamsObj.PSObject.Properties)
    if ($props.Count -eq 0) { return '0 keys' }
    $parts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($p in ($props | Sort-Object Name | Select-Object -First 8)) {
        $val = Get-AvdAsBuiltProp $p.Value 'value' $p.Value
        if ($val -is [string] -or $val -is [ValueType]) {
            $s = "$val"
            if ($s.Length -gt 40) { $s = $s.Substring(0, 37) + '...' }
            if ($p.Name -match '(?i)(secret|key|token|password|conn|sas|webhook|uri)') {
                $parts.Add("$($p.Name)=[omitted]")
            } else {
                $parts.Add("$($p.Name)=$s")
            }
        } else {
            $parts.Add("$($p.Name)=[complex]")
        }
    }
    $suffix = if ($props.Count -gt 8) { " (+$($props.Count - 8) more)" } else { '' }
    return "$($props.Count) keys: " + ($parts -join ', ') + $suffix
}

function New-AvdAsBuiltDocument {
    <#
    .SYNOPSIS
        Loads an avd-current-state collector package (and optional appendices) into a normalized,
        allowlisted, deterministic document model covering blueprint Sections 0-11.
    #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
[CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$PackageRoot,
        [ValidateSet('Executive', 'Standard', 'Detailed')][string]$DetailLevel = 'Standard',
        [string[]]$Sections = @('all'),
        [int]$MaxRows = 250,
        [switch]$MaxRowsExplicit,
        [string]$CompanyName = '',
        [string]$EnvironmentName = '',
        [string]$Author = '',
        [string]$DocumentVersion = '1.0',
        [string]$AssessmentPath = '',
        [string]$ValidationPath = '',
        [string]$LocalPath = '',
        [hashtable]$SvgInfo = $null,
        [object]$DiagramBundle = $null,
        [AllowNull()][byte[]]$DiagramPngBytes = $null,
        [switch]$Deterministic
    )
    $null = Get-DirectoryMetric -RootDir $PackageRoot
    $activeSections = @(Resolve-AvdAsBuiltSections -Sections $Sections)
    $rowCap = switch ($DetailLevel) {
        'Executive' { [math]::Min(50, $MaxRows) }
        'Standard'  { $MaxRows }
        'Detailed'  { if ($MaxRowsExplicit) { $MaxRows } else { 2000 } }
    }

    $docTables = [int[]]@(0)
    $docRows = [int[]]@(0)
    $warnings = New-Object 'System.Collections.Generic.List[string]'

    # Load manifest & blueprint
    $manifestPath = Join-Path $PackageRoot 'manifest.json'
    $manifest = $null
    $manifestStatus = 'AbsentLegacy'
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        try {
            $manifest = Read-AvdAsBuiltJsonFile -Path $manifestPath
            $manifestStatus = Get-ManifestStatus -Manifest $manifest
        } catch {
            $manifestStatus = 'Malformed'
            $warnings.Add("manifest.json could not be parsed: $($_.Exception.Message)")
        }
    }
    $blueprint = Read-AvdAsBuiltJsonFile -Path (Join-Path $PackageRoot 'rebuild/blueprint.json')

    # Discover subscription subdirectories (exclude control planes and generated dirs)
    $reservedDirs = @('rebuild', 'entra', 'intune', 'm365', 'power-platform', 'as-built', 'diagrams')
    $subDirs = @(Get-ChildItem -LiteralPath $PackageRoot -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object {
            $reservedDirs -notcontains $_.Name.ToLowerInvariant() -and
            $_.Name -notmatch '^(.*-as-built|\.as-built-staging-.*|.*-diagrams|\.diagram-staging-.*)$' -and
            (
                (Test-Path -LiteralPath (Join-Path $_.FullName 'avd-host-pools.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'avd-host-pools.csv')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-networks.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-networks.csv')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-machines.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'rebuild/resources'))
            )
        } | Sort-Object Name)

    # Incremental per-subscription allowlisted projection (release raw objects after each sub)
    $hpRows = New-Object 'System.Collections.Generic.List[object]'
    $rdpRows = New-Object 'System.Collections.Generic.List[object]'
    $wsRows = New-Object 'System.Collections.Generic.List[object]'
    $agRows = New-Object 'System.Collections.Generic.List[object]'
    $shRows = New-Object 'System.Collections.Generic.List[object]'
    $spRows = New-Object 'System.Collections.Generic.List[object]'
    $appRows = New-Object 'System.Collections.Generic.List[object]'

    $vmRows = New-Object 'System.Collections.Generic.List[object]'
    $diskRows = New-Object 'System.Collections.Generic.List[object]'
    $extRows = New-Object 'System.Collections.Generic.List[object]'
    $galleryRows = New-Object 'System.Collections.Generic.List[object]'
    $imgTplRows = New-Object 'System.Collections.Generic.List[object]'

    $saRows = New-Object 'System.Collections.Generic.List[object]'
    $fsRows = New-Object 'System.Collections.Generic.List[object]'
    $shareRows = New-Object 'System.Collections.Generic.List[object]'
    $blobRows = New-Object 'System.Collections.Generic.List[object]'
    $anfRows = New-Object 'System.Collections.Generic.List[object]'
    $rsvRows = New-Object 'System.Collections.Generic.List[object]'
    $bkPolRows = New-Object 'System.Collections.Generic.List[object]'

    $vnetRows = New-Object 'System.Collections.Generic.List[object]'
    $subnetRows = New-Object 'System.Collections.Generic.List[object]'
    $peeringRecords = New-Object 'System.Collections.Generic.List[object]'
    $ddosRows = New-Object 'System.Collections.Generic.List[object]'
    $natRows = New-Object 'System.Collections.Generic.List[object]'
    $pipRows = New-Object 'System.Collections.Generic.List[object]'
    $nsgRows = New-Object 'System.Collections.Generic.List[object]'
    $nsgRuleRows = New-Object 'System.Collections.Generic.List[object]'
    $rtRows = New-Object 'System.Collections.Generic.List[object]'
    $peRows = New-Object 'System.Collections.Generic.List[object]'
    $pdnsRows = New-Object 'System.Collections.Generic.List[object]'
    $kvRows = New-Object 'System.Collections.Generic.List[object]'
    $defRows = New-Object 'System.Collections.Generic.List[object]'
    $lockRows = New-Object 'System.Collections.Generic.List[object]'
    $polRows = New-Object 'System.Collections.Generic.List[object]'
    $rbacRows = New-Object 'System.Collections.Generic.List[object]'

    $lawRows = New-Object 'System.Collections.Generic.List[object]'
    $siemRows = New-Object 'System.Collections.Generic.List[object]'
    $diagRows = New-Object 'System.Collections.Generic.List[object]'
    $alertRows = New-Object 'System.Collections.Generic.List[object]'
    $agMonRows = New-Object 'System.Collections.Generic.List[object]'
    $logicRows = New-Object 'System.Collections.Generic.List[object]'
    $budgetRows = New-Object 'System.Collections.Generic.List[object]'
    $advisorRows = New-Object 'System.Collections.Generic.List[object]'
    $autoRows = New-Object 'System.Collections.Generic.List[object]'
    $rebuildMapRows = New-Object 'System.Collections.Generic.List[object]'
    $rebuildParamRows = New-Object 'System.Collections.Generic.List[object]'

    $brownfieldVms = New-Object 'System.Collections.Generic.List[object]'
    $brownfieldExts = New-Object 'System.Collections.Generic.List[object]'
    $brownfieldVnets = New-Object 'System.Collections.Generic.List[object]'
    $brownfieldAllRows = @{
        'microsoft.compute/virtualmachines'            = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.compute/virtualmachines/extensions' = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.hybridcompute/machines'             = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.desktopvirtualization/hostpools'    = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.network/virtualnetworks'            = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.network/routetables'                = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.network/virtualhubs'                = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.network/expressroutecircuits'       = New-Object 'System.Collections.Generic.List[object]'
        'microsoft.network/azurefirewalls'             = New-Object 'System.Collections.Generic.List[object]'
    }

    $diagEligible = 0
    $diagConfigured = 0
    $budgetEligibleSubs = 0
    $budgetConfiguredSubs = 0
    $budgetEvaluatedSubs = 0

    $dsStates = @{}
    function Set-DatasetState([string]$Key, [string]$State) {
        if (-not $dsStates.ContainsKey($Key)) { $dsStates[$Key] = $State; return }
        if ($dsStates[$Key] -eq 'Collected' -or $State -eq 'Collected') { $dsStates[$Key] = 'Collected' }
        elseif ($dsStates[$Key] -eq 'CollectedEmpty' -or $State -eq 'CollectedEmpty') { $dsStates[$Key] = 'CollectedEmpty' }
    }

    foreach ($sd in $subDirs) {
        $subName = $sd.Name
        $sPath = $sd.FullName
        $budgetEligibleSubs++

        # AVD Control Plane
        $ds = Read-SubDataset -SubDir $sPath -Name 'avd-host-pools' -RebuildType 'microsoft.desktopvirtualization/hostpools'
        Set-DatasetState 'hp' $ds.State
        foreach ($hp in $ds.Rows) {
            $name = "$(Get-AvdAsBuiltProp $hp 'name' (Get-AvdAsBuiltProp $hp 'Name' ''))"
            $hpType = "$(Get-AvdAsBuiltProp $hp 'properties.hostPoolType' (Get-AvdAsBuiltProp $hp 'HostPoolType' ''))"
            $lb = "$(Get-AvdAsBuiltProp $hp 'properties.loadBalancerType' (Get-AvdAsBuiltProp $hp 'LoadBalancerType' ''))"
            $maxSess = "$(Get-AvdAsBuiltProp $hp 'properties.maxSessionLimit' (Get-AvdAsBuiltProp $hp 'MaxSessionLimit' ''))"
            $valEnv = "$(Get-AvdAsBuiltProp $hp 'properties.validationEnvironment' (Get-AvdAsBuiltProp $hp 'ValidationEnvironment' ''))"
            $svoc = "$(Get-AvdAsBuiltProp $hp 'properties.startVMOnConnect' (Get-AvdAsBuiltProp $hp 'StartVMOnConnect' ''))"
            $pna = "$(Get-AvdAsBuiltProp $hp 'properties.publicNetworkAccess' (Get-AvdAsBuiltProp $hp 'PublicNetworkAccess' ''))"
            $loc = "$(Get-AvdAsBuiltProp $hp 'location' (Get-AvdAsBuiltProp $hp 'Location' ''))"
            $rdpStr = "$(Get-AvdAsBuiltProp $hp 'properties.customRdpProperty' (Get-AvdAsBuiltProp $hp 'CustomRdpProperty' ''))"
            # Note: registrationInfo.token is explicitly excluded by allowlist
            $hpRows.Add(@($subName, $name, $loc, $hpType, $lb, $maxSess, $valEnv, $svoc, $pna))
            $brownfieldAllRows['microsoft.desktopvirtualization/hostpools'].Add([pscustomobject]@{
                id = "$(Get-AvdAsBuiltProp $hp 'id' '')"; name = $name; location = $loc; properties = @{ hostPoolType = $hpType }
            })
            foreach ($rp in @(Expand-AvdRdpProperties -PropertyString $rdpStr)) {
                $rdpRows.Add(@($subName, $name, $rp.Key, $rp.Type, $rp.Value, $rp.Description))
            }
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'avd-workspaces' -RebuildType 'microsoft.desktopvirtualization/workspaces'
        Set-DatasetState 'ws' $ds.State
        foreach ($w in $ds.Rows) {
            $wsRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $w 'name' (Get-AvdAsBuiltProp $w 'Name' ''))",
                "$(Get-AvdAsBuiltProp $w 'location' (Get-AvdAsBuiltProp $w 'Location' ''))",
                "$(Get-AvdAsBuiltProp $w 'properties.friendlyName' (Get-AvdAsBuiltProp $w 'FriendlyName' ''))",
                "$(Get-AvdAsBuiltProp $w 'properties.publicNetworkAccess' (Get-AvdAsBuiltProp $w 'PublicNetworkAccess' ''))",
                "$(@(Get-AvdAsBuiltProp $w 'properties.applicationGroupReferences' @()).Count)"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'avd-application-groups' -RebuildType 'microsoft.desktopvirtualization/applicationgroups'
        Set-DatasetState 'ag' $ds.State
        foreach ($ag in $ds.Rows) {
            $agRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $ag 'name' (Get-AvdAsBuiltProp $ag 'Name' ''))",
                "$(Get-AvdAsBuiltProp $ag 'properties.applicationGroupType' (Get-AvdAsBuiltProp $ag 'ApplicationGroupType' ''))",
                "$(Get-AvdAsBuiltProp $ag 'properties.hostPoolArmPath' (Get-AvdAsBuiltProp $ag 'HostPoolArmPath' ''))".Split('/')[-1],
                "$(Get-AvdAsBuiltProp $ag 'properties.friendlyName' (Get-AvdAsBuiltProp $ag 'FriendlyName' ''))"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'avd-session-hosts'
        Set-DatasetState 'sh' $ds.State
        foreach ($sh in $ds.Rows) {
            $shRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $sh 'HostPoolName' (Get-AvdAsBuiltProp $sh 'hostPoolName' ''))",
                "$(Get-AvdAsBuiltProp $sh 'Name' (Get-AvdAsBuiltProp $sh 'name' ''))",
                "$(Get-AvdAsBuiltProp $sh 'Status' (Get-AvdAsBuiltProp $sh 'status' ''))",
                "$(Get-AvdAsBuiltProp $sh 'AllowNewSession' (Get-AvdAsBuiltProp $sh 'allowNewSession' ''))",
                "$(Get-AvdAsBuiltProp $sh 'AgentVersion' (Get-AvdAsBuiltProp $sh 'agentVersion' ''))",
                "$(Get-AvdAsBuiltProp $sh 'AssignedUser' (Get-AvdAsBuiltProp $sh 'assignedUser' ''))",
                "$(Get-AvdAsBuiltProp $sh 'LastHeartBeat' (Get-AvdAsBuiltProp $sh 'lastHeartBeat' ''))"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'scaling-plans' -RebuildType 'microsoft.desktopvirtualization/scalingplans'
        Set-DatasetState 'sp' $ds.State
        foreach ($sp in $ds.Rows) {
            $spRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $sp 'name' '')",
                "$(Get-AvdAsBuiltProp $sp 'properties.timeZone' '')",
                "$(Get-AvdAsBuiltProp $sp 'properties.exclusionTag' '')",
                "$(@(Get-AvdAsBuiltProp $sp 'properties.schedules' @()).Count)",
                "$(@(Get-AvdAsBuiltProp $sp 'properties.hostPoolReferences' @()).Count)"
            ))
        }

        $rsApps = Read-SubRestDataset -SubDir $sPath -RestName 'applications'
        Set-DatasetState 'apps' $rsApps.State
        foreach ($a in $rsApps.Rows) {
            $appRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $a 'name' '')",
                "$(Get-AvdAsBuiltProp $a 'properties.friendlyName' '')",
                "$(Get-AvdAsBuiltProp $a 'properties.filePath' '')",
                "$(Get-AvdAsBuiltProp $a 'properties.showInPortal' '')"
            ))
        }

        # Compute, Images & Disks (explicit allowlist: no customData/userData/extension settings/image customize)
        $ds = Read-SubDataset -SubDir $sPath -Name 'virtual-machines' -RebuildType 'microsoft.compute/virtualmachines'
        Set-DatasetState 'vm' $ds.State
        foreach ($vm in $ds.Rows) {
            $vmName = "$(Get-AvdAsBuiltProp $vm 'name' (Get-AvdAsBuiltProp $vm 'Name' ''))"
            $vmLoc = "$(Get-AvdAsBuiltProp $vm 'location' (Get-AvdAsBuiltProp $vm 'Location' ''))"
            $vmSize = "$(Get-AvdAsBuiltProp $vm 'properties.hardwareProfile.vmSize' (Get-AvdAsBuiltProp $vm 'VmSize' ''))"
            $rawPower = "$(Get-AvdAsBuiltProp $vm 'properties.extended.instanceView.powerState.code' (Get-AvdAsBuiltProp $vm 'PowerState' ''))"
            $powerLabel = if ($rawPower -match '(?i)deallocat') {
                'Deallocated: VM compute allocation released; associated charges may remain'
            } elseif ($rawPower -match '(?i)stopped') {
                'Stopped (allocated): compute charges generally continue'
            } elseif ($rawPower) {
                $rawPower
            } else { 'Unknown' }
            $secType = "$(Get-AvdAsBuiltProp $vm 'properties.securityProfile.securityType' '')"
            $lic = "$(Get-AvdAsBuiltProp $vm 'properties.licenseType' '')"
            $zone = (@(Get-AvdAsBuiltProp $vm 'zones' @()) -join ',')
            $vmRows.Add(@($subName, $vmName, $vmLoc, $vmSize, $powerLabel, $secType, $lic, $zone))
            $brownfieldVms.Add([pscustomobject]@{ id = "$(Get-AvdAsBuiltProp $vm 'id' '')"; name = $vmName; location = $vmLoc; vmSize = $vmSize })
            $brownfieldAllRows['microsoft.compute/virtualmachines'].Add([pscustomobject]@{
                id = "$(Get-AvdAsBuiltProp $vm 'id' '')"; name = $vmName; location = $vmLoc; vmSize = $vmSize
                properties = @{ hardwareProfile = @{ vmSize = $vmSize } }
            })
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'disks' -RebuildType 'microsoft.compute/disks'
        Set-DatasetState 'disk' $ds.State
        foreach ($dk in $ds.Rows) {
            $dState = "$(Get-AvdAsBuiltProp $dk 'properties.diskState' '')"
            $owner = "$(Get-AvdAsBuiltProp $dk 'managedBy' '')"
            $flag = if ($dState -ieq 'Unattached' -or -not $owner) { 'Unattached disk: review retention and ownership' } else { 'Attached' }
            $diskRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $dk 'name' '')",
                "$(Get-AvdAsBuiltProp $dk 'sku.name' '')",
                "$(Get-AvdAsBuiltProp $dk 'properties.diskSizeGB' '')",
                $flag,
                "$(Get-AvdAsBuiltProp $dk 'properties.diskIOPSReadWrite' '')",
                "$(Get-AvdAsBuiltProp $dk 'properties.diskMBpsReadWrite' '')"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'vm-extensions' -RebuildType 'microsoft.compute/virtualmachines/extensions'
        Set-DatasetState 'ext' $ds.State
        foreach ($ex in $ds.Rows) {
            # Explicitly drop settings & protectedSettings (allowlist only!)
            $pub = "$(Get-AvdAsBuiltProp $ex 'properties.publisher' (Get-AvdAsBuiltProp $ex 'Publisher' ''))"
            $typ = "$(Get-AvdAsBuiltProp $ex 'properties.type' (Get-AvdAsBuiltProp $ex 'ExtensionType' ''))"
            $extName = "$(Get-AvdAsBuiltProp $ex 'name' (Get-AvdAsBuiltProp $ex 'Name' ''))"
            $st = "$(Get-AvdAsBuiltProp $ex 'properties.provisioningState' (Get-AvdAsBuiltProp $ex 'ProvisioningState' ''))"
            $extRows.Add(@($subName, $extName, $pub, $typ, $st))
            $brownfieldExts.Add([pscustomobject]@{ publisher = $pub; type = $typ; name = $extName })
            $brownfieldAllRows['microsoft.compute/virtualmachines/extensions'].Add([pscustomobject]@{
                id = "$(Get-AvdAsBuiltProp $ex 'id' '')"; name = $extName; properties = @{ publisher = $pub; type = $typ }
            })
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'gallery-versions' -RebuildType 'microsoft.compute/galleries/images/versions'
        Set-DatasetState 'gal' $ds.State
        foreach ($gv in $ds.Rows) {
            $galleryRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $gv 'name' '')",
                "$(Get-AvdAsBuiltProp $gv 'location' '')",
                "$(Get-AvdAsBuiltProp $gv 'properties.publishingProfile.endOfLifeDate' '')",
                "$(@(Get-AvdAsBuiltProp $gv 'properties.publishingProfile.targetRegions' @()).Count)"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'image-templates' -RebuildType 'microsoft.virtualmachineimages/imagetemplates'
        Set-DatasetState 'imgtpl' $ds.State
        foreach ($it in $ds.Rows) {
            # Metadata only: customize/source payloads intentionally excluded
            $imgTplRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $it 'name' '')",
                "$(Get-AvdAsBuiltProp $it 'location' '')",
                "$(Get-AvdAsBuiltProp $it 'properties.provisioningState' '')",
                "$(Get-AvdAsBuiltProp $it 'properties.lastRunStatus.runState' '')"
            ))
        }

        # Storage, ANF & Backup
        $ds = Read-SubDataset -SubDir $sPath -Name 'storage-accounts' -RebuildType 'microsoft.storage/storageaccounts'
        Set-DatasetState 'sa' $ds.State
        foreach ($sa in $ds.Rows) {
            $diagEligible++
            $saRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $sa 'name' (Get-AvdAsBuiltProp $sa 'Name' ''))",
                "$(Get-AvdAsBuiltProp $sa 'sku.name' (Get-AvdAsBuiltProp $sa 'Sku' ''))",
                "$(Get-AvdAsBuiltProp $sa 'properties.minimumTlsVersion' (Get-AvdAsBuiltProp $sa 'MinimumTlsVersion' ''))",
                "$(Get-AvdAsBuiltProp $sa 'properties.allowSharedKeyAccess' '')",
                "$(Get-AvdAsBuiltProp $sa 'properties.publicNetworkAccess' '')",
                "$(Get-AvdAsBuiltProp $sa 'properties.azureFilesIdentityBasedAuthentication.directoryServiceOptions' '')"
            ))
        }

        $rsFs = Read-SubRestDataset -SubDir $sPath -RestName 'file-services'
        Set-DatasetState 'fs' $rsFs.State
        foreach ($fsi in $rsFs.Rows) {
            $fsRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $fsi 'name' 'default')",
                "$(Get-AvdAsBuiltProp $fsi 'properties.protocolSettings.smb.versions' '')",
                "$(Get-AvdAsBuiltProp $fsi 'properties.protocolSettings.smb.channelEncryption' '')",
                "$(Get-AvdAsBuiltProp $fsi 'properties.protocolSettings.smb.kerberosTicketEncryption' '')"
            ))
        }

        $rsSh = Read-SubRestDataset -SubDir $sPath -RestName 'file-shares'
        Set-DatasetState 'shares' $rsSh.State
        foreach ($sr in $rsSh.Rows) {
            $shareRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $sr 'name' '')",
                "$(Get-AvdAsBuiltProp $sr 'properties.shareQuota' '')",
                "$(Get-AvdAsBuiltProp $sr 'properties.accessTier' '')",
                "$(Get-AvdAsBuiltProp $sr 'properties.enabledProtocols' '')"
            ))
        }

        $rsBc = Read-SubRestDataset -SubDir $sPath -RestName 'blob-containers'
        Set-DatasetState 'blobs' $rsBc.State
        foreach ($bc in $rsBc.Rows) {
            $blobRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $bc 'name' '')",
                "$(Get-AvdAsBuiltProp $bc 'properties.publicAccess' 'None')",
                "$(Get-AvdAsBuiltProp $bc 'properties.hasImmutabilityPolicy' '')"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'anf-pools' -RebuildType 'microsoft.netapp/netappaccounts/capacitypools'
        Set-DatasetState 'anf' $ds.State
        foreach ($ap in $ds.Rows) {
            $anfRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $ap 'name' '')",
                "$(Get-AvdAsBuiltProp $ap 'location' '')",
                "$(Get-AvdAsBuiltProp $ap 'properties.serviceLevel' '')",
                "$(Get-AvdAsBuiltProp $ap 'properties.size' '')"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'recovery-services-vaults' -RebuildType 'microsoft.recoveryservices/vaults'
        Set-DatasetState 'rsv' $ds.State
        foreach ($rv in $ds.Rows) {
            $rsvRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $rv 'name' (Get-AvdAsBuiltProp $rv 'Name' ''))",
                "$(Get-AvdAsBuiltProp $rv 'location' (Get-AvdAsBuiltProp $rv 'Location' ''))",
                "$(Get-AvdAsBuiltProp $rv 'properties.publicNetworkAccess' '')"
            ))
        }

        $rsBp = Read-SubRestDataset -SubDir $sPath -RestName 'backup-policies'
        Set-DatasetState 'bkpol' $rsBp.State
        foreach ($bp in $rsBp.Rows) {
            $bkPolRows.Add(@($subName, "$(Get-AvdAsBuiltProp $bp 'name' '')", "$(Get-AvdAsBuiltProp $bp 'properties.backupManagementType' '')"))
        }

        # Networking & Security
        $dsGw = Read-SubDataset -SubDir $sPath -Name 'virtual-network-gateways' -RebuildType 'microsoft.network/virtualnetworkgateways'
        $dsFw = Read-SubDataset -SubDir $sPath -Name 'azure-firewalls' -RebuildType 'microsoft.network/azurefirewalls'
        $ds = Read-SubDataset -SubDir $sPath -Name 'virtual-networks' -RebuildType 'microsoft.network/virtualnetworks'
        Set-DatasetState 'vnet' $ds.State
        foreach ($vn in $ds.Rows) {
            $vnName = "$(Get-AvdAsBuiltProp $vn 'name' (Get-AvdAsBuiltProp $vn 'Name' ''))"
            $vnId = "$(Get-AvdAsBuiltProp $vn 'id' '')"
            $prefixes = (@(Get-AvdAsBuiltProp $vn 'properties.addressSpace.addressPrefixes' @()) -join ', ')
            $dns = (@(Get-AvdAsBuiltProp $vn 'properties.dhcpOptions.dnsServers' @()) -join ', ')
            $ddos = "$(Get-AvdAsBuiltProp $vn 'properties.enableDdosProtection' 'false')"
            $subs = @(Get-AvdAsBuiltProp $vn 'properties.subnets' @())
            foreach ($sb in $subs) {
                $sbn = "$(Get-AvdAsBuiltProp $sb 'name' '')"
                $subnetRows.Add(@(
                    $subName, $vnName, $sbn,
                    "$(Get-AvdAsBuiltProp $sb 'properties.addressPrefix' '')",
                    "$(Get-AvdAsBuiltProp $sb 'properties.networkSecurityGroup.id' '')".Split('/')[-1],
                    "$(Get-AvdAsBuiltProp $sb 'properties.routeTable.id' '')".Split('/')[-1],
                    "$(Get-AvdAsBuiltProp $sb 'properties.natGateway.id' '')".Split('/')[-1],
                    "$(Get-AvdAsBuiltProp $sb 'properties.defaultOutboundAccess' '')"
                ))
            }
            $roleObj = Get-AvdAsBuiltVnetRole -Vnet $vn -VirtualNetworkGateways $dsGw.Rows -AzureFirewalls $dsFw.Rows
            $roleHint = if ($roleObj.Role -eq 'Hub') { 'Inferred hub (' + ($roleObj.Evidence -join ', ') + ')' } else { 'Spoke / standalone' }
            $vnetRows.Add(@($subName, $vnName, $prefixes, $dns, $ddos, "$($subs.Count)", $roleHint))
            $brownfieldVnets.Add($vn)
            $brownfieldAllRows['microsoft.network/virtualnetworks'].Add($vn)
            foreach ($peer in @(Get-AvdAsBuiltProp $vn 'properties.virtualNetworkPeerings' @())) {
                $peeringRecords.Add([pscustomobject]@{
                    SubName       = $subName
                    LocalId       = $vnId.ToLowerInvariant()
                    LocalName     = $vnName
                    PeeringName   = "$(Get-AvdAsBuiltProp $peer 'name' '')"
                    RemoteId      = "$(Get-AvdAsBuiltProp $peer 'properties.remoteVirtualNetwork.id' '')".ToLowerInvariant()
                    RemoteName    = "$(Get-AvdAsBuiltProp $peer 'properties.remoteVirtualNetwork.id' '')".Split('/')[-1]
                    PeeringState  = "$(Get-AvdAsBuiltProp $peer 'properties.peeringState' 'Unknown')"
                    AllowFwd      = "$(Get-AvdAsBuiltProp $peer 'properties.allowForwardedTraffic' '')"
                    UseRemoteGw   = "$(Get-AvdAsBuiltProp $peer 'properties.useRemoteGateways' '')"
                })
            }
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'ddos-plans' -RebuildType 'microsoft.network/ddosprotectionplans'
        Set-DatasetState 'ddos' $ds.State
        foreach ($dd in $ds.Rows) {
            $ddosRows.Add(@($subName, "$(Get-AvdAsBuiltProp $dd 'name' '')", "$(Get-AvdAsBuiltProp $dd 'location' '')", "$(Get-AvdAsBuiltProp $dd 'properties.provisioningState' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'nat-gateways' -RebuildType 'microsoft.network/natgateways'
        Set-DatasetState 'nat' $ds.State
        foreach ($ng in $ds.Rows) {
            $natRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $ng 'name' '')",
                "$(Get-AvdAsBuiltProp $ng 'sku.name' '')",
                "$(@(Get-AvdAsBuiltProp $ng 'properties.publicIpAddresses' @()).Count)",
                "$(@(Get-AvdAsBuiltProp $ng 'properties.subnets' @()).Count)"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'public-ips' -RebuildType 'microsoft.network/publicipaddresses'
        Set-DatasetState 'pip' $ds.State
        foreach ($ip in $ds.Rows) {
            $assoc = "$(Get-AvdAsBuiltProp $ip 'properties.ipConfiguration.id' (Get-AvdAsBuiltProp $ip 'AssociatedTo' ''))"
            $assocState = if ($assoc) { 'Associated' } else { 'Unassociated: review utilization and applicable charges' }
            $pipRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $ip 'name' (Get-AvdAsBuiltProp $ip 'Name' ''))",
                "$(Get-AvdAsBuiltProp $ip 'sku.name' (Get-AvdAsBuiltProp $ip 'Sku' ''))",
                "$(Get-AvdAsBuiltProp $ip 'properties.publicIPAllocationMethod' '')",
                $assocState
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'nsgs' -RebuildType 'microsoft.network/networksecuritygroups'
        Set-DatasetState 'nsg' $ds.State
        foreach ($nsg in $ds.Rows) {
            $rules = @(Get-AvdAsBuiltProp $nsg 'properties.securityRules' @())
            $nsgName = "$(Get-AvdAsBuiltProp $nsg 'name' (Get-AvdAsBuiltProp $nsg 'Name' ''))"
            $nsgRows.Add(@($subName, $nsgName, "$(Get-AvdAsBuiltProp $nsg 'location' '')", "$($rules.Count)"))
            if ($DetailLevel -eq 'Detailed') {
                foreach ($rl in $rules) {
                    $nsgRuleRows.Add(@(
                        $subName, $nsgName,
                        "$(Get-AvdAsBuiltProp $rl 'name' '')",
                        "$(Get-AvdAsBuiltProp $rl 'properties.direction' '')",
                        "$(Get-AvdAsBuiltProp $rl 'properties.access' '')",
                        "$(Get-AvdAsBuiltProp $rl 'properties.priority' '')",
                        "$(Get-AvdAsBuiltProp $rl 'properties.protocol' '')",
                        "$(Get-AvdAsBuiltProp $rl 'properties.destinationPortRange' '')"
                    ))
                }
            }
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'route-tables' -RebuildType 'microsoft.network/routetables'
        Set-DatasetState 'rt' $ds.State
        foreach ($rt in $ds.Rows) {
            $routes = @(Get-AvdAsBuiltProp $rt 'properties.routes' @())
            $rtRows.Add(@($subName, "$(Get-AvdAsBuiltProp $rt 'name' (Get-AvdAsBuiltProp $rt 'Name' ''))", "$($routes.Count)"))
            $brownfieldAllRows['microsoft.network/routetables'].Add($rt)
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'private-endpoints' -RebuildType 'microsoft.network/privateendpoints'
        Set-DatasetState 'pe' $ds.State
        foreach ($pe in $ds.Rows) {
            $peRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $pe 'name' (Get-AvdAsBuiltProp $pe 'Name' ''))",
                "$(Get-AvdAsBuiltProp $pe 'properties.subnet.id' '')".Split('/')[-1],
                "$(Get-AvdAsBuiltProp $pe 'properties.provisioningState' '')"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'private-dns-zones' -RebuildType 'microsoft.network/privatednszones'
        Set-DatasetState 'pdns' $ds.State
        foreach ($dz in $ds.Rows) {
            $pdnsRows.Add(@($subName, "$(Get-AvdAsBuiltProp $dz 'name' '')", "$(Get-AvdAsBuiltProp $dz 'properties.numberOfVirtualNetworkLinks' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'key-vaults' -RebuildType 'microsoft.keyvault/vaults'
        Set-DatasetState 'kv' $ds.State
        foreach ($kv in $ds.Rows) {
            $kvRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $kv 'name' (Get-AvdAsBuiltProp $kv 'Name' ''))",
                "$(Get-AvdAsBuiltProp $kv 'properties.enableRbacAuthorization' '')",
                "$(Get-AvdAsBuiltProp $kv 'properties.enableSoftDelete' '')",
                "$(Get-AvdAsBuiltProp $kv 'properties.enablePurgeProtection' '')",
                "$(Get-AvdAsBuiltProp $kv 'properties.publicNetworkAccess' '')"
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'defender-pricings' -RebuildType 'microsoft.security/pricings'
        Set-DatasetState 'def' $ds.State
        foreach ($dp in $ds.Rows) {
            $defRows.Add(@($subName, "$(Get-AvdAsBuiltProp $dp 'name' '')", "$(Get-AvdAsBuiltProp $dp 'properties.pricingTier' '')", "$(Get-AvdAsBuiltProp $dp 'properties.subPlan' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'locks' -RebuildType 'microsoft.authorization/locks'
        Set-DatasetState 'lock' $ds.State
        foreach ($lk in $ds.Rows) {
            $lockRows.Add(@($subName, "$(Get-AvdAsBuiltProp $lk 'name' '')", "$(Get-AvdAsBuiltProp $lk 'properties.level' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'policy-assignments' -RebuildType 'microsoft.authorization/policyassignments'
        Set-DatasetState 'pol' $ds.State
        foreach ($pa in $ds.Rows) {
            $pSummary = Get-PolicyParamSummary -ParamsObj (Get-AvdAsBuiltProp $pa 'properties.parameters' $null)
            $polRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $pa 'properties.displayName' (Get-AvdAsBuiltProp $pa 'name' ''))",
                "$(Get-AvdAsBuiltProp $pa 'properties.enforcementMode' 'Default')",
                $pSummary
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'role-assignments'
        Set-DatasetState 'rbac' $ds.State
        foreach ($rb in $ds.Rows) {
            $rbacRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $rb 'RoleDefinitionName' (Get-AvdAsBuiltProp $rb 'role' ''))",
                "$(Get-AvdAsBuiltProp $rb 'ObjectType' (Get-AvdAsBuiltProp $rb 'principalType' ''))",
                "$(Get-AvdAsBuiltProp $rb 'Scope' (Get-AvdAsBuiltProp $rb 'scope' ''))"
            ))
        }

        # Monitoring, SIEM runtime & Cost Governance
        $ds = Read-SubDataset -SubDir $sPath -Name 'log-analytics-workspaces' -RebuildType 'microsoft.operationalinsights/workspaces'
        Set-DatasetState 'law' $ds.State
        foreach ($lw in $ds.Rows) {
            $lawRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $lw 'name' (Get-AvdAsBuiltProp $lw 'Name' ''))",
                "$(Get-AvdAsBuiltProp $lw 'properties.sku.name' '')",
                "$(Get-AvdAsBuiltProp $lw 'properties.retentionInDays' '')",
                (Get-TypedQuotaState -WorkspaceObj $lw)
            ))
        }

        $srPath = Join-Path $sPath 'rebuild/rest/siem-runtime.json'
        if (Test-Path -LiteralPath $srPath -PathType Leaf) {
            Set-DatasetState 'siem' 'Collected'
            $srObj = Read-AvdAsBuiltJsonFile -Path $srPath
            if ($null -ne $srObj) {
                $siemRows.Add(@(
                    $subName,
                    "$(Get-AvdAsBuiltProp $srObj 'observedUtc' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'uncappedWorkspaces' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'quotaQueryStatus' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'quotaSaturatedEvents' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'billingAccountReadAccess' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'billingAccountHeadroomStatus' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'projectedMonthlyGb' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'sentinelEnabled' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'defenderPortalLinked' 'Unknown')",
                    "$(Get-AvdAsBuiltProp $srObj 'sentinelDataLakeAttached' 'Unknown')"
                ))
            }
        } else {
            Set-DatasetState 'siem' 'Unknown'
        }

        foreach ($diagName in @('diagnostic-settings', 'storage-diagnostic-settings', 'storage-blob-diagnostic-settings', 'storage-account-diagnostic-settings')) {
            $rds = Read-SubRestDataset -SubDir $sPath -RestName $diagName
            Set-DatasetState "diag-$diagName" $rds.State
            foreach ($dg in $rds.Rows) {
                $diagConfigured++
                $diagRows.Add(@(
                    $subName, $diagName,
                    "$(Get-AvdAsBuiltProp $dg 'name' '')",
                    "$(Get-AvdAsBuiltProp $dg 'properties.workspaceId' '')".Split('/')[-1]
                ))
            }
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'action-groups' -RebuildType 'microsoft.insights/actiongroups'
        Set-DatasetState 'agmon' $ds.State
        foreach ($acm in $ds.Rows) {
            # Metadata only: webhookReceivers explicitly excluded
            $agMonRows.Add(@($subName, "$(Get-AvdAsBuiltProp $acm 'name' '')", "$(Get-AvdAsBuiltProp $acm 'properties.groupShortName' '')", "$(Get-AvdAsBuiltProp $acm 'properties.enabled' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'scheduled-query-rules' -RebuildType 'microsoft.insights/scheduledqueryrules'
        Set-DatasetState 'alerts' $ds.State
        foreach ($al in $ds.Rows) {
            $qPreview = "$(Get-AvdAsBuiltProp $al 'properties.criteria.allOf[0].query' '')"
            if ($qPreview.Length -gt 500) { $qPreview = $qPreview.Substring(0, 497) + '...' }
            $alertRows.Add(@($subName, "$(Get-AvdAsBuiltProp $al 'name' '')", "$(Get-AvdAsBuiltProp $al 'properties.enabled' '')", "$(Get-AvdAsBuiltProp $al 'properties.severity' '')", $qPreview))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'logic-apps' -RebuildType 'microsoft.logic/workflows'
        Set-DatasetState 'logic' $ds.State
        foreach ($la in $ds.Rows) {
            # Metadata only: Detailed trigger payloads explicitly excluded
            $logicRows.Add(@($subName, "$(Get-AvdAsBuiltProp $la 'name' '')", "$(Get-AvdAsBuiltProp $la 'location' '')", "$(Get-AvdAsBuiltProp $la 'properties.state' '')"))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'automation-accounts' -RebuildType 'microsoft.automation/automationaccounts'
        Set-DatasetState 'auto' $ds.State
        foreach ($aa in $ds.Rows) {
            $autoRows.Add(@($subName, "$(Get-AvdAsBuiltProp $aa 'name' '')", "$(Get-AvdAsBuiltProp $aa 'location' '')", "$(Get-AvdAsBuiltProp $aa 'properties.sku.name' '')"))
        }

        $rsBud = Read-SubRestDataset -SubDir $sPath -RestName 'budgets'
        Set-DatasetState 'budgets' $rsBud.State
        if ($rsBud.State -in @('Collected', 'CollectedEmpty')) { $budgetEvaluatedSubs++ }
        if ($rsBud.Rows.Count -gt 0) { $budgetConfiguredSubs++ }
        foreach ($bd in $rsBud.Rows) {
            $withAg = Get-AvdAsBuiltProp $bd 'withActionGroup' $null
            $withAgText = if ($null -eq $withAg) { 'Unknown' } else { "$withAg (configured linkage observed; effective alerting not verified)" }
            $budgetRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $bd 'name' '')",
                "$(Get-AvdAsBuiltProp $bd 'properties.amount' '')",
                "$(Get-AvdAsBuiltProp $bd 'properties.timeGrain' '')",
                $withAgText
            ))
        }

        $ds = Read-SubDataset -SubDir $sPath -Name 'advisor' -RebuildType 'microsoft.advisor/recommendations'
        Set-DatasetState 'advisor' $ds.State
        foreach ($ad in $ds.Rows) {
            $advisorRows.Add(@(
                $subName,
                "$(Get-AvdAsBuiltProp $ad 'properties.category' '')",
                "$(Get-AvdAsBuiltProp $ad 'properties.impact' '')",
                "$(Get-AvdAsBuiltProp $ad 'properties.shortDescription.problem' '')"
            ))
        }

        # Rebuild map
        $rmPath = Join-Path $sPath 'rebuild/rebuild-map.json'
        if (Test-Path -LiteralPath $rmPath -PathType Leaf) {
            $rm = Read-AvdAsBuiltJsonFile -Path $rmPath
            foreach ($mapItem in @(ConvertTo-AsBuiltArray -Value $rm)) {
                $hpN = "$(Get-AvdAsBuiltProp $mapItem 'hostPool' (Get-AvdAsBuiltProp $mapItem 'name' ''))"
                $cov = Get-AvdAsBuiltProp $mapItem 'coverage' $null
                $rebuildMapRows.Add(@(
                    $subName, $hpN,
                    "$(Get-AvdAsBuiltProp $cov 'found' 0)",
                    "$(Get-AvdAsBuiltProp $cov 'derived' 0)",
                    "$(Get-AvdAsBuiltProp $cov 'secret' 0)",
                    "$(Get-AvdAsBuiltProp $cov 'unknown' 0)"
                ))
                if ($DetailLevel -eq 'Detailed') {
                    foreach ($pm in @(Get-AvdAsBuiltProp $mapItem 'parameters' @())) {
                        $rebuildParamRows.Add(@($subName, $hpN, "$(Get-AvdAsBuiltProp $pm 'name' '')", "$(Get-AvdAsBuiltProp $pm 'status' '')"))
                    }
                }
            }
        }
    }

    # Resolve peering states (evidence-qualified)
    $knownVnetIds = @{}
    foreach ($vnObj in $brownfieldVnets) {
        $idStr = "$(Get-AvdAsBuiltProp $vnObj 'id' '')".ToLowerInvariant()
        if ($idStr) { $knownVnetIds[$idStr] = $true }
    }
    $peeringPairs = @{}
    foreach ($pr in $peeringRecords) {
        $peeringPairs["$($pr.LocalId)->$($pr.RemoteId)"] = $true
    }
    $peeringTableRows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pr in $peeringRecords) {
        $stateQual = if ($pr.PeeringState -ine 'Connected') {
            "NonConnected ($($pr.PeeringState))"
        } elseif (-not $knownVnetIds.ContainsKey($pr.RemoteId)) {
            'RemoteNotCollected'
        } elseif ($peeringPairs.ContainsKey("$($pr.RemoteId)->$($pr.LocalId)")) {
            'Reciprocal'
        } else {
            'MissingReciprocal'
        }
        $peeringTableRows.Add(@($pr.SubName, $pr.LocalName, $pr.PeeringName, $pr.RemoteName, $stateQual, $pr.AllowFwd, $pr.UseRemoteGw))
    }

    # Deterministic sorting across tables
    $hpRowsSorted = (Get-AsBuiltSorted $hpRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $rdpRowsSorted = (Get-AsBuiltSorted $rdpRows.ToArray() { param($r) "$($r[0])|$($r[1])|$($r[2])" })
    $wsRowsSorted = (Get-AsBuiltSorted $wsRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $agRowsSorted = (Get-AsBuiltSorted $agRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $shRowsSorted = (Get-AsBuiltSorted $shRows.ToArray() { param($r) "$($r[0])|$($r[1])|$($r[2])" })
    $spRowsSorted = (Get-AsBuiltSorted $spRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $appRowsSorted = (Get-AsBuiltSorted $appRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $vmRowsSorted = (Get-AsBuiltSorted $vmRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $diskRowsSorted = (Get-AsBuiltSorted $diskRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $extRowsSorted = (Get-AsBuiltSorted $extRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $saRowsSorted = (Get-AsBuiltSorted $saRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $vnetRowsSorted = (Get-AsBuiltSorted $vnetRows.ToArray() { param($r) "$($r[0])|$($r[1])" })
    $subnetRowsSorted = (Get-AsBuiltSorted $subnetRows.ToArray() { param($r) "$($r[0])|$($r[1])|$($r[2])" })
    $peeringTableSorted = (Get-AsBuiltSorted $peeringTableRows.ToArray() { param($r) "$($r[0])|$($r[1])|$($r[2])" })

    # Brownfield classification using lib/AvdAnyEstate.psm1
    $sigs = $null
    try { $sigs = Get-AvdVendorSignatures } catch { $warnings.Add('Vendor signatures file unavailable.') }
    $joinRes = Get-AvdJoinModel -Extensions $brownfieldExts.ToArray()
    $mgmtRes = @(Get-AvdManagementPlaneClassification -Rows $brownfieldAllRows -Signatures $sigs)
    $vdiCluster = Get-AvdVdiClusterSummary -Rows $brownfieldAllRows -Source 'lab' -Signatures $sigs
    $topoModes = New-Object 'System.Collections.Generic.List[string]'
    foreach ($vn in $brownfieldVnets) {
        try {
            $ct = Get-AvdConnectivityTopology -Vnet $vn -RouteTables $brownfieldAllRows['microsoft.network/routetables'].ToArray()
            if ($ct.connectivityMode -and -not $topoModes.Contains($ct.connectivityMode)) { $topoModes.Add($ct.connectivityMode) }
        } catch {
            # Pre-existing PS 5.1 StrictMode single-subnet unwrap in lib/AvdAnyEstate.psm1:194
            if (-not $topoModes.Contains('Unknown')) { $topoModes.Add('Unknown') }
        }
    }

    # Build Mermaid diagram (bounded, sanitized, Init directive only)
    $mermaidLines = New-Object 'System.Collections.Generic.List[string]'
    try {
        $cssRaw = Read-AvdAsBuiltUtf8Text -Path (Join-Path $script:RepoRoot 'site/assets/avd-ops.css')
        $theme = Get-AvdcsMermaidTheme -Css $cssRaw -Theme 'light'
        $mermaidLines.Add($theme.Init)
    } catch {
        # Fallback if site/assets not beside module
        $null = $_
    }
    $mermaidLines.Add('flowchart LR')
    $nodeCount = 0
    foreach ($vr in $vnetRowsSorted) {
        if ($nodeCount -ge $script:MaxTopoElements) { break }
        $nid = ConvertTo-AsBuiltMermaidId -Prefix 'v' -Raw "$($vr[0])_$($vr[1])"
        $lbl = ConvertTo-AsBuiltMermaidLabel -Raw "$($vr[1])"
        $mermaidLines.Add("  $nid[""$lbl""]")
        $nodeCount++
    }
    $edgeCount = 0
    foreach ($pr in $peeringRecords) {
        if ($edgeCount -ge $script:MaxTopoElements) { break }
        $src = ConvertTo-AsBuiltMermaidId -Prefix 'v' -Raw "$($pr.SubName)_$($pr.LocalName)"
        $dst = ConvertTo-AsBuiltMermaidId -Prefix 'r' -Raw "$($pr.RemoteName)"
        $lbl = ConvertTo-AsBuiltMermaidLabel -Raw "$($pr.PeeringState)"
        $mermaidLines.Add("  $src -->|$lbl| $dst")
        $edgeCount++
    }
    if ($vnetRowsSorted.Count -eq 0) {
        $mermaidLines.Add('  empty["No VNets collected"]')
    }
    $mermaidText = $mermaidLines -join "`n"

    # Build sections in stable blueprint numbering order
    $builtSections = New-Object 'System.Collections.Generic.List[object]'
    $genUtc = if ($Deterministic) { $script:FixedUtc } else { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
    $docTitle = if ($EnvironmentName) { "AVD As-Built Documentation - $EnvironmentName" } else { 'AVD As-Built Documentation' }

    # Section 1: Executive Summary
    if ($activeSections -contains 'executive') {
        $missingBud = $budgetEvaluatedSubs - $budgetConfiguredSubs
        $execBlocks = @(
            [pscustomobject]@{
                type  = 'kpis'
                items = @(
                    @{ label = 'Subscriptions'; value = "$($subDirs.Count)" }
                    @{ label = 'Host Pools'; value = "$($hpRowsSorted.Count)" }
                    @{ label = 'Session Hosts'; value = "$($shRowsSorted.Count)" }
                    @{ label = 'Workspaces'; value = "$($wsRowsSorted.Count)" }
                    @{ label = 'App Groups'; value = "$($agRowsSorted.Count)" }
                    @{ label = 'VNets'; value = "$($vnetRowsSorted.Count)" }
                )
            }
            [pscustomobject]@{
                type     = 'callout'
                severity = 'info'
                text     = "Join model observed: $($joinRes.joinModel). Connectivity modes: $(if ($topoModes.Count) { $topoModes -join ', ' } else { 'Unknown' }). Manifest status: $manifestStatus."
            }
        )
        if ($budgetEvaluatedSubs -gt 0 -and $missingBud -gt 0) {
            $execBlocks += [pscustomobject]@{
                type     = 'callout'
                severity = 'warn'
                text     = "Cost governance: $missingBud of $budgetEvaluatedSubs evaluated subscription(s) have no Consumption Budget discovered ($budgetEligibleSubs eligible)."
            }
        }
        $builtSections.Add([pscustomobject]@{ number = 1; id = 'executive'; slug = (ConvertTo-AsBuiltSlug 1 'Executive Summary'); anchor = (ConvertTo-AsBuiltGitHubAnchor 1 'Executive Summary'); title = 'Executive Summary & KPIs'; blocks = $execBlocks })
    }

    # Section 2: AVD Control Plane
    if ($activeSections -contains 'avd') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'Host Pools' -Columns @('Subscription', 'Name', 'Location', 'Type', 'Load Balancer', 'Max Sessions', 'Validation', 'Start VM on Connect', 'Public Access') -AllRows $hpRowsSorted -RowCap $rowCap -SourcePath 'avd-host-pools.json' -DatasetState ($dsStates['hp'] -as [string]) -EmptyCollectedText 'No host pools discovered in collected subscriptions.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($DetailLevel -ne 'Executive') {
            $b.Add((New-AsBuiltTableBlock -Title 'Decoded Custom RDP Properties' -Columns @('Subscription', 'Host Pool', 'Property', 'Type', 'Value', 'Meaning') -AllRows $rdpRowsSorted -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.desktopvirtualization-hostpools.json' -DatasetState ($dsStates['hp'] -as [string]) -EmptyCollectedText 'No custom RDP properties configured.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Workspaces' -Columns @('Subscription', 'Name', 'Location', 'Friendly Name', 'Public Access', 'App Groups') -AllRows $wsRowsSorted -RowCap $rowCap -SourcePath 'avd-workspaces.json' -DatasetState ($dsStates['ws'] -as [string]) -EmptyCollectedText 'No workspaces discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Application Groups' -Columns @('Subscription', 'Name', 'Type', 'Host Pool', 'Friendly Name') -AllRows $agRowsSorted -RowCap $rowCap -SourcePath 'avd-application-groups.json' -DatasetState ($dsStates['ag'] -as [string]) -EmptyCollectedText 'No application groups discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Published RemoteApps' -Columns @('Subscription', 'Name', 'Friendly Name', 'File Path', 'Show in Portal') -AllRows $appRowsSorted -RowCap $rowCap -SourcePath 'rebuild/rest/applications.json' -DatasetState ($dsStates['apps'] -as [string]) -EmptyCollectedText 'No published RemoteApps discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Scaling Plans' -Columns @('Subscription', 'Name', 'Time Zone', 'Exclusion Tag', 'Schedules', 'Host Pools') -AllRows $spRowsSorted -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.desktopvirtualization-scalingplans.json' -DatasetState ($dsStates['sp'] -as [string]) -EmptyCollectedText 'No scaling plans discovered in collected subscriptions.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Session Hosts' -Columns @('Subscription', 'Host Pool', 'Name', 'Status', 'Allow New Session', 'Agent Version', 'Assigned User', 'Last Heartbeat') -AllRows $shRowsSorted -RowCap $rowCap -SourcePath 'avd-session-hosts.json' -DatasetState ($dsStates['sh'] -as [string]) -EmptyCollectedText 'No session hosts discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        $builtSections.Add([pscustomobject]@{ number = 2; id = 'avd'; slug = (ConvertTo-AsBuiltSlug 2 'AVD Control Plane'); anchor = (ConvertTo-AsBuiltGitHubAnchor 2 'AVD Control Plane'); title = 'AVD Control Plane'; blocks = $b.ToArray() })
    }

    # Section 3: Compute, Images & Azure Local
    if ($activeSections -contains 'compute') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'Virtual Machines' -Columns @('Subscription', 'Name', 'Location', 'Size', 'Power State / Billing Note', 'Security Type', 'License', 'Zones') -AllRows $vmRowsSorted -RowCap $rowCap -SourcePath 'virtual-machines.json' -DatasetState ($dsStates['vm'] -as [string]) -EmptyCollectedText 'No virtual machines discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($DetailLevel -ne 'Executive') {
            $b.Add((New-AsBuiltTableBlock -Title 'Managed Disks (including Unattached)' -Columns @('Subscription', 'Name', 'SKU', 'Size GiB', 'Attachment / Review Note', 'IOPS', 'MBps') -AllRows $diskRowsSorted -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.compute-disks.json' -DatasetState ($dsStates['disk'] -as [string]) -EmptyCollectedText 'No managed disks discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Compute Gallery Image Versions' -Columns @('Subscription', 'Version', 'Location', 'End of Life', 'Target Regions') -AllRows $galleryRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.compute-galleries-images-versions.json' -DatasetState ($dsStates['gal'] -as [string]) -EmptyCollectedText 'No gallery image versions discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Image Templates (metadata only)' -Columns @('Subscription', 'Name', 'Location', 'Provisioning State', 'Last Run State') -AllRows $imgTplRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.virtualmachineimages-imagetemplates.json' -DatasetState ($dsStates['imgtpl'] -as [string]) -EmptyCollectedText 'No image templates discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        if ($DetailLevel -eq 'Detailed') {
            $b.Add((New-AsBuiltTableBlock -Title 'VM Extensions (allowlisted metadata)' -Columns @('Subscription', 'Name', 'Publisher', 'Type', 'Provisioning State') -AllRows $extRowsSorted -RowCap $rowCap -SourcePath 'vm-extensions.json' -DatasetState ($dsStates['ext'] -as [string]) -EmptyCollectedText 'No VM extensions discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        $builtSections.Add([pscustomobject]@{ number = 3; id = 'compute'; slug = (ConvertTo-AsBuiltSlug 3 'Compute Images'); anchor = (ConvertTo-AsBuiltGitHubAnchor 3 'Compute Images'); title = 'Compute, Images & Azure Local'; blocks = $b.ToArray() })
    }

    # Section 4: Profile Storage, ANF & Backup
    if ($activeSections -contains 'storage') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'Storage Accounts' -Columns @('Subscription', 'Name', 'SKU', 'Min TLS', 'Shared Key Access', 'Public Access', 'Identity Auth') -AllRows $saRowsSorted -RowCap $rowCap -SourcePath 'storage-accounts.json' -DatasetState ($dsStates['sa'] -as [string]) -EmptyCollectedText 'No storage accounts discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($DetailLevel -ne 'Executive') {
            $b.Add((New-AsBuiltTableBlock -Title 'File Services (SMB Settings)' -Columns @('Subscription', 'Name', 'SMB Versions', 'Channel Encryption', 'Kerberos Encryption') -AllRows $fsRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/file-services.json' -DatasetState ($dsStates['fs'] -as [string]) -EmptyCollectedText 'No file services discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Azure Files Shares' -Columns @('Subscription', 'Name', 'Quota GiB', 'Tier', 'Protocol') -AllRows $shareRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/file-shares.json' -DatasetState ($dsStates['shares'] -as [string]) -EmptyCollectedText 'No Azure Files shares discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Blob Containers' -Columns @('Subscription', 'Name', 'Public Access', 'Immutability Policy') -AllRows $blobRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/blob-containers.json' -DatasetState ($dsStates['blobs'] -as [string]) -EmptyCollectedText 'No blob containers discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Azure NetApp Files Capacity Pools' -Columns @('Subscription', 'Name', 'Location', 'Service Level', 'Provisioned Size (bytes)') -AllRows $anfRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.netapp-netappaccounts-capacitypools.json' -DatasetState ($dsStates['anf'] -as [string]) -EmptyCollectedText 'No ANF capacity pools discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Recovery Services Vaults' -Columns @('Subscription', 'Name', 'Location', 'Public Access') -AllRows $rsvRows.ToArray() -RowCap $rowCap -SourcePath 'recovery-services-vaults.json' -DatasetState ($dsStates['rsv'] -as [string]) -EmptyCollectedText 'No Recovery Services vaults discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Backup Policies' -Columns @('Subscription', 'Name', 'Management Type') -AllRows $bkPolRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/backup-policies.json' -DatasetState ($dsStates['bkpol'] -as [string]) -EmptyCollectedText 'No backup policies discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        $builtSections.Add([pscustomobject]@{ number = 4; id = 'storage'; slug = (ConvertTo-AsBuiltSlug 4 'Profile Storage'); anchor = (ConvertTo-AsBuiltGitHubAnchor 4 'Profile Storage'); title = 'Profile Storage, ANF & Backup'; blocks = $b.ToArray() })
    }

    # Section 5: Networking & Security
    if ($activeSections -contains 'networking') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'Virtual Networks' -Columns @('Subscription', 'Name', 'Prefixes', 'Custom DNS', 'DDoS', 'Subnets', 'Inferred Role') -AllRows $vnetRowsSorted -RowCap $rowCap -SourcePath 'virtual-networks.json' -DatasetState ($dsStates['vnet'] -as [string]) -EmptyCollectedText 'No virtual networks discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($DetailLevel -ne 'Executive') {
            $b.Add((New-AsBuiltTableBlock -Title 'Subnets' -Columns @('Subscription', 'VNet', 'Subnet', 'Prefix', 'NSG', 'Route Table', 'NAT GW', 'Default Outbound') -AllRows $subnetRowsSorted -RowCap $rowCap -SourcePath 'virtual-networks.json' -DatasetState ($dsStates['vnet'] -as [string]) -EmptyCollectedText 'No subnets discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'DDoS Protection Plans' -Columns @('Subscription', 'Name', 'Location', 'State') -AllRows $ddosRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.network-ddosprotectionplans.json' -DatasetState ($dsStates['ddos'] -as [string]) -EmptyCollectedText 'No DDoS protection plans discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'NAT Gateways' -Columns @('Subscription', 'Name', 'SKU', 'Public IPs', 'Subnets') -AllRows $natRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.network-natgateways.json' -DatasetState ($dsStates['nat'] -as [string]) -EmptyCollectedText 'No NAT gateways discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Public IP Addresses' -Columns @('Subscription', 'Name', 'SKU', 'Allocation', 'Association / Review Note') -AllRows $pipRows.ToArray() -RowCap $rowCap -SourcePath 'public-ips.json' -DatasetState ($dsStates['pip'] -as [string]) -EmptyCollectedText 'No public IPs discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'NSGs Summary' -Columns @('Subscription', 'Name', 'Location', 'Custom Rules') -AllRows $nsgRows.ToArray() -RowCap $rowCap -SourcePath 'nsgs.json' -DatasetState ($dsStates['nsg'] -as [string]) -EmptyCollectedText 'No NSGs discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Private Endpoints' -Columns @('Subscription', 'Name', 'Subnet', 'State') -AllRows $peRows.ToArray() -RowCap $rowCap -SourcePath 'private-endpoints.json' -DatasetState ($dsStates['pe'] -as [string]) -EmptyCollectedText 'No private endpoints discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Private DNS Zones' -Columns @('Subscription', 'Name', 'VNet Links') -AllRows $pdnsRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.network-privatednszones.json' -DatasetState ($dsStates['pdns'] -as [string]) -EmptyCollectedText 'No private DNS zones discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Key Vaults' -Columns @('Subscription', 'Name', 'RBAC Mode', 'Soft Delete', 'Purge Protection', 'Public Access') -AllRows $kvRows.ToArray() -RowCap $rowCap -SourcePath 'key-vaults.json' -DatasetState ($dsStates['kv'] -as [string]) -EmptyCollectedText 'No Key Vaults discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Defender for Cloud Plans' -Columns @('Subscription', 'Plan', 'Pricing Tier', 'Sub-Plan') -AllRows $defRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.security-pricings.json' -DatasetState ($dsStates['def'] -as [string]) -EmptyCollectedText 'No Defender plans discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Resource Locks' -Columns @('Subscription', 'Name', 'Level') -AllRows $lockRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.authorization-locks.json' -DatasetState ($dsStates['lock'] -as [string]) -EmptyCollectedText 'No resource locks discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Policy Assignments (allowlisted)' -Columns @('Subscription', 'Display Name', 'Enforcement Mode', 'Parameters Summary') -AllRows $polRows.ToArray() -RowCap $rowCap -SourcePath 'policy-assignments.json' -DatasetState ($dsStates['pol'] -as [string]) -EmptyCollectedText 'No policy assignments discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        if ($DetailLevel -eq 'Detailed') {
            $b.Add((New-AsBuiltTableBlock -Title 'NSG Security Rules' -Columns @('Subscription', 'NSG', 'Rule', 'Direction', 'Access', 'Priority', 'Protocol', 'Dest Port') -AllRows $nsgRuleRows.ToArray() -RowCap $rowCap -SourcePath 'nsgs.json' -DatasetState ($dsStates['nsg'] -as [string]) -EmptyCollectedText 'No custom NSG rules discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'RBAC Assignments' -Columns @('Subscription', 'Role', 'Principal Type', 'Scope') -AllRows $rbacRows.ToArray() -RowCap $rowCap -SourcePath 'role-assignments.json' -DatasetState ($dsStates['rbac'] -as [string]) -EmptyCollectedText 'No RBAC assignments discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        $builtSections.Add([pscustomobject]@{ number = 5; id = 'networking'; slug = (ConvertTo-AsBuiltSlug 5 'Networking Security'); anchor = (ConvertTo-AsBuiltGitHubAnchor 5 'Networking Security'); title = 'Networking & Security'; blocks = $b.ToArray() })
    }

    # Section 6: Monitoring, Automation & Cost Governance
    if ($activeSections -contains 'monitoring') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'Log Analytics Workspaces' -Columns @('Subscription', 'Name', 'SKU', 'Retention Days', 'Daily Quota State') -AllRows $lawRows.ToArray() -RowCap $rowCap -SourcePath 'log-analytics-workspaces.json' -DatasetState ($dsStates['law'] -as [string]) -EmptyCollectedText 'No Log Analytics workspaces discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        $b.Add((New-AsBuiltTableBlock -Title 'SIEM Runtime Telemetry' -Columns @('Subscription', 'Observed UTC', 'Uncapped WS', 'Quota Query Status', 'Quota Saturated Events', 'Billing Read Access', 'Headroom Status', 'Projected GB/mo', 'Sentinel', 'Defender Portal', 'Data Lake') -AllRows $siemRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/siem-runtime.json' -DatasetState ($dsStates['siem'] -as [string]) -EmptyCollectedText 'No SIEM runtime telemetry collected.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        $b.Add([pscustomobject]@{
            type     = 'callout'
            severity = 'info'
            text     = "Diagnostic coverage denominator: eligible storage accounts=$diagEligible, diagnostic setting entries discovered=$diagConfigured. Budget denominator: eligible subscriptions=$budgetEligibleSubs, evaluated=$budgetEvaluatedSubs, configured=$budgetConfiguredSubs. Note: Log Analytics Commitment Tier and Basic-vs-Analytics table tiers are not collected in rebuild/scope.json."
        })
        if ($DetailLevel -ne 'Executive') {
            $b.Add((New-AsBuiltTableBlock -Title 'Diagnostic Settings Coverage' -Columns @('Subscription', 'REST Read', 'Setting Name', 'Target Workspace') -AllRows $diagRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/*diagnostic-settings.json' -DatasetState ($dsStates['diag-diagnostic-settings'] -as [string]) -EmptyCollectedText 'No diagnostic settings discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Action Groups (metadata only)' -Columns @('Subscription', 'Name', 'Short Name', 'Enabled') -AllRows $agMonRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.insights-actiongroups.json' -DatasetState ($dsStates['agmon'] -as [string]) -EmptyCollectedText 'No action groups discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Logic Apps (metadata only)' -Columns @('Subscription', 'Name', 'Location', 'State') -AllRows $logicRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.logic-workflows.json' -DatasetState ($dsStates['logic'] -as [string]) -EmptyCollectedText 'No Logic Apps discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Automation Accounts' -Columns @('Subscription', 'Name', 'Location', 'SKU') -AllRows $autoRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.automation-automationaccounts.json' -DatasetState ($dsStates['auto'] -as [string]) -EmptyCollectedText 'No Automation accounts discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Consumption Budgets' -Columns @('Subscription', 'Name', 'Amount', 'Time Grain', 'Action Group Linkage') -AllRows $budgetRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rest/budgets.json' -DatasetState ($dsStates['budgets'] -as [string]) -EmptyCollectedText 'No consumption budgets discovered in evaluated subscriptions.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
            $b.Add((New-AsBuiltTableBlock -Title 'Advisor Recommendations' -Columns @('Subscription', 'Category', 'Impact', 'Problem') -AllRows $advisorRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.advisor-recommendations.json' -DatasetState ($dsStates['advisor'] -as [string]) -EmptyCollectedText 'No Advisor recommendations discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        if ($DetailLevel -eq 'Detailed') {
            $b.Add((New-AsBuiltTableBlock -Title 'Scheduled Query Alerts (preview <= 500 chars)' -Columns @('Subscription', 'Name', 'Enabled', 'Severity', 'Query Preview') -AllRows $alertRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/resources/microsoft.insights-scheduledqueryrules.json' -DatasetState ($dsStates['alerts'] -as [string]) -EmptyCollectedText 'No scheduled query alerts discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        $builtSections.Add([pscustomobject]@{ number = 6; id = 'monitoring'; slug = (ConvertTo-AsBuiltSlug 6 'Monitoring Cost Governance'); anchor = (ConvertTo-AsBuiltGitHubAnchor 6 'Monitoring Cost Governance'); title = 'Monitoring, Automation & Cost Governance'; blocks = $b.ToArray() })
    }

    # Section 7: Additional Control Planes (<root>/<plane>/)
    if ($activeSections -contains 'planes') {
        $planeSummaryRows = New-Object 'System.Collections.Generic.List[object]'
        $planeBlocks = New-Object 'System.Collections.Generic.List[object]'
        $planeDefs = @(
            @{ Key = 'entra'; Label = 'Entra ID'; Files = @('groups.json', 'conditionalAccessPolicies.json', 'servicePrincipals.json', 'subscribedSkus.json') }
            @{ Key = 'intune'; Label = 'Intune & Windows 365'; Files = @('configurationPolicies.json', 'managedDevices.json', 'cloudPcs.json', 'provisioningPolicies.json') }
            @{ Key = 'm365'; Label = 'Microsoft 365'; Files = @('configurationPolicies.json', 'organization.json', 'sharepointSettings.json', 'teamsVdiPolicies.json') }
            @{ Key = 'power-platform'; Label = 'Power Platform'; Files = @('environments.json', 'dlpPolicies.json', 'solutions.json', 'workflows.json') }
        )
        foreach ($pd in $planeDefs) {
            $pDir = Join-Path $PackageRoot $pd.Key
            $pCollected = Get-AvdAsBuiltProp $manifest "PlanesCollected.$($pd.Key).status" ''
            if (-not (Test-Path -LiteralPath $pDir -PathType Container)) {
                $statusText = if ($pCollected) { $pCollected } else { 'Not collected in this package (-Planes)' }
                $planeSummaryRows.Add(@($pd.Label, $statusText, '0'))
                continue
            }
            $totalItems = 0
            $detailRows = New-Object 'System.Collections.Generic.List[object]'
            foreach ($fn in $pd.Files) {
                $fp = Join-Path $pDir $fn
                if (-not (Test-Path -LiteralPath $fp -PathType Leaf)) { continue }
                $arr = @(ConvertTo-AsBuiltArray -Value (Read-AvdAsBuiltJsonFile -Path $fp))
                $totalItems += $arr.Count
                if ($DetailLevel -ne 'Executive') {
                    foreach ($it in $arr) {
                        # Metadata only: Intune configurationPolicySettings & Power Platform flow definitions never loaded
                        $nm = "$(Get-AvdAsBuiltProp $it 'displayName' (Get-AvdAsBuiltProp $it 'name' (Get-AvdAsBuiltProp $it 'id' '')))"
                        $st = "$(Get-AvdAsBuiltProp $it 'state' (Get-AvdAsBuiltProp $it 'complianceState' (Get-AvdAsBuiltProp $it 'status' 'observed')))"
                        $note = if ($fn -eq 'conditionalAccessPolicies.json') { 'Observed config; effective enforcement not evaluated' } else { 'Metadata only' }
                        $detailRows.Add(@($fn, $nm, $st, $note))
                    }
                }
            }
            $planeSummaryRows.Add(@($pd.Label, $(if ($pCollected) { $pCollected } else { 'Collected' }), "$totalItems"))
            if ($DetailLevel -ne 'Executive' -and $detailRows.Count -gt 0) {
                $planeBlocks.Add((New-AsBuiltTableBlock -Title "$($pd.Label) Details (allowlisted)" -Columns @('Dataset', 'Name / ID', 'State', 'Evidence Qualifier') -AllRows $detailRows.ToArray() -RowCap $rowCap -SourcePath "$($pd.Key)/" -DatasetState 'Collected' -EmptyCollectedText "No records in $($pd.Key)." -DocTableCountRef $docTables -DocRowCountRef $docRows))
            }
        }
        $pAll = New-Object 'System.Collections.Generic.List[object]'
        $pAll.Add((New-AsBuiltTableBlock -Title 'Control Plane Readiness Summary' -Columns @('Control Plane', 'Status', 'Records Observed') -AllRows $planeSummaryRows.ToArray() -RowCap $rowCap -SourcePath '<root>/<plane>/' -DatasetState 'Collected' -EmptyCollectedText 'No additional control planes collected.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        foreach ($pb in $planeBlocks) { $pAll.Add($pb) }
        $builtSections.Add([pscustomobject]@{ number = 7; id = 'planes'; slug = (ConvertTo-AsBuiltSlug 7 'Additional Control Planes'); anchor = (ConvertTo-AsBuiltGitHubAnchor 7 'Additional Control Planes'); title = 'Additional Control Planes'; blocks = $pAll.ToArray() })
    }

    # Section 8: Brownfield, Overlays & Rebuild Map
    if ($activeSections -contains 'brownfield') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $ovRows = @($mgmtRes | ForEach-Object { ,@($_.vendor, $_.role, $_.confidence) })
        $clRows = @(@($vdiCluster.vdiClusters) | ForEach-Object { ,@($_.id, $_.hostPlacement, $_.region, $_.joinModel, $_.clusterHostsBand, "$($_.vmSizes.Keys -join ', ')") })
        $b.Add([pscustomobject]@{
            type     = 'callout'
            severity = 'info'
            text     = "Join model: $($joinRes.joinModel) (Entra: $($joinRes.entraCount), ADDS: $($joinRes.addsCount), Hybrid: $($joinRes.hybridCount)). Unattributed VMs: $($vdiCluster.unattributedVmCount). VDI cluster summary computed with -Source lab."
        })
        $b.Add((New-AsBuiltTableBlock -Title 'Detected VDI Management Overlays' -Columns @('Vendor', 'Role', 'Confidence') -AllRows $ovRows -RowCap $rowCap -SourcePath 'signatures/vendors.json' -DatasetState 'Collected' -EmptyCollectedText 'No third-party VDI overlay signals detected.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        $b.Add((New-AsBuiltTableBlock -Title 'Tier B VDI Clusters (-Source lab)' -Columns @('Cluster ID', 'Placement', 'Region', 'Join Model', 'Host Band', 'VM Sizes') -AllRows $clRows -RowCap $rowCap -SourcePath 'virtual-machines.json' -DatasetState 'Collected' -EmptyCollectedText 'No non-AVD VDI clusters inferred.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        $b.Add((New-AsBuiltTableBlock -Title 'Rebuild Map Coverage Summary' -Columns @('Subscription', 'Host Pool', 'Found', 'Derived', 'Secret', 'Unknown') -AllRows $rebuildMapRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rebuild-map.json' -DatasetState $(if ($rebuildMapRows.Count) { 'Collected' } else { 'Unknown' }) -EmptyCollectedText 'No rebuild-map.json files found in this package.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($DetailLevel -eq 'Detailed' -and $rebuildParamRows.Count -gt 0) {
            $b.Add((New-AsBuiltTableBlock -Title 'Rebuild Parameter Status' -Columns @('Subscription', 'Host Pool', 'Parameter', 'Status') -AllRows $rebuildParamRows.ToArray() -RowCap $rowCap -SourcePath 'rebuild/rebuild-map.json' -DatasetState 'Collected' -EmptyCollectedText 'No parameter details available.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        }
        if ($null -ne $blueprint) {
            $b.Add([pscustomobject]@{
                type     = 'paragraph'
                text     = "Blueprint schema: $(Get-AvdAsBuiltProp $blueprint 'schema' 'unknown') | Landing zone commit: $(Get-AvdAsBuiltProp $blueprint 'landingZoneCommit' 'unknown')"
            })
        }
        $builtSections.Add([pscustomobject]@{ number = 8; id = 'brownfield'; slug = (ConvertTo-AsBuiltSlug 8 'Brownfield Overlays'); anchor = (ConvertTo-AsBuiltGitHubAnchor 8 'Brownfield Overlays'); title = 'Brownfield, Overlays & Rebuild Map'; blocks = $b.ToArray() })
    }

    # Section 9: Architecture & Topology Matrix
    if ($activeSections -contains 'topology') {
        $b = New-Object 'System.Collections.Generic.List[object]'
        $b.Add((New-AsBuiltTableBlock -Title 'VNet Peering Matrix (evidence-qualified)' -Columns @('Subscription', 'Local VNet', 'Peering', 'Remote VNet', 'Peering State', 'Allow Forwarded', 'Use Remote GW') -AllRows $peeringTableSorted -RowCap $rowCap -SourcePath 'virtual-networks.json' -DatasetState ($dsStates['vnet'] -as [string]) -EmptyCollectedText 'No VNet peerings discovered.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
        if ($null -ne $DiagramBundle -and @($DiagramBundle.Views).Count -gt 0) {
            $bundleSvgFiles = New-Object 'System.Collections.Generic.List[string]'
            $bundleMmdFiles = New-Object 'System.Collections.Generic.List[string]'
            foreach ($dv in @($DiagramBundle.Views)) {
                $dvDataUri = "$(Get-AvdAsBuiltProp $dv 'DataUri' '')"
                $dvSvgBytes = Get-AvdAsBuiltProp $dv 'SvgBytes' $null
                $dvSvgBytesArr = if ($null -ne $dvSvgBytes) { [byte[]]$dvSvgBytes } else { [byte[]]@() }
                if (-not $dvDataUri -and $dvSvgBytesArr.Length -gt 0) {
                    $dvDataUri = 'data:image/svg+xml;base64,' + [Convert]::ToBase64String($dvSvgBytesArr)
                }
                $dvSvgFile = "$(Get-AvdAsBuiltProp $dv 'SvgFileName' "$($dv.Id).svg")"
                $dvMmdFile = "$(Get-AvdAsBuiltProp $dv 'MmdFileName' "$($dv.Id).mmd")"
                $dvTitle = "$(Get-AvdAsBuiltProp $dv 'Title' $dv.Id)"
                $dvCaption = "$(Get-AvdAsBuiltProp $dv 'Caption' $dvTitle)"
                $dvWidth = [int](Get-AvdAsBuiltProp $dv 'SvgWidth' 960)
                $dvHeight = [int](Get-AvdAsBuiltProp $dv 'SvgHeight' 540)
                if ($dvDataUri) {
                    $b.Add([pscustomobject]@{
                        type    = 'svg'
                        caption = $dvCaption
                        dataUri = $dvDataUri
                    })
                    $bundleSvgFiles.Add("diagrams/$dvSvgFile")
                }
                if ($dvSvgBytesArr.Length -gt 0) {
                    $b.Add([pscustomobject]@{
                        type      = 'diagram'
                        title     = $dvTitle
                        caption   = "$dvCaption (companion: diagrams/$dvSvgFile)"
                        svgBytes  = $dvSvgBytesArr
                        svgWidth  = $dvWidth
                        svgHeight = $dvHeight
                        pngBytes  = $DiagramPngBytes
                    })
                }
                $dvMmd = "$(Get-AvdAsBuiltProp $dv 'MmdText' '')"
                if ($dvMmd) {
                    $b.Add([pscustomobject]@{
                        type    = 'mermaid'
                        title   = "$dvTitle (Mermaid)"
                        mermaid = $dvMmd
                        svgFile = "diagrams/$dvSvgFile"
                        mmdFile = "diagrams/$dvMmdFile"
                    })
                    $bundleMmdFiles.Add("diagrams/$dvMmdFile")
                }
            }
            $b.Add([pscustomobject]@{
                type       = 'diagramNote'
                text       = 'Companion vector diagrams, Mermaid sources, editable multi-tab Draw.io workbook (diagrams/estate-diagrams.drawio), and coverage report (diagrams/diagram-report.json) are published under diagrams/.'
                drawioPath = 'diagrams/estate-diagrams.drawio'
                reportPath = 'diagrams/diagram-report.json'
                svgFiles   = $bundleSvgFiles.ToArray()
                mmdFiles   = $bundleMmdFiles.ToArray()
            })
        } elseif ($null -ne $SvgInfo -and $SvgInfo.DataUri) {
            $b.Add([pscustomobject]@{
                type    = 'mermaid'
                title   = 'Topology Flowchart (Markdown)'
                mermaid = $mermaidText
            })
            $b.Add([pscustomobject]@{
                type    = 'svg'
                caption = "Operator-supplied topology diagram: $($SvgInfo.Name)"
                dataUri = $SvgInfo.DataUri
            })
            $svgBytesArr = if ($SvgInfo.ContainsKey('SvgBytes') -and $null -ne $SvgInfo.SvgBytes) { [byte[]]$SvgInfo.SvgBytes } else { [byte[]]@() }
            if ($svgBytesArr.Length -gt 0) {
                $b.Add([pscustomobject]@{
                    type      = 'diagram'
                    title     = "Topology Diagram ($($SvgInfo.Name))"
                    caption   = "Operator-supplied topology diagram: $($SvgInfo.Name)"
                    svgBytes  = $svgBytesArr
                    svgWidth  = $(if ($SvgInfo.ContainsKey('Width') -and $SvgInfo.Width -gt 0) { [int]$SvgInfo.Width } else { 960 })
                    svgHeight = $(if ($SvgInfo.ContainsKey('Height') -and $SvgInfo.Height -gt 0) { [int]$SvgInfo.Height } else { 540 })
                    pngBytes  = $DiagramPngBytes
                })
            }
        } else {
            $b.Add([pscustomobject]@{
                type    = 'mermaid'
                title   = 'Topology Flowchart (Markdown)'
                mermaid = $mermaidText
            })
        }
        $builtSections.Add([pscustomobject]@{ number = 9; id = 'topology'; slug = (ConvertTo-AsBuiltSlug 9 'Architecture Topology'); anchor = (ConvertTo-AsBuiltGitHubAnchor 9 'Architecture Topology'); title = 'Architecture & Topology Matrix'; blocks = $b.ToArray() })
    }

    # Section 10: Optional Appendices (omitted cleanly if none provided)
    $appBlocks = New-Object 'System.Collections.Generic.List[object]'
    if ($AssessmentPath -and ($activeSections -contains 'appendices')) {
        $asObj = Read-AvdAsBuiltJsonFile -Path $AssessmentPath -MaxBytes $script:MaxAssessmentBytes
        $resList = @(Get-AvdAsBuiltProp $asObj 'results' @())
        $asRows = @($resList | ForEach-Object { ,@("$(Get-AvdAsBuiltProp $_ 'check' '')", "$(Get-AvdAsBuiltProp $_ 'outcome' '')", "$(Get-AvdAsBuiltProp $_ 'pillar' '')") })
        $appBlocks.Add((New-AsBuiltTableBlock -Title 'Appendix A: C21 Well-Architected Assessment' -Columns @('Check', 'Outcome', 'Pillar') -AllRows $asRows -RowCap $rowCap -SourcePath (Split-Path -Leaf $AssessmentPath) -DatasetState 'Collected' -EmptyCollectedText 'No assessment results in supplied JSON.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    }
    if ($ValidationPath -and ($activeSections -contains 'appendices')) {
        $vp = if (Test-Path -LiteralPath $ValidationPath -PathType Container) { Join-Path $ValidationPath 'validation-results.json' } else { $ValidationPath }
        $vaObj = Read-AvdAsBuiltJsonFile -Path $vp -MaxBytes $script:MaxValidationBytes
        $chkList = @(Get-AvdAsBuiltProp $vaObj 'checks' (Get-AvdAsBuiltProp $vaObj 'results' @()))
        $vaRows = @($chkList | ForEach-Object { ,@("$(Get-AvdAsBuiltProp $_ 'Name' (Get-AvdAsBuiltProp $_ 'name' ''))", "$(Get-AvdAsBuiltProp $_ 'Status' (Get-AvdAsBuiltProp $_ 'status' ''))", "$(Get-AvdAsBuiltProp $_ 'Detail' (Get-AvdAsBuiltProp $_ 'detail' ''))") })
        $appBlocks.Add((New-AsBuiltTableBlock -Title 'Appendix B: Deployment Validation Results' -Columns @('Check', 'Status', 'Detail') -AllRows $vaRows -RowCap $rowCap -SourcePath (Split-Path -Leaf $vp) -DatasetState 'Collected' -EmptyCollectedText 'No validation checks found in validation-results.json.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    }
    if ($LocalPath -and ($activeSections -contains 'appendices')) {
        $lFiles = @()
        if (Test-Path -LiteralPath $LocalPath -PathType Container) {
            $lFiles = @(Get-ChildItem -LiteralPath $LocalPath -Filter 'local-facts.json' -Recurse -File -ErrorAction SilentlyContinue)
        } elseif (Test-Path -LiteralPath $LocalPath -PathType Leaf) {
            $lFiles = @(Get-Item -LiteralPath $LocalPath)
        }
        if ($lFiles.Count -gt $script:MaxLocalFiles) {
            throw "LocalPath exceeds maximum file count ($($script:MaxLocalFiles))."
        }
        $localTotal = [long]0
        $lRows = New-Object 'System.Collections.Generic.List[object]'
        foreach ($lf in $lFiles) {
            $localTotal += $lf.Length
            if ($localTotal -gt $script:MaxLocalTotalBytes) {
                throw "LocalPath exceeds 50 MiB total size cap."
            }
            $lo = Read-AvdAsBuiltJsonFile -Path $lf.FullName -MaxBytes $script:MaxLocalTotalBytes
            $factsObj = Get-AvdAsBuiltProp $lo 'facts' $null
            $getLocalFact = {
                param([string]$K)
                if ($null -eq $factsObj) { return '' }
                if ($factsObj -is [System.Collections.IDictionary]) {
                    if ($factsObj.Contains($K)) { return "$($factsObj[$K])" }
                } else {
                    $pr = $factsObj.PSObject.Properties[$K]
                    if ($null -ne $pr -and $null -ne $pr.Value) { return "$($pr.Value)" }
                }
                return ''
            }
            $lRows.Add(@(
                "$(Get-AvdAsBuiltProp $lo 'identity.computerName' '')",
                "$(Get-AvdAsBuiltProp $lo 'mode' '')",
                (& $getLocalFact 'c11.hostPool.sessionHosts.localAgentVersion'),
                (& $getLocalFact 'c11.hostPool.sessionHosts.localFslogixEnabled'),
                (& $getLocalFact 'c11.hostPool.sessionHosts.localTeamsOptimized'),
                (& $getLocalFact 'c11.hostPool.sessionHosts.localPendingReboot')
            ))
        }
        $appBlocks.Add((New-AsBuiltTableBlock -Title 'Appendix C: In-Guest Local Facts (AvdLocal.psm1)' -Columns @('Host', 'Mode', 'Agent Version', 'FSLogix', 'Teams Opt', 'Pending Reboot') -AllRows $lRows.ToArray() -RowCap $rowCap -SourcePath 'local-facts.json' -DatasetState $(if ($lRows.Count) { 'Collected' } else { 'CollectedEmpty' }) -EmptyCollectedText 'No local-facts.json files found.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    }
    if ($appBlocks.Count -gt 0) {
        $builtSections.Add([pscustomobject]@{ number = 10; id = 'appendices'; slug = (ConvertTo-AsBuiltSlug 10 'Optional Appendices'); anchor = (ConvertTo-AsBuiltGitHubAnchor 10 'Optional Appendices'); title = 'Optional Appendices'; blocks = $appBlocks.ToArray() })
    }

    # Section 11: Warnings, Scope & Provenance (ALWAYS emitted unconditionally)
    $sec11Blocks = New-Object 'System.Collections.Generic.List[object]'
    $colWithheld = @(Get-AvdAsBuiltProp $manifest 'RebuildScope.Withheld' @())
    $colReads = @(Get-AvdAsBuiltProp $manifest 'RebuildScope.Reads' @())
    $colWarn = @(Get-AvdAsBuiltProp $manifest 'Warnings' @())
    $allWarnItems = @($colWarn + $warnings.ToArray() | Where-Object { $_ })
    if ($allWarnItems.Count -gt 0) {
        $sec11Blocks.Add([pscustomobject]@{ type = 'subheading'; level = 3; text = 'Warnings' })
        $sec11Blocks.Add([pscustomobject]@{ type = 'bullets'; items = $allWarnItems })
    }
    if ($colWithheld.Count -gt 0) {
        $wRows = @($colWithheld | ForEach-Object { ,@("$(Get-AvdAsBuiltProp $_ 'path' (Get-AvdAsBuiltProp $_ 'name' "$_"))", "$(Get-AvdAsBuiltProp $_ 'reason' 'collector-side withheld')") })
        $sec11Blocks.Add((New-AsBuiltTableBlock -Title 'Collector-Side Withheld Entries (manifest.json)' -Columns @('Entry', 'Reason') -AllRows $wRows -RowCap $rowCap -SourcePath 'manifest.json (RebuildScope.Withheld)' -DatasetState 'Collected' -EmptyCollectedText 'None.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    }
    if ($colReads.Count -gt 0) {
        $rRows = @($colReads | ForEach-Object { ,@("$(Get-AvdAsBuiltProp $_ 'name' (Get-AvdAsBuiltProp $_ 'read' "$_"))", "$(Get-AvdAsBuiltProp $_ 'status' '')") })
        $sec11Blocks.Add((New-AsBuiltTableBlock -Title 'Collector Rebuild Read Status (manifest.json)' -Columns @('Read', 'Status') -AllRows $rRows -RowCap $rowCap -SourcePath 'manifest.json (RebuildScope.Reads)' -DatasetState 'Collected' -EmptyCollectedText 'None.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    }
    $sec11Blocks.Add([pscustomobject]@{
        type  = 'bullets'
        items = @(
            'Log Analytics Commitment Tier and Basic-vs-Analytics table tiers are not collected in rebuild/scope.json.',
            'In Azure Cloud Shell, ~/clouddrive persists unredacted reports on billed Azure Files storage with no auto-cleanup.',
            'This report contains unredacted environment details. For external or AI sharing, use avd_current_state_facts.ps1 -StatusReport.'
        )
    })
    $execHost = if ($env:ACC_CLOUD -or $env:CLOUDSHELL_HOST) { 'CloudShell' } else { 'Local' }
    $provRows = @(
        ,@('Collector Package Timestamp', "$(Get-AvdAsBuiltProp $manifest 'GeneratedUtc' 'Unknown')")
        ,@('Collector Manifest Status', $manifestStatus)
        ,@('Collector Cloud', "$(Get-AvdAsBuiltProp $manifest 'Cloud' 'Unknown')")
        ,@('Collector Version', "$(Get-AvdAsBuiltProp $manifest 'CollectorVersion' 'Unknown')")
        ,@('Collector Execution Host', "$(Get-AvdAsBuiltProp $manifest 'ExecutionHost' 'Unknown')")
        ,@('Report Generator', 'Export-AvdAsBuiltReport.ps1')
        ,@('Generator Version', $script:GeneratorVersion)
        ,@('Generated (UTC)', $genUtc)
        ,@('Generator PowerShell', "$($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))")
        ,@('Generator Execution Host', $execHost)
        ,@('Detail Level', $DetailLevel)
        ,@('Sections', ($activeSections -join ', '))
        ,@('Redacted', 'No')
    )
    $sec11Blocks.Add((New-AsBuiltTableBlock -Title 'Report Provenance' -Columns @('Field', 'Value') -AllRows $provRows -RowCap 100 -SourcePath 'manifest.json' -DatasetState 'Collected' -EmptyCollectedText 'None.' -DocTableCountRef $docTables -DocRowCountRef $docRows))
    $builtSections.Add([pscustomobject]@{ number = 11; id = 'provenance'; slug = (ConvertTo-AsBuiltSlug 11 'Warnings Scope Provenance'); anchor = (ConvertTo-AsBuiltGitHubAnchor 11 'Warnings Scope Provenance'); title = 'Warnings, Scope & Provenance'; blocks = $sec11Blocks.ToArray() })

    return [pscustomobject]@{
        cover = [pscustomobject]@{
            title           = $docTitle
            companyName     = $CompanyName
            environmentName = $EnvironmentName
            author          = $Author
            documentVersion = $DocumentVersion
            detailLevel     = $DetailLevel
            generatedUtc    = $genUtc
            manifestStatus  = $manifestStatus
            subscriptions   = $subDirs.Count
        }
        sections = $builtSections.ToArray()
        warnings = $warnings.ToArray()
        stats    = @{
            tablesRendered = $docTables[0]
            rowsRendered   = $docRows[0]
            rowCap         = $rowCap
        }
    }
}

function ConvertTo-AvdAsBuiltMarkdown {
    <#
    .SYNOPSIS
        Renders a normalized As-Built document model into GitHub-Flavored Markdown with full
        non-table and table-cell injection escaping, sanitized Mermaid flowchart, and Report Complete.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)][object]$Document)
    $c = $Document.cover
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('# ' + (ConvertTo-AsBuiltMarkdownSafe $c.title))
    $lines.Add('')
    $lines.Add('> **PRIVATE / UNREDACTED - NOT FOR PUBLIC OR AI SHARING.** This As-Built report contains unredacted environment details. Keep it in approved private storage. For redacted external or AI sharing, use `avd_current_state_facts.ps1 -StatusReport`.')
    $lines.Add('')
    if (-not (Get-Command -Name Get-AvdcsDisclaimer -ErrorAction SilentlyContinue)) {
        Import-Module (Join-Path $script:LibDir 'AvdReport.psm1') -Global -ErrorAction Stop
    }
    $disclaimer = Get-AvdcsDisclaimer
    $oneLine = ($disclaimer.OneLine -replace '[\r\n]+', ' ').Trim()
    $lines.Add('> ' + $oneLine)
    $lines.Add('')
    $lines.Add('| Field | Value |')
    $lines.Add('|---|---|')
    $lines.Add('| Company | ' + (ConvertTo-AsBuiltMarkdownSafe $(if ($c.companyName) { $c.companyName } else { 'Not specified' }) -TableCell) + ' |')
    $lines.Add('| Environment | ' + (ConvertTo-AsBuiltMarkdownSafe $(if ($c.environmentName) { $c.environmentName } else { 'Not specified' }) -TableCell) + ' |')
    $lines.Add('| Author | ' + (ConvertTo-AsBuiltMarkdownSafe $(if ($c.author) { $c.author } else { 'avd-current-state' }) -TableCell) + ' |')
    $lines.Add('| Document Version | ' + (ConvertTo-AsBuiltMarkdownSafe $c.documentVersion -TableCell) + ' |')
    $lines.Add('| Detail Level | ' + (ConvertTo-AsBuiltMarkdownSafe $c.detailLevel -TableCell) + ' |')
    $lines.Add('| Generated (UTC) | ' + (ConvertTo-AsBuiltMarkdownSafe $c.generatedUtc -TableCell) + ' |')
    $lines.Add('| Redacted | No |')
    $lines.Add('')
    $lines.Add('## Table of Contents')
    $lines.Add('')
    foreach ($sec in @($Document.sections)) {
        $label = "$($sec.number). " + (ConvertTo-AsBuiltMarkdownSafe $sec.title)
        $lines.Add("- [$label](#$($sec.anchor))")
    }
    $lines.Add('')

    foreach ($sec in @($Document.sections)) {
        $lines.Add("## $($sec.number). " + (ConvertTo-AsBuiltMarkdownSafe $sec.title))
        $lines.Add('')
        foreach ($blk in @($sec.blocks)) {
            switch ("$($blk.type)") {
                'kpis' {
                    $lines.Add('| Metric | Value |')
                    $lines.Add('|---|---|')
                    foreach ($ki in @($blk.items)) {
                        $lines.Add('| ' + (ConvertTo-AsBuiltMarkdownSafe $ki.label -TableCell) + ' | ' + (ConvertTo-AsBuiltMarkdownSafe $ki.value -TableCell) + ' |')
                    }
                    $lines.Add('')
                }
                'subheading' {
                    $prefix = if ([int]$blk.level -ge 4) { '####' } else { '###' }
                    $lines.Add("$prefix " + (ConvertTo-AsBuiltMarkdownSafe $blk.text))
                    $lines.Add('')
                }
                'paragraph' {
                    $lines.Add((ConvertTo-AsBuiltMarkdownSafe $blk.text))
                    $lines.Add('')
                }
                'callout' {
                    $lines.Add('> ' + (ConvertTo-AsBuiltMarkdownSafe $blk.text))
                    $lines.Add('')
                }
                'empty' {
                    $lines.Add('*' + (ConvertTo-AsBuiltMarkdownSafe $blk.text) + '*')
                    $lines.Add('')
                }
                'bullets' {
                    foreach ($item in @($blk.items)) {
                        $lines.Add('- ' + (ConvertTo-AsBuiltMarkdownSafe $item))
                    }
                    $lines.Add('')
                }
                'mermaid' {
                    $lines.Add('### ' + (ConvertTo-AsBuiltMarkdownSafe $blk.title))
                    $lines.Add('')
                    $lines.Add('```mermaid')
                    $lines.Add("$($blk.mermaid)")
                    $lines.Add('```')
                    $lines.Add('')
                }
                'svg' {
                    $lines.Add('*' + (ConvertTo-AsBuiltMarkdownSafe $blk.caption) + ' (embedded in `as-built.html`).*')
                    $lines.Add('')
                }
                'diagram' {
                    # Embedded inline as DrawingML in as-built.docx; intentionally omitted in Markdown.
                }
                'diagramNote' {
                    $svgLinks = @(Get-AvdAsBuiltProp $blk 'svgFiles' @())
                    $drawioRel = "$(Get-AvdAsBuiltProp $blk 'drawioPath' '')"
                    if ($svgLinks.Count -gt 0 -or $drawioRel) {
                        $lines.Add('### Companion Diagram Files')
                        $lines.Add('')
                        foreach ($sf in $svgLinks) {
                            $sfEsc = ("$sf" -replace '[\r\n()]', '')
                            $lines.Add("- SVG: [$sfEsc]($sfEsc)")
                        }
                        if ($drawioRel) {
                            $drEsc = ($drawioRel -replace '[\r\n()]', '')
                            $lines.Add("- Draw.io: [$drEsc]($drEsc)")
                        }
                        $lines.Add('')
                    }
                    $lines.Add('*' + (ConvertTo-AsBuiltMarkdownSafe $blk.text) + '*')
                    $lines.Add('')
                }
                'table' {
                    if ($blk.title) {
                        $lines.Add('### ' + (ConvertTo-AsBuiltMarkdownSafe $blk.title))
                        $lines.Add('')
                    }
                    $rows = @($blk.rows)
                    $cols = @($blk.columns)
                    if ($rows.Count -gt 0 -and $cols.Count -gt 0) {
                        $lines.Add('| ' + ((@($cols) | ForEach-Object { ConvertTo-AsBuiltMarkdownSafe $_ -TableCell }) -join ' | ') + ' |')
                        $lines.Add('|' + ((@($cols) | ForEach-Object { '---' }) -join '|') + '|')
                        foreach ($row in $rows) {
                            $cells = @()
                            $rv = @($row)
                            for ($i = 0; $i -lt $cols.Count; $i++) {
                                $val = if ($i -lt $rv.Count) { $rv[$i] } else { '' }
                                $cells += (ConvertTo-AsBuiltMarkdownSafe $val -TableCell)
                            }
                            $lines.Add('| ' + ($cells -join ' | ') + ' |')
                        }
                    } else {
                        $lines.Add('*' + (ConvertTo-AsBuiltMarkdownSafe $blk.emptyText) + '*')
                    }
                    if ($blk.truncationNote) {
                        $lines.Add('')
                        $lines.Add('*' + (ConvertTo-AsBuiltMarkdownSafe $blk.truncationNote) + '*')
                    }
                    $lines.Add('')
                }
            }
        }
    }
    $lines.Add('---')
    $lines.Add('')
    $lines.Add('**Report Complete**')
    return ($lines -join "`n")
}

function ConvertTo-AvdAsBuiltHtml {
    <#
    .SYNOPSIS
        Directly renders the normalized As-Built document model to self-contained offline HTML
        (never reparsing Markdown) inside the branded avd-ops strict zero-JS CSP shell.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$Document,
        [Parameter(Mandatory = $true)][hashtable]$Asset,
        [AllowEmptyString()][string]$ExtraCss = ''
    )
    $c = $Document.cover
    $esc = { param($v) ConvertTo-AvdcsEscaped -Text "$v" -EscapeSingleQuote }

    $tocSb = New-Object System.Text.StringBuilder
    [void]$tocSb.Append('<nav class="ab-toc" aria-label="Table of contents"><p class="ab-toc-title">Contents</p><ol>')
    foreach ($sec in @($Document.sections)) {
        [void]$tocSb.Append('<li><a href="#' + (& $esc $sec.slug) + '">' + (& $esc "$($sec.number). $($sec.title)") + '</a></li>')
    }
    [void]$tocSb.Append('</ol></nav>')

    $bodySb = New-Object System.Text.StringBuilder
    [void]$bodySb.Append('<div class="ab-banner" role="alert"><strong>PRIVATE / UNREDACTED - NOT FOR PUBLIC OR AI SHARING</strong>This report holds unredacted environment details. Keep it in approved private storage. For redacted external or AI sharing, use <code>avd_current_state_facts.ps1 -StatusReport</code>.</div>')

    # Cover card
    [void]$bodySb.Append('<section class="ab-cover">')
    [void]$bodySb.Append('<p class="eyebrow">avd-current-state &middot; As-Built Documentation</p>')
    [void]$bodySb.Append('<h1>' + (& $esc $c.title) + '</h1>')
    [void]$bodySb.Append('<p class="ab-sub">Comprehensive offline configuration record generated from read-only collector evidence.</p>')
    [void]$bodySb.Append('<dl class="ab-meta">')
    foreach ($pair in @(
        @('Company', $(if ($c.companyName) { $c.companyName } else { 'Not specified' })),
        @('Environment', $(if ($c.environmentName) { $c.environmentName } else { 'Not specified' })),
        @('Author', $(if ($c.author) { $c.author } else { 'avd-current-state' })),
        @('Version', $c.documentVersion),
        @('Detail Level', $c.detailLevel),
        @('Generated (UTC)', $c.generatedUtc),
        @('Manifest', $c.manifestStatus),
        @('Redacted', 'No')
    )) {
        [void]$bodySb.Append('<div><dt>' + (& $esc $pair[0]) + '</dt><dd>' + (& $esc $pair[1]) + '</dd></div>')
    }
    [void]$bodySb.Append('</dl></section>')

    foreach ($sec in @($Document.sections)) {
        [void]$bodySb.Append('<details class="ab-sec" id="' + (& $esc $sec.slug) + '" open><summary>' + (& $esc "$($sec.number). $($sec.title)") + '</summary><div class="ab-sec-in">')
        foreach ($blk in @($sec.blocks)) {
            switch ("$($blk.type)") {
                'kpis' {
                    [void]$bodySb.Append('<div class="ab-kpis">')
                    foreach ($ki in @($blk.items)) {
                        [void]$bodySb.Append('<div class="ab-kpi"><span class="ab-kpi-val">' + (& $esc $ki.value) + '</span><span class="ab-kpi-lbl">' + (& $esc $ki.label) + '</span></div>')
                    }
                    [void]$bodySb.Append('</div>')
                }
                'subheading' {
                    $tag = if ([int]$blk.level -ge 4) { 'h4' } else { 'h3' }
                    [void]$bodySb.Append("<$tag>" + (& $esc $blk.text) + "</$tag>")
                }
                'paragraph' {
                    [void]$bodySb.Append('<p>' + (& $esc $blk.text) + '</p>')
                }
                'callout' {
                    $cls = if ($blk.severity -eq 'warn') { 'ab-callout warn' } elseif ($blk.severity -eq 'bad') { 'ab-callout bad' } else { 'ab-callout' }
                    [void]$bodySb.Append('<div class="' + $cls + '">' + (& $esc $blk.text) + '</div>')
                }
                'empty' {
                    [void]$bodySb.Append('<p class="ab-empty">' + (& $esc $blk.text) + '</p>')
                }
                'bullets' {
                    [void]$bodySb.Append('<ul>')
                    foreach ($item in @($blk.items)) {
                        [void]$bodySb.Append('<li>' + (& $esc $item) + '</li>')
                    }
                    [void]$bodySb.Append('</ul>')
                }
                'svg' {
                    [void]$bodySb.Append('<figure class="ab-svg"><img src="' + (& $esc $blk.dataUri) + '" alt="' + (& $esc $blk.caption) + '"><figcaption>' + (& $esc $blk.caption) + '</figcaption></figure>')
                }
                'diagram' {
                    # Embedded inline as DrawingML in as-built.docx; HTML renders the 'svg' block.
                }
                'diagramNote' {
                    # Companion links for Markdown/.docx; intentionally omitted in HTML.
                }
                'mermaid' {
                    [void]$bodySb.Append('<h3>' + (& $esc $blk.title) + '</h3><p class="ab-empty">Mermaid flowchart source is emitted in <code>as-built.md</code>.</p>')
                }
                'table' {
                    if ($blk.title) {
                        [void]$bodySb.Append('<h3>' + (& $esc $blk.title) + '</h3>')
                    }
                    $rows = @($blk.rows)
                    $cols = @($blk.columns)
                    if ($rows.Count -gt 0 -and $cols.Count -gt 0) {
                        [void]$bodySb.Append('<div class="tbl"><table><thead><tr>')
                        foreach ($colName in $cols) {
                            [void]$bodySb.Append('<th scope="col">' + (& $esc $colName) + '</th>')
                        }
                        [void]$bodySb.Append('</tr></thead><tbody>')
                        foreach ($row in $rows) {
                            [void]$bodySb.Append('<tr>')
                            $rv = @($row)
                            for ($i = 0; $i -lt $cols.Count; $i++) {
                                $val = if ($i -lt $rv.Count) { $rv[$i] } else { '' }
                                [void]$bodySb.Append('<td>' + (& $esc $val) + '</td>')
                            }
                            [void]$bodySb.Append('</tr>')
                        }
                        [void]$bodySb.Append('</tbody></table></div>')
                    } else {
                        [void]$bodySb.Append('<p class="ab-empty">' + (& $esc $blk.emptyText) + '</p>')
                    }
                    if ($blk.truncationNote) {
                        [void]$bodySb.Append('<p class="ab-trunc">' + (& $esc $blk.truncationNote) + '</p>')
                    }
                }
            }
        }
        [void]$bodySb.Append('</div></details>')
    }
    [void]$bodySb.Append('<p class="ab-trailer">Report Complete</p>')

    return (ConvertTo-AvdcsAsBuiltShellHtml -Title $c.title -Kind 'As-Built' -Asset $Asset -TocHtml $tocSb.ToString() -BodyHtml $bodySb.ToString() -ExtraCss $ExtraCss)
}

function Write-AvdAsBuiltLogEntry {
    <#
    .SYNOPSIS
        Appends one bounded, structured event line to a staged UTF-8 no-BOM log file.
        Refuses to exceed MaxLogBytes. Accepts enumerated event codes, counts, and sanitized text only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$LogPath,
        [Parameter(Mandatory = $true)][string]$EventCode,
        [AllowEmptyString()][string]$Detail = '',
        [long]$MaxLogBytes = 5242880,
        [switch]$Deterministic
    )
    $ts = if ($Deterministic) { $script:FixedUtc } else { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
    $safeDetail = ("$Detail" -replace '[\r\n]+', ' ').Trim()
    $line = "$ts [$EventCode] $safeDetail`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($line)
    $curLen = if (Test-Path -LiteralPath $LogPath -PathType Leaf) { (New-Object System.IO.FileInfo ($LogPath)).Length } else { [long]0 }
    if (($curLen + $bytes.Length) -gt $MaxLogBytes) {
        throw "Structured log exceeded maximum size ($MaxLogBytes bytes)."
    }
    $fs = [System.IO.File]::Open($LogPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
    try {
        $fs.Write($bytes, 0, $bytes.Length)
    } finally {
        $fs.Dispose()
    }
}

function Publish-AvdAsBuiltStagedFiles {
    <#
    .SYNOPSIS
        Same-volume recoverable best-effort replacement: moves every validated staged file (and
        optional staged directories such as 'diagrams') into -DestinationDir using PS 5.1-safe
        delete-then-move with .bak rollback on error. Optionally prunes stale managed files listed
        in -PruneFiles that are absent from -FileNames. Not an OS-level multi-file atomic commit.
    #>
        [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
[CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StagingDir,
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [Parameter(Mandatory = $true)][string[]]$FileNames,
        [string[]]$PruneFiles = @(),
        [string[]]$DirectoryNames = @()
    )
    $backedUp = New-Object 'System.Collections.Generic.List[hashtable]'
    $published = New-Object 'System.Collections.Generic.List[string]'
    $backedUpDirs = New-Object 'System.Collections.Generic.List[hashtable]'
    $publishedDirs = New-Object 'System.Collections.Generic.List[string]'
    $bakSuffix = '.bak-' + ([Guid]::NewGuid().ToString('N').Substring(0, 8))
    $stagedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($fn in $FileNames) { [void]$stagedSet.Add($fn) }
    $prunedSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $dirSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($fn in $FileNames) {
            $src = Join-Path $StagingDir $fn
            $dst = Join-Path $DestinationDir $fn
            if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
                throw "Staged artifact missing prior to publication: $fn"
            }
            if (Test-Path -LiteralPath $dst) {
                Assert-NoReparseChain -Path $dst
                $bak = $dst + $bakSuffix
                [System.IO.File]::Move($dst, $bak)
                $backedUp.Add(@{ Dest = $dst; Backup = $bak })
            }
            [System.IO.File]::Move($src, $dst)
            $published.Add($dst)
        }
        foreach ($dn in @($DirectoryNames)) {
            if ([string]::IsNullOrWhiteSpace($dn)) { continue }
            if ($dn.IndexOfAny([char[]]@('\', '/', ':')) -ge 0 -or $dn -eq '.' -or $dn -eq '..') {
                throw "Invalid directory name: $dn"
            }
            if (-not $dirSet.Add($dn)) { continue }
            $srcDir = Join-Path $StagingDir $dn
            $dstDir = Join-Path $DestinationDir $dn
            if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) {
                throw "Staged directory missing prior to publication: $dn"
            }
            Assert-NoReparseChain -Path $srcDir
            if (Test-Path -LiteralPath $dstDir) {
                Assert-NoReparseChain -Path $dstDir
                $bakDir = $dstDir + $bakSuffix
                [System.IO.Directory]::Move($dstDir, $bakDir)
                $backedUpDirs.Add(@{ Dest = $dstDir; Backup = $bakDir })
            }
            [System.IO.Directory]::Move($srcDir, $dstDir)
            $publishedDirs.Add($dstDir)
        }
        foreach ($pf in @($PruneFiles)) {
            if ([string]::IsNullOrWhiteSpace($pf)) { continue }
            if ($pf.IndexOfAny([char[]]@('\', '/', ':')) -ge 0 -or $pf -eq '.' -or $pf -eq '..') {
                throw "Invalid prune file name: $pf"
            }
            if ($stagedSet.Contains($pf)) { continue }
            if (-not $prunedSet.Add($pf)) { continue }
            $pruneDst = Join-Path $DestinationDir $pf
            if (Test-Path -LiteralPath $pruneDst -PathType Leaf) {
                Assert-NoReparseChain -Path $pruneDst
                $bak = $pruneDst + $bakSuffix
                [System.IO.File]::Move($pruneDst, $bak)
                $backedUp.Add(@{ Dest = $pruneDst; Backup = $bak })
            }
        }
        foreach ($b in $backedUp) {
            if (Test-Path -LiteralPath $b.Backup) {
                [System.IO.File]::Delete($b.Backup)
            }
        }
        foreach ($bd in $backedUpDirs) {
            if (Test-Path -LiteralPath $bd.Backup) {
                [System.IO.Directory]::Delete($bd.Backup, $true)
            }
        }
    } catch {
        # Best-effort rollback of published files/directories and restoration of backups
        foreach ($p in $published) {
            try { if (Test-Path -LiteralPath $p) { [System.IO.File]::Delete($p) } } catch { $null = $_ }
        }
        foreach ($pd in $publishedDirs) {
            try { if (Test-Path -LiteralPath $pd) { [System.IO.Directory]::Delete($pd, $true) } } catch { $null = $_ }
        }
        foreach ($b in $backedUp) {
            try { if (Test-Path -LiteralPath $b.Backup) { [System.IO.File]::Move($b.Backup, $b.Dest) } } catch { $null = $_ }
        }
        foreach ($bd in $backedUpDirs) {
            try { if (Test-Path -LiteralPath $bd.Backup) { [System.IO.Directory]::Move($bd.Backup, $bd.Dest) } } catch { $null = $_ }
        }
        throw
    }
}

Export-ModuleMember -Function `
    Get-AvdAsBuiltGeneratorVersion, `
    Get-AvdAsBuiltProp, `
    Resolve-AvdAsBuiltFormats, `
    Resolve-AvdAsBuiltSections, `
    Test-AvdAsBuiltReparsePoint, `
    Assert-NoReparseChain, `
    New-AvdAsBuiltPrivateDir, `
    Read-AvdAsBuiltJsonFile, `
    Read-AvdAsBuiltCsvFile, `
    Expand-AvdAsBuiltArchive, `
    Resolve-AvdAsBuiltPackageRoot, `
    Get-AsBuiltSecretFinding, `
    Test-AvdAsBuiltTextSecrets, `
    Test-AvdAsBuiltDocumentSecrets, `
    Test-AvdAsBuiltSvgBytes, `
    Test-AvdAsBuiltSvg, `
    Get-AvdAsBuiltVnetRole, `
    Expand-AvdRdpProperties, `
    New-AvdAsBuiltDocument, `
    ConvertTo-AvdAsBuiltMarkdown, `
    ConvertTo-AvdAsBuiltHtml, `
    Write-AvdAsBuiltLogEntry, `
    Publish-AvdAsBuiltStagedFiles
