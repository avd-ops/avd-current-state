#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Verifies comment-based help parity (synopsis and .PARAMETER blocks) on the five primary entry-point scripts.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:entryPoints = @(
        'avd_current_state.ps1',
        'avd_current_state_collector.ps1',
        'avd_deployment_validator.ps1',
        'avd_current_state_facts.ps1',
        'avd_current_state_drift.ps1'
    )
}

Describe 'Entry-point Get-Help parity guard' {
    It 'documents synopsis and every parameter cleanly for <ScriptName>' -TestCases @(
        @{ ScriptName = 'avd_current_state.ps1' }
        @{ ScriptName = 'avd_current_state_collector.ps1' }
        @{ ScriptName = 'avd_deployment_validator.ps1' }
        @{ ScriptName = 'avd_current_state_facts.ps1' }
        @{ ScriptName = 'avd_current_state_drift.ps1' }
    ) {
        param($ScriptName)

        $path = Join-Path $script:root $ScriptName
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0 -Because "$ScriptName must parse cleanly"

        $declared = @(
            $ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }
        )

        $help = Get-Help $path -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty -Because "$ScriptName must have a .SYNOPSIS"

        $helpParams = @()
        if ($help.PSObject.Properties['parameters'] -and $help.parameters -and $help.parameters.PSObject.Properties['parameter']) {
            $helpParams = @($help.parameters.parameter)
        }

        $helpByName = @{}
        foreach ($hp in $helpParams) {
            $helpByName["$($hp.name)"] = $hp
        }

        $missing = [System.Collections.Generic.List[string]]::new()
        $emptyDesc = [System.Collections.Generic.List[string]]::new()
        foreach ($name in $declared) {
            if (-not $helpByName.ContainsKey($name)) {
                $missing.Add($name)
                continue
            }
            $descText = (@($helpByName[$name].description) | ForEach-Object { $_.Text }) -join ' '
            if ([string]::IsNullOrWhiteSpace($descText)) {
                $emptyDesc.Add($name)
            }
        }

        $missing | Should -BeNullOrEmpty -Because "$ScriptName is missing .PARAMETER entries for: $($missing -join ', ')"
        $emptyDesc | Should -BeNullOrEmpty -Because "$ScriptName has empty .PARAMETER descriptions for: $($emptyDesc -join ', ')"

        # Also check the raw header comment block for orphaned .PARAMETER entries not declared in param().
        $headerText = $ast.Extent.Text.Substring(0, $ast.ParamBlock.Extent.StartOffset)
        $rawDocParams = @(
            [regex]::Matches($headerText, '(?im)^\s*\.PARAMETER\s+([A-Za-z0-9_]+)') |
                ForEach-Object { $_.Groups[1].Value }
        )
        $orphans = @($rawDocParams | Where-Object { $declared -notcontains $_ })
        $orphans | Should -BeNullOrEmpty -Because "$ScriptName has orphaned .PARAMETER entries: $($orphans -join ', ')"
    }
}
