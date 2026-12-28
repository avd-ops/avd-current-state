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
