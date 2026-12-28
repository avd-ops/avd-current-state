#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for pure-PowerShell OOXML (.docx) writer and validator (lib/AvdDocx.psm1).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdDocx.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdAsBuilt.psm1') -Force
  if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  }

  function New-SampleDocModel {
    param([string]$ExtraText = 'Sample paragraph <tag> & "quote" ''single''')
    return [pscustomobject]@{
      cover = [pscustomobject]@{
        title           = 'AVD As-Built <Contoso>'
        companyName     = 'Contoso Corp & Co'
        environmentName = 'Lab'
        author          = 'Operator'
        documentVersion = '1.0'
        detailLevel     = 'Standard'
        generatedUtc    = '2020-01-01T00:00:00Z'
      }
      sections = @(
        [pscustomobject]@{
          number = 1
          id     = 'executive'
          title  = 'Executive Summary'
          blocks = @(
            [pscustomobject]@{ type = 'paragraph'; text = $ExtraText }
            [pscustomobject]@{ type = 'subheading'; level = 3; text = 'Subheading 3' }
            [pscustomobject]@{ type = 'subheading'; level = 4; text = 'Subheading 4' }
            [pscustomobject]@{ type = 'callout'; severity = 'warn'; text = 'Review configuration.' }
            [pscustomobject]@{
              type           = 'table'
              title          = 'Sample Table'
              columns        = @('Name', 'Value')
              rows           = @(,@('hp-contoso-01', "val`u{0000}`u{000B}clean"))
              emptyText      = 'None.'
              truncationNote = ''
            }
          )
        }
      )
    }
  }
}

Describe 'ConvertTo-AvdDocxSafeText' {
  It 'strips illegal XML 1.0 control chars and lone surrogates while keeping tabs/newlines and valid emoji' {
    $bad = "ok`t`n`r" + [char]0x00 + [char]0x08 + [char]0x0B + [char]0x0C + [char]0x1F + [char]0xFFFE + [char]0xFFFF + [char]0xD800 + '!'
    $safe = ConvertTo-AvdDocxSafeText -Text $bad
    $safe | Should -Be "ok`t`n`r!"
  }
}

Describe 'Export-AvdAsBuiltDocx & Test-AvdDocxPackage' {
  It 'creates a valid OPC package with pinned timestamps, strict XML, TOC/PAGE/NUMPAGES only, and zero external rels' {
    $doc = New-SampleDocModel
    $out1 = Join-Path $TestDrive 'out1.docx'
    $out2 = Join-Path $TestDrive 'out2.docx'

    $r1 = Export-AvdAsBuiltDocx -Document $doc -Path $out1 -Deterministic
    $r2 = Export-AvdAsBuiltDocx -Document $doc -Path $out2 -Deterministic
    $r1.CompressedBytes | Should -BeGreaterThan 0
    $r1.UncompressedBytes | Should -BeGreaterThan $r1.CompressedBytes

    # Same-runtime deterministic bytes
    [System.BitConverter]::ToString([System.IO.File]::ReadAllBytes($out1)) |
      Should -Be ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes($out2)))

    $val = Test-AvdDocxPackage -Path $out1
    $val.Errors | Should -BeNullOrEmpty
    $val.Valid | Should -BeTrue
    $val.FieldInstructions | Should -Contain 'TOC \o "1-3" \h \z \u'
    $val.FieldInstructions | Should -Contain 'PAGE'
    $val.FieldInstructions | Should -Contain 'NUMPAGES'
    ($val.FieldInstructions | Sort-Object -Unique) | Should -Be @('NUMPAGES', 'PAGE', 'TOC \o "1-3" \h \z \u')

    $docText = $val.PartTexts['word/document.xml']
    $docText | Should -Match 'Heading 4 excluded'
    $docText | Should -Match 'Sample paragraph <tag> & "quote"'
    $docText | Should -Match 'valclean'
    $docText | Should -Match 'Read-only community tool, provided as is without warranty'
    $docText | Should -Not -Match 'Not for production'
    $docText | Should -Match 'Report Complete'
  }

  It 'rejects split-tag secrets when scanning concatenated XML part text' {
    $docx = Join-Path $TestDrive 'split-secret.docx'
    $doc = New-SampleDocModel -ExtraText 'normal'
    $null = Export-AvdAsBuiltDocx -Document $doc -Path $docx -Deterministic

    # Inject a fake JWT split across two <w:r><w:t> runs inside word/document.xml
    $fakeJwt = 'eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcDEF123456'
    $partA = $fakeJwt.Substring(0, 20)
    $partB = $fakeJwt.Substring(20)
    $fs = [System.IO.File]::Open($docx, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite)
    try {
      $zip = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Update)
      try {
        $entry = $zip.GetEntry('word/document.xml')
        $sr = New-Object System.IO.StreamReader ($entry.Open())
        $xml = $sr.ReadToEnd()
        $sr.Dispose()
        $xml = $xml.Replace('normal', "$partA</w:t></w:r><w:r><w:t xml:space=""preserve"">$partB")
        $entry.Delete()
        $ne = $zip.CreateEntry('word/document.xml')
        $ne.LastWriteTime = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
        $sw = New-Object System.IO.StreamWriter ($ne.Open(), (New-Object System.Text.UTF8Encoding($false)))
        $sw.Write($xml)
        $sw.Dispose()
      } finally {
        $zip.Dispose()
      }
    } finally {
      $fs.Dispose()
    }

    $val = Test-AvdDocxPackage -Path $docx
    $val.Valid | Should -BeTrue
    @(Get-AsBuiltSecretFinding -Text $val.PartTexts['word/document.xml']) | Should -Contain 'JWT'
  }

  It 'rejects forbidden TargetMode=External relationships and disallowed field instructions' {
    $docx = Join-Path $TestDrive 'bad-rel.docx'
    $null = Export-AvdAsBuiltDocx -Document (New-SampleDocModel) -Path $docx -Deterministic
    $fs = [System.IO.File]::Open($docx, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite)
    try {
      $zip = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Update)
      try {
        $entry = $zip.GetEntry('word/_rels/document.xml.rels')
        $sr = New-Object System.IO.StreamReader ($entry.Open())
        $xml = $sr.ReadToEnd()
        $sr.Dispose()
        $xml = $xml.Replace('</Relationships>', '<Relationship Id="rId99" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.invalid" TargetMode="External"/></Relationships>')
        $entry.Delete()
        $ne = $zip.CreateEntry('word/_rels/document.xml.rels')
        $ne.LastWriteTime = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
        $sw = New-Object System.IO.StreamWriter ($ne.Open(), (New-Object System.Text.UTF8Encoding($false)))
        $sw.Write($xml)
        $sw.Dispose()

        $de = $zip.GetEntry('word/document.xml')
        $sr2 = New-Object System.IO.StreamReader ($de.Open())
        $dxml = $sr2.ReadToEnd()
        $sr2.Dispose()
        $dxml = $dxml.Replace('PAGE', 'INCLUDETEXT "evil"')
        $dxml = $dxml.Replace('Report Complete', '<w:fldSimple w:instr="HYPERLINK &quot;https://example.invalid&quot;"/>')
        $de.Delete()
        $nde = $zip.CreateEntry('word/document.xml')
        $nde.LastWriteTime = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
        $sw2 = New-Object System.IO.StreamWriter ($nde.Open(), (New-Object System.Text.UTF8Encoding($false)))
        $sw2.Write($dxml)
        $sw2.Dispose()
      } finally {
        $zip.Dispose()
      }
    } finally {
      $fs.Dispose()
    }

    $val = Test-AvdDocxPackage -Path $docx
    $val.Valid | Should -BeFalse
    ($val.Errors -join "`n") | Should -Match 'TargetMode=External'
    ($val.Errors -join "`n") | Should -Match 'Disallowed OOXML field instruction'
  }

  It 'enforces split compressed, uncompressed, and single-part byte ceilings' {
    $out = Join-Path $TestDrive 'capped.docx'
    { Export-AvdAsBuiltDocx -Document (New-SampleDocModel) -Path $out -MaxPartBytes 100 } | Should -Throw '*single-part ceiling*'
    { Export-AvdAsBuiltDocx -Document (New-SampleDocModel) -Path $out -MaxUncompressedBytes 500 } | Should -Throw '*aggregate uncompressed*'
    { Export-AvdAsBuiltDocx -Document (New-SampleDocModel) -Path $out -MaxCompressedBytes 100 } | Should -Throw '*compressed package exceeded ceiling*'
  }

  It 'resolves Get-AvdcsDisclaimer when imported standalone in a fresh PowerShell session' {
    $modPath = Join-Path $script:root 'lib/AvdDocx.psm1'
    $exe = (Get-Process -Id $PID).Path
    $out = & $exe -NoProfile -Command "Import-Module '$modPath' -Force; (Get-AvdcsDisclaimer).SummaryLong"
    $LASTEXITCODE | Should -Be 0
    ($out -join "`n").Trim() | Should -Be 'Read-only community tool. Use at your own risk. No warranty.'
  }
}

Describe 'DrawingML asvg:svgBlip, Pure-PS PNG, and Media Hardening' {
  BeforeAll {
    function New-TestSvgBytes {
      param(
        [int]$Width = 960,
        [int]$Height = 540,
        [string]$Inner = '<rect x="10" y="10" width="200" height="80" fill="#EDF1F1" stroke="#0B7A6E"/><text x="20" y="55" font-size="16" fill="#0F1C1E">AVD Diagram</text>'
      )
      $svg = "<svg xmlns=`"http://www.w3.org/2000/svg`" width=`"$Width`" height=`"$Height`" viewBox=`"0 0 $Width $Height`">$Inner</svg>"
      return ,([System.Text.Encoding]::UTF8.GetBytes($svg))
    }

    function Get-TestPngCrc32 {
      param([byte[]]$TypeBytes, [byte[]]$Data)
      [int64]$crc = 0xFFFFFFFFL
      foreach ($b in @($TypeBytes) + @($Data)) {
        $crc = $crc -bxor [int64]$b
        for ($k = 0; $k -lt 8; $k++) {
          if (($crc -band 1L) -ne 0) {
            $crc = (0xEDB88320L -bxor ($crc -shr 1)) -band 0xFFFFFFFFL
          } else {
            $crc = ($crc -shr 1) -band 0xFFFFFFFFL
          }
        }
      }
      return [uint64](($crc -bxor 0xFFFFFFFFL) -band 0xFFFFFFFFL)
    }

    function New-TestPngChunk {
      param([string]$Type, [byte[]]$Data)
      $ms = New-Object System.IO.MemoryStream
      $tBytes = [System.Text.Encoding]::ASCII.GetBytes($Type)
      $len = if ($null -eq $Data) { 0 } else { $Data.Length }
      $ms.WriteByte([byte](($len -shr 24) -band 0xFF))
      $ms.WriteByte([byte](($len -shr 16) -band 0xFF))
      $ms.WriteByte([byte](($len -shr 8) -band 0xFF))
      $ms.WriteByte([byte]($len -band 0xFF))
      $ms.Write($tBytes, 0, 4)
      if ($len -gt 0) { $ms.Write($Data, 0, $len) }
      $crc = Get-TestPngCrc32 -TypeBytes $tBytes -Data $Data
      $ms.WriteByte([byte](($crc -shr 24) -band 0xFF))
      $ms.WriteByte([byte](($crc -shr 16) -band 0xFF))
      $ms.WriteByte([byte](($crc -shr 8) -band 0xFF))
      $ms.WriteByte([byte]($crc -band 0xFF))
      $res = $ms.ToArray()
      $ms.Dispose()
      return ,$res
    }

    function New-CraftedPng {
      param(
        [int]$Width = 10,
        [int]$Height = 10,
        [string]$ExtraChunkType = '',
        [byte[]]$ExtraChunkData = @()
      )
      $sig = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
      $ihdr = [byte[]]@(
        [byte](($Width -shr 24) -band 0xFF), [byte](($Width -shr 16) -band 0xFF), [byte](($Width -shr 8) -band 0xFF), [byte]($Width -band 0xFF),
        [byte](($Height -shr 24) -band 0xFF), [byte](($Height -shr 16) -band 0xFF), [byte](($Height -shr 8) -band 0xFF), [byte]($Height -band 0xFF),
        8, 2, 0, 0, 0
      )
      # Minimal valid zlib stream for 1-byte or small payload (fake IDAT payload is fine for header/chunk validator tests)
      $idat = [byte[]]@(0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01)
      $ms = New-Object System.IO.MemoryStream
      $ms.Write($sig, 0, 8)
      $c1 = New-TestPngChunk -Type 'IHDR' -Data $ihdr
      $ms.Write($c1, 0, $c1.Length)
      if ($ExtraChunkType) {
        $cx = New-TestPngChunk -Type $ExtraChunkType -Data $ExtraChunkData
        $ms.Write($cx, 0, $cx.Length)
      }
      $c2 = New-TestPngChunk -Type 'IDAT' -Data $idat
      $ms.Write($c2, 0, $c2.Length)
      $c3 = New-TestPngChunk -Type 'IEND' -Data ([byte[]]@())
      $ms.Write($c3, 0, $c3.Length)
      $res = $ms.ToArray()
      $ms.Dispose()
      return ,$res
    }

    function New-DiagramDocModel {
      param([object[]]$DiagramBlocks)
      return [pscustomobject]@{
        cover = [pscustomobject]@{
          title           = 'AVD As-Built Diagram Test'
          companyName     = 'Contoso Corp'
          environmentName = 'Lab'
          author          = 'Operator'
          documentVersion = '1.0'
          detailLevel     = 'Standard'
          generatedUtc    = '2020-01-01T00:00:00Z'
        }
        sections = @(
          [pscustomobject]@{
            number = 9
            id     = 'topology'
            title  = 'Architecture and Topology'
            blocks = $DiagramBlocks
          }
        )
      }
    }

    function Update-DocxZip {
      param(
        [string]$DocxPath,
        [scriptblock]$Action
      )
      $fs = [System.IO.File]::Open($DocxPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite)
      try {
        $zip = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Update)
        try {
          & $Action $zip
        } finally {
          $zip.Dispose()
        }
      } finally {
        $fs.Dispose()
      }
    }

    function Get-ZipTextEntry {
      param(
        [System.IO.Compression.ZipArchive]$Zip,
        [string]$EntryName
      )
      $sr = New-Object System.IO.StreamReader ($Zip.GetEntry($EntryName).Open())
      try {
        return $sr.ReadToEnd()
      } finally {
        $sr.Dispose()
      }
    }

    function Set-ZipTextEntry {
      param(
        [System.IO.Compression.ZipArchive]$Zip,
        [string]$EntryName,
        [string]$Text
      )
      $existing = $Zip.GetEntry($EntryName)
      if ($null -ne $existing) { $existing.Delete() }
      $ne = $Zip.CreateEntry($EntryName)
      $ne.LastWriteTime = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
      $sw = New-Object System.IO.StreamWriter ($ne.Open(), (New-Object System.Text.UTF8Encoding($false)))
      try {
        $sw.Write($Text)
      } finally {
        $sw.Dispose()
      }
    }

    function Set-ZipBinaryEntry {
      param(
        [System.IO.Compression.ZipArchive]$Zip,
        [string]$EntryName,
        [byte[]]$Bytes
      )
      $existing = $Zip.GetEntry($EntryName)
      if ($null -ne $existing) { $existing.Delete() }
      $ne = $Zip.CreateEntry($EntryName)
      $ne.LastWriteTime = [System.DateTimeOffset]::new(2020, 1, 1, 0, 0, 0, [System.TimeSpan]::Zero)
      $es = $ne.Open()
      try {
        if ($Bytes.Length -gt 0) { $es.Write($Bytes, 0, $Bytes.Length) }
      } finally {
        $es.Dispose()
      }
    }
  }

  It 'generates valid pure-PS fallback PNGs with valid CRC-32, IHDR/IEND, and RFC 1950 zlib stream verifiable via DeflateStream decompression' {
    $png = New-AvdDocxFallbackPng -Title 'AVD Logical View' -WidthPx 960 -HeightPx 180
    $check = Test-AvdDocxPng -Bytes $png
    $check.Valid | Should -BeTrue -Because ($check.Errors -join '; ')
    $check.Width | Should -Be 960
    $check.Height | Should -Be 180

    # Walk PNG chunks and decompress IDAT via real DeflateStream + verify Adler-32
    $idatPayloads = New-Object System.IO.MemoryStream
    $off = 8
    while ($off -lt $png.Length) {
      $len = ([int64]$png[$off] -shl 24) -bor ([int64]$png[$off + 1] -shl 16) -bor ([int64]$png[$off + 2] -shl 8) -bor [int64]$png[$off + 3]
      $cType = [System.Text.Encoding]::ASCII.GetString($png, $off + 4, 4)
      if ($cType -ceq 'IDAT') {
        $idatPayloads.Write($png, $off + 8, [int]$len)
      }
      $off += 12 + [int]$len
    }
    $zlibBytes = $idatPayloads.ToArray()
    $idatPayloads.Dispose()
    $zlibBytes.Length | Should -BeGreaterThan 6
    $zlibBytes[0] | Should -Be 0x78
    $zlibBytes[1] | Should -Be 0x9C

    $deflateLen = $zlibBytes.Length - 6
    $inMs = New-Object System.IO.MemoryStream ($zlibBytes, 2, $deflateLen)
    $ds = New-Object System.IO.Compression.DeflateStream ($inMs, [System.IO.Compression.CompressionMode]::Decompress)
    $outMs = New-Object System.IO.MemoryStream
    try {
      $ds.CopyTo($outMs)
    } finally {
      $ds.Dispose()
      $inMs.Dispose()
    }
    $raw = $outMs.ToArray()
    $outMs.Dispose()

    $expectedLen = 180 * (1 + (960 * 3))
    $raw.Length | Should -Be $expectedLen
    $raw[0] | Should -Be 0 # filter 0 scanline
    $raw[1 + (960 * 3)] | Should -Be 0

    # Verify big-endian Adler-32 trailer matches decompressed raw pixels
    [int64]$s1 = 1L
    [int64]$s2 = 0L
    for ($i = 0; $i -lt $raw.Length; $i++) {
      $s1 = ($s1 + [int64]$raw[$i]) % 65521L
      $s2 = ($s2 + $s1) % 65521L
    }
    $calcAdler = [uint64]((($s2 -shl 16) -bor $s1) -band 0xFFFFFFFFL)
    $tOff = $zlibBytes.Length - 4
    $readAdler = [uint64](([int64]$zlibBytes[$tOff] -shl 24) -bor ([int64]$zlibBytes[$tOff + 1] -shl 16) -bor ([int64]$zlibBytes[$tOff + 2] -shl 8) -bor [int64]$zlibBytes[$tOff + 3])
    $readAdler | Should -Be $calcAdler
  }

  It 'embeds asvg:svgBlip + PNG parts, enforces bounded EMUs and unique docPr/cNvPr IDs, and preserves no-diagram backward compatibility' {
    # 1. Backward compatibility: no-diagram .docx has no png/svg Content_Types Default
    $noDiagDocx = Join-Path $TestDrive 'no-diag.docx'
    $null = Export-AvdAsBuiltDocx -Document (New-SampleDocModel) -Path $noDiagDocx -Deterministic
    Update-DocxZip -DocxPath $noDiagDocx -Action {
      param($zip)
      $ct = Get-ZipTextEntry -Zip $zip -EntryName '[Content_Types].xml'
      $ct | Should -Not -Match 'Extension="png"'
      $ct | Should -Not -Match 'Extension="svg"'
      @($zip.Entries | Where-Object { $_.FullName -like 'word/media/*' }).Count | Should -Be 0
    }

    # 2. Multi-diagram .docx: standard 16:9 + tall 400x1200 + missing dims fallback + custom pngBytes
    $svg1 = New-TestSvgBytes -Width 960 -Height 540
    $svg2 = New-TestSvgBytes -Width 400 -Height 1200
    $svg3 = New-TestSvgBytes -Width 800 -Height 600
    $customPng = New-AvdDocxFallbackPng -Title 'Custom Fallback' -WidthPx 320 -HeightPx 60
    $diagDoc = New-DiagramDocModel -DiagramBlocks @(
      [pscustomobject]@{
        type      = 'diagram'
        title     = 'AVD Logical'
        caption   = 'Host pools and workspaces'
        svgBytes  = $svg1
        svgWidth  = 960
        svgHeight = 540
      },
      [pscustomobject]@{
        type      = 'diagram'
        title     = 'Tall Network View'
        caption   = ''
        svgBytes  = $svg2
        svgWidth  = 400
        svgHeight = 1200
        pngBytes  = $customPng
      },
      [pscustomobject]@{
        type      = 'diagram'
        title     = 'Default Dimensions'
        caption   = 'Fallback 960x540'
        svgBytes  = $svg3
        svgWidth  = 0
        svgHeight = -1
      }
    )

    $diagDocx = Join-Path $TestDrive 'with-diagrams.docx'
    $null = Export-AvdAsBuiltDocx -Document $diagDoc -Path $diagDocx -Deterministic
    $val = Test-AvdDocxPackage -Path $diagDocx
    $val.Errors | Should -BeNullOrEmpty
    $val.Valid | Should -BeTrue

    $docText = $val.PartTexts['word/document.xml']
    $docText | Should -Match 'Figure 1: AVD Logical - Host pools and workspaces'
    $docText | Should -Match 'Figure 2: Tall Network View'
    $docText | Should -Match 'Figure 3: Default Dimensions - Fallback 960x540'

    Update-DocxZip -DocxPath $diagDocx -Action {
      param($zip)
      $ct = Get-ZipTextEntry -Zip $zip -EntryName '[Content_Types].xml'
      $ct | Should -Match 'Extension="png" ContentType="image/png"'
      $ct | Should -Match ([regex]::Escape('Extension="svg" ContentType="image/svg+xml"'))

      $zip.GetEntry('word/media/diagram-1.png') | Should -Not -BeNullOrEmpty
      $zip.GetEntry('word/media/diagram-1.svg') | Should -Not -BeNullOrEmpty
      $zip.GetEntry('word/media/diagram-2.png') | Should -Not -BeNullOrEmpty
      $zip.GetEntry('word/media/diagram-2.svg') | Should -Not -BeNullOrEmpty
      $zip.GetEntry('word/media/diagram-3.png') | Should -Not -BeNullOrEmpty
      $zip.GetEntry('word/media/diagram-3.svg') | Should -Not -BeNullOrEmpty

      $rels = Get-ZipTextEntry -Zip $zip -EntryName 'word/_rels/document.xml.rels'
      $rels | Should -Match 'Id="rIdImg1p"[^>]*Target="media/diagram-1.png"'
      $rels | Should -Match 'Id="rIdImg1s"[^>]*Target="media/diagram-1.svg"'
      $rels | Should -Match 'Id="rIdImg2p"[^>]*Target="media/diagram-2.png"'
      $rels | Should -Match 'Id="rIdImg2s"[^>]*Target="media/diagram-2.svg"'
      $rels | Should -Match 'Id="rIdImg3p"[^>]*Target="media/diagram-3.png"'
      $rels | Should -Match 'Id="rIdImg3s"[^>]*Target="media/diagram-3.svg"'

      $dXml = Get-ZipTextEntry -Zip $zip -EntryName 'word/document.xml'
      # Diagram 1: 960x540 -> cx=5943600, cy=3343275
      $dXml | Should -Match 'cx="5943600" cy="3343275"'
      # Diagram 2: 400x1200 -> cy capped at 6858000, cx scaled proportionally to 2286000
      $dXml | Should -Match 'cx="2286000" cy="6858000"'
      $dXml | Should -Match 'asvg:svgBlip r:embed="rIdImg1s"'
      $dXml | Should -Match 'asvg:svgBlip r:embed="rIdImg2s"'
      $dXml | Should -Match 'asvg:svgBlip r:embed="rIdImg3s"'
      $dXml | Should -Match 'wp:docPr id="1"'
      $dXml | Should -Match 'wp:docPr id="3"'
      $dXml | Should -Match 'wp:docPr id="5"'
      $dXml | Should -Match 'pic:cNvPr id="2"'
      $dXml | Should -Match 'pic:cNvPr id="4"'
      $dXml | Should -Match 'pic:cNvPr id="6"'
    }
  }

  It 'supports standalone AvdDocx.psm1 import in a fresh session for type=diagram export and validation' {
    $modPath = Join-Path $script:root 'lib/AvdDocx.psm1'
    $outDocx = Join-Path $TestDrive 'standalone-diag.docx'
    $exe = (Get-Process -Id $PID).Path
    $cmd = @"
Import-Module '$modPath' -Force
`$svg = [System.Text.Encoding]::UTF8.GetBytes('<svg xmlns="http://www.w3.org/2000/svg" width="960" height="540" viewBox="0 0 960 540"><rect x="0" y="0" width="960" height="540" fill="#FFFFFF"/></svg>')
`$doc = [pscustomobject]@{
  cover = [pscustomobject]@{ title = 'Standalone Test' }
  sections = @([pscustomobject]@{ number = 1; id = 's1'; title = 'Topo'; blocks = @([pscustomobject]@{ type = 'diagram'; title = 'Solo'; caption = 'Test'; svgBytes = `$svg; svgWidth = 960; svgHeight = 540 }) })
}
`$null = Export-AvdAsBuiltDocx -Document `$doc -Path '$outDocx' -Deterministic
`$v = Test-AvdDocxPackage -Path '$outDocx'
if (-not `$v.Valid) { throw (`$v.Errors -join '; ') }
Write-Output 'OK'
"@
    $out = & $exe -NoProfile -Command $cmd
    $LASTEXITCODE | Should -Be 0
    ($out -join "`n").Trim() | Should -Be 'OK'
  }

  It 'rejects corrupt PNG signatures, bad CRCs, trailing bytes, ancillary metadata chunks, and pixel bombs' {
    [byte[]]$validPng = New-AvdDocxFallbackPng -Title 'Check' -WidthPx 120 -HeightPx 40

    # Corrupt signature
    $badSig = [byte[]]$validPng.Clone()
    $badSig[0] = 0x00
    (Test-AvdDocxPng -Bytes $badSig).Valid | Should -BeFalse

    # Corrupt CRC on IHDR
    $badCrc = [byte[]]$validPng.Clone()
    $badCrc[29] = $badCrc[29] -bxor 0xFF
    $crcRes = Test-AvdDocxPng -Bytes $badCrc
    $crcRes.Valid | Should -BeFalse
    ($crcRes.Errors -join "`n") | Should -Match 'CRC-32 mismatch'

    # Trailing bytes after IEND
    $trailing = New-Object byte[] ($validPng.Length + 4)
    [System.Buffer]::BlockCopy($validPng, 0, $trailing, 0, $validPng.Length)
    $trailRes = Test-AvdDocxPng -Bytes $trailing
    $trailRes.Valid | Should -BeFalse
    ($trailRes.Errors -join "`n") | Should -Match 'Trailing bytes'

    # Ancillary chunks tEXt, zTXt, iTXt, eXIf
    foreach ($chunk in @('tEXt', 'zTXt', 'iTXt', 'eXIf')) {
      $ancPng = New-CraftedPng -Width 64 -Height 64 -ExtraChunkType $chunk -ExtraChunkData ([System.Text.Encoding]::ASCII.GetBytes("Comment`0secret"))
      $r = Test-AvdDocxPng -Bytes $ancPng
      $r.Valid | Should -BeFalse -Because "PNG chunk $chunk must be rejected"
      ($r.Errors -join "`n") | Should -Match "Disallowed PNG chunk type '$chunk'"
    }

    # Pixel bombs (> 16,777,216 px and > 4096 dimension)
    $bomb1 = New-CraftedPng -Width 4096 -Height 4097
    $rBomb1 = Test-AvdDocxPng -Bytes $bomb1
    $rBomb1.Valid | Should -BeFalse

    $bomb2 = New-CraftedPng -Width 5000 -Height 5000
    $rBomb2 = Test-AvdDocxPng -Bytes $bomb2
    $rBomb2.Valid | Should -BeFalse

    # Reject bad pngBytes passed directly into Export-AvdAsBuiltDocx
    $badDoc = New-DiagramDocModel -DiagramBlocks @(
      [pscustomobject]@{
        type      = 'diagram'
        title     = 'Bad PNG'
        caption   = ''
        svgBytes  = (New-TestSvgBytes)
        svgWidth  = 960
        svgHeight = 540
        pngBytes  = $bomb1
      }
    )
    { Export-AvdAsBuiltDocx -Document $badDoc -Path (Join-Path $TestDrive 'bad-png-export.docx') } | Should -Throw '*Invalid PNG fallback*'
  }

  It 'rejects malicious media parts (.emf, script SVG, entity/split-tspan SVG secrets, corrupt/ancillary/bomb PNGs) inside a tampered .docx' {
    $baseDocx = Join-Path $TestDrive 'base-tamper.docx'
    $doc = New-DiagramDocModel -DiagramBlocks @(
      [pscustomobject]@{ type = 'diagram'; title = 'Base'; caption = ''; svgBytes = (New-TestSvgBytes); svgWidth = 960; svgHeight = 540 }
    )
    $null = Export-AvdAsBuiltDocx -Document $doc -Path $baseDocx -Deterministic

    # 1. .emf media part
    $emfDocx = Join-Path $TestDrive 'tamper-emf.docx'
    Copy-Item $baseDocx $emfDocx -Force
    Update-DocxZip -DocxPath $emfDocx -Action {
      param($zip)
      Set-ZipBinaryEntry -Zip $zip -EntryName 'word/media/evil.emf' -Bytes ([byte[]]@(1, 2, 3, 4))
    }
    $vEmf = Test-AvdDocxPackage -Path $emfDocx
    $vEmf.Valid | Should -BeFalse
    ($vEmf.Errors -join "`n") | Should -Match 'Disallowed media entry'

    # 2. <script> inside word/media/diagram-1.svg
    $scriptDocx = Join-Path $TestDrive 'tamper-script-svg.docx'
    Copy-Item $baseDocx $scriptDocx -Force
    Update-DocxZip -DocxPath $scriptDocx -Action {
      param($zip)
      Set-ZipBinaryEntry -Zip $zip -EntryName 'word/media/diagram-1.svg' -Bytes (New-TestSvgBytes -Inner '<script>alert(1)</script>')
    }
    $vScript = Test-AvdDocxPackage -Path $scriptDocx
    $vScript.Valid | Should -BeFalse
    ($vScript.Errors -join "`n") | Should -Match 'failed validation'

    # 3. XML entity-encoded secret (&amp;sig=...) and split-<tspan> JWT inside word/media/diagram-1.svg
    $secretDocx = Join-Path $TestDrive 'tamper-secret-svg.docx'
    Copy-Item $baseDocx $secretDocx -Force
    $fakeJwt = 'eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcDEF123456'
    $jA = $fakeJwt.Substring(0, 18)
    $jB = $fakeJwt.Substring(18)
    Update-DocxZip -DocxPath $secretDocx -Action {
      param($zip)
      $inner = "<text x=`"10`" y=`"20`">sv=2024-01-01&amp;amp;sig=ABCDEFGHIJKLMNOPQRST</text><text x=`"10`" y=`"40`">$jA<tspan>$jB</tspan></text>"
      Set-ZipBinaryEntry -Zip $zip -EntryName 'word/media/diagram-1.svg' -Bytes (New-TestSvgBytes -Inner $inner)
    }
    $vSec = Test-AvdDocxPackage -Path $secretDocx
    $vSec.Valid | Should -BeFalse
    ($vSec.Errors -join "`n") | Should -Match 'secret scan'
    $vSec.PartTexts['word/media/diagram-1.svg'] | Should -Match ([regex]::Escape($fakeJwt))

    # 4. Ancillary iTXt PNG inside word/media/diagram-1.png
    $itxtDocx = Join-Path $TestDrive 'tamper-itxt-png.docx'
    Copy-Item $baseDocx $itxtDocx -Force
    Update-DocxZip -DocxPath $itxtDocx -Action {
      param($zip)
      $badPng = New-CraftedPng -Width 64 -Height 64 -ExtraChunkType 'iTXt' -ExtraChunkData ([System.Text.Encoding]::ASCII.GetBytes("Comment`0`0`0`0`0leak"))
      Set-ZipBinaryEntry -Zip $zip -EntryName 'word/media/diagram-1.png' -Bytes $badPng
    }
    $vItxt = Test-AvdDocxPackage -Path $itxtDocx
    $vItxt.Valid | Should -BeFalse
    ($vItxt.Errors -join "`n") | Should -Match "Disallowed PNG chunk type 'iTXt'"

    # 5. Pixel-bomb PNG inside word/media/diagram-1.png
    $bombDocx = Join-Path $TestDrive 'tamper-bomb-png.docx'
    Copy-Item $baseDocx $bombDocx -Force
    Update-DocxZip -DocxPath $bombDocx -Action {
      param($zip)
      Set-ZipBinaryEntry -Zip $zip -EntryName 'word/media/diagram-1.png' -Bytes (New-CraftedPng -Width 4096 -Height 4097)
    }
    $vBomb = Test-AvdDocxPackage -Path $bombDocx
    $vBomb.Valid | Should -BeFalse
  }

  It 'rejects unsafe ZIP entry names (.., \, %-encoded, duplicate), bad rels, r:link, extension mismatch, and broken/orphan embeds' {
    $baseDocx = Join-Path $TestDrive 'base-rel-tamper.docx'
    $doc = New-DiagramDocModel -DiagramBlocks @(
      [pscustomobject]@{ type = 'diagram'; title = 'Rel Check'; caption = ''; svgBytes = (New-TestSvgBytes); svgWidth = 960; svgHeight = 540 }
    )
    $null = Export-AvdAsBuiltDocx -Document $doc -Path $baseDocx -Deterministic

    # 1. Duplicate case-insensitive ZIP entry, backslash, %2e, and .. entries
    $zipBadDocx = Join-Path $TestDrive 'tamper-zip-names.docx'
    Copy-Item $baseDocx $zipBadDocx -Force
    Update-DocxZip -DocxPath $zipBadDocx -Action {
      param($zip)
      Set-ZipBinaryEntry -Zip $zip -EntryName 'Word/Media/Diagram-1.png' -Bytes (New-AvdDocxFallbackPng -Title 'Dup')
      Set-ZipTextEntry -Zip $zip -EntryName 'word/media/%2e%2e/evil.txt' -Text 'x'
      Set-ZipTextEntry -Zip $zip -EntryName 'word\media\slash.txt' -Text 'x'
      Set-ZipTextEntry -Zip $zip -EntryName 'word/../escape.txt' -Text 'x'
    }
    $vZip = Test-AvdDocxPackage -Path $zipBadDocx
    $vZip.Valid | Should -BeFalse
    ($vZip.Errors -join "`n") | Should -Match 'Duplicate ZIP entry'
    ($vZip.Errors -join "`n") | Should -Match 'percent-encoding'
    ($vZip.Errors -join "`n") | Should -Match 'backslash'
    ($vZip.Errors -join "`n") | Should -Match 'traversal segment'

    # 2. Non-exact rel Type & TargetMode=External on image rel
    $relTypeDocx = Join-Path $TestDrive 'tamper-rel-type.docx'
    Copy-Item $baseDocx $relTypeDocx -Force
    Update-DocxZip -DocxPath $relTypeDocx -Action {
      param($zip)
      $rels = Get-ZipTextEntry -Zip $zip -EntryName 'word/_rels/document.xml.rels'
      $rels = $rels.Replace('http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/diagram-1.svg"', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="media/diagram-1.svg" TargetMode="External"')
      Set-ZipTextEntry -Zip $zip -EntryName 'word/_rels/document.xml.rels' -Text $rels
    }
    $vRel = Test-AvdDocxPackage -Path $relTypeDocx
    $vRel.Valid | Should -BeFalse
    ($vRel.Errors -join "`n") | Should -Match 'non-exact Type'
    ($vRel.Errors -join "`n") | Should -Match 'TargetMode=External'

    # 3. Extension mismatch (a:blip -> .svg, asvg:svgBlip -> .png)
    $mismatchDocx = Join-Path $TestDrive 'tamper-ext-mismatch.docx'
    Copy-Item $baseDocx $mismatchDocx -Force
    Update-DocxZip -DocxPath $mismatchDocx -Action {
      param($zip)
      $dxml = Get-ZipTextEntry -Zip $zip -EntryName 'word/document.xml'
      $dxml = $dxml.Replace('rIdImg1p', 'rIdTmpSwap').Replace('rIdImg1s', 'rIdImg1p').Replace('rIdTmpSwap', 'rIdImg1s')
      Set-ZipTextEntry -Zip $zip -EntryName 'word/document.xml' -Text $dxml
    }
    $vMis = Test-AvdDocxPackage -Path $mismatchDocx
    $vMis.Valid | Should -BeFalse
    ($vMis.Errors -join "`n") | Should -Match 'must target a \.png part'
    ($vMis.Errors -join "`n") | Should -Match 'must target a \.svg part'

    # 4. r:link attribute on a:blip / asvg:svgBlip and broken r:embed
    $linkDocx = Join-Path $TestDrive 'tamper-rlink.docx'
    Copy-Item $baseDocx $linkDocx -Force
    Update-DocxZip -DocxPath $linkDocx -Action {
      param($zip)
      $dxml = Get-ZipTextEntry -Zip $zip -EntryName 'word/document.xml'
      $dxml = $dxml.Replace('<a:blip r:embed="rIdImg1p">', '<a:blip r:embed="rIdImg1p" r:link="rIdImg1p">')
      $dxml = $dxml.Replace('<asvg:svgBlip r:embed="rIdImg1s"', '<asvg:svgBlip r:embed="rIdMissing" r:link="rIdImg1s"')
      Set-ZipTextEntry -Zip $zip -EntryName 'word/document.xml' -Text $dxml
    }
    $vLink = Test-AvdDocxPackage -Path $linkDocx
    $vLink.Valid | Should -BeFalse
    ($vLink.Errors -join "`n") | Should -Match 'Disallowed r:link attribute on a:blip'
    ($vLink.Errors -join "`n") | Should -Match 'Disallowed r:link attribute on asvg:svgBlip'
    ($vLink.Errors -join "`n") | Should -Match "Broken asvg:svgBlip r:embed 'rIdMissing'"
    ($vLink.Errors -join "`n") | Should -Match "Orphan image relationship 'rIdImg1s'"

    # 5. DrawingML child-order violation
    $orderDocx = Join-Path $TestDrive 'tamper-order.docx'
    Copy-Item $baseDocx $orderDocx -Force
    Update-DocxZip -DocxPath $orderDocx -Action {
      param($zip)
      $dxml = Get-ZipTextEntry -Zip $zip -EntryName 'word/document.xml'
      $dxml = $dxml -replace '<pic:nvPicPr>(.*?)</pic:nvPicPr><pic:blipFill>(.*?)</pic:blipFill>', '<pic:blipFill>$2</pic:blipFill><pic:nvPicPr>$1</pic:nvPicPr>'
      Set-ZipTextEntry -Zip $zip -EntryName 'word/document.xml' -Text $dxml
    }
    $vOrd = Test-AvdDocxPackage -Path $orderDocx
    $vOrd.Valid | Should -BeFalse
    ($vOrd.Errors -join "`n") | Should -Match 'pic:pic child sequence invalid'

    # 6. > 128 ZIP entries ceiling
    $manyDocx = Join-Path $TestDrive 'tamper-many-entries.docx'
    Copy-Item $baseDocx $manyDocx -Force
    Update-DocxZip -DocxPath $manyDocx -Action {
      param($zip)
      for ($ei = 1; $ei -le 125; $ei++) {
        Set-ZipTextEntry -Zip $zip -EntryName "customXml/item$ei.xml" -Text '<x/>'
      }
    }
    $vMany = Test-AvdDocxPackage -Path $manyDocx
    $vMany.Valid | Should -BeFalse
    ($vMany.Errors -join "`n") | Should -Match 'exceeds limit \(128\)'
  }
}
