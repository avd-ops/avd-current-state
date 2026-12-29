#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for Contract C27 (avd-measured-usage/v1) Tier 2 AVD Insights measured-usage exporter (Export-AvdInsightsUsage.ps1).

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:exporter = Join-Path $script:root 'Export-AvdInsightsUsage.ps1'
    $script:schema = Join-Path $script:root 'contracts/measured-usage.schema.json'
    $script:helpDoc = Join-Path $script:root 'docs/reference/Export-AvdInsightsUsage.md'
    $script:workloadFixtures = Join-Path $script:root 'tests/portal/fixtures/workload-conformance-transcripts.json'
    Import-Module (Join-Path $script:root 'lib/AvdBenchmark.psm1') -Force
    Import-Module (Join-Path $script:root 'lib/AvdPseudonym.psm1') -Force

    function New-Wave1MeasuredUsageSchemaFile {
        param([Parameter(Mandatory)][string]$Path)
        $baseObj = (Get-Content -LiteralPath $script:schema -Raw) | ConvertFrom-Json
        $baseObj.properties | Add-Member -NotePropertyName 'hasSuppressedSmallCohorts' -NotePropertyValue ([ordered]@{ type = 'boolean' }) -Force
        $gateProps = $baseObj.properties.measurementGate.properties
        $gateProps | Add-Member -NotePropertyName 'n' -NotePropertyValue ([ordered]@{ type = 'integer'; minimum = 0 }) -Force
        $gateProps | Add-Member -NotePropertyName 'quantileMethod' -NotePropertyValue ([ordered]@{ enum = @('linear-r7-inclusive', 'exact-hf7', 'nearest-rank', 'kql-tdigest') }) -Force
        $gateProps | Add-Member -NotePropertyName 'windowDays' -NotePropertyValue ([ordered]@{ type = 'integer'; minimum = 1; maximum = 365 }) -Force
        $gateProps | Add-Member -NotePropertyName 'windowStartUtc' -NotePropertyValue ([ordered]@{ '$ref' = '#/$defs/utc' }) -Force
        $gateProps | Add-Member -NotePropertyName 'windowEndUtc' -NotePropertyValue ([ordered]@{ '$ref' = '#/$defs/utc' }) -Force
        $pctProps = $baseObj.'$defs'.percentiles.properties
        $pctProps | Add-Member -NotePropertyName 'n' -NotePropertyValue ([ordered]@{ type = 'integer'; minimum = 1 }) -Force
        $pctProps | Add-Member -NotePropertyName 'quantileMethod' -NotePropertyValue ([ordered]@{ enum = @('linear-r7-inclusive', 'exact-hf7', 'nearest-rank', 'kql-tdigest') }) -Force
        $json = $baseObj | ConvertTo-Json -Depth 12
        [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding $false))
    }

    function New-PoolConnectionRows {
        param(
            [string]$PoolId,
            [string]$HostName,
            [string]$UserPrefix,
            [int]$Count,
            [int]$Hour = 14,
            [string]$Day = '2026-12-20'
        )
        @(1..$Count | ForEach-Object {
            [pscustomobject]@{
                TimeGenerated   = ('{0}T{1:d2}:{2:d2}:00Z' -f $Day, $Hour, ($_ % 60))
                CorrelationId   = ('{0:d8}-1111-4222-8333-{1:d12}' -f ($Hour * 100 + $_), $_)
                State           = 'Connected'
                SessionHostName = $HostName
                UserName        = ("{0}{1}@contoso.com" -f $UserPrefix, $_)
                _ResourceId     = $PoolId
                TimeToConnectMs = (10000 + ($_ * 500))
            }
        })
    }
}

Describe 'Contract C27 Tier 2 Measured-Usage Exporter (Export-AvdInsightsUsage.ps1)' {
    It 'exports a schema-valid avd-measured-usage/v1 JSON document in SyntheticMode with deterministic ReferenceUtc and memoryPerUserGiB.p99' {
        $outFile = Join-Path $TestDrive 'measured-usage-synthetic.json'
        $ref = [datetime]::Parse('2026-12-28T00:00:00Z').ToUniversalTime()
        $written = & $script:exporter -OutputPath $outFile -EstateId 'est-3fa2c1d0' -SourcePoolId 'hp-89ab12cd' -LookbackDays 21 -ReferenceUtc $ref -SyntheticMode
        $written | Should -Be $outFile
        $written | Should -Exist

        $raw = Get-Content -LiteralPath $outFile -Raw
        if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
            $errs = $null
            Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
        }

        $doc = $raw | ConvertFrom-Json
        $doc.schema | Should -Be 'avd-measured-usage/v1'
        $doc.tier | Should -Be 'tier-2-insights'
        $doc.estate | Should -Be 'est-3fa2c1d0'
        $raw | Should -Match '"generatedUtc":\s*"2026-12-28T00:00:00Z"'
        $doc.measurementGate.windowStart | Should -Be '2026-12-07'
        $doc.measurementGate.windowEnd | Should -Be '2026-12-28'
        $doc.measurementGate.daysObserved | Should -Be 21
        $doc.measurementGate.passed | Should -BeTrue
        $doc.groups.Count | Should -Be 1
        $doc.groups[0].id | Should -Be 'grp-01'
        $doc.groups[0].sourcePoolId | Should -Be 'hp-89ab12cd'
        $doc.groups[0].userCount | Should -BeGreaterOrEqual 10
        $doc.groups[0].hourlyConcurrency.Count | Should -Be 24
        $doc.groups[0].memoryPerUserGiB.p99 | Should -BeGreaterThan $doc.groups[0].memoryPerUserGiB.p95
        $doc.hasSuppressedSmallCohorts | Should -BeFalse
    }

    It 'fails closed in non-synthetic mode when no telemetry is provided rather than inventing userCount = 150' {
        { & $script:exporter -EstateId 'est-3fa2c1d0' -SourcePoolId 'hp-89ab12cd' } | Should -Throw '*non-synthetic mode*'
    }

    It 'derives linear-r7-inclusive percentiles and concurrency from collected Insights telemetry and strips all tenant/host/user identifiers' {
        $inDir = Join-Path $TestDrive 'pkg-insights'
        New-Item -ItemType Directory -Path $inDir -Force | Out-Null

        @{
            TenantId         = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
            Identity         = 'admin@contoso.com'
            SubscriptionName = 'Contoso Prod'
            SubscriptionId   = '11111111-2222-4333-8444-555555555555'
        } | ConvertTo-Json | Set-Content (Join-Path $inDir 'manifest.json')

        $conns = @(1..15 | ForEach-Object {
            [pscustomobject]@{
                TimeGenerated       = ('2026-10-28T14:{0:d2}:00Z' -f $_)
                CorrelationId       = ('{0:d8}-1111-4222-8333-{0:d12}' -f $_)
                State               = 'Connected'
                SessionHostName     = 'sh-contoso-01.contoso.com'
                UserName            = ("user{0}@contoso.com" -f $_)
                ClientSideIPAddress = ('10.20.30.{0}' -f $_)
                TimeToConnectMs     = (12000 + ($_ * 200))
            }
        })
        $net = @(1..15 | ForEach-Object {
            [pscustomobject]@{
                TimeGenerated        = ('2026-10-28T14:{0:d2}:00Z' -f $_)
                CorrelationId        = ('{0:d8}-1111-4222-8333-{0:d12}' -f $_)
                SessionHostName      = 'sh-contoso-01.contoso.com'
                EstRoundTripTimeInMs = (24.0 + $_)
            }
        })
        $perf = @(1..15 | ForEach-Object {
            @(
                [pscustomobject]@{
                    TimeGenerated = ('2026-10-28T14:{0:d2}:00Z' -f $_)
                    Computer      = 'sh-contoso-01.contoso.com'
                    ObjectName    = 'LogicalDisk'
                    CounterName   = 'Disk Reads/sec'
                    InstanceName  = 'C:'
                    CounterValue  = (14.0 + $_)
                },
                [pscustomobject]@{
                    TimeGenerated = ('2026-10-28T14:{0:d2}:00Z' -f $_)
                    Computer      = 'sh-contoso-01.contoso.com'
                    ObjectName    = 'Memory'
                    CounterName   = 'MemoryPerSessionMiB'
                    InstanceName  = '_Total'
                    CounterValue  = (1024.0 * $_)
                }
            )
        })

        $conns | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $inDir 'WVDConnections.json')
        $net   | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $inDir 'WVDConnectionNetworkData.json')
        $perf  | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $inDir 'Perf.json')

        $outFile = Join-Path $TestDrive 'measured-usage-from-pkg.json'
        & $script:exporter -InputPath $inDir -OutputPath $outFile -EstateId 'est-0a1b2c3d' -SourcePoolId 'hp-2b3c4d5e' | Out-Null

        $raw = Get-Content -LiteralPath $outFile -Raw
        if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
            $errs = $null
            Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
        }

        $doc = $raw | ConvertFrom-Json
        $doc.groups[0].userCount | Should -Be 15
        $doc.groups[0].peakConcurrency | Should -Be 15
        $doc.groups[0].hourlyConcurrency[14] | Should -Be 1.0
        # R-7 linear-r7-inclusive on 25..39 (n=15): p50 idx=7 -> 32.0; p95 pos=0.95*14=13.3 -> 38 + 0.3*(39-38) = 38.3
        $doc.groups[0].rttMsByRegion.eastus2.p50 | Should -Be 32.0
        $doc.groups[0].rttMsByRegion.eastus2.p95 | Should -Be 38.3
        # R-7 on 1..15 GiB: p50=8.0, p95=14.3, p99 pos=0.99*14=13.86 -> 14.86
        $doc.groups[0].memoryPerUserGiB.p50 | Should -Be 8.0
        $doc.groups[0].memoryPerUserGiB.p95 | Should -Be 14.3
        $doc.groups[0].memoryPerUserGiB.p99 | Should -Be 14.86
        $raw | Should -Not -Match 'contoso'
        $raw | Should -Not -Match '10\.20\.30\.'
        $raw | Should -Not -Match '11111111-2222-4333-8444-555555555555'
        $raw | Should -Not -Match 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
    }

    It 'infers gpuRequired = true when VmSizes includes an NV-family GPU SKU' {
        $outFile = Join-Path $TestDrive 'measured-usage-gpu.json'
        & $script:exporter -SyntheticMode -OutputPath $outFile -EstateId 'est-0a1b2c3d' -SourcePoolId 'hp-2b3c4d5e' -VmSizes @('Standard_NV6ads_A10_v5') | Out-Null

        $raw = Get-Content -LiteralPath $outFile -Raw
        if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
            $errs = $null
            Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
        }

        $doc = $raw | ConvertFrom-Json
        $doc.groups[0].gpuRequired | Should -BeTrue
    }

    It 'computes logon duration from WVDCheckpoints ShellReady when TimeToConnectMs is absent rather than 14s/26s constants' {
        $inDir = Join-Path $TestDrive 'pkg-checkpoints'
        New-Item -ItemType Directory -Path $inDir -Force | Out-Null
        $conns = @(1..12 | ForEach-Object {
            @(
                [pscustomobject]@{ TimeGenerated = ('2026-10-28T14:{0:d2}:00Z' -f $_); CorrelationId = ('{0:d8}-2222-4333-8444-{0:d12}' -f $_); State = 'Started'; SessionHostName = 'sh-01.contoso.com'; UserName = ("u{0}@contoso.com" -f $_) }
                [pscustomobject]@{ TimeGenerated = ('2026-10-28T14:{0:d2}:05Z' -f $_); CorrelationId = ('{0:d8}-2222-4333-8444-{0:d12}' -f $_); State = 'Connected'; SessionHostName = 'sh-01.contoso.com'; UserName = ("u{0}@contoso.com" -f $_) }
            )
        })
        $cps = @(1..12 | ForEach-Object {
            [pscustomobject]@{ TimeGenerated = ('2026-10-28T14:{0:d2}:08Z' -f $_); CorrelationId = ('{0:d8}-2222-4333-8444-{0:d12}' -f $_); Name = 'ShellReady' }
        })
        $conns | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $inDir 'WVDConnections.json')
        $cps   | ConvertTo-Json -Depth 4 | Set-Content (Join-Path $inDir 'WVDCheckpoints.json')

        $outFile = Join-Path $TestDrive 'measured-usage-cp.json'
        & $script:exporter -InputPath $inDir -OutputPath $outFile -EstateId 'est-0a1b2c3d' -SourcePoolId 'hp-2b3c4d5e' | Out-Null
        $doc = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $doc.groups[0].logonDurationSeconds.p50 | Should -Be 8.0
        $doc.groups[0].logonDurationSeconds.p95 | Should -Be 8.0
    }

    It 'enforces k >= 10 privacy floor and complementary suppression, and fails closed when 0 groups survive' {
        $poolA = '/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-small'
        $poolB = '/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-medium'
        $poolC = '/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-large'

        # Single <10 group -> fails closed
        $onlySmall = New-PoolConnectionRows -PoolId $poolA -HostName 'sh-a.contoso.com' -UserPrefix 'small' -Count 8
        { & $script:exporter -Connections $onlySmall -PassThru } | Should -Throw '*k >= 10*'

        # 1 small (<10) + 1 large (>=10) -> complementary suppression removes the single surviving group -> fails closed
        $compRows = @(New-PoolConnectionRows -PoolId $poolA -HostName 'sh-a.contoso.com' -UserPrefix 'small' -Count 6) +
                    @(New-PoolConnectionRows -PoolId $poolB -HostName 'sh-b.contoso.com' -UserPrefix 'med' -Count 12)
        { & $script:exporter -Connections $compRows -PassThru } | Should -Throw '*complementary suppression*'

        # 1 small (<10) + 2 large (>=10) -> 2 cohorts survive, Wave 1 schema emits boolean hasSuppressedSmallCohorts = true
        $wave1Schema = Join-Path $TestDrive 'measured-usage-wave1.schema.json'
        New-Wave1MeasuredUsageSchemaFile -Path $wave1Schema

        $threePools = @(New-PoolConnectionRows -PoolId $poolA -HostName 'sh-a.contoso.com' -UserPrefix 'small' -Count 5) +
                      @(New-PoolConnectionRows -PoolId $poolB -HostName 'sh-b.contoso.com' -UserPrefix 'med' -Count 12) +
                      @(New-PoolConnectionRows -PoolId $poolC -HostName 'sh-c.contoso.com' -UserPrefix 'large' -Count 15)
        $outFile = Join-Path $TestDrive 'measured-usage-wave1-supp.json'
        $doc = & $script:exporter -Connections $threePools -SchemaPath $wave1Schema -OutputPath $outFile -PassThru -ReferenceUtc ([datetime]::Parse('2026-12-28T00:00:00Z').ToUniversalTime())
        $doc.groups.Count | Should -Be 2
        $doc.hasSuppressedSmallCohorts | Should -BeTrue
        $doc.measurementGate.quantileMethod | Should -Be 'linear-r7-inclusive'
        $doc.measurementGate.windowDays | Should -Be 21
        $doc.measurementGate.windowStartUtc | Should -Be '2026-12-07T00:00:00Z'
        $doc.measurementGate.windowEndUtc | Should -Be '2026-12-28T00:00:00Z'
        $doc.groups[0].logonDurationSeconds.quantileMethod | Should -Be 'linear-r7-inclusive'
        $doc.groups[0].logonDurationSeconds.n | Should -BeGreaterOrEqual 12

        $raw = Get-Content -LiteralPath $outFile -Raw
        $raw | Should -Not -Match 'suppressedCount|suppressedCohortCount|hp-small|hp-medium|hp-large'
        if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
            $errs = $null
            Test-Json -Json $raw -SchemaFile $wave1Schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
        }
    }

    It 'executes bounded Analytics-only queries via -KqlInvoker, hashes sourcePoolId via -KeyPath, and flags _LogOperation over-quota' {
        $keyPath = Join-Path $TestDrive 'estate.key'
        $null = Resolve-AvdcsEstateKey -KeyPath $keyPath -NewKey

        $wave1Schema = Join-Path $TestDrive 'measured-usage-wave1-kql.schema.json'
        New-Wave1MeasuredUsageSchemaFile -Path $wave1Schema

        $wsId = '22222222-3333-4444-8555-666666666666'
        $poolId = '/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-prod/providers/Microsoft.DesktopVirtualization/hostPools/hp-kql-prod'
        $expectedPoolHash = Get-AvdcsPseudonym -Kind 'hp' -Value $poolId.ToLowerInvariant() -Key (Resolve-AvdcsEstateKey -KeyPath $keyPath).Key

        $capturedQueries = New-Object 'System.Collections.Generic.List[string]'
        $invoker = {
            param($laBase, $workspaceGuid, $kqlQuery)
            $null = $laBase
            $null = $workspaceGuid
            $capturedQueries.Add($kqlQuery)
            if ($kqlQuery -match '^WVDConnections\b') {
                $rows = @(1..12 | ForEach-Object {
                    , @('2026-12-27T14:00:00Z', ('{0:d8}-aaaa-4bbb-8ccc-{0:d12}' -f $_), 'Connected', 'sh-prod-01.contoso.com', ("user{0}@contoso.com" -f $_), 'Shortpath', $true, (9000 + $_ * 100), $poolId)
                })
                return @{
                    StatusCode = 200
                    Content = (@{ tables = @(@{ columns = @(@{name='TimeGenerated'},@{name='CorrelationId'},@{name='State'},@{name='SessionHostName'},@{name='UserName'},@{name='TransportType'},@{name='UdpUse'},@{name='TimeToConnectMs'},@{name='_ResourceId'}); rows = $rows }) } | ConvertTo-Json -Depth 8 -Compress)
                }
            }
            if ($kqlQuery -match '^WVDConnectionNetworkData\b') {
                $rows = @(1..12 | ForEach-Object {
                    , @('2026-12-27T14:00:00Z', ('{0:d8}-aaaa-4bbb-8ccc-{0:d12}' -f $_), (20.0 + $_), 50000)
                })
                return @{
                    StatusCode = 200
                    Content = (@{ tables = @(@{ columns = @(@{name='TimeGenerated'},@{name='CorrelationId'},@{name='EstRoundTripTimeInMs'},@{name='EstAvailableBandwidthKBps'}); rows = $rows }) } | ConvertTo-Json -Depth 8 -Compress)
                }
            }
            if ($kqlQuery -match '^_LogOperation\b') {
                return @{
                    StatusCode = 200
                    Content = (@{ tables = @(@{ columns = @(@{name='QuotaEventCount'}); rows = @(, @(2)) }) } | ConvertTo-Json -Depth 6 -Compress)
                }
            }
            return @{ StatusCode = 200; Content = '{"tables":[{"columns":[],"rows":[]}]}' }
        }.GetNewClosure()

        $outFile = Join-Path $TestDrive 'measured-usage-kql.json'
        $doc = & $script:exporter -WorkspaceId $wsId -KqlInvoker $invoker -MaxRows 1200 -LookbackDays 14 -KeyPath $keyPath -SchemaPath $wave1Schema -OutputPath $outFile -PassThru -ReferenceUtc ([datetime]::Parse('2026-12-28T00:00:00Z').ToUniversalTime())

        $capturedQueries.Count | Should -Be 6
        foreach ($q in $capturedQueries) {
            $q | Should -Match 'ago\(14d\)'
            $q | Should -Match '\|\s*take\s+1200\b'
        }
        $doc.groups[0].sourcePoolId | Should -Be $expectedPoolHash
        $doc.measurementGate.passed | Should -BeFalse
        $doc.measurementGate.windowDays | Should -Be 14
        $raw = Get-Content -LiteralPath $outFile -Raw
        $raw | Should -Not -Match 'hp-kql-prod|sh-prod-01|contoso|22222222-3333-4444-8555-666666666666'
    }

    It 'does not trigger false-positive Find-AvdBenchmarkLeak collisions on hp-<8hex> pseudonyms when pool names or usernames match short hex substrings' {
        $poolNames = @('hp-alpha', 'hp-b', 'hp-01', 'hp-a', 'hp-c', 'hp-d', 'hp-e', 'hp-f')
        $multiConns = New-Object 'System.Collections.Generic.List[object]'
        foreach ($pn in $poolNames) {
            $poolResId = "/subscriptions/11111111-2222-4333-8444-555555555555/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/$pn"
            $rows = New-PoolConnectionRows -PoolId $poolResId -HostName "sh-$pn.contoso.com" -UserPrefix "u$pn" -Count 10
            foreach ($r in $rows) { $multiConns.Add($r) }
            $multiConns.Add([pscustomobject]@{
                TimeGenerated   = '2026-12-20T14:30:00Z'
                CorrelationId   = ('99990000-1111-4222-8333-{0:d12}' -f $multiConns.Count)
                State           = 'Connected'
                SessionHostName = "sh-$pn.contoso.com"
                UserName        = 'ada@contoso.com'
                _ResourceId     = $poolResId
                TimeToConnectMs = 11000
            })
            $multiConns.Add([pscustomobject]@{
                TimeGenerated   = '2026-12-20T14:31:00Z'
                CorrelationId   = ('99990001-1111-4222-8333-{0:d12}' -f $multiConns.Count)
                State           = 'Connected'
                SessionHostName = "sh-$pn.contoso.com"
                UserName        = '123@contoso.com'
                _ResourceId     = $poolResId
                TimeToConnectMs = 11500
            })
        }
        $outFile = Join-Path $TestDrive 'measured-usage-hex-collision.json'
        $doc = & $script:exporter -Connections $multiConns.ToArray() -OutputPath $outFile -PassThru -ReferenceUtc ([datetime]::Parse('2026-12-28T00:00:00Z').ToUniversalTime())
        $doc.groups.Count | Should -Be $poolNames.Count
        foreach ($g in $doc.groups) {
            $g.sourcePoolId | Should -Match '^hp-[0-9a-f]{8}$'
        }
    }

    It 'matches every linear-r7-inclusive vector in workload-conformance-transcripts.json percentileVectors' {
        $fixtures = Get-Content -LiteralPath $script:workloadFixtures -Raw | ConvertFrom-Json
        $fixtures.percentileVectors.Count | Should -BeGreaterOrEqual 7
        foreach ($vec in $fixtures.percentileVectors) {
            $dist = Get-AvdUsageDistribution -Values $vec.values -IncludeP99 -IncludeMetadata -Decimals ([int]$vec.decimals)
            $dist | Should -Not -BeNullOrEmpty -Because $vec.name
            $dist.n | Should -Be ([int]$vec.expected.n) -Because $vec.name
            $dist.quantileMethod | Should -Be $vec.expected.quantileMethod -Because $vec.name
            $dist.p50 | Should -Be ([double]$vec.expected.p50) -Because $vec.name
            $dist.p95 | Should -Be ([double]$vec.expected.p95) -Because $vec.name
            $dist.p99 | Should -Be ([double]$vec.expected.p99) -Because $vec.name
        }
    }

    It 'maintains full comment-based help and docs/reference/Export-AvdInsightsUsage.md parameter parity' {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:exporter, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty

        $declared = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $help = Get-Help -Name $script:exporter -Full
        $helpParams = @($help.parameters.parameter | ForEach-Object { $_.name })
        $docMd = Get-Content -LiteralPath $script:helpDoc -Raw

        foreach ($p in $declared) {
            $helpParams | Should -Contain $p -Because "Get-Help missing .PARAMETER $p"
            $docMd | Should -Match ("``-$p``") -Because "docs/reference/Export-AvdInsightsUsage.md missing -$p"
        }
    }
}
