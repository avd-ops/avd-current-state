#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Fake-backed validator hardening, security, multi-plane, and 200-host / 20-pool + 429/503 stress tests.
# NOTE: Live ARM $skipToken paging and live Azure quota-bucket HTTP 429 behavior are mock-tested only.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:validatorPath = Join-Path $script:root 'avd_deployment_validator.ps1'

  Import-Module (Join-Path $script:root 'lib/AvdRebuild.psm1') -Force

  $tokens = $null
  $errors = $null
  $script:validatorAst = [System.Management.Automation.Language.Parser]::ParseFile($script:validatorPath, [ref]$tokens, [ref]$errors)
  if (@($errors).Count -gt 0) {
    throw "Validator parse errors: $($errors[0].Message)"
  }

  $script:helpersToLoad = @(
    'Protect-LogText',
    'ConvertTo-SafeLongPath',
    'Test-SafeArchiveEntry',
    'Get-ValidatorRetryDelay',
    'Invoke-ValidatorRestWithRetry',
    'Get-CachedRoleAssignment',
    'Get-CachedSessionHost',
    'Get-CachedPolicyDefinition',
    'Get-CachedPolicySetDefinition',
    'Write-Log',
    'Get-Prop',
    'Get-FirstProp',
    'ConvertTo-DisplayString',
    'Add-Check',
    'Add-SkippedCheck',
    'Invoke-Check',
    'Write-Section',
    'Import-RequiredModule',
    'Get-ResourceGroupFromId',
    'Get-ResourceNameFromId',
    'Get-SubnetUsableIpCount',
    'Test-PortRangeCoversPort',
    'Test-AvdPowerOnRole',
    'Get-AvdHybridPostDeploymentInventory',
    'Get-AvdAzureLocalClusterValidationCheck',
    'Get-AvdHybridHostPoolValidationCheck',
    'Resolve-AvdHybridCheckOutcome',
    'ConvertTo-AvdHybridValidatorStatus',
    'Get-TripwirePosture',
    'Test-EstateTripwire',
    'Invoke-PreflightValidation',
    'Invoke-PostDeploymentValidation',
    'Test-AvdHostPool',
    'Test-ProfileStorage',
    'Invoke-MultiPlanePreflightValidation',
    'Invoke-MultiPlanePostDeploymentValidation',
    'Get-AvdBuiltInPolicyCategory',
    'Get-AvdBuiltInPolicyCoverage',
    'Get-PolicyParameterValue',
    'Resolve-PolicyParameterReference',
    'Get-PolicyMemberParameterValue',
    'Get-PolicyDefinitionEffect',
    'Add-AllowedListCheck',
    'Get-AvdPinnedHostEndpoints',
    'Test-AvdEndpoints'
  )

  foreach ($fnName in $script:helpersToLoad) {
    $fnAst = $script:validatorAst.Find({
      param($n)
      $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
    }, $true)
    if ($null -ne $fnAst) {
      $fnText = $fnAst.Extent.Text
      if ($fnName -in @('Invoke-MultiPlanePreflightValidation', 'Invoke-MultiPlanePostDeploymentValidation')) {
        $fnText = $fnText.Replace('$PSScriptRoot', "'$($script:root)'")
      }
      . ([scriptblock]::Create($fnText))
    }
  }
  Set-Alias -Name Ensure-Module -Value Import-RequiredModule -Scope Script
  Set-Alias -Name Add-SkippedChecks -Value Add-SkippedCheck -Scope Script
  Set-Alias -Name Test-EstateTripwires -Value Test-EstateTripwire -Scope Script

  # Ensure optional/external cmdlets exist as stubs for Pester Mock in environments without Az.Monitor/PowerShellGet.
  if (-not (Get-Command Install-Module -ErrorAction SilentlyContinue)) {
    function script:Install-Module { param($Name, $Scope, $Repository, $MinimumVersion, $MaximumVersion, $ErrorAction) }
  }
  if (-not (Get-Command Get-AzDiagnosticSetting -ErrorAction SilentlyContinue)) {
    function script:Get-AzDiagnosticSetting { param($ResourceId, $ErrorAction) }
  }
  if (-not (Get-Command Get-AzResourceLock -ErrorAction SilentlyContinue)) {
    function script:Get-AzResourceLock { param($Scope, $ErrorAction) }
  }

  function script:Reset-ValidatorState {
    $script:CurrentPhase = 'Preflight'
    $script:Results = [System.Collections.Generic.List[psobject]]::new()
    $script:LogMessages = [System.Collections.Generic.List[string]]::new()
    $script:RoleAssignmentCache = @{}
    $script:SessionHostCache = @{}
    $script:PolicyDefinitionCache = @{}
    $script:PolicySetDefinitionCache = @{}
    $script:VmsByRgCache = @{}
    $script:ExtensionsByRgCache = @{}
    $script:AllVms = $null
    $script:AllExtensions = $null
    $script:AllVnetsForDns = @()
    $script:AllScalingPlans = @()
    $script:ProtectedVmIds = @()
    $script:AllNics = @()
    $script:HybridInventory = $null
    $script:LoadedManifests = $null
    $script:ResolvedPlanes = @('azure', 'entra', 'intune', 'm365', 'power-platform')
    $script:Cloud = 'commercial'
    $script:Mode = 'Both'
    $script:SubscriptionScope = '/subscriptions/11111111-2222-3333-4444-555555555555'
    $script:Context = [pscustomobject]@{
      Account     = [pscustomobject]@{ Id = 'reader@contoso.com'; Type = 'User' }
      Tenant      = [pscustomobject]@{ Id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' }
      Environment = [pscustomobject]@{ Name = 'AzureCloud' }
    }
    $script:targetSubscription = [pscustomobject]@{
      Id    = '11111111-2222-3333-4444-555555555555'
      Name  = 'sub-avd-test'
      State = 'Enabled'
    }
    $script:ModuleVersionBounds = @{
      'Az.Accounts'              = @{ Min = '2.12.0'; Max = '5.99.99' }
      'Az.Resources'             = @{ Min = '6.0.0';  Max = '10.99.99' }
      'Az.Compute'               = @{ Min = '5.0.0';  Max = '11.99.99' }
      'Az.Network'               = @{ Min = '5.0.0';  Max = '8.99.99' }
      'Az.Storage'               = @{ Min = '5.0.0';  Max = '9.99.99' }
      'Az.DesktopVirtualization' = @{ Min = '3.0.0';  Max = '6.99.99' }
    }
    $script:VnetDependentChecks = @('VNet region', 'VNet DNS', 'VNet peerings', 'Session host subnet')
    $script:SubnetDependentChecks = @('Subnet IP capacity', 'Subnet delegation', 'Outbound connectivity', 'Subnet NSG', 'NSG egress to AVD')
    $script:Location = 'eastus2'
    $script:MetadataLocation = 'eastus2'
    $script:ResourceGroupName = ''
    $script:VirtualNetworkName = ''
    $script:VirtualNetworkResourceGroup = ''
    $script:SubnetName = ''
    $script:SessionHostCount = 0
    $script:SessionHostVmSize = ''
    $script:HostPoolName = ''
    $script:WorkspaceName = ''
    $script:ApplicationGroupName = ''
    $script:StorageAccountName = ''
    $script:StorageAccountResourceGroup = ''
    $script:FileShareName = ''
    $script:AppAttachStorageAccountName = ''
    $script:AppAttachStorageAccountResourceGroup = ''
    $script:AppAttachFileShareName = ''
    $script:LogAnalyticsWorkspaceName = ''
    $script:LogAnalyticsResourceGroup = ''
    $script:ImageId = ''
    $script:DomainName = ''
    $script:MaxHeartbeatAgeMinutes = 30
    $script:IpBufferPercent = 20
    $script:IncludeNetworkProbe = $false
    $script:ModuleAvailable = @{
      'Az.OperationalInsights' = $false
      'Az.Monitor'             = $false
      'Az.RecoveryServices'    = $false
    }
  }
}

Describe 'Ensure-Module / Import-RequiredModule check-only default vs -AutoInstallModules' {
  BeforeEach { Reset-ValidatorState }
  It 'removes unconditional Install-Module -Force -AllowClobber and never uses -SkipPublisherCheck' {
    $raw = Get-Content -LiteralPath $script:validatorPath -Raw
    $raw | Should -Not -Match 'Install-Module[^\r\n]*-Force'
    $raw | Should -Not -Match 'Install-Module[^\r\n]*-AllowClobber'
    $raw | Should -Not -Match 'Install-Module[^\r\n]*-SkipPublisherCheck'
  }

  It 'fails fast in check-only mode with exact pinned Install-Module and offline Save-Module guidance' {
    Mock Get-Module { $null } -ParameterFilter { $ListAvailable -and $Name -eq 'Az.FakeMissing' }
    Mock Install-Module { throw 'Install-Module must not be called in check-only default mode' }

    $err = $null
    try {
      Import-RequiredModule -ModuleName 'Az.FakeMissing' -MinimumVersion '1.0.0' -MaximumVersion '2.9.9'
    } catch {
      $err = $_.Exception.Message
    }
    $err | Should -Match 'Install-Module -Name Az\.FakeMissing -Scope CurrentUser -Repository PSGallery -MinimumVersion 1\.0\.0 -MaximumVersion 2\.9\.9'
    $err | Should -Match 'Save-Module -Name Az\.FakeMissing -Path <offline-dir> -Repository PSGallery -MinimumVersion 1\.0\.0 -MaximumVersion 2\.9\.9'
    $err | Should -Not -Match '-SkipPublisherCheck'
    Should -Invoke Install-Module -Times 0
  }

  It 'calls Install-Module with pinned bounds only when -AutoInstallModules is supplied' {
    Mock Get-Module { $null } -ParameterFilter { $ListAvailable -and $Name -eq 'Az.FakeOptIn' }
    Mock Install-Module { }
    Mock Import-Module { }

    Import-RequiredModule -ModuleName 'Az.FakeOptIn' -AutoInstallModules -MinimumVersion '3.0.0' -MaximumVersion '3.99.99' | Should -BeTrue
    Should -Invoke Install-Module -Times 1 -ParameterFilter {
      $Name -eq 'Az.FakeOptIn' -and
      $Scope -eq 'CurrentUser' -and
      $Repository -eq 'PSGallery' -and
      $MinimumVersion -eq '3.0.0' -and
      $MaximumVersion -eq '3.99.99'
    }
    Should -Invoke Import-Module -Times 1
  }
}

Describe 'ConvertTo-SafeLongPath and archive boundary hardening' {
  BeforeAll {
    $script:sandboxRoot = Join-Path $TestDrive 'safe-root'
    New-Item -ItemType Directory -Path $script:sandboxRoot -Force | Out-Null
  }

  It 'accepts safe relative paths inside root and rejects rooted, UNC, device, traversal, ADS, and trailing dot/space' {
    $ok = ConvertTo-SafeLongPath -Path 'reports\validation-report.md' -Root $script:sandboxRoot
    $ok.StartsWith(([System.IO.Path]::GetFullPath($script:sandboxRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase) | Should -BeTrue

    $bad = @(
      '..\escape.txt',
      'sub\..\..\escape.txt',
      'C:\Windows\System32\cmd.exe',
      '\\server\share\file.txt',
      '\\.\pipe\test',
      '\\?\C:\temp\file.txt',
      'report.md:ads',
      'dir\bad.',
      'dir\bad '
    )
    foreach ($p in $bad) {
      { Test-SafeArchiveEntry -EntryPath $p -DestinationRoot $script:sandboxRoot } | Should -Throw -Because "path '$p' must be rejected"
    }
  }

  It 'applies \\?\ prefix with -Force on Windows paths >= 240 chars only after canonicalization' {
    $longSeg = ('a' * 80) + '\' + ('b' * 80) + '\' + ('c' * 80) + '\report.md'
    $res = ConvertTo-SafeLongPath -Path $longSeg -Root $script:sandboxRoot -Force
    $isWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows))
    if ($isWin) {
      $res.StartsWith('\\?\', [System.StringComparison]::Ordinal) | Should -BeTrue
    } else {
      $res.StartsWith('\\?\', [System.StringComparison]::Ordinal) | Should -BeFalse
      $expectedPrefix = [System.IO.Path]::GetFullPath($script:sandboxRoot).TrimEnd('/') + '/'
      $res.StartsWith($expectedPrefix, [System.StringComparison]::Ordinal) | Should -BeTrue
    }
  }

  It 'rejects symlink/junction reparse-point escape under destination root' {
    $outside = Join-Path $TestDrive 'outside-target'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $linkPath = Join-Path $script:sandboxRoot 'linked-dir'
    $isWin = ($PSVersionTable.PSEdition -eq 'Desktop') -or ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows))
    $linkType = if ($isWin) { 'Junction' } else { 'SymbolicLink' }
    $created = $false
    try {
      New-Item -ItemType $linkType -Path $linkPath -Target $outside -ErrorAction Stop | Out-Null
      $created = $true
    } catch {
      Set-ItResult -Skipped -Because "$linkType creation not permitted in this environment."
    }
    if ($created) {
      { Test-SafeArchiveEntry -EntryPath 'linked-dir\payload.txt' -DestinationRoot $script:sandboxRoot } | Should -Throw '*reparse*'
      { Test-SafeArchiveEntry -EntryPath 'linked-dir/payload.txt' -DestinationRoot $script:sandboxRoot } | Should -Throw '*reparse*'
    }
  }
}

Describe 'Multi-plane validator wiring (-Invoker, -Cloud, and $res.Data.*)' {
  BeforeEach { Reset-ValidatorState }
  BeforeAll {
    $script:multiPlaneInvoker = {
      param([string]$Path)
      $payload = if ($Path -match 'subscribedSkus') {
        @{ value = @(@{ skuId = 's1' }, @{ skuId = 's2' }) }
      } elseif ($Path -match 'conditionalAccess/policies') {
        @{ value = @(@{ id = 'ca1' }) }
      } elseif ($Path -match '/groups$') {
        @{ value = @(@{ id = 'g1' }, @{ id = 'g2' }, @{ id = 'g3' }) }
      } elseif ($Path -match 'managedDevices') {
        @{ value = @(@{ id = 'md1' }, @{ id = 'md2' }) }
      } elseif ($Path -match 'configurationPolicies$') {
        @{ value = @(@{ id = 'cp1' }) }
      } elseif ($Path -match 'admin/sharepoint/settings') {
        @{ value = @(@{ id = 'sp1' }) }
      } elseif ($Path -match 'scopes/admin/environments') {
        @{ value = @(@{ name = 'env1' }, @{ name = 'env2' }) }
      } elseif ($Path -match 'scopes/admin/apiPolicies') {
        @{ value = @(@{ name = 'dlp1' }) }
      } else {
        @{ value = @() }
      }
      return @{ StatusCode = 200; Content = ($payload | ConvertTo-Json -Depth 5 -Compress); Headers = @{} }
    }
  }

  It 'passes -Invoker and -Cloud (usgov) and reads $res.Data.* across preflight and post-deployment' {
    $seenHosts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $trackingInvoker = {
      param([string]$Path)
      $u = [System.Uri]$Path
      [void]$seenHosts.Add($u.Host)
      & $script:multiPlaneInvoker $Path
    }

    Invoke-MultiPlanePreflightValidation -Invoker $trackingInvoker -TargetCloud 'usgov'
    Invoke-MultiPlanePostDeploymentValidation -Invoker $trackingInvoker -TargetCloud 'usgov'

    $seenHosts.Contains('graph.microsoft.us') | Should -BeTrue
    $seenHosts.Contains('high.api.bap.microsoft.us') | Should -BeTrue

    $entraPre = $script:Results | Where-Object { $_.Phase -eq 'Preflight' -and $_.Category -eq 'Entra ID' }
    $entraPre.Status | Should -Be 'PASS'
    $entraPre.Detail | Should -Match '2 subscribed license SKU'

    $entraPost = $script:Results | Where-Object { $_.Phase -eq 'PostDeployment' -and $_.Category -eq 'Entra ID' }
    $entraPost.Status | Should -Be 'PASS'
    $entraPost.Detail | Should -Match '3 group\(s\) and 1 Conditional Access'

    $intunePost = $script:Results | Where-Object { $_.Phase -eq 'PostDeployment' -and $_.Category -eq 'Intune' }
    $intunePost.Status | Should -Be 'PASS'
    $intunePost.Detail | Should -Match '2 managed device\(s\) and 1 configuration policy'

    $m365Post = $script:Results | Where-Object { $_.Phase -eq 'PostDeployment' -and $_.Category -eq 'Microsoft 365' }
    $m365Post.Status | Should -Be 'PASS'
    $m365Post.Detail | Should -Match '1 M365 policy/policies and SharePoint tenant settings'

    $ppPost = $script:Results | Where-Object { $_.Phase -eq 'PostDeployment' -and $_.Category -eq 'Power Platform' }
    $ppPost.Status | Should -Be 'PASS'
    $ppPost.Detail | Should -Match '1 DLP policy/policies and 2 environment\(s\)'
  }

  It 'degrades gracefully to SKIP when invoker returns 403 unconsented' {
    $deny = { param([string]$Path) $null = $Path; @{ StatusCode = 403; Content = '' } }
    Invoke-MultiPlanePreflightValidation -Invoker $deny -TargetCloud 'commercial'
    @($script:Results | Where-Object { $_.Status -eq 'SKIP' }).Count | Should -Be 4
  }
}

Describe 'Fake-backed Preflight and Report/Provenance/-Log contracts' {
  BeforeEach { Reset-ValidatorState }
  It 'runs Invoke-PreflightValidation end-to-end with fakes and records structured checks' {
    Mock Get-AzResourceGroup { @([pscustomobject]@{ ResourceGroupName = 'rg-avd' }) }
    Mock Get-AzRoleAssignment { @([pscustomobject]@{ RoleDefinitionName = 'Reader'; SignInName = 'reader@contoso.com' }) }
    Mock Get-AzResourceProvider {
      param($ProviderNamespace, [switch]$ListAvailable)
      if ($ListAvailable) {
        return @(
          'Microsoft.DesktopVirtualization',
          'Microsoft.Compute',
          'Microsoft.Network',
          'Microsoft.Storage',
          'Microsoft.KeyVault',
          'Microsoft.OperationalInsights',
          'Microsoft.Insights',
          'Microsoft.ManagedIdentity',
          'Microsoft.GuestConfiguration',
          'Microsoft.RecoveryServices'
        ) | ForEach-Object { [pscustomobject]@{ ProviderNamespace = $_; RegistrationState = 'Registered' } }
      }
      [pscustomobject]@{ ProviderNamespace = $(if ($ProviderNamespace) { $ProviderNamespace } else { 'Microsoft.DesktopVirtualization' }); RegistrationState = 'Registered' }
    }
    Mock Get-AzPolicyAssignment { @() }
    Mock Get-AzVMUsage { @([pscustomobject]@{ Name = [pscustomobject]@{ LocalizedValue = 'Total Regional vCPUs' }; CurrentValue = 4; Limit = 100 }) }

    Invoke-PreflightValidation
    @($script:Results | Where-Object { $_.Category -eq 'Identity' -and $_.Status -eq 'PASS' }).Count | Should -BeGreaterOrEqual 1
    @($script:Results | Where-Object { $_.Status -eq 'FAIL' }).Count | Should -Be 0
  }

  It 'redacts bearer tokens, JWTs, SAS sig=, AccountKey, and client_secret in Protect-LogText' {
    $raw = 'Authorization: Bearer secretTok123; eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhYmMxMjM0NSJ9.sig123456; ?sig=abcdef123456; AccountKey=XYZ987654321; client_secret=MyPass123'
    $safe = Protect-LogText -Text $raw
    $safe | Should -Not -Match 'secretTok123'
    $safe | Should -Not -Match 'eyJhbGci'
    $safe | Should -Not -Match 'abcdef123456'
    $safe | Should -Not -Match 'XYZ987654321'
    $safe | Should -Not -Match 'MyPass123'
  }

  It 'includes provenance footer, Report Complete trailer, and confined -Log transcript wiring in script source' {
    $raw = Get-Content -LiteralPath $script:validatorPath -Raw
    $raw | Should -Match '## Provenance'
    $raw | Should -Match '\*\*Report Complete\*\*'
    $raw | Should -Match 'Start-ValidatorTranscript'
    $raw | Should -Match 'Stop-ValidatorTranscript'
    $raw | Should -Match 'finally\s*\{\s*Stop-ValidatorTranscript'
    $stopBeforeZipIdx = $raw.IndexOf("Stop-ValidatorTranscript`n")
    if ($stopBeforeZipIdx -lt 0) { $stopBeforeZipIdx = $raw.IndexOf("Stop-ValidatorTranscript`r`n") }
    $compressIdx = $raw.IndexOf('Compress-Archive -Path $safeRoot')
    $stopBeforeZipIdx | Should -BeGreaterThan 0 -Because 'Stop-ValidatorTranscript must close/sanitize log before Compress-Archive'
    $stopBeforeZipIdx | Should -BeLessThan $compressIdx -Because 'Stop-ValidatorTranscript must run before Compress-Archive'
  }
}

Describe 'HTTP 429/503 Retry, Backoff Cap, Retry-After, and 401/403/404 Fast-Fail' {
  BeforeEach { Reset-ValidatorState }
  It 'parses integer seconds and HTTP-date Retry-After headers and clamps to MaxDelaySeconds' {
    Get-ValidatorRetryDelay -Response @{ Headers = @{ 'Retry-After' = '7' } } -MaxDelaySeconds 30 | Should -Be 7
    Get-ValidatorRetryDelay -Response @{ Headers = @{ 'Retry-After' = '999' } } -MaxDelaySeconds 15 | Should -Be 15

    $futureDate = [datetimeoffset]::UtcNow.AddSeconds(12).ToString('r')
    $parsed = Get-ValidatorRetryDelay -Response @{ Headers = @{ 'Retry-After' = $futureDate } } -MaxDelaySeconds 30
    $parsed | Should -BeGreaterOrEqual 1
    $parsed | Should -BeLessOrEqual 15

    # Exponential backoff fallback capped
    Get-ValidatorRetryDelay -Response @{ Headers = @{} } -Attempt 0 -MaxDelaySeconds 5 | Should -Be 1
    Get-ValidatorRetryDelay -Response @{ Headers = @{} } -Attempt 2 -MaxDelaySeconds 5 | Should -Be 4
    Get-ValidatorRetryDelay -Response @{ Headers = @{} } -Attempt 5 -MaxDelaySeconds 5 | Should -Be 5
  }

  It 'fast-fails immediately with 0 retries on non-retryable 401, 403, and 404' {
    foreach ($status in @(401, 403, 404)) {
      $calls = 0
      $sleeps = [System.Collections.Generic.List[int]]::new()
      $inv = { param([string]$Path) $null = $Path; $script:calls++; @{ StatusCode = $status; Content = '' } }
      $script:calls = 0
      $res = Invoke-ValidatorRestWithRetry -Path '/test' -Invoker $inv -MaxRetries 3 -SleepAction { param($s) $sleeps.Add($s) }
      $res.StatusCode | Should -Be $status
      $script:calls | Should -Be 1 -Because "HTTP $status must fast-fail without retrying"
      $sleeps.Count | Should -Be 0
    }
  }

  It 'retries bounded times on 429/503 and degrades gracefully on exhaustion' {
    $script:calls = 0
    $sleeps = [System.Collections.Generic.List[int]]::new()
    $inv = {
      param([string]$Path)
      $null = $Path
      $script:calls++
      if ($script:calls -lt 3) {
        return @{ StatusCode = 429; Content = ''; Headers = @{ 'Retry-After' = '2' } }
      }
      return @{ StatusCode = 200; Content = '{"value":[]}' }
    }
    $ok = Invoke-ValidatorRestWithRetry -Path '/test' -Invoker $inv -MaxRetries 3 -MaxRetryDelaySeconds 10 -SleepAction { param($s) $sleeps.Add($s) }
    $ok.StatusCode | Should -Be 200
    $script:calls | Should -Be 3
    @($sleeps) | Should -Be @(2, 2)

    # Exhaustion returns last 503 cleanly without throwing
    $script:calls = 0
    $always503 = { param([string]$Path) $null = $Path; $script:calls++; @{ StatusCode = 503; Content = '' } }
    $exhausted = Invoke-ValidatorRestWithRetry -Path '/test' -Invoker $always503 -MaxRetries 2 -MaxRetryDelaySeconds 4 -SleepAction { param($s) $null = $s }
    $exhausted.StatusCode | Should -Be 503
    $script:calls | Should -Be 3
  }
}

Describe 'Synthetic 200-host / 20-pool + 429/503 Stress Suite (quantitative oracles)' {
  BeforeEach { Reset-ValidatorState }
  It 'validates 20 host pools and 200 session hosts within runtime, memory, and API cache ceilings' {
    $subId = $script:targetSubscription.Id
    $pools = @(for ($i = 1; $i -le 20; $i++) {
      [pscustomobject]@{
        Id                    = "/subscriptions/$subId/resourceGroups/rg-avd-pool-$i/providers/Microsoft.DesktopVirtualization/hostPools/hp-avd-$i"
        Name                  = "hp-avd-$i"
        ResourceGroupName     = "rg-avd-pool-$i"
        HostPoolType          = 'Pooled'
        LoadBalancerType      = 'BreadthFirst'
        MaxSessionLimit       = 16
        PreferredAppGroupType = 'Desktop'
        Location              = 'eastus2'
      }
    })
    $appGroups = @(for ($i = 1; $i -le 20; $i++) {
      [pscustomobject]@{
        Id                   = "/subscriptions/$subId/resourceGroups/rg-avd-pool-$i/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-avd-$i"
        Name                 = "ag-avd-$i"
        HostPoolArmPath      = $pools[$i - 1].Id
        ApplicationGroupType = 'Desktop'
      }
    })
    $workspaces = @(
      [pscustomobject]@{
        Name                    = 'ws-avd-all'
        ApplicationGroupReferer = @($appGroups | ForEach-Object { $_.Id })
      }
    )
    $hostsByPool = @{}
    $vmsByRg = @{}
    $extsByRg = @{}
    for ($i = 1; $i -le 20; $i++) {
      $rg = "rg-avd-pool-$i"
      $shList = @()
      $vmList = @()
      $extList = @()
      for ($h = 1; $h -le 10; $h++) {
        $vmId = "/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Compute/virtualMachines/vm-sh-$i-$h"
        $shList += [pscustomobject]@{
          Name                 = "hp-avd-$i/vm-sh-$i-$h.contoso.com"
          ResourceId           = $vmId
          Status               = 'Available'
          AllowNewSession      = $true
          Session              = 1
          AgentVersion         = '1.0.8000.0'
          LastHeartBeat        = (Get-Date).ToUniversalTime().AddMinutes(-2)
        }
        $vmList += [pscustomobject]@{
          Id                = $vmId
          Name              = "vm-sh-$i-$h"
          ResourceGroupName = $rg
          PowerState        = 'VM running'
          ProvisioningState = 'Succeeded'
          Zones             = @(if ($h % 2 -eq 0) { '1' } else { '2' })
          StorageProfile    = [pscustomobject]@{
            ImageReference = [pscustomobject]@{ Publisher = 'MicrosoftWindowsDesktop'; Offer = 'windows-11'; Sku = 'win11-23h2-avd'; Version = 'latest'; ExactVersion = '22631.1.1' }
          }
        }
        $extList += [pscustomobject]@{
          Name       = 'AADLoginForWindows'
          ResourceId = "$vmId/extensions/AADLoginForWindows"
          Properties = [pscustomobject]@{ type = 'AADLoginForWindows'; provisioningState = 'Succeeded' }
        }
      }
      $hostsByPool["hp-avd-$i"] = $shList
      $vmsByRg[$rg] = $vmList
      $extsByRg[$rg] = $extList
    }

    $script:shCalls = 0
    $script:vmUnscopedCalls = 0
    $script:vmRgCalls = 0
    $script:extUnscopedCalls = 0
    $script:extRgCalls = 0
    $script:roleCalls = 0
    $script:policyCalls = 0
    $script:restCalls = 0
    $script:sleepTotal = 0

    Mock Get-AzWvdHostPool { $pools }
    Mock Get-AzWvdWorkspace { $workspaces }
    Mock Get-AzWvdApplicationGroup { $appGroups }
    Mock Get-AzWvdSessionHost {
      $script:shCalls++
      @($hostsByPool[$HostPoolName])
    }
    Mock Get-AzWvdUserSession { @() }
    Mock Get-AzVM {
      if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) { $script:vmUnscopedCalls++; return @() }
      $script:vmRgCalls++
      @($vmsByRg[$ResourceGroupName])
    }
    Mock Get-AzResource {
      if ($ResourceType -eq 'Microsoft.Compute/virtualMachines/extensions') {
        if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) { $script:extUnscopedCalls++; return @() }
        $script:extRgCalls++
        return @($extsByRg[$ResourceGroupName])
      }
      return @()
    }
    Mock Get-AzRoleAssignment {
      $script:roleCalls++
      @([pscustomobject]@{ RoleDefinitionName = 'Desktop Virtualization User'; DisplayName = 'sg-avd-users' },
        [pscustomobject]@{ RoleDefinitionName = 'Virtual Machine User Login'; DisplayName = 'sg-avd-users' })
    }
    Mock Get-AzPolicyDefinition {
      $script:policyCalls++
      [pscustomobject]@{ DisplayName = 'Custom Test'; PolicyType = 'BuiltIn' }
    }
    Mock Get-AzNetworkInterface { @() }
    Mock Get-AzWvdScalingPlan { @() }
    Mock Get-AzDiagnosticSetting { @() }
    Mock Invoke-AzRestMethod {
      $script:restCalls++
      if (($script:restCalls % 5) -eq 0) {
        return [pscustomobject]@{ StatusCode = 429; Content = ''; Headers = @{ 'Retry-After' = '1' } }
      }
      return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
    }

    # Pre-warm policy cache with 5 duplicate lookups to prove caching ceiling.
    for ($p = 0; $p -lt 5; $p++) {
      $null = Get-CachedPolicyDefinition -Id '/providers/Microsoft.Authorization/policyDefinitions/p1'
    }

    $memBefore = [System.GC]::GetTotalMemory($true)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Invoke-PostDeploymentValidation
    $sw.Stop()
    $memAfter = [System.GC]::GetTotalMemory($false)
    $memDeltaMb = ($memAfter - $memBefore) / 1MB

    # Quantitative oracles
    $sw.Elapsed.TotalSeconds | Should -BeLessThan 20 -Because '200-host / 20-pool validation must complete quickly with caching'
    $memDeltaMb | Should -BeLessThan 120 -Because 'managed heap growth must stay bounded'
    $script:shCalls | Should -Be 20 -Because 'Get-AzWvdSessionHost must be cached (1 call per pool, not 2)'
    $script:vmUnscopedCalls | Should -Be 0 -Because 'unscoped subscription-wide Get-AzVM -Status must never be called'
    $script:vmRgCalls | Should -Be 20 -Because 'Get-AzVM must be RG-scoped and cached per RG'
    $script:extUnscopedCalls | Should -Be 0 -Because 'unscoped subscription-wide extension scan must never be called'
    $script:extRgCalls | Should -Be 20 -Because 'extension lookups must be RG-scoped and cached per RG'
    $script:policyCalls | Should -Be 1 -Because 'Get-AzPolicyDefinition must be cached by ID'
    # 20 app-group scopes + 1 subscription scope (reused across all 20 pools!) = 21 max
    $script:roleCalls | Should -BeLessOrEqual 21 -Because 'Get-AzRoleAssignment must be cached per scope'
  }
}
