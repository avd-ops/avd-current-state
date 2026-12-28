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
        Streams all OPC XML parts via XmlWriter into a ZipArchive with pinned UTC entry timestamps
        (2020-01-01T00:00:00Z). Enforces XML 1.0 character allowlist, zero external relationships,
        zero macros/OLE/DDE, static literal TOC/PAGE/NUMPAGES field instructions only, and split
        binary byte ceilings (compressed, aggregate uncompressed, and single-part).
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
                $drels = @(
                    @{ Id = 'rId1'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles'; Target = 'styles.xml' }
                    @{ Id = 'rId2'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings'; Target = 'settings.xml' }
                    @{ Id = 'rId3'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/header'; Target = 'header1.xml' }
                    @{ Id = 'rId4'; Type = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer'; Target = 'footer1.xml' }
                )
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
    }
    return $errors.ToArray()
}

function Test-AvdDocxPackage {
    <#
    .SYNOPSIS
        Validates an OOXML .docx archive structurally and extracts concatenated plain text and
        attribute values per XML part for split-tag secret scanning.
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
            $entryMap = @{}
            $totalBytes = [long]0
            $xmlDocs = @{}

            foreach ($entry in $zip.Entries) {
                $name = $entry.FullName -replace '\\', '/'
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
                    if ($name -match '\.(xml|rels)$') {
                        $ms.Position = 0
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
                                    ([System.Xml.XmlNodeType]::Element) {
                                        $ln = $reader.LocalName
                                        if ($reader.HasAttributes) {
                                            while ($reader.MoveToNextAttribute()) {
                                                if ($reader.LocalName -eq 'TargetMode' -and $reader.Value -ieq 'External') {
                                                    $errors.Add("Forbidden TargetMode=External relationship in $name")
                                                }
                                                if ($ln -eq 'fldSimple' -and $reader.LocalName -eq 'instr') {
                                                    $fieldInstructions.Add($reader.Value)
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
                        # Keep element text contiguous (so split-tag <w:r><w:t xml:space="preserve"> secrets stay intact)
                        # and append attribute values on a separate line so both are scanned.
                        $partTexts[$name] = $textSb.ToString() + "`n" + $attrSb.ToString()

                        # Re-parse into XmlDocument with safe reader for structural checks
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

            # Verify [Content_Types].xml Overrides resolve to actual parts
            if ($xmlDocs.ContainsKey('[Content_Types].xml')) {
                $ctDoc = $xmlDocs['[Content_Types].xml']
                foreach ($node in @($ctDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'Override' })) {
                    $pn = $node.GetAttribute('PartName').TrimStart('/')
                    if (-not $entryMap.ContainsKey($pn)) {
                        $errors.Add("Content_Types Override references missing part: $pn")
                    }
                }
            }

            # Verify word/_rels/document.xml.rels Targets resolve and rId3/rId4 exist
            if ($xmlDocs.ContainsKey('word/_rels/document.xml.rels')) {
                $relDoc = $xmlDocs['word/_rels/document.xml.rels']
                $rIds = @{}
                foreach ($node in @($relDoc.DocumentElement.ChildNodes | Where-Object { $_.LocalName -eq 'Relationship' })) {
                    $id = $node.GetAttribute('Id')
                    $target = $node.GetAttribute('Target')
                    $rIds[$id] = $target
                    $resolved = "word/$target" -replace '//', '/'
                    if (-not $entryMap.ContainsKey($resolved)) {
                        $errors.Add("document.xml.rels target missing: $resolved ($id)")
                    }
                }
                if ($xmlDocs.ContainsKey('word/document.xml')) {
                    $doc = $xmlDocs['word/document.xml']
                    $nsMgr = New-Object System.Xml.XmlNamespaceManager ($doc.NameTable)
                    $nsMgr.AddNamespace('w', $script:NsW)
                    $nsMgr.AddNamespace('r', $script:NsR)
                    foreach ($ref in @($doc.SelectNodes('//w:headerReference|//w:footerReference', $nsMgr))) {
                        $rid = $ref.GetAttribute('id', $script:NsR)
                        if (-not $rIds.ContainsKey($rid)) {
                            $errors.Add("Unresolved header/footer rId: $rid")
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

Export-ModuleMember -Function ConvertTo-AvdDocxSafeText, Export-AvdAsBuiltDocx, Test-AvdDocxPackage
