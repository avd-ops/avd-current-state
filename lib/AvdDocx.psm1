<#
    Pure-PowerShell OOXML (.docx) writer and validator for avd-current-state As-Built reports.

    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    Uses only .NET Framework 4.8+ / .NET Core+ standard types (System.IO.Compression.ZipArchive,
    System.Xml.XmlWriter, System.Xml.XmlReader) with zero Word COM automation and zero external modules.
    Compatible with Windows PowerShell 5.1 and PowerShell 7+ (Windows, Linux, Azure Cloud Shell).
#>

Set-StrictMode -Version Latest

if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
}

if (-not (Get-Command -Name Get-AvdcsDisclaimer -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot 'AvdReport.psm1') -Global -ErrorAction Stop
}
if (-not (Get-Command -Name Test-AvdAsBuiltSvgBytes -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSScriptRoot 'AvdAsBuilt.psm1') -Global -ErrorAction Stop
}

$script:NsW     = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main'
$script:NsR     = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
$script:NsRel   = 'http://schemas.openxmlformats.org/package/2006/relationships'
$script:NsCT    = 'http://schemas.openxmlformats.org/package/2006/content-types'
$script:NsCp    = 'http://schemas.openxmlformats.org/package/2006/metadata/core-properties'
$script:NsDc    = 'http://purl.org/dc/elements/1.1/'
$script:NsDcT   = 'http://purl.org/dc/terms/'
$script:NsXsi   = 'http://www.w3.org/2001/XMLSchema-instance'
$script:NsEp    = 'http://schemas.openxmlformats.org/officeDocument/2006/extended-properties'
$script:NsXml   = 'http://www.w3.org/XML/1998/namespace'
$script:NsWp    = 'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing'
$script:NsA     = 'http://schemas.openxmlformats.org/drawingml/2006/main'
$script:NsPic   = 'http://schemas.openxmlformats.org/drawingml/2006/picture'
$script:NsAsvg  = 'http://schemas.microsoft.com/office/drawing/2016/SVG/main'
$script:ImageRelType  = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image'
$script:PicGraphicUri = 'http://schemas.openxmlformats.org/drawingml/2006/picture'
$script:AsvgExtUri    = '{96DAC541-7B7A-43D3-8B79-37D633B846F1}'
$script:MaxDocxEntries    = 128
$script:MaxPngBytes       = 5242880
$script:MaxPngDimension   = 4096
$script:MaxPngPixels      = [long]16777216
$script:AllowedPngChunks  = @('IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'gAMA', 'cHRM', 'sRGB', 'pHYs')
$script:DocxReservedNames = @('CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9', 'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9')
$script:PngSignature      = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
$script:Crc32Table = $null
$script:FixedTs = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
$script:FixedIso = '2020-01-01T00:00:00Z'
$script:AllowedFieldInstr = @(
    'TOC \o "1-3" \h \z \u',
    'PAGE',
    'NUMPAGES'
)
$script:RequiredParts = @(
    '[Content_Types].xml',
    '_rels/.rels',
    'docProps/core.xml',
    'docProps/app.xml',
    'word/_rels/document.xml.rels',
    'word/styles.xml',
    'word/settings.xml',
    'word/header1.xml',
    'word/footer1.xml',
    'word/document.xml'
)

function ConvertTo-AvdDocxSafeText {
    <#
    .SYNOPSIS
        Filters text through the explicit XML 1.0 character allowlist
        (#x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] plus valid UTF-16 surrogate pairs).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][AllowNull()][string]$Text
    )
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $sb = New-Object System.Text.StringBuilder ($Text.Length)
    $len = $Text.Length
    for ($i = 0; $i -lt $len; $i++) {
        $ch = $Text[$i]
        $code = [int]$ch
        if ($code -eq 0x9 -or $code -eq 0xA -or $code -eq 0xD -or ($code -ge 0x20 -and $code -le 0xD7FF) -or ($code -ge 0xE000 -and $code -le 0xFFFD)) {
            [void]$sb.Append($ch)
        } elseif ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($Text[$i + 1])) {
            [void]$sb.Append($ch)
            [void]$sb.Append($Text[$i + 1])
            $i++
        }
    }
    return $sb.ToString()
}

function Get-DocxProp {
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) { return $InputObject[$Name] }
        return $Default
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $Default }
    $p = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

function Get-DocxXmlWriter {
    param([System.IO.Stream]$Stream)
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.Indent = $false
    $settings.CloseOutput = $false
    $settings.CheckCharacters = $true
    return [System.Xml.XmlWriter]::Create($Stream, $settings)
}

function Write-DocxPart {
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][scriptblock]$WriterAction,
        [Parameter(Mandatory = $true)][long]$MaxPartBytes,
        [Parameter(Mandatory = $true)][long]$MaxUncompressedBytes,
        [Parameter(Mandatory = $true)][long[]]$TotalBytesRef
    )
    $ms = New-Object System.IO.MemoryStream
    try {
        $w = Get-DocxXmlWriter -Stream $ms
        try {
            & $WriterAction $w
            $w.Flush()
        } finally {
            $w.Dispose()
        }
        if ($ms.Length -gt $MaxPartBytes) {
            throw "DOCX part '$EntryPath' exceeded single-part ceiling ($($ms.Length) > $MaxPartBytes bytes)."
        }
        $TotalBytesRef[0] += $ms.Length
        if ($TotalBytesRef[0] -gt $MaxUncompressedBytes) {
            throw "DOCX aggregate uncompressed OPC parts exceeded ceiling ($($TotalBytesRef[0]) > $MaxUncompressedBytes bytes)."
        }
        $entry = $Archive.CreateEntry($EntryPath, [System.IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime = $script:FixedTs
        $es = $entry.Open()
        try {
            $ms.Position = 0
            $ms.CopyTo($es)
        } finally {
            $es.Dispose()
        }
    } finally {
        $ms.Dispose()
    }
}

function Write-DocxBinaryPart {
    <#
    .SYNOPSIS
        Writes raw binary bytes (such as validated PNG or SVG media) into a ZipArchive
        with pinned UTC timestamps while enforcing single-part and aggregate byte ceilings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][byte[]]$Bytes,
        [Parameter(Mandatory = $true)][long]$MaxPartBytes,
        [Parameter(Mandatory = $true)][long]$MaxUncompressedBytes,
        [Parameter(Mandatory = $true)][long[]]$TotalBytesRef
    )
    if ($Bytes.Length -gt $MaxPartBytes) {
        throw "DOCX part '$EntryPath' exceeded single-part ceiling ($($Bytes.Length) > $MaxPartBytes bytes)."
    }
    $TotalBytesRef[0] += $Bytes.Length
    if ($TotalBytesRef[0] -gt $MaxUncompressedBytes) {
        throw "DOCX aggregate uncompressed OPC parts exceeded ceiling ($($TotalBytesRef[0]) > $MaxUncompressedBytes bytes)."
    }
    $entry = $Archive.CreateEntry($EntryPath, [System.IO.Compression.CompressionLevel]::Optimal)
    $entry.LastWriteTime = $script:FixedTs
    $es = $entry.Open()
    try {
        if ($Bytes.Length -gt 0) {
            $es.Write($Bytes, 0, $Bytes.Length)
        }
    } finally {
        $es.Dispose()
    }
}

function Get-PngCrc32Table {
    if ($null -ne $script:Crc32Table) { return $script:Crc32Table }
    $tbl = New-Object uint64[] 256
    for ($n = 0; $n -lt 256; $n++) {
        [int64]$c = [int64]$n
        for ($k = 0; $k -lt 8; $k++) {
            if (($c -band 1L) -ne 0) {
                $c = (0xEDB88320L -bxor ($c -shr 1)) -band 0xFFFFFFFFL
            } else {
                $c = ($c -shr 1) -band 0xFFFFFFFFL
            }
        }
        $tbl[$n] = [uint64]$c
    }
    $script:Crc32Table = $tbl
    return $script:Crc32Table
}

function Get-PngCrc32 {
    param(
        [Parameter(Mandatory = $true)][byte[]]$TypeBytes,
        [AllowNull()][byte[]]$Data
    )
    $tbl = Get-PngCrc32Table
    [int64]$crc = 0xFFFFFFFFL
    for ($i = 0; $i -lt $TypeBytes.Length; $i++) {
        $idx = [int](($crc -bxor [int64]$TypeBytes[$i]) -band 0xFFL)
        $crc = ([int64]$tbl[$idx] -bxor ($crc -shr 8)) -band 0xFFFFFFFFL
    }
    if ($null -ne $Data) {
        for ($i = 0; $i -lt $Data.Length; $i++) {
            $idx = [int](($crc -bxor [int64]$Data[$i]) -band 0xFFL)
            $crc = ([int64]$tbl[$idx] -bxor ($crc -shr 8)) -band 0xFFFFFFFFL
        }
    }
    return [uint64](($crc -bxor 0xFFFFFFFFL) -band 0xFFFFFFFFL)
}

function Get-ZlibAdler32 {
    param([Parameter(Mandatory = $true)][byte[]]$Data)
    [int64]$s1 = 1L
    [int64]$s2 = 0L
    for ($i = 0; $i -lt $Data.Length; $i++) {
        $s1 = ($s1 + [int64]$Data[$i]) % 65521L
        $s2 = ($s2 + $s1) % 65521L
    }
    return [uint64]((($s2 -shl 16) -bor $s1) -band 0xFFFFFFFFL)
}

function Write-PngBigEndianUInt32 {
    param(
        [Parameter(Mandatory = $true)][System.IO.Stream]$Stream,
        [Parameter(Mandatory = $true)][uint64]$Value
    )
    [int64]$v = [int64]$Value
    $Stream.WriteByte([byte](($v -shr 24) -band 0xFFL))
    $Stream.WriteByte([byte](($v -shr 16) -band 0xFFL))
    $Stream.WriteByte([byte](($v -shr 8) -band 0xFFL))
    $Stream.WriteByte([byte]($v -band 0xFFL))
}

function Read-PngBigEndianUInt32 {
    param(
        [Parameter(Mandatory = $true)][byte[]]$Bytes,
        [Parameter(Mandatory = $true)][int]$Offset
    )
    return [uint64](([int64]$Bytes[$Offset] -shl 24) -bor ([int64]$Bytes[$Offset + 1] -shl 16) -bor ([int64]$Bytes[$Offset + 2] -shl 8) -bor [int64]$Bytes[$Offset + 3])
}

function Write-PngChunk {
    param(
        [Parameter(Mandatory = $true)][System.IO.Stream]$Stream,
        [Parameter(Mandatory = $true)][string]$ChunkType,
        [AllowNull()][byte[]]$Data
    )
    $typeBytes = [System.Text.Encoding]::ASCII.GetBytes($ChunkType)
    $dataLen = if ($null -eq $Data) { 0 } else { $Data.Length }
    Write-PngBigEndianUInt32 -Stream $Stream -Value ([uint64]$dataLen)
    $Stream.Write($typeBytes, 0, 4)
    if ($dataLen -gt 0) {
        $Stream.Write($Data, 0, $dataLen)
    }
    $crc = Get-PngCrc32 -TypeBytes $typeBytes -Data $Data
    Write-PngBigEndianUInt32 -Stream $Stream -Value $crc
}

$script:PngBitmapFont5x7 = @{
    ' ' = @(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00)
    'A' = @(0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11)
    'B' = @(0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E)
    'C' = @(0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E)
    'D' = @(0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C)
    'E' = @(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F)
    'F' = @(0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10)
    'G' = @(0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F)
    'H' = @(0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11)
    'I' = @(0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E)
    'J' = @(0x07, 0x02, 0x02, 0x02, 0x12, 0x12, 0x0C)
    'K' = @(0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11)
    'L' = @(0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F)
    'M' = @(0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11)
    'N' = @(0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11)
    'O' = @(0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E)
    'P' = @(0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10)
    'Q' = @(0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D)
    'R' = @(0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11)
    'S' = @(0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E)
    'T' = @(0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04)
    'U' = @(0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E)
    'V' = @(0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04)
    'W' = @(0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11)
    'X' = @(0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11)
    'Y' = @(0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04)
    'Z' = @(0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F)
    '0' = @(0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E)
    '1' = @(0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E)
    '2' = @(0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F)
    '3' = @(0x1E, 0x01, 0x01, 0x0E, 0x01, 0x01, 0x1E)
    '4' = @(0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02)
    '5' = @(0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E)
    '6' = @(0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E)
    '7' = @(0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08)
    '8' = @(0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E)
    '9' = @(0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C)
    '-' = @(0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00)
    '_' = @(0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F)
    '.' = @(0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C)
    ',' = @(0x00, 0x00, 0x00, 0x00, 0x0C, 0x04, 0x08)
    ':' = @(0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x0C, 0x00)
    '/' = @(0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10)
    '+' = @(0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00)
    '(' = @(0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02)
    ')' = @(0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08)
    '[' = @(0x0E, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0E)
    ']' = @(0x0E, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0E)
    '&' = @(0x0C, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0D)
    '!' = @(0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04)
    '?' = @(0x0E, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04)
    '=' = @(0x00, 0x00, 0x1F, 0x00, 0x1F, 0x00, 0x00)
    '|' = @(0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04)
}

function Set-PngBitmapText {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    param(
        [byte[]]$RawBytes,
        [int]$Stride,
        [int]$WidthPx,
        [int]$HeightPx,
        [string]$Text,
        [int]$StartX,
        [int]$StartY,
        [int]$Scale,
        [byte]$R,
        [byte]$G,
        [byte]$B
    )
    if ([string]::IsNullOrEmpty($Text)) { return }
    $upper = $Text.ToUpperInvariant()
    $adv = 6 * $Scale
    $xCursor = $StartX
    for ($i = 0; $i -lt $upper.Length; $i++) {
        if (($xCursor + (5 * $Scale)) -gt ($WidthPx - 4)) { break }
        $ch = [string]$upper[$i]
        $glyph = if ($script:PngBitmapFont5x7.ContainsKey($ch)) { $script:PngBitmapFont5x7[$ch] } else { $script:PngBitmapFont5x7[' '] }
        for ($row = 0; $row -lt 7; $row++) {
            $bits = [int]$glyph[$row]
            for ($col = 0; $col -lt 5; $col++) {
                if (($bits -band (1 -shl (4 - $col))) -eq 0) { continue }
                for ($sy = 0; $sy -lt $Scale; $sy++) {
                    $py = $StartY + ($row * $Scale) + $sy
                    if ($py -lt 2 -or $py -ge ($HeightPx - 2)) { continue }
                    $rowBase = $py * $Stride
                    for ($sx = 0; $sx -lt $Scale; $sx++) {
                        $px = $xCursor + ($col * $Scale) + $sx
                        if ($px -lt 2 -or $px -ge ($WidthPx - 2)) { continue }
                        $off = $rowBase + 1 + ($px * 3)
                        $RawBytes[$off] = $R
                        $RawBytes[$off + 1] = $G
                        $RawBytes[$off + 2] = $B
                    }
                }
            }
        }
        $xCursor += $adv
    }
}

function New-AvdDocxFallbackPng {
    <#
    .SYNOPSIS
        Generates a deterministic pure-PowerShell filter-0 RGB PNG fallback card using .NET
        DeflateStream (RFC 1950 zlib), Adler-32, and CRC-32 with built-in 5x7 bitmap ASCII text.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Title,
        [ValidateRange(1, 4096)][int]$WidthPx = 960,
        [ValidateRange(1, 4096)][int]$HeightPx = 180
    )
    if (([long]$WidthPx * [long]$HeightPx) -gt $script:MaxPngPixels) {
        throw "PNG dimensions ${WidthPx}x${HeightPx} exceed maximum pixel cap ($($script:MaxPngPixels))."
    }
    $cleanTitle = if ([string]::IsNullOrWhiteSpace($Title)) { 'DIAGRAM' } else { ($Title.Trim() -replace '[^\x20-\x7E]', ' ') }
    $stride = 1 + ($WidthPx * 3)
    $rawBytes = New-Object byte[] ($HeightPx * $stride)

    # Fill light avd-ops card background (#F7FAFA) via row BlockCopy
    $bgRow = New-Object byte[] $stride
    $bgRow[0] = 0
    for ($x = 0; $x -lt $WidthPx; $x++) {
        $off = 1 + ($x * 3)
        $bgRow[$off] = 247
        $bgRow[$off + 1] = 250
        $bgRow[$off + 2] = 250
    }
    for ($y = 0; $y -lt $HeightPx; $y++) {
        [System.Buffer]::BlockCopy($bgRow, 0, $rawBytes, $y * $stride, $stride)
    }

    # Draw 2px avd-ops accent border (#0B7A6E)
    for ($y = 0; $y -lt $HeightPx; $y++) {
        $rowBase = $y * $stride
        $isTopBottom = ($y -lt 2 -or $y -ge ($HeightPx - 2))
        for ($x = 0; $x -lt $WidthPx; $x++) {
            if ($isTopBottom -or $x -lt 2 -or $x -ge ($WidthPx - 2)) {
                $off = $rowBase + 1 + ($x * 3)
                $rawBytes[$off] = 11
                $rawBytes[$off + 1] = 122
                $rawBytes[$off + 2] = 110
            }
        }
    }

    # Render title and subtitle using built-in 5x7 bitmap font
    Set-PngBitmapText -RawBytes $rawBytes -Stride $stride -WidthPx $WidthPx -HeightPx $HeightPx -Text $cleanTitle -StartX 28 -StartY 36 -Scale 3 -R 15 -G 28 -B 30
    Set-PngBitmapText -RawBytes $rawBytes -Stride $stride -WidthPx $WidthPx -HeightPx $HeightPx -Text 'VECTOR SVG EMBEDDED - OPEN IN WORD 2019+/365 OR VIEW COMPANION .SVG' -StartX 28 -StartY 92 -Scale 2 -R 78 -G 94 -B 98

    # Build RFC 1950 zlib stream: 0x78 0x9C + DeflateStream + big-endian Adler-32
    $zlibMs = New-Object System.IO.MemoryStream
    try {
        $zlibMs.WriteByte(0x78)
        $zlibMs.WriteByte(0x9C)
        $ds = New-Object System.IO.Compression.DeflateStream ($zlibMs, [System.IO.Compression.CompressionLevel]::Optimal, $true)
        try {
            $ds.Write($rawBytes, 0, $rawBytes.Length)
        } finally {
            $ds.Dispose()
        }
        $adler = Get-ZlibAdler32 -Data $rawBytes
        Write-PngBigEndianUInt32 -Stream $zlibMs -Value $adler
        $idatBytes = $zlibMs.ToArray()
    } finally {
        $zlibMs.Dispose()
    }

    # Assemble PNG chunks: signature + IHDR + IDAT + IEND
    $pngMs = New-Object System.IO.MemoryStream
    try {
        $pngMs.Write($script:PngSignature, 0, 8)
        $ihdr = New-Object System.IO.MemoryStream
        try {
            Write-PngBigEndianUInt32 -Stream $ihdr -Value ([uint64]$WidthPx)
            Write-PngBigEndianUInt32 -Stream $ihdr -Value ([uint64]$HeightPx)
            $ihdr.WriteByte(8) # bit depth
            $ihdr.WriteByte(2) # RGB truecolor
            $ihdr.WriteByte(0) # compression
            $ihdr.WriteByte(0) # filter
            $ihdr.WriteByte(0) # interlace
            Write-PngChunk -Stream $pngMs -ChunkType 'IHDR' -Data ($ihdr.ToArray())
        } finally {
            $ihdr.Dispose()
        }
        Write-PngChunk -Stream $pngMs -ChunkType 'IDAT' -Data $idatBytes
        Write-PngChunk -Stream $pngMs -ChunkType 'IEND' -Data ([byte[]]@())
        return ,($pngMs.ToArray())
    } finally {
        $pngMs.Dispose()
    }
}

function Test-AvdDocxPng {
    <#
    .SYNOPSIS
        Validates PNG bytes against signature, chunk allowlist (rejecting tEXt/zTXt/iTXt/eXIf),
        per-chunk CRC-32, IHDR/IDAT/IEND ordering, zero trailing bytes, size <= 5 MiB,
        dimensions in 1..4096, and total pixel count <= 16,777,216.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([AllowNull()][byte[]]$Bytes)

    $errors = New-Object System.Collections.Generic.List[string]
    $width = 0
    $height = 0

    if ($null -eq $Bytes -or $Bytes.Length -lt 8) {
        return @{ Valid = $false; Width = 0; Height = 0; Errors = @('PNG data is null or too short.') }
    }
    if ($Bytes.Length -gt $script:MaxPngBytes) {
        return @{ Valid = $false; Width = 0; Height = 0; Errors = @("PNG exceeds 5 MiB limit ($($Bytes.Length) > $($script:MaxPngBytes) bytes).") }
    }
    for ($i = 0; $i -lt 8; $i++) {
        if ($Bytes[$i] -ne $script:PngSignature[$i]) {
            return @{ Valid = $false; Width = 0; Height = 0; Errors = @('Invalid PNG 8-byte signature.') }
        }
    }

    $offset = 8
    $chunkIndex = 0
    $sawIhdr = $false
    $sawIend = $false
    $idatCount = 0

    while ($offset -lt $Bytes.Length) {
        if ($sawIend) {
            $errors.Add('Trailing bytes found after PNG IEND chunk.')
            break
        }
        if (($Bytes.Length - $offset) -lt 12) {
            $errors.Add("Truncated PNG chunk header at offset $offset.")
            break
        }
        $chunkLen = Read-PngBigEndianUInt32 -Bytes $Bytes -Offset $offset
        if ($chunkLen -gt [uint64]$script:MaxPngBytes -or ([uint64]$offset + [uint64]12 + $chunkLen) -gt [uint64]$Bytes.Length) {
            $errors.Add("PNG chunk length ($chunkLen) out of bounds at offset $offset.")
            break
        }

        $typeBytes = New-Object byte[] 4
        [System.Buffer]::BlockCopy($Bytes, $offset + 4, $typeBytes, 0, 4)
        $badTypeByte = $false
        for ($ti = 0; $ti -lt 4; $ti++) {
            $tb = [int]$typeBytes[$ti]
            if (-not (($tb -ge 65 -and $tb -le 90) -or ($tb -ge 97 -and $tb -le 122))) {
                $badTypeByte = $true
                break
            }
        }
        if ($badTypeByte) {
            $errors.Add("PNG chunk at offset $offset has non-ASCII-letter chunk type.")
            break
        }
        $chunkType = [System.Text.Encoding]::ASCII.GetString($typeBytes)
        if ($script:AllowedPngChunks -cnotcontains $chunkType) {
            $errors.Add("Disallowed PNG chunk type '$chunkType'.")
        }

        $lenInt = [int]$chunkLen
        $dataBytes = if ($lenInt -gt 0) {
            $d = New-Object byte[] $lenInt
            [System.Buffer]::BlockCopy($Bytes, $offset + 8, $d, 0, $lenInt)
            $d
        } else {
            [byte[]]@()
        }
        $expectedCrc = Read-PngBigEndianUInt32 -Bytes $Bytes -Offset ($offset + 8 + $lenInt)
        $actualCrc = Get-PngCrc32 -TypeBytes $typeBytes -Data $dataBytes
        if ($expectedCrc -ne $actualCrc) {
            $errors.Add("PNG CRC-32 mismatch on chunk '$chunkType' at offset $offset.")
        }

        if ($chunkIndex -eq 0) {
            if ($chunkType -cne 'IHDR') {
                $errors.Add("First PNG chunk must be IHDR (found '$chunkType').")
            }
        } elseif ($chunkType -ceq 'IHDR') {
            $errors.Add('Duplicate PNG IHDR chunk.')
        }

        if ($chunkType -ceq 'IHDR') {
            $sawIhdr = $true
            if ($lenInt -ne 13) {
                $errors.Add("PNG IHDR chunk must be 13 bytes (found $lenInt).")
            } else {
                $wVal = Read-PngBigEndianUInt32 -Bytes $dataBytes -Offset 0
                $hVal = Read-PngBigEndianUInt32 -Bytes $dataBytes -Offset 4
                if ($wVal -lt 1 -or $wVal -gt [uint64]$script:MaxPngDimension -or $hVal -lt 1 -or $hVal -gt [uint64]$script:MaxPngDimension) {
                    $errors.Add("PNG dimensions ${wVal}x${hVal} outside allowed 1..$($script:MaxPngDimension) range.")
                } else {
                    $width = [int]$wVal
                    $height = [int]$hVal
                    if (([long]$width * [long]$height) -gt $script:MaxPngPixels) {
                        $errors.Add("PNG pixel count ($width x $height) exceeds maximum $($script:MaxPngPixels).")
                    }
                }
            }
        } elseif ($chunkType -ceq 'IDAT') {
            $idatCount++
        } elseif ($chunkType -ceq 'IEND') {
            if ($lenInt -ne 0) {
                $errors.Add("PNG IEND chunk must be 0 bytes (found $lenInt).")
            }
            $sawIend = $true
        }

        $offset += 12 + $lenInt
        $chunkIndex++
    }

    if (-not $sawIhdr) { $errors.Add('Missing PNG IHDR chunk.') }
    if ($idatCount -lt 1) { $errors.Add('Missing PNG IDAT chunk.') }
    if (-not $sawIend) { $errors.Add('Missing PNG IEND chunk.') }

    return @{
        Valid  = ($errors.Count -eq 0)
        Width  = $width
        Height = $height
        Errors = $errors.ToArray()
    }
}

function Write-DocxRun {
    param(
        [System.Xml.XmlWriter]$W,
        [string]$Text,
        [switch]$Bold,
        [switch]$Italic,
        [switch]$Code,
        [string]$Color = '',
        [string]$SizeHalfPt = ''
    )
    $safe = ConvertTo-AvdDocxSafeText -Text $Text
    $W.WriteStartElement('w', 'r', $script:NsW)
    if ($Bold -or $Italic -or $Code -or $Color -or $SizeHalfPt) {
        $W.WriteStartElement('w', 'rPr', $script:NsW)
        if ($Code) {
            $W.WriteStartElement('w', 'rFonts', $script:NsW)
            $W.WriteAttributeString('w', 'ascii', $script:NsW, 'Consolas')
            $W.WriteAttributeString('w', 'hAnsi', $script:NsW, 'Consolas')
            $W.WriteAttributeString('w', 'cs', $script:NsW, 'Consolas')
            $W.WriteEndElement()
        }
        if ($Bold) {
            $W.WriteStartElement('w', 'b', $script:NsW)
            $W.WriteEndElement()
        }
        if ($Italic) {
            $W.WriteStartElement('w', 'i', $script:NsW)
            $W.WriteEndElement()
        }
        if ($Color) {
            $W.WriteStartElement('w', 'color', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, $Color)
            $W.WriteEndElement()
        }
        if ($SizeHalfPt) {
            $W.WriteStartElement('w', 'sz', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, $SizeHalfPt)
            $W.WriteEndElement()
            $W.WriteStartElement('w', 'szCs', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, $SizeHalfPt)
            $W.WriteEndElement()
        }
        $W.WriteEndElement() # w:rPr
    }
    $W.WriteStartElement('w', 't', $script:NsW)
    $W.WriteAttributeString('xml', 'space', $script:NsXml, 'preserve')
    $W.WriteString($safe)
    $W.WriteEndElement()
    $W.WriteEndElement() # w:r
}

function Write-DocxParagraph {
    param(
        [System.Xml.XmlWriter]$W,
        [AllowEmptyString()][string]$Text = '',
        [string]$Style = '',
        [switch]$Bold,
        [switch]$Italic,
        [switch]$Code,
        [string]$Color = '',
        [string]$SizeHalfPt = '',
        [string]$Fill = '',
        [string]$BorderLeftColor = '',
        [int]$SpaceBefore = 0,
        [int]$SpaceAfter = 100,
        [string]$Align = ''
    )
    $W.WriteStartElement('w', 'p', $script:NsW)
    if ($Style -or $Fill -or $BorderLeftColor -or $SpaceBefore -gt 0 -or $SpaceAfter -ge 0 -or $Align) {
        $W.WriteStartElement('w', 'pPr', $script:NsW)
        if ($Style) {
            $W.WriteStartElement('w', 'pStyle', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, $Style)
            $W.WriteEndElement()
        }
        if ($BorderLeftColor) {
            $W.WriteStartElement('w', 'pBdr', $script:NsW)
            $W.WriteStartElement('w', 'left', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, 'single')
            $W.WriteAttributeString('w', 'sz', $script:NsW, '18')
            $W.WriteAttributeString('w', 'space', $script:NsW, '8')
            $W.WriteAttributeString('w', 'color', $script:NsW, $BorderLeftColor)
            $W.WriteEndElement()
            $W.WriteEndElement()
        }
        if ($Fill) {
            $W.WriteStartElement('w', 'shd', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, 'clear')
            $W.WriteAttributeString('w', 'color', $script:NsW, 'auto')
            $W.WriteAttributeString('w', 'fill', $script:NsW, $Fill)
            $W.WriteEndElement()
        }
        if ($SpaceBefore -gt 0 -or $SpaceAfter -ge 0) {
            $W.WriteStartElement('w', 'spacing', $script:NsW)
            $W.WriteAttributeString('w', 'before', $script:NsW, "$SpaceBefore")
            $W.WriteAttributeString('w', 'after', $script:NsW, "$SpaceAfter")
            $W.WriteEndElement()
        }
        if ($Align) {
            $W.WriteStartElement('w', 'jc', $script:NsW)
            $W.WriteAttributeString('w', 'val', $script:NsW, $Align)
            $W.WriteEndElement()
        }
        $W.WriteEndElement() # w:pPr
    }
    if ($null -ne $Text -and $Text.Length -gt 0) {
        Write-DocxRun -W $W -Text $Text -Bold:$Bold -Italic:$Italic -Code:$Code -Color $Color -SizeHalfPt $SizeHalfPt
    }
    $W.WriteEndElement() # w:p
}

function Write-DocxPageBreak {
    param([System.Xml.XmlWriter]$W)
    $W.WriteStartElement('w', 'p', $script:NsW)
    $W.WriteStartElement('w', 'r', $script:NsW)
    $W.WriteStartElement('w', 'br', $script:NsW)
    $W.WriteAttributeString('w', 'type', $script:NsW, 'page')
    $W.WriteEndElement()
    $W.WriteEndElement()
    $W.WriteEndElement()
}

function Write-DocxStaticField {
    param(
        [System.Xml.XmlWriter]$W,
        [ValidateSet('PAGE', 'NUMPAGES')][string]$FieldName
    )
    $W.WriteStartElement('w', 'r', $script:NsW)
    $W.WriteStartElement('w', 'fldChar', $script:NsW)
    $W.WriteAttributeString('w', 'fldCharType', $script:NsW, 'begin')
    $W.WriteEndElement()
    $W.WriteEndElement()

    $W.WriteStartElement('w', 'r', $script:NsW)
    $W.WriteStartElement('w', 'instrText', $script:NsW)
    $W.WriteAttributeString('xml', 'space', $script:NsXml, 'preserve')
    $W.WriteString($FieldName)
    $W.WriteEndElement()
    $W.WriteEndElement()

    $W.WriteStartElement('w', 'r', $script:NsW)
    $W.WriteStartElement('w', 'fldChar', $script:NsW)
    $W.WriteAttributeString('w', 'fldCharType', $script:NsW, 'separate')
    $W.WriteEndElement()
    $W.WriteEndElement()

    Write-DocxRun -W $W -Text '1' -SizeHalfPt '16' -Color '4E5E62'

    $W.WriteStartElement('w', 'r', $script:NsW)
    $W.WriteStartElement('w', 'fldChar', $script:NsW)
    $W.WriteAttributeString('w', 'fldCharType', $script:NsW, 'end')
    $W.WriteEndElement()
    $W.WriteEndElement()
}

function Write-DocxTable {
    param(
        [System.Xml.XmlWriter]$W,
        [string[]]$Columns,
        [object[]]$Rows,
        [int]$TotalWidthTwips = 10080
    )
    $colCount = @($Columns).Count
    if ($colCount -eq 0) { return }
    $colW = [math]::Max(600, [int][math]::Floor($TotalWidthTwips / $colCount))
    $actualTotal = $colW * $colCount

    $W.WriteStartElement('w', 'tbl', $script:NsW)
    # 1. w:tblPr
    $W.WriteStartElement('w', 'tblPr', $script:NsW)
    $W.WriteStartElement('w', 'tblW', $script:NsW)
    $W.WriteAttributeString('w', 'w', $script:NsW, "$actualTotal")
    $W.WriteAttributeString('w', 'type', $script:NsW, 'dxa')
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'tblBorders', $script:NsW)
    foreach ($side in @('top', 'left', 'bottom', 'right', 'insideH', 'insideV')) {
        $W.WriteStartElement('w', $side, $script:NsW)
        $W.WriteAttributeString('w', 'val', $script:NsW, 'single')
        $W.WriteAttributeString('w', 'sz', $script:NsW, '4')
        $W.WriteAttributeString('w', 'space', $script:NsW, '0')
        $W.WriteAttributeString('w', 'color', $script:NsW, 'DAE1E2')
        $W.WriteEndElement()
    }
    $W.WriteEndElement() # tblBorders
    $W.WriteStartElement('w', 'tblLayout', $script:NsW)
    $W.WriteAttributeString('w', 'type', $script:NsW, 'fixed')
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'tblCellMar', $script:NsW)
    foreach ($m in @(@{ N = 'top'; V = '60' }, @{ N = 'left'; V = '100' }, @{ N = 'bottom'; V = '60' }, @{ N = 'right'; V = '100' })) {
        $W.WriteStartElement('w', $m.N, $script:NsW)
        $W.WriteAttributeString('w', 'w', $script:NsW, $m.V)
        $W.WriteAttributeString('w', 'type', $script:NsW, 'dxa')
        $W.WriteEndElement()
    }
    $W.WriteEndElement()
    $W.WriteEndElement() # tblPr

    # 2. w:tblGrid
    $W.WriteStartElement('w', 'tblGrid', $script:NsW)
    for ($c = 0; $c -lt $colCount; $c++) {
        $W.WriteStartElement('w', 'gridCol', $script:NsW)
        $W.WriteAttributeString('w', 'w', $script:NsW, "$colW")
        $W.WriteEndElement()
    }
    $W.WriteEndElement() # tblGrid

    # 3. Header row (tblHeader + cantSplit)
    $W.WriteStartElement('w', 'tr', $script:NsW)
    $W.WriteStartElement('w', 'trPr', $script:NsW)
    $W.WriteStartElement('w', 'tblHeader', $script:NsW)
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'cantSplit', $script:NsW)
    $W.WriteEndElement()
    $W.WriteEndElement()
    foreach ($colName in $Columns) {
        $W.WriteStartElement('w', 'tc', $script:NsW)
        $W.WriteStartElement('w', 'tcPr', $script:NsW)
        $W.WriteStartElement('w', 'tcW', $script:NsW)
        $W.WriteAttributeString('w', 'w', $script:NsW, "$colW")
        $W.WriteAttributeString('w', 'type', $script:NsW, 'dxa')
        $W.WriteEndElement()
        $W.WriteStartElement('w', 'shd', $script:NsW)
        $W.WriteAttributeString('w', 'val', $script:NsW, 'clear')
        $W.WriteAttributeString('w', 'color', $script:NsW, 'auto')
        $W.WriteAttributeString('w', 'fill', $script:NsW, 'EDF1F1')
        $W.WriteEndElement()
        $W.WriteEndElement()
        Write-DocxParagraph -W $W -Text "$colName" -Bold -SizeHalfPt '17' -Color '0F1C1E' -SpaceAfter 0
        $W.WriteEndElement()
    }
    $W.WriteEndElement() # header tr

    # 4. Data rows (cantSplit)
    foreach ($row in @($Rows)) {
        $W.WriteStartElement('w', 'tr', $script:NsW)
        $W.WriteStartElement('w', 'trPr', $script:NsW)
        $W.WriteStartElement('w', 'cantSplit', $script:NsW)
        $W.WriteEndElement()
        $W.WriteEndElement()
        $vals = @($row)
        for ($c = 0; $c -lt $colCount; $c++) {
            $cellText = if ($c -lt $vals.Count -and $null -ne $vals[$c]) { "$($vals[$c])" } else { '' }
            $W.WriteStartElement('w', 'tc', $script:NsW)
            $W.WriteStartElement('w', 'tcPr', $script:NsW)
            $W.WriteStartElement('w', 'tcW', $script:NsW)
            $W.WriteAttributeString('w', 'w', $script:NsW, "$colW")
            $W.WriteAttributeString('w', 'type', $script:NsW, 'dxa')
            $W.WriteEndElement()
            $W.WriteEndElement()
            Write-DocxParagraph -W $W -Text $cellText -SizeHalfPt '16' -Color '0F1C1E' -SpaceAfter 0
            $W.WriteEndElement()
        }
        $W.WriteEndElement()
    }
    $W.WriteEndElement() # w:tbl
    Write-DocxParagraph -W $W -Text '' -SpaceAfter 60
}

function Write-DocxStyleDef {
    param(
        [System.Xml.XmlWriter]$W,
        [string]$StyleId,
        [string]$Name,
        [string]$SizeHalfPt,
        [string]$Color,
        [switch]$Bold,
        [string]$OutlineLevel = '',
        [string]$FontName = 'Segoe UI',
        [int]$SpaceBefore = 200,
        [int]$SpaceAfter = 80
    )
    $W.WriteStartElement('w', 'style', $script:NsW)
    $W.WriteAttributeString('w', 'type', $script:NsW, 'paragraph')
    $W.WriteAttributeString('w', 'styleId', $script:NsW, $StyleId)
    $W.WriteStartElement('w', 'name', $script:NsW)
    $W.WriteAttributeString('w', 'val', $script:NsW, $Name)
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'pPr', $script:NsW)
    $W.WriteStartElement('w', 'keepNext', $script:NsW)
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'spacing', $script:NsW)
    $W.WriteAttributeString('w', 'before', $script:NsW, "$SpaceBefore")
    $W.WriteAttributeString('w', 'after', $script:NsW, "$SpaceAfter")
    $W.WriteEndElement()
    if ($OutlineLevel -ne '') {
        $W.WriteStartElement('w', 'outlineLvl', $script:NsW)
        $W.WriteAttributeString('w', 'val', $script:NsW, $OutlineLevel)
        $W.WriteEndElement()
    }
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'rPr', $script:NsW)
    $W.WriteStartElement('w', 'rFonts', $script:NsW)
    $W.WriteAttributeString('w', 'ascii', $script:NsW, $FontName)
    $W.WriteAttributeString('w', 'hAnsi', $script:NsW, $FontName)
    $W.WriteAttributeString('w', 'cs', $script:NsW, $FontName)
    $W.WriteEndElement()
    if ($Bold) {
        $W.WriteStartElement('w', 'b', $script:NsW)
        $W.WriteEndElement()
    }
    $W.WriteStartElement('w', 'color', $script:NsW)
    $W.WriteAttributeString('w', 'val', $script:NsW, $Color)
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'sz', $script:NsW)
    $W.WriteAttributeString('w', 'val', $script:NsW, $SizeHalfPt)
    $W.WriteEndElement()
    $W.WriteStartElement('w', 'szCs', $script:NsW)
    $W.WriteAttributeString('w', 'val', $script:NsW, $SizeHalfPt)
    $W.WriteEndElement()
    $W.WriteEndElement()
    $W.WriteEndElement()
}

function Export-AvdAsBuiltDocx {
    <#
    .SYNOPSIS
        Exports a normalized As-Built document model to a valid, COM-free OOXML (.docx) file.
    .DESCRIPTION
        Streams all OPC XML parts and binary DrawingML diagram media (PNG fallback + SVG blip)
        via XmlWriter into a ZipArchive with pinned UTC entry timestamps (2020-01-01T00:00:00Z).
        Enforces XML 1.0 character allowlist, zero external relationships, zero macros/OLE/DDE,
        static literal TOC/PAGE/NUMPAGES field instructions only, and split binary byte ceilings
        (compressed, aggregate uncompressed, and single-part).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][object]$Document,
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$Deterministic,
        [long]$MaxCompressedBytes = 52428800,
        [long]$MaxUncompressedBytes = 157286400,
        [long]$MaxPartBytes = 52428800
    )
    $cover = Get-DocxProp $Document 'cover'
    $title = "$(Get-DocxProp $cover 'title' 'AVD As-Built Documentation')"
    $company = "$(Get-DocxProp $cover 'companyName' '')"
    $envName = "$(Get-DocxProp $cover 'environmentName' '')"
    $author = "$(Get-DocxProp $cover 'author' 'avd-current-state')"
    if (-not $author) { $author = 'avd-current-state' }
    $docVersion = "$(Get-DocxProp $cover 'documentVersion' '1.0')"
    $genUtc = if ($Deterministic) { $script:FixedIso } else { "$(Get-DocxProp $cover 'generatedUtc' $script:FixedIso)" }
    if (-not $genUtc) { $genUtc = $script:FixedIso }
    $headerLabel = if ($company) { "$title - $company" } else { $title }
    if ($envName) { $headerLabel += " ($envName)" }

    # Pre-collect and validate all diagram blocks before writing [Content_Types].xml and rels
    $diagrams = New-Object 'System.Collections.Generic.List[hashtable]'
    $diagIdx = 0
    foreach ($sec in @(Get-DocxProp $Document 'sections' @())) {
        foreach ($blk in @(Get-DocxProp $sec 'blocks' @())) {
            $bType = "$(Get-DocxProp $blk 'type' 'paragraph')"
            if ($bType -eq 'diagram') {
                $diagIdx++
                $dTitle = "$(Get-DocxProp $blk 'title' "Diagram $diagIdx")"
                if ([string]::IsNullOrWhiteSpace($dTitle)) { $dTitle = "Diagram $diagIdx" }
                $dCaption = "$(Get-DocxProp $blk 'caption' '')"
                $rawSvg = Get-DocxProp $blk 'svgBytes' $null
                $svgBytesArr = if ($null -ne $rawSvg) { [byte[]]$rawSvg } else { [byte[]]@() }
                $null = Test-AvdAsBuiltSvgBytes -Bytes $svgBytesArr -Name "diagram-$diagIdx.svg"

                $rawPng = Get-DocxProp $blk 'pngBytes' $null
                $pngBytesArr = if ($null -ne $rawPng -and ([byte[]]$rawPng).Length -gt 0) {
                    $candPng = [byte[]]$rawPng
                    $pngCheck = Test-AvdDocxPng -Bytes $candPng
                    if (-not $pngCheck.Valid) {
                        throw "Invalid PNG fallback for diagram-$diagIdx`: $($pngCheck.Errors -join '; ')"
                    }
                    $candPng
                } else {
                    New-AvdDocxFallbackPng -Title $dTitle -WidthPx 960 -HeightPx 180
                }

                $rawW = Get-DocxProp $blk 'svgWidth' 0
                $rawH = Get-DocxProp $blk 'svgHeight' 0
                $effW = 0.0
                if (-not ($null -ne $rawW -and [double]::TryParse("$rawW", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$effW) -and $effW -gt 0)) {
                    $effW = 960.0
                }
                $effH = 0.0
                if (-not ($null -ne $rawH -and [double]::TryParse("$rawH", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$effH) -and $effH -gt 0)) {
                    $effH = 540.0
                }
                [long]$cx = 5943600
                [long]$cy = [long][Math]::Round($cx * ($effH / $effW))
                if ($cy -gt 6858000) {
                    $scale = 6858000.0 / [double]$cy
                    $cx = [long][Math]::Round($cx * $scale)
                    $cy = 6858000
                }
                if ($cx -le 0 -or $cy -le 0) {
                    throw "Diagram EMU dimensions must be positive (cx=$cx, cy=$cy)."
                }

                $diagrams.Add(@{
                    Index     = $diagIdx
                    Title     = $dTitle
                    Caption   = $dCaption
                    SvgBytes  = $svgBytesArr
                    PngBytes  = $pngBytesArr
                    Cx        = $cx
                    Cy        = $cy
                    PngEntry  = "word/media/diagram-$diagIdx.png"
                    SvgEntry  = "word/media/diagram-$diagIdx.svg"
                    PngTarget = "media/diagram-$diagIdx.png"
                    SvgTarget = "media/diagram-$diagIdx.svg"
                    PngRelId  = "rIdImg${diagIdx}p"
                    SvgRelId  = "rIdImg${diagIdx}s"
                    DocPrId   = (2 * $diagIdx) - 1
                    CNvPrId   = (2 * $diagIdx)
                })
            }
        }
    }

    $totalUncompressed = [long[]]@(0)
    $outMs = New-Object System.IO.MemoryStream
    try {
        $zip = New-Object System.IO.Compression.ZipArchive ($outMs, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            # [Content_Types].xml
            Write-DocxPart -Archive $zip -EntryPath '[Content_Types].xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('Types', $script:NsCT)
                $w.WriteStartElement('Default', $script:NsCT)
                $w.WriteAttributeString('Extension', 'rels')
                $w.WriteAttributeString('ContentType', 'application/vnd.openxmlformats-package.relationships+xml')
                $w.WriteEndElement()
                $w.WriteStartElement('Default', $script:NsCT)
                $w.WriteAttributeString('Extension', 'xml')
                $w.WriteAttributeString('ContentType', 'application/xml')
                $w.WriteEndElement()
                if ($diagrams.Count -gt 0) {
                    $w.WriteStartElement('Default', $script:NsCT)
                    $w.WriteAttributeString('Extension', 'png')
                    $w.WriteAttributeString('ContentType', 'image/png')
                    $w.WriteEndElement()
                    $w.WriteStartElement('Default', $script:NsCT)
                    $w.WriteAttributeString('Extension', 'svg')
                    $w.WriteAttributeString('ContentType', 'image/svg+xml')
                    $w.WriteEndElement()
                }
                $overrides = @(
                    @{ P = '/word/document.xml'; T = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml' }
                    @{ P = '/word/styles.xml'; T = 'application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml' }
                    @{ P = '/word/settings.xml'; T = 'application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml' }
                    @{ P = '/word/header1.xml'; T = 'application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml' }
                    @{ P = '/word/footer1.xml'; T = 'application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml' }
                    @{ P = '/docProps/core.xml'; T = 'application/vnd.openxmlformats-package.core-properties+xml' }
                    @{ P = '/docProps/app.xml'; T = 'application/vnd.openxmlformats-officedocument.extended-properties+xml' }
                )
                foreach ($o in $overrides) {
                    $w.WriteStartElement('Override', $script:NsCT)
                    $w.WriteAttributeString('PartName', $o.P)
                    $w.WriteAttributeString('ContentType', $o.T)
                    $w.WriteEndElement()
                }
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # _rels/.rels
            Write-DocxPart -Archive $zip -EntryPath '_rels/.rels' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('Relationships', $script:NsRel)
                $rels = @(
                    @{ Id = 'rId1'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument'; Target = 'word/document.xml' }
                    @{ Id = 'rId2'; Type = 'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties'; Target = 'docProps/core.xml' }
                    @{ Id = 'rId3'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties'; Target = 'docProps/app.xml' }
                )
                foreach ($r in $rels) {
                    $w.WriteStartElement('Relationship', $script:NsRel)
                    $w.WriteAttributeString('Id', $r.Id)
                    $w.WriteAttributeString('Type', $r.Type)
                    $w.WriteAttributeString('Target', $r.Target)
                    $w.WriteEndElement()
                }
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # docProps/core.xml
            Write-DocxPart -Archive $zip -EntryPath 'docProps/core.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('cp', 'coreProperties', $script:NsCp)
                $w.WriteAttributeString('xmlns', 'dc', $null, $script:NsDc)
                $w.WriteAttributeString('xmlns', 'dcterms', $null, $script:NsDcT)
                $w.WriteAttributeString('xmlns', 'xsi', $null, $script:NsXsi)
                $w.WriteElementString('dc', 'title', $script:NsDc, (ConvertTo-AvdDocxSafeText $title))
                $w.WriteElementString('dc', 'creator', $script:NsDc, (ConvertTo-AvdDocxSafeText $author))
                $w.WriteElementString('cp', 'lastModifiedBy', $script:NsCp, (ConvertTo-AvdDocxSafeText $author))
                $w.WriteElementString('dc', 'description', $script:NsDc, (ConvertTo-AvdDocxSafeText "Private unredacted As-Built report generated offline by avd-current-state (v$docVersion)."))
                $w.WriteStartElement('dcterms', 'created', $script:NsDcT)
                $w.WriteAttributeString('xsi', 'type', $script:NsXsi, 'dcterms:W3CDTF')
                $w.WriteString((ConvertTo-AvdDocxSafeText $genUtc))
                $w.WriteEndElement()
                $w.WriteStartElement('dcterms', 'modified', $script:NsDcT)
                $w.WriteAttributeString('xsi', 'type', $script:NsXsi, 'dcterms:W3CDTF')
                $w.WriteString((ConvertTo-AvdDocxSafeText $genUtc))
                $w.WriteEndElement()
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # docProps/app.xml
            Write-DocxPart -Archive $zip -EntryPath 'docProps/app.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('Properties', $script:NsEp)
                $w.WriteElementString('Application', $script:NsEp, 'avd-current-state')
                if ($company) {
                    $w.WriteElementString('Company', $script:NsEp, (ConvertTo-AvdDocxSafeText $company))
                }
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # word/_rels/document.xml.rels
            Write-DocxPart -Archive $zip -EntryPath 'word/_rels/document.xml.rels' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('Relationships', $script:NsRel)
                $drels = New-Object 'System.Collections.Generic.List[hashtable]'
                $drels.Add(@{ Id = 'rId1'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles'; Target = 'styles.xml' })
                $drels.Add(@{ Id = 'rId2'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings'; Target = 'settings.xml' })
                $drels.Add(@{ Id = 'rId3'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/header'; Target = 'header1.xml' })
                $drels.Add(@{ Id = 'rId4'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer'; Target = 'footer1.xml' })
                foreach ($d in $diagrams) {
                    $drels.Add(@{ Id = $d.PngRelId; Type = $script:ImageRelType; Target = $d.PngTarget })
                    $drels.Add(@{ Id = $d.SvgRelId; Type = $script:ImageRelType; Target = $d.SvgTarget })
                }
                foreach ($r in $drels) {
                    $w.WriteStartElement('Relationship', $script:NsRel)
                    $w.WriteAttributeString('Id', $r.Id)
                    $w.WriteAttributeString('Type', $r.Type)
                    $w.WriteAttributeString('Target', $r.Target)
                    $w.WriteEndElement()
                }
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            foreach ($d in $diagrams) {
                Write-DocxBinaryPart -Archive $zip -EntryPath $d.PngEntry -Bytes $d.PngBytes -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed
                Write-DocxBinaryPart -Archive $zip -EntryPath $d.SvgEntry -Bytes $d.SvgBytes -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed
            }

            # word/styles.xml
            Write-DocxPart -Archive $zip -EntryPath 'word/styles.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('w', 'styles', $script:NsW)
                $w.WriteStartElement('w', 'docDefaults', $script:NsW)
                $w.WriteStartElement('w', 'rPrDefault', $script:NsW)
                $w.WriteStartElement('w', 'rPr', $script:NsW)
                $w.WriteStartElement('w', 'rFonts', $script:NsW)
                $w.WriteAttributeString('w', 'ascii', $script:NsW, 'Segoe UI')
                $w.WriteAttributeString('w', 'hAnsi', $script:NsW, 'Segoe UI')
                $w.WriteAttributeString('w', 'cs', $script:NsW, 'Segoe UI')
                $w.WriteEndElement()
                $w.WriteStartElement('w', 'sz', $script:NsW)
                $w.WriteAttributeString('w', 'val', $script:NsW, '20')
                $w.WriteEndElement()
                $w.WriteStartElement('w', 'szCs', $script:NsW)
                $w.WriteAttributeString('w', 'val', $script:NsW, '20')
                $w.WriteEndElement()
                $w.WriteEndElement()
                $w.WriteEndElement()
                $w.WriteEndElement()
                Write-DocxStyleDef -W $w -StyleId 'Heading1' -Name 'heading 1' -SizeHalfPt '34' -Color '0B7A6E' -Bold -OutlineLevel '0' -SpaceBefore 240 -SpaceAfter 100
                Write-DocxStyleDef -W $w -StyleId 'Heading2' -Name 'heading 2' -SizeHalfPt '28' -Color '0F1C1E' -Bold -OutlineLevel '1' -SpaceBefore 200 -SpaceAfter 80
                Write-DocxStyleDef -W $w -StyleId 'Heading3' -Name 'heading 3' -SizeHalfPt '23' -Color '0F1C1E' -Bold -OutlineLevel '2' -SpaceBefore 160 -SpaceAfter 60
                Write-DocxStyleDef -W $w -StyleId 'Heading4' -Name 'heading 4' -SizeHalfPt '21' -Color '4E5E62' -Bold -OutlineLevel '3' -SpaceBefore 120 -SpaceAfter 40
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # word/settings.xml
            Write-DocxPart -Archive $zip -EntryPath 'word/settings.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('w', 'settings', $script:NsW)
                $w.WriteStartElement('w', 'updateFields', $script:NsW)
                $w.WriteAttributeString('w', 'val', $script:NsW, 'true')
                $w.WriteEndElement()
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # word/header1.xml
            Write-DocxPart -Archive $zip -EntryPath 'word/header1.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('w', 'hdr', $script:NsW)
                Write-DocxParagraph -W $w -Text $headerLabel -SizeHalfPt '16' -Color '4E5E62' -SpaceAfter 40 -Align 'right'
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # word/footer1.xml
            Write-DocxPart -Archive $zip -EntryPath 'word/footer1.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('w', 'ftr', $script:NsW)
                $w.WriteStartElement('w', 'p', $script:NsW)
                $w.WriteStartElement('w', 'pPr', $script:NsW)
                $w.WriteStartElement('w', 'jc', $script:NsW)
                $w.WriteAttributeString('w', 'val', $script:NsW, 'center')
                $w.WriteEndElement()
                $w.WriteEndElement()
                Write-DocxRun -W $w -Text 'Private - avd-current-state As-Built | Page ' -SizeHalfPt '16' -Color '4E5E62'
                Write-DocxStaticField -W $w -FieldName 'PAGE'
                Write-DocxRun -W $w -Text ' of ' -SizeHalfPt '16' -Color '4E5E62'
                Write-DocxStaticField -W $w -FieldName 'NUMPAGES'
                $w.WriteEndElement()
                $w.WriteEndElement()
                $w.WriteEndDocument()
            }

            # word/document.xml
            Write-DocxPart -Archive $zip -EntryPath 'word/document.xml' -MaxPartBytes $MaxPartBytes -MaxUncompressedBytes $MaxUncompressedBytes -TotalBytesRef $totalUncompressed -WriterAction {
                param($w)
                $w.WriteStartDocument($true)
                $w.WriteStartElement('w', 'document', $script:NsW)
                $w.WriteAttributeString('xmlns', 'r', $null, $script:NsR)
                $w.WriteStartElement('w', 'body', $script:NsW)

                # Cover page
                Write-DocxParagraph -W $w -Text 'PRIVATE / UNREDACTED - NOT FOR PUBLIC OR AI SHARING' -Bold -SizeHalfPt '18' -Color '4D3A07' -Fill 'FFF6E0' -BorderLeftColor '8A5A00' -SpaceBefore 40 -SpaceAfter 200
                Write-DocxParagraph -W $w -Text 'avd-current-state | As-Built Documentation' -SizeHalfPt '20' -Color '0B7A6E' -Bold -SpaceBefore 400 -SpaceAfter 80
                Write-DocxParagraph -W $w -Text $title -Style 'Heading1' -SpaceBefore 40 -SpaceAfter 120
                if (-not (Get-Command -Name Get-AvdcsDisclaimer -ErrorAction SilentlyContinue)) {
                    Import-Module (Join-Path $PSScriptRoot 'AvdReport.psm1') -Global -ErrorAction Stop
                }
                $disclaimer = Get-AvdcsDisclaimer
                Write-DocxParagraph -W $w -Text $disclaimer.OneLine -Italic -SizeHalfPt '18' -Color '4E5E62' -SpaceAfter 280

                $coverRows = @(
                    ,@('Company', $(if ($company) { $company } else { 'Not specified' }))
                    ,@('Environment', $(if ($envName) { $envName } else { 'Not specified' }))
                    ,@('Author', $author)
                    ,@('Document Version', $docVersion)
                    ,@('Detail Level', "$(Get-DocxProp $cover 'detailLevel' 'Standard')")
                    ,@('Generated (UTC)', $genUtc)
                    ,@('Redacted', 'No (private environment details)')
                )
                Write-DocxTable -W $w -Columns @('Field', 'Value') -Rows $coverRows
                Write-DocxParagraph -W $w -Text 'For redacted external or AI sharing, use avd_current_state_facts.ps1 -StatusReport.' -SizeHalfPt '17' -Color '4E5E62' -SpaceBefore 120 -SpaceAfter 120

                # TOC page
                Write-DocxPageBreak -W $w
                Write-DocxParagraph -W $w -Text 'Table of Contents' -Style 'Heading2' -SpaceBefore 40 -SpaceAfter 80
                Write-DocxParagraph -W $w -Text 'Covers Headings 1-3 (Heading 4 excluded). If entries do not appear automatically on open, right-click below and select Update Field (or press F9).' -Italic -SizeHalfPt '17' -Color '4E5E62' -SpaceAfter 100
                $w.WriteStartElement('w', 'p', $script:NsW)
                $w.WriteStartElement('w', 'fldSimple', $script:NsW)
                $w.WriteAttributeString('w', 'instr', $script:NsW, 'TOC \o "1-3" \h \z \u')
                Write-DocxRun -W $w -Text 'Table of Contents placeholder - update field (F9) in Word or LibreOffice Writer.' -Italic -SizeHalfPt '18' -Color '4E5E62'
                $w.WriteEndElement()
                $w.WriteEndElement()
                Write-DocxPageBreak -W $w

                # Document sections
                $emitDiagIdx = 0
                foreach ($sec in @(Get-DocxProp $Document 'sections' @())) {
                    $secNum = Get-DocxProp $sec 'number' 0
                    $secTitle = "$(Get-DocxProp $sec 'title' 'Section')"
                    $headingText = if ($null -ne $secNum -and "$secNum" -ne '') { "$secNum. $secTitle" } else { $secTitle }
                    Write-DocxParagraph -W $w -Text $headingText -Style 'Heading2' -SpaceBefore 220 -SpaceAfter 80

                    foreach ($blk in @(Get-DocxProp $sec 'blocks' @())) {
                        $bType = "$(Get-DocxProp $blk 'type' 'paragraph')"
                        switch ($bType) {
                            'subheading' {
                                $lvl = [int](Get-DocxProp $blk 'level' 3)
                                $st = if ($lvl -ge 4) { 'Heading4' } else { 'Heading3' }
                                Write-DocxParagraph -W $w -Text "$(Get-DocxProp $blk 'text' '')" -Style $st -SpaceBefore 140 -SpaceAfter 50
                            }
                            'paragraph' {
                                Write-DocxParagraph -W $w -Text "$(Get-DocxProp $blk 'text' '')" -SizeHalfPt '19' -SpaceAfter 80
                            }
                            'callout' {
                                $sev = "$(Get-DocxProp $blk 'severity' 'info')"
                                $fill = if ($sev -eq 'warn') { 'FFF6E0' } elseif ($sev -eq 'bad') { 'FBE7E7' } else { 'E4EDFB' }
                                $bdr = if ($sev -eq 'warn') { '8A5A00' } elseif ($sev -eq 'bad') { 'B42323' } else { '2456A6' }
                                $col = if ($sev -eq 'warn') { '4D3A07' } elseif ($sev -eq 'bad') { 'B42323' } else { '0F1C1E' }
                                Write-DocxParagraph -W $w -Text "$(Get-DocxProp $blk 'text' '')" -SizeHalfPt '18' -Color $col -Fill $fill -BorderLeftColor $bdr -SpaceBefore 60 -SpaceAfter 100
                            }
                            'empty' {
                                Write-DocxParagraph -W $w -Text "$(Get-DocxProp $blk 'text' '')" -Italic -SizeHalfPt '18' -Color '4E5E62' -SpaceAfter 80
                            }
                            'bullets' {
                                foreach ($item in @(Get-DocxProp $blk 'items' @())) {
                                    Write-DocxParagraph -W $w -Text ("- " + "$item") -SizeHalfPt '18' -SpaceAfter 40
                                }
                            }
                            'table' {
                                $cols = @(Get-DocxProp $blk 'columns' @())
                                $rows = @(Get-DocxProp $blk 'rows' @())
                                $tTitle = "$(Get-DocxProp $blk 'title' '')"
                                if ($tTitle) {
                                    Write-DocxParagraph -W $w -Text $tTitle -Style 'Heading3' -SpaceBefore 140 -SpaceAfter 50
                                }
                                if ($rows.Count -gt 0 -and $cols.Count -gt 0) {
                                    Write-DocxTable -W $w -Columns $cols -Rows $rows
                                } else {
                                    $emptyNote = "$(Get-DocxProp $blk 'emptyText' 'No rows available.')"
                                    Write-DocxParagraph -W $w -Text $emptyNote -Italic -SizeHalfPt '18' -Color '4E5E62' -SpaceAfter 80
                                }
                                $truncNote = "$(Get-DocxProp $blk 'truncationNote' '')"
                                if ($truncNote) {
                                    Write-DocxParagraph -W $w -Text $truncNote -Italic -SizeHalfPt '16' -Color '4E5E62' -SpaceAfter 80
                                }
                            }
                            'diagram' {
                                $d = $diagrams[$emitDiagIdx]
                                $emitDiagIdx++
                                $safeDiagTitle = ConvertTo-AvdDocxSafeText -Text $d.Title
                                $w.WriteStartElement('w', 'p', $script:NsW)
                                $w.WriteStartElement('w', 'pPr', $script:NsW)
                                $w.WriteStartElement('w', 'spacing', $script:NsW)
                                $w.WriteAttributeString('w', 'before', $script:NsW, '120')
                                $w.WriteAttributeString('w', 'after', $script:NsW, '40')
                                $w.WriteEndElement()
                                $w.WriteStartElement('w', 'jc', $script:NsW)
                                $w.WriteAttributeString('w', 'val', $script:NsW, 'center')
                                $w.WriteEndElement()
                                $w.WriteEndElement() # w:pPr
                                $w.WriteStartElement('w', 'r', $script:NsW)
                                $w.WriteStartElement('w', 'drawing', $script:NsW)
                                $w.WriteStartElement('wp', 'inline', $script:NsWp)
                                $w.WriteAttributeString('distT', '0')
                                $w.WriteAttributeString('distB', '0')
                                $w.WriteAttributeString('distL', '0')
                                $w.WriteAttributeString('distR', '0')

                                $w.WriteStartElement('wp', 'extent', $script:NsWp)
                                $w.WriteAttributeString('cx', "$($d.Cx)")
                                $w.WriteAttributeString('cy', "$($d.Cy)")
                                $w.WriteEndElement()

                                $w.WriteStartElement('wp', 'effectExtent', $script:NsWp)
                                $w.WriteAttributeString('l', '0')
                                $w.WriteAttributeString('t', '0')
                                $w.WriteAttributeString('r', '0')
                                $w.WriteAttributeString('b', '0')
                                $w.WriteEndElement()

                                $w.WriteStartElement('wp', 'docPr', $script:NsWp)
                                $w.WriteAttributeString('id', "$($d.DocPrId)")
                                $w.WriteAttributeString('name', "Diagram $($d.Index)")
                                $w.WriteAttributeString('descr', $safeDiagTitle)
                                $w.WriteEndElement()

                                $w.WriteStartElement('wp', 'cNvGraphicFramePr', $script:NsWp)
                                $w.WriteStartElement('a', 'graphicFrameLocks', $script:NsA)
                                $w.WriteAttributeString('noChangeAspect', '1')
                                $w.WriteEndElement()
                                $w.WriteEndElement()

                                $w.WriteStartElement('a', 'graphic', $script:NsA)
                                $w.WriteStartElement('a', 'graphicData', $script:NsA)
                                $w.WriteAttributeString('uri', $script:PicGraphicUri)
                                $w.WriteStartElement('pic', 'pic', $script:NsPic)

                                $w.WriteStartElement('pic', 'nvPicPr', $script:NsPic)
                                $w.WriteStartElement('pic', 'cNvPr', $script:NsPic)
                                $w.WriteAttributeString('id', "$($d.CNvPrId)")
                                $w.WriteAttributeString('name', "diagram-$($d.Index).svg")
                                $w.WriteEndElement()
                                $w.WriteStartElement('pic', 'cNvPicPr', $script:NsPic)
                                $w.WriteEndElement()
                                $w.WriteEndElement() # pic:nvPicPr

                                $w.WriteStartElement('pic', 'blipFill', $script:NsPic)
                                $w.WriteStartElement('a', 'blip', $script:NsA)
                                $w.WriteAttributeString('r', 'embed', $script:NsR, $d.PngRelId)
                                $w.WriteStartElement('a', 'extLst', $script:NsA)
                                $w.WriteStartElement('a', 'ext', $script:NsA)
                                $w.WriteAttributeString('uri', $script:AsvgExtUri)
                                $w.WriteStartElement('asvg', 'svgBlip', $script:NsAsvg)
                                $w.WriteAttributeString('r', 'embed', $script:NsR, $d.SvgRelId)
                                $w.WriteEndElement()
                                $w.WriteEndElement()
                                $w.WriteEndElement()
                                $w.WriteEndElement() # a:blip
                                $w.WriteStartElement('a', 'stretch', $script:NsA)
                                $w.WriteStartElement('a', 'fillRect', $script:NsA)
                                $w.WriteEndElement()
                                $w.WriteEndElement() # a:stretch
                                $w.WriteEndElement() # pic:blipFill

                                $w.WriteStartElement('pic', 'spPr', $script:NsPic)
                                $w.WriteStartElement('a', 'xfrm', $script:NsA)
                                $w.WriteStartElement('a', 'off', $script:NsA)
                                $w.WriteAttributeString('x', '0')
                                $w.WriteAttributeString('y', '0')
                                $w.WriteEndElement()
                                $w.WriteStartElement('a', 'ext', $script:NsA)
                                $w.WriteAttributeString('cx', "$($d.Cx)")
                                $w.WriteAttributeString('cy', "$($d.Cy)")
                                $w.WriteEndElement()
                                $w.WriteEndElement() # a:xfrm
                                $w.WriteStartElement('a', 'prstGeom', $script:NsA)
                                $w.WriteAttributeString('prst', 'rect')
                                $w.WriteStartElement('a', 'avLst', $script:NsA)
                                $w.WriteEndElement()
                                $w.WriteEndElement() # a:prstGeom
                                $w.WriteEndElement() # pic:spPr

                                $w.WriteEndElement() # pic:pic
                                $w.WriteEndElement() # a:graphicData
                                $w.WriteEndElement() # a:graphic
                                $w.WriteEndElement() # wp:inline
                                $w.WriteEndElement() # w:drawing
                                $w.WriteEndElement() # w:r
                                $w.WriteEndElement() # w:p

                                $capText = if ([string]::IsNullOrWhiteSpace($d.Caption)) {
                                    "Figure $($d.Index): $($d.Title)"
                                } else {
                                    "Figure $($d.Index): $($d.Title) - $($d.Caption)"
                                }
                                Write-DocxParagraph -W $w -Text $capText -Italic -SizeHalfPt '16' -Color '4E5E62' -SpaceBefore 20 -SpaceAfter 120 -Align 'center'
                            }
                            'diagramNote' {
                                Write-DocxParagraph -W $w -Text "$(Get-DocxProp $blk 'text' '')" -Italic -SizeHalfPt '17' -Color '4E5E62' -Fill 'EDF1F1' -BorderLeftColor '0B7A6E' -SpaceBefore 60 -SpaceAfter 100
                            }
                        }
                    }
                }

                # Final trailer
                Write-DocxParagraph -W $w -Text 'Report Complete' -Bold -SizeHalfPt '20' -Color '0F1C1E' -SpaceBefore 200 -SpaceAfter 60 -Align 'center'

                # Section properties (MUST be last child of w:body)
                $w.WriteStartElement('w', 'sectPr', $script:NsW)
                $w.WriteStartElement('w', 'headerReference', $script:NsW)
                $w.WriteAttributeString('w', 'type', $script:NsW, 'default')
                $w.WriteAttributeString('r', 'id', $script:NsR, 'rId3')
                $w.WriteEndElement()
                $w.WriteStartElement('w', 'footerReference', $script:NsW)
                $w.WriteAttributeString('w', 'type', $script:NsW, 'default')
                $w.WriteAttributeString('r', 'id', $script:NsR, 'rId4')
                $w.WriteEndElement()
                $w.WriteStartElement('w', 'pgSz', $script:NsW)
                $w.WriteAttributeString('w', 'w', $script:NsW, '12240')
                $w.WriteAttributeString('w', 'h', $script:NsW, '15840')
                $w.WriteEndElement()
                $w.WriteStartElement('w', 'pgMar', $script:NsW)
                $w.WriteAttributeString('w', 'top', $script:NsW, '1080')
                $w.WriteAttributeString('w', 'right', $script:NsW, '1080')
                $w.WriteAttributeString('w', 'bottom', $script:NsW, '1080')
                $w.WriteAttributeString('w', 'left', $script:NsW, '1080')
                $w.WriteAttributeString('w', 'header', $script:NsW, '540')
                $w.WriteAttributeString('w', 'footer', $script:NsW, '540')
                $w.WriteAttributeString('w', 'gutter', $script:NsW, '0')
                $w.WriteEndElement()
                $w.WriteEndElement() # w:sectPr

                $w.WriteEndElement() # w:body
                $w.WriteEndElement() # w:document
                $w.WriteEndDocument()
            }
        } finally {
            $zip.Dispose()
        }

        if ($outMs.Length -gt $MaxCompressedBytes) {
            throw "DOCX compressed package exceeded ceiling ($($outMs.Length) > $MaxCompressedBytes bytes)."
        }
        $bytes = $outMs.ToArray()
        $parent = Split-Path -Parent $Path
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            [void][System.IO.Directory]::CreateDirectory($parent)
        }
        [System.IO.File]::WriteAllBytes($Path, $bytes)
        return @{
            Path              = $Path
            CompressedBytes   = [long]$bytes.Length
            UncompressedBytes = [long]$totalUncompressed[0]
        }
    } finally {
        $outMs.Dispose()
    }
}

function Test-SafeArchiveEntryName {
    param([Parameter(Mandatory = $true)][string]$RawName)
    if ([string]::IsNullOrEmpty($RawName)) { throw 'Archive contains an empty entry name.' }
    if ($RawName.IndexOf([char]0) -ge 0) { throw "Archive entry contains NUL byte: $RawName" }
    if ($RawName.Contains('\')) { throw "Archive entry contains forbidden backslash: $RawName" }
    if ($RawName.Contains('%')) { throw "Archive entry contains forbidden percent-encoding: $RawName" }
    if ($RawName.Contains(':')) { throw "Archive entry contains forbidden colon (drive/ADS): $RawName" }
    if ($RawName.StartsWith('/')) { throw "Archive entry uses absolute leading slash: $RawName" }
    foreach ($seg in $RawName.Split('/')) {
        if ($seg -eq '..' -or $seg -eq '.') { throw "Archive entry contains traversal segment: $RawName" }
        if ($seg -eq '') { continue }
        $base = $seg.Split('.')[0].TrimEnd(' ').ToUpperInvariant()
        if ($script:DocxReservedNames -contains $base) {
            throw "Archive entry uses reserved Windows device name: $RawName"
        }
    }
    return $RawName
}

function Get-DocxElementChildName {
    param([System.Xml.XmlNode]$Node)
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($c in $Node.ChildNodes) {
        if ($c.NodeType -eq [System.Xml.XmlNodeType]::Element) {
            $list.Add($c.LocalName)
        }
    }
    return $list.ToArray()
}

function Test-DocxChildOrder {
    param(
        [string]$PartName,
        [System.Xml.XmlDocument]$XmlDoc
    )
    $errors = New-Object System.Collections.Generic.List[string]
    if ($PartName -eq 'word/document.xml') {
        $body = $XmlDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'body' } | Select-Object -First 1
        if (-not $body) { $errors.Add('Missing w:body'); return $errors.ToArray() }
        $children = @($body.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
        if ($children.Count -eq 0 -or $children[$children.Count - 1].LocalName -ne 'sectPr') {
            $errors.Add('w:sectPr must be the last child of w:body')
        }
        $sectPr = $children[$children.Count - 1]
        if ($sectPr -and $sectPr.LocalName -eq 'sectPr') {
            $sNames = @($sectPr.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element } | ForEach-Object { $_.LocalName })
            if ($sNames -notcontains 'headerReference' -or $sNames -notcontains 'footerReference') {
                $errors.Add('w:sectPr missing headerReference or footerReference')
            }
        }
        $nsMgr = New-Object System.Xml.XmlNamespaceManager ($XmlDoc.NameTable)
        $nsMgr.AddNamespace('w', $script:NsW)
        $nsMgr.AddNamespace('wp', $script:NsWp)
        $nsMgr.AddNamespace('a', $script:NsA)
        $nsMgr.AddNamespace('pic', $script:NsPic)
        $nsMgr.AddNamespace('asvg', $script:NsAsvg)
        foreach ($tbl in @($XmlDoc.SelectNodes('//w:tbl', $nsMgr))) {
            $tKids = @($tbl.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element } | ForEach-Object { $_.LocalName })
            if ($tKids.Count -lt 3 -or $tKids[0] -ne 'tblPr' -or $tKids[1] -ne 'tblGrid') {
                $errors.Add('w:tbl must start with w:tblPr then w:tblGrid')
            }
            $grid = $tbl.SelectSingleNode('w:tblGrid', $nsMgr)
            $tblW = $tbl.SelectSingleNode('w:tblPr/w:tblW', $nsMgr)
            if (-not $tblW) { $errors.Add('w:tblPr missing w:tblW') }
            if (-not $grid -or @($grid.SelectNodes('w:gridCol', $nsMgr)).Count -eq 0) { $errors.Add('w:tblGrid missing w:gridCol') }
        }
        foreach ($tc in @($XmlDoc.SelectNodes('//w:tc', $nsMgr))) {
            $cKids = @($tc.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
            if ($cKids.Count -eq 0 -or $cKids[$cKids.Count - 1].LocalName -ne 'p') {
                $errors.Add('w:tc must terminate with w:p')
            }
            if ($cKids.Count -gt 0 -and $cKids[0].LocalName -eq 'tcPr' -and $cKids.Count -lt 2) {
                $errors.Add('w:tc with w:tcPr must contain w:p')
            }
        }

        # DrawingML child-order & unique positive id checks
        $seenDocPrIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
        $seenCNvPrIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

        foreach ($inline in @($XmlDoc.SelectNodes('//wp:inline', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $inline)
            $expected = @('extent', 'effectExtent', 'docPr', 'cNvGraphicFramePr', 'graphic')
            if ($kids.Count -ne $expected.Count -or ($kids -join ',') -cne ($expected -join ',')) {
                $errors.Add("wp:inline child sequence invalid: [$($kids -join ', ')] (expected [$($expected -join ', ')])")
            }
        }
        foreach ($docPr in @($XmlDoc.SelectNodes('//wp:docPr', $nsMgr))) {
            $idVal = $docPr.GetAttribute('id')
            [uint32]$parsed = 0
            if ($idVal -cnotmatch '^[1-9]\d*$' -or -not [uint32]::TryParse($idVal, [ref]$parsed) -or $parsed -eq 0) {
                $errors.Add("wp:docPr/@id must be a positive integer (found '$idVal').")
            } elseif (-not $seenDocPrIds.Add($idVal)) {
                $errors.Add("Duplicate wp:docPr/@id '$idVal'.")
            }
        }
        foreach ($ag in @($XmlDoc.SelectNodes('//a:graphic', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $ag)
            if ($kids.Count -ne 1 -or $kids[0] -cne 'graphicData') {
                $errors.Add("a:graphic must contain only a:graphicData (found [$($kids -join ', ')])")
            }
        }
        foreach ($gd in @($XmlDoc.SelectNodes('//a:graphicData', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $gd)
            if ($kids.Count -ne 1 -or $kids[0] -cne 'pic') {
                $errors.Add("a:graphicData must contain only pic:pic (found [$($kids -join ', ')])")
            }
            if ($gd.GetAttribute('uri') -cne $script:PicGraphicUri) {
                $errors.Add("a:graphicData/@uri must be '$($script:PicGraphicUri)'.")
            }
        }
        foreach ($pic in @($XmlDoc.SelectNodes('//pic:pic', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $pic)
            $expected = @('nvPicPr', 'blipFill', 'spPr')
            if ($kids.Count -ne $expected.Count -or ($kids -join ',') -cne ($expected -join ',')) {
                $errors.Add("pic:pic child sequence invalid: [$($kids -join ', ')] (expected [$($expected -join ', ')])")
            }
        }
        foreach ($nv in @($XmlDoc.SelectNodes('//pic:nvPicPr', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $nv)
            $expected = @('cNvPr', 'cNvPicPr')
            if ($kids.Count -ne $expected.Count -or ($kids -join ',') -cne ($expected -join ',')) {
                $errors.Add("pic:nvPicPr child sequence invalid: [$($kids -join ', ')] (expected [$($expected -join ', ')])")
            }
        }
        foreach ($cnv in @($XmlDoc.SelectNodes('//pic:cNvPr', $nsMgr))) {
            $idVal = $cnv.GetAttribute('id')
            [uint32]$parsed = 0
            if ($idVal -cnotmatch '^[1-9]\d*$' -or -not [uint32]::TryParse($idVal, [ref]$parsed) -or $parsed -eq 0) {
                $errors.Add("pic:cNvPr/@id must be a positive integer (found '$idVal').")
            } elseif (-not $seenCNvPrIds.Add($idVal)) {
                $errors.Add("Duplicate pic:cNvPr/@id '$idVal'.")
            }
        }
        foreach ($bf in @($XmlDoc.SelectNodes('//pic:blipFill', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $bf)
            $validBf = ($kids.Count -eq 2 -and $kids[0] -ceq 'blip' -and $kids[1] -ceq 'stretch') -or ($kids.Count -eq 3 -and $kids[0] -ceq 'blip' -and $kids[1] -ceq 'srcRect' -and $kids[2] -ceq 'stretch')
            if (-not $validBf) {
                $errors.Add("pic:blipFill child sequence invalid: [$($kids -join ', ')]")
            }
        }
        foreach ($bl in @($XmlDoc.SelectNodes('//a:blip', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $bl)
            if ($kids.Count -gt 0) {
                $extIdx = [Array]::IndexOf($kids, 'extLst')
                if ($extIdx -ge 0 -and $extIdx -ne ($kids.Count - 1)) {
                    $errors.Add("a:blip extLst must be the last child (found [$($kids -join ', ')])")
                }
            }
        }
        foreach ($sp in @($XmlDoc.SelectNodes('//pic:spPr', $nsMgr))) {
            $kids = @(Get-DocxElementChildName -Node $sp)
            $idxXfrm = [Array]::IndexOf($kids, 'xfrm')
            $idxGeom = [Array]::IndexOf($kids, 'prstGeom')
            if ($idxXfrm -lt 0 -or $idxGeom -lt 0 -or $idxXfrm -gt $idxGeom) {
                $errors.Add("pic:spPr must contain a:xfrm before a:prstGeom (found [$($kids -join ', ')])")
            }
        }
    }
    return $errors.ToArray()
}

function Get-DocxXmlPartText {
    param(
        [byte[]]$Bytes,
        [long]$MaxPartBytes,
        [string]$EntryName,
        [object]$Errors = $null,
        [object]$FieldInstructions = $null
    )
    $ms = New-Object System.IO.MemoryStream (,$Bytes)
    try {
        $settings = New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver = $null
        $settings.MaxCharactersFromEntities = 1024
        $settings.MaxCharactersInDocument = $MaxPartBytes
        $textSb = New-Object System.Text.StringBuilder
        $attrSb = New-Object System.Text.StringBuilder
        $reader = [System.Xml.XmlReader]::Create($ms, $settings)
        try {
            while ($reader.Read()) {
                switch ($reader.NodeType) {
                    ([System.Xml.XmlNodeType]::Text) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::CDATA) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::SignificantWhitespace) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::Element) {
                        $ln = $reader.LocalName
                        if ($reader.HasAttributes) {
                            while ($reader.MoveToNextAttribute()) {
                                if ($null -ne $Errors -and $reader.LocalName -eq 'TargetMode' -and $reader.Value -ieq 'External') {
                                    $Errors.Add("Forbidden TargetMode=External relationship in $EntryName")
                                }
                                if ($null -ne $FieldInstructions -and $ln -eq 'fldSimple' -and $reader.LocalName -eq 'instr') {
                                    $FieldInstructions.Add($reader.Value)
                                }
                                [void]$attrSb.Append(' ')
                                [void]$attrSb.Append($reader.Value)
                            }
                            [void]$reader.MoveToElement()
                        }
                    }
                }
            }
        } finally {
            $reader.Dispose()
        }
        return ($textSb.ToString() + "`n" + $attrSb.ToString())
    } finally {
        $ms.Dispose()
    }
}

function Test-AvdDocxPackage {
    <#
    .SYNOPSIS
        Validates an OOXML .docx archive structurally (including DrawingML media, PNG chunks/CRCs,
        SVG allowlists, ZIP entry limits/safety, and relationship integrity) and extracts
        concatenated plain text and attribute values per XML/SVG part for split-tag secret scanning.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [long]$MaxCompressedBytes = 52428800,
        [long]$MaxUncompressedBytes = 157286400,
        [long]$MaxPartBytes = 52428800
    )
    $errors = New-Object System.Collections.Generic.List[string]
    $partTexts = [ordered]@{}
    $fieldInstructions = New-Object System.Collections.Generic.List[string]
    $fi = New-Object System.IO.FileInfo ($Path)
    if (-not $fi.Exists) {
        return @{ Valid = $false; Errors = @('DOCX file does not exist'); PartTexts = $partTexts; FieldInstructions = @() }
    }
    if ($fi.Length -gt $MaxCompressedBytes) {
        $errors.Add("Compressed DOCX size $($fi.Length) exceeds ceiling $MaxCompressedBytes")
    }

    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Read)
        try {
            if ($zip.Entries.Count -gt $script:MaxDocxEntries) {
                $errors.Add("DOCX archive entry count ($($zip.Entries.Count)) exceeds limit ($($script:MaxDocxEntries)).")
            }

            $seenEntries = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            $entryMap = @{}
            $mediaPngEntries = New-Object 'System.Collections.Generic.List[string]'
            $mediaSvgEntries = New-Object 'System.Collections.Generic.List[string]'
            $totalBytes = [long]0
            $xmlDocs = @{}

            foreach ($entry in $zip.Entries) {
                $rawName = $entry.FullName
                $posixMode = ($entry.ExternalAttributes -shr 16) -band 0xF000
                if ($posixMode -eq 0xA000) {
                    $errors.Add("Archive contains forbidden POSIX symlink entry: $rawName")
                }

                $safeName = $null
                try {
                    $safeName = Test-SafeArchiveEntryName -RawName $rawName
                } catch {
                    $errors.Add($_.Exception.Message)
                    $safeName = ($rawName -replace '\\', '/')
                }

                if (-not $seenEntries.Add($safeName)) {
                    $errors.Add("Duplicate ZIP entry (case-insensitive collision): $safeName")
                }

                $name = $safeName
                if ($name -match '(?i)vbaProject\.bin|activeX|oleObject|embeddings/') {
                    $errors.Add("Forbidden macro/OLE/embedded part: $name")
                }
                if ($entry.LastWriteTime.DateTime -ne $script:FixedTs.DateTime) {
                    $errors.Add("Non-pinned ZIP timestamp on $name")
                }
                $entryMap[$name] = $entry

                $es = $entry.Open()
                $ms = New-Object System.IO.MemoryStream
                try {
                    $buf = New-Object byte[] 65536
                    $partLen = [long]0
                    while (($read = $es.Read($buf, 0, $buf.Length)) -gt 0) {
                        $partLen += $read
                        $totalBytes += $read
                        if ($partLen -gt $MaxPartBytes) {
                            $errors.Add("Part $name exceeded single-part ceiling $MaxPartBytes")
                            break
                        }
                        if ($totalBytes -gt $MaxUncompressedBytes) {
                            $errors.Add("Aggregate uncompressed bytes exceeded ceiling $MaxUncompressedBytes")
                            break
                        }
                        $ms.Write($buf, 0, $read)
                    }
                    $entryBytes = $ms.ToArray()

                    if ($name -match '(?i)^word/media/') {
                        if ($name -notmatch '(?i)^word/media/[^/]+\.(png|svg)$') {
                            $errors.Add("Disallowed media entry extension or path: $name")
                        } elseif ($name -imatch '\.svg$') {
                            $mediaSvgEntries.Add($name)
                            try {
                                $partTexts[$name] = Get-DocxXmlPartText -Bytes $entryBytes -MaxPartBytes $MaxPartBytes -EntryName $name -Errors $null -FieldInstructions $null
                            } catch {
                                $errors.Add("Media SVG '$name' failed XML text extraction: $($_.Exception.Message)")
                            }
                            try {
                                $null = Test-AvdAsBuiltSvgBytes -Bytes $entryBytes -Name $name
                            } catch {
                                $errors.Add("Media SVG '$name' failed validation: $($_.Exception.Message)")
                            }
                        } elseif ($name -imatch '\.png$') {
                            $mediaPngEntries.Add($name)
                            $pngCheck = Test-AvdDocxPng -Bytes $entryBytes
                            if (-not $pngCheck.Valid) {
                                foreach ($pe in $pngCheck.Errors) {
                                    $errors.Add("Media PNG '$name': $pe")
                                }
                            }
                        }
                    } elseif ($name -match '\.(xml|rels)$') {
                        $partTexts[$name] = Get-DocxXmlPartText -Bytes $entryBytes -MaxPartBytes $MaxPartBytes -EntryName $name -Errors $errors -FieldInstructions $fieldInstructions

                        # Re-parse into XmlDocument with safe reader for structural checks
                        $settings = New-Object System.Xml.XmlReaderSettings
                        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
                        $settings.XmlResolver = $null
                        $settings.MaxCharactersFromEntities = 1024
                        $settings.MaxCharactersInDocument = $MaxPartBytes
                        $ms.Position = 0
                        $r2 = [System.Xml.XmlReader]::Create($ms, $settings)
                        try {
                            $xd = New-Object System.Xml.XmlDocument
                            $xd.XmlResolver = $null
                            $xd.Load($r2)
                            $xmlDocs[$name] = $xd
                        } finally {
                            $r2.Dispose()
                        }
                    }
                } finally {
                    $ms.Dispose()
                    $es.Dispose()
                }
            }

            foreach ($req in $script:RequiredParts) {
                if (-not $entryMap.ContainsKey($req)) {
                    $errors.Add("Missing required OPC part: $req")
                }
            }

            # Verify [Content_Types].xml Overrides and media Defaults
            if ($xmlDocs.ContainsKey('[Content_Types].xml')) {
                $ctDoc = $xmlDocs['[Content_Types].xml']
                foreach ($node in @($ctDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'Override' })) {
                    $pn = $node.GetAttribute('PartName').TrimStart('/')
                    if (-not $entryMap.ContainsKey($pn)) {
                        $errors.Add("Content_Types Override references missing part: $pn")
                    }
                }
                $defaultTypes = @{}
                foreach ($dnode in @($ctDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'Default' })) {
                    $ext = $dnode.GetAttribute('Extension').ToLowerInvariant()
                    $ct = $dnode.GetAttribute('ContentType')
                    if ($ext) { $defaultTypes[$ext] = $ct }
                }
                if ($mediaPngEntries.Count -gt 0 -and $defaultTypes['png'] -cne 'image/png') {
                    $errors.Add("Content_Types missing Default entry for png -> image/png.")
                }
                if ($mediaSvgEntries.Count -gt 0 -and $defaultTypes['svg'] -cne 'image/svg+xml') {
                    $errors.Add("Content_Types missing Default entry for svg -> image/svg+xml.")
                }
            }

            # Verify word/_rels/document.xml.rels Targets and image relationships
            if ($xmlDocs.ContainsKey('word/_rels/document.xml.rels')) {
                $relDoc = $xmlDocs['word/_rels/document.xml.rels']
                $rIds = @{}
                $imageRelTargets = @{}
                $referencedMediaEntries = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

                foreach ($node in @($relDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'Relationship' })) {
                    $id = $node.GetAttribute('Id')
                    $relType = $node.GetAttribute('Type')
                    $target = $node.GetAttribute('Target')
                    $tMode = $node.GetAttribute('TargetMode')
                    $rIds[$id] = @{ Type = $relType; Target = $target; TargetMode = $tMode }

                    $resolved = "word/$target" -replace '//', '/'
                    if (-not $entryMap.ContainsKey($resolved)) {
                        $errors.Add("document.xml.rels target missing: $resolved ($id)")
                    }
                    if ($relType -ceq $script:ImageRelType -or $target -match '(?i)(^|/)media/') {
                        if ($relType -cne $script:ImageRelType) {
                            $errors.Add("Image relationship '$id' uses non-exact Type '$relType'.")
                        }
                        if ($tMode -ieq 'External') {
                            $errors.Add("Image relationship '$id' cannot use TargetMode=External.")
                        }
                        if ($target -cnotmatch '^media/[A-Za-z0-9_.-]+\.(png|svg|PNG|SVG)$') {
                            $errors.Add("Image relationship '$id' target '$target' violates strict media/<file>.(png|svg) rule.")
                        } else {
                            $imageRelTargets[$id] = $target
                            [void]$referencedMediaEntries.Add("word/$target")
                        }
                    }
                }

                foreach ($mEntry in @(@($mediaPngEntries) + @($mediaSvgEntries))) {
                    if (-not $referencedMediaEntries.Contains($mEntry)) {
                        $errors.Add("Orphan media part not referenced by document.xml.rels: $mEntry")
                    }
                }

                if ($xmlDocs.ContainsKey('word/document.xml')) {
                    $doc = $xmlDocs['word/document.xml']
                    $nsMgr = New-Object System.Xml.XmlNamespaceManager ($doc.NameTable)
                    $nsMgr.AddNamespace('w', $script:NsW)
                    $nsMgr.AddNamespace('r', $script:NsR)
                    $nsMgr.AddNamespace('a', $script:NsA)
                    $nsMgr.AddNamespace('asvg', $script:NsAsvg)
                    foreach ($ref in @($doc.SelectNodes('//w:headerReference|//w:footerReference', $nsMgr))) {
                        $rid = $ref.GetAttribute('id', $script:NsR)
                        if (-not $rIds.ContainsKey($rid)) {
                            $errors.Add("Unresolved header/footer rId: $rid")
                        }
                    }

                    $usedImageRels = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
                    foreach ($blip in @($doc.SelectNodes('//a:blip', $nsMgr))) {
                        if ($blip.HasAttribute('link', $script:NsR) -or @($blip.Attributes | Where-Object { $_.LocalName -eq 'link' }).Count -gt 0) {
                            $errors.Add('Disallowed r:link attribute on a:blip.')
                        }
                        $embedId = $blip.GetAttribute('embed', $script:NsR)
                        if ([string]::IsNullOrWhiteSpace($embedId)) {
                            $errors.Add('a:blip missing required r:embed attribute.')
                        } elseif (-not $rIds.ContainsKey($embedId)) {
                            $errors.Add("Broken a:blip r:embed '$embedId' not found in document.xml.rels.")
                        } else {
                            $rel = $rIds[$embedId]
                            if ($rel.Type -cne $script:ImageRelType) {
                                $errors.Add("a:blip r:embed '$embedId' does not reference an image relationship.")
                            } elseif ($rel.Target -inotmatch '\.png$') {
                                $errors.Add("a:blip r:embed '$embedId' must target a .png part (got '$($rel.Target)').")
                            }
                            [void]$usedImageRels.Add($embedId)
                        }
                    }
                    foreach ($sblip in @($doc.SelectNodes('//asvg:svgBlip', $nsMgr))) {
                        if ($sblip.HasAttribute('link', $script:NsR) -or @($sblip.Attributes | Where-Object { $_.LocalName -eq 'link' }).Count -gt 0) {
                            $errors.Add('Disallowed r:link attribute on asvg:svgBlip.')
                        }
                        $embedId = $sblip.GetAttribute('embed', $script:NsR)
                        if ([string]::IsNullOrWhiteSpace($embedId)) {
                            $errors.Add('asvg:svgBlip missing required r:embed attribute.')
                        } elseif (-not $rIds.ContainsKey($embedId)) {
                            $errors.Add("Broken asvg:svgBlip r:embed '$embedId' not found in document.xml.rels.")
                        } else {
                            $rel = $rIds[$embedId]
                            if ($rel.Type -cne $script:ImageRelType) {
                                $errors.Add("asvg:svgBlip r:embed '$embedId' does not reference an image relationship.")
                            } elseif ($rel.Target -inotmatch '\.svg$') {
                                $errors.Add("asvg:svgBlip r:embed '$embedId' must target a .svg part (got '$($rel.Target)').")
                            }
                            [void]$usedImageRels.Add($embedId)
                        }
                    }
                    foreach ($imgRelId in $imageRelTargets.Keys) {
                        if (-not $usedImageRels.Contains($imgRelId)) {
                            $errors.Add("Orphan image relationship '$imgRelId' not embedded in document.xml.")
                        }
                    }
                }
            }

            # Check w:instrText across all word/*.xml parts
            foreach ($k in @($xmlDocs.Keys | Where-Object { $_ -like 'word/*.xml' })) {
                $xd = $xmlDocs[$k]
                $nsMgr = New-Object System.Xml.XmlNamespaceManager ($xd.NameTable)
                $nsMgr.AddNamespace('w', $script:NsW)
                foreach ($it in @($xd.SelectNodes('//w:instrText', $nsMgr))) {
                    $fieldInstructions.Add($it.InnerText)
                }
                foreach ($ordErr in @(Test-DocxChildOrder -PartName $k -XmlDoc $xd)) {
                    $errors.Add("$k`: $ordErr")
                }
            }

            # Strict field-instruction allowlist
            foreach ($instr in $fieldInstructions) {
                $trimmed = "$instr".Trim()
                if ($trimmed -notin $script:AllowedFieldInstr) {
                    $errors.Add("Disallowed OOXML field instruction detected.")
                }
            }
        } finally {
            $zip.Dispose()
        }
    } catch {
        $errors.Add("DOCX validation exception: $($_.Exception.Message)")
    } finally {
        $fs.Dispose()
    }

    return @{
        Valid             = ($errors.Count -eq 0)
        Errors            = $errors.ToArray()
        PartTexts         = $partTexts
        FieldInstructions = $fieldInstructions.ToArray()
    }
}

Export-ModuleMember -Function ConvertTo-AvdDocxSafeText, Write-DocxBinaryPart, New-AvdDocxFallbackPng, Test-AvdDocxPng, Export-AvdAsBuiltDocx, Test-AvdDocxPackage
