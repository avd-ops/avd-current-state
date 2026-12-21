#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline partial-RBAC, unconsented Graph plane, and missing-module degradation matrix (Phase 3.2).

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  $script:pwsh = (Get-Process -Id $PID).Path
  $script:collector = Join-Path $script:root 'avd_current_state_collector.ps1'
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdReport.psm1') -Force
}

Describe 'Partial-RBAC and missing-module degradation matrix (Phase 3.2)' {
  It 'completes cleanly when Microsoft.DesktopVirtualization returns HTTP 403 (Reader without Desktop Virtualization Reader)' {
    $out = Join-Path $TestDrive 'deg-partial-rbac'
    $routesFile = Join-Path $TestDrive 'routes-403-avd.json'
    $null = New-Item -ItemType Directory -Path $out -Force
    @(
      @{
        match   = 'desktopvirtualization|hostpools'
        status  = 403
        content = @{ error = @{ code = 'AuthorizationFailed'; message = 'Missing Desktop Virtualization Reader role.' } }
      }
    ) | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $routesFile -Encoding UTF8

    $saved = @{
      PSModulePath         = $env:PSModulePath
      FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS
      FAKEAZ_ROUTES        = $env:FAKEAZ_ROUTES
    }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $env:FAKEAZ_ROUTES = $routesFile
      $command = "`$env:PSModulePath = '$fakes'; & '$($script:collector)' -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
      $env:FAKEAZ_ROUTES = $saved.FAKEAZ_ROUTES
    }

    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $manifestFile = Get-ChildItem -Path $out -Recurse -Filter 'manifest.json' | Select-Object -First 1
    $manifestFile | Should -Not -BeNullOrEmpty
    $summaryMd = Get-ChildItem -Path $out -Recurse -Filter 'summary.md' | Select-Object -First 1
    $summaryMd | Should -Not -BeNullOrEmpty
    $mdText = Get-Content -Raw $summaryMd.FullName
    $mdText | Should -Match '## Report Provenance'
    $mdText | Should -Match '\*\*Report Complete\*\*'
    $summaryHtml = Get-ChildItem -Path $out -Recurse -Filter 'summary.html' | Select-Object -First 1
    $summaryHtml | Should -Not -BeNullOrEmpty
  }

  It 'degrades unconsented Microsoft Graph planes cleanly on HTTP 403 without terminating' {
    $out = Join-Path $TestDrive 'deg-graph-403'
    $fakeRoot = Join-Path $TestDrive 'fakes-mg-403'
    $mgDir = Join-Path $fakeRoot 'Microsoft.Graph.Authentication'
    $null = New-Item -ItemType Directory -Path $out, $mgDir -Force
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Accounts') -Destination $fakeRoot -Recurse -Force
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Resources') -Destination $fakeRoot -Recurse -Force

    @'
function Get-MgContext {
  [pscustomobject]@{
    Environment = 'Global'
    Scopes      = @('User.Read')
  }
}
function Invoke-MgGraphRequest {
  param(
    [string]$Method,
    [string]$Uri,
    [string]$OutputType = 'Json',
    [string]$ErrorAction = 'Stop'
  )
  throw 'HTTP/1.1 403 Forbidden: Insufficient privileges to complete the operation.'
}
Export-ModuleMember -Function Get-MgContext, Invoke-MgGraphRequest
'@ | Set-Content -LiteralPath (Join-Path $mgDir 'Microsoft.Graph.Authentication.psm1') -Encoding UTF8

    @'
@{
  RootModule = 'Microsoft.Graph.Authentication.psm1'
  ModuleVersion = '2.0.0'
  GUID = '22222222-2222-4222-8222-222222222222'
  FunctionsToExport = @('Get-MgContext', 'Invoke-MgGraphRequest')
}
'@ | Set-Content -LiteralPath (Join-Path $mgDir 'Microsoft.Graph.Authentication.psd1') -Encoding UTF8

    $saved = @{
      PSModulePath         = $env:PSModulePath
      FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS
    }
    try {
      $env:PSModulePath = $fakeRoot
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $command = "`$env:PSModulePath = '$fakeRoot'; Import-Module Microsoft.Graph.Authentication -Force; & '$($script:collector)' -Planes @('azure','entra','intune') -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }

    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $manifestFile = Get-ChildItem -Path $out -Recurse -Filter 'manifest.json' | Select-Object -First 1
    $manifestFile | Should -Not -BeNullOrEmpty
    $manifest = Get-Content -Raw $manifestFile.FullName | ConvertFrom-Json
    $manifest.PlanesCollected.azure.status | Should -Be 'collected'
    foreach ($plane in @('entra', 'intune')) {
      $manifest.PlanesCollected.$plane.status | Should -BeIn @('unconsented', 'partial', 'skipped')
      $manifest.PlanesCollected.$plane.reason | Should -Not -BeNullOrEmpty
    }
  }

  It 'degrades cleanly when optional Graph and Teams modules are missing from PSModulePath' {
    $out = Join-Path $TestDrive 'deg-missing-modules'
    $routesFile = Join-Path $TestDrive 'routes-403-graph.json'
    $null = New-Item -ItemType Directory -Path $out -Force
    @(
      @{
        match   = 'graph\.microsoft\.com'
        status  = 403
        content = @{ error = @{ code = 'Authorization_RequestDenied'; message = 'Insufficient privileges.' } }
      }
    ) | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $routesFile -Encoding UTF8

    $saved = @{
      PSModulePath         = $env:PSModulePath
      FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS
      FAKEAZ_ROUTES        = $env:FAKEAZ_ROUTES
    }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $env:FAKEAZ_ROUTES = $routesFile
      $command = "`$env:PSModulePath = '$fakes'; & '$($script:collector)' -Planes @('azure','entra','intune','m365') -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
      $env:FAKEAZ_ROUTES = $saved.FAKEAZ_ROUTES
    }

    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $manifestFile = Get-ChildItem -Path $out -Recurse -Filter 'manifest.json' | Select-Object -First 1
    $manifestFile | Should -Not -BeNullOrEmpty
    $manifest = Get-Content -Raw $manifestFile.FullName | ConvertFrom-Json
    $manifest.PlanesCollected.azure.status | Should -Be 'collected'
    foreach ($plane in @('entra', 'intune', 'm365')) {
      $manifest.PlanesCollected.$plane.status | Should -BeIn @('unconsented', 'partial', 'skipped')
      $manifest.PlanesCollected.$plane.reason | Should -Not -BeNullOrEmpty
    }
  }

  It 'marks uncollected planes as not-applicable/unknown in assessment and SKIP in status report' {
    $method = Get-Content -LiteralPath (Join-Path $script:root 'assess/method.json') -Raw | ConvertFrom-Json
    $register = Get-Content -LiteralPath (Join-Path $script:root 'contracts/fact-register.json') -Raw | ConvertFrom-Json
    $snapshot = @{
      schema          = 'avd-current-state-facts/v1'
      estate          = 'est-0a1b2c3d'
      generatedUtc    = '2026-12-21T16:00:00Z'
      planesCollected = @{
        azure            = @{ status = 'collected' }
        entra            = @{ status = 'unconsented'; reason = 'insufficient-scope' }
        intune           = @{ status = 'skipped'; reason = 'module not installed' }
        m365             = @{ status = 'skipped'; reason = 'not-selected' }
        'power-platform' = @{ status = 'skipped'; reason = 'not-selected' }
      }
      subscriptions   = @(
        @{
          id        = 'sub-11223344'
          hostPools = @(
            @{
              id               = 'hp-aabbccdd'
              type             = 'Pooled'
              loadBalancerType = 'BreadthFirst'
              sessionHosts     = @{ total = 2; byStatus = @{ Available = 2; Unavailable = 0 } }
            }
          )
        }
      )
    } | ConvertTo-Json -Depth 12 | ConvertFrom-Json

    $assess = Get-AvdAssessment `
      -Method $method `
      -MethodCommit ('ab' * 20) `
      -MethodSha256 ('cd' * 32) `
      -Register $register `
      -Snapshot $snapshot `
      -SnapshotSha256 ('12' * 32) `
      -ProducerName 'avd_current_state_facts.ps1' `
      -ProducerVersion '1.4.0' `
      -GeneratedUtc '2026-12-21T16:05:00Z'

    foreach ($plane in @('entra', 'intune', 'm365', 'power-platform')) {
      $rows = @($assess.results | Where-Object { $_.PSObject.Properties['plane'] -and $_.plane -eq $plane })
      foreach ($r in $rows) {
        $r.outcome | Should -BeIn @('not-applicable', 'unknown') -Because "$($r.check) on uncollected plane $plane"
      }
    }

    $md = (ConvertTo-AvdcsStatusMarkdown -Snapshot $snapshot -Assessment $assess -ScriptVersion 'test') -join "`n"
    $md | Should -Match '\| `entra` \| unconsented \(insufficient-scope\) \|.*\| SKIP \|'
    $md | Should -Match '\| `intune` \| skipped \(module not installed\) \|.*\| SKIP \|'
    $md | Should -Match '\| `m365` \| skipped \(not-selected\) \|.*\| SKIP \|'
    $md | Should -Match '\| `power-platform` \| skipped \(not-selected\) \|.*\| SKIP \|'
    $md | Should -Match '\*\*Report Complete\*\*'
  }
}
