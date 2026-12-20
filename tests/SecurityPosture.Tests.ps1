BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
}

Describe 'Export-AvdSecurityPosture.ps1 (C34 from C11)' {
    It 'evaluates a compliant C11 facts bundle as c11-facts with 6 pass and 0 fail' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans = @{ VirtualMachines = 'Standard' }
                    policy        = @{ assignments = 6; doNotEnforce = 0 }
                    hostPools     = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 4; trustedLaunch = 4; encryptionAtHost = 4; edrMissing = 0 }
                        }
                    )
                }
            )
        }

        $report = & $scriptPath -Facts $c11
        $report.schema | Should -Be 'avd-security-posture/v1'
        $report.mode | Should -Be 'c11-facts'
        $report.summary.total | Should -Be 6
        $report.summary.pass | Should -Be 6
        $report.summary.fail | Should -Be 0
        $report.summary.unknown | Should -Be 0
    }

    It 'scores missing C11 telemetry as unknown and failing controls as fail' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans = @{ VirtualMachines = 'Free' }
                    policy        = @{ assignments = 0; doNotEnforce = 0 }
                    hostPools     = @(
                        @{
                            redirection  = @{ drives = 'on'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 1; encryptionAtHost = $null; edrMissing = 1 }
                        }
                    )
                }
            )
        }

        $report = & $scriptPath -Facts $c11
        $report.summary.total | Should -Be 6
        $report.summary.fail | Should -Be 5
        $report.summary.unknown | Should -Be 1
    }

    It 'evaluates near-zero SIEM C11 telemetry, validates against security-posture schema, and catches failures' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/security-posture.schema.json'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans   = @{ VirtualMachines = 'Standard' }
                    policy          = @{ assignments = 6; doNotEnforce = 0 }
                    storageAccounts = @(
                        @{ id = 'st-00000001'; isColdLake = $true; sharedKeyAccess = $false; trustedServicesBypass = $true; selfTargetingDiagnostics = $false; hasLockedImmutability = $false },
                        @{ id = 'st-fslogix'; isColdLake = $false; sharedKeyAccess = $true; selfTargetingDiagnostics = $false }
                    )
                    logAnalytics    = @{
                        dailyQuotaGb                 = 0.05
                        uncappedWorkspaces           = 0
                        quotaQueryStatus             = 'ok'
                        quotaSaturatedEvents         = 0
                        billingAccountHeadroomStatus = 'ok'
                        sentinelEnabled              = $false
                        defenderPortalLinked         = $null
                        sentinelDataLakeAttached     = $null
                    }
                    monitoring      = @{ activityLogAlerts = 4 }
                    hostPools       = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 2; encryptionAtHost = 2; edrMissing = 0 }
                        }
                    )
                }
            )
        }

        $passReport = & $scriptPath -Facts $c11
        $passJson = $passReport | ConvertTo-Json -Depth 6
        Test-Json -Json $passJson -SchemaFile $schemaPath | Should -BeTrue
        $passReport.summary.total | Should -Be 10
        $passReport.summary.pass | Should -Be 10
        $passReport.nearZeroSiem.dailyQuotaGb | Should -Be 0.05
        $passReport.nearZeroSiem.uncappedWorkspaces | Should -Be 0
        $passReport.nearZeroSiem.quotaQueryStatus | Should -Be 'ok'
        $passReport.nearZeroSiem.quotaSaturatedDetected | Should -BeFalse
        $passReport.nearZeroSiem.lakeSelfLoggingDetected | Should -BeFalse
        $passReport.nearZeroSiem.defenderPortalLinked | Should -BeNullOrEmpty

        $c11.subscriptions[0].logAnalytics.quotaQueryStatus = 'failed'
        $c11.subscriptions[0].logAnalytics.quotaSaturatedEvents = $null
        $c11.subscriptions[0].logAnalytics.uncappedWorkspaces = 1
        $c11.subscriptions[0].logAnalytics.dailyQuotaGb = $null
        $c11.subscriptions[0].logAnalytics.billingAccountHeadroomStatus = 'exceeded'
        $c11.subscriptions[0].storageAccounts[0].selfTargetingDiagnostics = $true
        $failReport = & $scriptPath -Facts $c11
        $failJson = $failReport | ConvertTo-Json -Depth 6
        Test-Json -Json $failJson -SchemaFile $schemaPath | Should -BeTrue
        $failReport.summary.fail | Should -Be 3
        $failReport.summary.unknown | Should -Be 1
        $failReport.nearZeroSiem.quotaSaturatedDetected | Should -BeNullOrEmpty
        $failReport.nearZeroSiem.lakeSelfLoggingDetected | Should -BeTrue
    }

    It 'evaluates all 6 AOF defensible-architecture C34 checks, enforces totalHosts > 0, and validates pinned schema' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/security-posture.schema.json'
        $c11 = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    defenderPlans = @{ VirtualMachines = 'Standard' }
                    policy        = @{ assignments = 6; doNotEnforce = 0 }
                    network       = @{
                        sessionHostEgressRestricted = $true
                        sessionHostEastWestDenied   = $true
                    }
                    keyVaults     = @{ canaryCount = 1 }
                    monitoring    = @{
                        preauthorizedContainmentEnabled = $true
                        overQuotaAlertConfigured        = $true
                    }
                    hostPools     = @(
                        @{
                            redirection  = @{ drives = 'off'; clipboard = 'off'; usb = 'off' }
                            sessionHosts = @{ total = 2; trustedLaunch = 2; encryptionAtHost = 2; edrMissing = 0; managedIdentityBroadRbac = 0 }
                        }
                    )
                }
            )
        }

        $passReport = & $scriptPath -Facts $c11
        $passJson = $passReport | ConvertTo-Json -Depth 6
        Test-Json -Json $passJson -SchemaFile $schemaPath | Should -BeTrue
        $passReport.summary.total | Should -Be 12
        $passReport.summary.pass | Should -Be 12
        $passReport.summary.fail | Should -Be 0

        # Failing/warn/unknown paths including zero-host guard on sec-host-mi-least-privilege
        $c11.subscriptions[0].network.sessionHostEgressRestricted = $false
        $c11.subscriptions[0].network.sessionHostEastWestDenied = $false
        $c11.subscriptions[0].keyVaults.canaryCount = 0
        $c11.subscriptions[0].monitoring.preauthorizedContainmentEnabled = $false
        $c11.subscriptions[0].monitoring.overQuotaAlertConfigured = $false
        $c11.subscriptions[0].hostPools[0].sessionHosts.total = 0
        $c11.subscriptions[0].hostPools[0].sessionHosts.managedIdentityBroadRbac = 0

        $mixedReport = & $scriptPath -Facts $c11
        $mixedJson = $mixedReport | ConvertTo-Json -Depth 6
        Test-Json -Json $mixedJson -SchemaFile $schemaPath | Should -BeTrue
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-host-egress-default-deny' }).status | Should -Be 'fail'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-host-east-west-isolation' }).status | Should -Be 'fail'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-host-mi-least-privilege' }).status | Should -Be 'unknown'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-canary-deception' }).status | Should -Be 'warn'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-preauthorized-containment' }).status | Should -Be 'warn'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-siem-overquota-paging' }).status | Should -Be 'warn'
    }

    It 'passes sec-canary-deception on canaryHostPoolCount or ghostTrapCount when keyVaults.canaryCount is 0' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $hpFacts = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    keyVaults  = @{ canaryCount = 0 }
                    monitoring = @{ canaryHostPoolCount = 1 }
                    hostPools  = @()
                }
            )
        }
        $hpReport = & $scriptPath -Facts $hpFacts
        ($hpReport.checks | Where-Object { $_.id -eq 'sec-canary-deception' }).status | Should -Be 'pass'

        $gtFacts = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    keyVaults  = @{ canaryCount = 0 }
                    monitoring = @{ ghostTrapCount = 1 }
                    hostPools  = @()
                }
            )
        }
        $gtReport = & $scriptPath -Facts $gtFacts
        ($gtReport.checks | Where-Object { $_.id -eq 'sec-canary-deception' }).status | Should -Be 'pass'
    }

    It 'defines Test-IsCanaryResource metadata-only guard for Key Vaults and AVD Host Pools in avd_current_state_collector.ps1' {
        $collectorText = Get-Content -Path (Join-Path $repoRoot 'avd_current_state_collector.ps1') -Raw
        $collectorText | Should -Match 'function Test-IsCanaryResource'
        $collectorText | Should -Match 'avd-security-canary'
        $collectorText | Should -Match '\$canaryHostPoolCount\s*=\s*@\(\$hostPools\s*\|\s*Where-Object\s*\{\s*Test-IsCanaryResource\s*\$_\s*\}\)\.Count'
    }
}
