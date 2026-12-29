<#
    Branded HTML copies of the reports the scripts write (validation-report.md, summary.md) and the avd-ops
    look for Mermaid diagrams, both built from the pinned design system copy in site/assets/.

    Read-only community tool, provided as is without warranty (MIT License,
    see LICENSE); not affiliated with the author's employer or Microsoft.

    An HTML report is one file: the design system's stylesheets, its fonts and the mark are inlined, it has
    no script, and its Content-Security-Policy allows nothing from the network, so it opens offline from
    Cloud Shell, Windows or macOS and prints to PDF. It shows exactly what the Markdown report holds, no more.
    Get-AvdcsReportAsset reads the files; the other functions are pure. Windows PowerShell 5.1 and
    PowerShell 7.
#>

Set-StrictMode -Version Latest

# Case-sensitive: the scripts write results in capitals, and "Info" or "Skip" in a data column is not a result.
$script:Results = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
foreach ($r in 'FAIL', 'WARN', 'PASS', 'INFO', 'SKIP') { $script:Results[$r] = 'r-' + $r.ToLowerInvariant() }
$script:Verdicts = @{ 'READY' = 'v-good'; 'READY WITH WARNINGS' = 'v-caution'; 'NOT READY' = 'v-bad' }
$script:Csp = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"

function Get-AvdcsReportAsset {
    <#
    .SYNOPSIS
        Reads the pinned design system copy and the report layout into one stylesheet, with each font as a
        data URI, and the mark as a data URI. Returns $null when a file is missing (a copy of a script on
        its own has no site/ or lib/ beside it), so the caller writes only the Markdown report.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    # .NET reads resolve against the process folder, not the PowerShell location, so resolve -Root first.
    $resolved = Resolve-Path -LiteralPath $Root -ErrorAction SilentlyContinue
    if (-not $resolved) { return $null }
    $Root = $resolved.ProviderPath
    $assets = Join-Path $Root 'site/assets'
    $files = @((Join-Path $assets 'avd-ops.css'), (Join-Path $assets 'avd-ops-shell.css'), (Join-Path $Root 'lib/report/report.css'), (Join-Path $assets 'brand/mark.svg'))
    foreach ($f in $files) { if (-not (Test-Path -LiteralPath $f)) { return $null } }
    $tokens = [System.IO.File]::ReadAllText($files[0])
    $fontRefs = [regex]::Matches($tokens, 'url\("(fonts/[a-z0-9-]+\.woff2)"\)')
    foreach ($m in $fontRefs) {
        $path = Join-Path $assets $m.Groups[1].Value
        if (-not (Test-Path -LiteralPath $path)) { return $null }
        $uri = 'data:font/woff2;base64,' + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($path))
        $tokens = $tokens.Replace($m.Value, 'url("' + $uri + '")')
    }
    $version = ''
    $v = [regex]::Match($tokens, 'avd-ops design system v(\d+\.\d+\.\d+)')
    if ($v.Success) { $version = $v.Groups[1].Value }
    $rawCss = $tokens + "`n" + [System.IO.File]::ReadAllText($files[1]) + "`n" + [System.IO.File]::ReadAllText($files[2])
    $cleanCss = [regex]::Replace(
        $rawCss,
        '(?s)("(?:\\.|[^"\\])*"|''(?:\\.|[^''\\])*'')|/\*.*?\*/',
        { param($m) if ($m.Groups[1].Success) { $m.Groups[1].Value } else { '' } }
    ).Trim()
    $headerComment = if ($version) { "/* avd-ops design system v$version (inlined) */`n" } else { "/* avd-ops design system (inlined) */`n" }
    @{
        Css     = $headerComment + $cleanCss
        MarkUri = 'data:image/svg+xml;base64,' + [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($files[3]))
        Version = $version
        Root    = $Root
    }
}

function Get-AvdcsDisclaimer {
    <#
    .SYNOPSIS
        Loads and validates a disclaimer profile from site/assets/disclaimer.json.
        Fails closed if the file or required fields are missing or malformed.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Root = (Split-Path -Parent $PSScriptRoot),
        [ValidateNotNullOrEmpty()][string]$ProfileName = 'readonly'
    )
    $path = Join-Path $Root 'site/assets/disclaimer.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Disclaimer file not found: $path"
    }
    try {
        $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        $json = $raw | ConvertFrom-Json
    } catch {
        throw "Failed to parse disclaimer file '$path': $($_.Exception.Message)"
    }
    if ($null -eq $json) {
        throw "Disclaimer file '$path' parsed to null."
    }
    $svProp = $json.PSObject.Properties['schemaVersion']
    $svVal = if ($null -ne $svProp) { $svProp.Value } else { $null }
    $svIsNum = ($svVal -is [int]) -or ($svVal -is [long]) -or ($svVal -is [double]) -or ($svVal -is [decimal])
    if (-not $svIsNum -or [double]$svVal -lt 2) {
        throw "Disclaimer file '$path' must declare numeric schemaVersion >= 2."
    }

    $getReq = {
        param([object]$Obj, [string]$Name, [string]$Label, [switch]$SingleLine)
        if ($null -eq $Obj) { throw "Disclaimer file '$path' is missing object for '$Label'." }
        $prop = $Obj.PSObject.Properties[$Name]
        if ($null -eq $prop -or -not ($prop.Value -is [string]) -or [string]::IsNullOrWhiteSpace($prop.Value)) {
            throw "Disclaimer file '$path' is missing non-empty string '$Label'."
        }
        if ($SingleLine -and $prop.Value -match '[\x00-\x1F\x7F]') {
            throw "Disclaimer file '$path' contains control characters in single-line field '$Label'."
        }
        return [string]$prop.Value
    }

    $tagline = & $getReq $json 'tagline' 'tagline' -SingleLine
    $contributeUrl = & $getReq $json 'contributeUrl' 'contributeUrl' -SingleLine
    if ($contributeUrl -notmatch '^https://\S+$') {
        throw "Disclaimer file '$path' has invalid contributeUrl (must start with https://)."
    }

    $profilesProp = $json.PSObject.Properties['profiles']
    if ($null -eq $profilesProp -or $null -eq $profilesProp.Value) {
        throw "Disclaimer file '$path' is missing 'profiles' object."
    }
    $profileProp = $profilesProp.Value.PSObject.Properties[$ProfileName]
    if ($null -eq $profileProp -or $null -eq $profileProp.Value) {
        throw "Disclaimer file '$path' is missing profile '$ProfileName'."
    }
    $p = $profileProp.Value

    $summaryLong = & $getReq $p 'summaryLong' "profiles.$ProfileName.summaryLong" -SingleLine
    $summaryShort = & $getReq $p 'summaryShort' "profiles.$ProfileName.summaryShort" -SingleLine
    $oneLine = & $getReq $p 'oneLine' "profiles.$ProfileName.oneLine" -SingleLine
    $affiliation = & $getReq $p 'affiliation' "profiles.$ProfileName.affiliation"
    $scope = & $getReq $p 'scope' "profiles.$ProfileName.scope"
    $warranty = & $getReq $p 'warranty' "profiles.$ProfileName.warranty"
    $contribute = & $getReq $p 'contribute' "profiles.$ProfileName.contribute"

    $dataHandling = ''
    $dataHandlingUnredacted = ''
    if ($ProfileName -eq 'readonly') {
        $dataHandling = & $getReq $p 'dataHandling' "profiles.$ProfileName.dataHandling"
        $dataHandlingUnredacted = & $getReq $p 'dataHandlingUnredacted' "profiles.$ProfileName.dataHandlingUnredacted"
    } else {
        $dhProp = $p.PSObject.Properties['dataHandling']
        if ($null -ne $dhProp -and $dhProp.Value -is [string]) { $dataHandling = [string]$dhProp.Value }
        $dhuProp = $p.PSObject.Properties['dataHandlingUnredacted']
        if ($null -ne $dhuProp -and $dhuProp.Value -is [string]) { $dataHandlingUnredacted = [string]$dhuProp.Value }
    }

    [pscustomobject]@{
        Tagline                = $tagline
        SummaryLong            = $summaryLong
        SummaryShort           = $summaryShort
        OneLine                = $oneLine
        Affiliation            = $affiliation
        Scope                  = $scope
        Warranty               = $warranty
        DataHandling           = $dataHandling
        DataHandlingUnredacted = $dataHandlingUnredacted
        Contribute             = $contribute
        ContributeUrl          = $contributeUrl
    }
}

function ConvertTo-AvdcsHtmlText {
    # Escapes a Markdown line's text, then applies the inline marks the reports use: **bold**, *italic*, `code`.
    # Code spans are cut out first, so an asterisk inside one (a wildcard such as *.wvd.microsoft.com) stays.
    param([string]$Text)
    $parts = [regex]::Split($Text, '(`[^`]+`)')
    $sb = New-Object System.Text.StringBuilder
    foreach ($part in $parts) {
        if ($part.Length -ge 2 -and $part.StartsWith('`') -and $part.EndsWith('`')) {
            [void]$sb.Append('<code>' + (ConvertTo-AvdcsEscaped $part.Substring(1, $part.Length - 2)) + '</code>')
            continue
        }
        $t = ConvertTo-AvdcsEscaped $part
        $t = [regex]::Replace($t, '\*\*(.+?)\*\*', '<strong>$1</strong>')
        $t = [regex]::Replace($t, '(?<![\w*])\*([^*\s][^*]*?)\*(?![\w*])', '<em>$1</em>')
        [void]$sb.Append($t)
    }
    $sb.ToString()
}

function ConvertTo-AvdcsEscaped {
    param(
        [AllowEmptyString()][AllowNull()][string]$Text,
        [switch]$EscapeSingleQuote
    )
    if ($null -eq $Text) { return '' }
    $escaped = $Text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
    if ($EscapeSingleQuote) { $escaped = $escaped.Replace("'", '&#39;') }
    return $escaped
}

function Split-AvdcsTableRow {
    # Splits "| a | b \| c |" into cells; an escaped pipe stays inside its cell.
    param([string]$Line)
    $inner = $Line.Trim()
    if ($inner.StartsWith('|')) { $inner = $inner.Substring(1) }
    if ($inner.EndsWith('|') -and -not $inner.EndsWith('\|')) { $inner = $inner.Substring(0, $inner.Length - 1) }
    , @([regex]::Split($inner, '(?<!\\)\|') | ForEach-Object { $_.Trim().Replace('\|', '|') })
}

function ConvertTo-AvdcsTableHtml {
    param([string[]]$Rows)
    $head = Split-AvdcsTableRow $Rows[0]
    $body = @($Rows | Select-Object -Skip 2 | ForEach-Object { , (Split-AvdcsTableRow $_) })
    # A column of whole numbers aligns right; a column of results only is as narrow as its pills.
    $numeric = @()
    $resultCol = @()
    for ($c = 0; $c -lt $head.Count; $c++) {
        $cells = @($body | ForEach-Object { if ($c -lt $_.Count) { $_[$c] } })
        $numeric += ($cells.Count -gt 0) -and -not @($cells | Where-Object { $_ -notmatch '^\d+$' }).Count
        $resultCol += ($cells.Count -gt 0) -and -not @($cells | Where-Object { -not $script:Results.ContainsKey($_) }).Count
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('<div class="tbl"><table><thead><tr>')
    for ($c = 0; $c -lt $head.Count; $c++) {
        $cls = ''
        if ($numeric[$c]) { $cls = ' class="num"' } elseif ($resultCol[$c]) { $cls = ' class="fit"' }
        [void]$sb.Append("<th scope=""col""$cls>" + (ConvertTo-AvdcsHtmlText $head[$c]) + '</th>')
    }
    [void]$sb.Append('</tr></thead><tbody>')
    foreach ($row in $body) {
        [void]$sb.Append('<tr>')
        for ($c = 0; $c -lt $row.Count; $c++) {
            $cell = $row[$c]
            if ($script:Results.ContainsKey($cell)) {
                [void]$sb.Append('<td><span class="res ' + $script:Results[$cell] + '">' + $cell + '</span></td>')
            } elseif ($c -lt $numeric.Count -and $numeric[$c]) {
                [void]$sb.Append('<td class="num">' + $cell + '</td>')
            } else {
                [void]$sb.Append('<td>' + (ConvertTo-AvdcsHtmlText $cell) + '</td>')
            }
        }
        [void]$sb.Append('</tr>')
    }
    [void]$sb.Append('</tbody></table></div>')
    $sb.ToString()
}

function ConvertTo-AvdcsReportHtml {
    <#
    .SYNOPSIS
        Turns one of the scripts' Markdown reports into a one-file HTML page in the avd-ops look. Reads the
        Markdown the scripts write (headings, label lines, tables, lists, quotes, rules); the result word
        in a table cell becomes a pill and the "Overall" line a verdict banner, always with the word.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string[]]$Markdown,
        [Parameter(Mandatory = $true)][hashtable]$Asset,
        [Parameter(Mandatory = $true)][string]$Kind
    )
    # Split multi-line entries (e.g., collector warnings) into single lines so block loops stay consistent with Get-Content and always advance.
    $flatLines = New-Object System.Collections.Generic.List[string]
    foreach ($entry in $Markdown) {
        if ($null -eq $entry) { [void]$flatLines.Add(''); continue }
        foreach ($part in ($entry -split "`r?`n")) { [void]$flatLines.Add($part) }
    }
    $Markdown = $flatLines.ToArray()
    $title = 'Report'
    $out = New-Object System.Text.StringBuilder
    $i = 0
    $n = $Markdown.Count
    while ($i -lt $n) {
        $line = $Markdown[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { $i++; continue }
        if ($line -match '^(#{1,4}) (.+)$') {
            $level = $Matches[1].Length
            $text = $Matches[2]
            if ($level -eq 1) {
                $title = $text
                [void]$out.Append('<p class="eyebrow">avd-current-state &middot; ' + (ConvertTo-AvdcsHtmlText $Kind) + '</p>')
            }
            [void]$out.Append("<h$level>" + (ConvertTo-AvdcsHtmlText $text) + "</h$level>")
            $i++; continue
        }
        if ($line -match '^\*\*Overall: (.+)\*\*$') {
            $word = $Matches[1]
            $cls = 'v-caution'
            if ($script:Verdicts.ContainsKey($word)) { $cls = $script:Verdicts[$word] }
            [void]$out.Append('<div class="verdict ' + $cls + '" role="status"><span><span class="lbl">Overall</span><br>' + (ConvertTo-AvdcsHtmlText $word) + '</span></div>')
            $i++; continue
        }
        # Two or more label lines in a row are run details; a single one ("**Important:** ...") is prose.
        if ($line -match '^\*\*[^*]+:\*\* ' -and $i + 1 -lt $n -and $Markdown[$i + 1] -match '^\*\*[^*]+:\*\* ') {
            [void]$out.Append('<dl class="run">')
            while ($i -lt $n -and $Markdown[$i] -match '^\*\*([^*]+):\*\* (.*)$') {
                [void]$out.Append('<dt>' + (ConvertTo-AvdcsHtmlText $Matches[1]) + '</dt><dd>' + (ConvertTo-AvdcsHtmlText $Matches[2]) + '</dd>')
                $i++
            }
            [void]$out.Append('</dl>')
            continue
        }
        if ($line -match '^-{3,}$') { [void]$out.Append('<hr>'); $i++; continue }
        if ($line.StartsWith('|')) {
            $rows = New-Object System.Collections.Generic.List[string]
            while ($i -lt $n -and $Markdown[$i].StartsWith('|')) { $rows.Add($Markdown[$i]); $i++ }
            if ($rows.Count -ge 2 -and $rows[1] -match '^\|(\s*:?-+:?\s*\|)+\s*$') {
                [void]$out.Append((ConvertTo-AvdcsTableHtml $rows.ToArray()))
            } else {
                # Not a table: keep every line as text rather than drop it.
                foreach ($r in $rows) { [void]$out.Append('<p>' + (ConvertTo-AvdcsHtmlText $r) + '</p>') }
            }
            continue
        }
        if ($line.StartsWith('>')) {
            [void]$out.Append('<blockquote>')
            while ($i -lt $n -and $Markdown[$i].StartsWith('>')) {
                [void]$out.Append('<p>' + (ConvertTo-AvdcsHtmlText ($Markdown[$i] -replace '^>\s?', '')) + '</p>')
                $i++
            }
            [void]$out.Append('</blockquote>')
            continue
        }
        if ($line -match '^(- |\d+\. )') {
            $tag = 'ul'
            $item = '^- (.*)$'
            if ($line -match '^\d+\. ') { $tag = 'ol'; $item = '^\d+\. (.*)$' }
            [void]$out.Append("<$tag>")
            while ($i -lt $n -and $Markdown[$i] -match $item) {
                [void]$out.Append('<li>' + (ConvertTo-AvdcsHtmlText $Matches[1]) + '</li>')
                $i++
            }
            [void]$out.Append("</$tag>")
            continue
        }
        [void]$out.Append('<p>' + (ConvertTo-AvdcsHtmlText $line) + '</p>')
        $i++
    }

    $d = if ($Asset.ContainsKey('Root') -and -not [string]::IsNullOrWhiteSpace([string]$Asset.Root)) { Get-AvdcsDisclaimer -Root ([string]$Asset.Root) } else { Get-AvdcsDisclaimer }
    $commentNotice = ($d.OneLine -replace '--', '-' -replace '>', '')
    $taglineEsc = ConvertTo-AvdcsEscaped -Text $d.Tagline
    $summaryLongEsc = ConvertTo-AvdcsEscaped -Text $d.SummaryLong
    $summaryShortEsc = ConvertTo-AvdcsEscaped -Text $d.SummaryShort
    $affiliationEsc = ConvertTo-AvdcsEscaped -Text $d.Affiliation
    $scopeEsc = ConvertTo-AvdcsEscaped -Text $d.Scope
    $warrantyEsc = ConvertTo-AvdcsEscaped -Text $d.Warranty
    $dataHandlingEsc = ConvertTo-AvdcsEscaped -Text $d.DataHandling
    $docTitle = (ConvertTo-AvdcsHtmlText ($title -replace '\*', '')) + ' | avd-current-state'
    $lines = @(
        '<!doctype html>'
        '<!-- avd-current-state report in the avd-ops look (design system ' + $Asset.Version + '). ' + $commentNotice + ' -->'
        '<html lang="en">'
        '<head>'
        '<meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">'
        '<meta http-equiv="Content-Security-Policy" content="' + $script:Csp + '">'
        '<meta name="color-scheme" content="light dark">'
        "<title>$docTitle</title>"
        '<link rel="icon" href="' + $Asset.MarkUri + '">'
        '<style>'
        $Asset.Css
        '</style>'
        '</head>'
        '<body class="shell report">'
        '<header class="bar"><div class="bar-in"><a class="brand" href="https://avd-ops.dev/"><img class="mark" src="' + $Asset.MarkUri + '" alt="" width="44" height="44"><span class="name"><span class="word">avd-ops</span><span class="tag">' + $taglineEsc + '</span></span></a><span class="what">avd-current-state</span></div></header>'
        '<details class="notice"><summary><strong class="long">' + $summaryLongEsc + '</strong><strong class="short">' + $summaryShortEsc + '</strong><span class="more">Read the notice</span></summary>'
        '<div class="full"><ul><li>' + $affiliationEsc + '</li>'
        '<li>' + $scopeEsc + '</li>'
        '<li>' + $warrantyEsc + '</li>'
        '<li>' + $dataHandlingEsc + '</li></ul></div></details>'
        '<div class="layout solo"><main id="main"><div class="col">'
        $out.ToString()
        '</div></main></div>'
        '<footer class="foot"><div class="in"><p>Written by avd-current-state, part of the avd-ops family. The scripts only read; nothing in Azure was changed.</p>'
        '<p>Every repo is open source, under MIT unless a folder says otherwise. Azure, Azure Virtual Desktop, Microsoft Entra, Intune and FSLogix are trademarks of Microsoft.</p>'
        '<p class="credit">A <a href="https://prignano.ai/">prignano.ai</a> production</p></div></footer>'
        '</body>'
        '</html>'
    )
    $lines -join "`n"
}

function Get-AvdcsDesignToken {
    <#
    .SYNOPSIS
        Reads the color tokens of avd-ops.css for one theme: the first :root block for light, the
        :root[data-theme="dark"] block for dark. Returns a hashtable of token name (without --) to value.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)][string]$Css,
        [ValidateSet('light', 'dark')][string]$Theme = 'light'
    )
    $pattern = '(?m)^:root\{([^}]*)\}'
    if ($Theme -eq 'dark') { $pattern = ':root\[data-theme="dark"\]\{([^}]*)\}' }
    $block = [regex]::Match($Css, $pattern)
    if (-not $block.Success) { throw "No $Theme token block in the design system stylesheet." }
    $tokens = @{}
    foreach ($m in [regex]::Matches($block.Groups[1].Value, '--([a-z0-9-]+):\s*([^;]+);')) { $tokens[$m.Groups[1].Value] = $m.Groups[2].Value.Trim() }
    $tokens
}

function Get-AvdcsMermaidTheme {
    <#
    .SYNOPSIS
        The avd-ops look for a Mermaid flowchart in one theme, from the design system's tokens.
        Init: an init directive with the colors and spacing, for a .mmd file read anywhere (GitHub included).
        Config: the JSON for mermaid.initialize() on a page we render (estate.html), which adds the fonts and
        the shapes (8px nodes like the cards, 14px containers); Mermaid's init directive turns quotes inside
        a value into a broken config, so fonts and CSS travel only this way. The page loads the fonts before
        it renders, or Mermaid measures labels in a fallback font and cuts them off.
        ClassDefs: one line per node class; Styles: the same strings for "style <id> ..." lines, because a
        class on a subgraph doesn't apply its fill in Mermaid 11 (docs/diagram-spec.md section 5.3).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$Css,
        [ValidateSet('light', 'dark')][string]$Theme = 'light'
    )
    $t = Get-AvdcsDesignToken -Css $Css -Theme $Theme
    $vars = [ordered]@{
        darkMode            = ($Theme -eq 'dark')
        background          = $t['bg']
        primaryColor        = $t['surface']
        primaryTextColor    = $t['fg']
        primaryBorderColor  = $t['line-strong']
        secondaryColor      = $t['sunken']
        tertiaryColor       = $t['bg']
        lineColor           = $t['muted']
        textColor           = $t['fg']
        nodeTextColor       = $t['fg']
        titleColor          = $t['fg']
        clusterBkg          = $t['sunken']
        clusterBorder       = $t['line-strong']
        edgeLabelBackground = $t['surface']
    }
    $flowchart = [ordered]@{ curve = 'basis'; padding = 12; nodeSpacing = 36; rankSpacing = 48 }
    $init = [ordered]@{ theme = 'base'; themeVariables = $vars; flowchart = $flowchart }

    $pageVars = [ordered]@{}
    foreach ($k in $vars.Keys) { $pageVars[$k] = $vars[$k] }
    $pageVars['fontFamily'] = '"Source Sans 3","Segoe UI",system-ui,sans-serif'
    $pageVars['fontSize'] = '15px'
    $themeCss = '.node rect{rx:8px;ry:8px}.cluster rect{rx:14px;ry:14px}' +
        '.cluster-label,.cluster-label span{font-family:"Schibsted Grotesk","Segoe UI",system-ui,sans-serif;font-weight:600}' +
        '.edgeLabel{font-size:13px}'
    $config = [ordered]@{ startOnLoad = $false; securityLevel = 'strict'; theme = 'base'; themeVariables = $pageVars; themeCSS = $themeCss; flowchart = $flowchart }

    $classes = [ordered]@{
        resource = "fill:$($t['surface']),stroke:$($t['line-strong']),color:$($t['fg']),stroke-width:1px"
        hub      = "fill:$($t['accent-soft']),stroke:$($t['accent']),color:$($t['fg']),stroke-width:1.5px"
        spoke    = "fill:$($t['sunken']),stroke:$($t['line-strong']),color:$($t['fg']),stroke-width:1px"
        avd      = "fill:$($t['s-design-bg']),stroke:$($t['s-design-fg']),color:$($t['s-design-fg']),stroke-width:1px"
        broken   = "fill:$($t['bad-soft']),stroke:$($t['bad']),color:$($t['bad']),stroke-width:1.5px,stroke-dasharray:5 4"
    }
    [pscustomobject]@{
        Init       = '%%{init: ' + ($init | ConvertTo-Json -Depth 4 -Compress) + '}%%'
        Config     = ($config | ConvertTo-Json -Depth 4 -Compress)
        ClassDefs  = @($classes.Keys | ForEach-Object { "classDef $_ $($classes[$_])" })
        Styles     = $classes
        BrokenLink = "stroke:$($t['bad']),stroke-width:1.5px,stroke-dasharray:5 4"
    }
}

function Get-AvdcsStatusProp {
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) { return $InputObject[$Name] }
        return $Default
    }
    if ($InputObject -is [string] -or $InputObject -is [ValueType]) { return $Default }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function ConvertTo-AvdcsStatusMarkdown {
    <#
    .SYNOPSIS
        Builds a redacted Markdown status dashboard from a C11 facts snapshot and an optional C21 assessment
        report, ready for ConvertTo-AvdcsReportHtml (-Kind 'Estate status') or a private status issue.
    .DESCRIPTION
        Pure function: reads only the allowlisted fields and pseudonyms already in the C11 and C21 objects.
        Refuses a snapshot without an est-xxxxxxxx pseudonym or a mismatched assessment estate.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][object]$Snapshot,
        [object]$Assessment,
        [string]$ScriptVersion = ''
    )
    if ("$(Get-AvdcsStatusProp $Snapshot 'schema')" -notin @('avd-current-state-facts/v1', 'avd-estate-facts/v1')) {
        throw "The snapshot isn't avd-current-state-facts/v1."
    }
    $estate = "$(Get-AvdcsStatusProp $Snapshot 'estate')"
    if ($estate -cnotmatch '^est-[0-9a-f]{8}$') {
        throw 'The snapshot has no estate pseudonym.'
    }
    if ($null -ne $Assessment) {
        if ("$(Get-AvdcsStatusProp $Assessment 'schema')" -notin @('avd-assessment/v1', 'avd-assessment/v2')) {
            throw "The assessment isn't avd-assessment/v1 or avd-assessment/v2."
        }
        if ("$(Get-AvdcsStatusProp $Assessment 'estate')" -cne $estate) {
            throw "The assessment is for another estate than the snapshot ($estate)."
        }
    }

    $subs = @(Get-AvdcsStatusProp $Snapshot 'subscriptions' @())
    $pools = @(foreach ($s in $subs) {
            $subId = "$(Get-AvdcsStatusProp $s 'id')"
            foreach ($hp in @(Get-AvdcsStatusProp $s 'hostPools' @())) {
                [pscustomobject]@{ SubId = $subId; Pool = $hp }
            }
        })
    $vals = @(Get-AvdcsStatusProp $Snapshot 'validations' @())

    $verdict = 'READY'
    if ($null -ne $Assessment) {
        $results = @(Get-AvdcsStatusProp $Assessment 'results' @())
        $gaps = @($results | Where-Object { "$(Get-AvdcsStatusProp $_ 'outcome')" -eq 'gap' }).Count
        $warns = @($results | Where-Object { "$(Get-AvdcsStatusProp $_ 'outcome')" -eq 'warn' }).Count
        if ($gaps -gt 0) { $verdict = 'NOT READY' }
        elseif ($warns -gt 0) { $verdict = 'READY WITH WARNINGS' }
    } else {
        $valChecks = @(foreach ($v in $vals) { @(Get-AvdcsStatusProp $v 'checks' @()) })
        $fails = @($valChecks | Where-Object { "$(Get-AvdcsStatusProp $_ 'status')" -eq 'FAIL' }).Count
        $warns = @($valChecks | Where-Object { "$(Get-AvdcsStatusProp $_ 'status')" -eq 'WARN' }).Count
        if ($fails -gt 0) { $verdict = 'NOT READY' }
        elseif ($warns -gt 0) { $verdict = 'READY WITH WARNINGS' }
    }

    $genUtc = Get-AvdcsStatusProp $Snapshot 'generatedUtc' ''
    if ($genUtc -is [datetime]) {
        $genUtc = $genUtc.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
    } else {
        $genUtc = "$genUtc"
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# AVD Estate Status')
    $lines.Add('')
    $lines.Add("**Overall: $verdict**")
    $lines.Add('')
    $lines.Add("**Estate:** ``$estate``")
    $lines.Add("**Snapshot (UTC):** $genUtc")
    $lines.Add("**Subscriptions:** $($subs.Count)")
    $lines.Add("**Host pools:** $($pools.Count)")
    $lines.Add('')
    $lines.Add('> Read-only status summary built from redacted C11 facts and C21 assessment outcomes. Contains counts, public enums and keyed HMAC-SHA256 pseudonyms only.')

    # Control planes section
    $lines.Add('')
    $lines.Add('## Control planes')
    $lines.Add('')
    $lines.Add('| Plane | Collection | Assessed | Score | Status |')
    $lines.Add('|---|---|---|---|---|')
    $planesCollected = Get-AvdcsStatusProp $Snapshot 'planesCollected'
    $assessPlanes = if ($null -ne $Assessment) { Get-AvdcsStatusProp $Assessment 'planes' } else { $null }
    foreach ($planeName in @('azure', 'entra', 'intune', 'm365', 'power-platform')) {
        $pcEntry = Get-AvdcsStatusProp $planesCollected $planeName
        $colStatus = if ($null -ne $pcEntry) { "$(Get-AvdcsStatusProp $pcEntry 'status' 'skipped')" } elseif ($planeName -eq 'azure' -and $subs.Count -gt 0) { 'collected' } else { 'skipped' }
        $colReason = if ($null -ne $pcEntry) { "$(Get-AvdcsStatusProp $pcEntry 'reason' '')" } else { '' }
        $colText = if ($colReason) { "$colStatus ($colReason)" } else { $colStatus }

        $ap = Get-AvdcsStatusProp $assessPlanes $planeName
        if ($null -ne $ap) {
            $pChecks = [int](Get-AvdcsStatusProp $ap 'checks' 0)
            $pAssessed = [int](Get-AvdcsStatusProp $ap 'assessed' 0)
            $pScoreRaw = Get-AvdcsStatusProp $ap 'score'
            $pScore = if ($null -ne $pScoreRaw) { '{0:0%}' -f [double]$pScoreRaw } else { 'n/a' }
            $pGap = [int](Get-AvdcsStatusProp $ap 'gap' 0)
            $pWarn = [int](Get-AvdcsStatusProp $ap 'warn' 0)
            $pPill = if ($pGap -gt 0) { 'FAIL' } elseif ($pWarn -gt 0) { 'WARN' } elseif ($pAssessed -gt 0) { 'PASS' } else { 'SKIP' }
            $lines.Add("| ``$planeName`` | $colText | $pAssessed / $pChecks | $pScore | $pPill |")
        } else {
            $pPill = if ($colStatus -eq 'collected') { 'PASS' } elseif ($colStatus -eq 'partial') { 'WARN' } else { 'SKIP' }
            $lines.Add("| ``$planeName`` | $colText | n/a | n/a | $pPill |")
        }
    }

    if ($null -ne $Assessment) {
        $pillars = @(Get-AvdcsStatusProp $Assessment 'pillars' @())
        if ($pillars.Count -gt 0) {
            $lines.Add('')
            $lines.Add('## Well-Architected pillars')
            $lines.Add('')
            $lines.Add('| Pillar | Assessed | Coverage | Score | Status |')
            $lines.Add('|---|---|---|---|---|')
            foreach ($pl in $pillars) {
                $pName = "$(Get-AvdcsStatusProp $pl 'pillar')"
                $pAssessed = [int](Get-AvdcsStatusProp $pl 'assessed' 0)
                $pChecks = [int](Get-AvdcsStatusProp $pl 'checks' 0)
                $pCov = '{0:0%}' -f [double](Get-AvdcsStatusProp $pl 'coverage' 0)
                $sRaw = Get-AvdcsStatusProp $pl 'score'
                $sText = if ($null -ne $sRaw) { '{0:0%}' -f [double]$sRaw } else { 'n/a' }
                $pPill = if ($null -eq $sRaw -or $pAssessed -eq 0) { 'SKIP' } elseif ([double]$sRaw -ge 0.9) { 'PASS' } elseif ([double]$sRaw -ge 0.7) { 'WARN' } else { 'FAIL' }
                $lines.Add("| $pName | $pAssessed / $pChecks | $pCov | $sText | $pPill |")
            }
        }

        $findings = @(@(Get-AvdcsStatusProp $Assessment 'results' @()) | Where-Object { "$(Get-AvdcsStatusProp $_ 'outcome')" -in @('gap', 'warn') })
        $lines.Add('')
        $lines.Add('## Active findings')
        $lines.Add('')
        if ($findings.Count -gt 0) {
            $lines.Add('| Status | Check | Subjects |')
            $lines.Add('|---|---|---|')
            foreach ($f in $findings) {
                $outWord = if ("$(Get-AvdcsStatusProp $f 'outcome')" -eq 'gap') { 'FAIL' } else { 'WARN' }
                $chk = "$(Get-AvdcsStatusProp $f 'check')"
                $subjIds = @(@(Get-AvdcsStatusProp $f 'subjects' @()) | ForEach-Object { "``$(Get-AvdcsStatusProp $_ 'id')``" })
                $subjText = if ($subjIds.Count -gt 0) { $subjIds -join ', ' } else { "``$estate``" }
                $lines.Add("| $outWord | ``$chk`` | $subjText |")
            }
        } else {
            $lines.Add('No active warnings or gaps in the assessed checks.')
        }

        $decisions = @(Get-AvdcsStatusProp $Assessment 'decisions' @())
        if ($decisions.Count -gt 0) {
            $lines.Add('')
            $lines.Add('## Target-state decisions')
            $lines.Add('')
            $lines.Add('| Decision | Readiness | Status |')
            $lines.Add('|---|---|---|')
            foreach ($d in $decisions) {
                $dName = "$(Get-AvdcsStatusProp $d 'decision')"
                $dReadiness = "$(Get-AvdcsStatusProp $d 'readiness')"
                $dStatus = "$(Get-AvdcsStatusProp $d 'status')"
                $dPill = if ($dStatus -eq 'supported') { 'PASS' } elseif ($dStatus -eq 'missing-facts') { 'WARN' } else { 'INFO' }
                $lines.Add("| ``$dName`` | $dReadiness ($dStatus) | $dPill |")
            }
        }
    }

    $lines.Add('')
    $lines.Add('## Host pools')
    $lines.Add('')
    if ($pools.Count -gt 0) {
        $lines.Add('| Host pool | Subscription | Type | Load balancer | Hosts | Available | Status |')
        $lines.Add('|---|---|---|---|---|---|---|')
        foreach ($entry in $pools) {
            $hp = $entry.Pool
            $hpId = "$(Get-AvdcsStatusProp $hp 'id')"
            $hpType = "$(Get-AvdcsStatusProp $hp 'type' 'unknown')"
            $hpLbRaw = Get-AvdcsStatusProp $hp 'loadBalancerType'
            if ($null -eq $hpLbRaw -or "$hpLbRaw" -eq '') { $hpLbRaw = Get-AvdcsStatusProp $hp 'loadBalancer' 'unknown' }
            $hpLb = "$hpLbRaw"
            $sh = Get-AvdcsStatusProp $hp 'sessionHosts'
            $total = [int](Get-AvdcsStatusProp $sh 'total' 0)
            $byStatus = Get-AvdcsStatusProp $sh 'byStatus'
            if ($null -eq $byStatus) { $byStatus = Get-AvdcsStatusProp $sh 'status' }
            $availRaw = Get-AvdcsStatusProp $byStatus 'Available'
            if ($null -eq $availRaw) { $availRaw = Get-AvdcsStatusProp $sh 'available' 0 }
            $avail = [int]$availRaw
            $unavailRaw = Get-AvdcsStatusProp $byStatus 'Unavailable'
            if ($null -eq $unavailRaw) { $unavailRaw = Get-AvdcsStatusProp $sh 'unavailable' 0 }
            $unavail = [int]$unavailRaw
            $hpPill = if ($unavail -gt 0) { 'FAIL' } elseif ($total -eq 0 -or $avail -lt $total) { 'WARN' } else { 'PASS' }
            $lines.Add("| ``$hpId`` | ``$($entry.SubId)`` | $hpType | $hpLb | $total | $avail | $hpPill |")
        }
    } else {
        $lines.Add('No host pools collected in this snapshot.')
    }

    $waiverSubs = @(foreach ($s in $subs) {
            $cnt = Get-AvdcsStatusProp $s 'counts'
            if ($null -eq $cnt) { continue }
            $vLab = Get-AvdcsStatusProp $cnt 'isLabDeployment'
            $vAct = Get-AvdcsStatusProp $cnt 'activeWaiverCount'
            $vExp = Get-AvdcsStatusProp $cnt 'expiredWaiverCount'
            $vInv = Get-AvdcsStatusProp $cnt 'invalidWaiverCount'
            $vTag = Get-AvdcsStatusProp $cnt 'tagDerivedWaiverCount'
            if ($null -ne $vLab -or $null -ne $vAct -or $null -ne $vExp -or $null -ne $vInv -or $null -ne $vTag) {
                [pscustomobject]@{
                    SubId   = "$(Get-AvdcsStatusProp $s 'id')"
                    IsLab   = $vLab
                    Active  = $vAct
                    Expired = $vExp
                    Invalid = $vInv
                    TagOnly = $vTag
                }
            }
        })
    if ($waiverSubs.Count -gt 0) {
        $lines.Add('')
        $lines.Add('## Deployment posture')
        $lines.Add('')
        $lines.Add('| Subscription | Lab | Active waivers | Expired waivers | Invalid waivers | Status |')
        $lines.Add('|---|---|---|---|---|---|')
        foreach ($ws in $waiverSubs) {
            $labText = if ($null -eq $ws.IsLab) { 'unknown' } elseif ([int]$ws.IsLab -gt 0) { 'Yes' } else { 'No' }
            $actText = if ($null -ne $ws.Active) { "$([int]$ws.Active)" } elseif ($null -ne $ws.TagOnly) { "$([int]$ws.TagOnly) (tag-derived)" } else { 'n/a' }
            $expText = if ($null -ne $ws.Expired) { "$([int]$ws.Expired)" } else { 'n/a' }
            $invText = if ($null -ne $ws.Invalid) { "$([int]$ws.Invalid)" } else { 'n/a' }
            $invNum = if ($null -ne $ws.Invalid) { [int]$ws.Invalid } else { 0 }
            $expNum = if ($null -ne $ws.Expired) { [int]$ws.Expired } else { 0 }
            $actNum = if ($null -ne $ws.Active) { [int]$ws.Active } else { 0 }
            $isLabNum = if ($null -ne $ws.IsLab) { [int]$ws.IsLab } else { 0 }
            $wPill = if ($invNum -gt 0) { 'FAIL' } elseif ($expNum -gt 0 -or $actNum -gt 0 -or $isLabNum -gt 0 -or $null -ne $ws.TagOnly) { 'WARN' } else { 'PASS' }
            $lines.Add("| ``$($ws.SubId)`` | $labText | $actText | $expText | $invText | $wPill |")
        }
    }

    $lines.Add('')
    $lines.AddRange([string[]](Format-AvdcsProvenanceMarkdown -ScriptName 'avd_current_state_facts.ps1' -ScriptVersion $ScriptVersion -StartUtc $genUtc -EndUtc $genUtc -Redacted $true))
    return $lines.ToArray()
}

function Format-AvdcsProvenanceMarkdown {
    <#
    .SYNOPSIS
        Formats a structured Markdown provenance footer and explicit Report Complete trailer.
    .DESCRIPTION
        Pure function: emits only non-secret execution metadata (timestamps, duration, runtime,
        cloud, planes, Az module summary, warning count, and redaction flag). When -Redacted is
        set, only non-identifying fields are emitted so redacted status reports pass leak scans.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [string]$ScriptVersion = '',
        [string]$StartUtc = '',
        [string]$EndUtc = '',
        [double]$ElapsedSeconds = -1,
        [string]$PowerShellVersion = '',
        [string]$PowerShellEdition = '',
        [string]$ExecutionHost = '',
        [string]$Cloud = '',
        [string[]]$Planes = @(),
        [string]$AzModuleSummary = '',
        [int]$WarningCount = -1,
        [bool]$Redacted = $false
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('## Report Provenance')
    $lines.Add('')
    $lines.Add('| Field | Value |')
    $lines.Add('|---|---|')
    $lines.Add("| Script | ``$ScriptName`` |")
    if (-not [string]::IsNullOrWhiteSpace($ScriptVersion)) {
        $lines.Add("| Version | ``$ScriptVersion`` |")
    }
    if (-not [string]::IsNullOrWhiteSpace($StartUtc)) {
        $label = if ($Redacted) { 'Snapshot (UTC)' } else { 'Started (UTC)' }
        $lines.Add("| $label | $StartUtc |")
    }
    if (-not $Redacted -and -not [string]::IsNullOrWhiteSpace($EndUtc)) {
        $lines.Add("| Completed (UTC) | $EndUtc |")
    }
    if (-not $Redacted -and $ElapsedSeconds -ge 0) {
        $elapsed = [math]::Round([decimal]$ElapsedSeconds, 2, [System.MidpointRounding]::AwayFromZero).ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
        $lines.Add("| Elapsed | ${elapsed}s |")
    }
    if (-not $Redacted -and (-not [string]::IsNullOrWhiteSpace($PowerShellVersion) -or -not [string]::IsNullOrWhiteSpace($PowerShellEdition))) {
        $psText = if ($PowerShellEdition) { "$PowerShellVersion ($PowerShellEdition)" } else { $PowerShellVersion }
        $lines.Add("| PowerShell | $psText |")
    }
    if (-not $Redacted -and -not [string]::IsNullOrWhiteSpace($ExecutionHost)) {
        $lines.Add("| Execution Host | $ExecutionHost |")
    }
    if (-not $Redacted -and -not [string]::IsNullOrWhiteSpace($Cloud)) {
        $lines.Add("| Cloud | ``$Cloud`` |")
    }
    if (-not $Redacted -and @($Planes).Count -gt 0) {
        $lines.Add("| Planes | $(($Planes | Where-Object { $_ }) -join ', ') |")
    }
    if (-not $Redacted -and -not [string]::IsNullOrWhiteSpace($AzModuleSummary)) {
        $lines.Add("| Az Modules | $AzModuleSummary |")
    }
    if (-not $Redacted -and $WarningCount -ge 0) {
        $lines.Add("| Warnings | $WarningCount |")
    }
    $lines.Add("| Redacted | $(if ($Redacted) { 'Yes' } else { 'No' }) |")
    $lines.Add('')
    $lines.Add('---')
    $lines.Add('')
    $lines.Add('**Report Complete**')
    return $lines.ToArray()
}

function Get-AvdcsAsBuiltCss {
    <#
    .SYNOPSIS
        Reads the As-Built report stylesheet (lib/report/as-built.css) separately from report.css so
        legacy HTML reports remain byte-identical. Returns empty string when missing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Root
    )
    $resolved = Resolve-Path -LiteralPath $Root -ErrorAction SilentlyContinue
    if (-not $resolved) { return '' }
    $cssPath = Join-Path $resolved.ProviderPath 'lib/report/as-built.css'
    if (-not (Test-Path -LiteralPath $cssPath)) { return '' }
    return [System.IO.File]::ReadAllText($cssPath, (New-Object System.Text.UTF8Encoding($false)))
}

function ConvertTo-AvdcsAsBuiltShellHtml {
    <#
    .SYNOPSIS
        Wraps pre-escaped As-Built HTML body content and sticky TOC markup in the branded avd-ops
        offline report shell with the strict zero-JS Content-Security-Policy meta tag.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)][hashtable]$Asset,
        [AllowEmptyString()][string]$TocHtml = '',
        [Parameter(Mandatory = $true)][string]$BodyHtml,
        [AllowEmptyString()][string]$ExtraCss = ''
    )
    $docTitle = (ConvertTo-AvdcsEscaped -Text $Title -EscapeSingleQuote) + ' | avd-current-state'
    $kindEsc = ConvertTo-AvdcsEscaped -Text $Kind -EscapeSingleQuote
    $css = if ($ExtraCss) { $Asset.Css + "`n" + $ExtraCss } else { $Asset.Css }
    $d = if ($Asset.ContainsKey('Root') -and -not [string]::IsNullOrWhiteSpace([string]$Asset.Root)) { Get-AvdcsDisclaimer -Root ([string]$Asset.Root) } else { Get-AvdcsDisclaimer }
    $commentNotice = ($d.OneLine -replace '--', '-' -replace '>', '')
    $taglineEsc = ConvertTo-AvdcsEscaped -Text $d.Tagline
    $summaryLongEsc = ConvertTo-AvdcsEscaped -Text $d.SummaryLong
    $summaryShortEsc = ConvertTo-AvdcsEscaped -Text $d.SummaryShort
    $affiliationEsc = ConvertTo-AvdcsEscaped -Text $d.Affiliation
    $scopeEsc = ConvertTo-AvdcsEscaped -Text $d.Scope
    $warrantyEsc = ConvertTo-AvdcsEscaped -Text $d.Warranty
    $dataHandlingUnredactedEsc = ConvertTo-AvdcsEscaped -Text $d.DataHandlingUnredacted
    $versionEsc = ConvertTo-AvdcsEscaped -Text "$($Asset.Version)" -EscapeSingleQuote
    $lines = @(
        '<!doctype html>'
        ('<!-- avd-current-state As-Built report in the avd-ops look (design system ' + $versionEsc + '). ' + $commentNotice + ' -->')
        '<html lang="en">'
        '<head>'
        '<meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">'
        '<meta http-equiv="Content-Security-Policy" content="' + $script:Csp + '">'
        '<meta name="color-scheme" content="light dark">'
        "<title>$docTitle</title>"
        '<link rel="icon" href="' + $Asset.MarkUri + '">'
        '<style>'
        $css
        '</style>'
        '</head>'
        '<body class="shell report asbuilt">'
        '<header class="bar"><div class="bar-in"><a class="brand" href="https://avd-ops.dev/"><img class="mark" src="' + $Asset.MarkUri + '" alt="" width="44" height="44"><span class="name"><span class="word">avd-ops</span><span class="tag">' + $taglineEsc + '</span></span></a><span class="what">avd-current-state &middot; ' + $kindEsc + '</span></div></header>'
        '<details class="notice"><summary><strong class="long">' + $summaryLongEsc + '</strong><strong class="short">' + $summaryShortEsc + '</strong><span class="more">Read the notice</span></summary>'
        '<div class="full"><ul><li>' + $affiliationEsc + '</li>'
        '<li>' + $scopeEsc + '</li>'
        '<li>' + $warrantyEsc + '</li>'
        '<li>' + $dataHandlingUnredactedEsc + '</li></ul></div></details>'
        '<div class="layout solo"><main id="main"><div class="col">'
        '<div class="ab-layout">'
        $TocHtml
        '<div class="ab-body">'
        $BodyHtml
        '</div></div>'
        '</div></main></div>'
        '<footer class="foot"><div class="in"><p>Written by avd-current-state, part of the avd-ops family. The generator only reads local files; nothing in Azure was changed.</p>'
        '<p>Every repo is open source, under MIT unless a folder says otherwise. Azure, Azure Virtual Desktop, Microsoft Entra, Intune and FSLogix are trademarks of Microsoft.</p>'
        '<p class="credit">A <a href="https://prignano.ai/">prignano.ai</a> production</p></div></footer>'
        '</body>'
        '</html>'
    )
    $lines -join "`n"
}

Export-ModuleMember -Function Get-AvdcsReportAsset, Get-AvdcsDisclaimer, Get-AvdcsAsBuiltCss, ConvertTo-AvdcsEscaped, ConvertTo-AvdcsReportHtml, ConvertTo-AvdcsAsBuiltShellHtml, ConvertTo-AvdcsStatusMarkdown, Format-AvdcsProvenanceMarkdown, Get-AvdcsDesignToken, Get-AvdcsMermaidTheme
