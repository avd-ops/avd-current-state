#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Unit tests for avd_current_state_drift.ps1 -Environment ValidatePattern hardening.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:driftPath = Join-Path $script:root 'avd_current_state_drift.ps1'

  $tokens = $null
  $errors = $null
  $script:ast = [System.Management.Automation.Language.Parser]::ParseFile($script:driftPath, [ref]$tokens, [ref]$errors)
  $script:envParam = $script:ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Environment' }
  $script:validateAttr = $script:envParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidatePattern' }
  $script:envPattern = if ($script:validateAttr) { $script:validateAttr.PositionalArguments[0].Value } else { '' }
}

Describe 'avd_current_state_drift.ps1 -Environment validation' {
  It 'enforces exact case-sensitive ValidatePattern without trailing-newline bypass' {
    $script:envParam | Should -Not -BeNullOrEmpty
    $script:validateAttr | Should -Not -BeNullOrEmpty
    $script:envPattern | Should -Be '(?-i)\A[a-z0-9][a-z0-9-]{0,31}\z'
  }

  It 'accepts valid lowercase alphanumeric and hyphen environments (1..32 chars): <_>' -ForEach @(
    'a',
    'dev',
    'test',
    'prod',
    'stage-01',
    '0-env',
    'a1234567890123456789012345678901'
  ) {
    [regex]::IsMatch($_, $script:envPattern) | Should -BeTrue
  }

  It 'rejects invalid values (trailing newline, uppercase, invalid chars, leading hyphen, empty, >32 chars)' {
    $invalid = @(
      "dev`n",
      "dev`r`n",
      "`ndev",
      'DEV',
      'Dev',
      'prod-US',
      '-dev',
      'dev_01',
      'dev.01',
      'dev 01',
      'dev;whoami',
      '',
      'a12345678901234567890123456789012'
    )
    foreach ($val in $invalid) {
      [regex]::IsMatch($val, $script:envPattern) | Should -BeFalse -Because "value '$($val -replace "`r", '\r' -replace "`n", '\n')' must be rejected"
    }
  }

  It 'enforces the attribute at PowerShell parameter-binding time (including trailing newline and uppercase)' {
    $fn = [scriptblock]::Create("param([ValidatePattern('$($script:envPattern)')][string]`$Environment) `$Environment")
    & $fn -Environment 'prod-east1' | Should -Be 'prod-east1'
    { & $fn -Environment "dev`n" } | Should -Throw
    { & $fn -Environment 'Prod' } | Should -Throw
    { & $fn -Environment 'a12345678901234567890123456789012' } | Should -Throw
  }
}
