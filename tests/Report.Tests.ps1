#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for the HTML reports and the Mermaid theme (lib/AvdReport.psm1). The fixtures in tests/report/
# are synthetic copies of what the validator and the collector write (contoso names, all-zero IDs).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdReport.psm1') -Force
  $script:asset = Get-AvdcsReportAsset -Root $script:root
  $script:css = [System.IO.File]::ReadAllText((Join-Path $script:root 'site/assets/avd-ops.css'))
  $md = Get-Content (Join-Path $script:root 'tests/report/validation-report.md') -Encoding UTF8
  $script:validation = ConvertTo-AvdcsReportHtml -Markdown $md -Asset $script:asset -Kind 'Deployment validator'
  $md = Get-Content (Join-Path $script:root 'tests/report/summary.md') -Encoding UTF8
  $script:summary = ConvertTo-AvdcsReportHtml -Markdown $md -Asset $script:asset -Kind 'Collector'
}

Describe 'Get-AvdcsReportAsset' {
  It 'inlines every font and the mark, from the pinned design system copy' {
    $script:asset.Css | Should -Not -Match 'url\("fonts/'
    # Every font face the pinned copy ships (the lock's .woff2 files), so a face lost from avd-ops.css fails here.
    $lockFonts = @((Get-Content -Raw (Join-Path $script:root 'site/assets/design-system.lock.json') | ConvertFrom-Json).files.PSObject.Properties.Name | Where-Object { $_ -like 'fonts/*.woff2' })
    $lockFonts.Count | Should -BeGreaterThan 0
    ([regex]::Matches($script:asset.Css, 'data:font/woff2;base64,')).Count | Should -Be $lockFonts.Count
    $script:asset.MarkUri | Should -Match '^data:image/svg\+xml;base64,'
    $lock = Get-Content -Raw (Join-Path $script:root 'site/assets/design-system.lock.json') | ConvertFrom-Json
    $script:asset.Version | Should -Be $lock.tag.Substring(4)
  }

  It 'returns nothing when the files are not beside the script' {
    Get-AvdcsReportAsset -Root (Join-Path $TestDrive 'lonely') | Should -BeNullOrEmpty
  }
}

Describe 'ConvertTo-AvdcsReportHtml' {
  It 'makes no request: no script, a CSP that allows only inline style and data URIs' {
    foreach ($h in @($script:validation, $script:summary)) {
      $h | Should -Not -Match '<script'
      $h | Should -Match ([regex]::Escape("content=""default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"""))
      $h | Should -Not -Match '(src|url\()\s*=?\s*"?https?:'
      $h | Should -Not -Match '<link rel="stylesheet"'
      @([regex]::Matches($h, 'href="(https?://[^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) |
        Should -Be @('https://avd-ops.dev/', 'https://prignano.ai/')
    }
  }

  It 'carries the shell, the notice and the credit line' {
    foreach ($h in @($script:validation, $script:summary)) {
      $h | Should -Match '<body class="shell report">'
      $h | Should -Match 'See, then act'
      $h | Should -Match 'Read-only community tool\. Use at your own risk\. No warranty\.'
      $h | Should -Not -Match 'Deploy quietly'
      $h | Should -Not -Match 'Not for production'
      $h | Should -Match '<p class="credit">A <a href="https://prignano.ai/">prignano.ai</a> production</p>'
      $h | Should -Match 'trademarks of Microsoft'
    }
  }

  It 'shows the verdict and every result as a word, never color alone' {
    $script:validation | Should -Match '<div class="verdict v-bad" role="status"><span><span class="lbl">Overall</span><br>NOT READY</span></div>'
    foreach ($r in 'fail', 'warn', 'pass', 'info', 'skip') {
      $script:validation | Should -Match ('<span class="res r-' + $r + '">' + $r.ToUpper() + '</span>')
    }
    $script:validation | Should -Match '<th scope="col" class="fit">Status</th><th scope="col" class="num">Count</th>'
  }

  It 'reads the label lines, tables, escaped pipes, lists and quotes' {
    $script:validation | Should -Match '<title>AVD Deployment Validation Report \| avd-current-state</title>'
    $script:validation | Should -Match '<dt>Mode</dt><dd>PostDeployment</dd>'
    $script:validation | Should -Match '<td>The host pool has no scaling plan \| autoscale is off\.</td>'
    $script:validation | Should -Match '<td>The profile share is 82% full \(<code>profiles</code>\)\.</td>'
    $script:validation | Should -Match '<blockquote><p>This validator is read-only'
    $script:validation | Should -Match '<li><strong>Read-only\.</strong> No Azure resource'
    $script:summary | Should -Match '<ol><li>Review the AVD workload overview above\.</li>'
    $script:summary | Should -Match '<h3>contoso-shared <em>\(skipped\)</em></h3>'
    $script:summary | Should -Match '<td class="num">12</td>'
  }

  It 'escapes what the run read, so a name cannot become markup' {
    $h = ConvertTo-AvdcsReportHtml -Markdown @('# T', '| Status | Check |', '|---|---|', '| PASS | <script>alert(1)</script> & "x" |') -Asset $script:asset -Kind 'Test'
    $h | Should -Not -Match '<script>'
    $h | Should -Match '<td>&lt;script&gt;alert\(1\)&lt;/script&gt; &amp; &quot;x&quot;</td>'
  }

  It 'reads the edge cases the code review found' {
    $h = ConvertTo-AvdcsReportHtml -Markdown @(
      '# T'
      'Allow `*.wvd.microsoft.com` and `*.servicebus.windows.net` outbound.'
      '| only one line |'
      '**Important:** one label line is prose.'
      '- a'
      '1. b'
      '| Level | Status |'
      '|---|---|'
      '| Info | PASS |'
    ) -Asset $script:asset -Kind 'Test'
    $h | Should -Match '<p>Allow <code>\*\.wvd\.microsoft\.com</code> and <code>\*\.servicebus\.windows\.net</code> outbound\.</p>'
    $h | Should -Match '<p>\| only one line \|</p>'
    $h | Should -Match '<p><strong>Important:</strong> one label line is prose\.</p>'
    $h | Should -Not -Match '<dl class="run">'
    $h | Should -Match '<ul><li>a</li></ul><ol><li>b</li></ol>'
    $h | Should -Match '<td>Info</td><td><span class="res r-pass">PASS</span></td>'
  }

  It 'handles multi-line entries from in-memory callers without stalling (bullet, ordered, label)' {
    $multi = @(
      '# T'
      "**A:** first"
      "**B:** second`ncont"
      "**C:** third`ncont2"
      "**D:** fourth"
      "- warning line 1`n  {`n    `"code`": `"BadRequest`"`n  }"
      "1. step one`n  detail"
    )
    $h = ConvertTo-AvdcsReportHtml -Markdown $multi -Asset $script:asset -Kind 'Test'
    $h | Should -Match '<dl class="run"><dt>A</dt><dd>first</dd><dt>B</dt><dd>second</dd></dl>'
    $h | Should -Match '<p><strong>C:</strong> third</p><p>cont2</p><p><strong>D:</strong> fourth</p>'
    $h | Should -Match '<ul><li>warning line 1</li></ul>'
    $h | Should -Match '<ol><li>step one</li></ol><p>  detail</p>'
  }

  It 'finds the files from a relative root too' {
    Push-Location $script:root
    try { (Get-AvdcsReportAsset -Root '.').Css | Should -Match 'avd-ops design system' } finally { Pop-Location }
  }

  It 'holds no text the <Name> Markdown does not' -ForEach @(@{ Name = 'validation-report'; Kind = 'Deployment validator' }, @{ Name = 'summary'; Kind = 'Collector' }) {
    $html = ConvertTo-AvdcsReportHtml -Markdown (Get-Content (Join-Path $script:root "tests/report/$Name.md") -Encoding UTF8) -Asset $script:asset -Kind $Kind
    $body = [regex]::Match($html, '<main id="main">(.*)</main>', 'Singleline').Groups[1].Value
    $text = [System.Net.WebUtility]::HtmlDecode(($body -replace '<[^>]+>', ' '))
    $mdWords = @([regex]::Matches((Get-Content (Join-Path $script:root "tests/report/$Name.md") -Raw -Encoding UTF8), '\w+') | ForEach-Object { $_.Value })
    # The eyebrow names the tool and the kind of report; everything else comes from the Markdown.
    $extra = @('avd', 'current', 'state', 'Deployment', 'validator', 'Collector')
    $added = @([regex]::Matches($text, '\w+') | ForEach-Object { $_.Value } | Where-Object { $mdWords -cnotcontains $_ -and $extra -cnotcontains $_ } | Sort-Object -Unique)
    $added | Should -BeNullOrEmpty
  }
}

Describe 'Get-AvdcsMermaidTheme' {
  It 'takes every color from the design system tokens, in both themes' {
    $light = Get-AvdcsDesignToken -Css $script:css -Theme light
    $dark = Get-AvdcsDesignToken -Css $script:css -Theme dark
    $light['accent'] | Should -Be '#0b7a6e'
    $dark['accent'] | Should -Be '#3cc8b4'
    foreach ($theme in 'light', 'dark') {
      $tokens = Get-AvdcsDesignToken -Css $script:css -Theme $theme
      $values = @($tokens.Values)
      $m = Get-AvdcsMermaidTheme -Css $script:css -Theme $theme
      foreach ($line in @($m.ClassDefs) + @($m.BrokenLink)) {
        foreach ($c in [regex]::Matches($line, '#[0-9a-f]{3,8}')) { $values | Should -Contain $c.Value }
      }
      $init = ($m.Init -replace '^%%\{init: ', '' -replace '\}%%$', '') | ConvertFrom-Json
      foreach ($p in $init.themeVariables.PSObject.Properties) {
        if ($p.Value -is [string]) { $values | Should -Contain $p.Value }
      }
      $init.themeVariables.background | Should -Be $tokens['bg']
    }
  }

  It 'keeps quotes out of the init directive, and fonts and shapes in the page config' {
    $m = Get-AvdcsMermaidTheme -Css $script:css -Theme light
    $m.Init | Should -Not -Match "['\\]"
    $cfg = $m.Config | ConvertFrom-Json
    $cfg.securityLevel | Should -Be 'strict'
    $cfg.themeVariables.fontFamily | Should -Match '^"Source Sans 3"'
    $cfg.themeCSS | Should -Match '\.node rect\{rx:8px;ry:8px\}\.cluster rect\{rx:14px;ry:14px\}'
    @($m.ClassDefs) | Should -Be @(
      'classDef resource fill:#ffffff,stroke:#b8c3c5,color:#0f1c1e,stroke-width:1px'
      'classDef hub fill:#e1f2ef,stroke:#0b7a6e,color:#0f1c1e,stroke-width:1.5px'
      'classDef spoke fill:#edf1f1,stroke:#b8c3c5,color:#0f1c1e,stroke-width:1px'
      'classDef avd fill:#e4edfb,stroke:#1d4785,color:#1d4785,stroke-width:1px'
      'classDef broken fill:#fbe7e7,stroke:#b42323,color:#b42323,stroke-width:1.5px,stroke-dasharray:5 4'
    )
  }
}

Describe 'ConvertTo-AvdcsStatusMarkdown' {
  BeforeAll {
    $script:sampleSnapshot = [ordered]@{
      schema          = 'avd-current-state-facts/v1'
      estate          = 'est-0a1b2c3d'
      generatedUtc    = '2026-11-09T14:00:00Z'
      planesCollected = [ordered]@{
        azure            = @{ status = 'collected' }
        entra            = @{ status = 'collected' }
        intune           = @{ status = 'collected' }
        m365             = @{ status = 'partial'; reason = 'teams-ps-unavailable' }
        'power-platform' = @{ status = 'skipped'; reason = 'not-selected' }
      }
      subscriptions   = @(
        [ordered]@{
          id        = 'sub-11223344'
          hostPools = @(
            [ordered]@{
              id               = 'hp-aabbccdd'
              type             = 'Pooled'
              loadBalancerType = 'BreadthFirst'
              sessionHosts     = @{ total = 4; byStatus = @{ Available = 4; Unavailable = 0 } }
            }
          )
        }
      )
      validations     = @()
    }
    $script:sampleAssessment = [ordered]@{
      schema    = 'avd-assessment/v1'
      estate    = 'est-0a1b2c3d'
      planes    = [ordered]@{
        azure            = @{ checks = 10; assessed = 10; score = 0.95; gap = 0; warn = 1 }
        entra            = @{ checks = 4; assessed = 4; score = 1.0; gap = 0; warn = 0 }
        intune           = @{ checks = 3; assessed = 3; score = 1.0; gap = 0; warn = 0 }
        m365             = @{ checks = 2; assessed = 1; score = 0.8; gap = 0; warn = 1 }
        'power-platform' = @{ checks = 2; assessed = 0; score = $null; gap = 0; warn = 0 }
      }
      pillars   = @(
        @{ pillar = 'reliability'; checks = 10; assessed = 10; coverage = 1.0; score = 0.95 }
      )
      results   = @(
        @{ check = 'asm-files-zone-redundant'; outcome = 'warn'; subjects = @(@{ id = 'st-12345678' }) }
      )
      decisions = @(
        @{ decision = 'hostPool.type'; readiness = 'decidable'; status = 'supported' }
      )
    }
  }

  It 'renders five control planes, pillars, findings, decisions and host pools into Markdown and strict-CSP HTML' {
    $md = ConvertTo-AvdcsStatusMarkdown -Snapshot $script:sampleSnapshot -Assessment $script:sampleAssessment
    ($md -join "`n") | Should -Match '\*\*Overall: READY WITH WARNINGS\*\*'
    ($md -join "`n") | Should -Match '\| `azure` \| collected \| 10 / 10 \| 95% \| WARN \|'
    ($md -join "`n") | Should -Match '\| `m365` \| partial \(teams-ps-unavailable\) \| 1 / 2 \| 80% \| WARN \|'
    ($md -join "`n") | Should -Match '\| WARN \| `asm-files-zone-redundant` \| `st-12345678` \|'
    ($md -join "`n") | Should -Match '\| `hp-aabbccdd` \| `sub-11223344` \| Pooled \| BreadthFirst \| 4 \| 4 \| PASS \|'

    $html = ConvertTo-AvdcsReportHtml -Markdown $md -Asset $script:asset -Kind 'Estate status'
    $html | Should -Match '<title>AVD Estate Status \| avd-current-state</title>'
    $html | Should -Match '<div class="verdict v-caution" role="status"><span><span class="lbl">Overall</span><br>READY WITH WARNINGS</span></div>'
    $html | Should -Not -Match '<script'
  }

  It 'refuses an invalid snapshot schema or mismatched assessment estate' {
    { ConvertTo-AvdcsStatusMarkdown -Snapshot @{ schema = 'wrong'; estate = 'est-0a1b2c3d' } } | Should -Throw "*avd-current-state-facts/v1*"
    { ConvertTo-AvdcsStatusMarkdown -Snapshot $script:sampleSnapshot -Assessment @{ schema = 'avd-assessment/v1'; estate = 'est-99999999' } } | Should -Throw "*another estate*"
  }

  It 'accepts C11 loadBalancer, sessionHosts.status and sessionHosts.available field names from live collector runs' {
    $c11Snap = @{
      schema        = 'avd-estate-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-11-09T18:00:00Z'
      subscriptions = @(
        @{
          id        = 'sub-11223344'
          hostPools = @(
            @{
              id           = 'hp-aabbccdd'
              type         = 'Pooled'
              loadBalancer = 'DepthFirst'
              sessionHosts = @{ total = 2; status = @{ Available = 2; Unavailable = 0 } }
            },
            @{
              id               = 'hp-11223344'
              type             = 'Personal'
              loadBalancerType = 'Persistent'
              sessionHosts     = @{ total = 1; available = 1 }
            }
          )
        }
      )
    }
    $md = ConvertTo-AvdcsStatusMarkdown -Snapshot $c11Snap
    ($md -join "`n") | Should -Match '\| `hp-aabbccdd` \| `sub-11223344` \| Pooled \| DepthFirst \| 2 \| 2 \| PASS \|'
    ($md -join "`n") | Should -Match '\| `hp-11223344` \| `sub-11223344` \| Personal \| Persistent \| 1 \| 1 \| PASS \|'
    ($md -join "`n") | Should -Match '## Report Provenance'
    ($md -join "`n") | Should -Match '\| Redacted \| Yes \|'
    ($md -join "`n") | Should -Match '\*\*Report Complete\*\*'
  }
}

Describe 'Format-AvdcsProvenanceMarkdown' {
  It 'renders structured provenance fields and Report Complete trailer into Markdown and strict-CSP HTML' {
    $prov = Format-AvdcsProvenanceMarkdown `
      -ScriptName 'avd_current_state_collector.ps1' `
      -StartUtc '2026-12-21T15:00:00Z' `
      -EndUtc '2026-12-21T15:00:12Z' `
      -ElapsedSeconds 12.345 `
      -PowerShellVersion '7.7.1' `
      -PowerShellEdition 'Core' `
      -ExecutionHost 'Local' `
      -Cloud 'commercial' `
      -Planes @('azure', 'entra') `
      -AzModuleSummary 'Az.Accounts 3.0.0; Az.Resources 7.0.0' `
      -WarningCount 0 `
      -Redacted $false
    $mdText = $prov -join "`n"
    $mdText | Should -Match '## Report Provenance'
    $mdText | Should -Match '\| Script \| `avd_current_state_collector\.ps1` \|'
    $mdText | Should -Match '\| Elapsed \| 12\.35s \|'
    $mdText | Should -Match '\| PowerShell \| 7\.7\.1 \(Core\) \|'
    $mdText | Should -Match '\| Execution Host \| Local \|'
    $mdText | Should -Match '\| Cloud \| `commercial` \|'
    $mdText | Should -Match '\| Warnings \| 0 \|'
    $mdText | Should -Match '\| Redacted \| No \|'
    $mdText | Should -Match '\*\*Report Complete\*\*'

    $html = ConvertTo-AvdcsReportHtml -Markdown (@('# T', '') + $prov) -Asset $script:asset -Kind 'Collector'
    $html | Should -Match '<h2>Report Provenance</h2>'
    $html | Should -Match '<strong>Report Complete</strong>'
    $html | Should -Not -Match '<script'
  }
}

Describe 'Committed synthetic sample reports (Phase 1.4)' {
  It 'matches the deterministic generator output byte-for-byte' {
    $gen = Join-Path $script:root 'scripts/Build-AvdSampleReports.ps1'
    $gen | Should -Exist
    { & $gen -Root $script:root -Check } | Should -Not -Throw
  }

  It 'ships offline strict-CSP HTML with provenance footer and zero leaks in <File>' -ForEach @(
    @{ File = 'examples/sample-summary.html'; IsRedacted = $false },
    @{ File = 'examples/sample-status-report.html'; IsRedacted = $true }
  ) {
    $path = Join-Path $script:root $File
    $path | Should -Exist
    $html = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false)))

    $html | Should -Not -Match '<script'
    $html | Should -Match ([regex]::Escape("content=""default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"""))
    $html | Should -Not -Match '(src|url\()\s*=?\s*"?https?:'
    $html | Should -Not -Match '<link rel="stylesheet"'
    @([regex]::Matches($html, 'href="(https?://[^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) |
      Should -Be @('https://avd-ops.dev/', 'https://prignano.ai/')

    $html | Should -Match '<h2>Report Provenance</h2>'
    $html | Should -Match '<td>Version</td><td><code>synthetic-sample</code></td>'
    $html | Should -Match '<strong>Report Complete</strong>'
    $html | Should -Match '\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z'
    $html | Should -Not -Match '\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b'
    $html | Should -Not -Match '(?i)C:\\Users\\|/home/'

    $guids = @([regex]::Matches($html, '\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b') | ForEach-Object { $_.Value })
    $emails = @([regex]::Matches($html, '\b[\w.+-]+@[\w-]+\.[\w.-]+\b') | ForEach-Object { $_.Value })

    if ($IsRedacted) {
      $guids | Should -BeNullOrEmpty
      $emails | Should -BeNullOrEmpty
      $html | Should -Match '<td>Redacted</td><td>Yes</td>'
    } else {
      @($guids | Where-Object { $_ -notmatch '^00000000-0000-0000-0000-00000000000[0-2]$' }) | Should -BeNullOrEmpty
      @($emails | Where-Object { $_ -notmatch '@contoso\.com$' }) | Should -BeNullOrEmpty
    }
  }

  It 'ships offline strict-CSP HTML with provenance, private banner, and zero leaks in examples/sample-as-built.html' {
    $path = Join-Path $script:root 'examples/sample-as-built.html'
    $path | Should -Exist
    $html = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false)))

    $html | Should -Not -Match '<script'
    $html | Should -Match ([regex]::Escape("content=""default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"""))
    $html | Should -Not -Match '(src|url\()\s*=?\s*"?https?:'
    $html | Should -Not -Match '<link rel="stylesheet"'
    @([regex]::Matches($html, 'href="(https?://[^"]+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) |
      Should -Be @('https://avd-ops.dev/', 'https://prignano.ai/')

    $html | Should -Match 'Report Provenance'
    $html | Should -Match '<td>Generator Version</td><td>synthetic-sample</td>'
    $html | Should -Match '<td>Generator PowerShell</td><td>7\.4\.6 \(Core\)</td>'
    $html | Should -Match '<td>Generator Execution Host</td><td>CloudShell</td>'
    $html | Should -Match 'Report Complete'
    $html | Should -Match 'PRIVATE / UNREDACTED'
    $html | Should -Match '\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z'
    $html | Should -Not -Match '(?i)C:\\Users\\|/home/'

    $guids = @([regex]::Matches($html, '\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b') | ForEach-Object { $_.Value })
    @($guids | Where-Object { $_ -notmatch '^00000000-0000-0000-0000-00000000000[0-9]$' }) | Should -BeNullOrEmpty

    $emails = @([regex]::Matches($html, '\b[\w.+-]+@[\w-]+\.[\w.-]+\b') | ForEach-Object { $_.Value })
    @($emails | Where-Object { $_ -notmatch '@contoso\.com$' }) | Should -BeNullOrEmpty

    $ips = @([regex]::Matches($html, '\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b') | ForEach-Object { $_.Value } | Sort-Object -Unique)
    $allowedIpRe = '^(0\.0\.0\.0|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(1[6-9]|2\d|3[0-1])\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|192\.0\.2\.\d{1,3}|198\.51\.100\.\d{1,3}|203\.0\.113\.\d{1,3})$'
    @($ips | Where-Object { $_ -notmatch $allowedIpRe }) | Should -BeNullOrEmpty

    Import-Module (Join-Path $script:root 'lib/AvdAsBuilt.psm1') -Force
    $exempt = New-Object 'System.Collections.Generic.List[string]'
    $exempt.Add($script:asset.MarkUri)
    foreach ($fm in [regex]::Matches($script:asset.Css, 'data:font/woff2;base64,[A-Za-z0-9+/=]+')) {
      $exempt.Add($fm.Value)
    }
    @(Test-AvdAsBuiltTextSecrets -Text $html -ExemptLiterals $exempt.ToArray() -DecodeHtml) | Should -BeNullOrEmpty
  }
}

Describe 'As-Built shell helpers and legacy CSS isolation' {
  It 'exports ConvertTo-AvdcsEscaped with opt-in -EscapeSingleQuote preserving default 4-char behavior' {
    ConvertTo-AvdcsEscaped -Text "a<b>c&d`"e'f" | Should -Be "a&lt;b&gt;c&amp;d&quot;e'f"
    ConvertTo-AvdcsEscaped -Text "a<b>c&d`"e'f" -EscapeSingleQuote | Should -Be 'a&lt;b&gt;c&amp;d&quot;e&#39;f'
  }

  It 'keeps legacy Asset.Css free of As-Built selectors so existing HTML stays byte-identical' {
    $script:asset.Css | Should -Not -Match '\.ab-layout|\.ab-toc|details\.ab-sec'
    $abCss = Get-AvdcsAsBuiltCss -Root $script:root
    $abCss | Should -Match '\.ab-layout'
    $abCss | Should -Match '\.ab-toc'
    $shell = ConvertTo-AvdcsAsBuiltShellHtml -Title 'Test As-Built' -Kind 'As-Built' -Asset $script:asset -TocHtml '<nav class="ab-toc"></nav>' -BodyHtml '<p>ok</p>' -ExtraCss $abCss
    $shell | Should -Not -Match '<script'
    $shell | Should -Match ([regex]::Escape("content=""default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"""))
    $shell | Should -Match '\.ab-layout'
    $shell | Should -Match 'See, then act'
    $shell | Should -Match 'Read-only community tool\. Use at your own risk\. No warranty\.'
    $shell | Should -Not -Match 'Deploy quietly'
    $shell | Should -Not -Match 'Not for production'
  }
}

Describe 'Get-AvdcsDisclaimer' {
  It 'returns validated readonly profile fields and fails closed when missing or invalid (even after a warm call)' {
    $warm = Get-AvdcsDisclaimer -Root $script:root
    $warm.Tagline | Should -Be 'See, then act'
    $warm.SummaryLong | Should -Be 'Read-only community tool. Use at your own risk. No warranty.'
    $warm.ContributeUrl | Should -Match '^https://'

    $emptyRoot = Join-Path $TestDrive 'no-disclaimer'
    $null = New-Item -ItemType Directory -Path $emptyRoot -Force
    { Get-AvdcsDisclaimer -Root $emptyRoot } | Should -Throw '*Disclaimer file not found*'

    $badRoot = Join-Path $TestDrive 'bad-disclaimer'
    $badAssets = Join-Path $badRoot 'site/assets'
    $null = New-Item -ItemType Directory -Path $badAssets -Force
    $badPath = Join-Path $badAssets 'disclaimer.json'

    [System.IO.File]::WriteAllText($badPath, '{not json', (New-Object System.Text.UTF8Encoding($false)))
    { Get-AvdcsDisclaimer -Root $badRoot } | Should -Throw '*Failed to parse*'

    $httpObj = @{
      schemaVersion = 2
      tagline = 'See, then act'
      contributeUrl = 'http://insecure.example/'
      profiles = @{
        readonly = @{
          summaryLong = 'Read-only community tool. Use at your own risk. No warranty.'
          summaryShort = 'Use at your own risk'
          oneLine = 'Read-only community tool'
          affiliation = 'a'
          scope = 's'
          warranty = 'w'
          dataHandling = 'd'
          dataHandlingUnredacted = 'du'
          contribute = 'c'
        }
      }
    }
    [System.IO.File]::WriteAllText($badPath, ($httpObj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    { Get-AvdcsDisclaimer -Root $badRoot } | Should -Throw '*https://*'

    $httpObj.contributeUrl = 'https://avd-ops.dev/'
    $httpObj.profiles.readonly.oneLine = "bad`nline"
    [System.IO.File]::WriteAllText($badPath, ($httpObj | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    { Get-AvdcsDisclaimer -Root $badRoot } | Should -Throw '*control characters*'
  }
}

