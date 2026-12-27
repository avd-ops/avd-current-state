#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline Pester v5 tests for ADR 0061 collector upgrades in avd_current_state_facts.ps1:
#   1. entra.subscribedSkus
#   2. hostPools[].sessionHosts.vmSkuMixed
#   3. isolationEdges across all 7 schema surfaces (subscription, peering, storage, gallery, log-analytics, private-dns, ca-exclusion)
#   4. Schema validation, public-safety / leak checks, and AvdAssess.psm1 integration.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:schema = Join-Path $script:root 'contracts/current-state-facts.schema.json'
  $script:assessSchema = Join-Path $script:root 'contracts/assessment.schema.json'
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

  $script:method = Get-Content -LiteralPath (Join-Path $script:root 'assess/method.json') -Raw | ConvertFrom-Json
  $script:map = Get-Content -LiteralPath (Join-Path $script:root 'assess/map.json') -Raw | ConvertFrom-Json
  $script:register = Get-Content -LiteralPath (Join-Path $script:root 'contracts/fact-register.json') -Raw | ConvertFrom-Json

  $script:tenant = 'aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb'
  $script:subAId = '11111111-aaaa-4bbb-8ccc-111111111111'
  $script:subBId = '22222222-aaaa-4bbb-8ccc-222222222222'
  $script:subCId = '33333333-aaaa-4bbb-8ccc-333333333333'
  $script:exclGroupId = '44444444-dddd-4eee-8fff-444444444444'
  $script:userGroupId = '55555555-dddd-4eee-8fff-555555555555'

  $script:bannedTokens = @(
    'contoso', 'rg-contoso', 'hp-contoso', 'stcontoso', 'gal_contoso', 'law-contoso',
    'vnet-contoso', 'pe-contoso', 'pdns-contoso', 'avdhost-', 'jane.doe', '10.20.30.',
    $script:tenant, $script:subAId, $script:subBId, $script:subCId,
    $script:exclGroupId, $script:userGroupId, 'Bad@Sku#Name'
  )

  function Write-TestJson {
    param([string]$Path, [object]$Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    ConvertTo-Json -InputObject $Data -Depth 16 | Set-Content -LiteralPath $Path -Encoding UTF8
  }

  function Invoke-TestFacts {
    param([string]$PackageDir, [string]$KeyPath, [string]$OutDir, [switch]$NewKey)
    $params = @{ PackagePath = $PackageDir; KeyPath = $KeyPath; OutputPath = $OutDir }
    if ($NewKey) { $params['NewKey'] = $true }
    $file = & $script:facts @params 6>$null
    $text = Get-Content -LiteralPath $file -Raw -Encoding UTF8
    [pscustomobject]@{
      Path = $file
      Text = $text
      Data = ($text | ConvertFrom-Json)
    }
  }

  function New-BaseSubPackage {
    param(
      [string]$PkgDir,
      [string]$SubName,
      [string]$SubId,
      [array]$HostPools,
      [array]$SessionHosts,
      [array]$VirtualMachines,
      [array]$StorageAccounts = @(),
      [array]$RoleAssignments = @()
    )
    $subDir = Join-Path $PkgDir ($SubName -replace '[^\w\-\.\s]', '_' -replace '\s+', '_')
    Write-TestJson "$subDir/resource-groups.json" @(@{ ResourceGroupName = "rg-contoso-$SubName"; Location = 'eastus2' })
    Write-TestJson "$subDir/arm-resources.json" @()
    Write-TestJson "$subDir/avd-host-pools.json" $HostPools
    Write-TestJson "$subDir/avd-workspaces.json" @()
    Write-TestJson "$subDir/avd-application-groups.json" @()
    Write-TestJson "$subDir/avd-session-hosts.json" $SessionHosts
    Write-TestJson "$subDir/virtual-machines.json" $VirtualMachines
    Write-TestJson "$subDir/vm-extensions.json" @()
    Write-TestJson "$subDir/storage-accounts.json" $StorageAccounts
    Write-TestJson "$subDir/key-vaults.json" @()
    Write-TestJson "$subDir/log-analytics-workspaces.json" @()
    Write-TestJson "$subDir/recovery-services-vaults.json" @()
    Write-TestJson "$subDir/private-endpoints.json" @()
    Write-TestJson "$subDir/virtual-networks.json" @()
    Write-TestJson "$subDir/subnets.json" @()
    Write-TestJson "$subDir/nsgs.json" @()
    Write-TestJson "$subDir/nsg-rules.json" @()
    Write-TestJson "$subDir/route-tables.json" @()
    Write-TestJson "$subDir/public-ips.json" @()
    Write-TestJson "$subDir/policy-assignments.json" @()
    Write-TestJson "$subDir/role-assignments.json" $RoleAssignments
    return $subDir
  }
}

Describe 'ADR 0061 entra.subscribedSkus emission' {
  BeforeAll {
    $script:skuKey = Join-Path $TestDrive 'sku-vault/facts.key'
  }

  It 'emits sorted sanitized subscribedSkus counts and drives AvdAssess license tier derivation' {
    $dir = Join-Path $TestDrive 'sku-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261227T090000'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T090000'
      GeneratedUtc        = '2026-12-27T09:00:00Z'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso_A'; SubscriptionId = $script:subAId; Status = 'Collected' })
    }
    $hpAId = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-a"
    $vmAId = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-a0"
    $null = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_A' -SubId $script:subAId `
      -HostPools @(@{ Name = 'hp-contoso-a'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpAId }) `
      -SessionHosts @(@{ HostPool = 'hp-contoso-a'; Name = 'hp-contoso-a/avdhost-a0.contoso.com'; ResourceId = $vmAId; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }) `
      -VirtualMachines @(@{ Name = 'avdhost-a0'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vmAId })

    Write-TestJson "$pkg/entra/groups.json" @()
    Write-TestJson "$pkg/entra/conditionalAccessPolicies.json" @()
    Write-TestJson "$pkg/entra/servicePrincipals.json" @()
    Write-TestJson "$pkg/entra/subscribedSkus.json" @(
      @{ skuPartNumber = 'SPE_E5'; prepaidUnits = @{ enabled = 40 }; consumedUnits = 15 }
      @{ skuPartNumber = 'SPE_E5'; prepaidUnits = @{ enabled = 10 }; consumedUnits = 5 }
      @{ skuPartNumber = 'SPE_E3'; prepaidUnits = @{ enabled = 100 }; consumedUnits = 80 }
      @{ skuPartNumber = 'Bad@Sku#Name'; prepaidUnits = @{ enabled = 3 }; consumedUnits = 0 }
      @{ skuPartNumber = 'CPC_E_4C_16GB_128GB'; prepaidUnits = @{ enabled = 12 }; consumedUnits = 4 }
    )

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:skuKey -NewKey -OutDir (Join-Path $TestDrive 'out-sku')
    $errs = $null
    Test-Json -Json $res.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($tok in $script:bannedTokens) { $res.Text | Should -Not -Match ([regex]::Escape($tok)) }

    $skus = $res.Data.entra.subscribedSkus
    $skus.SPE_E5 | Should -Be 50
    $skus.SPE_E3 | Should -Be 100
    $skus.CPC_E_4C_16GB_128GB | Should -Be 12
    $skus.other | Should -Be 3
    $res.Data.redactedValues | Should -BeGreaterThan 0

    # Verify AvdAssess.psm1 derives licenseTier = 'e5' from entra.subscribedSkus when intake omits licenseTier/licenseSku
    $intake = @{
      schema              = 'avd-intake/v2'
      estate              = $res.Data.estate
      answeredOn          = '2026-12-27'
      residency           = @{ required = $false; regions = @() }
      preferredRegions    = @('eastus2')
      existingHub         = 'none'
      identityConstraints = 'entra-only'
      workingHours        = @{ start = '08:00'; end = '17:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
      infraPosture        = 'near-zero'
    } | ConvertTo-Json -Depth 8 | ConvertFrom-Json

    $rep = Get-AvdAssessment -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $res.Data -SnapshotSha256 ('12' * 32) `
      -Intake $intake -IntakeSha256 ('ef' * 32) -DesignConstraints $script:map.designConstraints `
      -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.2.0' -GeneratedUtc '2026-12-27T09:05:00Z'
    $estScope = @($rep.designScopes | Where-Object { $_.scopeKind -eq 'est' })[0]
    $estScope.presetLabel | Should -Be 'q2-e5-near-zero'
    $estScope.earE5 | Should -Not -BeNullOrEmpty

    # Verify Get-AssessSubscribedLicenseTier direct tier mapping (SPE_E3 -> floor, SPE_E5 -> e5, FRONTIER -> e7)
    $assessMod = Get-Module AvdAssess
    (& $assessMod { param($e) Get-AssessSubscribedLicenseTier -Entra $e } $res.Data.entra) | Should -Be 'e5'
    (& $assessMod { param($e) Get-AssessSubscribedLicenseTier -Entra $e } ([pscustomobject]@{ subscribedSkus = @{ SPE_E3 = 100 } })) | Should -Be 'floor'
    (& $assessMod { param($e) Get-AssessSubscribedLicenseTier -Entra $e } ([pscustomobject]@{ subscribedSkus = @{ MICROSOFT_365_E7_FRONTIER = 10 } })) | Should -Be 'e7'
  }

  It 'omits entra.subscribedSkus when subscribedSkus.json is absent or empty' {
    $dir = Join-Path $TestDrive 'sku-empty'
    $pkg = Join-Path $dir 'avd-current-state-20261227T090100'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T090100'
      GeneratedUtc        = '2026-12-27T09:01:00Z'
      TenantId            = $script:tenant
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso_A'; SubscriptionId = $script:subAId; Status = 'Collected' })
    }
    $hpAId = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-a"
    $null = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_A' -SubId $script:subAId `
      -HostPools @(@{ Name = 'hp-contoso-a'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpAId }) `
      -SessionHosts @() -VirtualMachines @()
    Write-TestJson "$pkg/entra/groups.json" @()
    Write-TestJson "$pkg/entra/subscribedSkus.json" @()

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:skuKey -OutDir (Join-Path $TestDrive 'out-sku-empty')
    $res.Data.entra.PSObject.Properties.Name | Should -Not -Contain 'subscribedSkus'
    Test-Json -Json $res.Text -SchemaFile $script:schema | Should -BeTrue
  }
}

Describe 'ADR 0061 vmSkuMixed detection' {
  BeforeAll {
    $script:skuMixKey = Join-Path $TestDrive 'vmmix-vault/facts.key'
  }

  It 'sets vmSkuMixed true for heterogeneous SKUs, false for uniform SKUs, and omits when no VM sizes exist' {
    $dir = Join-Path $TestDrive 'vmmix-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261227T091000'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T091000'
      GeneratedUtc        = '2026-12-27T09:10:00Z'
      TenantId            = $script:tenant
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso_A'; SubscriptionId = $script:subAId; Status = 'Collected' })
    }
    $hpMix = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-mix"
    $hpUni = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-uni"
    $hpEmpty = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-empty"
    $vm0 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-0"
    $vm1 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-1"
    $vm2 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-2"
    $vm3 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-3"

    $null = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_A' -SubId $script:subAId `
      -HostPools @(
        @{ Name = 'hp-contoso-mix'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpMix }
        @{ Name = 'hp-contoso-uni'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpUni }
        @{ Name = 'hp-contoso-empty'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpEmpty }
      ) `
      -SessionHosts @(
        @{ HostPool = 'hp-contoso-mix'; Name = 'hp-contoso-mix/avdhost-0.contoso.com'; ResourceId = $vm0; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-mix'; Name = 'hp-contoso-mix/avdhost-1.contoso.com'; ResourceId = $vm1; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-uni'; Name = 'hp-contoso-uni/avdhost-2.contoso.com'; ResourceId = $vm2; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-uni'; Name = 'hp-contoso-uni/avdhost-3.contoso.com'; ResourceId = $vm3; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
      ) `
      -VirtualMachines @(
        @{ Name = 'avdhost-0'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vm0 }
        @{ Name = 'avdhost-1'; Location = 'eastus2'; VMSize = 'Standard_D8ads_v5'; OsType = 'Windows'; Id = $vm1 }
        @{ Name = 'avdhost-2'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vm2 }
        @{ Name = 'avdhost-3'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vm3 }
      )

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:skuMixKey -NewKey -OutDir (Join-Path $TestDrive 'out-vmmix')
    Test-Json -Json $res.Text -SchemaFile $script:schema | Should -BeTrue

    $hps = $res.Data.subscriptions[0].hostPools
    ($hps | Where-Object { $_.vmSizes.PSObject.Properties['Standard_D8ads_v5'] }).sessionHosts.vmSkuMixed | Should -BeTrue
    ($hps | Where-Object { $_.vmSizes.PSObject.Properties['Standard_D4ads_v5'] -and -not $_.vmSizes.PSObject.Properties['Standard_D8ads_v5'] }).sessionHosts.vmSkuMixed | Should -BeFalse
    ($hps | Where-Object { $_.sessionHosts.total -eq 0 }).sessionHosts.PSObject.Properties.Name | Should -Not -Contain 'vmSkuMixed'
  }

  It 'excludes unknown VMSize rows so partial missing VMSize stays false and all-empty omits vmSkuMixed' {
    $dir = Join-Path $TestDrive 'vmmix-unknown-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261227T091500'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T091500'
      GeneratedUtc        = '2026-12-27T09:15:00Z'
      TenantId            = $script:tenant
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso_A'; SubscriptionId = $script:subAId; Status = 'Collected' })
    }
    $hpPartial = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-partial"
    $hpAllEmpty = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-allempty"
    $vm4 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-4"
    $vm5 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-5"
    $vm6 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-6"
    $vm7 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-7"

    $null = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_A' -SubId $script:subAId `
      -HostPools @(
        @{ Name = 'hp-contoso-partial'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpPartial }
        @{ Name = 'hp-contoso-allempty'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpAllEmpty }
      ) `
      -SessionHosts @(
        @{ HostPool = 'hp-contoso-partial'; Name = 'hp-contoso-partial/avdhost-4.contoso.com'; ResourceId = $vm4; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-partial'; Name = 'hp-contoso-partial/avdhost-5.contoso.com'; ResourceId = $vm5; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-allempty'; Name = 'hp-contoso-allempty/avdhost-6.contoso.com'; ResourceId = $vm6; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-allempty'; Name = 'hp-contoso-allempty/avdhost-7.contoso.com'; ResourceId = $vm7; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
      ) `
      -VirtualMachines @(
        @{ Name = 'avdhost-4'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vm4 }
        @{ Name = 'avdhost-5'; Location = 'eastus2'; VMSize = ''; OsType = 'Windows'; Id = $vm5 }
        @{ Name = 'avdhost-6'; Location = 'eastus2'; VMSize = ''; OsType = 'Windows'; Id = $vm6 }
        @{ Name = 'avdhost-7'; Location = 'eastus2'; VMSize = ''; OsType = 'Windows'; Id = $vm7 }
      )

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:skuMixKey -OutDir (Join-Path $TestDrive 'out-vmmix-unknown')
    Test-Json -Json $res.Text -SchemaFile $script:schema | Should -BeTrue

    $hps = $res.Data.subscriptions[0].hostPools
    $partialHp = @($hps | Where-Object { $null -ne $_.vmSizes.PSObject.Properties['Standard_D4ads_v5'] })[0]
    $partialHp.vmSizes.unknown | Should -Be 1
    $partialHp.sessionHosts.vmSkuMixed | Should -BeFalse

    $allEmptyHp = @($hps | Where-Object { $null -eq $_.vmSizes.PSObject.Properties['Standard_D4ads_v5'] })[0]
    $allEmptyHp.vmSizes.unknown | Should -Be 2
    $allEmptyHp.sessionHosts.PSObject.Properties.Name | Should -Not -Contain 'vmSkuMixed'
  }
}

Describe 'ADR 0061 isolationEdges across all 7 surfaces and AvdAssess cleanroom gating' {
  BeforeAll {
    $script:edgeKey = Join-Path $TestDrive 'edge-vault/facts.key'
  }

  It 'emits deduplicated, sorted isolationEdges across all 7 surfaces with zero leaks and blocks cleanroom breach' {
    $dir = Join-Path $TestDrive 'edge-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261227T092000'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T092000'
      GeneratedUtc        = '2026-12-27T09:20:00Z'
      TenantId            = $script:tenant
      Identity            = 'jane.doe@contoso.com'
      SubscriptionDetails = @(
        @{ SubscriptionName = 'Contoso_SubA'; SubscriptionId = $script:subAId; Status = 'Collected' }
        @{ SubscriptionName = 'Contoso_SubB'; SubscriptionId = $script:subBId; Status = 'Collected' }
      )
    }

    # Sub A: two host pools (hp-contoso-a1, hp-contoso-a2) -> triggers 'subscription' edge
    $hpA1 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-a1"
    $hpA2 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-a2"
    $vmA1 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-a1"
    $vmA2 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-a2"

    # Sub B: one host pool (hp-contoso-b1), shared storage, shared gallery, shared Log Analytics workspace, Private DNS zone
    $hpB1 = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-b1"
    $vmB1 = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.Compute/virtualMachines/avdhost-b1"
    $stB = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.Storage/storageAccounts/stcontososhared"
    $galB = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.Compute/galleries/gal_contoso"
    $galVerB = "$galB/images/win11-avd/versions/1.0.0"
    $lawB = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.OperationalInsights/workspaces/law-contoso"
    $dcrA = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Insights/dataCollectionRules/dcr-contoso-a"
    $dnsZoneB = "/subscriptions/$($script:subBId)/resourceGroups/rg-contoso-b/providers/Microsoft.Network/privateDnsZones/privatelink.file.core.windows.net"
    $dnsZoneC = "/subscriptions/$($script:subCId)/resourceGroups/rg-contoso-hub/providers/Microsoft.Network/privateDnsZones/privatelink.blob.core.windows.net"

    $subADir = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_SubA' -SubId $script:subAId `
      -HostPools @(
        @{ Name = 'hp-contoso-a1'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpA1 }
        @{ Name = 'hp-contoso-a2'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpA2 }
      ) `
      -SessionHosts @(
        @{ HostPool = 'hp-contoso-a1'; Name = 'hp-contoso-a1/avdhost-a1.contoso.com'; ResourceId = $vmA1; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
        @{ HostPool = 'hp-contoso-a2'; Name = 'hp-contoso-a2/avdhost-a2.contoso.com'; ResourceId = $vmA2; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }
      ) `
      -VirtualMachines @(
        @{ Name = 'avdhost-a1'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vmA1 }
        @{ Name = 'avdhost-a2'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vmA2 }
      ) `
      -RoleAssignments @(
        @{ DisplayName = 'Contoso Excluded Group'; RoleDefinitionName = 'Desktop Virtualization User'; ObjectType = 'Group'; ObjectId = $script:exclGroupId }
      )

    # Peering from Sub A -> external Sub C
    Write-TestJson "$subADir/rebuild/resources/microsoft.network-virtualnetworks.json" @(
      @{
        id         = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Network/virtualNetworks/vnet-contoso-a"
        name       = 'vnet-contoso-a'
        properties = @{
          virtualNetworkPeerings = @(
            @{ properties = @{ remoteVirtualNetwork = @{ id = "/subscriptions/$($script:subCId)/resourceGroups/rg-contoso-hub/providers/Microsoft.Network/virtualNetworks/vnet-contoso-hub" } } }
          )
        }
      }
    )
    # Run command on vmA1 pointing to shared storage account stcontososhared (in Sub B)
    Write-TestJson "$subADir/rebuild/rest/run-commands.json" @(
      @{
        parentId = $vmA1
        status   = 'ok'
        items    = @(
          @{ name = 'Configure-FSLogix'; properties = @{ parameters = @(@{ name = 'ProfileShareUncPath'; value = '\\stcontososhared.file.core.windows.net\profiles' }) } }
        )
      }
    )
    # Shared gallery image + shared DCR -> lawB
    Write-TestJson "$subADir/rebuild/resources/microsoft.compute-virtualmachines.json" @(
      @{ id = $vmA1; name = 'avdhost-a1'; properties = @{ storageProfile = @{ imageReference = @{ id = $galVerB } } } }
      @{ id = $vmA2; name = 'avdhost-a2'; properties = @{ storageProfile = @{ imageReference = @{ id = $galVerB } } } }
    )
    Write-TestJson "$subADir/rebuild/resources/microsoft.insights-datacollectionrules.json" @(
      @{ id = $dcrA; name = 'dcr-contoso-a'; properties = @{ destinations = @{ logAnalytics = @(@{ workspaceResourceId = $lawB }) } } }
    )
    Write-TestJson "$subADir/rebuild/resources/microsoft.insights-datacollectionruleassociations.json" @(
      @{ id = "$vmA1/providers/microsoft.insights/datacollectionruleassociations/dcra-a1"; name = 'dcra-a1'; properties = @{ dataCollectionRuleId = $dcrA } }
    )
    # Private DNS Zone Group (PE in Sub A -> DNS zone in Sub B) + VNet link (VNet in Sub A -> DNS zone in Sub C)
    Write-TestJson "$subADir/rebuild/rest/private-dns-zone-groups.json" @(
      @{
        parentId = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Network/privateEndpoints/pe-contoso-file"
        status   = 'ok'
        items    = @(@{ properties = @{ privateDnsZoneConfigs = @(@{ properties = @{ privateDnsZoneId = $dnsZoneB } }) } })
      }
    )
    Write-TestJson "$subADir/rebuild/resources/microsoft.network-privatednszones-virtualnetworklinks.json" @(
      @{
        id         = "$dnsZoneC/virtualNetworkLinks/link-contoso-a"
        name       = 'link-contoso-a'
        properties = @{ virtualNetwork = @{ id = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Network/virtualNetworks/vnet-contoso-a" } }
      }
    )

    $subBDir = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_SubB' -SubId $script:subBId `
      -HostPools @(@{ Name = 'hp-contoso-b1'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpB1 }) `
      -SessionHosts @(@{ HostPool = 'hp-contoso-b1'; Name = 'hp-contoso-b1/avdhost-b1.contoso.com'; ResourceId = $vmB1; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }) `
      -VirtualMachines @(@{ Name = 'avdhost-b1'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vmB1 }) `
      -StorageAccounts @(@{ StorageAccountName = 'stcontososhared'; Location = 'eastus2'; Kind = 'FileStorage'; SkuName = 'Premium_ZRS'; EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; Id = $stB }) `
      -RoleAssignments @(
        @{ DisplayName = 'Contoso Excluded Group'; RoleDefinitionName = 'Desktop Virtualization User'; ObjectType = 'Group'; ObjectId = $script:exclGroupId }
      )

    # Sub B host pool also uses shared storage (run-commands), shared gallery (vmB1), and diagnostic settings -> lawB
    Write-TestJson "$subBDir/rebuild/rest/run-commands.json" @(
      @{
        parentId = $vmB1
        status   = 'ok'
        items    = @(
          @{ name = 'Configure-FSLogix'; properties = @{ parameters = @(@{ name = 'ProfileShareUncPath'; value = '\\stcontososhared.file.core.windows.net\profiles' }) } }
        )
      }
    )
    Write-TestJson "$subBDir/rebuild/resources/microsoft.compute-virtualmachines.json" @(
      @{ id = $vmB1; name = 'avdhost-b1'; properties = @{ storageProfile = @{ imageReference = @{ id = $galVerB } } } }
    )
    Write-TestJson "$subBDir/rebuild/rest/diagnostic-settings.json" @(
      @{
        parentId = $hpB1
        status   = 'ok'
        items    = @(@{ properties = @{ workspaceId = $lawB; logs = @(@{ category = 'Checkpoint'; enabled = $true }) } })
      }
    )

    # Entra CA policy excluding $exclGroupId (shared across Sub A and Sub B via role-assignments)
    Write-TestJson "$pkg/entra/conditionalAccessPolicies.json" @(
      @{
        id            = 'ca-contoso-1'
        displayName   = 'CA-Contoso-AVD'
        state         = 'enabled'
        conditions    = @{
          applications = @{ includeApplications = @('9cdead84-a844-4324-93f2-b2e6bb768d07') }
          users        = @{ excludeGroups = @($script:exclGroupId) }
        }
        grantControls = @{ operator = 'AND'; builtInControls = @('mfa') }
      }
    )

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:edgeKey -NewKey -OutDir (Join-Path $TestDrive 'out-edges')
    $errs = $null
    Test-Json -Json $res.Text -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    foreach ($tok in $script:bannedTokens) { $res.Text | Should -Not -Match ([regex]::Escape($tok)) }

    $edges = @($res.Data.isolationEdges)
    $edges.Count | Should -BeGreaterOrEqual 7
    $surfaces = @($edges | ForEach-Object { $_.surface } | Sort-Object -Unique)
    $surfaces | Should -Contain 'subscription'
    $surfaces | Should -Contain 'peering'
    $surfaces | Should -Contain 'storage'
    $surfaces | Should -Contain 'gallery'
    $surfaces | Should -Contain 'log-analytics'
    $surfaces | Should -Contain 'private-dns'
    $surfaces | Should -Contain 'ca-exclusion'

    # Canonical ordering (scopeId < sharedWithScopeId) and no duplicates
    $seenKeys = @{}
    foreach ($e in $edges) {
      $e.scopeId | Should -Match '^(sub|hp)-[0-9a-f]{8}$'
      $e.sharedWithScopeId | Should -Match '^(sub|hp)-[0-9a-f]{8}$'
      ([string]::CompareOrdinal($e.scopeId, $e.sharedWithScopeId) -lt 0) | Should -BeTrue -Because "$($e.scopeId) vs $($e.sharedWithScopeId)"
      $k = "$($e.scopeId)|$($e.sharedWithScopeId)|$($e.surface)"
      $seenKeys.ContainsKey($k) | Should -BeFalse -Because "duplicate edge $k"
      $seenKeys[$k] = $true
    }

    # Verify bare subGuid pseudonym alignment: subB's id in subscriptions[] matches edge target for peering/dns/storage/gallery
    $subPseudos = @($res.Data.subscriptions | ForEach-Object { $_.id })
    $hpA1Obj = $res.Data.subscriptions[0].hostPools[0]
    $hpA1Pseudo = $hpA1Obj.id
    $subBPseudo = $subPseudos[1]
    @($edges | Where-Object { $_.surface -eq 'storage' -and (($_.scopeId -eq $hpA1Pseudo -and $_.sharedWithScopeId -eq $subBPseudo) -or ($_.scopeId -eq $subBPseudo -and $_.sharedWithScopeId -eq $hpA1Pseudo)) }).Count | Should -Be 1

    # Verify AvdAssess.psm1 cleanroom boundary rule blocks hpA1 when declared cleanroom while Sub B stays standard
    $intake = @{
      schema              = 'avd-intake/v2'
      estate              = $res.Data.estate
      answeredOn          = '2026-12-27'
      residency           = @{ required = $false; regions = @() }
      preferredRegions    = @('eastus2')
      existingHub         = 'none'
      identityConstraints = 'entra-only'
      workingHours        = @{ start = '08:00'; end = '17:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
      infraPosture        = 'enterprise'
      licenseTier         = 'floor'
      scopeDeclarations   = @(
        @{ scopeId = $hpA1Pseudo; isolationClass = 'cleanroom' }
      )
    } | ConvertTo-Json -Depth 10 | ConvertFrom-Json

    $rep = Get-AvdAssessment -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $res.Data -SnapshotSha256 ('12' * 32) `
      -Intake $intake -IntakeSha256 ('ef' * 32) -DesignConstraints $script:map.designConstraints `
      -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.2.0' -GeneratedUtc '2026-12-27T09:25:00Z'
    $repJson = $rep | ConvertTo-Json -Depth 12
    Test-Json -Json $repJson -SchemaFile $script:assessSchema -ErrorVariable assessErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$assessErrs"
    $edgeRule = @($rep.constraintResults | Where-Object { $_.ruleId -eq 'cleanroom-shared-edge' -and $_.scopeId -eq $hpA1Pseudo })[0]
    $edgeRule.outcome | Should -Be 'blocked'
  }

  It 'omits isolationEdges when a snapshot has a single isolated host pool and subscription' {
    $dir = Join-Path $TestDrive 'isolated-pkg'
    $pkg = Join-Path $dir 'avd-current-state-20261227T093000'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName         = 'avd-current-state-20261227T093000'
      GeneratedUtc        = '2026-12-27T09:30:00Z'
      TenantId            = $script:tenant
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso_A'; SubscriptionId = $script:subAId; Status = 'Collected' })
    }
    $hpA1 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-a1"
    $vmA1 = "/subscriptions/$($script:subAId)/resourceGroups/rg-contoso-a/providers/Microsoft.Compute/virtualMachines/avdhost-a1"
    $null = New-BaseSubPackage -PkgDir $pkg -SubName 'Contoso_A' -SubId $script:subAId `
      -HostPools @(@{ Name = 'hp-contoso-a1'; Location = 'eastus2'; HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10; Id = $hpA1 }) `
      -SessionHosts @(@{ HostPool = 'hp-contoso-a1'; Name = 'hp-contoso-a1/avdhost-a1.contoso.com'; ResourceId = $vmA1; Status = 'Available'; AllowNewSession = $true; Sessions = 0 }) `
      -VirtualMachines @(@{ Name = 'avdhost-a1'; Location = 'eastus2'; VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; Id = $vmA1 })

    $res = Invoke-TestFacts -PackageDir $dir -KeyPath $script:edgeKey -OutDir (Join-Path $TestDrive 'out-isolated')
    $res.Data.PSObject.Properties.Name | Should -Not -Contain 'isolationEdges'
    Test-Json -Json $res.Text -SchemaFile $script:schema | Should -BeTrue
  }
}
