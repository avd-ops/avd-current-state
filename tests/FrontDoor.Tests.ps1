#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for avd_current_state.ps1 unified front-door contract and -Invoke passthrough (Phase 1.5).

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  $script:frontDoor = Join-Path $script:root 'avd_current_state.ps1'
  $script:pwsh = (Get-Process -Id $PID).Path
}

Describe 'avd_current_state.ps1 unified front door' {
  It 'returns local discovery hints and example commands with zero arguments' {
    $res = & $script:frontDoor
    $res.SuggestedRoutines | Should -Be @('collect', 'validate', 'facts', 'assess', 'asbuilt', 'local')
    $res.DefaultLocalMode | Should -Be 'Device'
    $res.Note | Should -Match '-Invoke'
    $res.Commands.Keys | Should -Contain 'collect'
    $res.Commands.Keys | Should -Contain 'validate'
    $res.Commands.Keys | Should -Contain 'facts'
    $res.Commands.Keys | Should -Contain 'assess'
    $res.Commands.Keys | Should -Contain 'asbuilt'
    $res.Commands.Keys | Should -Contain 'local'
  }

  It 'resolves <Routine> to an existing script path with a -Invoke hint when -Invoke is omitted' -ForEach @(
    @{ Routine = 'collect'; File = 'avd_current_state_collector.ps1' },
    @{ Routine = 'validate'; File = 'avd_deployment_validator.ps1' },
    @{ Routine = 'facts'; File = 'avd_current_state_facts.ps1' },
    @{ Routine = 'assess'; File = 'avd_current_state_facts.ps1' },
    @{ Routine = 'asbuilt'; File = 'Export-AvdAsBuiltReport.ps1' }
  ) {
    $res = & $script:frontDoor -Routine $Routine
    $res.Routine | Should -Be $Routine
    (Split-Path -Leaf $res.Script) | Should -Be $File
    Test-Path -LiteralPath $res.Script -PathType Leaf | Should -BeTrue
    $res.Hint | Should -Match '-Invoke'
  }

  It 'dispatches -Routine collect -Invoke -RoutineArgs offline using fake Az modules' {
    $out = Join-Path $TestDrive 'frontdoor-collect'
    $null = New-Item -ItemType Directory -Path $out -Force
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $command = "`$env:PSModulePath = '$fakes'; & '$($script:frontDoor)' -Routine collect -Invoke -RoutineArgs @{ OutputPath = '$out' }; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    @(Get-ChildItem -Path $out -Filter 'avd-current-state-*.zip').Count | Should -Be 1
  }

  It 'documents -Invoke and -RoutineArgs in README.md' {
    $readme = Get-Content -LiteralPath (Join-Path $script:root 'README.md') -Raw -Encoding UTF8
    $readme | Should -Match '### Unified Front Door'
    $readme | Should -Match '-Invoke'
    $readme | Should -Match '-RoutineArgs'
  }
}
