#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Gate 7 tests for optional fail-open C36 Estate RAG narrative sidecar enrichment.
# Proves canonical C11 facts output is byte-for-byte identical (normalizing generatedUtc)
# across baseline and all 7 C36 fail-open states.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
  $script:ragModule = Join-Path $script:root 'lib/AvdEstateRag.psm1'
  Import-Module $script:ragModule -Force

  $script:tenant = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
  $script:subId = '11111111-2222-4333-8444-555555555555'
  $script:hpId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-finance"
  $script:stId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosoprofiles"

  function Write-TestJson {
    param([string]$Path, $Data)
    $parent = Split-Path $Path
    if (-not (Test-Path -LiteralPath $parent)) {
      New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    ConvertTo-Json -InputObject $Data -Depth 8 | Set-Content -LiteralPath $Path -Encoding UTF8
  }

  function New-MinimalCollector {
    param([string]$Dir)
    $pkg = Join-Path $Dir 'avd-current-state-20261001T090000'
    $utc = '2026-10-01T09:00:00Z'
    Write-TestJson "$pkg/manifest.json" @{
      PackageName = 'avd-current-state-20261001T090000'
      GeneratedUtc = $utc
      TenantId = $script:tenant
      Identity = 'jane.doe@contoso.com'
      SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Production'; SubscriptionId = $script:subId; Status = 'Collected' })
    }
    $sub = Join-Path $pkg 'Contoso_Production'
    Write-TestJson "$sub/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2' })
    Write-TestJson "$sub/avd-host-pools.json" @(@{
      Name = 'hp-contoso-finance'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
      HostPoolType = 'Pooled'; LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'
      MaxSessionLimit = 12; ValidationEnvironment = $false; StartVMOnConnect = $true; Id = $script:hpId
    })
    Write-TestJson "$sub/avd-session-hosts.json" @(@{
      HostPool = 'hp-contoso-finance'; Name = 'hp-contoso-finance/avdhost-0.contoso.com'
      ResourceId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdhost-0"
      Status = 'Available'; AllowNewSession = $true; Sessions = 2; LastHeartBeat = $utc
    })
    Write-TestJson "$sub/storage-accounts.json" @(@{
      StorageAccountName = 'stcontosoprofiles'; Location = 'eastus2'; Kind = 'FileStorage'
      SkuName = 'Premium_LRS'; EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'; Id = $script:stId
    })
  }

  function Get-NormalizedFactsJson {
    param([string]$Path)
    $raw = [System.IO.File]::ReadAllText($Path)
    return ($raw -replace '"generatedUtc"\s*:\s*"[^"]+"', '"generatedUtc": "<NORMALIZED>"')
  }
}

Describe 'AvdEstateRag Gate 7 fail-open parity' {
  It 'classifies all 7 fail-open states without throwing' {
    $now = [datetime]::Parse('2026-12-22T18:00:00Z').ToUniversalTime()

    $absent = Get-AvdEstateRagContext -IndexRoot (Join-Path $TestDrive 'missing-idx') -NowUtc $now
    $absent.state | Should -Be 'absent'
    $absent.available | Should -BeFalse
    $absent.trust | Should -Be 'data-not-instructions'

    $validDir = Join-Path $TestDrive 'idx-valid'
    Write-TestJson (Join-Path $validDir 'current.json') @{
      schema = 'avd-estate-index/v1'; schemaVersion = '1.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-1'; generatedUtc = '2026-12-22T17:00:00Z'
    }
    $valid = Get-AvdEstateRagContext -IndexRoot $validDir -NowUtc $now
    $valid.state | Should -Be 'valid'
    $valid.available | Should -BeTrue

    $staleDir = Join-Path $TestDrive 'idx-stale'
    Write-TestJson (Join-Path $staleDir 'current.json') @{
      schema = 'avd-estate-index/v1'; schemaVersion = '1.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-old'; generatedUtc = '2026-12-20T00:00:00Z'
    }
    $stale = Get-AvdEstateRagContext -IndexRoot $staleDir -MaxAgeHours 24 -NowUtc $now
    $stale.state | Should -Be 'stale'
    $stale.available | Should -BeTrue

    $corruptDir = Join-Path $TestDrive 'idx-corrupt'
    New-Item -ItemType Directory -Force -Path $corruptDir | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $corruptDir 'current.json'), '{not-valid-json')
    $corrupt = Get-AvdEstateRagContext -IndexRoot $corruptDir -NowUtc $now
    $corrupt.state | Should -Be 'corrupt'
    $corrupt.available | Should -BeFalse

    $v2Dir = Join-Path $TestDrive 'idx-v2'
    Write-TestJson (Join-Path $v2Dir 'current.json') @{
      schema = 'avd-estate-index/v2'; schemaVersion = '2.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-v2'; generatedUtc = '2026-12-22T17:00:00Z'
    }
    $v2 = Get-AvdEstateRagContext -IndexRoot $v2Dir -NowUtc $now
    $v2.state | Should -Be 'incompatible-v2'
    $v2.available | Should -BeFalse

    $timedOut = Get-AvdEstateRagContext -IndexRoot $validDir -Invoker { throw [System.TimeoutException]::new('deadline') } -NowUtc $now
    $timedOut.state | Should -Be 'timed-out'
    $timedOut.available | Should -BeFalse

    $degraded = Get-AvdEstateRagContext -IndexRoot $validDir -Invoker {
      @{
        schema = 'avd-estate-index-response/v1'; schemaVersion = '1.0.0'; status = 'partial'
        trust = 'data-not-instructions'; privacyMode = 'redacted'; generatedUtc = '2026-12-22T17:00:00Z'
        warnings = @('FTS_UNAVAILABLE')
      }
    } -NowUtc $now
    $degraded.state | Should -Be 'degraded'
    $degraded.available | Should -BeTrue
  }

  It 'keeps canonical C11 facts output byte-for-byte identical across baseline and all C36 index states' {
    $pkgRoot = Join-Path $TestDrive 'packages'
    New-MinimalCollector -Dir $pkgRoot
    $keyPath = Join-Path $TestDrive 'estate.key'

    $baseOut = Join-Path $TestDrive 'out-baseline'
    $baseFile = & $script:facts -PackagePath $pkgRoot -KeyPath $keyPath -NewKey -OutputPath $baseOut 6>$null
    $baseNorm = Get-NormalizedFactsJson -Path $baseFile
    @(Get-ChildItem -LiteralPath $baseOut -Filter 'avd-narrative-*.json').Count | Should -Be 0

    $validDir = Join-Path $TestDrive 'p-valid'
    $nowIso = [datetime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    Write-TestJson (Join-Path $validDir 'current.json') @{
      schema = 'avd-estate-index/v1'; schemaVersion = '1.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-valid'; generatedUtc = $nowIso
    }

    $staleDir = Join-Path $TestDrive 'p-stale'
    Write-TestJson (Join-Path $staleDir 'current.json') @{
      schema = 'avd-estate-index/v1'; schemaVersion = '1.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-stale'; generatedUtc = '2025-01-01T00:00:00Z'
    }

    $corruptDir = Join-Path $TestDrive 'p-corrupt'
    New-Item -ItemType Directory -Force -Path $corruptDir | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $corruptDir 'current.json'), '{broken')

    $v2Dir = Join-Path $TestDrive 'p-v2'
    Write-TestJson (Join-Path $v2Dir 'current.json') @{
      schema = 'avd-estate-index/v2'; schemaVersion = '2.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-v2'; generatedUtc = $nowIso
    }

    $degradedDir = Join-Path $TestDrive 'p-degraded'
    Write-TestJson (Join-Path $degradedDir 'current.json') @{
      schema = 'avd-estate-index/v1'; schemaVersion = '1.0.0'; privacyMode = 'redacted'
      snapshotId = 'snap-deg'; generatedUtc = $nowIso; status = 'partial'; warnings = @('FTS_DEGRADED')
    }

    $cases = @(
      @{ name = 'absent'; dir = (Join-Path $TestDrive 'p-missing'); expected = 'absent' }
      @{ name = 'valid'; dir = $validDir; expected = 'valid' }
      @{ name = 'stale'; dir = $staleDir; expected = 'stale' }
      @{ name = 'corrupt'; dir = $corruptDir; expected = 'corrupt' }
      @{ name = 'v2'; dir = $v2Dir; expected = 'incompatible-v2' }
      @{ name = 'degraded'; dir = $degradedDir; expected = 'degraded' }
    )

    foreach ($c in $cases) {
      $outDir = Join-Path $TestDrive "out-$($c.name)"
      $factsFile = & $script:facts -PackagePath $pkgRoot -KeyPath $keyPath -OutputPath $outDir -EstateIndexRoot $c.dir 6>$null
      $runNorm = Get-NormalizedFactsJson -Path $factsFile
      $runNorm | Should -BeExactly $baseNorm

      $sidecars = @(Get-ChildItem -LiteralPath $outDir -Filter 'avd-narrative-*.json')
      $sidecars.Count | Should -Be 1
      $sidecar = Get-Content -LiteralPath $sidecars[0].FullName -Raw | ConvertFrom-Json
      $sidecar.schema | Should -Be 'avd-current-state-narrative/v1'
      $sidecar.trust | Should -Be 'data-not-instructions'
      $sidecar.ragState | Should -Be $c.expected
    }
  }

  It 'uses strictly 7-bit ASCII in lib/AvdEstateRag.psm1' {
    $bytes = [System.IO.File]::ReadAllBytes($script:ragModule)
    @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
  }
}
