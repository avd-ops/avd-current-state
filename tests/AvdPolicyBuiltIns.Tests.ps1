#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for Azure/azure-policy 40 built-in AVD policies & initiatives across
# collector, facts snapshot (schema-gated C11), validator, and Az.Resources fakes (zero GUIDs).

BeforeAll {
  Set-StrictMode -Version Latest
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:collector = Join-Path $script:root 'avd_current_state_collector.ps1'
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:validator = Join-Path $script:root 'avd_deployment_validator.ps1'
  $script:factsSchema = Join-Path $script:root 'contracts/current-state-facts.schema.json'
  $script:pwsh = (Get-Process -Id $PID).Path

  function script:Get-AstFunctionBlock {
    param([string]$Path, [string[]]$Names)
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
    @($errors) | Should -BeNullOrEmpty -Because "Parse $Path"
    foreach ($fn in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $Names -contains $n.Name }, $true)) {
      [scriptblock]::Create($fn.Extent.Text)
    }
  }

  # Canonical 40 official Azure/azure-policy AVD inventory (35 definitions + 5 initiatives, zero GUIDs):
  $script:desktopVirtNames = @(
    'Configure Azure Virtual Desktop hostpool resources to use private DNS zones',
    'Configure Azure Virtual Desktop hostpools with private endpoints',
    'Azure Virtual Desktop hostpools should disable public network access only on session hosts',
    'Configure Azure Virtual Desktop hostpools to disable public network access only for session hosts',
    'Configure Azure Virtual Desktop workspace resources to use private DNS zones',
    'Configure Azure Virtual Desktop workspaces with private endpoints',
    'Azure Virtual Desktop workspaces should disable public network access',
    'Azure Virtual Desktop hostpools should disable public network access',
    'Configure Azure Virtual Desktop hostpools to disable public network access',
    'Azure Virtual Desktop service should use private link',
    'Configure Azure Virtual Desktop workspaces to disable public network access'
  )
  $script:monitoringCommercialOnlyNames = @(
    'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Event Hub',
    'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Event Hub',
    'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Event Hub',
    'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Event Hub',
    'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Log Analytics',
    'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Log Analytics',
    'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Log Analytics',
    'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Log Analytics',
    'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Storage',
    'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Storage',
    'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Storage',
    'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Storage'
  )
  $script:monitoringSharedAndUsGovNames = @(
    'Enable logging by category group for Application group (microsoft.desktopvirtualization/applicationgroups) to Log Analytics',
    'Enable logging by category group for Host pool (microsoft.desktopvirtualization/hostpools) to Log Analytics',
    'Enable logging by category group for Workspace (microsoft.desktopvirtualization/workspaces) to Log Analytics'
  )
  $script:missionNames = @(
    'Azure Virtual Desktop Host Pools should restrict RDP property configurations',
    'Azure Virtual Desktop Host Pools should not allow links to external private endpoints',
    'Azure Virtual Desktop Workspaces should not allow links to external private endpoints'
  )
  $script:initiativeCommercialOnlyNames = @(
    'Enable allLogs category group resource logging for supported resources to Event Hub',
    'Enable allLogs category group resource logging for supported resources to Log Analytics',
    'Enable allLogs category group resource logging for supported resources to storage'
  )
  $script:initiativeSharedAndUsGovNames = @(
    'Control the use of AVD for Cloud in Mission Platforms'
  )
  $script:confidentialComputeInitiatives = @(
    '[Preview]: Enforce Encryption-in-Use across Azure Services',
    'Sovereignty Baseline - Confidential Policies'
  )

  function script:Write-TestJson {
    param([string]$Path, $Data)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    ConvertTo-Json -InputObject $Data -Depth 12 | Set-Content -LiteralPath $Path -Encoding UTF8
  }
}

Describe 'Zero GUIDs invariant in new policy tables and tests' {
  It 'contains zero Azure Policy GUIDs in new built-in policy functions, fakes, and tests' {
    $guidPattern = '(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

    $fakesPsm = Get-Content -LiteralPath (Join-Path $script:root 'tests/fakes/Az.Resources/Az.Resources.psm1') -Raw
    $fakesPsm | Should -Not -Match $guidPattern

    $thisTestText = Get-Content -LiteralPath $PSCommandPath -Raw
    $thisTestText | Should -Not -Match $guidPattern

    $targets = @(
      @{ Path = $script:collector; Names = @('Get-AvdBuiltInPolicyAllowlist', 'Resolve-AvdBuiltInPolicyDefinitionName') },
      @{ Path = $script:facts; Names = @('Get-AvdBuiltInPolicyDefinitionNames') },
      @{ Path = $script:validator; Names = @('Get-AvdBuiltInPolicyCategory', 'Get-AvdBuiltInPolicyCoverage') }
    )
    foreach ($t in $targets) {
      $ast = [System.Management.Automation.Language.Parser]::ParseFile($t.Path, [ref]$null, [ref]$null)
      foreach ($fnName in $t.Names) {
        $fnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName }, $true) | Select-Object -First 1
        $fnAst | Should -Not -BeNullOrEmpty -Because "$fnName in $($t.Path)"
        $fnAst.Extent.Text | Should -Not -Match $guidPattern -Because "$fnName must not contain GUIDs"
      }
    }
  }
}

Describe 'Collector BuiltInDefinitionName resolution and fakes' {
  BeforeAll {
    foreach ($sb in (Get-AstFunctionBlock -Path $script:collector -Names @('Get-PropValue', 'Get-AvdBuiltInPolicyAllowlist', 'Resolve-AvdBuiltInPolicyDefinitionName'))) {
      . $sb
    }
  }

  It 'exposes offline stubs for Get-AzPolicyDefinition and Get-AzPolicySetDefinition in tests/fakes/Az.Resources' {
    $fakeModule = Join-Path $script:root 'tests/fakes/Az.Resources/Az.Resources.psd1'
    Import-Module $fakeModule -Force
    (Get-Command Get-AzPolicyDefinition -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    (Get-Command Get-AzPolicySetDefinition -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
    Get-AzPolicyDefinition -Id '/providers/Microsoft.Authorization/policyDefinitions/sample' | Should -BeNullOrEmpty
    Get-AzPolicySetDefinition -Id '/providers/Microsoft.Authorization/policySetDefinitions/sample' | Should -BeNullOrEmpty
  }

  It 'resolves BuiltIn definition and initiative DisplayNames, caches lookups, and fails open on errors or missing cmdlets' {
    $script:defCalls = 0
    $script:setCalls = 0
    function Get-AzPolicyDefinition {
      param($Id, $ErrorAction)
      $script:defCalls++
      if ($Id -like '*forbidden*') { throw 'AuthorizationFailed' }
      if ($Id -like '*custom-def*') {
        return [pscustomobject]@{ PolicyType = 'Custom'; DisplayName = 'Azure Virtual Desktop service should use private link' }
      }
      if ($Id -like '*non-avd*') {
        return [pscustomobject]@{ PolicyType = 'BuiltIn'; DisplayName = 'Allowed locations' }
      }
      return [pscustomobject]@{
        PolicyType  = 'BuiltIn'
        DisplayName = 'Configure Azure Virtual Desktop hostpools with private endpoints'
      }
    }
    function Get-AzPolicySetDefinition {
      param($Id, $ErrorAction)
      $script:setCalls++
      if ($Id -like '*forbidden*') { throw 'AuthorizationFailed' }
      return [pscustomobject]@{
        PolicyType  = 'BuiltIn'
        DisplayName = 'Control the use of AVD for Cloud in Mission Platforms'
      }
    }

    $cache = @{}
    $state = @{ Count = 0 }

    $a1 = [pscustomobject]@{ DisplayName = 'Contoso PE Assignment 1'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/avd-pe-def' }
    $a2 = [pscustomobject]@{ DisplayName = 'Contoso PE Assignment 2'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/avd-pe-def' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $a1 -DefinitionCache $cache -LookupState $state |
      Should -Be 'Configure Azure Virtual Desktop hostpools with private endpoints'
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $a2 -DefinitionCache $cache -LookupState $state |
      Should -Be 'Configure Azure Virtual Desktop hostpools with private endpoints'
    $script:defCalls | Should -Be 1 -Because 'identical PolicyDefinitionId should reuse the cache'

    $aSet = [pscustomobject]@{ DisplayName = 'Contoso Mission AVD Initiative'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/mission-avd' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aSet -DefinitionCache $cache -LookupState $state |
      Should -Be 'Control the use of AVD for Cloud in Mission Platforms'
    $script:setCalls | Should -Be 1

    $aCustom = [pscustomobject]@{ DisplayName = 'Custom spoof'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/custom-def' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aCustom -DefinitionCache $cache -LookupState $state | Should -Be ''

    $aNonAvd = [pscustomobject]@{ DisplayName = 'Allowed locations'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/non-avd' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aNonAvd -DefinitionCache $cache -LookupState $state | Should -Be ''

    $aErr = [pscustomobject]@{ DisplayName = 'Forbidden read'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/forbidden' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aErr -DefinitionCache $cache -LookupState $state | Should -Be ''

    $aPre = [pscustomobject]@{ DisplayName = 'Contoso Pre'; BuiltInDefinitionName = 'Azure Virtual Desktop service should use private link' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aPre | Should -Be 'Azure Virtual Desktop service should use private link'

    $aPreCustom = [pscustomobject]@{ DisplayName = 'Contoso Pre Custom'; BuiltInDefinitionName = 'Contoso Internal Guardrail' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aPreCustom | Should -Be ''

    $aCap = [pscustomobject]@{ DisplayName = 'Cap hit'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/after-cap' }
    Resolve-AvdBuiltInPolicyDefinitionName -Assignment $aCap -DefinitionCache @{} -LookupState @{ Count = 200 } -LookupCap 200 | Should -Be ''
  }

  It 'collects BuiltInDefinitionName into policy-assignments.json during an offline collector run' {
    $out = Join-Path $TestDrive 'collector-builtins'
    $fakeRoot = Join-Path $TestDrive 'fakes-policy'
    New-Item -ItemType Directory -Path $out, $fakeRoot -Force | Out-Null
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Accounts') -Destination $fakeRoot -Recurse -Force
    Copy-Item -Path (Join-Path $script:root 'tests/fakes/Az.Resources') -Destination $fakeRoot -Recurse -Force

    @'
function Get-AzResourceGroup { param($Name, $ErrorAction) }
function Get-AzRoleAssignment { param($Scope, $ErrorAction) }
function Get-AzPolicyAssignment {
  param($Scope, [switch]$IncludeDescendent, $ErrorAction)
  $assignments = @(
    [pscustomobject]@{
      Name               = 'assign-contoso-avd-pe'
      DisplayName        = 'Contoso AVD Private Link Assignment'
      PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/avd-pe-builtin'
      Scope              = '/subscriptions/sub-fake-1'
      EnforcementMode    = 'Default'
      Id                 = '/subscriptions/sub-fake-1/providers/Microsoft.Authorization/policyAssignments/assign-contoso-avd-pe'
    },
    [pscustomobject]@{
      Name               = 'assign-contoso-custom'
      DisplayName        = 'Contoso Custom Guardrail'
      PolicyDefinitionId = '/subscriptions/sub-fake-1/providers/Microsoft.Authorization/policyDefinitions/custom-1'
      Scope              = '/subscriptions/sub-fake-1'
      EnforcementMode    = 'Default'
      Id                 = '/subscriptions/sub-fake-1/providers/Microsoft.Authorization/policyAssignments/assign-contoso-custom'
    }
  )
  if ($IncludeDescendent) {
    $assignments += [pscustomobject]@{
      Name               = 'assign-contoso-rg-audit'
      DisplayName        = 'Contoso RG AVD Audit Policy'
      PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/avd-public-access-audit'
      Scope              = '/subscriptions/sub-fake-1/resourceGroups/rg-avd-personal'
      EnforcementMode    = 'Default'
      Id                 = '/subscriptions/sub-fake-1/resourceGroups/rg-avd-personal/providers/Microsoft.Authorization/policyAssignments/assign-contoso-rg-audit'
    }
  }
  return $assignments
}
function Get-AzPolicyDefinition {
  param($Id, $Name, $BuiltIn, $ErrorAction)
  if ($Id -eq '/providers/Microsoft.Authorization/policyDefinitions/avd-pe-builtin') {
    return [pscustomobject]@{
      PolicyType  = 'BuiltIn'
      DisplayName = 'Configure Azure Virtual Desktop hostpools with private endpoints'
    }
  }
  if ($Id -eq '/providers/Microsoft.Authorization/policyDefinitions/avd-public-access-audit') {
    return [pscustomobject]@{
      PolicyType  = 'BuiltIn'
      DisplayName = 'Azure Virtual Desktop hostpools should disable public network access'
    }
  }
  return $null
}
function Get-AzPolicySetDefinition { param($Id, $Name, $BuiltIn, $ErrorAction) }
Export-ModuleMember -Function *
'@ | Set-Content -LiteralPath (Join-Path $fakeRoot 'Az.Resources/Az.Resources.psm1') -Encoding UTF8

    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $env:PSModulePath = $fakeRoot
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $cmd = "`$env:PSModulePath = '$fakeRoot'; & '$($script:collector)' -Planes @('azure') -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $cmd 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $code | Should -Be 0 -Because ($log | Out-String)

    $paFile = Get-ChildItem -Path $out -Recurse -Filter 'policy-assignments.json' | Select-Object -First 1
    $paFile | Should -Not -BeNullOrEmpty
    $rows = @(Get-Content -LiteralPath $paFile.FullName -Raw | ConvertFrom-Json)
    $rows.Count | Should -Be 3
    ($rows | Where-Object AssignmentName -eq 'assign-contoso-avd-pe').BuiltInDefinitionName |
      Should -Be 'Configure Azure Virtual Desktop hostpools with private endpoints'
    ($rows | Where-Object AssignmentName -eq 'assign-contoso-rg-audit').BuiltInDefinitionName |
      Should -Be 'Azure Virtual Desktop hostpools should disable public network access'
    ($rows | Where-Object AssignmentName -eq 'assign-contoso-custom').BuiltInDefinitionName |
      Should -Be ''
  }
}

Describe 'Facts snapshot schema-gated policy.builtInDefinitions and leak protection' {
  BeforeAll {
    $script:pkgRoot = Join-Path $TestDrive 'facts-pkgs'
    $script:keyPath = Join-Path $TestDrive 'facts.key'
    $pkgDir = Join-Path $script:pkgRoot 'avd-current-state-20261228T070000'
    $subDir = Join-Path $pkgDir 'Contoso_Prod'
    Write-TestJson "$pkgDir/manifest.json" @{
      PackageName         = 'avd-current-state-20261228T070000'
      GeneratedUtc        = '2026-12-28T07:00:00Z'
      TenantId            = 'tenant-contoso-avd-01'
      Cloud               = 'commercial'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Prod'; SubscriptionId = 'sub-contoso-avd-01'; Status = 'Collected' })
    }
    Write-TestJson "$subDir/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2' })
    Write-TestJson "$subDir/policy-assignments.json" @(
      @{
        DisplayName           = 'Contoso Private DNS Assignment'
        AssignmentName        = 'assign-contoso-dns'
        PolicyDefinitionId    = '/providers/Microsoft.Authorization/policyDefinitions/def-dns'
        BuiltInDefinitionName = 'Configure Azure Virtual Desktop hostpool resources to use private DNS zones'
        EnforcementMode       = 'Default'
      },
      @{
        DisplayName           = 'Contoso Monitoring DINE Duplicate'
        AssignmentName        = 'assign-contoso-la-1'
        PolicyDefinitionId    = '/providers/Microsoft.Authorization/policyDefinitions/def-la'
        BuiltInDefinitionName = 'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Log Analytics'
        EnforcementMode       = 'Default'
      },
      @{
        DisplayName           = 'Contoso Monitoring DINE Second'
        AssignmentName        = 'assign-contoso-la-2'
        PolicyDefinitionId    = '/providers/Microsoft.Authorization/policyDefinitions/def-la'
        BuiltInDefinitionName = 'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Log Analytics'
        EnforcementMode       = 'DoNotEnforce'
      },
      @{
        DisplayName           = 'Contoso Custom Policy Only'
        AssignmentName        = 'assign-contoso-custom'
        PolicyDefinitionId    = '/subscriptions/sub-contoso-avd-01/providers/Microsoft.Authorization/policyDefinitions/custom'
        BuiltInDefinitionName = 'Contoso Custom Non-Allowlisted Policy'
        EnforcementMode       = 'Default'
      }
    )

    # Create a validator package whose check name includes the customer assignment DisplayName
    # to prove Add-KnownNamesFrom still registers assignment DisplayName/AssignmentName.
    $valDir = Join-Path $script:pkgRoot 'avd-validation-20261228T070500'
    Write-TestJson "$valDir/manifest.json" @{
      PackageName      = 'avd-validation-20261228T070500'
      GeneratedUtc     = '2026-12-28T07:05:00Z'
      Mode             = 'Preflight'
      Verdict          = 'PASS'
      TenantId         = 'tenant-contoso-avd-01'
      SubscriptionId   = 'sub-contoso-avd-01'
      SubscriptionName = 'Contoso Prod'
      Counts           = @{ Fail = 0; Warn = 0; Pass = 1; Info = 0; Skip = 0 }
    }
    Write-TestJson "$valDir/validation-results.json" @(
      @{ Phase = 'Preflight'; Category = 'Policy'; Check = 'AVD built-in policy coverage'; Status = 'PASS'; Scope = 'sub-contoso-avd-01' }
    )
  }

  It 'emits sorted unique allowlisted policy.builtInDefinitions against pinned v5.9.0 schema, excluding custom names with RedactedValues = 0' {
    $outV59 = Join-Path $TestDrive 'out-v59'
    $snapFile = & $script:facts -PackagePath $script:pkgRoot -KeyPath $script:keyPath -NewKey -OutputPath $outV59 6>$null
    $snapText = Get-Content -LiteralPath $snapFile -Raw
    $errs = $null
    Test-Json -Json $snapText -SchemaFile $script:factsSchema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

    $snap = $snapText | ConvertFrom-Json
    $snap.redactedValues | Should -Be 0
    $snap.subscriptions[0].policy.assignments | Should -Be 4
    $snap.subscriptions[0].policy.doNotEnforce | Should -Be 1
    @($snap.subscriptions[0].policy.builtInDefinitions) | Should -Be @(
      'Configure Azure Virtual Desktop hostpool resources to use private DNS zones',
      'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Log Analytics'
    )
    $snapText | Should -Not -Match 'Contoso Private DNS Assignment'
    $snapText | Should -Not -Match 'Contoso Custom Non-Allowlisted Policy'
    $snapText | Should -Not -Match 'assign-contoso-dns'
    $snapText | Should -Not -Match 'assign-contoso-custom'
  }

  It 'suppresses policy.builtInDefinitions when target schema omits it, validating Test-Json with RedactedValues = 0' {
    $preV59SchemaPath = Join-Path $TestDrive 'pre-v59-facts.schema.json'
    $schemaObj = Get-Content -LiteralPath $script:factsSchema -Raw | ConvertFrom-Json
    $schemaObj.properties.subscriptions.items.properties.policy.properties.PSObject.Properties.Remove('builtInDefinitions')
    $schemaObj | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $preV59SchemaPath -Encoding UTF8

    $outPre = Join-Path $TestDrive 'out-pre-v59'
    $snapFile = & $script:facts -PackagePath $script:pkgRoot -KeyPath $script:keyPath -OutputPath $outPre -SchemaPath $preV59SchemaPath 6>$null
    $snapText = Get-Content -LiteralPath $snapFile -Raw
    $errs = $null
    Test-Json -Json $snapText -SchemaFile $preV59SchemaPath -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

    $snap = $snapText | ConvertFrom-Json
    $snap.redactedValues | Should -Be 0
    $snap.subscriptions[0].policy.assignments | Should -Be 4
    $snap.subscriptions[0].policy.doNotEnforce | Should -Be 1
    $snap.subscriptions[0].policy.PSObject.Properties.Name | Should -Not -Contain 'builtInDefinitions'
    $snapText | Should -Not -Match 'Contoso Private DNS Assignment'
    $snapText | Should -Not -Match 'Contoso Custom Non-Allowlisted Policy'
    $snapText | Should -Not -Match 'assign-contoso-dns'
  }

  It 'still registers assignment DisplayName and AssignmentName in KnownNames via Add-KnownNamesFrom' {
    $leakPkgRoot = Join-Path $TestDrive 'facts-knownnames-pkgs'
    $pkgDir = Join-Path $leakPkgRoot 'avd-current-state-20261228T071000'
    $subDir = Join-Path $pkgDir 'Contoso_Prod'
    Write-TestJson "$pkgDir/manifest.json" @{
      PackageName         = 'avd-current-state-20261228T071000'
      GeneratedUtc        = '2026-12-28T07:10:00Z'
      TenantId            = 'tenant-contoso-avd-01'
      Cloud               = 'commercial'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Prod'; SubscriptionId = 'sub-contoso-avd-01'; Status = 'Collected' })
    }
    Write-TestJson "$subDir/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2' })
    Write-TestJson "$subDir/policy-assignments.json" @(
      @{
        DisplayName           = 'SecretCustomerPolicyTag'
        AssignmentName        = 'assign-secret-customer'
        BuiltInDefinitionName = 'Azure Virtual Desktop service should use private link'
        EnforcementMode       = 'Default'
      }
    )
    $valDir = Join-Path $leakPkgRoot 'avd-validation-20261228T071500'
    Write-TestJson "$valDir/manifest.json" @{
      PackageName      = 'avd-validation-20261228T071500'
      GeneratedUtc     = '2026-12-28T07:15:00Z'
      Mode             = 'Preflight'
      Verdict          = 'WARN'
      TenantId         = 'tenant-contoso-avd-01'
      SubscriptionId   = 'sub-contoso-avd-01'
      SubscriptionName = 'Contoso Prod'
      Counts           = @{ Fail = 0; Warn = 1; Pass = 0; Info = 0; Skip = 0 }
    }
    Write-TestJson "$valDir/validation-results.json" @(
      @{ Phase = 'Preflight'; Category = 'Policy'; Check = 'Check SecretCustomerPolicyTag drift'; Status = 'WARN'; Scope = 'sub-contoso-avd-01' }
    )

    $outKnown = Join-Path $TestDrive 'out-knownnames'
    $snapFile = & $script:facts -PackagePath $leakPkgRoot -KeyPath $script:keyPath -OutputPath $outKnown 6>$null
    $snap = Get-Content -LiteralPath $snapFile -Raw | ConvertFrom-Json
    $snap.redactedValues | Should -BeGreaterThan 0
    $snap.validations[0].checks[0].check | Should -Be 'redacted'
  }

  It 'exposes Get-AvdBuiltInPolicyDefinitionNames with default v5.9.0 emission and synthetic pre-v5.9.0 suppression' {
    foreach ($sb in (Get-AstFunctionBlock -Path $script:facts -Names @('Get-AvdBuiltInPolicyDefinitionNames'))) {
      . $sb
    }
    $rows = @(
      [pscustomobject]@{ DisplayName = 'Contoso Custom'; BuiltInDefinitionName = 'Azure Virtual Desktop service should use private link' },
      [pscustomobject]@{ DisplayName = 'Customer Only'; BuiltInDefinitionName = 'Contoso Private Policy' }
    )
    $res = Get-AvdBuiltInPolicyDefinitionNames -PolicyAssignments $rows -SchemaPath $script:factsSchema
    @($res) | Should -Be @('Azure Virtual Desktop service should use private link')

    $prePath = Join-Path $TestDrive 'direct-pre-v59.schema.json'
    $schemaObj = Get-Content -LiteralPath $script:factsSchema -Raw | ConvertFrom-Json
    $schemaObj.properties.subscriptions.items.properties.policy.properties.PSObject.Properties.Remove('builtInDefinitions')
    $schemaObj | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $prePath -Encoding UTF8

    Get-AvdBuiltInPolicyDefinitionNames -PolicyAssignments $rows -SchemaPath $prePath | Should -BeNullOrEmpty
  }
}

Describe 'Validator Get-AvdBuiltInPolicyCategory and AVD built-in policy coverage' {
  BeforeAll {
    foreach ($sb in (Get-AstFunctionBlock -Path $script:validator -Names @(
      'Get-Prop', 'Get-FirstProp', 'ConvertTo-DisplayString', 'Add-Check', 'Invoke-Check',
      'Get-AvdBuiltInPolicyCategory', 'Get-AvdBuiltInPolicyCoverage'
    ))) {
      . $sb
    }
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:validator, [ref]$null, [ref]$null)
    $call = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and
        $n.GetCommandName() -eq 'Invoke-Check' -and $n.Extent.Text -match "-Check 'AVD built-in policy coverage'" }, $true) | Select-Object -First 1
    $call | Should -Not -BeNullOrEmpty
    $bodyText = ($call.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }).ScriptBlock.Extent.Text
    $script:coverageBody = [scriptblock]::Create($bodyText.Substring(1, $bodyText.Length - 2))
  }

  It 'classifies all 40 official AVD built-in policy definitions and initiatives across commercial and usgov' {
    foreach ($n in $script:desktopVirtNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'DesktopVirtualization' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -Be 'DesktopVirtualization' -Because $n
    }
    foreach ($n in $script:monitoringCommercialOnlyNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'MonitoringDine' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -BeNullOrEmpty -Because "Commercial-only monitoring name '$n' must not match usgov"
    }
    foreach ($n in $script:monitoringSharedAndUsGovNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'MonitoringDine' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -Be 'MonitoringDine' -Because $n
    }
    foreach ($n in $script:missionNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'Mission' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -Be 'Mission' -Because $n
    }
    foreach ($n in $script:initiativeCommercialOnlyNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'Initiative' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -BeNullOrEmpty -Because "Commercial-only initiative '$n' must not match usgov"
    }
    foreach ($n in $script:initiativeSharedAndUsGovNames) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -Be 'Initiative' -Because $n
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -Be 'Initiative' -Because $n
    }
    foreach ($n in $script:confidentialComputeInitiatives) {
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'commercial' | Should -BeNullOrEmpty -Because "Non-AVD confidential initiative '$n' excluded"
      Get-AvdBuiltInPolicyCategory -DisplayName $n -TargetCloud 'usgov' | Should -BeNullOrEmpty -Because "Confidential initiative '$n' must not match usgov"
    }

    Get-AvdBuiltInPolicyCategory -DisplayName 'Contoso Custom Policy' -TargetCloud 'commercial' | Should -BeNullOrEmpty
    Get-AvdBuiltInPolicyCategory -DisplayName '' -TargetCloud 'usgov' | Should -BeNullOrEmpty
  }

  It 'computes AVD built-in policy coverage across commercial and usgov including initiatives and fails open on lookup errors' {
    $script:SubscriptionScope = '/subscriptions/sub-test-01'
    $script:CurrentPhase = 'Preflight'
    $script:LogMessages = [System.Collections.Generic.List[string]]::new()
    $script:Results = [System.Collections.Generic.List[psobject]]::new()

    function Get-AzPolicyDefinition {
      param($Id, $ErrorAction)
      switch ($Id) {
        '/providers/Microsoft.Authorization/policyDefinitions/dv-1' {
          return [pscustomobject]@{ PolicyType = 'BuiltIn'; DisplayName = 'Configure Azure Virtual Desktop hostpools with private endpoints' }
        }
        '/providers/Microsoft.Authorization/policyDefinitions/mon-comm-1' {
          return [pscustomobject]@{ PolicyType = 'BuiltIn'; DisplayName = 'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Event Hub' }
        }
        '/providers/Microsoft.Authorization/policyDefinitions/mon-gov-1' {
          return [pscustomobject]@{ PolicyType = 'BuiltIn'; DisplayName = 'Enable logging by category group for Host pool (microsoft.desktopvirtualization/hostpools) to Log Analytics' }
        }
        '/providers/Microsoft.Authorization/policyDefinitions/mission-1' {
          return [pscustomobject]@{ PolicyType = 'BuiltIn'; DisplayName = 'Azure Virtual Desktop Host Pools should restrict RDP property configurations' }
        }
        '/providers/Microsoft.Authorization/policyDefinitions/err-1' {
          throw 'AuthorizationFailed'
        }
        default { return $null }
      }
    }
    function Get-AzPolicySetDefinition {
      param($Id, $ErrorAction)
      if ($Id -eq '/providers/Microsoft.Authorization/policySetDefinitions/init-1') {
        return [pscustomobject]@{
          PolicyType       = 'BuiltIn'
          DisplayName      = 'Enable allLogs category group resource logging for supported resources to Log Analytics'
          PolicyDefinition = @(
            [pscustomobject]@{ policyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/mon-gov-1' }
          )
        }
      }
      if ($Id -eq '/providers/Microsoft.Authorization/policySetDefinitions/init-mission') {
        return [pscustomobject]@{
          PolicyType       = 'BuiltIn'
          DisplayName      = 'Control the use of AVD for Cloud in Mission Platforms'
          PolicyDefinition = @()
        }
      }
      throw 'NotFound'
    }
    $script:validatorSawIncludeDescendent = $false
    function Get-AzPolicyAssignment {
      param([switch]$IncludeDescendent, $ErrorAction)
      $script:validatorSawIncludeDescendent = [bool]$IncludeDescendent
      @(
        [pscustomobject]@{ DisplayName = 'Contoso PE'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/dv-1'; EnforcementMode = 'Default' },
        [pscustomobject]@{ DisplayName = 'Contoso EH'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/mon-comm-1'; EnforcementMode = 'DoNotEnforce' },
        [pscustomobject]@{ DisplayName = 'Contoso Mission'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/mission-1'; EnforcementMode = 'Default' },
        [pscustomobject]@{ DisplayName = 'Contoso Init'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/init-1'; EnforcementMode = 'Default' },
        [pscustomobject]@{ DisplayName = 'Contoso Mission Init'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policySetDefinitions/init-mission'; EnforcementMode = 'Default' },
        [pscustomobject]@{ DisplayName = 'Contoso Unreadable'; PolicyDefinitionId = '/providers/Microsoft.Authorization/policyDefinitions/err-1'; EnforcementMode = 'Default' },
        [pscustomobject]@{ DisplayName = 'Contoso Custom'; PolicyDefinitionId = '/subscriptions/sub-test-01/providers/Microsoft.Authorization/policyDefinitions/custom-1'; EnforcementMode = 'Default' }
      )
    }

    # Commercial run: matches DV(1) + MonitoringDine(2: mon-comm-1 & mon-gov-1 via init) + Mission(1) + Initiative(2: allLogs + Mission) = 6
    $Cloud = 'commercial'
    $script:Results.Clear()
    & $script:coverageBody
    $script:validatorSawIncludeDescendent | Should -BeTrue -Because 'AVD built-in policy coverage must include RG-scoped assignments'
    $commCheck = @($script:Results | Where-Object Check -eq 'AVD built-in policy coverage')[0]
    $commCheck.Status | Should -Be 'PASS'
    $commCheck.Detail | Should -Match 'Matched 6 of 33'
    $commCheck.Detail | Should -Match 'DesktopVirtualization=1'
    $commCheck.Detail | Should -Match 'MonitoringDine=2'
    $commCheck.Detail | Should -Match 'Mission=1'
    $commCheck.Detail | Should -Match 'Initiative=2'
    $commCheck.Detail | Should -Match '1 matched assignment\(s\) use DoNotEnforce'

    # USGov run: commercial-only mon-comm-1 and init-1 are excluded, leaving DV(1) + MonitoringDine(1: mon-gov-1 via init) + Mission(1) + Initiative(1: Mission) = 4
    $Cloud = 'usgov'
    $script:Results.Clear()
    & $script:coverageBody
    $govCheck = @($script:Results | Where-Object Check -eq 'AVD built-in policy coverage')[0]
    $govCheck.Status | Should -Be 'PASS'
    $govCheck.Detail | Should -Match 'Matched 4 of 18'
    $govCheck.Detail | Should -Match 'MonitoringDine=1'
    $govCheck.Detail | Should -Match 'Initiative=1'

    # Empty assignments -> INFO (never fails)
    function Get-AzPolicyAssignment { param([switch]$IncludeDescendent, $ErrorAction) @() }
    $script:Results.Clear()
    & $script:coverageBody
    $emptyCheck = @($script:Results | Where-Object Check -eq 'AVD built-in policy coverage')[0]
    $emptyCheck.Status | Should -Be 'INFO'
    $emptyCheck.Detail | Should -Match '0 of 18'
  }

  It 'deduplicates differing-case DisplayNames in Get-AvdBuiltInPolicyCoverage so MatchedTotal never double-counts' {
    $mixedCaseAssignments = @(
      [pscustomobject]@{
        DisplayName           = 'Prod PE 1'
        BuiltInDefinitionName = 'Configure Azure Virtual Desktop hostpools with private endpoints'
        EnforcementMode       = 'Default'
      },
      [pscustomobject]@{
        DisplayName           = 'Prod PE 2 (lowercase variant)'
        BuiltInDefinitionName = 'configure azure virtual desktop hostpools with private endpoints'
        EnforcementMode       = 'Default'
      }
    )
    $cov = Get-AvdBuiltInPolicyCoverage -Assignments $mixedCaseAssignments -TargetCloud 'commercial'
    $cov.MatchedTotal | Should -Be 1 -Because 'differing-case variants of the same built-in must deduplicate'
    $cov.CategoryCounts.DesktopVirtualization | Should -Be 1
  }
}
