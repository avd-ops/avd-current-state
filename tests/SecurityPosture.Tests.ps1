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

    It 'evaluates DART 4582026 C34 checks (pass, fail, warn, unknown) and validates against pinned schema' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/security-posture.schema.json'

        # Existing facts without DART fields emit zero sec-dart-* checks.
        $baseReport = & $scriptPath -Facts @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(@{ hostPools = @() })
        }
        @($baseReport.checks | Where-Object { $_.id -like 'sec-dart-*' }).Count | Should -Be 0

        # Passing path
        $passReport = & $scriptPath -Facts @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools      = @()
                    keyVaults      = @{ tenantRootServicePrincipalRoles = 0 }
                    monitoring     = @{ automationAccounts = 2; automationLocalAuthEnabled = 0 }
                    network        = @{ bastionHosts = 0 }
                    recoveryVaults = @{ total = 1; immutableVaults = 1 }
                }
            )
        }
        $passJson = $passReport | ConvertTo-Json -Depth 6
        Test-Json -Json $passJson -SchemaFile $schemaPath | Should -BeTrue
        ($passReport.checks | Where-Object { $_.id -eq 'sec-dart-tenant-root-kv-sp' }).status | Should -Be 'pass'
        ($passReport.checks | Where-Object { $_.id -eq 'sec-dart-automation-local-auth' }).status | Should -Be 'pass'
        ($passReport.checks | Where-Object { $_.id -eq 'sec-dart-bastion-inventory' }).status | Should -Be 'pass'
        ($passReport.checks | Where-Object { $_.id -eq 'sec-dart-recovery-vault-immutability' }).status | Should -Be 'pass'
        $passReport.defensibleArchitecture.tenantRootKvSpClean | Should -BeTrue
        $passReport.defensibleArchitecture.automationLocalAuthClean | Should -BeTrue
        $passReport.defensibleArchitecture.tier0BackupImmutable | Should -BeTrue

        # Fail and warn paths
        $failReport = & $scriptPath -Facts @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools      = @()
                    keyVaults      = @{ tenantRootServicePrincipalRoles = 2 }
                    monitoring     = @{ automationAccounts = 1; automationLocalAuthEnabled = 1 }
                    network        = @{ bastionHosts = 1 }
                    recoveryVaults = @{ total = 2; immutableVaults = 1 }
                }
            )
        }
        $failJson = $failReport | ConvertTo-Json -Depth 6
        Test-Json -Json $failJson -SchemaFile $schemaPath | Should -BeTrue
        ($failReport.checks | Where-Object { $_.id -eq 'sec-dart-tenant-root-kv-sp' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-dart-automation-local-auth' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-dart-bastion-inventory' }).status | Should -Be 'warn'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-dart-recovery-vault-immutability' }).status | Should -Be 'fail'
        $failReport.defensibleArchitecture.tenantRootKvSpClean | Should -BeFalse
        $failReport.defensibleArchitecture.automationLocalAuthClean | Should -BeFalse
        $failReport.defensibleArchitecture.tier0BackupImmutable | Should -BeFalse

        # Warn on zero recovery vaults and unknown on omitted sibling fields
        $mixedReport = & $scriptPath -Facts @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools      = @()
                    recoveryVaults = @{ total = 0; immutableVaults = 0 }
                }
            )
        }
        $mixedJson = $mixedReport | ConvertTo-Json -Depth 6
        Test-Json -Json $mixedJson -SchemaFile $schemaPath | Should -BeTrue
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-dart-tenant-root-kv-sp' }).status | Should -Be 'unknown'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-dart-automation-local-auth' }).status | Should -Be 'unknown'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-dart-bastion-inventory' }).status | Should -Be 'unknown'
        ($mixedReport.checks | Where-Object { $_.id -eq 'sec-dart-recovery-vault-immutability' }).status | Should -Be 'warn'
        $mixedReport.defensibleArchitecture.tenantRootKvSpClean | Should -BeNullOrEmpty
        $mixedReport.defensibleArchitecture.automationLocalAuthClean | Should -BeNullOrEmpty
        $mixedReport.defensibleArchitecture.tier0BackupImmutable | Should -BeNullOrEmpty
    }

    It 'handles SIEM telemetry with zero storage accounts without StrictMode Count errors' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/security-posture.schema.json'
        $report = & $scriptPath -Facts @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools       = @()
                    storageAccounts = @()
                    logAnalytics    = @{ dailyQuotaGb = 0.25; quotaQueryStatus = 'ok' }
                    monitoring      = @{ activityLogAlerts = 3; ghostTrapCount = 1 }
                }
            )
        }
        $json = $report | ConvertTo-Json -Depth 6
        Test-Json -Json $json -SchemaFile $schemaPath | Should -BeTrue
        ($report.checks | Where-Object { $_.id -eq 'sec-siem-cold-lake-isolation' }).status | Should -Be 'unknown'
        ($report.checks | Where-Object { $_.id -eq 'sec-canary-deception' }).status | Should -Be 'pass'
    }

    It 'omits Plane B Staff AI checks by default and evaluates pass, fail, warn, and unknown when opted in' {
        $scriptPath = Join-Path $repoRoot 'Export-AvdSecurityPosture.ps1'
        $schemaPath = Join-Path $repoRoot 'contracts/security-posture.schema.json'

        # Default invocation emits zero sec-staff-ai-* checks
        $baseFacts = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(@{ hostPools = @() })
        }
        $baseReport = & $scriptPath -Facts $baseFacts
        @($baseReport.checks | Where-Object { $_.id -like 'sec-staff-ai-*' }).Count | Should -Be 0

        # Opt-in with no Graph signal and no redirection emits 5 unknown checks (never false-pass)
        $unknownReport = & $scriptPath -Facts $baseFacts -IncludeStaffAiPosture
        $unknownJson = $unknownReport | ConvertTo-Json -Depth 6
        Test-Json -Json $unknownJson -SchemaFile $schemaPath | Should -BeTrue
        $unknownAi = @($unknownReport.checks | Where-Object { $_.id -like 'sec-staff-ai-*' })
        $unknownAi.Count | Should -Be 5
        @($unknownAi | Where-Object { $_.status -ne 'unknown' }).Count | Should -Be 0

        # Full compliant Plane B posture emits 5 pass checks
        $compliantFacts = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools = @(
                        @{
                            redirection = @{ drives = 'off'; usb = 'off'; comPorts = 'off'; printers = 'off'; clipboard = 'on' }
                        }
                    )
                }
            )
        }
        $compliantGraph = @{
            directionalClipboardServerToClientDisabled = $true
            screenCaptureProtectionEnabled             = $true
            edgeBrowserSigninForced                    = $true
            edgeRestrictSigninPatternSet               = $true
            edgeDnsOverHttpsOff                        = $true
            edgeExtensionBlocklistAll                  = $true
            edgeConsumerAiUrlBlocklistSet              = $true
            trv2PolicyConfigured                       = $true
            trv2ConsumerMsaBlocked                     = $true
            purviewCopilotDlpEnabled                   = $true
            purviewEdgeInlineDlpEnabled                = $true
        }
        $passReport = & $scriptPath -Facts $compliantFacts -IncludeStaffAiPosture -StaffAiGraphPosture $compliantGraph
        $passJson = $passReport | ConvertTo-Json -Depth 6
        Test-Json -Json $passJson -SchemaFile $schemaPath | Should -BeTrue
        $passAi = @($passReport.checks | Where-Object { $_.id -like 'sec-staff-ai-*' })
        $passAi.Count | Should -Be 5
        @($passAi | Where-Object { $_.status -ne 'pass' }).Count | Should -Be 0

        # Fail branches (printers on, SCP false, Edge signin false, TRv2 not configured)
        $failFacts = @{
            schema        = 'avd-current-state-facts/v1'
            subscriptions = @(
                @{
                    hostPools = @(
                        @{
                            redirection = @{ drives = 'off'; usb = 'off'; comPorts = 'off'; printers = 'on'; clipboard = 'off' }
                        }
                    )
                }
            )
        }
        $failGraph = @{
            screenCaptureProtectionEnabled = $false
            edgeBrowserSigninForced        = $false
            edgeRestrictSigninPatternSet   = $true
            trv2PolicyConfigured           = $false
            purviewCopilotDlpEnabled       = $true
            purviewEdgeInlineDlpEnabled    = $false
        }
        $failReport = & $scriptPath -Facts $failFacts -StaffAiGraphPosture $failGraph
        $failJson = $failReport | ConvertTo-Json -Depth 6
        Test-Json -Json $failJson -SchemaFile $schemaPath | Should -BeTrue
        ($failReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-rdp-exfil-lockdown' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-screen-capture-protection' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-edge-work-profile-lock' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-tenant-restrictions-v2' }).status | Should -Be 'fail'
        ($failReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-purview-copilot-dlp' }).status | Should -Be 'warn'

        # Warn branches (bidirectional clipboard, partial Edge, TRv2 MSA unconfirmed)
        $warnGraph = @{
            directionalClipboardServerToClientDisabled = $false
            edgeBrowserSigninForced                    = $true
            edgeRestrictSigninPatternSet               = $true
            edgeDnsOverHttpsOff                        = $false
            trv2PolicyConfigured                       = $true
            trv2ConsumerMsaBlocked                     = $false
        }
        $warnReport = & $scriptPath -Facts $compliantFacts -IncludeStaffAiPosture -StaffAiGraphPosture $warnGraph
        $warnJson = $warnReport | ConvertTo-Json -Depth 6
        Test-Json -Json $warnJson -SchemaFile $schemaPath | Should -BeTrue
        ($warnReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-rdp-exfil-lockdown' }).status | Should -Be 'warn'
        ($warnReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-edge-work-profile-lock' }).status | Should -Be 'warn'
        ($warnReport.checks | Where-Object { $_.id -eq 'sec-staff-ai-tenant-restrictions-v2' }).status | Should -Be 'warn'
    }
}
