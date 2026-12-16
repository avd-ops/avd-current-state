#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Synthetic offline tests for Phase 0 AVD Insights diagnostics KQL pack (#135, #137).

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:exporter = Join-Path $script:root 'Export-AvdInsightsUsage.ps1'
    Import-Module (Join-Path $script:root 'lib/AvdInsightsDiagnostics.psm1') -Force
}

Describe 'Phase 0 KQL Pack Structure & Safety (#135, #137)' {
    It 'generates exactly 3 consolidated queries with no deprecated $batch, parameters, or invented 14s/26s defaults' {
        $q = Get-AvdInsightsDiagnosticQuerySet -LookbackDays 7
        $q.Keys.Count | Should -Be 3
        $all = ($q.Values -join "`n")

        $all | Should -Not -Match '\$batch'
        $all | Should -Not -Match 'declare\s+query_parameters'
        $all | Should -Not -Match 'search\s+\*'
        $all | Should -Not -Match 'union\s+\*'
        $all | Should -Not -Match 'LoadProfile|LogonCompleted'
        $all | Should -Not -Match '14000\.0|26000\.0'

        $q.TimeToConnectAndCoverage | Should -Match "ShellReady"
        $q.TimeToConnectAndCoverage | Should -Match "RdpShellAppExecuted"
        $q.TimeToConnectAndCoverage | Should -Match "_LogOperation"
        $q.AttributionAndClustering | Should -Match "WVDConnectionNetworkData"
        $q.AttributionAndClustering | Should -Match "WVDConnectionGraphicsDataPreview"
        $q.IngestionCostAudit | Should -Match "_IsBillable == true"
        $q.IngestionCostAudit | Should -Match "_BilledSize"
    }

    It 'removes broken KQL literals from Export-AvdInsightsUsage.ps1' {
        $raw = Get-Content -LiteralPath $script:exporter -Raw
        $raw | Should -Not -Match 'LoadProfile|LogonCompleted'
        $raw | Should -Not -Match '14000\.0|26000\.0'
        $raw | Should -Not -Match 'percentile\(EstRoundTripTimeInMs,\s*95\)\s+by\s+_ResourceId'
    }

    It 'validates CorrelationId GUIDs and base64-encodes filter inputs to defeat KQL injection' {
        $validGuid = '11111111-2222-4333-8444-555555555555'
        Test-AvdKqlFilterValue -Value $validGuid -Kind 'CorrelationId' | Should -BeTrue
        { Test-AvdKqlFilterValue -Value ('-' * 36) -Kind 'CorrelationId' } | Should -Throw
        { Test-AvdKqlFilterValue -Value "' | union *" -Kind 'Identifier' } | Should -Throw
        { Test-AvdKqlFilterValue -Value "user`n| search *" -Kind 'Identifier' } | Should -Throw
        { Test-AvdKqlFilterValue -Value ('a' * 257) -Kind 'Identifier' } | Should -Throw

        $q = Get-AvdInsightsDiagnosticQuerySet -LookbackDays 7 `
            -HostPoolResourceId '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-01' `
            -UserName 'user1+test@contoso.com' `
            -CorrelationId $validGuid
        $q.TimeToConnectAndCoverage | Should -Match "base64_decode_tostring\('"
        $q.TimeToConnectAndCoverage | Should -Not -Match 'user1\+test@contoso\.com'
        $q.TimeToConnectAndCoverage | Should -Match $validGuid
    }

    It 'warns when host Perf estimate exceeds 80% of dailyQuotaGb and marks null caps unknown' {
        $unknown = Test-AvdInsightsPerfQuotaHeadroom -HostCount 1
        $unknown.status | Should -Be 'unknown'

        $exceeds = Test-AvdInsightsPerfQuotaHeadroom -HostCount 1 -DailyQuotaGb 0.05 -MeasuredWvdGbPerDay 0.001
        $exceeds.exceeds80PctCap | Should -BeTrue
        $exceeds.status | Should -Be 'exceeds-cap'

        $ok = Test-AvdInsightsPerfQuotaHeadroom -HostCount 1 -DailyQuotaGb 1.0 -MeasuredWvdGbPerDay 0.005
        $ok.exceeds80PctCap | Should -BeFalse
        $ok.status | Should -Be 'within-cap'
    }
}

Describe 'Phase 0 Deterministic Attribution & Coverage Analyzer (#137)' {
    BeforeAll {
        $script:refUtc = [datetime]::Parse('2026-12-16T12:00:00Z').ToUniversalTime()
        $script:poolId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-01'
    }

    It 'treats Connected without Completed as active session (never failed) and flags >15m Started without Connected as connect_not_established' {
        $c1 = 'aaaaaaaa-1111-4222-8333-000000000001'
        $c2 = 'aaaaaaaa-1111-4222-8333-000000000002'
        $conns = @(
            [pscustomobject]@{ CorrelationId = $c1; State = 'Started'; TimeGenerated = '2026-12-16T08:00:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u1@contoso.com' }
            [pscustomobject]@{ CorrelationId = $c1; State = 'Connected'; TimeGenerated = '2026-12-16T08:00:10Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u1@contoso.com' }
            [pscustomobject]@{ CorrelationId = $c2; State = 'Started'; TimeGenerated = '2026-12-16T11:30:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u2@contoso.com' }
        )
        $res = Resolve-AvdInsightsAttribution -Connections $conns -ReferenceUtc $script:refUtc
        $s1 = $res.sessions | Where-Object { $_.correlationId -eq $c1 }
        $s2 = $res.sessions | Where-Object { $_.correlationId -eq $c2 }
        $s1.sessionStatus | Should -Be 'active'
        $s1.primaryAttribution | Should -Be 'unattributed'
        $s2.sessionStatus | Should -Be 'connect_not_established'
        $res.baseline.status | Should -Be 'insufficient_baseline'
    }

    It 'classifies ControlPlaneOrService (ServiceError true/false), NetworkBound before HostBound in Mode A, HostBound Mode B, and ClientBound' {
        $cSvc = 'bbbbbbbb-1111-4222-8333-000000000001'
        $cNetHostOverlap = 'bbbbbbbb-1111-4222-8333-000000000002'
        $cHostModeA = 'bbbbbbbb-1111-4222-8333-000000000003'
        $cClient = 'bbbbbbbb-1111-4222-8333-000000000004'
        $cAssumption = 'bbbbbbbb-1111-4222-8333-000000000005'

        $conns = @(
            [pscustomobject]@{ CorrelationId = $cSvc; State = 'Started'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u1@contoso.com' }
            [pscustomobject]@{ CorrelationId = $cNetHostOverlap; State = 'Connected'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u2@contoso.com'; TransportType = 'TURN' }
            [pscustomobject]@{ CorrelationId = $cHostModeA; State = 'Connected'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-02.contoso.com'; UserName = 'u3@contoso.com'; TransportType = 'Shortpath' }
            [pscustomobject]@{ CorrelationId = $cClient; State = 'Connected'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-03.contoso.com'; UserName = 'u4@contoso.com' }
            [pscustomobject]@{ CorrelationId = $cAssumption; State = 'Connected'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-04.contoso.com'; UserName = 'u5@contoso.com' }
        )
        $errs = @(
            [pscustomobject]@{ CorrelationId = $cSvc; CodeSymbolic = 'ConnectionFailedClientDisconnect'; ServiceError = $true }
        )
        $net = @(
            [pscustomobject]@{ CorrelationId = $cNetHostOverlap; EstRoundTripTimeInMs = 240; EstAvailableBandwidthKBps = 900 }
            [pscustomobject]@{ CorrelationId = $cAssumption; EstRoundTripTimeInMs = 40; EstAvailableBandwidthKBps = 1200 }
        )
        $gfx = @(
            [pscustomobject]@{ CorrelationId = $cNetHostOverlap; NetworkSkippedFramesPercentage = 15; ServerSkippedFramesPercentage = 12; EndToEndDelayInMs = 260 }
            [pscustomobject]@{ CorrelationId = $cHostModeA; ServerSkippedFramesPercentage = 14; EndToEndDelayInMs = 200 }
            [pscustomobject]@{ CorrelationId = $cClient; ClientSkippedFramesPercentage = 16; EndToEndDelayInMs = 210; DecodingTimeOnClientInMs = 100; RenderingTimeOnClientInMs = 50 }
        )

        $res = Resolve-AvdInsightsAttribution -Connections $conns -Errors $errs -NetworkData $net -GraphicsData $gfx -ShortpathExpected $true -ReferenceUtc $script:refUtc
        ($res.sessions | Where-Object { $_.correlationId -eq $cSvc }).primaryAttribution | Should -Be 'ControlPlaneOrService'
        ($res.sessions | Where-Object { $_.correlationId -eq $cSvc }).serviceError | Should -BeTrue
        ($res.sessions | Where-Object { $_.correlationId -eq $cNetHostOverlap }).primaryAttribution | Should -Be 'NetworkBound'
        ($res.sessions | Where-Object { $_.correlationId -eq $cHostModeA }).primaryAttribution | Should -Be 'HostBound'
        ($res.sessions | Where-Object { $_.correlationId -eq $cClient }).primaryAttribution | Should -Be 'ClientBound'
        ($res.sessions | Where-Object { $_.correlationId -eq $cAssumption }).primaryAttribution | Should -Be 'unattributed'
        ($res.sessions | Where-Object { $_.correlationId -eq $cAssumption }).secondaryFactors | Should -Contain 'assumption:EstAvailableBandwidthKBps(1200<1500)'
        $res.incidents.Count | Should -BeGreaterOrEqual 4
    }

    It 'classifies HostBound in Mode B when Perf User Input Delay >= 500 ms and host is pressured' {
        $cModeB = 'cccccccc-1111-4222-8333-000000000001'
        $conns = @(
            [pscustomobject]@{ CorrelationId = $cModeB; State = 'Started'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-busy.contoso.com'; UserName = 'u1@contoso.com' }
            [pscustomobject]@{ CorrelationId = $cModeB; State = 'Connected'; TimeGenerated = '2026-12-16T11:50:05Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-busy.contoso.com'; UserName = 'u1@contoso.com' }
        )
        $cps = @(
            [pscustomobject]@{ CorrelationId = $cModeB; Name = 'ShellReady'; TimeGenerated = '2026-12-16T11:50:12Z' }
        )
        $perf = @(
            [pscustomobject]@{ Computer = 'sh-busy.contoso.com'; ObjectName = 'User Input Delay per Session'; CounterName = 'Max Input Delay'; CounterValue = 720 }
            [pscustomobject]@{ Computer = 'sh-busy.contoso.com'; ObjectName = 'Processor Information'; CounterName = '% Processor Time'; CounterValue = 92 }
        )

        $res = Resolve-AvdInsightsAttribution -Connections $conns -Checkpoints $cps -Perf $perf `
            -LogOperation @{ readable = $false } -ControlPlaneFacts @{ graphicsDiagnosticsEnabled = $true } -ReferenceUtc $script:refUtc
        $s = $res.sessions[0]
        $s.primaryAttribution | Should -Be 'HostBound'
        $s.timeToConnectMs | Should -Be 12000
        $res.telemetryCoverage.amaHostPerf | Should -Be 'ok'
        $res.telemetryCoverage.quotaState | Should -Be 'unknown'
        $res.telemetryCoverage.graphicsPreview | Should -Be 'no_degraded_events_observed'
    }

    It 'marks graphicsPreview disabled_unverified when 0 rows without C11 proof and flags over_quota' {
        $c1 = 'dddddddd-1111-4222-8333-000000000001'
        $conns = @(
            [pscustomobject]@{ CorrelationId = $c1; State = 'Completed'; TimeGenerated = '2026-12-16T11:50:00Z'; _ResourceId = $script:poolId; SessionHostName = 'sh-01.contoso.com'; UserName = 'u1@contoso.com' }
        )
        $res = Resolve-AvdInsightsAttribution -Connections $conns -LogOperation @{ readable = $true; overQuota = $true; events = 2 } -ReferenceUtc $script:refUtc
        $res.telemetryCoverage.graphicsPreview | Should -Be 'disabled_unverified'
        $res.telemetryCoverage.quotaState | Should -Be 'over_quota'
        $res.telemetryCoverage.wvdDiagnostics | Should -Be 'over_quota'
    }
}
