#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline PR 2 integration tests for avd_current_state_collector.ps1 (-AsBuilt, $script:CollectorVersion),
# avd_current_state.ps1 (-Routine asbuilt), and docs/reference/Export-AvdAsBuiltReport.md parity.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:collector = Join-Path $script:root 'avd_current_state_collector.ps1'
  $script:frontDoor = Join-Path $script:root 'avd_current_state.ps1'
}

Describe 'PR 2 integration: collector -AsBuilt and CollectorVersion provenance' {
  It 'defines [switch]$AsBuilt with comment-based help and $script:CollectorVersion in provenance' {
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:collector, [ref]$tokens, [ref]$errors)
    $errors | Should -BeNullOrEmpty

    $asBuiltParam = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'AsBuilt' }
    $asBuiltParam | Should -Not -BeNullOrEmpty
    $asBuiltParam.StaticType.Name | Should -Be 'SwitchParameter'

    $help = Get-Help $script:collector -Full
    ($help.parameters.parameter | Where-Object name -eq 'AsBuilt') | Should -Not -BeNullOrEmpty

    $raw = [System.IO.File]::ReadAllText($script:collector)
    $raw | Should -Match '\$script:CollectorVersion\s*=\s*\(Get-Content -LiteralPath \(Join-Path \$PSScriptRoot ''VERSION''\) -Raw\)\.Trim\(\)'
    $raw | Should -Match '-ScriptVersion\s+\$script:CollectorVersion'
    $raw | Should -Match '\| Version \| ``\$script:CollectorVersion`` \|'
  }

  It 'warns and ignores -AsBuilt in Summary/-Light mode and runs post-ZIP with non-duplicate placement and fail-loud exit in Full mode' {
    $raw = [System.IO.File]::ReadAllText($script:collector)
    $raw | Should -Match 'if \(\$AsBuilt -and \$script:IsSummaryMode\)'
    $raw | Should -Match 'Ignoring -AsBuilt in Summary/-Light mode'

    # Ensure As-Built region appears strictly after ZIP Package region and before Final Output
    $idxManifest = $raw.IndexOf('# region Manifest')
    $idxZip = $raw.IndexOf('# region ZIP Package')
    $idxAsBuilt = $raw.IndexOf('# region As-Built Documentation (opt-in)')
    $idxFinal = $raw.IndexOf('# region Final Output')
    $idxManifest | Should -BeGreaterThan 0
    $idxZip | Should -BeGreaterThan $idxManifest
    $idxAsBuilt | Should -BeGreaterThan $idxZip
    $idxFinal | Should -BeGreaterThan $idxAsBuilt

    $raw | Should -Match '"\$\(\$script:RootDir\)-as-built"'
    $raw | Should -Match "Join-Path \`$script:RootDir 'as-built'"
    $raw | Should -Match 'if \(\$null -ne \$asBuiltExit -and \$asBuiltExit -ne 0\)'
    $raw | Should -Match 'Collected package and ZIP remain intact\.'
  }
}

Describe 'PR 2 integration: front door -Routine asbuilt' {
  It 'lists asbuilt in zero-argument discovery output and resolves to Export-AvdAsBuiltReport.ps1' {
    $discovery = & $script:frontDoor
    $discovery.SuggestedRoutines | Should -Contain 'asbuilt'
    $discovery.Commands.Keys | Should -Contain 'asbuilt'

    $resolved = & $script:frontDoor -Routine asbuilt
    $resolved.Routine | Should -Be 'asbuilt'
    $resolved.Script | Should -Be (Join-Path $script:root 'Export-AvdAsBuiltReport.ps1')
    $resolved.Script | Should -Exist
  }

  It 'executes Export-AvdAsBuiltReport.ps1 offline via -Routine asbuilt -Invoke' {
    $pkg = Join-Path $TestDrive 'fd-pkg'
    $out = Join-Path $TestDrive 'fd-out'
    $sub = Join-Path $pkg 'contoso-sub'
    $res = Join-Path $sub 'rebuild/resources'
    [void][System.IO.Directory]::CreateDirectory($res)
    [System.IO.File]::WriteAllText(
      (Join-Path $pkg 'manifest.json'),
      (@{ PackageName = 'fd-pkg'; GeneratedUtc = '2026-12-27T12:00:00Z'; Cloud = 'commercial' } | ConvertTo-Json),
      (New-Object System.Text.UTF8Encoding($false))
    )
    [System.IO.File]::WriteAllText(
      (Join-Path $res 'microsoft.desktopvirtualization-hostpools.json'),
      (@(@{ name = 'hp-fd'; location = 'eastus2'; properties = @{ hostPoolType = 'Pooled' } }) | ConvertTo-Json -Depth 6),
      (New-Object System.Text.UTF8Encoding($false))
    )

    $result = & $script:frontDoor -Routine asbuilt -Invoke -RoutineArgs @{
      PackagePath   = $pkg
      OutputPath    = $out
      Format        = @('Markdown')
      Deterministic = $true
    }
    $result.Files | Should -Contain 'as-built.md'
    $mdPath = Join-Path $out 'as-built.md'
    $mdPath | Should -Exist
    [System.IO.File]::ReadAllText($mdPath) | Should -Match 'hp-fd'
  }
}
