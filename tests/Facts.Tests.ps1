#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for avd_current_state_facts.ps1 (contract C11 in avd-second-brain). The fixture
# packages are full of things that must never reach the snapshot: names, IDs, a UPN, IPs, tags.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:schema = Join-Path $script:root 'contracts/current-state-facts.schema.json'

  $script:tenant = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
  $script:subId = '11111111-2222-4333-8444-555555555555'
  $script:hpId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-finance"
  $script:stId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosoprofiles"
  $script:secrets = @('contoso', 'hp-contoso-finance', 'stcontosoprofiles', 'rg-contoso-avd', 'Contoso Production',
    'jane.doe', '10.20.30.40', '52.168.1.10', $script:tenant, $script:subId, 'avdhost-0', 'CostCenter', 'Finance Team')

  function Write-TestJson { param($Path, $Data) New-Item -ItemType Directory -Force (Split-Path $Path) | Out-Null; ConvertTo-Json -InputObject $Data -Depth 8 | Set-Content $Path }

  function New-TestCollector {
    param([string] $Dir, [string] $Stamp = '20261001T090000', [string] $Tenant = $script:tenant, [int] $Hosts = 3)
    $pkg = Join-Path $Dir "avd-current-state-$Stamp"
    $utc = "$($Stamp.Substring(0,4))-$($Stamp.Substring(4,2))-$($Stamp.Substring(6,2))T09:00:00Z"
    Write-TestJson "$pkg/manifest.json" @{ PackageName = "avd-current-state-$Stamp"; GeneratedUtc = $utc; TenantId = $Tenant; Identity = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' }) }
    $sub = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$sub/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; Tags = '{"CostCenter":"Finance Team"}' })
    Write-TestJson "$sub/arm-resources.json" @(@{ Name = 'hp-contoso-finance'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; ResourceId = $script:hpId })
    Write-TestJson "$sub/avd-host-pools.json" @(@{ Name = 'hp-contoso-finance'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; HostPoolType = 'Pooled'
        LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 12; ValidationEnvironment = $false; StartVMOnConnect = $true
        CustomRdpProperty = 'drivestoredirect:s:;full address:s:10.20.30.40;audiocapturemode:i:1;'; Tags = '{"CostCenter":"Finance Team"}'; Id = $script:hpId })
    Write-TestJson "$sub/avd-application-groups.json" @(@{ Name = 'ag-contoso-desktop'; ApplicationGroupType = 'Desktop'; HostPoolArmPath = $script:hpId; FriendlyName = 'Contoso desktop' })
    $vmIds = 0..($Hosts - 1) | ForEach-Object { "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_" }
    Write-TestJson "$sub/avd-session-hosts.json" @(0..($Hosts - 1) | ForEach-Object {
        @{ HostPool = 'hp-contoso-finance'; Name = "hp-contoso-finance/avdhost-$_.contoso.com"; ResourceId = $vmIds[$_]; Status = if ($_ -eq 0) { 'Unavailable' } else { 'Available' }
          AllowNewSession = $true; AssignedUser = ''; Sessions = 2; LastHeartBeat = if ($_ -eq 0) { '2026-10-01T07:00:00Z' } else { $utc }
          OSVersion = '10.0.22631'; SxSStackVersion = 'rdp-sxs240919001'; AgentVersion = '1.0.9742.2400'; UpdateState = 'Succeeded' } })
    Write-TestJson "$sub/virtual-machines.json" @(0..($Hosts - 1) | ForEach-Object {
        @{ Name = "avdhost-$_"; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'
          ImagePublisher = if ($_ -eq 0) { $null } else { 'MicrosoftWindowsDesktop' }; ImageOffer = 'office-365'; ImageSku = 'win11-23h2-avd-m365'
          PowerState = 'VM running'; Tags = '{"Owner":"jane.doe@contoso.com"}'; Id = $vmIds[$_] } })
    Write-TestJson "$sub/storage-accounts.json" @(@{ StorageAccountName = 'stcontosoprofiles'; Location = 'eastus2'; Kind = 'FileStorage'; SkuName = 'Premium_LRS'
        EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; AllowBlobPublicAccess = $false; NetworkRuleDefaultAction = 'Deny'; LargeFileShares = 'Enabled'; Id = $script:stId })
    Write-TestJson "$sub/private-endpoints.json" @(@{ Name = 'pe-stcontosoprofiles'; TargetResource = 'stcontosoprofiles'; GroupIds = 'file'; ConnectionStatus = 'Approved' })
    Write-TestJson "$sub/virtual-networks.json" @(@{ Name = 'vnet-contoso'; AddressSpace = '10.20.0.0/16'; DnsServers = '10.20.30.40'; SubnetCount = 1; EnableDdosProtection = $false })
    Write-TestJson "$sub/subnets.json" @(@{ Name = 'snet-contoso-hosts'; VNetName = 'vnet-contoso'; AddressPrefix = '10.20.30.0/24'; NSG = 'nsg-contoso'; RouteTable = 'rt-contoso'; Delegations = '' })
    Write-TestJson "$sub/route-tables.json" @(@{ Name = 'rt-contoso'; Routes = 'to-firewall:0.0.0.0/0->VirtualAppliance' })
    Write-TestJson "$sub/public-ips.json" @(@{ Name = 'pip-contoso'; IpAddress = '52.168.1.10' })
    Write-TestJson "$sub/role-assignments.json" @(
      @{ DisplayName = 'Jane Doe'; SignInName = 'jane.doe@contoso.com'; RoleDefinitionName = 'Desktop Virtualization User'; ObjectType = 'User'; ObjectId = '0f1e2d3c-4b5a-4968-8778-695a4b3c2d1e' }
      @{ DisplayName = 'Contoso Ops'; RoleDefinitionName = 'Contoso Custom Operator'; ObjectType = 'Group'; ObjectId = '1f1e2d3c-4b5a-4968-8778-695a4b3c2d1e' })
    Write-TestJson "$sub/policy-assignments.json" @(@{ DisplayName = 'Contoso allowed locations'; EnforcementMode = 'Default' })
    Write-TestJson "$sub/log-analytics-workspaces.json" @(@{ Name = 'law-contoso'; RetentionDays = 30; CustomerId = '2f1e2d3c-4b5a-4968-8778-695a4b3c2d1e' })
    # Resource Graph and REST rows the collector saves under rebuild/; ARM omits empty properties.
    Write-TestJson "$sub/rebuild/resources/microsoft.compute-virtualmachines.json" @(0..($Hosts - 1) | ForEach-Object {
        $vm = @{ id = $vmIds[$_]; name = "avdhost-$_"; type = 'microsoft.compute/virtualmachines'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4ads_v5' } } }
        if ($_ -ne 0) { $vm.properties.securityProfile = @{ securityType = 'TrustedLaunch'; uefiSettings = @{ secureBootEnabled = $true; vTpmEnabled = $true } } }
        $vm })
    Write-TestJson "$sub/rebuild/resources/microsoft.storage-storageaccounts.json" @(@{ id = $script:stId; name = 'stcontosoprofiles'
        properties = @{ azureFilesIdentityBasedAuthentication = @{ directoryServiceOptions = 'AADKERB' } } })
    Write-TestJson "$sub/rebuild/rest/file-services.json" @(@{ parentId = $script:stId; status = 'ok'; error = ''
        items = @(@{ id = "$($script:stId)/fileServices/default"; properties = @{ protocolSettings = @{ smb = @{ channelEncryption = 'AES-128-GCM;AES-256-GCM;' } } } }) })
    Write-TestJson "$sub/rebuild/resources/microsoft.security-pricings.json" @(
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Security/pricings/VirtualMachines"; name = 'VirtualMachines'; properties = @{ pricingTier = 'Standard'; subPlan = 'P2' } }
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Security/pricings/StorageAccounts"; name = 'StorageAccounts'; properties = @{ pricingTier = 'Free' } })
    $pkg
  }

  function New-TestValidator {
    param([string] $Dir, [string] $Stamp = '20261002T090000')
    $pkg = Join-Path $Dir "avd-validation-$Stamp"
    Write-TestJson "$pkg/manifest.json" @{ PackageName = "avd-validation-$Stamp"; GeneratedUtc = '2026-10-02T09:00:00Z'; Mode = 'PostDeployment'; Verdict = 'FAIL'
      TenantId = $script:tenant; SubscriptionId = $script:subId; SubscriptionName = 'Contoso Production'; Identity = 'jane.doe@contoso.com'
      Counts = @{ Fail = 1; Warn = 1; Pass = 1; Info = 0; Skip = 0 }
      Inputs = @{ Location = 'eastus2'; ResourceGroupName = 'rg-contoso-avd'; SessionHostCount = 3; SessionHostVmSize = 'Standard_D4ads_v5'; StorageAccountName = 'stcontosoprofiles' } }
    Write-TestJson "$pkg/validation-results.json" @(
      @{ Phase = 'PostDeployment'; Category = 'SessionHost'; Check = 'Heartbeat freshness'; Status = 'FAIL'; Scope = 'hp-contoso-finance'; Detail = 'avdhost-0 last seen 2h ago'; Recommendation = 'Check avdhost-0' }
      @{ Phase = 'PostDeployment'; Category = 'Storage'; Check = 'Minimum TLS'; Status = 'PASS'; Scope = 'stcontosoprofiles'; Detail = '' }
      @{ Phase = 'PostDeployment'; Category = 'Naming'; Check = 'Host pool hp-contoso-finance name'; Status = 'WARN'; Scope = 'rg-contoso-avd'; Detail = '' })
    $pkg
  }

  function Invoke-Facts {
    param([string[]] $Packages, [string] $Key, [switch] $NewKey, [string] $Out, [string[]] $EmergencyAccessIds = @(), [string] $SchemaPath = '')
    $params = @{ PackagePath = $Packages; KeyPath = $Key; NewKey = $NewKey; OutputPath = $Out }
    if ($EmergencyAccessIds.Count -gt 0) { $params['EmergencyAccessIds'] = $EmergencyAccessIds }
    if ($SchemaPath) { $params['SchemaPath'] = $SchemaPath }
    $file = & $script:facts @params 6>$null
    [pscustomobject]@{ Path = $file; Text = Get-Content -LiteralPath $file -Raw; Data = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json }
  }
}

Describe 'avd_current_state_facts.ps1' {
  BeforeAll {
    $script:pk = Join-Path $TestDrive 'packages'
    New-TestCollector $script:pk | Out-Null
    New-TestValidator $script:pk | Out-Null
    $script:key = Join-Path $TestDrive 'vault/.brain/facts.key'
    $script:run = Invoke-Facts -Packages $script:pk -Key $script:key -NewKey -Out (Join-Path $TestDrive 'out1')
  }

  It 'writes a snapshot that is valid avd-current-state-facts/v1' {
    $errs = $null
    Test-Json -Json $script:run.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'never copies a name, an ID, a UPN, an IP address or a tag' {
    foreach ($s in $script:secrets) { $script:run.Text | Should -Not -Match ([regex]::Escape($s)) }
  }

  It 'keeps the facts the brain reasons with' {
    $sub = $script:run.Data.subscriptions[0]
    $sub.id | Should -Match '^sub-[0-9a-f]{8}$'
    $hp = $sub.hostPools[0]
    $hp.id | Should -Match '^hp-[0-9a-f]{8}$'
    $hp.type | Should -Be 'Pooled'
    $hp.maxSessionLimit | Should -Be 12
    $hp.loadBalancer | Should -Be 'BreadthFirst'
    $hp.rdpProperties | Should -Be @('audiocapturemode', 'drivestoredirect', 'full address')
    $hp.appGroups.Desktop | Should -Be 1
    $hp.sessionHosts.total | Should -Be 3
    $hp.sessionHosts.status.Unavailable | Should -Be 1
    $hp.sessionHosts.staleHeartbeat | Should -Be 1
    $hp.vmSizes.Standard_D4ads_v5 | Should -Be 3
    @($hp.images | Where-Object publisher -eq 'custom').hosts | Should -Be 1
    $sub.storageAccounts[0].privateEndpoint | Should -BeTrue
    $sub.network.defaultRoutes.VirtualAppliance | Should -Be 1
    $sub.roleAssignments.roles.'Desktop Virtualization User' | Should -Be 1
    $sub.roleAssignments.roles.other | Should -Be 1
    $sub.logAnalytics.retentionDays.'30' | Should -Be 1
  }

  It 'keeps the security facts the assess method checks, without a property value' {
    $sub = $script:run.Data.subscriptions[0]
    $hp = $sub.hostPools[0]
    $hp.redirection.drives | Should -Be 'off'
    $hp.redirection.usb | Should -Be 'default'
    $hp.redirection.camera | Should -Be 'default'
    $hp.sessionHosts.trustedLaunch | Should -Be 2
    $hp.sessionHosts.notTrustedLaunch | Should -Be 1
    $sub.storageAccounts[0].smbChannelEncryption | Should -Be 'gcm'
    $sub.storageAccounts[0].filesIdentity | Should -Be 'AADKERB'
    $sub.defenderPlans.VirtualMachines | Should -Be 'Standard'
    $sub.defenderPlans.StorageAccounts | Should -Be 'Free'
  }

  It 'leaves the security facts out when a package has no rebuild rows' {
    $dir = Join-Path $TestDrive 'no-rebuild'
    $pkg = New-TestCollector $dir
    Get-ChildItem $pkg -Recurse -Directory -Filter 'rebuild' | Remove-Item -Recurse
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out (Join-Path $TestDrive 'out7')
    $sub = $r.Data.subscriptions[0]
    $sub.PSObject.Properties.Name | Should -Not -Contain 'defenderPlans'
    $sub.hostPools[0].sessionHosts.PSObject.Properties.Name | Should -Not -Contain 'notTrustedLaunch'
    $sub.storageAccounts[0].PSObject.Properties.Name | Should -Not -Contain 'smbChannelEncryption'
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'points validator checks at pseudonyms and redacts a check name that holds a resource name' {
    $v = $script:run.Data.validations[0]
    $v.inputs.sessionHostCount | Should -Be 3
    ($v.checks | Where-Object check -eq 'Heartbeat freshness').target | Should -Be $script:run.Data.subscriptions[0].hostPools[0].id
    ($v.checks | Where-Object check -eq 'Minimum TLS').target | Should -Be $script:run.Data.subscriptions[0].storageAccounts[0].id
    @($v.checks | Where-Object check -eq 'redacted').Count | Should -Be 1
    $script:run.Data.redactedValues | Should -BeGreaterThan 0
  }

  It 'gives the same pseudonyms with the same key, and different ones with another key' {
    $again = Invoke-Facts -Packages $script:pk -Key $script:key -Out (Join-Path $TestDrive 'out2')
    $again.Data.subscriptions[0].hostPools[0].id | Should -Be $script:run.Data.subscriptions[0].hostPools[0].id
    $again.Data.estate | Should -Be $script:run.Data.estate
    $other = Invoke-Facts -Packages $script:pk -Key (Join-Path $TestDrive 'other.key') -NewKey -Out (Join-Path $TestDrive 'out3')
    $other.Data.subscriptions[0].hostPools[0].id | Should -Not -Be $script:run.Data.subscriptions[0].hostPools[0].id
  }

  It 'refuses a missing key unless -NewKey is given' {
    { & $script:facts -PackagePath $script:pk -KeyPath (Join-Path $TestDrive 'typo.key') -OutputPath $TestDrive 6>$null } | Should -Throw '*Key file not found*'
  }

  It 'uses the latest collector run and reads ZIPs' {
    $dir = Join-Path $TestDrive 'zips'
    New-TestCollector $dir -Stamp '20261001T090000' -Hosts 2 | Out-Null
    $newer = New-TestCollector $dir -Stamp '20261008T090000' -Hosts 4
    Compress-Archive -Path $newer -DestinationPath "$newer.zip"
    Remove-Item $newer -Recurse
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out (Join-Path $TestDrive 'out4')
    $r.Data.subscriptions[0].hostPools[0].sessionHosts.total | Should -Be 4
    $r.Text | Should -Match '"collectedUtc": "2026-10-08T09:00:00Z"'
  }

  It 'says which design decisions the snapshot can support and which need measurement' {
    $log = & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath (Join-Path $TestDrive 'out5') 6>&1 | ForEach-Object { "$_" }
    $line = $log | Where-Object { $_ -like '*Manifest coverage:*' }
    $line | Should -Match 'Manifest coverage: 5 of 10 design decisions can come from this snapshot \(region, network mode, host pool type, application group, power settings\)'
    ($log -join ' ') | Should -Match 'Identity lane, VM size, Sessions per host, Host count, Profile share quota need measured usage: a Stratusphere UX assessment'
  }

  It 'counts host pool decisions only when the estate has host pools' {
    $dir = Join-Path $TestDrive 'no-pools'
    $pkg = New-TestCollector $dir
    Get-ChildItem $pkg -Recurse -Filter 'avd-*.json' | Remove-Item
    $log = & $script:facts -PackagePath $dir -KeyPath $script:key -OutputPath (Join-Path $TestDrive 'out6') 6>&1 | ForEach-Object { "$_" }
    ($log | Where-Object { $_ -like '*Manifest coverage:*' }) | Should -Not -Match 'host pool type'
  }

  It 'vendors the fact register byte for byte from avd-assess' {
    $pins = Get-Content (Join-Path $script:root 'contracts/PINS.json') -Raw | ConvertFrom-Json
    foreach ($f in $pins.files.PSObject.Properties) {
      (Get-FileHash (Join-Path $script:root "contracts/$($f.Name)") -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $f.Value -Because $f.Name
    }
  }

  It 'with -Assess, writes a valid C21 report beside the snapshot from the pinned method' {
    $out = Join-Path $TestDrive 'assess1'
    $log = & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess 6>&1 | ForEach-Object { "$_" }
    $files = @(Get-ChildItem $out -Filter '*.json' | Sort-Object Name)
    $files.Name | Should -HaveCount 2
    $report = $files | Where-Object Name -like 'avd-assessment-*'
    $snap = $files | Where-Object Name -like 'avd-current-state-facts-*'
    $report.Name.Substring(15) | Should -Be $snap.Name.Substring(24)
    $text = Get-Content $report.FullName -Raw
    $errs = $null
    Test-Json -Json $text -SchemaFile (Join-Path $script:root 'contracts/assessment.schema.json') -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($x in $script:secrets) { $text | Should -Not -Match ([regex]::Escape($x)) }
    $doc = $text | ConvertFrom-Json
    $pins = Get-Content (Join-Path $script:root 'assess/PINS.json') -Raw | ConvertFrom-Json
    $doc.method.commit | Should -Be $pins.commit
    $doc.method.sha256 | Should -Be $pins.files.'method.json'
    $doc.inputs.facts.sha256 | Should -Be (Get-FileHash $snap.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $doc.inputs.intake | Should -BeNullOrEmpty
    $outcome = @{}; foreach ($r in $doc.results) { $outcome[$r.check] = $r.outcome }
    $outcome['asm-pooled-host-redundancy'] | Should -Be 'pass'
    $outcome['asm-personal-start-vm-on-connect'] | Should -Be 'unknown'
    $outcome['asm-files-zone-redundant'] | Should -Be 'gap'
    $outcome['asm-files-private-endpoint'] | Should -Be 'pass'
    $outcome['asm-defender-servers'] | Should -Be 'pass'
    ($log | Where-Object { $_ -like '*reliability: score*' }) | Should -Not -BeNullOrEmpty
    ($log -join ' ') | Should -Match 'Assessment readiness: 2 of 10 design decisions are supported \(hostPool.type, hostPool.appGroup\)'
    ($log -join ' ') | Should -Not -Match 'Manifest coverage'
    ($log | Where-Object { $_ -like '*AVDCS-STATE*' }) | Should -Match ([regex]::Escape(('"assessment":"{0}"' -f $report.Name)))
  }

  It 'with -Assess -StatusReport, writes redacted avd-status Markdown, HTML and JSON bundle files beside the snapshot' {
    $out = Join-Path $TestDrive 'assess_status'
    & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess -StatusReport 6>&1 | Out-Null
    $mdFile = @(Get-ChildItem $out -Filter 'avd-status-*.md')
    $htmlFile = @(Get-ChildItem $out -Filter 'avd-status-*.html')
    $jsonFile = @(Get-ChildItem $out -Filter 'avd-status-*.json')
    $mdFile.Count | Should -Be 1
    $htmlFile.Count | Should -Be 1
    $jsonFile.Count | Should -Be 1
    $mdText = Get-Content $mdFile[0].FullName -Raw
    $htmlText = Get-Content $htmlFile[0].FullName -Raw
    $jsonText = Get-Content $jsonFile[0].FullName -Raw
    $mdText | Should -Match '# AVD Estate Status'
    $mdText | Should -Match '## Report Provenance'
    $mdText | Should -Match '\*\*Report Complete\*\*'
    $htmlText | Should -Match '<title>AVD Estate Status \| avd-current-state</title>'
    $htmlText | Should -Match '<strong>Report Complete</strong>'
    $jsonText | Should -Match '"avd-status-bundle/v1"'
    foreach ($x in $script:secrets) {
      $mdText | Should -Not -Match ([regex]::Escape($x))
      $htmlText | Should -Not -Match ([regex]::Escape($x))
      $jsonText | Should -Not -Match ([regex]::Escape($x))
    }
  }

  It 'with -Assess and an intake for the estate, answers the decisions that need it' {
    $intake = Get-Content (Join-Path $script:root 'tests/portal/fixtures/intake.json') -Raw | ConvertFrom-Json
    $intake.estate = $script:run.Data.estate
    $intakeFile = Join-Path $TestDrive 'intake.json'
    $intake | ConvertTo-Json -Depth 6 | Set-Content $intakeFile
    $out = Join-Path $TestDrive 'assess2'
    & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess -IntakePath $intakeFile 6>$null | Out-Null
    $doc = Get-Content (Get-ChildItem $out -Filter 'avd-assessment-*').FullName -Raw | ConvertFrom-Json
    $doc.inputs.intake.sha256 | Should -Be (Get-FileHash $intakeFile -Algorithm SHA256).Hash.ToLowerInvariant()
    @($doc.decisions | Where-Object { $_.decision -eq 'region' })[0].status | Should -Be 'supported'
    @($doc.decisions | Where-Object { $_.status -eq 'needs-intake' }).Count | Should -Be 0
  }

  It 'refuses an intake for another estate, an invalid intake, and -IntakePath without -Assess' {
    $other = Join-Path $TestDrive 'other-intake.json'
    Copy-Item (Join-Path $script:root 'tests/portal/fixtures/intake.json') $other
    { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath (Join-Path $TestDrive 'assess3') -Assess -IntakePath $other 6>$null } | Should -Throw '*another estate*'
    $bad = Join-Path $TestDrive 'bad-intake.json'
    '{"schema":"avd-intake/v1","estate":"est-0a1b2c3d"}' | Set-Content $bad
    { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath (Join-Path $TestDrive 'assess4') -Assess -IntakePath $bad 6>$null } | Should -Throw '*avd-intake/v1*'
    { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $TestDrive -IntakePath $other 6>$null } | Should -Throw '*goes with -Assess*'
  }

  It 'with -Assess, checks the intake before writing anything, and resolves it from the current location' {
    $out = Join-Path $TestDrive 'assess5'
    $other = Join-Path $TestDrive 'other-intake.json'
    { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess -IntakePath $other 6>$null } | Should -Throw
    @(Get-ChildItem $out -ErrorAction SilentlyContinue).Count | Should -Be 0
    { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess -IntakePath $TestDrive 6>$null } | Should -Throw '*Intake file not found*'
    Push-Location $TestDrive
    try { & $script:facts -PackagePath $script:pk -KeyPath $script:key -OutputPath $out -Assess -IntakePath 'intake.json' 6>$null | Should -HaveCount 1 }
    finally { Pop-Location }
    @(Get-ChildItem $out -Filter 'avd-assessment-*').Count | Should -Be 1
  }

  It 'refuses packages from more than one tenant' {
    $dir = Join-Path $TestDrive 'two-tenants'
    New-TestCollector $dir -Stamp '20261001T090000' | Out-Null
    New-TestCollector $dir -Stamp '20261002T090000' -Tenant 'ffffffff-bbbb-4ccc-8ddd-eeeeeeeeeeee' | Out-Null
    { & $script:facts -PackagePath $dir -KeyPath $script:key -OutputPath $TestDrive 6>$null } | Should -Throw '*tenants*'
  }

  It 'emits planesCollected, entra, intune, m365 and powerPlatform facts without leaking tenant names' {
    $dir = Join-Path $TestDrive 'five-planes'
    $pkg = New-TestCollector $dir -Stamp '20261010T090000'
    $manifest = Get-Content "$pkg/manifest.json" -Raw | ConvertFrom-Json
    $manifest | Add-Member -NotePropertyName PlanesCollected -NotePropertyValue @{
      azure            = @{ status = 'collected' }
      entra            = @{ status = 'collected' }
      intune           = @{ status = 'collected' }
      m365             = @{ status = 'partial'; reason = 'teams-ps-unavailable' }
      'power-platform' = @{ status = 'collected' }
    }
    $manifest | ConvertTo-Json -Depth 8 | Set-Content "$pkg/manifest.json"
    Write-TestJson "$pkg/entra/groups.json" @(@{ id = '33333333-2222-4333-8444-555555555555'; displayName = 'grp-contoso-avd-hosts'; groupTypes = @('DynamicMembership') })
    Write-TestJson "$pkg/entra/conditionalAccessPolicies.json" @(@{ id = '44444444-2222-4333-8444-555555555555'; displayName = 'CA-Contoso-AVD-MFA'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @('9cdead84-a844-4324-93f2-b2e6bb768d07') }; users = @{ excludeUsers = @('55555555-2222-4333-8444-555555555555') } }
        grantControls = @{ builtInControls = @('mfa', 'compliantDevice') }; sessionControls = @{ signInFrequency = @{ isEnabled = $true } } })
    Write-TestJson "$pkg/entra/servicePrincipals.json" @(@{ id = '66666666-2222-4333-8444-555555555555'; displayName = 'stcontosoprofiles'; kerberosReady = $true })
    Write-TestJson "$pkg/entra/subscribedSkus.json" @(
      @{ skuPartNumber = 'SPE_E5'; prepaidUnits = @{ enabled = 100 }; consumedUnits = 75 }
      @{ skuPartNumber = 'CPC_E_4C_16GB_128GB'; prepaidUnits = @{ enabled = 20 }; consumedUnits = 12 })
    Write-TestJson "$pkg/intune/settings.json" @(@{ secureByDefault = $true })
    Write-TestJson "$pkg/intune/mdmPolicies.json" @(@{ id = 'mdm-1'; displayName = 'Contoso MDM'; appliesTo = 'all' })
    Write-TestJson "$pkg/intune/configurationPolicies.json" @(@{ id = 'cfg-1'; name = 'Contoso FSLogix Catalog'; technologies = 'mdm,windowsEnterpriseMultiSession'; fslogixConfigured = $true; rdpShortpathConfigured = $true; sessionTimeLimitsConfigured = $true; multiSessionUpdateRingAssigned = $true })
    Write-TestJson "$pkg/intune/assignmentFilters.json" @(
      @{ id = 'flt-1'; displayName = 'Contoso MultiSession Filter'; rule = '(device.operatingSystemSKU -eq "ServerRdsh")' }
      @{ id = 'flt-2'; displayName = 'Contoso CloudPC Filter'; rule = '(device.model -startsWith "Cloud PC")' })
    Write-TestJson "$pkg/intune/managedDevices.json" @(
      @{ id = '77777777-2222-4333-8444-555555555555'; deviceName = 'avdhost-0'; complianceState = 'compliant'; lastSyncDateTime = '2026-10-10T08:00:00Z'; baselineApplied = $true }
      @{ id = '88888888-2222-4333-8444-555555555555'; deviceName = 'avdhost-orphan'; complianceState = 'noncompliant'; isAvdSessionHost = $true }
      @{ id = '99999999-2222-4333-8444-555555555555'; deviceName = 'CPC-jdoe-01'; model = 'Cloud PC Enterprise 4vCPU/16GB/128GB'; complianceState = 'compliant' })
    Write-TestJson "$pkg/intune/cloudPcs.json" @(@{ id = 'cpc-1'; managedDeviceName = 'CPC-jdoe-01'; status = 'provisioned' })
    Write-TestJson "$pkg/intune/provisioningPolicies.json" @(@{ id = 'pp-1'; displayName = 'Contoso Win365 Policy'; enableSingleSignOn = $true; domainJoinConfigurations = @(@{ domainJoinType = 'azureAdJoin' }) })
    Write-TestJson "$pkg/intune/userSettings.json" @(@{ id = 'us-1'; displayName = 'Contoso Win365 User Settings'; localAdminEnabled = $false; restorePointSetting = @{ frequencyInHours = 4 } })
    Write-TestJson "$pkg/intune/onPremisesConnections.json" @(@{ id = 'anc-1'; displayName = 'Contoso ANC'; healthCheckStatus = 'passed' })
    Write-TestJson "$pkg/m365/configurationPolicies.json" @(@{ id = 'm365-1'; name = 'Contoso M365 VDI'; oneDriveSilentConfigEnabled = $true; oneDriveKfmState = 'enforced'; oneDriveFilesOnDemandEnabled = $true; m365AppsSharedComputerActivation = $true; outlookCachedModeConfigured = $true; teamsMediaOptimizationState = 'enabled'; mmrConfigured = $true })
    Write-TestJson "$pkg/power-platform/environments.json" @(@{ id = 'env-1'; displayName = 'Contoso AVD Prod'; properties = @{ environmentSku = 'Production' } })
    Write-TestJson "$pkg/power-platform/dlpPolicies.json" @(@{ id = 'dlp-1'; displayName = 'Contoso Strict DLP'; defaultConnectorsClassification = 'Blocked' })
    Write-TestJson "$pkg/power-platform/solutions.json" @(@{ id = 'sol-1'; displayName = 'Contoso Day2 Solution' })
    Write-TestJson "$pkg/power-platform/workflows.json" @(@{ id = 'wf-1'; displayName = 'Contoso Drain Host Flow'; state = 'activated' })
    Write-TestJson "$pkg/Contoso_Production/rebuild/resources/microsoft.powerplatform-enterprisepolicies.json" @(@{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.PowerPlatform/enterprisePolicies/ep-contoso"; name = 'ep-contoso' })

    $r = Invoke-Facts -Packages $dir -Key $script:key -Out (Join-Path $TestDrive 'out-five-planes')
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($s in ($script:secrets + @('grp-contoso-avd-hosts', 'CA-Contoso-AVD-MFA', 'avdhost-orphan', 'Contoso Strict DLP', 'CPC-jdoe-01', 'Contoso Win365 Policy'))) {
      $r.Text | Should -Not -Match ([regex]::Escape($s))
    }
    $r.Data.planesCollected.m365.status | Should -Be 'partial'
    $r.Data.planesCollected.m365.reason | Should -Be 'teams-ps-unavailable'
    $r.Data.entra.caAvdRequiresMfa | Should -Be 'enforced'
    $r.Data.entra.caAvdBreakGlassExcluded | Should -BeTrue
    $r.Data.entra.skuAvdEligibleAvailable | Should -Be 25
    $r.Data.entra.skuWin365Available | Should -Be 8
    $r.Data.intune.fslogixProfileConfigured | Should -BeTrue
    $r.Data.intune.assignmentFiltersCount | Should -Be 2
    $r.Data.intune.multiSessionFilterPresent | Should -BeTrue
    $r.Data.intune.cloudPcFilterPresent | Should -BeTrue
    $r.Data.intune.cloudPcManagedCompliant | Should -Be 1
    $r.Data.intune.win365.cloudPcCountByStatus.provisioned | Should -Be 1
    $r.Data.intune.win365.ssoEnabledOnAllPolicies | Should -BeTrue
    $r.Data.intune.win365.localAdminDisabled | Should -BeTrue
    $r.Data.intune.win365.restorePointFrequencyHoursMax | Should -Be 4
    $r.Data.intune.win365.ancFailedCount | Should -Be 0
    $r.Data.subscriptions[0].hostPools[0].sessionHosts.intuneManaged | Should -Be 1
    $r.Data.subscriptions[0].hostPools[0].intuneOrphans | Should -Be 1
    $r.Data.m365.oneDriveKfmState | Should -Be 'enforced'
    $r.Data.powerPlatform.dlpDefaultGroupClassification | Should -Be 'Blocked'
    $r.Data.subscriptions[0].powerPlatform.enterprisePoliciesCount | Should -Be 1
  }

  It 'collects FinOps facts (scaling plan, budgets, Advisor, hibernation, cost tags) without leaking resource names' {
    $dir = Join-Path $TestDrive 'finops'
    $pkg = New-TestCollector $dir -Stamp '20261011T090000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$subDir/rebuild/resources/microsoft.compute-virtualmachines.json" @(0..2 | ForEach-Object {
        $vm = @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_"; name = "avdhost-$_"; type = 'microsoft.compute/virtualmachines'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4ads_v5' } } }
        if ($_ -ne 0) { $vm.properties.securityProfile = @{ securityType = 'TrustedLaunch'; uefiSettings = @{ secureBootEnabled = $true; vTpmEnabled = $true } } }
        if ($_ -eq 1) { $vm.properties.additionalCapabilities = @{ hibernationEnabled = $true } }
        $vm })
    Write-TestJson "$subDir/rebuild/resources/microsoft.desktopvirtualization-scalingplans.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-contoso-pooled"; name = 'sp-contoso-pooled'
        properties = @{ hostPoolReferences = @(@{ hostPoolArmPath = $script:hpId; scalingPlanEnabled = $true }) } })
    Write-TestJson "$subDir/rebuild/rest/budgets.json" @(
      @{ parentId = "/subscriptions/$($script:subId)"; status = 'ok'; error = ''
        items = @(
          @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Consumption/budgets/Contoso-AVD-Budget"; name = 'Contoso-AVD-Budget'
            properties = @{ notifications = @{ Actual_80 = @{ enabled = $true; contactGroups = @("/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/microsoft.insights/actionGroups/ag-contoso-finops") } } } }
          @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Consumption/budgets/Contoso-Email-Only-Budget"; name = 'Contoso-Email-Only-Budget'
            properties = @{ notifications = @{ Actual_100 = @{ enabled = $true; contactEmails = @('jane.doe@contoso.com'); contactGroups = @() } } } }) })
    Write-TestJson "$subDir/rebuild/resources/microsoft.advisor-recommendations.json" @(
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Advisor/recommendations/rec-disk-1"; name = 'rec-disk-1'
        properties = @{ category = 'Cost'; impactedField = 'Microsoft.Compute/disks'; impactedValue = 'osdisk-contoso-orphan-01'; shortDescription = @{ problem = 'Delete unattached disks to save money' } } }
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Advisor/recommendations/rec-vm-1"; name = 'rec-vm-1'
        properties = @{ category = 'Cost'; impactedField = 'Microsoft.Compute/virtualMachines'; impactedValue = 'avdhost-0'; shortDescription = @{ problem = 'Right-size or shutdown underutilized virtual machines' } } }
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Advisor/recommendations/rec-ri-1"; name = 'rec-ri-1'
        properties = @{ category = 'Cost'; impactedField = 'Microsoft.Compute/reservedInstances'; impactedValue = 'Standard_D4ads_v5'; shortDescription = @{ problem = 'Consider virtual machine reserved instance to save over your on-demand costs' } } }
      @{ id = "/subscriptions/$($script:subId)/providers/Microsoft.Advisor/recommendations/rec-ha-1"; name = 'rec-ha-1'
        properties = @{ category = 'HighAvailability'; impactedField = 'Microsoft.Compute/virtualMachines'; impactedValue = 'avdhost-1' } })

    $out = Join-Path $TestDrive 'out-finops'
    & $script:facts -PackagePath $dir -KeyPath $script:key -OutputPath $out -Assess 6>$null | Out-Null
    $snapFile = Get-ChildItem $out -Filter 'avd-current-state-facts-*'
    $repFile = Get-ChildItem $out -Filter 'avd-assessment-*'
    $snapText = Get-Content $snapFile.FullName -Raw
    $repText = Get-Content $repFile.FullName -Raw
    $errs = $null
    Test-Json -Json $snapText -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($s in ($script:secrets + @('sp-contoso-pooled', 'Contoso-AVD-Budget', 'Contoso-Email-Only-Budget', 'ag-contoso-finops', 'osdisk-contoso-orphan-01'))) {
      $snapText | Should -Not -Match ([regex]::Escape($s))
      $repText | Should -Not -Match ([regex]::Escape($s))
    }
    $snap = $snapText | ConvertFrom-Json
    $sub = $snap.subscriptions[0]
    $hp = $sub.hostPools[0]
    $hp.costAllocationTag | Should -BeTrue
    $hp.scalingPlan.method | Should -Be 'power-management'
    $hp.sessionHosts.hibernation | Should -Be 1
    $hp.sessionHosts.untaggedForCost | Should -Be 0
    $sub.budgets.total | Should -Be 2
    $sub.budgets.withActionGroup | Should -Be 1
    $sub.advisor.recommendations.Cost | Should -Be 3
    $sub.advisor.recommendations.HighAvailability | Should -Be 1
    $sub.advisor.unattachedDisks | Should -Be 1
    $sub.advisor.rightSizeVms | Should -Be 1
    $sub.advisor.commitmentRecommendations | Should -Be 1

    $rep = $repText | ConvertFrom-Json
    $outcome = @{}; foreach ($row in $rep.results) { $outcome[$row.check] = $row.outcome }
    $outcome['asm-pooled-autoscale-attached'] | Should -Be 'pass'
    $outcome['asm-cost-allocation-tags'] | Should -Be 'pass'
    $outcome['asm-cost-budget-action-group'] | Should -Be 'pass'
    $outcome['asm-cost-no-unattached-disks'] | Should -Be 'warn'
    $outcome['asm-cost-advisor-rightsize-reviewed'] | Should -Be 'warn'
    $outcome['asm-cost-commitment-floor-reviewed'] | Should -Be 'warn'
  }

  It 'collects DR and security posture facts (zones, backup, replication, gallery replicas, EDR, vulnerabilities, public RDP) without leaking resource names' {
    $dir = Join-Path $TestDrive 'dr-security'
    $pkg = New-TestCollector $dir -Stamp '20261012T090000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    $galVerId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/galleries/gal_contoso/images/win11-avd/versions/1.0.0"
    Write-TestJson "$subDir/rebuild/resources/microsoft.compute-virtualmachines.json" @(0..2 | ForEach-Object {
        $vm = @{
          id         = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_"
          name       = "avdhost-$_"
          type       = 'microsoft.compute/virtualmachines'
          zones      = @("$(($_ % 2) + 1)")
          properties = @{
            hardwareProfile = @{ vmSize = 'Standard_D4ads_v5' }
            securityProfile = @{ securityType = 'TrustedLaunch'; uefiSettings = @{ secureBootEnabled = $true; vTpmEnabled = $true } }
            storageProfile  = @{ imageReference = @{ id = $galVerId } }
          }
        }
        $vm })
    Write-TestJson "$subDir/rebuild/resources/microsoft.compute-galleries-images-versions.json" @(
      @{ id = $galVerId; name = '1.0.0'; properties = @{ publishingProfile = @{ targetRegions = @(@{ name = 'eastus2' }, @{ name = 'centralus' }) } } })
    Write-TestJson "$subDir/rebuild/resources/microsoft.recoveryservices-vaults-backupfabrics-protectioncontainers-protecteditems.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.RecoveryServices/vaults/rsv-contoso/backupFabrics/Azure/protectionContainers/StorageContainer;storage;rg-contoso-avd;stcontosoprofiles/protectedItems/AzureFileShare;profiles"
        name = 'AzureFileShare;profiles'
        properties = @{ sourceResourceId = $script:stId; protectionPolicyType = 'Vaulted'; lastBackupStatus = 'Completed' } })
    Write-TestJson "$subDir/rebuild/resources/microsoft.recoveryservices-vaults-replicationfabrics-replicationprotectioncontainers-replicationprotecteditems.json" @()
    Write-TestJson "$subDir/rebuild/resources/microsoft.security-assessments.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-0/providers/Microsoft.Security/assessments/edr-1"
        name = 'edr-1'; properties = @{ displayName = 'Endpoint protection should be installed on machines'; status = @{ code = 'Healthy' } } }
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-1/providers/Microsoft.Security/assessments/vuln-1"
        name = 'vuln-1'; properties = @{ displayName = 'Machines should have vulnerability findings resolved'; status = @{ code = 'Unhealthy' } } })
    Write-TestJson "$subDir/nsg-rules.json" @(
      @{ NSGName = 'nsg-contoso'; Name = 'Deny-Internet-RDP'; Direction = 'Inbound'; Access = 'Deny'; SourceAddressPrefix = 'Internet'; DestinationPortRange = '3389' })

    $out = Join-Path $TestDrive 'out-dr-security'
    & $script:facts -PackagePath $dir -KeyPath $script:key -OutputPath $out -Assess 6>$null | Out-Null
    $snapFile = Get-ChildItem $out -Filter 'avd-current-state-facts-*'
    $repFile = Get-ChildItem $out -Filter 'avd-assessment-*'
    $snapText = Get-Content $snapFile.FullName -Raw
    $repText = Get-Content $repFile.FullName -Raw
    $errs = $null
    Test-Json -Json $snapText -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($s in ($script:secrets + @('gal_contoso', 'rsv-contoso', 'nsg-contoso'))) {
      $snapText | Should -Not -Match ([regex]::Escape($s))
      $repText | Should -Not -Match ([regex]::Escape($s))
    }
    $snap = $snapText | ConvertFrom-Json
    $sub = $snap.subscriptions[0]
    $hp = $sub.hostPools[0]
    $hp.imageSource | Should -Be 'gallery'
    $hp.imageRegions | Should -Be 2
    $hp.sessionHosts.zones | Should -Be 2
    $hp.sessionHosts.unpinnedZones | Should -Be 0
    $hp.sessionHosts.backupProtected | Should -Be 0
    $hp.sessionHosts.replicated | Should -Be 0
    $hp.sessionHosts.notReplicated | Should -Be 3
    $hp.sessionHosts.edrMissing | Should -Be 0
    $hp.sessionHosts.vulnerabilityFindings | Should -Be 1
    $sub.storageAccounts[0].backupProtected | Should -BeTrue
    $sub.storageAccounts[0].backupTier | Should -Be 'vaulted'
    $sub.storageAccounts[0].lastBackupJob | Should -Be 'succeeded'
    $sub.network.hostPublicRdp | Should -Be 0

    $rep = $repText | ConvertFrom-Json
    $outcome = @{}; foreach ($row in $rep.results) { $outcome[$row.check] = $row.outcome }
    $outcome['asm-hosts-zone-spread'] | Should -Be 'pass'
    $outcome['asm-pooled-hosts-not-backed-up'] | Should -Be 'pass'
    $outcome['asm-image-replicated'] | Should -Be 'pass'
    $outcome['asm-profile-backup-ran'] | Should -Be 'pass'
    $outcome['asm-profile-backup-offsite'] | Should -Be 'pass'
    $outcome['asm-hosts-edr-present'] | Should -Be 'pass'
    $outcome['asm-hosts-vulnerability-assessment'] | Should -Be 'gap'
    $outcome['asm-hosts-no-public-rdp'] | Should -Be 'pass'
  }

  It 'collects graphicsDiagnosticsEnabled from host pool diagnostic settings and evaluates asm-gpu-graphics-diagnostics' {
    $dir = Join-Path $TestDrive 'gpu-diag'
    $pkg = New-TestCollector $dir -Stamp '20261011T090001'
    $subDir = Join-Path $pkg 'Contoso_Production'
    $laId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.OperationalInsights/workspaces/la-contoso"
    Write-TestJson "$subDir/virtual-machines.json" @(0..2 | ForEach-Object {
      @{ Name = "avdhost-$_"; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; VMSize = 'Standard_NV6ads_A10_v5'; OsType = 'Windows'
        Id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_" } })
    Write-TestJson "$subDir/rebuild/rest/diagnostic-settings.json" @(
      @{ parentId = $script:hpId; status = 'ok'; error = ''; items = @(
        @{ properties = @{ workspaceId = $laId; logs = @(@{ category = 'ConnectionGraphics'; enabled = $true }) } }
      ) })

    $outPass = Join-Path $TestDrive 'out-gpu-diag-pass'
    & $script:facts -PackagePath $pkg -KeyPath $script:key -OutputPath $outPass -Assess 6>$null | Out-Null
    $snapText = Get-Content (Get-ChildItem $outPass -Filter 'avd-current-state-facts-*').FullName -Raw
    Test-Json -Json $snapText -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $snap = $snapText | ConvertFrom-Json
    $snap.subscriptions[0].hostPools[0].graphicsDiagnosticsEnabled | Should -BeTrue
    $rep = (Get-Content (Get-ChildItem $outPass -Filter 'avd-assessment-*').FullName -Raw) | ConvertFrom-Json
    ($rep.results | Where-Object check -eq 'asm-gpu-graphics-diagnostics').outcome | Should -Be 'pass'

    Write-TestJson "$subDir/rebuild/rest/diagnostic-settings.json" @(
      @{ parentId = $script:hpId; status = 'ok'; error = ''; items = @(
        @{ properties = @{ workspaceId = $laId; logs = @(@{ category = 'Connection'; enabled = $true }) } }
      ) })
    $outWarn = Join-Path $TestDrive 'out-gpu-diag-warn'
    & $script:facts -PackagePath $pkg -KeyPath $script:key -OutputPath $outWarn -Assess 6>$null | Out-Null
    $snapWarn = (Get-Content (Get-ChildItem $outWarn -Filter 'avd-current-state-facts-*').FullName -Raw) | ConvertFrom-Json
    $snapWarn.subscriptions[0].hostPools[0].graphicsDiagnosticsEnabled | Should -BeFalse
    $repWarn = (Get-Content (Get-ChildItem $outWarn -Filter 'avd-assessment-*').FullName -Raw) | ConvertFrom-Json
    ($repWarn.results | Where-Object check -eq 'asm-gpu-graphics-diagnostics').outcome | Should -Be 'warn'
  }

  It 'collects near-zero SIEM C11 fields (workspace cap, _LogOperation, billing headroom, alerts, lake isolation) without leaking names' {
    $dir = Join-Path $TestDrive 'nz-siem'
    $pkg = New-TestCollector $dir -Stamp '20261212T090000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    $wsId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.OperationalInsights/workspaces/law-contoso"
    $lakeId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosolake"
    Write-TestJson "$subDir/storage-accounts.json" @(
      @{ StorageAccountName = 'stcontosoprofiles'; Location = 'eastus2'; Kind = 'FileStorage'; SkuName = 'Premium_LRS'
         EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; AllowBlobPublicAccess = $false; NetworkRuleDefaultAction = 'Deny'; LargeFileShares = 'Enabled'; Tags = '{}'; Id = $script:stId }
      @{ StorageAccountName = 'stcontosolake'; Location = 'eastus2'; Kind = 'StorageV2'; SkuName = 'Standard_LRS'
         EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; AllowBlobPublicAccess = $false; NetworkRuleDefaultAction = 'Deny'; LargeFileShares = 'Disabled'; Tags = '{"avd-siem-role":"cold-lake"}'; Id = $lakeId }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.storage-storageaccounts.json" @(
      @{ id = $script:stId; name = 'stcontosoprofiles'; properties = @{ allowSharedKeyAccess = $true; networkAcls = @{ defaultAction = 'Deny'; bypass = 'None' } } }
      @{ id = $lakeId; name = 'stcontosolake'; tags = @{ 'avd-siem-role' = 'cold-lake' }; properties = @{ allowSharedKeyAccess = $false; networkAcls = @{ defaultAction = 'Deny'; bypass = 'AzureServices' } } }
    )
    Write-TestJson "$subDir/rebuild/rest/storage-blob-diagnostic-settings.json" @(
      @{ parentId = $lakeId; status = 'ok'; items = @(@{ id = "$lakeId/blobServices/default/providers/Microsoft.Insights/diagnosticSettings/diag-loop"; name = 'diag-loop'; properties = @{ storageAccountId = $lakeId; logs = @(@{ category = 'StorageWrite'; enabled = $true }) } }) }
    )
    Write-TestJson "$subDir/rebuild/rest/blob-containers.json" @(
      @{ parentId = $lakeId; status = 'ok'; items = @(@{ name = 'insights-activity-logs'; properties = @{ hasImmutabilityPolicy = $true; immutabilityPolicy = @{ state = 'Locked' } } }) }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.operationalinsights-workspaces.json" @(
      @{ id = $wsId; name = 'law-contoso'; properties = @{ customerId = '2f1e2d3c-4b5a-4968-8778-695a4b3c2d1e'; retentionInDays = 31; workspaceCapping = @{ dailyQuotaGb = 0.05 } } }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.operationsmanagement-solutions.json" @()
    Write-TestJson "$subDir/rebuild/rest/siem-runtime.json" @(
      @{ parentId = "/subscriptions/$($script:subId)"; status = 'ok'; items = @(@{ uncappedWorkspaces = 0; quotaQueryStatus = 'ok'; quotaSaturatedEvents = 2; billingAccountHeadroomStatus = 'warning-unverified-billing-read'; sentinelEnabled = $false; defenderPortalLinked = $null; sentinelDataLakeAttached = $null }) }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.insights-activitylogalerts.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Insights/activityLogAlerts/al-contoso-sec"; name = 'al-contoso-sec'; properties = @{ enabled = $true; condition = @{ allOf = @(@{ field = 'category'; equals = 'Security' }) } } }
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Insights/activityLogAlerts/al-contoso-sh"; name = 'al-contoso-sh'; properties = @{ enabled = $true; condition = @{ allOf = @(@{ field = 'category'; equals = 'ServiceHealth' }) } } }
    )

    $out = Join-Path $TestDrive 'out-nz-siem'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($s in ($script:secrets + @('stcontosolake', 'diag-loop', 'al-contoso-sec', 'al-contoso-sh'))) {
      $r.Text | Should -Not -Match ([regex]::Escape($s))
    }
    $sub = $r.Data.subscriptions[0]
    $sub.logAnalytics.dailyQuotaGb | Should -Be 0.05
    $sub.logAnalytics.uncappedWorkspaces | Should -Be 0
    $sub.logAnalytics.quotaQueryStatus | Should -Be 'ok'
    $sub.logAnalytics.quotaSaturatedEvents | Should -Be 2
    $sub.logAnalytics.billingAccountHeadroomStatus | Should -Be 'warning-unverified-billing-read'
    $sub.logAnalytics.sentinelEnabled | Should -BeFalse
    $sub.logAnalytics.defenderPortalLinked | Should -BeNullOrEmpty
    $sub.logAnalytics.sentinelDataLakeAttached | Should -BeNullOrEmpty
    $sub.monitoring.activityLogAlerts | Should -Be 2
    $sub.monitoring.serviceHealthAlerts | Should -Be 1
    $sub.monitoring.alerts | Should -Be 2
    $sub.monitoring.diagnostics | Should -Be 1
    $sub.storageAccounts[0].isColdLake | Should -BeFalse
    $lake = $sub.storageAccounts[1]
    $lake.isColdLake | Should -BeTrue
    $lake.sharedKeyAccess | Should -BeFalse
    $lake.trustedServicesBypass | Should -BeTrue
    $lake.selfTargetingDiagnostics | Should -BeTrue
    $lake.hasLockedImmutability | Should -BeTrue
  }

  It 'recognizes a non-Azure collector package with empty SubscriptionDetails and emits valid C11 facts' {
    $dir = Join-Path $TestDrive 'non-azure-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261219T120000'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261219T120000'
      GeneratedUtc        = '2026-12-19T12:00:00Z'
      Cloud               = 'commercial'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @()
      PlanesCollected     = [ordered]@{
        azure            = [ordered]@{ status = 'skipped'; reason = 'not-selected' }
        entra            = [ordered]@{ status = 'collected' }
        intune           = [ordered]@{ status = 'collected' }
        m365             = [ordered]@{ status = 'skipped'; reason = 'not-selected' }
        'power-platform' = [ordered]@{ status = 'skipped'; reason = 'not-selected' }
      }
    }
    Write-TestJson "$pkg/entra/groups.json" @(@{ id = '00000000-0000-0000-0000-000000000010'; displayName = 'Contoso AVD Users' })
    Write-TestJson "$pkg/intune/assignmentFilters.json" @(@{ id = '00000000-0000-0000-0000-000000000020'; displayName = 'Contoso Cloud PCs'; platform = 'windows10AndLater' })

    $out = Join-Path $TestDrive 'out-non-azure'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $r.Data.subscriptions.Count | Should -Be 0
    $r.Data.planesCollected.azure.status | Should -Be 'skipped'
    $r.Data.planesCollected.entra.status | Should -Be 'collected'
    $r.Data.planesCollected.intune.status | Should -Be 'collected'
  }

  It 'emits C11 canaryCount, canaryHostPoolCount, and ghostTrapCount without leaking names, and passes C34 sec-canary-deception' {
    $dir = Join-Path $TestDrive 'canary-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261220T120000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261220T120000'
      GeneratedUtc        = '2026-12-20T12:00:00Z'
      Cloud               = 'commercial'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' })
    }
    $kvNormId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.KeyVault/vaults/kv-contoso-prod"
    $kvCanaryId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.KeyVault/vaults/kv-contoso-honey"
    Write-TestJson "$subDir/key-vaults.json" @(
      @{ VaultName = 'kv-contoso-prod'; EnableSoftDelete = $true; EnablePurgeProtection = $true; Tags = '{}'; ResourceId = $kvNormId }
      @{ VaultName = 'kv-contoso-honey'; EnableSoftDelete = $true; EnablePurgeProtection = $false; Tags = '{"avd-security-canary":"true","avd-siem-role":"canary"}'; ResourceId = $kvCanaryId }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.keyvault-vaults.json" @(
      @{ id = $kvNormId; name = 'kv-contoso-prod'; tags = @{} }
      @{ id = $kvCanaryId; name = 'kv-contoso-honey'; tags = @{ 'avd-security-canary' = 'true'; 'avd-siem-role' = 'canary' } }
    )
    $hpNormId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-prod"
    $hpHoneyId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-honey"
    $hpTrapId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-gt/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-ghosttrap"
    Write-TestJson "$subDir/avd-host-pools.json" @(
      @{ Name = 'hp-contoso-prod'; ResourceGroupName = 'rg-contoso-avd'; Location = 'centralus'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 4; ValidationEnvironment = $false; StartVMOnConnect = $false; CustomRdpProperty = ''; Tags = '{}'; Id = $hpNormId }
      @{ Name = 'hp-contoso-honey'; ResourceGroupName = 'rg-contoso-avd'; Location = 'centralus'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 1; ValidationEnvironment = $false; StartVMOnConnect = $false; CustomRdpProperty = ''; Tags = '{"avd-security-canary":"true","avd-siem-role":"canary"}'; Id = $hpHoneyId }
      @{ Name = 'hp-contoso-ghosttrap'; ResourceGroupName = 'rg-contoso-gt'; Location = 'centralus'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 1; ValidationEnvironment = $false; StartVMOnConnect = $false; CustomRdpProperty = ''; Tags = '{"avd-security-canary":"true","avd-siem-role":"canary-ghost-trap"}'; Id = $hpTrapId }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.desktopvirtualization-hostpools.json" @(
      @{ id = $hpNormId; name = 'hp-contoso-prod'; tags = @{} }
      @{ id = $hpHoneyId; name = 'hp-contoso-honey'; tags = @{ 'avd-security-canary' = 'true'; 'avd-siem-role' = 'canary' } }
      @{ id = $hpTrapId; name = 'hp-contoso-ghosttrap'; tags = @{ 'avd-security-canary' = 'true'; 'avd-siem-role' = 'canary-ghost-trap' } }
    )

    $out = Join-Path $TestDrive 'out-canary'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($secretName in @('kv-contoso-prod', 'kv-contoso-honey', 'hp-contoso-prod', 'hp-contoso-honey', 'hp-contoso-ghosttrap')) {
      $r.Text | Should -Not -Match ([regex]::Escape($secretName))
    }
    $sub = $r.Data.subscriptions[0]
    $sub.keyVaults.total | Should -Be 2
    $sub.keyVaults.canaryCount | Should -Be 1
    $sub.monitoring.canaryHostPoolCount | Should -Be 1
    $sub.monitoring.ghostTrapCount | Should -Be 1

    $c34Path = Join-Path $out 'security-posture-c34.json'
    $postureScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'Export-AvdSecurityPosture.ps1'
    $c34Schema = Join-Path (Split-Path -Parent $PSScriptRoot) 'contracts/security-posture.schema.json'
    $posture = & $postureScript -FactsPath $r.Path -OutputPath $c34Path
    $posture.schema | Should -Be 'avd-security-posture/v1'
    $c34Json = Get-Content -Path $c34Path -Raw
    Test-Json -Json $c34Json -SchemaFile $c34Schema | Should -BeTrue
    $canaryCheck = @($posture.checks | Where-Object { $_.id -eq 'sec-canary-deception' })
    $canaryCheck.Count | Should -Be 1
    $canaryCheck[0].status | Should -Be 'pass'
  }

  It 'omits canaryCount, canaryHostPoolCount, and ghostTrapCount when zero canary-tagged resources exist' {
    $dir = Join-Path $TestDrive 'no-canary-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261220T130000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261220T130000'
      GeneratedUtc        = '2026-12-20T13:00:00Z'
      Cloud               = 'commercial'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' })
    }
    Write-TestJson "$subDir/key-vaults.json" @(
      @{ VaultName = 'kv-contoso-regular'; EnableSoftDelete = $true; EnablePurgeProtection = $true; Tags = '{}'; ResourceId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.KeyVault/vaults/kv-contoso-regular" }
    )
    Write-TestJson "$subDir/avd-host-pools.json" @(
      @{ Name = 'hp-contoso-regular'; ResourceGroupName = 'rg-contoso-avd'; Location = 'centralus'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 4; ValidationEnvironment = $false; StartVMOnConnect = $false; CustomRdpProperty = ''; Tags = '{}'; Id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-regular" }
    )

    $out = Join-Path $TestDrive 'out-no-canary'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $sub = $r.Data.subscriptions[0]
    $sub.keyVaults.PSObject.Properties['canaryCount'] | Should -BeNullOrEmpty
    if ($null -ne $sub.PSObject.Properties['monitoring']) {
      $sub.monitoring.PSObject.Properties['canaryHostPoolCount'] | Should -BeNullOrEmpty
      $sub.monitoring.PSObject.Properties['ghostTrapCount'] | Should -BeNullOrEmpty
    }
  }

  It 'emits DART 4582026 C11 facts (bastion, automation local auth, recovery vaults, tenant-root KV SP) and validates C11/C34 schemas' {
    $dir = Join-Path $TestDrive 'dart-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261221T120000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261221T120000'
      GeneratedUtc        = '2026-12-21T12:00:00Z'
      Cloud               = 'commercial'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' })
    }
    Write-TestJson "$subDir/rebuild/resources/microsoft.network-bastionhosts.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-net/providers/Microsoft.Network/bastionHosts/bas-contoso"; name = 'bas-contoso' }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.automation-automationaccounts.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-ops/providers/Microsoft.Automation/automationAccounts/aa-contoso-safe"; name = 'aa-contoso-safe'; properties = @{ disableLocalAuth = $true } }
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-ops/providers/Microsoft.Automation/automationAccounts/aa-contoso-open"; name = 'aa-contoso-open'; properties = @{ disableLocalAuth = $false } }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.recoveryservices-vaults.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-bcdr/providers/Microsoft.RecoveryServices/vaults/rsv-contoso-1"; name = 'rsv-contoso-1'; properties = @{ securitySettings = @{ immutabilitySettings = @{ state = 'Locked' } } } }
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-bcdr/providers/Microsoft.RecoveryServices/vaults/rsv-contoso-2"; name = 'rsv-contoso-2'; properties = @{ securitySettings = @{ immutabilitySettings = @{ state = 'Disabled' } } } }
    )
    Write-TestJson "$subDir/rebuild/rest/tenant-root-role-assignments.json" @{
      status = 'ok'
      items  = @(
        @{ scope = '/'; principalType = 'ServicePrincipal'; role = 'Key Vault Administrator' }
        @{ scope = '/'; principalType = 'User'; role = 'Key Vault Secrets User' }
        @{ scope = "/subscriptions/$($script:subId)"; principalType = 'ServicePrincipal'; role = 'Key Vault Secrets User' }
      )
    }
    $out = Join-Path $TestDrive 'out-dart'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($secretName in @('bas-contoso', 'aa-contoso-safe', 'aa-contoso-open', 'rsv-contoso-1', 'rsv-contoso-2')) {
      $r.Text | Should -Not -Match ([regex]::Escape($secretName))
    }
    $sub = $r.Data.subscriptions[0]
    $sub.network.bastionHosts | Should -Be 1
    $sub.monitoring.automationAccounts | Should -Be 2
    $sub.monitoring.automationLocalAuthEnabled | Should -Be 1
    $sub.recoveryVaults.total | Should -Be 2
    $sub.recoveryVaults.immutableVaults | Should -Be 1
    $sub.keyVaults.tenantRootServicePrincipalRoles | Should -Be 1

    $c34Path = Join-Path $out 'security-posture-dart.json'
    $postureScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'Export-AvdSecurityPosture.ps1'
    $c34Schema = Join-Path (Split-Path -Parent $PSScriptRoot) 'contracts/security-posture.schema.json'
    $posture = & $postureScript -FactsPath $r.Path -OutputPath $c34Path
    Test-Json -Json (Get-Content -Path $c34Path -Raw) -SchemaFile $c34Schema | Should -BeTrue
    $posture.defensibleArchitecture.tenantRootKvSpClean | Should -BeFalse
    $posture.defensibleArchitecture.automationLocalAuthClean | Should -BeFalse
    $posture.defensibleArchitecture.tier0BackupImmutable | Should -BeFalse
  }

  It 'omits tenantRootServicePrincipalRoles when tenant-root role assignment read is unauthorized' {
    $dir = Join-Path $TestDrive 'dart-unauth-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261221T130000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261221T130000'
      GeneratedUtc        = '2026-12-21T13:00:00Z'
      Cloud               = 'commercial'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' })
    }
    Write-TestJson "$subDir/rebuild/rest/tenant-root-role-assignments.json" @{ status = 'unauthorized'; items = @() }
    Write-TestJson "$subDir/rebuild/resources/microsoft.recoveryservices-vaults.json" @(
      @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-bcdr/providers/Microsoft.RecoveryServices/vaults/rsv-contoso-ok"; name = 'rsv-contoso-ok'; properties = @{ securitySettings = @{ immutabilitySettings = @{ state = 'Unlocked' } } } }
    )
    $out = Join-Path $TestDrive 'out-dart-unauth'
    $r = Invoke-Facts -Packages $dir -Key $script:key -Out $out
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $sub = $r.Data.subscriptions[0]
    $sub.keyVaults.PSObject.Properties['tenantRootServicePrincipalRoles'] | Should -BeNullOrEmpty
    $sub.recoveryVaults.total | Should -Be 1
    $sub.recoveryVaults.immutableVaults | Should -Be 1
  }
}

Describe 'Entra Conditional Access hardening (issue #131)' {
  BeforeAll {
    function New-CaTestPackage {
      param(
        [string]$Name,
        [array]$Policies,
        [array]$AuthStrengths = @()
      )
      $dir = Join-Path $TestDrive $Name
      $pkg = New-TestCollector $dir -Stamp '20261222T100000'
      Write-TestJson "$pkg/entra/conditionalAccessPolicies.json" $Policies
      if ($AuthStrengths.Count -gt 0) {
        Write-TestJson "$pkg/entra/authenticationStrengthPolicies.json" $AuthStrengths
      }
      return $dir
    }
    $script:caKey = Join-Path $TestDrive 'ca-vault/facts.key'
    $script:avdApp = '9cdead84-a844-4324-93f2-b2e6bb768d07'
    $script:bgGuid = '99999999-aaaa-4bbb-8ccc-dddddddddddd'
    $script:svcGuid = '88888888-aaaa-4bbb-8ccc-dddddddddddd'
  }

  It 'rejects single-factor authenticationStrength (inline and looked up) and unresolvable strength' {
    $dirInline = New-CaTestPackage -Name 'ca-sf-inline' -Policies @(@{
        id = 'ca-1'; displayName = 'CA-SF-Inline'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; authenticationStrength = @{ id = 'asp-sf'; requirementsSatisfied = 'none' } }
      })
    $r1 = Invoke-Facts -Packages $dirInline -Key $script:caKey -NewKey -Out (Join-Path $TestDrive 'out-ca-sf-inline')
    $r1.Data.entra.caAvdRequiresMfa | Should -Be 'none'

    $dirLookup = New-CaTestPackage -Name 'ca-sf-lookup' -Policies @(@{
        id = 'ca-2'; displayName = 'CA-SF-Lookup'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; authenticationStrength = @{ id = 'asp-qr' } }
      }) -AuthStrengths @(@{ id = 'asp-qr'; displayName = 'Contoso QR Single Factor'; requirementsSatisfied = 'none' })
    $r2 = Invoke-Facts -Packages $dirLookup -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-sf-lookup')
    $r2.Data.entra.caAvdRequiresMfa | Should -Be 'none'
    $r2.Text | Should -Not -Match 'Contoso QR Single Factor'

    $dirUnres = New-CaTestPackage -Name 'ca-sf-unres' -Policies @(@{
        id = 'ca-3'; displayName = 'CA-SF-Unres'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; authenticationStrength = @{ id = 'asp-missing' } }
      })
    $r3 = Invoke-Facts -Packages $dirUnres -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-sf-unres')
    $r3.Data.entra.caAvdRequiresMfa | Should -Be 'none'
  }

  It 'accepts MFA authenticationStrength (inline and looked up) on single-control OR grant' {
    $dirMfaInline = New-CaTestPackage -Name 'ca-mfa-inline' -Policies @(@{
        id = 'ca-4'; displayName = 'CA-MFA-Inline'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; authenticationStrength = @{ id = 'asp-mfa'; requirementsSatisfied = 'mfa' } }
      })
    $r1 = Invoke-Facts -Packages $dirMfaInline -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-mfa-inline')
    $r1.Data.entra.caAvdRequiresMfa | Should -Be 'enforced'

    $dirMfaLookup = New-CaTestPackage -Name 'ca-mfa-lookup' -Policies @(@{
        id = 'ca-5'; displayName = 'CA-MFA-Lookup'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; authenticationStrength = @{ id = 'asp-phish' } }
      }) -AuthStrengths @(@{ id = 'asp-phish'; displayName = 'Phishing-resistant MFA'; requirementsSatisfied = 'mfa' })
    $r2 = Invoke-Facts -Packages $dirMfaLookup -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-mfa-lookup')
    $r2.Data.entra.caAvdRequiresMfa | Should -Be 'enforced'
  }

  It 'handles grantControls.operator OR vs AND and block accurately' {
    $dirOrBoth = New-CaTestPackage -Name 'ca-or-both' -Policies @(@{
        id = 'ca-6'; displayName = 'CA-OR-Both'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; builtInControls = @('mfa', 'compliantDevice') }
      })
    $rOr = Invoke-Facts -Packages $dirOrBoth -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-or-both')
    $rOr.Data.entra.caAvdRequiresMfa | Should -Be 'none'
    $rOr.Data.entra.caAvdRequiresCompliantDevice | Should -Be 'none'

    $dirOrDev = New-CaTestPackage -Name 'ca-or-dev' -Policies @(@{
        id = 'ca-7'; displayName = 'CA-OR-Dev'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; builtInControls = @('compliantDevice', 'domainJoinedDevice') }
      })
    $rDev = Invoke-Facts -Packages $dirOrDev -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-or-dev')
    $rDev.Data.entra.caAvdRequiresCompliantDevice | Should -Be 'none'

    $dirOrSingle = New-CaTestPackage -Name 'ca-or-single' -Policies @(@{
        id = 'ca-8'; displayName = 'CA-OR-Single'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; builtInControls = @('mfa') }
      })
    $rSingle = Invoke-Facts -Packages $dirOrSingle -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-or-single')
    $rSingle.Data.entra.caAvdRequiresMfa | Should -Be 'enforced'

    $dirAnd = New-CaTestPackage -Name 'ca-and' -Policies @(@{
        id = 'ca-9'; displayName = 'CA-AND'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa', 'compliantDevice') }
      })
    $rAnd = Invoke-Facts -Packages $dirAnd -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-and')
    $rAnd.Data.entra.caAvdRequiresMfa | Should -Be 'enforced'
    $rAnd.Data.entra.caAvdRequiresCompliantDevice | Should -Be 'enforced'

    $dirBlock = New-CaTestPackage -Name 'ca-block' -Policies @(@{
        id = 'ca-10'; displayName = 'CA-Block'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'OR'; builtInControls = @('block') }
      })
    $rBlk = Invoke-Facts -Packages $dirBlock -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-block')
    $rBlk.Data.entra.caAvdRequiresMfa | Should -Be 'none'
    $rBlk.Data.entra.caAvdRequiresCompliantDevice | Should -Be 'none'
  }

  It 'validates caAvdBreakGlassExcluded against sentinels, EmergencyAccessIds, disabled policies, and partial coverage' {
    $dirSentinel = New-CaTestPackage -Name 'ca-bg-sentinel' -Policies @(@{
        id = 'ca-11'; displayName = 'CA-Sentinel'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @('GuestsOrExternalUsers') } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      })
    (Invoke-Facts -Packages $dirSentinel -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-bg-sentinel')).Data.entra.caAvdBreakGlassExcluded | Should -BeFalse

    $dirMismatch = New-CaTestPackage -Name 'ca-bg-mismatch' -Policies @(@{
        id = 'ca-12'; displayName = 'CA-SvcOnly'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:svcGuid) } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      })
    $rMis = Invoke-Facts -Packages $dirMismatch -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-bg-mismatch') -EmergencyAccessIds @($script:bgGuid)
    $rMis.Data.entra.caAvdBreakGlassExcluded | Should -BeFalse
    $rMis.Text | Should -Not -Match ([regex]::Escape($script:bgGuid))
    $rMis.Text | Should -Not -Match ([regex]::Escape($script:svcGuid))

    $dirMatchWithDisabled = New-CaTestPackage -Name 'ca-bg-match' -Policies @(
      @{
        id = 'ca-13'; displayName = 'CA-Enabled'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      },
      @{
        id = 'ca-14'; displayName = 'CA-Disabled'; state = 'disabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @() } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      }
    )
    $rMatch = Invoke-Facts -Packages $dirMatchWithDisabled -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-bg-match') -EmergencyAccessIds @($script:bgGuid)
    $rMatch.Data.entra.caAvdBreakGlassExcluded | Should -BeTrue
    $rMatch.Text | Should -Not -Match ([regex]::Escape($script:bgGuid))

    $errs = $null
    Test-Json -Json $rMatch.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

    $dirPartial = New-CaTestPackage -Name 'ca-bg-partial' -Policies @(
      @{
        id = 'ca-15'; displayName = 'CA-E1'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:bgGuid) } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      },
      @{
        id = 'ca-16'; displayName = 'CA-E2'; state = 'enabled'
        conditions = @{ applications = @{ includeApplications = @($script:avdApp) }; users = @{ excludeUsers = @($script:svcGuid) } }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      }
    )
    (Invoke-Facts -Packages $dirPartial -Key $script:caKey -Out (Join-Path $TestDrive 'out-ca-bg-partial') -EmergencyAccessIds @($script:bgGuid)).Data.entra.caAvdBreakGlassExcluded | Should -BeFalse
  }
}

Describe 'Entra Kerberos storage principal readiness' {
  BeforeAll {
    function New-KerbTestPackage {
      param(
        [string]$Name,
        [array]$ServicePrincipals,
        [array]$Grants = @(),
        [array]$Applications = @(),
        [switch]$EntraJoinedOnly
      )
      $dir = Join-Path $TestDrive $Name
      $pkg = New-TestCollector $dir -Stamp '20261222T120000'
      Write-TestJson "$pkg/entra/servicePrincipals.json" $ServicePrincipals
      if ($Grants.Count -gt 0) {
        Write-TestJson "$pkg/entra/oauth2PermissionGrants.json" $Grants
      }
      if ($Applications.Count -gt 0) {
        Write-TestJson "$pkg/entra/applications.json" $Applications
      }
      if ($EntraJoinedOnly) {
        $sub = Join-Path $pkg 'Contoso_Production'
        $extPath = "$sub/rebuild/resources/microsoft.compute-virtualmachines-extensions.json"
        $vmId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-0"
        Write-TestJson $extPath @(@{
            id = "$vmId/extensions/AADLoginForWindows"
            name = 'AADLoginForWindows'
            type = 'microsoft.compute/virtualmachines/extensions'
            properties = @{ type = 'AADLoginForWindows'; publisher = 'Microsoft.Azure.ActiveDirectory' }
          })
      }
      return $dir
    }
    $script:krbKey = Join-Path $TestDrive 'krb-vault/facts.key'
    $script:krbSpId = '77777777-aaaa-4bbb-8ccc-111111111111'
    $script:krbAppId = '77777777-aaaa-4bbb-8ccc-222222222222'
    $script:krbSpName = '[Storage Account] stcontosoprofiles.file.core.windows.net'
    $script:krbSp = @{
      id = $script:krbSpId
      appId = $script:krbAppId
      displayName = $script:krbSpName
      servicePrincipalType = 'Application'
      servicePrincipalNames = @("cifs/stcontosoprofiles.file.core.windows.net", $script:krbAppId)
    }
    $script:krbGrantFull = @{
      clientId = $script:krbSpId
      consentType = 'AllPrincipals'
      resourceId = '00000003-0000-0000-c000-000000000000'
      scope = 'openid profile User.Read'
    }
    $script:krbGrantPartial = @{
      clientId = $script:krbSpId
      consentType = 'AllPrincipals'
      resourceId = '00000003-0000-0000-c000-000000000000'
      scope = 'openid profile'
    }
  }

  It 'counts real Graph storage SP as not ready without consent or with incomplete scopes, and ready with full AllPrincipals consent' {
    $dNoConsent = New-KerbTestPackage -Name 'krb-no-consent' -ServicePrincipals @($script:krbSp)
    $rNo = Invoke-Facts -Packages $dNoConsent -Key $script:krbKey -NewKey -Out (Join-Path $TestDrive 'out-krb-no')
    $rNo.Data.entra.kerberosStoragePrincipalsReady | Should -Be 0
    $rNo.Text | Should -Not -Match ([regex]::Escape($script:krbAppId))
    $rNo.Text | Should -Not -Match ([regex]::Escape('stcontosoprofiles'))

    $dPartial = New-KerbTestPackage -Name 'krb-partial-consent' -ServicePrincipals @($script:krbSp) -Grants @($script:krbGrantPartial)
    (Invoke-Facts -Packages $dPartial -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-partial')).Data.entra.kerberosStoragePrincipalsReady | Should -Be 0

    $dFull = New-KerbTestPackage -Name 'krb-full-consent' -ServicePrincipals @($script:krbSp) -Grants @($script:krbGrantFull)
    $rFull = Invoke-Facts -Packages $dFull -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-full')
    $rFull.Data.entra.kerberosStoragePrincipalsReady | Should -Be 1
    $errs = $null
    Test-Json -Json $rFull.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'requires cloud group SID tag or kerberosTicket optionalClaims on Entra-only estates when matching application is present' {
    $appUntagged = @{ id = 'app-obj-1'; appId = $script:krbAppId; displayName = $script:krbSpName; tags = @() }
    $appTagged = @{ id = 'app-obj-2'; appId = $script:krbAppId; displayName = $script:krbSpName; tags = @('kdc_enable_cloud_group_sids') }
    $appClaims = @{ id = 'app-obj-3'; appId = $script:krbAppId; displayName = $script:krbSpName; tags = @(); optionalClaims = @{ kerberosTicket = @(@{ name = 'groups' }) } }

    $dUntagged = New-KerbTestPackage -Name 'krb-entra-untagged' -ServicePrincipals @($script:krbSp) -Grants @($script:krbGrantFull) -Applications @($appUntagged) -EntraJoinedOnly
    $rUntagged = Invoke-Facts -Packages $dUntagged -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-untagged')
    $rUntagged.Data.entra.kerberosStoragePrincipalsReady | Should -Be 0
    $rUntagged.Text | Should -Not -Match ([regex]::Escape($script:krbAppId))

    $dTagged = New-KerbTestPackage -Name 'krb-entra-tagged' -ServicePrincipals @($script:krbSp) -Grants @($script:krbGrantFull) -Applications @($appTagged) -EntraJoinedOnly
    (Invoke-Facts -Packages $dTagged -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-tagged')).Data.entra.kerberosStoragePrincipalsReady | Should -Be 1

    $dClaims = New-KerbTestPackage -Name 'krb-entra-claims' -ServicePrincipals @($script:krbSp) -Grants @($script:krbGrantFull) -Applications @($appClaims) -EntraJoinedOnly
    (Invoke-Facts -Packages $dClaims -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-claims')).Data.entra.kerberosStoragePrincipalsReady | Should -Be 1
  }

  It 'preserves backward compatibility for legacy synthetic StorageAccountKerberos and kerberosReady fixtures' {
    $legacy = @(
      @{ id = '66666666-1111-4333-8444-555555555555'; displayName = 'Legacy-1'; servicePrincipalType = 'StorageAccountKerberos' },
      @{ id = '66666666-2222-4333-8444-555555555555'; displayName = 'Legacy-2'; kerberosReady = $true }
    )
    $dLegacy = New-KerbTestPackage -Name 'krb-legacy' -ServicePrincipals $legacy
    (Invoke-Facts -Packages $dLegacy -Key $script:krbKey -Out (Join-Path $TestDrive 'out-krb-legacy')).Data.entra.kerberosStoragePrincipalsReady | Should -Be 2
  }

  It 'with -Assess -IntakePath accepts C19 avd-intake/v2 and emits schema-valid C21 with interrogation and assessmentScopeDigest' {
    $pkV2 = Join-Path $TestDrive 'packages_v2'
    New-TestCollector $pkV2 | Out-Null
    $keyV2 = Join-Path $TestDrive 'vault_v2/.brain/facts.key'
    $snapRun = Invoke-Facts -Packages $pkV2 -Key $keyV2 -NewKey -Out (Join-Path $TestDrive 'snap_v2')
    $estId = $snapRun.Data.estate
    $intakeDoc = Get-Content -LiteralPath (Join-Path $script:root 'tests/portal/fixtures/intake-v2.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $intakeDoc.estate = $estId
    $intakeDoc.controlSubstitutes[0].scopeId = $estId
    $intakeV2 = Join-Path $TestDrive 'intake-v2.json'
    $intakeDoc | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $intakeV2 -Encoding UTF8
    $out = Join-Path $TestDrive 'assess_v2'
    & $script:facts -PackagePath $pkV2 -KeyPath $keyV2 -OutputPath $out -Assess -IntakePath $intakeV2 6>&1 | Out-Null
    $report = @(Get-ChildItem $out -Filter 'avd-assessment-*.json')
    $report.Count | Should -Be 1
    $text = Get-Content -LiteralPath $report[0].FullName -Raw -Encoding UTF8
    $errs = $null
    Test-Json -Json $text -SchemaFile (Join-Path $script:root 'contracts/assessment.schema.json') -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $doc = $text | ConvertFrom-Json
    $doc.assessmentScopeDigest | Should -Match '^sha256:[0-9a-f]{64}$'
    $doc.PSObject.Properties.Name | Should -Not -Contain 'trackFingerprint'
    $doc.interrogation.status | Should -Be 'aligned'
    $doc.interrogation.costGuardOutcome | Should -Be 'non-positive'
    $doc.interrogation.designFingerprint | Should -Match '^sha256:[0-9a-f]{64}$'
    $defRow = @($doc.results | Where-Object { $_.check -eq 'asm-defender-servers' })[0]
    $defRow.outcome | Should -Be 'not-applicable'
    $defRow.reason | Should -Be 'substituted-third-party'
    $defRow.inputProvenance | Should -Be 'declared-confirmed'
  }
}

Describe 'Wave 2 Arc RBAC facts and validator hybrid checks + HTML escaping' {
  BeforeAll {
    Import-Module (Join-Path $script:root 'lib/AvdReport.psm1') -Force
    $tokens = $null
    $errors = $null
    $valAst = [System.Management.Automation.Language.Parser]::ParseFile(
      (Join-Path $script:root 'avd_deployment_validator.ps1'),
      [ref]$tokens,
      [ref]$errors
    )
    foreach ($fnName in @('Resolve-AvdHybridCheckOutcome', 'ConvertTo-AvdHybridValidatorStatus', 'Get-AvdHybridHostPoolValidationCheck', 'Get-AvdAzureLocalClusterValidationCheck', 'Get-AvdHybridPostDeploymentInventory')) {
      $fnAst = $valAst.Find({
        param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
      }, $true)
      if ($null -ne $fnAst) {
        Invoke-Expression $fnAst.Extent.Text
      }
    }
    $script:asset = Get-AvdcsReportAsset -Root $script:root
  }

  It 'propagates PlanesCollected partial/insufficient-scope and arcResourceGroupReaderAssigned true/false/omitted in C11 facts' {
    $dir = Join-Path $TestDrive 'arc-rbac-facts'
    $pkg = New-TestCollector $dir
    $sub = Join-Path $pkg 'Contoso_Production'
    $manifestPath = Join-Path $pkg 'manifest.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $manifest | Add-Member -NotePropertyName PlanesCollected -NotePropertyValue @{
      azure            = @{ status = 'partial'; reason = 'insufficient-scope' }
      entra            = @{ status = 'skipped'; reason = 'not-selected' }
      intune           = @{ status = 'skipped'; reason = 'not-selected' }
      m365             = @{ status = 'skipped'; reason = 'not-selected' }
      'power-platform' = @{ status = 'skipped'; reason = 'not-selected' }
    } -Force
    $manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    $m0 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.HybridCompute/machines/archost-0"
    Write-TestJson "$sub/avd-session-hosts.json" @(
      @{ HostPool = 'hp-contoso-finance'; Name = 'hp-contoso-finance/archost-0.contoso.com'; ResourceId = $m0; Status = 'Available'; AllowNewSession = $true; Sessions = 1; LastHeartBeat = '2026-10-01T09:00:00Z' }
    )
    Write-TestJson "$sub/rebuild/resources/microsoft.hybridcompute-machines.json" @(
      @{ id = $m0; name = 'archost-0'; properties = @{ status = 'Connected'; osName = 'Windows Server 2022 Datacenter'; domainName = 'corp.contoso.local' } }
    )
    Write-TestJson "$sub/rebuild/rest/arc-rbac.json" @(
      @{ parentId = $script:hpId; status = 'omit'; errorCode = 'RBAC_READ_FORBIDDEN'; assigned = $null }
    )

    $rOmit = Invoke-Facts -Packages $dir -Key (Join-Path $TestDrive 'arc-rbac.key') -NewKey -Out (Join-Path $TestDrive 'out-arc-omit')
    $rOmit.Data.planesCollected.azure.status | Should -Be 'partial'
    $rOmit.Data.planesCollected.azure.reason | Should -Be 'insufficient-scope'
    $hpOmit = $rOmit.Data.subscriptions[0].hostPools[0]
    $hpOmit.hostPlacement | Should -Be 'avd-hybrid'
    $hpOmit.PSObject.Properties.Name | Should -Not -Contain 'arcResourceGroupReaderAssigned'
    $errs = $null
    Test-Json -Json $rOmit.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

    Write-TestJson "$sub/rebuild/rest/arc-rbac.json" @(
      @{ parentId = $script:hpId; status = 'ok'; errorCode = 'RBAC_MISSING_READER'; assigned = $false }
    )
    $rFalse = Invoke-Facts -Packages $dir -Key (Join-Path $TestDrive 'arc-rbac.key') -Out (Join-Path $TestDrive 'out-arc-false')
    $rFalse.Data.subscriptions[0].hostPools[0].arcResourceGroupReaderAssigned | Should -BeFalse
  }

  It 'mirrors all 6 hybrid checks in avd_deployment_validator.ps1 with gap>warn>unknown>pass, empty pools N/A, and Gov/23H2 caveats' {
    (Resolve-AvdHybridCheckOutcome @('pass', 'unknown', 'warn', 'gap')) | Should -Be 'gap'
    (Resolve-AvdHybridCheckOutcome @('pass', 'unknown', 'warn')) | Should -Be 'warn'
    (Resolve-AvdHybridCheckOutcome @('pass', 'unknown')) | Should -Be 'unknown'
    (Resolve-AvdHybridCheckOutcome @('pass', 'not-applicable')) | Should -Be 'pass'
    (Resolve-AvdHybridCheckOutcome @('not-applicable')) | Should -Be 'not-applicable'

    $emptyHp = [pscustomobject]@{ Id = $script:hpId; Name = 'hp-empty'; StartVMOnConnect = $false }
    $emptyChecks = @(Get-AvdHybridHostPoolValidationCheck -HostPool $emptyHp -SessionHosts @())
    $emptyChecks.Count | Should -Be 5
    foreach ($ec in $emptyChecks) {
      $ec.Outcome | Should -Be 'not-applicable'
      $ec.Status | Should -Be 'SKIP'
    }

    $m0 = "/subscriptions/$($script:subId)/resourceGroups/rg-hyb/providers/Microsoft.HybridCompute/machines/hyb-0"
    $hybHp = [pscustomobject]@{ Id = $script:hpId; Name = 'hp-hybrid'; StartVMOnConnect = $true }
    $shHyb = @([pscustomobject]@{ ResourceId = $m0 })
    $arcMap = @{ $m0.ToLowerInvariant() = @{ status = 'Connected'; osName = 'Windows 11 Enterprise multi-session'; osSku = 'ServerRdsh'; domainName = ''; joinType = '' } }
    $failedExt = @{ $m0.ToLowerInvariant() = $true }

    $govChecks = @(Get-AvdHybridHostPoolValidationCheck -HostPool $hybHp -SessionHosts $shHyb -ArcMachinesById $arcMap `
      -ArcCloudDevExtFailedByMachine $failedExt -ArcTelemetryAvailable $true -ScalingPlanMethod 'power-management' `
      -ArcResourceGroupReaderAssigned $null -Cloud 'usgov')

    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-no-mixed-pool').Status | Should -Be 'PASS'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-hostpool-identity-reader').Outcome | Should -Be 'unknown'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-hostpool-identity-reader').Status | Should -Be 'SKIP'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-arc-extension-healthy').Status | Should -Be 'FAIL'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-no-native-autoscale').Status | Should -Be 'WARN'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-supported-os').Status | Should -Be 'FAIL'
    ($govChecks | Where-Object CheckId -eq 'asm-hybrid-no-mixed-pool').Detail | Should -Match 'Azure Government caveat'

    $clFail = Get-AvdAzureLocalClusterValidationCheck -Clusters 1 -ClustersRegistered23h2Plus 0 -CustomLocations 0 -Cloud 'usgov' -Scope 'sub-gov'
    $clFail.Status | Should -Be 'FAIL'
    $clFail.Detail | Should -Match '23H2 reaches end of support in April 2026'
    $clFail.Detail | Should -Match 'N-6'
    $clFail.Recommendation | Should -Match 'Azure Government caveat'
  }

  It 'escapes script/tag payloads in validator checks via ConvertTo-AvdcsEscaped in validation-report.html' {
    $evilName = 'hp-<script>alert(1)</script>-<img src=x onerror=alert(1)>'
    $evilHp = [pscustomobject]@{ Id = $script:hpId; Name = $evilName; StartVMOnConnect = $false }
    $checks = @(Get-AvdHybridHostPoolValidationCheck -HostPool $evilHp -SessionHosts @())
    $md = @(
      '# AVD Deployment Validation Report'
      ''
      '| Status | Check | Scope | Detail |'
      '|---|---|---|---|'
    )
    foreach ($c in $checks) {
      $d = ($c.Detail -replace '\|', '\|')
      $s = ($c.Scope -replace '\|', '\|')
      $md += "| $($c.Status) | $($c.Check) | $s | $d |"
    }
    $html = ConvertTo-AvdcsReportHtml -Markdown $md -Asset $script:asset -Kind 'Deployment validator'
    $html | Should -Not -Match '<script>alert'
    $html | Should -Not -Match '<img src=x'
    $html | Should -Match '&lt;script&gt;alert\(1\)&lt;/script&gt;'
  }
}

Describe 'ADR 0074 Wave 1 C11 hostPools sizing and regionalCapacityStatus' {
  BeforeAll {
    function New-Wave1ExtendedSchema {
      param([string]$OutPath)
      $schemaDoc = Get-Content -LiteralPath $script:schema -Raw | ConvertFrom-Json
      $hpProps = $schemaDoc.properties.subscriptions.items.properties.hostPools.items.properties
      $sizingProp = [pscustomobject]@{
        type                 = 'object'
        additionalProperties = $false
        properties           = [pscustomobject]@{
          vmSize                   = [pscustomobject]@{ type = @('string', 'null'); pattern = '^Standard_[A-Za-z0-9_]{1,40}$' }
          osDiskSku                = [pscustomobject]@{ type = @('string', 'null'); pattern = '^[A-Za-z0-9_]{2,40}$' }
          osDiskGiB                = [pscustomobject]@{ type = @('integer', 'null'); minimum = 1 }
          maxSessionLimit          = [pscustomobject]@{ type = @('integer', 'null'); minimum = 0 }
          currentHostCount         = [pscustomobject]@{ '$ref' = '#/$defs/count' }
          deallocatedHostCount     = [pscustomobject]@{ '$ref' = '#/$defs/count' }
          sessionHostConfigEnabled = [pscustomobject]@{ '$ref' = '#/$defs/flag' }
        }
      }
      $capProp = [pscustomobject]@{
        enum = @('available', 'constrained', 'quota-exceeded', 'unknown')
      }
      $hpProps | Add-Member -NotePropertyName 'sizing' -NotePropertyValue $sizingProp -Force
      $hpProps | Add-Member -NotePropertyName 'regionalCapacityStatus' -NotePropertyValue $capProp -Force
      $schemaDoc | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $OutPath -Encoding UTF8
      return $OutPath
    }
    function New-V590Schema {
      param([string]$OutPath)
      $schemaDoc = Get-Content -LiteralPath $script:schema -Raw | ConvertFrom-Json
      $hpProps = $schemaDoc.properties.subscriptions.items.properties.hostPools.items.properties
      $hpProps.PSObject.Properties.Remove('sizing')
      $hpProps.PSObject.Properties.Remove('regionalCapacityStatus')
      $schemaDoc | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $OutPath -Encoding UTF8
      return $OutPath
    }
    $script:v590Schema = New-V590Schema -OutPath (Join-Path $TestDrive 'current-state-facts-v590.schema.json')
    $script:wave1Schema = New-Wave1ExtendedSchema -OutPath (Join-Path $TestDrive 'current-state-facts-wave1.schema.json')
    $script:w1Key = Join-Path $TestDrive 'w1-vault/facts.key'
  }

  It 'suppresses hostPools/*/sizing and regionalCapacityStatus against pinned v5.9.0 schema' {
    $dir = Join-Path $TestDrive 'w1-v590'
    $pkg = New-TestCollector $dir -Stamp '20261228T090000'
    $subDir = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$subDir/rebuild/rest/compute-capacity.json" @(
      @{ region = 'eastus2'; vmSizes = @('Standard_D4ads_v5'); regionalCapacityStatus = 'available' }
    )
    $r = Invoke-Facts -Packages $dir -Key $script:w1Key -NewKey -Out (Join-Path $TestDrive 'out-w1-v590') -SchemaPath $script:v590Schema
    $hp = $r.Data.subscriptions[0].hostPools[0]
    $hp.PSObject.Properties.Name | Should -Not -Contain 'sizing'
    $hp.PSObject.Properties.Name | Should -Not -Contain 'regionalCapacityStatus'
    $errs = $null
    Test-Json -Json $r.Text -SchemaFile $script:v590Schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'emits schema-valid sizing (including deallocatedHostCount, osDiskSku, osDiskGiB, sessionHostConfigEnabled) and regionalCapacityStatus with -SchemaPath' {
    $dir = Join-Path $TestDrive 'w1-full'
    $pkg = New-TestCollector $dir -Stamp '20261228T090100' -Hosts 3
    $subDir = Join-Path $pkg 'Contoso_Production'
    $vmIds = 0..2 | ForEach-Object { "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_" }
    Write-TestJson "$subDir/virtual-machines.json" @(0..2 | ForEach-Object {
      @{ Name = "avdhost-$_"; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; VMSize = 'Standard_D8as_v6'; OsType = 'Windows'; OsDiskSize = 128
        PowerState = $(if ($_ -eq 2) { 'VM deallocated' } else { 'VM running' }); Id = $vmIds[$_] } })
    Write-TestJson "$subDir/rebuild/resources/microsoft.compute-virtualmachines.json" @(0..2 | ForEach-Object {
      @{
        id         = $vmIds[$_]
        name       = "avdhost-$_"
        type       = 'microsoft.compute/virtualmachines'
        properties = @{
          hardwareProfile = @{ vmSize = 'Standard_D8as_v6' }
          storageProfile  = @{ osDisk = @{ diskSizeGB = 128; managedDisk = @{ storageAccountType = 'Premium_LRS' } } }
          extended        = @{ instanceView = @{ powerState = @{ code = $(if ($_ -eq 2) { 'PowerState/deallocated' } else { 'PowerState/running' }) } } }
        }
      } })
    Write-TestJson "$subDir/rebuild/resources/microsoft.desktopvirtualization-hostpools.json" @(
      @{ id = $script:hpId; name = 'hp-contoso-finance'; location = 'eastus2'; properties = @{ managementType = 'Automated'; maxSessionLimit = 12 } }
    )
    Write-TestJson "$subDir/rebuild/rest/compute-capacity.json" @(
      @{ region = 'eastus2'; vmSizes = @('Standard_D8as_v6'); regionalCapacityStatus = 'constrained' }
    )

    $out = Join-Path $TestDrive 'out-w1-full'
    $outFile = & $script:facts -PackagePath $dir -KeyPath $script:w1Key -OutputPath $out -SchemaPath $script:wave1Schema 6>$null
    $text = Get-Content -LiteralPath $outFile -Raw
    $errs = $null
    Test-Json -Json $text -SchemaFile $script:wave1Schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($s in $script:secrets) { $text | Should -Not -Match ([regex]::Escape($s)) }
    $doc = $text | ConvertFrom-Json
    $hp = $doc.subscriptions[0].hostPools[0]
    $hp.sizing.vmSize | Should -Be 'Standard_D8as_v6'
    $hp.sizing.osDiskSku | Should -Be 'Premium_LRS'
    $hp.sizing.osDiskGiB | Should -Be 128
    $hp.sizing.maxSessionLimit | Should -Be 12
    $hp.sizing.currentHostCount | Should -Be 3
    $hp.sizing.deallocatedHostCount | Should -Be 1
    $hp.sizing.sessionHostConfigEnabled | Should -BeTrue
    $hp.regionalCapacityStatus | Should -Be 'constrained'
  }

  It 'handles Ephemeral OS disk, mixed VM SKUs (null vmSize), empty pool (0 counts), and missing capacity file (unknown)' {
    $dir = Join-Path $TestDrive 'w1-edge'
    $pkg = New-TestCollector $dir -Stamp '20261228T090200' -Hosts 2
    $subDir = Join-Path $pkg 'Contoso_Production'
    $vmIds = 0..1 | ForEach-Object { "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-$_" }
    Write-TestJson "$subDir/virtual-machines.json" @(
      @{ Name = 'avdhost-0'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; PowerState = 'VM running'; Id = $vmIds[0] },
      @{ Name = 'avdhost-1'; Location = 'eastus2'; VMSize = 'Standard_D8ads_v5'; OsType = 'Windows'; PowerState = 'VM running'; Id = $vmIds[1] }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.compute-virtualmachines.json" @(
      @{ id = $vmIds[0]; name = 'avdhost-0'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4ads_v5' }; storageProfile = @{ osDisk = @{ diskSizeGB = 64; diffDiskSettings = @{ option = 'Local' } } } } },
      @{ id = $vmIds[1]; name = 'avdhost-1'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D8ads_v5' }; storageProfile = @{ osDisk = @{ diskSizeGB = 64; diffDiskSettings = @{ option = 'Local' } } } } }
    )
    Write-TestJson "$subDir/rebuild/resources/microsoft.desktopvirtualization-hostpools.json" @(
      @{ id = $script:hpId; name = 'hp-contoso-finance'; location = 'eastus2'; properties = @{ managementType = 'Standard' } }
    )

    $outMixed = Join-Path $TestDrive 'out-w1-mixed'
    $outFileMixed = & $script:facts -PackagePath $dir -KeyPath $script:w1Key -OutputPath $outMixed -SchemaPath $script:wave1Schema 6>$null
    $textMixed = Get-Content -LiteralPath $outFileMixed -Raw
    $errs = $null
    Test-Json -Json $textMixed -SchemaFile $script:wave1Schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $hpMixed = ($textMixed | ConvertFrom-Json).subscriptions[0].hostPools[0]
    $hpMixed.sizing.vmSize | Should -BeNullOrEmpty
    $hpMixed.sizing.osDiskSku | Should -Be 'Ephemeral'
    $hpMixed.sizing.osDiskGiB | Should -Be 64
    $hpMixed.sizing.currentHostCount | Should -Be 2
    $hpMixed.sizing.deallocatedHostCount | Should -Be 0
    $hpMixed.sizing.sessionHostConfigEnabled | Should -BeFalse
    $hpMixed.regionalCapacityStatus | Should -Be 'unknown'

    # Empty host pool: currentHostCount and deallocatedHostCount MUST be integer 0 (never null)
    Write-TestJson "$subDir/avd-session-hosts.json" @()
    $outEmpty = Join-Path $TestDrive 'out-w1-empty'
    $outFileEmpty = & $script:facts -PackagePath $dir -KeyPath $script:w1Key -OutputPath $outEmpty -SchemaPath $script:wave1Schema 6>$null
    $textEmpty = Get-Content -LiteralPath $outFileEmpty -Raw
    Test-Json -Json $textEmpty -SchemaFile $script:wave1Schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $hpEmpty = ($textEmpty | ConvertFrom-Json).subscriptions[0].hostPools[0]
    $hpEmpty.sizing.vmSize | Should -BeNullOrEmpty
    $hpEmpty.sizing.osDiskSku | Should -BeNullOrEmpty
    $hpEmpty.sizing.osDiskGiB | Should -BeNullOrEmpty
    $hpEmpty.sizing.currentHostCount | Should -Be 0
    $hpEmpty.sizing.deallocatedHostCount | Should -Be 0
    ($hpEmpty.sizing.currentHostCount -is [int] -or $hpEmpty.sizing.currentHostCount -is [long]) | Should -BeTrue
    ($hpEmpty.sizing.deallocatedHostCount -is [int] -or $hpEmpty.sizing.deallocatedHostCount -is [long]) | Should -BeTrue
    $hpEmpty.regionalCapacityStatus | Should -Be 'unknown'
  }
}
