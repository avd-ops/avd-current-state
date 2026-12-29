#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Black-box acceptance tests for ADR 0079 Wave 1B securityWaivers[] and isLab visibility (C11 & C34).
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseCompatibleCommands', '', Justification = 'Pester 5 DSL commands and Test-Json are valid under PowerShell 7 CI.')]
param()

BeforeDiscovery {
  $discRoot = Split-Path $PSScriptRoot -Parent
  $discFixturePath = Join-Path $discRoot 'tests/fixtures/security-waivers-conformance.json'
  $discFixture = Get-Content -LiteralPath $discFixturePath -Raw -Encoding UTF8 | ConvertFrom-Json
  $script:conformanceTable = @(foreach ($c in @($discFixture.cases)) {
      $expActive = 0
      $expExpired = 0
      $expInvalid = 0
      $expC34Status = 'fail'
      if ($c.expectValid -eq $true) {
        $expActive = 1
        $expC34Status = 'warn'
      } elseif ($c.expectErrorTag -eq 'expired') {
        $expExpired = 1
        $expC34Status = 'warn'
      } elseif ($c.id -eq 'duplicate-control-threat') {
        $expActive = 1
        $expInvalid = 1
      } elseif ($c.id -eq 'too-many-waivers-26') {
        $expInvalid = 26
      } else {
        $expInvalid = 1
      }
      @{
        CaseId         = "$($c.id)"
        CaseObj        = $c
        ExpectedActive = $expActive
        ExpectedExp    = $expExpired
        ExpectedInv    = $expInvalid
        ExpectedC34    = $expC34Status
      }
    })
}

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:posture = Join-Path $script:root 'Export-AvdSecurityPosture.ps1'
  $script:c11Schema = Join-Path $script:root 'contracts/current-state-facts.schema.json'
  $script:c34Schema = Join-Path $script:root 'contracts/security-posture.schema.json'
  $script:conformancePath = Join-Path $script:root 'tests/fixtures/security-waivers-conformance.json'

  $script:tenant = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
  $script:subId1 = '11111111-2222-4333-8444-555555555555'
  $script:subId2 = '22222222-2222-4333-8444-555555555555'
  $script:unmatchedSubId = '99999999-2222-4333-8444-555555555555'
  $script:conformanceFixture = Get-Content -LiteralPath $script:conformancePath -Raw -Encoding UTF8 | ConvertFrom-Json
  $rawNow = $script:conformanceFixture.nowUtc
  $script:nowUtcIso = if ($rawNow -is [datetime]) {
    $rawNow.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
  } else {
    "$rawNow"
  }

  # Parse Find-Leak directly from avd_current_state_facts.ps1 for independent leak checks.
  $tokens = $null
  $parseErrors = $null
  $factsAst = [System.Management.Automation.Language.Parser]::ParseFile($script:facts, [ref]$tokens, [ref]$parseErrors)
  $findLeakAst = $factsAst.Find({
      param($node)
      $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Find-Leak'
    }, $true)
  if ($null -eq $findLeakAst) {
    throw 'Could not locate Find-Leak in avd_current_state_facts.ps1.'
  }
  . ([scriptblock]::Create($findLeakAst.Extent.Text))

  function Write-TestJson {
    param(
      [Parameter(Mandatory = $true)][string]$Path,
      [Parameter(Mandatory = $true)]$Data
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
      New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    $json = ConvertTo-Json -InputObject $Data -Depth 12
    [System.IO.File]::WriteAllText($Path, ($json + "`n"), $utf8NoBom)
  }

  function Write-TestSubscriptionData {
    param(
      [Parameter(Mandatory = $true)][string]$SubFolder,
      [Parameter(Mandatory = $true)][string]$SubId,
      [switch]$IncludeHostPool
    )
    $hpId = "/subscriptions/$SubId/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-finance"
    $stId = "/subscriptions/$SubId/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosoprofiles"
    $vmId = "/subscriptions/$SubId/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-0"

    Write-TestJson "$SubFolder/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; Tags = '{}' })
    if ($IncludeHostPool) {
      Write-TestJson "$SubFolder/arm-resources.json" @(@{ Name = 'hp-contoso-finance'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; ResourceId = $hpId })
      Write-TestJson "$SubFolder/avd-host-pools.json" @(@{
          Name = 'hp-contoso-finance'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; HostPoolType = 'Pooled'
          LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 12; ValidationEnvironment = $false
          StartVMOnConnect = $true; CustomRdpProperty = 'drivestoredirect:s:;redirectclipboard:i:0;usbdevicestoredirect:s:;'
          Tags = '{}'; Id = $hpId
        })
      Write-TestJson "$SubFolder/avd-application-groups.json" @(@{ Name = 'ag-contoso-desktop'; ApplicationGroupType = 'Desktop'; HostPoolArmPath = $hpId; FriendlyName = 'Contoso desktop' })
      Write-TestJson "$SubFolder/avd-session-hosts.json" @(@{
          HostPool = 'hp-contoso-finance'; Name = 'hp-contoso-finance/avdhost-0.contoso.com'; ResourceId = $vmId
          Status = 'Available'; AllowNewSession = $true; AssignedUser = ''; Sessions = 1; LastHeartBeat = '2026-12-29T18:00:00Z'
          OSVersion = '10.0.22631'; SxSStackVersion = 'rdp-sxs240919001'; AgentVersion = '1.0.9742.2400'; UpdateState = 'Succeeded'
        })
      Write-TestJson "$SubFolder/virtual-machines.json" @(@{
          Name = 'avdhost-0'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'
          ImagePublisher = 'MicrosoftWindowsDesktop'; ImageOffer = 'office-365'; ImageSku = 'win11-23h2-avd-m365'
          PowerState = 'VM running'; Tags = '{}'; Id = $vmId
        })
      Write-TestJson "$SubFolder/rebuild/resources/microsoft.compute-virtualmachines.json" @(@{
          id = $vmId; name = 'avdhost-0'; type = 'microsoft.compute/virtualmachines'
          properties = @{
            hardwareProfile = @{ vmSize = 'Standard_D4ads_v5' }
            securityProfile = @{ securityType = 'TrustedLaunch'; uefiSettings = @{ secureBootEnabled = $true; vTpmEnabled = $true }; encryptionAtHost = $true }
          }
        })
      Write-TestJson "$SubFolder/rebuild/resources/microsoft.security-assessments.json" @(@{
          id = "$vmId/providers/Microsoft.Security/assessments/edr-1"; name = 'edr-1'
          properties = @{ displayName = 'Endpoint protection should be installed on machines'; status = @{ code = 'Healthy' } }
        })
    } else {
      Write-TestJson "$SubFolder/arm-resources.json" @()
      Write-TestJson "$SubFolder/avd-host-pools.json" @()
      Write-TestJson "$SubFolder/avd-application-groups.json" @()
      Write-TestJson "$SubFolder/avd-session-hosts.json" @()
      Write-TestJson "$SubFolder/virtual-machines.json" @()
    }
    Write-TestJson "$SubFolder/storage-accounts.json" @(@{
        StorageAccountName = 'stcontosoprofiles'; Location = 'eastus2'; Kind = 'FileStorage'; SkuName = 'Premium_LRS'
        EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; AllowBlobPublicAccess = $false
        NetworkRuleDefaultAction = 'Deny'; LargeFileShares = 'Enabled'; Id = $stId
      })
    Write-TestJson "$SubFolder/private-endpoints.json" @(@{ Name = 'pe-stcontosoprofiles'; TargetResource = 'stcontosoprofiles'; GroupIds = 'file'; ConnectionStatus = 'Approved' })
    Write-TestJson "$SubFolder/policy-assignments.json" @(@{ DisplayName = 'Contoso allowed locations'; EnforcementMode = 'Default' })
    Write-TestJson "$SubFolder/rebuild/resources/microsoft.security-pricings.json" @(
      @{ id = "/subscriptions/$SubId/providers/Microsoft.Security/pricings/VirtualMachines"; name = 'VirtualMachines'; properties = @{ pricingTier = 'Standard'; subPlan = 'P1' } }
    )
  }

  function Write-WaiverTestCollector {
    param(
      [Parameter(Mandatory = $true)][string]$Dir,
      [switch]$MultiSubscription
    )
    $stamp = '20261229T180000'
    $pkg = Join-Path $Dir "avd-current-state-$stamp"
    $subDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId1; Status = 'Collected' })
    if ($MultiSubscription) {
      $subDetails += @{ SubscriptionName = 'Contoso Secondary'; SubscriptionId = $script:subId2; Status = 'Collected' }
    }
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = "avd-current-state-$stamp"
      GeneratedUtc        = '2026-12-29T18:00:00Z'
      TenantId            = $script:tenant
      Identity            = 'operator'
      SubscriptionDetails = $subDetails
    }
    Write-TestSubscriptionData -SubFolder (Join-Path $pkg 'Contoso_Production') -SubId $script:subId1 -IncludeHostPool
    if ($MultiSubscription) {
      Write-TestSubscriptionData -SubFolder (Join-Path $pkg 'Contoso_Secondary') -SubId $script:subId2
    }
    return $pkg
  }

  function Expand-ConformanceWaiver {
    param([Parameter(Mandatory = $true)]$CaseObj)
    $expanded = New-Object System.Collections.Generic.List[object]
    $hasCountProp = $null -ne $CaseObj.PSObject.Properties['generateCount']
    if ($hasCountProp -and [int]$CaseObj.generateCount -gt 0) {
      $tpl = $CaseObj.templateWaiver
      $count = [int]$CaseObj.generateCount
      for ($i = 1; $i -le $count; $i++) {
        [void]$expanded.Add([ordered]@{
            controlId  = "$($tpl.controlIdPrefix)$i"
            threatId   = "$($tpl.threatId)"
            reason     = "$($tpl.reason)"
            issuedUtc  = "$($tpl.issuedUtc)"
            expiresUtc = "$($tpl.expiresUtc)"
            approvedBy = "$($tpl.approvedBy)"
          })
      }
      return , $expanded.ToArray()
    }

    foreach ($w in @($CaseObj.securityWaivers)) {
      $entry = [ordered]@{}
      foreach ($p in $w.PSObject.Properties) {
        if ($p.Name -eq 'approvedByParts') {
          $parts = @($p.Value.parts | ForEach-Object { "$_" })
          $entry['approvedBy'] = $parts -join "$($p.Value.joinWith)"
        } elseif ($p.Name -eq 'reasonSpec') {
          $txt = "$($p.Value.template)"
          foreach ($cpProp in $p.Value.injectCodepoints.PSObject.Properties) {
            $injected = -join (@($cpProp.Value) | ForEach-Object { [char]::ConvertFromUtf32([int]$_) })
            $txt = $txt.Replace("{$($cpProp.Name)}", $injected)
          }
          $entry['reason'] = $txt
        } else {
          $entry[$p.Name] = $p.Value
        }
      }
      [void]$expanded.Add($entry)
    }
    return , $expanded.ToArray()
  }

  function Write-DeployConfigFromBase {
    param(
      [Parameter(Mandatory = $true)][string]$OutFile,
      [object[]]$SecurityWaivers = @(),
      [switch]$OmitSecurityWaivers,
      [string]$TargetSubscriptionId = $script:subId1,
      [string]$TenantId = $script:tenant,
      [bool]$IsLab = $true,
      [string]$LabRunId = 'lab-20261229-001',
      [string]$Identifier = 'avdlab01',
      [string]$VmPrefix = 'avdvm01',
      [hashtable]$Tags = $null
    )
    $base = $script:conformanceFixture.baseConfig
    $cfg = [ordered]@{}
    foreach ($p in $base.PSObject.Properties) {
      $cfg[$p.Name] = $p.Value
    }
    $cfg['tenantId'] = $TenantId
    $cfg['targetSubscriptionId'] = $TargetSubscriptionId
    $cfg['approvedSubscriptions'] = @($TargetSubscriptionId)
    $cfg['isLab'] = $IsLab
    $cfg['labRunId'] = $LabRunId
    $cfg['identifier'] = $Identifier
    $cfg['virtualMachineNamePrefix'] = $VmPrefix
    if ($null -ne $Tags) {
      $cfg['tags'] = $Tags
    }
    if (-not $OmitSecurityWaivers) {
      $cfg['securityWaivers'] = @($SecurityWaivers)
    }
    Write-TestJson -Path $OutFile -Data $cfg
    return $OutFile
  }

  function Assert-SchemaValid {
    param(
      [Parameter(Mandatory = $true)][string]$Json,
      [Parameter(Mandatory = $true)][string]$SchemaFile
    )
    if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
      $schemaErrs = $null
      Test-Json -Json $Json -SchemaFile $SchemaFile -ErrorVariable schemaErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$schemaErrs"
    }
  }

  $script:pkgDir = Join-Path $TestDrive 'pkg-single'
  Write-WaiverTestCollector -Dir $script:pkgDir | Out-Null
  $script:multiPkgDir = Join-Path $TestDrive 'pkg-multi'
  Write-WaiverTestCollector -Dir $script:multiPkgDir -MultiSubscription | Out-Null
  $script:keyPath = Join-Path $TestDrive 'vault/.brain/facts.key'

  # Initialize estate key once so subsequent runs reuse it deterministically.
  $initOut = Join-Path $TestDrive 'init-out'
  $null = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -NewKey -OutputPath $initOut 6>$null
}

Describe 'Shared 21-case security-waivers-conformance.json counting (C11 & C34)' {
  It 'loads all 21 cases from security-waivers-conformance.json' {
    $script:conformanceFixture.schema | Should -Be 'deploy-config-security-waivers-conformance/v1'
    @($script:conformanceFixture.cases).Count | Should -Be 21
  }

  It 'counts <CaseId> accurately in C11 and C34 (active=<ExpectedActive>, expired=<ExpectedExp>, invalid=<ExpectedInv>)' -ForEach $script:conformanceTable {
    $waivers = Expand-ConformanceWaiver -CaseObj $CaseObj
    $cfgPath = Join-Path $TestDrive "cfg-$CaseId.json"
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $waivers | Out-Null

    $outDir = Join-Path $TestDrive "out-$CaseId"
    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath $outDir -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8

    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema

    $c11 = $c11Text | ConvertFrom-Json
    $counts = $c11.subscriptions[0].counts
    $counts.activeWaiverCount | Should -Be $ExpectedActive
    $counts.expiredWaiverCount | Should -Be $ExpectedExp
    $counts.invalidWaiverCount | Should -Be $ExpectedInv
    $counts.isLabDeployment | Should -Be 1

    # C34 via -FactsPath (reading C11 counts) and via -Facts + -DeployConfigPath + -NowUtc
    $c34FromFacts = & $script:posture -FactsPath $c11File
    $c34FromFactsJson = $c34FromFacts | ConvertTo-Json -Depth 6
    Assert-SchemaValid -Json $c34FromFactsJson -SchemaFile $script:c34Schema
    $waiverChk1 = @($c34FromFacts.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $waiverChk1.status | Should -Be $ExpectedC34
    $waiverChk1.message | Should -Match "$ExpectedActive active, $ExpectedExp expired, $ExpectedInv invalid"

    $c34Direct = & $script:posture -Facts $c11 -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso
    $c34DirectJson = $c34Direct | ConvertTo-Json -Depth 6
    Assert-SchemaValid -Json $c34DirectJson -SchemaFile $script:c34Schema
    $waiverChk2 = @($c34Direct.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $waiverChk2.status | Should -Be $ExpectedC34
    $waiverChk2.message | Should -Match "$ExpectedActive active, $ExpectedExp expired, $ExpectedInv invalid"
  }

  It 'counts a mixed-waiver deploy-config/v2 fixture (1 active + 1 expired + 1 invalid) accurately in C11 and C34' {
    $mixedWaivers = @(
      @{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = 'Active time-bounded waiver for hub peering validation.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      },
      @{
        controlId  = 't02-ca-block-device-code-and-legacy-auth'
        threatId   = 'AVD-T02'
        reason     = 'Expired waiver awaiting removal after CA rollout.'
        issuedUtc  = '2026-11-01T00:00:00Z'
        expiresUtc = '2026-12-01T00:00:00Z'
        approvedBy = 'security-lead'
      },
      @{
        controlId  = 't17-tier0-rg-isolation'
        threatId   = 'AVD-T17'
        reason     = 'Invalid non-waivable Tier 0 control waiver attempt.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      }
    )
    $cfgPath = Join-Path $TestDrive 'cfg-mixed.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $mixedWaivers | Out-Null

    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-mixed') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema

    $c11 = $c11Text | ConvertFrom-Json
    $c11.subscriptions[0].counts.activeWaiverCount | Should -Be 1
    $c11.subscriptions[0].counts.expiredWaiverCount | Should -Be 1
    $c11.subscriptions[0].counts.invalidWaiverCount | Should -Be 1

    $c34 = & $script:posture -FactsPath $c11File -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso
    Assert-SchemaValid -Json ($c34 | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $waiverChk = @($c34.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $waiverChk.status | Should -Be 'fail'
    $waiverChk.message | Should -Match '1 active, 1 expired, 1 invalid'
  }
}

Describe 'isLab surfacing, targetSubscriptionId scoping, and Export-AvdSecurityPosture parameter sets' {
  It 'surfaces isLab: true as isLabDeployment=1 in C11 and warn in C34 sec-deploy-is-lab' {
    $cfgPath = Join-Path $TestDrive 'cfg-islab-true.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -IsLab $true | Out-Null
    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-islab-true') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
    $c11 = $c11Text | ConvertFrom-Json
    $c11.subscriptions[0].counts.isLabDeployment | Should -Be 1

    $c34 = & $script:posture -FactsPath $c11File
    Assert-SchemaValid -Json ($c34 | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $labChk = @($c34.checks | Where-Object { $_.id -eq 'sec-deploy-is-lab' })[0]
    $labChk.status | Should -Be 'warn'
    $labChk.message | Should -Match 'isLab=true'
  }

  It 'surfaces isLab: false (with omitted securityWaivers) as isLabDeployment=0 in C11 and pass in C34 sec-deploy-is-lab' {
    $cfgPath = Join-Path $TestDrive 'cfg-islab-false.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -IsLab $false -OmitSecurityWaivers | Out-Null
    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-islab-false') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
    $c11 = $c11Text | ConvertFrom-Json
    $c11.subscriptions[0].counts.isLabDeployment | Should -Be 0
    $c11.subscriptions[0].counts.activeWaiverCount | Should -Be 0
    $c11.subscriptions[0].counts.expiredWaiverCount | Should -Be 0
    $c11.subscriptions[0].counts.invalidWaiverCount | Should -Be 0

    $c34 = & $script:posture -FactsPath $c11File -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso
    Assert-SchemaValid -Json ($c34 | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $labChk = @($c34.checks | Where-Object { $_.id -eq 'sec-deploy-is-lab' })[0]
    $labChk.status | Should -Be 'pass'
    $labChk.message | Should -Match 'isLab=false'
    $waiverChk = @($c34.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $waiverChk.status | Should -Be 'pass'
  }

  It 'attaches waiver and isLab counts ONLY to the subscription matching targetSubscriptionId in multi-subscription snapshots' {
    $waivers = @(
      @{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = 'Multi-subscription scoping verification waiver.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      }
    )
    $cfgPath = Join-Path $TestDrive 'cfg-multisub-match.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $waivers -TargetSubscriptionId $script:subId1 -IsLab $true | Out-Null

    $c11File = & $script:facts -PackagePath $script:multiPkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-multisub-match') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema

    $c11 = $c11Text | ConvertFrom-Json
    $c11.subscriptions.Count | Should -Be 2
    $matchedSub = @($c11.subscriptions | Where-Object { $_.counts.avdHostPools -eq 1 })[0]
    $otherSub = @($c11.subscriptions | Where-Object { $_.counts.avdHostPools -eq 0 })[0]

    $matchedSub.counts.activeWaiverCount | Should -Be 1
    $matchedSub.counts.expiredWaiverCount | Should -Be 0
    $matchedSub.counts.invalidWaiverCount | Should -Be 0
    $matchedSub.counts.isLabDeployment | Should -Be 1

    $otherSub.counts.PSObject.Properties.Name | Should -Not -Contain 'activeWaiverCount'
    $otherSub.counts.PSObject.Properties.Name | Should -Not -Contain 'expiredWaiverCount'
    $otherSub.counts.PSObject.Properties.Name | Should -Not -Contain 'invalidWaiverCount'
    $otherSub.counts.PSObject.Properties.Name | Should -Not -Contain 'isLabDeployment'
  }

  It 'logs a warning and attaches no waiver or isLab counts when targetSubscriptionId matches no collected subscription' {
    $waivers = @(
      @{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = 'Unmatched subscription test waiver entry.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      }
    )
    $cfgPath = Join-Path $TestDrive 'cfg-unmatched.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $waivers -TargetSubscriptionId $script:unmatchedSubId -IsLab $true | Out-Null

    $logs = & $script:facts -PackagePath $script:multiPkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-unmatched') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>&1 | ForEach-Object { "$_" }
    ($logs -join "`n") | Should -Match '\[WARN\].*targetSubscriptionId did not match any collected subscription'
    $c11File = $logs | Where-Object { $_ -like '*avd-current-state-facts-*.json' -and (Test-Path -LiteralPath $_) } | Select-Object -Last 1
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
    $c11 = $c11Text | ConvertFrom-Json
    foreach ($sub in $c11.subscriptions) {
      $sub.counts.PSObject.Properties.Name | Should -Not -Contain 'activeWaiverCount'
      $sub.counts.PSObject.Properties.Name | Should -Not -Contain 'expiredWaiverCount'
      $sub.counts.PSObject.Properties.Name | Should -Not -Contain 'invalidWaiverCount'
      $sub.counts.PSObject.Properties.Name | Should -Not -Contain 'isLabDeployment'
    }
  }

  It 'supports both -FactsPath and -Facts parameter sets with -DeployConfigPath and -NowUtc on Export-AvdSecurityPosture.ps1' {
    $waivers = @(
      @{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = 'Parameter set verification waiver entry.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      }
    )
    $cfgPath = Join-Path $TestDrive 'cfg-paramsets.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $waivers -IsLab $false | Out-Null

    # Baseline C11 without -DeployConfigPath (no waiver/isLab counts in C11)
    $c11PlainFile = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-plain-c11') 6>$null
    $c11PlainObj = Get-Content -LiteralPath $c11PlainFile -Raw -Encoding UTF8 | ConvertFrom-Json

    # Omitting -DeployConfigPath preserves baseline 6 checks
    $c34Baseline = & $script:posture -Facts $c11PlainObj
    @($c34Baseline.checks | Where-Object { $_.id -in @('sec-deploy-is-lab', 'sec-security-waivers-summary') }).Count | Should -Be 0

    $c34PathOut = Join-Path $TestDrive 'c34-path.json'
    $c34FromPath = & $script:posture -FactsPath $c11PlainFile -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso -OutputPath $c34PathOut
    Assert-SchemaValid -Json (Get-Content -LiteralPath $c34PathOut -Raw -Encoding UTF8) -SchemaFile $script:c34Schema
    ($c34FromPath.checks | Where-Object { $_.id -eq 'sec-deploy-is-lab' }).status | Should -Be 'pass'
    ($c34FromPath.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' }).status | Should -Be 'warn'
    ($c34FromPath.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' }).message | Should -Match '1 active, 0 expired, 0 invalid'

    $c34ObjOut = Join-Path $TestDrive 'c34-obj.json'
    $c34FromObj = & $script:posture -Facts $c11PlainObj -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso -OutputPath $c34ObjOut
    Assert-SchemaValid -Json (Get-Content -LiteralPath $c34ObjOut -Raw -Encoding UTF8) -SchemaFile $script:c34Schema
    ($c34FromObj.checks | Where-Object { $_.id -eq 'sec-deploy-is-lab' }).status | Should -Be 'pass'
    ($c34FromObj.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' }).status | Should -Be 'warn'
    ($c34FromObj.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' }).message | Should -Match '1 active, 0 expired, 0 invalid'
  }
}

Describe 'Strict public-redacted anti-leakage and C39 non-emission' {
  It 'never leaks controlId, threatId, approvedBy, reason, labRunId, tenantId, targetSubscriptionId, or C39 into C11, C34, or avd-status-* outputs' {
    $atChar = [char]64
    $runtimeEmailApprover = 'audit-approver' + $atChar + 'fabrikam.example'
    $sentinelHandle = 'sec-approver-sentinel-handle'
    $sentinelReason1 = 'Unique secret waiver justification alpha-9182 for private link.'
    $sentinelReason2 = 'Unique secret waiver justification beta-7364 for device code.'
    $sentinelLabRun = 'lab-run-sentinel-994411'
    $sentinelIdent = 'ident-sentinel-8811'
    $sentinelVmPrefix = 'vmprefix-sentinel'
    $sentinelTagVal = 'SecretBusinessUnitTag99'

    $waivers = @(
      @{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = $sentinelReason1
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = $sentinelHandle
      },
      @{
        controlId  = 't02-ca-block-device-code-and-legacy-auth'
        threatId   = 'AVD-T02'
        reason     = $sentinelReason2
        issuedUtc  = '2026-11-01T00:00:00Z'
        expiresUtc = '2026-12-01T00:00:00Z'
        approvedBy = $runtimeEmailApprover
      }
    )
    $cfgPath = Join-Path $TestDrive 'cfg-redaction.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers $waivers -IsLab $true `
      -LabRunId $sentinelLabRun -Identifier $sentinelIdent -VmPrefix $sentinelVmPrefix `
      -Tags @{ workload = $sentinelTagVal } | Out-Null

    $outDir = Join-Path $TestDrive 'out-redaction'
    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath $outDir `
      -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso -Assess -StatusReport 6>$null

    $c34Out = Join-Path $outDir 'c34-security-posture.json'
    $c34Obj = & $script:posture -FactsPath $c11File -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso -OutputPath $c34Out

    $mdFile = @(Get-ChildItem -LiteralPath $outDir -Filter 'avd-status-*.md')[0]
    $htmlFile = @(Get-ChildItem -LiteralPath $outDir -Filter 'avd-status-*.html')[0]
    $bundleFile = @(Get-ChildItem -LiteralPath $outDir -Filter 'avd-status-*.json')[0]
    $assessFile = @(Get-ChildItem -LiteralPath $outDir -Filter 'avd-assessment-*.json')[0]

    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    $c34Text = Get-Content -LiteralPath $c34Out -Raw -Encoding UTF8
    $mdText = Get-Content -LiteralPath $mdFile.FullName -Raw -Encoding UTF8
    $htmlText = Get-Content -LiteralPath $htmlFile.FullName -Raw -Encoding UTF8
    $bundleText = Get-Content -LiteralPath $bundleFile.FullName -Raw -Encoding UTF8
    $assessText = Get-Content -LiteralPath $assessFile.FullName -Raw -Encoding UTF8

    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
    Assert-SchemaValid -Json $c34Text -SchemaFile $script:c34Schema

    $c39Files = @(Get-ChildItem -LiteralPath $outDir -Filter '*threat-triage*')
    $c39Files.Count | Should -Be 0

    $forbiddenLiterals = @(
      't05-avd-private-link-hub-peered',
      't02-ca-block-device-code-and-legacy-auth',
      'AVD-T05',
      'AVD-T02',
      $sentinelHandle,
      $runtimeEmailApprover,
      'audit-approver',
      'fabrikam.example',
      $sentinelReason1,
      $sentinelReason2,
      $sentinelLabRun,
      $sentinelIdent,
      $sentinelVmPrefix,
      $sentinelTagVal,
      $script:tenant,
      $script:subId1,
      'avd-threat-triage/v1'
    )

    $artifacts = @(
      @{ Name = 'C11'; Text = $c11Text },
      @{ Name = 'C34'; Text = $c34Text },
      @{ Name = 'C21'; Text = $assessText },
      @{ Name = 'StatusMd'; Text = $mdText },
      @{ Name = 'StatusHtml'; Text = $htmlText },
      @{ Name = 'StatusJson'; Text = $bundleText }
    )

    foreach ($art in $artifacts) {
      foreach ($lit in $forbiddenLiterals) {
        $art.Text | Should -Not -Match ([regex]::Escape($lit)) -Because "$($art.Name) must not leak '$lit'"
      }
    }

    # Verify Find-Leak reports zero findings on C11, C34, and status Markdown.
    @(Find-Leak -Node ($c11Text | ConvertFrom-Json)) | Should -BeNullOrEmpty
    @(Find-Leak -Node $c34Obj) | Should -BeNullOrEmpty
    @(Find-Leak -Node $mdText) | Should -BeNullOrEmpty

    # Status Markdown/HTML should include aggregate deployment posture without raw details.
    $mdText | Should -Match '## Deployment posture'
    $mdText | Should -Match '1 \| 0 \| 1'
    $htmlText | Should -Match 'Deployment posture'
  }
}

Describe 'Differential parity regression checks (PS 7 vs WinPS 5.1, schema strictness, Unicode runes)' {
  It 'rejects non-Z timezone offset +02:00 in issuedUtc and expiresUtc as invalid in both C11 and C34' {
    foreach ($whichField in @('issuedUtc', 'expiresUtc')) {
      $w = [ordered]@{
        controlId  = 't05-avd-private-link-hub-peered'
        threatId   = 'AVD-T05'
        reason     = 'Non-Z offset timestamp must be rejected across runtimes.'
        issuedUtc  = '2026-12-20T00:00:00Z'
        expiresUtc = '2027-01-15T00:00:00Z'
        approvedBy = 'security-lead'
      }
      $w[$whichField] = if ($whichField -eq 'issuedUtc') { '2026-12-20T00:00:00+02:00' } else { '2027-01-15T00:00:00+02:00' }

      $cfgPath = Join-Path $TestDrive "cfg-offset-$whichField.json"
      Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers @($w) | Out-Null

      $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive "out-offset-$whichField") -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
      $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
      Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
      $c11 = $c11Text | ConvertFrom-Json
      $c11.subscriptions[0].counts.activeWaiverCount | Should -Be 0
      $c11.subscriptions[0].counts.expiredWaiverCount | Should -Be 0
      $c11.subscriptions[0].counts.invalidWaiverCount | Should -Be 1

      $c34 = & $script:posture -Facts $c11 -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso
      Assert-SchemaValid -Json ($c34 | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
      $waiverChk = @($c34.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
      $waiverChk.status | Should -Be 'fail'
      $waiverChk.message | Should -Match '0 active, 0 expired, 1 invalid'
    }
  }

  It 'rejects waiver items with extraProperty (additionalProperties: false) as invalid in both C11 and C34' {
    $w = [ordered]@{
      controlId     = 't05-avd-private-link-hub-peered'
      threatId      = 'AVD-T05'
      reason        = 'Waiver containing an extra disallowed property.'
      issuedUtc     = '2026-12-20T00:00:00Z'
      expiresUtc    = '2027-01-15T00:00:00Z'
      approvedBy    = 'security-lead'
      extraProperty = 'smuggled'
    }
    $cfgPath = Join-Path $TestDrive 'cfg-extra-prop.json'
    Write-DeployConfigFromBase -OutFile $cfgPath -SecurityWaivers @($w) | Out-Null

    $c11File = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-extra-prop') -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso 6>$null
    $c11Text = Get-Content -LiteralPath $c11File -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11Text -SchemaFile $script:c11Schema
    $c11 = $c11Text | ConvertFrom-Json
    $c11.subscriptions[0].counts.activeWaiverCount | Should -Be 0
    $c11.subscriptions[0].counts.expiredWaiverCount | Should -Be 0
    $c11.subscriptions[0].counts.invalidWaiverCount | Should -Be 1

    $c34 = & $script:posture -Facts $c11 -DeployConfigPath $cfgPath -NowUtc $script:nowUtcIso
    Assert-SchemaValid -Json ($c34 | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $waiverChk = @($c34.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $waiverChk.status | Should -Be 'fail'
    $waiverChk.message | Should -Match '0 active, 0 expired, 1 invalid'
  }

  It 'rejects an 11-rune reason with an astral emoji (12 UTF-16 code units) and accepts a 12-rune astral reason' {
    $reason11Runes = 'abcdefghij' + [char]::ConvertFromUtf32(0x1F600)
    $reason11Runes.Length | Should -Be 12
    $wInvalid = [ordered]@{
      controlId  = 't05-avd-private-link-hub-peered'
      threatId   = 'AVD-T05'
      reason     = $reason11Runes
      issuedUtc  = '2026-12-20T00:00:00Z'
      expiresUtc = '2027-01-15T00:00:00Z'
      approvedBy = 'security-lead'
    }
    $cfgInvPath = Join-Path $TestDrive 'cfg-11-runes.json'
    Write-DeployConfigFromBase -OutFile $cfgInvPath -SecurityWaivers @($wInvalid) | Out-Null

    $c11InvFile = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-11-runes') -DeployConfigPath $cfgInvPath -NowUtc $script:nowUtcIso 6>$null
    $c11InvText = Get-Content -LiteralPath $c11InvFile -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11InvText -SchemaFile $script:c11Schema
    $c11Inv = $c11InvText | ConvertFrom-Json
    $c11Inv.subscriptions[0].counts.activeWaiverCount | Should -Be 0
    $c11Inv.subscriptions[0].counts.expiredWaiverCount | Should -Be 0
    $c11Inv.subscriptions[0].counts.invalidWaiverCount | Should -Be 1

    $c34Inv = & $script:posture -Facts $c11Inv -DeployConfigPath $cfgInvPath -NowUtc $script:nowUtcIso
    Assert-SchemaValid -Json ($c34Inv | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $chkInv = @($c34Inv.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $chkInv.status | Should -Be 'fail'
    $chkInv.message | Should -Match '0 active, 0 expired, 1 invalid'

    $reason12Runes = 'abcdefghijk' + [char]::ConvertFromUtf32(0x1F600)
    $reason12Runes.Length | Should -Be 13
    $wValid = [ordered]@{
      controlId  = 't05-avd-private-link-hub-peered'
      threatId   = 'AVD-T05'
      reason     = $reason12Runes
      issuedUtc  = '2026-12-20T00:00:00Z'
      expiresUtc = '2027-01-15T00:00:00Z'
      approvedBy = 'security-lead'
    }
    $cfgValPath = Join-Path $TestDrive 'cfg-12-runes.json'
    Write-DeployConfigFromBase -OutFile $cfgValPath -SecurityWaivers @($wValid) | Out-Null

    $c11ValFile = & $script:facts -PackagePath $script:pkgDir -KeyPath $script:keyPath -OutputPath (Join-Path $TestDrive 'out-12-runes') -DeployConfigPath $cfgValPath -NowUtc $script:nowUtcIso 6>$null
    $c11ValText = Get-Content -LiteralPath $c11ValFile -Raw -Encoding UTF8
    Assert-SchemaValid -Json $c11ValText -SchemaFile $script:c11Schema
    $c11Val = $c11ValText | ConvertFrom-Json
    $c11Val.subscriptions[0].counts.activeWaiverCount | Should -Be 1
    $c11Val.subscriptions[0].counts.expiredWaiverCount | Should -Be 0
    $c11Val.subscriptions[0].counts.invalidWaiverCount | Should -Be 0

    $c34Val = & $script:posture -Facts $c11Val -DeployConfigPath $cfgValPath -NowUtc $script:nowUtcIso
    Assert-SchemaValid -Json ($c34Val | ConvertTo-Json -Depth 6) -SchemaFile $script:c34Schema
    $chkVal = @($c34Val.checks | Where-Object { $_.id -eq 'sec-security-waivers-summary' })[0]
    $chkVal.status | Should -Be 'warn'
    $chkVal.message | Should -Match '1 active, 0 expired, 0 invalid'
  }
}
