#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# The whole collector, run offline against fake Az modules (tests/fakes/): it must finish on an empty
# subscription, one or several. The first real Cloud Shell run (2026-10-21) stopped at subscription
# discovery, because under Set-StrictMode one typed subscription object has no .Count, and an empty
# rebuild map list came back wrapped in a second array. No test ran the script end to end before.

BeforeDiscovery {
  $script:cases = @(@{ Subs = 1 }, @{ Subs = 2 })
}

Describe 'collector: a full offline run' {
  BeforeAll {
    $script:root = Split-Path -Parent $PSScriptRoot
    $script:pwsh = (Get-Process -Id $PID).Path
  }

  It 'finishes with <Subs> empty subscription(s)' -ForEach $script:cases {
    $out = Join-Path $TestDrive "run-$Subs"
    New-Item -ItemType Directory -Path $out | Out-Null
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      # Only the fakes, so a real Az install on the runner can't be loaded instead. pwsh puts the user
      # and shared module folders back in front at startup (where macOS runners keep Az), so the child
      # sets the path again before it runs the collector.
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = "$Subs"
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakes'; & '$collector' -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $text | Should -Match '"stage":"collect","status":"done"'
    $text | Should -Match "Subscriptions   : $Subs collected, 0 skipped"
    @(Get-ChildItem -Path $out -Filter 'avd-current-state-*.zip').Count | Should -Be 1
    $text | Should -Not -Match 'HTML summary skipped'
    $html = @(Get-ChildItem -Path $out -Recurse -Filter 'summary.html')
    $html.Count | Should -Be 1
    $htmlText = Get-Content -Raw $html[0].FullName
    $htmlText | Should -Match '<body class="shell report">'
    $htmlText | Should -Match 'Report Provenance'
    $htmlText | Should -Match 'Report Complete'
    $md = @(Get-ChildItem -Path $out -Recurse -Filter 'summary.md')
    $md.Count | Should -Be 1
    $mdText = Get-Content -Raw $md[0].FullName
    $mdText | Should -Match '## Report Provenance'
    $mdText | Should -Match '\*\*Report Complete\*\*'
    $mdText | Should -Match 'No warnings recorded\.'
  }

  It 'writes collection-transcript.log inside -OutputPath (never the script directory) when -Log is set' {
    $out = Join-Path $TestDrive 'run-with-log'
    New-Item -ItemType Directory -Path $out | Out-Null
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakes'; & '$collector' -OutputPath '$out' -Log; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    @(Get-ChildItem -Path $out -Recurse -Filter 'collection-transcript.log').Count | Should -Be 1
    (Test-Path -LiteralPath (Join-Path $script:root 'collection-transcript.log')) | Should -BeFalse
  }

  It 'routes non-Azure Graph plane reads through Invoke-MgGraphRequest when MgContext is active and reports done' {
    $out = Join-Path $TestDrive 'run-mggraph-planes'
    $fakeRoot = Join-Path $TestDrive 'fakes-with-mggraph'
    $mgDir = Join-Path $fakeRoot 'Microsoft.Graph.Authentication'
    $uriLog = Join-Path $TestDrive 'mggraph-uris.log'
    New-Item -ItemType Directory -Path $out, $mgDir -Force | Out-Null
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Accounts') -Destination $fakeRoot -Recurse -Force
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Resources') -Destination $fakeRoot -Recurse -Force

    @'
function Get-MgContext {
  [pscustomobject]@{
    Environment = 'Global'
    Scopes      = @('DeviceManagementConfiguration.Read.All')
  }
}
function Invoke-MgGraphRequest {
  param(
    [string]$Method,
    [string]$Uri,
    [string]$OutputType = 'Json',
    [string]$ErrorAction = 'Stop'
  )
  if ($env:FAKEMGRAPH_LOG) {
    Add-Content -LiteralPath $env:FAKEMGRAPH_LOG -Value "$Method $Uri"
  }
  return '{"value":[]}'
}
Export-ModuleMember -Function Get-MgContext, Invoke-MgGraphRequest
'@ | Set-Content -LiteralPath (Join-Path $mgDir 'Microsoft.Graph.Authentication.psm1') -Encoding UTF8

    @'
@{
  RootModule = 'Microsoft.Graph.Authentication.psm1'
  ModuleVersion = '2.0.0'
  GUID = '11111111-1111-4111-8111-111111111111'
  FunctionsToExport = @('Get-MgContext', 'Invoke-MgGraphRequest')
}
'@ | Set-Content -LiteralPath (Join-Path $mgDir 'Microsoft.Graph.Authentication.psd1') -Encoding UTF8

    $saved = @{
      PSModulePath         = $env:PSModulePath
      FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS
      FAKEMGRAPH_LOG       = $env:FAKEMGRAPH_LOG
    }
    try {
      $env:PSModulePath = $fakeRoot
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $env:FAKEMGRAPH_LOG = $uriLog
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakeRoot'; Import-Module Microsoft.Graph.Authentication -Force; & '$collector' -Planes @('entra','intune') -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
      $env:FAKEMGRAPH_LOG = $saved.FAKEMGRAPH_LOG
    }

    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $text | Should -Match '"stage":"collect","status":"done"'

    $manifestFile = Get-ChildItem -Path $out -Recurse -Filter 'manifest.json' | Select-Object -First 1
    $manifestFile | Should -Not -BeNullOrEmpty
    $manifest = Get-Content -Raw $manifestFile.FullName | ConvertFrom-Json
    $manifest.PlanesCollected.azure.status | Should -Be 'skipped'
    $manifest.PlanesCollected.entra.status | Should -Be 'collected'
    $manifest.PlanesCollected.intune.status | Should -Be 'collected'

    (Test-Path -LiteralPath $uriLog) | Should -BeTrue
    $loggedUris = Get-Content -Raw $uriLog
    $loggedUris | Should -Match '/v1\.0/groups'
    $loggedUris | Should -Match '/beta/deviceManagement/assignmentFilters'
  }
}
