<#
.SYNOPSIS
    Generates offline As-Built documentation (HTML, Markdown, and editable Word .docx) from an
    existing avd-current-state collector package.

.DESCRIPTION
    Reads a local collector output directory or .zip archive (zero live Azure or Microsoft Graph
    calls, zero external modules, zero Word COM automation) and produces private, unredacted
    As-Built documentation across Markdown (as-built.md), strict zero-JS offline HTML
    (as-built.html), and pure-PowerShell OOXML Word (as-built.docx).

    Applies an explicit per-object field allowlist, multi-layer fail-closed secret scanning
    (raw model strings, decoded HTML/XML text including split-tag runs, raw SVG prior to Base64
    encoding, and optional structured log), strict SVG element/attribute allowlisting, safe ZIP
    extraction with streaming decompression-bomb caps, and destination-adjacent recoverable
    publication.

    Personal project, not for production use. Provided as is, without warranty of any kind
    (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

.PARAMETER PackagePath
    Path to an existing avd-current-state collector output directory or .zip archive.

.PARAMETER OutputPath
    Destination directory for generated report artifacts (and optional as-built.log).
    Defaults to '<PackagePath>\as-built' for a directory package, or '<zip-dir>\<zip-name>-as-built'
    for a .zip package. Never writes inside the script directory.

.PARAMETER Format
    One or more output formats to generate: Html, Markdown, Docx, or All.
    Canonicalized and deduplicated; 'All' overrides explicit entries.

.PARAMETER DetailLevel
    Controls table verbosity and sub-item expansion: Executive, Standard (default), or Detailed.

.PARAMETER Sections
    One or more blueprint sections to include: all, executive, avd, compute, storage, networking,
    monitoring, planes, brownfield, topology, or appendices. Canonicalized and deduplicated;
    'all' overrides explicit entries. Cover, Private-Handling Notice, and Section 11
    (Warnings, Scope & Provenance) are always emitted unconditionally.

.PARAMETER CompanyName
    Optional organization label shown on the cover page, HTML metadata, and Word header.
    Treated as untrusted text and escaped for every output format.

.PARAMETER EnvironmentName
    Optional environment label (for example: Production, Lab, Migration Wave 1).

.PARAMETER Author
    Optional document author label shown on the cover page and in docProps/core.xml.

.PARAMETER DocumentVersion
    Optional document version label shown on the cover page (default: '1.0').

.PARAMETER AssessmentPath
    Optional path to a C21 assessment JSON file (avd-assessment/v1 or v2, max 25 MiB)
    rendered as Appendix A.

.PARAMETER ValidationPath
    Optional path to a deployment validator output directory or validation-results.json
    (max 25 MiB) rendered as Appendix B.

.PARAMETER LocalPath
    Optional path to a directory containing AvdLocal.psm1 local-facts.json files (max 50 MiB
    total / 500 files) rendered as Appendix C.

.PARAMETER DiagramSvgPath
    Optional path to an operator-supplied static .svg diagram (max 5 MiB) validated against
    a strict namespace/element/attribute allowlist and embedded in both as-built.html and
    as-built.docx (using DrawingML asvg:svgBlip with a fallback PNG).

.PARAMETER DiagramPngPath
    Optional path to a raster .png fallback image (max 5 MiB, <= 4096x4096, clean chunk
    allowlist) paired with -DiagramSvgPath for older Word or LibreOffice viewers. Invalid
    without -DiagramSvgPath.

.PARAMETER NoDiagram
    Disables automatic multi-view diagram generation and the companion diagrams/ directory
    when the topology section is rendered. Mutually exclusive with -DiagramSvgPath and
    -DiagramPngPath.

.PARAMETER MaxRows
    Per-table row cap (10-10000, default: 250). Executive caps at min(50, MaxRows);
    Standard uses MaxRows; Detailed uses MaxRows when explicitly passed, else 2000.

.PARAMETER Log
    Writes a bounded, structured UTF-8 no-BOM event log (as-built.log, max 5 MiB) in staging,
    scans it with Get-AsBuiltSecretFinding before publication, and publishes it with the reports.

.PARAMETER Deterministic
    Pins fixed provenance timestamps and docProps/core.xml timestamps for reproducible
    same-runtime output bytes.

.EXAMPLE
    .\Export-AvdAsBuiltReport.ps1 -PackagePath .\avd-current-state-20261227T120000.zip

    Generates as-built.html, as-built.md, and as-built.docx beside the collector ZIP.

.EXAMPLE
    .\Export-AvdAsBuiltReport.ps1 -PackagePath .\pkg -OutputPath .\out -Format Html,Markdown -DetailLevel Detailed -CompanyName 'Contoso' -EnvironmentName 'Lab' -Log

    Generates Detailed HTML and Markdown reports with a scanned structured event log.

.NOTES
    Windows PowerShell 5.1 (.NET Framework 4.8) and PowerShell 7+ (Windows, Linux, Cloud Shell).
    Contains private unredacted environment details; use avd_current_state_facts.ps1 -StatusReport
    for redacted external or AI sharing.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$PackagePath,

    [string]$OutputPath = '',

    [ValidateSet('Html', 'Markdown', 'Docx', 'All')]
    [string[]]$Format = @('Html', 'Markdown', 'Docx'),

    [ValidateSet('Executive', 'Standard', 'Detailed')]
    [string]$DetailLevel = 'Standard',

    [ValidateSet('all', 'executive', 'avd', 'compute', 'storage', 'networking', 'monitoring', 'planes', 'brownfield', 'topology', 'appendices')]
    [string[]]$Sections = @('all'),

    [string]$CompanyName = '',
    [string]$EnvironmentName = '',
    [string]$Author = '',
    [string]$DocumentVersion = '1.0',
    [string]$AssessmentPath = '',
    [string]$ValidationPath = '',
    [string]$LocalPath = '',
    [string]$DiagramSvgPath = '',
    [string]$DiagramPngPath = '',
    [switch]$NoDiagram,

    [ValidateRange(10, 10000)]
    [int]$MaxRows = 250,

    [switch]$Log,
    [switch]$Deterministic
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ScriptRoot = $PSScriptRoot
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdReport.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdAsBuilt.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdDocx.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $script:ScriptRoot 'lib/AvdDiagram.psm1') -Force -ErrorAction Stop

$resolvedPkg = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).ProviderPath
$isZip = (Test-Path -LiteralPath $resolvedPkg -PathType Leaf) -and $resolvedPkg.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)

if (-not $isZip -and -not (Test-Path -LiteralPath $resolvedPkg -PathType Container)) {
    throw "PackagePath must be an existing collector directory or .zip archive: $PackagePath"
}
if (Test-AvdAsBuiltReparsePoint -Path $resolvedPkg) {
    throw "Refusing to read reparse point or symlink: $resolvedPkg"
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    if ($isZip) {
        $zipParent = Split-Path -Parent $resolvedPkg
        $zipBase = [System.IO.Path]::GetFileNameWithoutExtension($resolvedPkg)
        $OutputPath = Join-Path $zipParent "$zipBase-as-built"
    } else {
        $OutputPath = Join-Path $resolvedPkg 'as-built'
    }
}
$resolvedOut = [System.IO.Path]::GetFullPath($OutputPath)
$scriptDirFull = [System.IO.Path]::GetFullPath($script:ScriptRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
if (($resolvedOut.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar).StartsWith($scriptDirFull, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'OutputPath must not reside inside the script directory.'
}
if ((Test-Path -LiteralPath $resolvedOut) -and (Test-AvdAsBuiltReparsePoint -Path $resolvedOut)) {
    throw "Refusing to write to reparse point or symlink: $resolvedOut"
}

$formats = @(Resolve-AvdAsBuiltFormats -Format $Format)
$activeSections = @(Resolve-AvdAsBuiltSections -Sections $Sections)
$maxRowsExplicit = $PSBoundParameters.ContainsKey('MaxRows')
$maxFormatBytes = [long](50 * 1048576)

$hasSvgPath = -not [string]::IsNullOrWhiteSpace($DiagramSvgPath)
$hasPngPath = -not [string]::IsNullOrWhiteSpace($DiagramPngPath)
if ($NoDiagram -and ($hasSvgPath -or $hasPngPath)) {
    throw '-NoDiagram cannot be combined with -DiagramSvgPath or -DiagramPngPath.'
}
if ($hasPngPath -and -not $hasSvgPath) {
    throw '-DiagramPngPath requires -DiagramSvgPath.'
}
if (($hasSvgPath -or $hasPngPath) -and ($activeSections -notcontains 'topology')) {
    throw '-DiagramSvgPath and -DiagramPngPath require the topology section to be included in -Sections.'
}

$tempExtractDir = ''
$stagingDir = ''
$logPath = ''

try {
    if (-not (Test-Path -LiteralPath $resolvedOut)) {
        [void][System.IO.Directory]::CreateDirectory($resolvedOut)
    }
    $stagingDir = New-AvdAsBuiltPrivateDir -ParentDir $resolvedOut -Prefix '.as-built-staging-'

    if ($Log) {
        $logPath = Join-Path $stagingDir 'as-built.log'
        Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'START' -Detail "detail=$DetailLevel formats=$($formats -join ',') sections=$($activeSections -join ',')" -Deterministic:$Deterministic
    }

    # Resolve package root (extract ZIP into private temp dir if needed)
    $workRoot = $resolvedPkg
    if ($isZip) {
        $tempExtractDir = New-AvdAsBuiltPrivateDir -ParentDir ([System.IO.Path]::GetTempPath()) -Prefix 'avd-asbuilt-pkg-'
        $ex = Expand-AvdAsBuiltArchive -ZipPath $resolvedPkg -DestinationDir $tempExtractDir
        $workRoot = $ex.Root
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'EXTRACT_OK' -Detail "entries=$($ex.Entries) bytes=$($ex.InflatedBytes)" -Deterministic:$Deterministic
        }
    }
    $packageRoot = Resolve-AvdAsBuiltPackageRoot -Path $workRoot

    # Optional SVG + PNG override validation OR automatic multi-view diagram generation
    $svgInfo = $null
    $diagramPngBytes = $null
    $diagramBundle = $null
    if ($hasSvgPath) {
        $svgInfo = Test-AvdAsBuiltSvg -Path $DiagramSvgPath
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'SVG_OK' -Detail "bytes=$($svgInfo.Bytes)" -Deterministic:$Deterministic
        }
        if ($hasPngPath) {
            if (-not (Test-Path -LiteralPath $DiagramPngPath -PathType Leaf)) {
                throw "PNG fallback diagram file not found: $DiagramPngPath"
            }
            Assert-NoReparseChain -Path $DiagramPngPath
            $pngSafe = ConvertTo-SafeLongPath -Path $DiagramPngPath
            $pngFi = New-Object System.IO.FileInfo ($pngSafe)
            if ($pngFi.Length -eq 0) {
                throw 'PNG fallback diagram file is empty.'
            }
            if ($pngFi.Length -gt [long](5 * 1048576)) {
                throw "PNG fallback diagram exceeds 5 MiB limit ($($pngFi.Length) bytes)."
            }
            $diagramPngBytes = [System.IO.File]::ReadAllBytes($pngSafe)
            $pngCheck = Test-AvdDocxPng -Bytes $diagramPngBytes
            if (-not $pngCheck.Valid) {
                throw "Invalid PNG fallback diagram '$DiagramPngPath': $($pngCheck.Errors -join '; ')"
            }
            if ($logPath) {
                Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'PNG_OK' -Detail "bytes=$($diagramPngBytes.Length) width=$($pngCheck.Width) height=$($pngCheck.Height)" -Deterministic:$Deterministic
            }
        }
    } elseif (($activeSections -contains 'topology') -and (-not $NoDiagram)) {
        if ($env:ACC_CLOUD -or $env:CLOUDSHELL_HOST) {
            Write-Information -MessageData 'Azure Cloud Shell detected: ~/clouddrive persists unredacted reports and diagrams/ on billed Azure Files storage. Pass -NoDiagram to omit diagrams/ or remove outputs after review.' -InformationAction Continue
        }
        $diagramStageDir = Join-Path $stagingDir 'diagrams'
        try {
            $diagramBundle = Export-AvdDiagramBundle `
                -PackageRoot $packageRoot `
                -OutputPath $diagramStageDir `
                -Mode 'Unredacted' `
                -Deterministic:$Deterministic `
                -StageOnly `
                -RepoRoot $script:ScriptRoot
        } catch {
            $errDetail = $_.Exception.Message
            if ($errDetail -match '(?i)secret|redaction|rejected') {
                throw "Fail-closed secret scan rejected auto-generated diagrams ($errDetail). Re-run with -NoDiagram to omit diagrams."
            }
            throw "Auto-generated diagram generation failed ($errDetail). Re-run with -NoDiagram to omit diagrams."
        }
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'DIAGRAM_OK' -Detail "views=$(@($diagramBundle.Views).Count) files=$(@($diagramBundle.Files).Count) bytes=$($diagramBundle.TotalBytes)" -Deterministic:$Deterministic
        }
    }

    # Build normalized allowlisted document model
    $doc = New-AvdAsBuiltDocument `
        -PackageRoot $packageRoot `
        -DetailLevel $DetailLevel `
        -Sections $activeSections `
        -MaxRows $MaxRows `
        -MaxRowsExplicit:$maxRowsExplicit `
        -CompanyName $CompanyName `
        -EnvironmentName $EnvironmentName `
        -Author $Author `
        -DocumentVersion $DocumentVersion `
        -AssessmentPath $AssessmentPath `
        -ValidationPath $ValidationPath `
        -LocalPath $LocalPath `
        -SvgInfo $svgInfo `
        -DiagramBundle $diagramBundle `
        -DiagramPngBytes $diagramPngBytes `
        -Deterministic:$Deterministic

    # Layer-1 fail-closed secret scan over raw unformatted model strings
    $modelFindings = @(Test-AvdAsBuiltDocumentSecrets -Document $doc)
    if ($modelFindings.Count -gt 0) {
        $summary = ($modelFindings | ForEach-Object { "$($_.Location):$($_.Rule)" } | Sort-Object -Unique) -join '; '
        throw "Fail-closed model secret scan rejected output ($summary)."
    }
    if ($logPath) {
        Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'MODEL_OK' -Detail "tables=$($doc.stats.tablesRendered) rows=$($doc.stats.rowsRendered)" -Deterministic:$Deterministic
    }

    $stagedFiles = New-Object 'System.Collections.Generic.List[string]'
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    # Render & scan Markdown
    if ($formats -contains 'Markdown') {
        $mdText = ConvertTo-AvdAsBuiltMarkdown -Document $doc
        $mdBytes = $utf8NoBom.GetBytes($mdText)
        if ($mdBytes.Length -gt $maxFormatBytes) {
            throw "as-built.md exceeded 50 MiB ceiling ($($mdBytes.Length) bytes). Narrow -Sections, -DetailLevel, or -MaxRows."
        }
        $mdHits = @(Test-AvdAsBuiltTextSecrets -Text $mdText)
        if ($mdHits.Count -gt 0) {
            throw "Fail-closed secret scan rejected as-built.md (rules: $($mdHits -join ', '))."
        }
        $mdPath = Join-Path $stagingDir 'as-built.md'
        [System.IO.File]::WriteAllBytes($mdPath, $mdBytes)
        $stagedFiles.Add('as-built.md')
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'RENDER_MD_OK' -Detail "bytes=$($mdBytes.Length)" -Deterministic:$Deterministic
        }
    }

    # Render & scan HTML (exempt ONLY exact pinned MarkUri + WOFF2 asset URIs + validated SVG data URIs)
    if ($formats -contains 'Html') {
        $asset = Get-AvdcsReportAsset -Root $script:ScriptRoot
        if ($null -eq $asset) {
            throw "Required HTML design system assets not found under '$($script:ScriptRoot)'."
        }
        $extraCss = Get-AvdcsAsBuiltCss -Root $script:ScriptRoot

        # Pre-check remaining 50 MiB HTML headroom before Base64-embedding SVGs
        $svgEmbedBytes = [long]0
        if ($null -ne $diagramBundle) {
            foreach ($dv in @($diagramBundle.Views)) {
                if ($dv.DataUri) { $svgEmbedBytes += $utf8NoBom.GetByteCount([string]$dv.DataUri) }
            }
        } elseif ($null -ne $svgInfo -and $svgInfo.DataUri) {
            $svgEmbedBytes += $utf8NoBom.GetByteCount([string]$svgInfo.DataUri)
        }
        if ($svgEmbedBytes -gt 0) {
            $assetBytes = [long]($utf8NoBom.GetByteCount([string]$asset.Css) + $utf8NoBom.GetByteCount([string]$extraCss) + $utf8NoBom.GetByteCount([string]$asset.MarkUri))
            $modelTextBytes = [long]0
            foreach ($sec in @($doc.sections)) {
                foreach ($blk in @($sec.blocks)) {
                    foreach ($row in @(Get-AvdAsBuiltProp $blk 'rows' @())) {
                        foreach ($cell in @($row)) {
                            if ($null -ne $cell) { $modelTextBytes += ("$cell").Length }
                        }
                    }
                }
            }
            $remainingHeadroom = $maxFormatBytes - $assetBytes - $modelTextBytes
            if ($svgEmbedBytes -gt $remainingHeadroom) {
                throw "Embedded SVG diagrams ($svgEmbedBytes bytes) exceed remaining 50 MiB HTML headroom ($remainingHeadroom bytes). Re-run with -NoDiagram, a narrower -DetailLevel, or a smaller -MaxRows."
            }
        }

        $htmlText = ConvertTo-AvdAsBuiltHtml -Document $doc -Asset $asset -ExtraCss $extraCss
        $htmlBytes = $utf8NoBom.GetBytes($htmlText)
        if ($htmlBytes.Length -gt $maxFormatBytes) {
            throw "as-built.html exceeded 50 MiB ceiling ($($htmlBytes.Length) bytes). Re-run with -NoDiagram, a narrower -DetailLevel, or a smaller -MaxRows."
        }
        $exempt = New-Object 'System.Collections.Generic.List[string]'
        $exempt.Add($asset.MarkUri)
        foreach ($fm in [regex]::Matches($asset.Css, 'data:font/woff2;base64,[A-Za-z0-9+/=]+')) {
            $exempt.Add($fm.Value)
        }
        if ($null -ne $diagramBundle) {
            foreach ($dv in @($diagramBundle.Views)) {
                if ($dv.DataUri) {
                    # Auto-generated SVGs already passed Test-AvdAsBuiltSvgBytes XML-decoded secret scan
                    $exempt.Add([string]$dv.DataUri)
                }
            }
        } elseif ($null -ne $svgInfo -and $svgInfo.DataUri) {
            # Raw SVG already passed XML-decoded secret scan before Base64 encoding
            $exempt.Add($svgInfo.DataUri)
        }
        $htmlHits = @(Test-AvdAsBuiltTextSecrets -Text $htmlText -ExemptLiterals $exempt.ToArray() -DecodeHtml)
        if ($htmlHits.Count -gt 0) {
            throw "Fail-closed secret scan rejected as-built.html (rules: $($htmlHits -join ', '))."
        }
        $htmlPath = Join-Path $stagingDir 'as-built.html'
        [System.IO.File]::WriteAllBytes($htmlPath, $htmlBytes)
        $stagedFiles.Add('as-built.html')
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'RENDER_HTML_OK' -Detail "bytes=$($htmlBytes.Length)" -Deterministic:$Deterministic
        }
    }

    # Render, structurally validate & scan DOCX
    if ($formats -contains 'Docx') {
        $docxPath = Join-Path $stagingDir 'as-built.docx'
        $dxInfo = Export-AvdAsBuiltDocx -Document $doc -Path $docxPath -Deterministic:$Deterministic
        $dxVal = Test-AvdDocxPackage -Path $docxPath
        if (-not $dxVal.Valid) {
            throw "Generated as-built.docx failed structural validation: $($dxVal.Errors -join '; ')"
        }
        foreach ($partName in @($dxVal.PartTexts.Keys)) {
            $pHits = @(Get-AsBuiltSecretFinding -Text $dxVal.PartTexts[$partName])
            if ($pHits.Count -gt 0) {
                throw "Fail-closed secret scan rejected as-built.docx part '$partName' (rules: $($pHits -join ', '))."
            }
        }
        $stagedFiles.Add('as-built.docx')
        if ($logPath) {
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'RENDER_DOCX_OK' -Detail "compressed=$($dxInfo.CompressedBytes) uncompressed=$($dxInfo.UncompressedBytes)" -Deterministic:$Deterministic
        }
    }

    # Finalize and scan optional structured log before publication
    if ($logPath) {
        Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'PUBLISH_BEGIN' -Detail "files=$($stagedFiles.Count + 1)" -Deterministic:$Deterministic
        $logText = [System.IO.File]::ReadAllText($logPath, $utf8NoBom)
        $logHits = @(Test-AvdAsBuiltTextSecrets -Text $logText)
        if ($logHits.Count -gt 0) {
            throw "Fail-closed secret scan rejected as-built.log (rules: $($logHits -join ', '))."
        }
        $stagedFiles.Add('as-built.log')
    }

    # Same-volume recoverable best-effort publication (all staged artifacts passed pre-publication gate)
    $publishDirNames = if ($null -ne $diagramBundle) { @('diagrams') } else { @() }
    $diagramRelFiles = if ($null -ne $diagramBundle) { @($diagramBundle.Files | ForEach-Object { "diagrams/$_" }) } else { @() }
    Publish-AvdAsBuiltStagedFiles -StagingDir $stagingDir -DestinationDir $resolvedOut -FileNames $stagedFiles.ToArray() -DirectoryNames $publishDirNames

    Write-Output ([pscustomobject]@{
        OutputPath   = $resolvedOut
        Files        = $stagedFiles.ToArray()
        DiagramFiles = $diagramRelFiles
        Tables       = $doc.stats.tablesRendered
        Rows         = $doc.stats.rowsRendered
    })
} finally {
    if ($stagingDir -and (Test-Path -LiteralPath $stagingDir)) {
        try { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction Stop } catch { Write-Verbose "Staging cleanup skipped: $($_.Exception.Message)" }
    }
    if ($tempExtractDir -and (Test-Path -LiteralPath $tempExtractDir)) {
        try { Remove-Item -LiteralPath $tempExtractDir -Recurse -Force -ErrorAction Stop } catch { Write-Verbose "Temp extraction cleanup skipped: $($_.Exception.Message)" }
    }
}
