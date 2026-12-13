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
                        @{ id = 'st-00000001'; sharedKeyAccess = $false; trustedServicesBypass = $true; selfTargetingDiagnostics = $false; hasLockedImmutability = $false }
                    )
                    logAnalytics    = @{
                        dailyQuotaGb                 = 0.05
                        quotaSaturatedEvents         = 0
                        billingAccountHeadroomStatus = 'ok'
                        sentinelEnabled              = $false
                        defenderPortalLinked         = $false
                        sentinelDataLakeAttached     = $false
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
        $passReport.summary.total | Should -Be 9
        $passReport.summary.pass | Should -Be 9
        $passReport.nearZeroSiem.dailyQuotaGb | Should -Be 0.05
        $passReport.nearZeroSiem.quotaSaturatedDetected | Should -BeFalse
        $passReport.nearZeroSiem.lakeSelfLoggingDetected | Should -BeFalse

        $c11.subscriptions[0].logAnalytics.quotaSaturatedEvents = 3
        $c11.subscriptions[0].logAnalytics.billingAccountHeadroomStatus = 'exceeded'
        $c11.subscriptions[0].storageAccounts[0].selfTargetingDiagnostics = $true
        $failReport = & $scriptPath -Facts $c11
        $failReport.summary.fail | Should -Be 3
        $failReport.nearZeroSiem.quotaSaturatedDetected | Should -BeTrue
        $failReport.nearZeroSiem.lakeSelfLoggingDetected | Should -BeTrue
    }
}
