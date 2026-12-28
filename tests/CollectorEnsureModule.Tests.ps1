#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Tests for check-only module bootstrap default, -AutoInstallModules opt-in, and UTF-8 no-BOM summary.md.

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  $script:collectorPath = Join-Path $script:root 'avd_current_state_collector.ps1'
  $script:pwsh = (Get-Process -Id $PID).Path
  $tokens = $null
  $errors = $null
  $script:collectorAst = [System.Management.Automation.Language.Parser]::ParseFile($script:collectorPath, [ref]$tokens, [ref]$errors)
  if (@($errors).Count -gt 0) {
    throw "Collector failed to parse: $($errors | Out-String)"
  }
  foreach ($fnName in @('Write-AvdLog', 'Assert-AvdModule')) {
    $fnAst = $script:collectorAst.Find({
      param($n)
      $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
    }, $true)
    if ($null -eq $fnAst) { throw "Function $fnName not found in collector." }
    . ([scriptblock]::Create($fnAst.Extent.Text))
  }
  $script:LogMessages = [System.Collections.Generic.List[string]]::new()
  $script:Warnings = [System.Collections.Generic.List[string]]::new()
}

Describe 'Assert-AvdModule check-only default and -AutoInstallModules opt-in' {
  It 'declares [switch]$AutoInstallModules on avd_current_state_collector.ps1' {
    $p = $script:collectorAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'AutoInstallModules' }
    $p | Should -Not -BeNullOrEmpty
    $p.StaticType.FullName | Should -Be 'System.Management.Automation.SwitchParameter'
  }

  It 'fails fast in check-only mode with pinned copy-paste Install-Module and offline Save-Module guidance' {
    $script:installInvoked = $false
    $errMsg = ''
    try {
      Assert-AvdModule -ModuleName 'Az.Accounts' `
        -FindModule { param($n) $null = $n; return $false } `
        -InstallAction { param($n, $min, $max) $null = $n, $min, $max; $script:installInvoked = $true } `
        -ImportAction { param($n) $null = $n }
    } catch {
      $errMsg = $_.Exception.Message
    }

    $script:installInvoked | Should -BeFalse
    $errMsg | Should -Match 'Install-Module -Name Az\.Accounts -Scope CurrentUser -Repository PSGallery -MinimumVersion \d+\.\d+\.\d+ -MaximumVersion \d+\.\d+\.\d+'
    $errMsg | Should -Not -Match '-Force|-AllowClobber|-SkipPublisherCheck'
    $errMsg | Should -Match 'Save-Module -Name Az\.Accounts'
    $errMsg | Should -Match 'air-gapped|offline'
    $errMsg | Should -Match '-AutoInstallModules'
  }

  It 'installs pinned module bounds only when -AutoInstall is explicitly set' {
    $script:captured = $null
    $script:imported = $null
    Assert-AvdModule -ModuleName 'Az.Resources' -AutoInstall `
      -FindModule { param($n) $null = $n; return $false } `
      -InstallAction { param($n, $min, $max) $script:captured = @{ Name = $n; Min = $min; Max = $max } } `
      -ImportAction { param($n) $script:imported = $n }

    $script:captured | Should -Not -BeNullOrEmpty
    $script:captured.Name | Should -Be 'Az.Resources'
    $script:captured.Min | Should -Match '^\d+\.\d+\.\d+$'
    $script:captured.Max | Should -Match '^\d+\.\d+\.\d+$'
    $script:imported | Should -Be 'Az.Resources'
  }

  It 'never uses -Force, -AllowClobber, or -SkipPublisherCheck on Install-Module in collector source' {
    $collectorText = Get-Content -LiteralPath $script:collectorPath -Raw
    $installLines = @($collectorText -split "`r?`n" | Where-Object { $_ -match '^\s*Install-Module\b' })
    $installLines.Count | Should -Be 1
    $installLines[0] | Should -Match '-MinimumVersion'
    $installLines[0] | Should -Match '-MaximumVersion'
    $installLines[0] | Should -Not -Match '-Force|-AllowClobber|-SkipPublisherCheck'
  }

  It 'fails closed on unknown module names without pinned bounds' {
    {
      Assert-AvdModule -ModuleName 'Unpinned.Module' -AutoInstall `
        -FindModule { param($n) $null = $n; return $false } `
        -InstallAction { param($n, $min, $max) $null = $n, $min, $max; throw 'Should not install' } `
        -ImportAction { param($n) $null = $n }
    } | Should -Throw '*No pinned version bounds*'
  }

  It 'writes summary.md as UTF-8 without BOM in collector source and end-to-end output' {
    $collectorText = Get-Content -LiteralPath $script:collectorPath -Raw
    $collectorText | Should -Match 'WriteAllLines\(\$summaryPath,\s*\$summaryLines\.ToArray\(\),\s*\(New-Object System\.Text\.UTF8Encoding\(\$false\)\)\)'

    $out = Join-Path $TestDrive 'collector-nobom'
    New-Item -ItemType Directory -Path $out -Force | Out-Null
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $command = "`$env:PSModulePath = '$fakes'; & '$($script:collectorPath)' -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $code | Should -Be 0 -Because ($log | Out-String)
    $summary = Get-ChildItem -Path $out -Recurse -Filter 'summary.md' | Select-Object -First 1
    $summary | Should -Not -BeNullOrEmpty
    $bytes = [System.IO.File]::ReadAllBytes($summary.FullName)
    $bytes.Length | Should -BeGreaterThan 3
    ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
  }
}
