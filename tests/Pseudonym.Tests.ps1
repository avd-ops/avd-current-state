#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline unit & C11 parity tests for lib/AvdPseudonym.psm1 and avd_current_state_facts.ps1.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:pseudonymModule = Join-Path $script:root 'lib/AvdPseudonym.psm1'
  Import-Module $script:pseudonymModule -Force -ErrorAction Stop

  $script:expectedKinds = @(
    'est', 'mg', 'sub', 'rg', 'vnet', 'snet', 'nic', 'vm', 'vmss', 'pe',
    'peer', 'gw', 'conn', 'lgw', 'er', 'vwan', 'vhub', 'fw', 'lb', 'agw',
    'nsg', 'rt', 'pip', 'nat', 'bastion', 'dnsr', 'aks', 'hp', 'ag', 'ws',
    'sh', 'sp', 'st', 'anf', 'kv', 'la', 'res'
  )

  $script:expectedReservedSubnets = @(
    'GatewaySubnet',
    'AzureFirewallSubnet',
    'AzureFirewallManagementSubnet',
    'AzureBastionSubnet',
    'RouteServerSubnet',
    'AzureNetAppFiles',
    'ApplicationGatewaySubnet'
  )

  $script:fixedKey = [byte[]](1..32)

  function Get-ReferenceHmacPseudonym {
    param([string]$Kind, [string]$Value, [byte[]]$Key)
    $hmac = New-Object System.Security.Cryptography.HMACSHA256 (, $Key)
    try {
      $hash = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("$Kind|$($Value.Trim().ToLowerInvariant())"))
    } finally {
      $hmac.Dispose()
    }
    return "$Kind-" + (-join ($hash[0..3] | ForEach-Object { $_.ToString('x2') }))
  }

  function Write-PseudonymTestJson {
    param([string]$Path, [object]$Data)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    ConvertTo-Json -InputObject $Data -Depth 8 | Set-Content -LiteralPath $Path -Encoding UTF8
  }
}

Describe 'Get-AvdcsPseudonymKinds and Get-AvdcsReservedSubnetNames' {
  It 'exposes all 37 pseudonym kinds (36 spec kinds + hp)' {
    $kinds = Get-AvdcsPseudonymKinds
    $kinds.Count | Should -Be 37
    $kinds | Should -Be $script:expectedKinds
  }

  It 'exposes exact Azure reserved subnet names preserved in redacted diagrams' {
    $subnets = Get-AvdcsReservedSubnetNames
    $subnets.Count | Should -Be 7
    $subnets | Should -Be $script:expectedReservedSubnets
  }
}

Describe 'Get-AvdcsPseudonym' {
  It 'computes deterministic <Kind>-<8hex> pseudonyms matching reference HMAC-SHA256 for all 37 kinds' -ForEach @(
    @{ Kind = 'est' }, @{ Kind = 'mg' }, @{ Kind = 'sub' }, @{ Kind = 'rg' },
    @{ Kind = 'vnet' }, @{ Kind = 'snet' }, @{ Kind = 'nic' }, @{ Kind = 'vm' },
    @{ Kind = 'vmss' }, @{ Kind = 'pe' }, @{ Kind = 'peer' }, @{ Kind = 'gw' },
    @{ Kind = 'conn' }, @{ Kind = 'lgw' }, @{ Kind = 'er' }, @{ Kind = 'vwan' },
    @{ Kind = 'vhub' }, @{ Kind = 'fw' }, @{ Kind = 'lb' }, @{ Kind = 'agw' },
    @{ Kind = 'nsg' }, @{ Kind = 'rt' }, @{ Kind = 'pip' }, @{ Kind = 'nat' },
    @{ Kind = 'bastion' }, @{ Kind = 'dnsr' }, @{ Kind = 'aks' }, @{ Kind = 'hp' },
    @{ Kind = 'ag' }, @{ Kind = 'ws' }, @{ Kind = 'sh' }, @{ Kind = 'sp' },
    @{ Kind = 'st' }, @{ Kind = 'anf' }, @{ Kind = 'kv' }, @{ Kind = 'la' },
    @{ Kind = 'res' }
  ) {
    $sample = "/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-contoso/providers/Test/$Kind-01"
    $actual = Get-AvdcsPseudonym -Kind $Kind -Value $sample -Key $script:fixedKey
    $expected = Get-ReferenceHmacPseudonym -Kind $Kind -Value $sample -Key $script:fixedKey
    $actual | Should -Match "^$Kind-[0-9a-f]{8}$"
    $actual | Should -BeExactly $expected

    $padded = Get-AvdcsPseudonym -Kind $Kind -Value ("  " + $sample.ToUpperInvariant() + "  ") -Key $script:fixedKey
    $padded | Should -BeExactly $actual
  }

  It 'returns null for null, empty, or whitespace values' {
    Get-AvdcsPseudonym -Kind 'est' -Value $null -Key $script:fixedKey | Should -BeNullOrEmpty
    Get-AvdcsPseudonym -Kind 'sub' -Value '' -Key $script:fixedKey | Should -BeNullOrEmpty
    Get-AvdcsPseudonym -Kind 'hp' -Value "   `t  " -Key $script:fixedKey | Should -BeNullOrEmpty
  }

  It 'fails closed on unknown or wrong-case kinds' {
    { Get-AvdcsPseudonym -Kind 'unknown' -Value 'abc' -Key $script:fixedKey } | Should -Throw '*Unknown pseudonym kind*'
    { Get-AvdcsPseudonym -Kind 'EST' -Value 'abc' -Key $script:fixedKey } | Should -Throw '*Unknown pseudonym kind*'
    { Get-AvdcsPseudonym -Kind 'custom' -Value 'abc' -Key $script:fixedKey } | Should -Throw '*Unknown pseudonym kind*'
  }

  It 'fails closed on null or short keys (< 32 bytes)' {
    { Get-AvdcsPseudonym -Kind 'est' -Value 'abc' -Key $null } | Should -Throw '*at least 32 bytes*'
    { Get-AvdcsPseudonym -Kind 'est' -Value 'abc' -Key ([byte[]](1..31)) } | Should -Throw '*at least 32 bytes*'
  }
}

Describe 'C11 byte-identical parity with avd_current_state_facts.ps1' {
  It 'produces identical est, sub, hp, and st pseudonyms in avd-current-state-facts JSON' {
    $pkgDir = Join-Path $TestDrive 'parity-pkg/avd-current-state-20261201T090000'
    $tenantId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
    $subId = '11111111-2222-4333-8444-555555555555'
    $hpId = "/subscriptions/$subId/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-parity"
    $stId = "/subscriptions/$subId/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosoparity"

    Write-PseudonymTestJson "$pkgDir/manifest.json" @{
      PackageName         = 'avd-current-state-20261201T090000'
      GeneratedUtc        = '2026-12-01T09:00:00Z'
      TenantId            = $tenantId
      Identity            = 'admin@contoso.com'
      SubscriptionDetails = @(@{
          SubscriptionName = 'Contoso Parity'
          SubscriptionId   = $subId
          Status           = 'Collected'
        })
    }
    $subDir = Join-Path $pkgDir 'Contoso_Parity'
    Write-PseudonymTestJson "$subDir/avd-host-pools.json" @(@{
        Name            = 'hp-contoso-parity'
        ResourceGroupName = 'rg-contoso-avd'
        Location        = 'eastus2'
        HostPoolType    = 'Pooled'
        LoadBalancerType = 'BreadthFirst'
        PreferredAppGroupType = 'Desktop'
        MaxSessionLimit = 8
        Id              = $hpId
      })
    Write-PseudonymTestJson "$subDir/storage-accounts.json" @(@{
        StorageAccountName = 'stcontosoparity'
        Location           = 'eastus2'
        Kind               = 'FileStorage'
        SkuName            = 'Premium_LRS'
        Id                 = $stId
      })

    $keyPath = Join-Path $TestDrive 'parity-keys/estate.key'
    $outDir = Join-Path $TestDrive 'parity-out'
    $outFile = & $script:facts -PackagePath $pkgDir -KeyPath $keyPath -NewKey -OutputPath $outDir 6>$null
    $snap = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
    $keyBytes = [Convert]::FromBase64String(([System.IO.File]::ReadAllText($keyPath)).Trim())

    $snap.estate | Should -BeExactly (Get-AvdcsPseudonym -Kind 'est' -Value $tenantId -Key $keyBytes)
    $snap.subscriptions[0].id | Should -BeExactly (Get-AvdcsPseudonym -Kind 'sub' -Value $subId -Key $keyBytes)
    $snap.subscriptions[0].hostPools[0].id | Should -BeExactly (Get-AvdcsPseudonym -Kind 'hp' -Value $hpId -Key $keyBytes)
    $snap.subscriptions[0].storageAccounts[0].id | Should -BeExactly (Get-AvdcsPseudonym -Kind 'st' -Value $stId -Key $keyBytes)
  }
}

Describe 'Resolve-AvdcsEstateKey security and fail-closed checks' {
  It 'fails closed on missing key without -NewKey' {
    $missing = Join-Path $TestDrive 'does-not-exist.key'
    { Resolve-AvdcsEstateKey -KeyPath $missing } | Should -Throw '*Key file not found*'
  }

  It 'creates a new 32-byte key with -NewKey and refuses to overwrite an existing key' {
    $keyPath = Join-Path $TestDrive 'new-keys/estate.key'
    $created = Resolve-AvdcsEstateKey -KeyPath $keyPath -NewKey
    $created.Source | Should -Be 'created'
    $created.Key.Length | Should -Be 32
    Test-Path -LiteralPath $keyPath -PathType Leaf | Should -BeTrue

    $beforeText = [System.IO.File]::ReadAllText($keyPath)
    { Resolve-AvdcsEstateKey -KeyPath $keyPath -NewKey } | Should -Throw '*already exists*'
    [System.IO.File]::ReadAllText($keyPath) | Should -BeExactly $beforeText

    $loaded = Resolve-AvdcsEstateKey -KeyPath $keyPath
    $loaded.Source | Should -Be 'file'
    [Convert]::ToBase64String($loaded.Key) | Should -BeExactly ([Convert]::ToBase64String($created.Key))
  }

  It 'fails closed on short keys (< 32 bytes)' {
    $shortPath = Join-Path $TestDrive 'short.key'
    [System.IO.File]::WriteAllText($shortPath, [Convert]::ToBase64String([byte[]](1..31)))
    { Resolve-AvdcsEstateKey -KeyPath $shortPath } | Should -Throw '*shorter than 32 bytes*'
  }

  It 'fails closed on empty or oversized (> 4096 bytes) key files' {
    $emptyPath = Join-Path $TestDrive 'empty.key'
    [System.IO.File]::WriteAllBytes($emptyPath, [byte[]]@())
    { Resolve-AvdcsEstateKey -KeyPath $emptyPath } | Should -Throw '*outside allowed range*'

    $bigPath = Join-Path $TestDrive 'oversized.key'
    $oversized = ('A' * 4097)
    [System.IO.File]::WriteAllText($bigPath, $oversized)
    { Resolve-AvdcsEstateKey -KeyPath $bigPath } | Should -Throw '*outside allowed range*'
  }

  It 'fails closed on symlink or reparse key path and parent reparse chains' {
    $realDir = Join-Path $TestDrive 'reparse-real'
    New-Item -ItemType Directory -Force -Path $realDir | Out-Null
    $realKey = Join-Path $realDir 'estate.key'
    $null = Resolve-AvdcsEstateKey -KeyPath $realKey -NewKey

    $linkDir = Join-Path $TestDrive 'reparse-link-dir'
    $linkType = if ($env:OS -eq 'Windows_NT') { 'Junction' } else { 'SymbolicLink' }
    New-Item -ItemType $linkType -Path $linkDir -Target $realDir | Out-Null
    $viaLinkDir = Join-Path $linkDir 'estate.key'
    { Resolve-AvdcsEstateKey -KeyPath $viaLinkDir } | Should -Throw '*reparse point or symlink*'
    { Resolve-AvdcsEstateKey -KeyPath (Join-Path $linkDir 'brand-new.key') -NewKey } | Should -Throw '*reparse point or symlink*'
  }

  It 'generates unique 32-byte keys under -Ephemeral and rejects conflicting flags' {
    $e1 = Resolve-AvdcsEstateKey -Ephemeral
    $e2 = Resolve-AvdcsEstateKey -Ephemeral
    $e1.Source | Should -Be 'ephemeral'
    $e2.Source | Should -Be 'ephemeral'
    $e1.Key.Length | Should -Be 32
    $e2.Key.Length | Should -Be 32
    [Convert]::ToBase64String($e1.Key) | Should -Not -Be ([Convert]::ToBase64String($e2.Key))

    { Resolve-AvdcsEstateKey -Ephemeral -KeyPath (Join-Path $TestDrive 'x.key') } | Should -Throw '*cannot be combined*'
    { Resolve-AvdcsEstateKey -Ephemeral -NewKey } | Should -Throw '*cannot be combined*'
    { Resolve-AvdcsEstateKey } | Should -Throw '*Either -KeyPath or -Ephemeral*'
  }
}
