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

  It 'runs -AsBuilt -Log cleanly in a fresh pwsh process without LASTEXITCODE StrictMode error, ZIP lock, or NoTypeInformation warning' {
    $out = Join-Path $TestDrive 'run-asbuilt-log'
    New-Item -ItemType Directory -Path $out | Out-Null
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakes'; Remove-Variable -Name LASTEXITCODE -Scope Global -ErrorAction SilentlyContinue; & '$collector' -OutputPath '$out' -Planes @('azure') -AsBuilt -Log; `$ec = Get-Variable -Name LASTEXITCODE -ValueOnly -ErrorAction SilentlyContinue; if (`$null -eq `$ec) { exit 0 } else { exit `$ec }"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    $text | Should -Not -Match 'ZIP creation failed'
    $text | Should -Not -Match 'NoTypeInformation.*obsolete'
    @(Get-ChildItem -Path $out -Filter '*.zip').Count | Should -Be 1
    @(Get-ChildItem -Path $out -Recurse -Filter 'collection-transcript.log').Count | Should -Be 1
    $abDir = @(Get-ChildItem -Path $out -Directory -Filter '*-as-built')
    $abDir.Count | Should -Be 1
    foreach ($fn in @('as-built.html', 'as-built.md', 'as-built.docx')) {
      (Test-Path -LiteralPath (Join-Path $abDir[0].FullName $fn)) | Should -BeTrue -Because "expected $fn"
    }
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

Describe 'collector: RG-scoped Arc RBAC helper (standing: guarded) offline matrix' {
  BeforeAll {
    $script:root = Split-Path -Parent $PSScriptRoot
    $script:pwsh = (Get-Process -Id $PID).Path
    $tokens = $null
    $errors = $null
    $collectorAst = [System.Management.Automation.Language.Parser]::ParseFile(
      (Join-Path $script:root 'avd_current_state_collector.ps1'),
      [ref]$tokens,
      [ref]$errors
    )
    foreach ($fnName in @('Get-PropValue', 'Invoke-AvdArcRbacRestPaged', 'Get-AvdArcHostPoolRbacSummary')) {
      $fnAst = $collectorAst.Find({
        param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
      }, $true)
      if ($null -ne $fnAst) {
        Invoke-Expression $fnAst.Extent.Text
      }
    }
    $script:subId = '11111111-2222-4333-8444-555555555555'
    $script:miSysPid = 'aaaaaaaa-1111-4111-8111-111111111111'
    $script:miUserPid = 'bbbbbbbb-2222-4222-8222-222222222222'
    $script:readerRoleId = "/subscriptions/$($script:subId)/providers/Microsoft.Authorization/roleDefinitions/acdd72a7-3385-48ef-bd42-f606fba81ae7"
    $script:hpId = "/subscriptions/$($script:subId)/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-hyb"
    $script:rg1 = "/subscriptions/$($script:subId)/resourceGroups/rg-arc-1"
    $script:rg2 = "/subscriptions/$($script:subId)/resourceGroups/rg-arc-2"
  }

  It 'resolves SystemAssigned and UserAssigned MI with Reader to true, and missing MI to false' {
    $rowsSys = @{
      'microsoft.desktopvirtualization/hostpools' = @(
        [pscustomobject]@{ id = $script:hpId; identity = [pscustomobject]@{ type = 'SystemAssigned'; principalId = $script:miSysPid } }
      )
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = @(
        [pscustomobject]@{ id = "$($script:hpId)/sessionHosts/h1"; properties = [pscustomobject]@{ resourceId = "$($script:rg1)/providers/Microsoft.HybridCompute/machines/m1" } }
      )
    }
    $invSys = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{
        StatusCode = 200
        Content    = (@{
          value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId } })
        } | ConvertTo-Json -Depth 8)
      }
    }
    $resSys = Get-AvdArcHostPoolRbacSummary -Rows $rowsSys -RestInvoker $invSys -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $resSys.InsufficientScope | Should -BeFalse
    $resSys.Records[0].assigned | Should -BeTrue

    $rowsUai = @{
      'microsoft.desktopvirtualization/hostpools' = @(
        [pscustomobject]@{
          id       = $script:hpId
          identity = [pscustomobject]@{
            type                   = 'UserAssigned'
            userAssignedIdentities = [pscustomobject]@{ '/subscriptions/s/rg/id1' = [pscustomobject]@{ principalId = $script:miUserPid } }
          }
        }
      )
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = $rowsSys['microsoft.desktopvirtualization/hostpools/sessionhosts']
    }
    $invUai = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{
        StatusCode = 200
        Content    = (@{
          value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miUserPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId } })
        } | ConvertTo-Json -Depth 8)
      }
    }
    $resUai = Get-AvdArcHostPoolRbacSummary -Rows $rowsUai -RestInvoker $invUai -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $resUai.Records[0].assigned | Should -BeTrue

    $rowsNoMi = @{
      'microsoft.desktopvirtualization/hostpools' = @([pscustomobject]@{ id = $script:hpId; identity = [pscustomobject]@{ type = 'None' } })
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = $rowsSys['microsoft.desktopvirtualization/hostpools/sessionhosts']
    }
    $resNoMi = Get-AvdArcHostPoolRbacSummary -Rows $rowsNoMi -RestInvoker $invSys -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $resNoMi.InsufficientScope | Should -BeFalse
    $resNoMi.Records[0].assigned | Should -BeFalse
    $resNoMi.Records[0].errorCode | Should -Be 'RBAC_NO_IDENTITY'
  }

  It 'omits assigned (never false) on custom-role NotActions, Group assignment, ABAC condition, eligible-only PIM, denyAssignments, and truncated nextLink' {
    $baseRows = @{
      'microsoft.desktopvirtualization/hostpools' = @(
        [pscustomobject]@{ id = $script:hpId; identity = [pscustomobject]@{ type = 'SystemAssigned'; principalId = $script:miSysPid } }
      )
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = @(
        [pscustomobject]@{ id = "$($script:hpId)/sessionHosts/h1"; properties = [pscustomobject]@{ resourceId = "$($script:rg1)/providers/Microsoft.HybridCompute/machines/m1" } }
      )
    }

    # 1. Custom role with NotActions
    $customRoleId = "/subscriptions/$($script:subId)/providers/Microsoft.Authorization/roleDefinitions/99999999-1111-4111-8111-111111111111"
    $invNotActions = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      if ($p -like '*roleDefinitions*') {
        return @{ StatusCode = 200; Content = '{"properties":{"permissions":[{"actions":["*/read"],"notActions":["Microsoft.HybridCompute/machines/read"]}]}}' }
      }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $customRoleId } }) } | ConvertTo-Json -Depth 8) }
    }
    $r1 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invNotActions -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r1.Records[0].assigned | Should -BeNullOrEmpty
    $r1.Records[0].errorCode | Should -Be 'RBAC_CUSTOM_NOT_ACTIONS'

    # 2. Group assignment holding Reader
    $invGroup = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = 'cccccccc-1111-4111-8111-111111111111'; principalType = 'Group'; roleDefinitionId = $script:readerRoleId } }) } | ConvertTo-Json -Depth 8) }
    }
    $r2 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invGroup -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r2.Records[0].assigned | Should -BeNullOrEmpty
    $r2.Records[0].errorCode | Should -Be 'RBAC_GROUP_ASSIGNMENT'

    # 3. ABAC condition
    $invAbac = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId; condition = '@Resource[tag] StringEquals "avd"' } }) } | ConvertTo-Json -Depth 8) }
    }
    $r3 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invAbac -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r3.Records[0].assigned | Should -BeNullOrEmpty
    $r3.Records[0].errorCode | Should -Be 'RBAC_ABAC_CONDITION'

    # 4. Eligible-only PIM
    $invPim = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId; assignmentType = 'Eligible' } }) } | ConvertTo-Json -Depth 8) }
    }
    $r4 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invPim -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r4.Records[0].assigned | Should -BeNullOrEmpty
    $r4.Records[0].errorCode | Should -Be 'RBAC_PIM_ELIGIBLE_ONLY'

    # 5. Active denyAssignments entry
    $invDeny = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[{"id":"da-1"}]}' } }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId } }) } | ConvertTo-Json -Depth 8) }
    }
    $r5 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invDeny -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r5.Records[0].assigned | Should -BeNullOrEmpty
    $r5.Records[0].errorCode | Should -Be 'RBAC_DENY_ASSIGNMENT_PRESENT'

    # 6. Truncated @odata.nextLink pagination
    $invTrunc = {
      param($p)
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      return @{ StatusCode = 200; Content = '{"value":[],"@odata.nextLink":"https://management.azure.com/next?page=2"}' }
    }
    $r6 = Get-AvdArcHostPoolRbacSummary -Rows $baseRows -RestInvoker $invTrunc -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $r6.InsufficientScope | Should -BeTrue
    $r6.Records[0].assigned | Should -BeNullOrEmpty
    $r6.Records[0].errorCode | Should -Be 'RBAC_PAGINATION_TRUNCATED'
  }

  It 'enforces multi-RG false > omit > true precedence (RG1=false + RG2=403 -> false; RG1=true + RG2=403 -> omit) and handles 429 Retry-After cap' {
    $multiRows = @{
      'microsoft.desktopvirtualization/hostpools' = @(
        [pscustomobject]@{ id = $script:hpId; identity = [pscustomobject]@{ type = 'SystemAssigned'; principalId = $script:miSysPid } }
      )
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = @(
        [pscustomobject]@{ id = "$($script:hpId)/sessionHosts/h1"; properties = [pscustomobject]@{ resourceId = "$($script:rg1)/providers/Microsoft.HybridCompute/machines/m1" } },
        [pscustomobject]@{ id = "$($script:hpId)/sessionHosts/h2"; properties = [pscustomobject]@{ resourceId = "$($script:rg2)/providers/Microsoft.HybridCompute/machines/m2" } }
      )
    }

    # RG1=false, RG2=403 -> pool assigned = $false, InsufficientScope = $true
    $invFalse403 = {
      param($p)
      if ($p -like '*rg-arc-2*') { return @{ StatusCode = 403; Content = 'Forbidden' } }
      return @{ StatusCode = 200; Content = '{"value":[]}' }
    }
    $rFalse403 = Get-AvdArcHostPoolRbacSummary -Rows $multiRows -RestInvoker $invFalse403 -SleepAction { param($s) $null = $s } -LogAction { param($m, $l) $null = $m, $l }
    $rFalse403.InsufficientScope | Should -BeTrue
    $rFalse403.Records[0].assigned | Should -BeFalse

    # RG1=true (after capped 429 Retry-After=999), RG2=403 -> pool assigned = $null (omit), InsufficientScope = $true
    $script:sleepRecorded = @()
    $script:attempt429 = 0
    $invTrue403 = {
      param($p)
      if ($p -like '*rg-arc-2*') { return @{ StatusCode = 403; Content = 'Forbidden' } }
      if ($p -like '*denyAssignments*') { return @{ StatusCode = 200; Content = '{"value":[]}' } }
      $script:attempt429++
      if ($script:attempt429 -eq 1) {
        return @{ StatusCode = 429; Content = 'TooManyRequests'; Headers = @{ 'Retry-After' = '999' } }
      }
      return @{ StatusCode = 200; Content = (@{ value = @(@{ properties = @{ scope = $script:rg1; principalId = $script:miSysPid; principalType = 'ServicePrincipal'; roleDefinitionId = $script:readerRoleId } }) } | ConvertTo-Json -Depth 8) }
    }
    $rTrue403 = Get-AvdArcHostPoolRbacSummary -Rows $multiRows -RestInvoker $invTrue403 -MaxRetryDelaySeconds 5 `
      -SleepAction { param($s) $script:sleepRecorded += $s } -LogAction { param($m, $l) $null = $m, $l }
    $script:sleepRecorded | Should -Be @(5)
    $rTrue403.InsufficientScope | Should -BeTrue
    $rTrue403.Records[0].assigned | Should -BeNullOrEmpty
  }

  It 'never leaks canary GUIDs or exception bodies on 403/exception and marks PlanesCollected.azure partial/insufficient-scope end-to-end' {
    $canary = 'deadbeef-1234-4567-89ab-cdef01234567'
    $canaryMsg = "AuthorizationFailed secret-token-$canary on rg-arc-secret"

    # 1. Direct helper exception stream check
    $capturedLogs = [System.Collections.Generic.List[string]]::new()
    $rows = @{
      'microsoft.desktopvirtualization/hostpools' = @(
        [pscustomobject]@{ id = $script:hpId; identity = [pscustomobject]@{ type = 'SystemAssigned'; principalId = $script:miSysPid } }
      )
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = @(
        [pscustomobject]@{ id = "$($script:hpId)/sessionHosts/h1"; properties = [pscustomobject]@{ resourceId = "$($script:rg1)/providers/Microsoft.HybridCompute/machines/m1" } }
      )
    }
    $invThrows = { param($p) $null = $p; throw $canaryMsg }
    $rThrow = Get-AvdArcHostPoolRbacSummary -Rows $rows -RestInvoker $invThrows -SleepAction { param($s) $null = $s } `
      -LogAction { param($m, $l) [void]$capturedLogs.Add("$l::$m") }
    $rThrow.InsufficientScope | Should -BeTrue
    $rThrow.Records[0].assigned | Should -BeNullOrEmpty
    (($capturedLogs -join "`n") + ($rThrow | ConvertTo-Json -Depth 6)) | Should -Not -Match $canary
    (($capturedLogs -join "`n") + ($rThrow | ConvertTo-Json -Depth 6)) | Should -Not -Match 'secret-token|AuthorizationFailed|rg-arc-secret'

    # 2. Full end-to-end collector run with FAKEAZ_ROUTES returning 403 + canary GUID
    $out = Join-Path $TestDrive 'run-rbac-403'
    $routesFile = Join-Path $TestDrive 'rbac-routes.json'
    New-Item -ItemType Directory -Path $out -Force | Out-Null
    @(
      @{
        match   = "where type =~ 'microsoft\.desktopvirtualization/hostpools'"
        status  = 200
        content = @{ data = @(@{ id = $script:hpId; name = 'hp-hyb'; location = 'eastus2'; identity = @{ type = 'SystemAssigned'; principalId = $script:miSysPid }; properties = @{ hostPoolType = 'Pooled'; loadBalancerType = 'BreadthFirst'; maxSessionLimit = 8 } }) }
      },
      @{
        match   = "where type =~ 'microsoft\.desktopvirtualization/hostpools/sessionhosts'"
        status  = 200
        content = @{ data = @(@{ id = "$($script:hpId)/sessionHosts/h1"; properties = @{ resourceId = "$($script:rg1)/providers/Microsoft.HybridCompute/machines/m1"; status = 'Available' } }) }
      },
      @{
        match   = '/resourceGroups/.*/providers/Microsoft\.Authorization/(roleAssignments|denyAssignments)'
        status  = 403
        content = @{ error = @{ code = 'AuthorizationFailed'; message = $canaryMsg } }
      }
    ) | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $routesFile -Encoding UTF8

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
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakes'; & '$collector' -Planes @('azure') -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
      $env:FAKEAZ_ROUTES = $saved.FAKEAZ_ROUTES
    }

    $logText = ($log | Out-String)
    $code | Should -Be 0 -Because $logText
    $logText | Should -Not -Match $canary
    $logText | Should -Not -Match 'AuthorizationFailed|secret-token|rg-arc-secret'

    $manifestFile = Get-ChildItem -Path $out -Recurse -Filter 'manifest.json' | Select-Object -First 1
    $manifest = Get-Content -LiteralPath $manifestFile.FullName -Raw | ConvertFrom-Json
    $manifest.PlanesCollected.azure.status | Should -Be 'partial'
    $manifest.PlanesCollected.azure.reason | Should -Be 'insufficient-scope'

    $arcRbacFile = Get-ChildItem -Path $out -Recurse -Filter 'arc-rbac.json' | Select-Object -First 1
    $arcRbacFile | Should -Not -BeNullOrEmpty
    $arcRbacText = Get-Content -LiteralPath $arcRbacFile.FullName -Raw
    $arcRbacText | Should -Not -Match $canary
    $arcRbacText | Should -Not -Match $script:miSysPid
    $arcRbacText | Should -Not -Match 'rg-arc-1|rg-arc-secret'
    $arcRbacRows = @($arcRbacText | ConvertFrom-Json)
    $arcRbacRows[0].assigned | Should -BeNullOrEmpty
    $arcRbacRows[0].errorCode | Should -Be 'RBAC_READ_FORBIDDEN'
  }
}
