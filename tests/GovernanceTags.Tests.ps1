#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline Pester v5 tests for ADR 0067 Phase 3 presence-only C37 CAF governance tag evaluation
# (lib/AvdGovernanceTags.psm1, avd_current_state_facts.ps1 -CafBindingPath, and AvdAssess.psm1
# asm-required-tags-present). All fixtures are synthetic and public-safe.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
    Import-Module (Join-Path $script:root 'lib/AvdGovernanceTags.psm1') -Force
    Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

    $script:m5aSchema = 'C:\antigravity\avd-assess-c11-gov\contracts\schemas\current-state-facts.schema.json'
    $script:m5aMethod = 'C:\antigravity\avd-assess-c11-gov\method.json'
    $script:m5aRegister = 'C:\antigravity\avd-assess-c11-gov\contracts\fact-register.json'

    $script:tenantId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
    $script:subId = '11111111-2222-4333-8444-555555555555'

    function Write-GovTestJson {
        param([string]$Path, $Data)
        $dir = Split-Path -Parent $Path
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        ConvertTo-Json -InputObject $Data -Depth 12 | Set-Content -LiteralPath $Path -Encoding utf8
    }

    function New-GovTestCollectorPackage {
        param(
            [string]$RootDir,
            [switch]$AllCompliant,
            [switch]$RgTaggedOnly
        )
        $stamp = '20261015T090000'
        $pkg = Join-Path $RootDir "avd-current-state-$stamp"
        $utc = '2026-10-15T09:00:00Z'
        Write-GovTestJson "$pkg/manifest.json" @{
            PackageName         = "avd-current-state-$stamp"
            GeneratedUtc        = $utc
            TenantId            = $script:tenantId
            Identity            = 'operator@contoso.com'
            SubscriptionDetails = @(@{ SubscriptionName = 'Contoso GovTest'; SubscriptionId = $script:subId; Status = 'Collected' })
        }
        $subDir = Join-Path $pkg 'Contoso_GovTest'
        $hpId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-contoso-gov"
        $vmId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/avdvm-0"
        $stId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosogov"
        $vnetId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.Network/virtualNetworks/vnet-contoso-gov"
        $kvId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.KeyVault/vaults/kv-contoso-gov"
        $lawId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd/providers/Microsoft.OperationalInsights/workspaces/law-contoso-gov"

        # Resource group carries all required tags to verify RG inheritance is NEVER counted.
        $rgTags = '{"CustomSecretTagKey":"SensitiveValue","CostCenter":"FinanceTeamSecret"}'
        Write-GovTestJson "$subDir/resource-groups.json" @(@{
            ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; Tags = $rgTags
        })

        $fullTagsJson = '{"CustomSecretTagKey":"SensitiveValue","costcenter":"FinanceTeamSecret"}'
        $fullTagsObj = @{ CustomSecretTagKey = 'SensitiveValue'; CostCenter = 'FinanceTeamSecret' }

        if ($AllCompliant) {
            $hpTags = $fullTagsJson
            $vmTags = '{"customsecrettagkey":"SensitiveValue","COSTCENTER":"FinanceTeamSecret"}'
            $stTags = $fullTagsJson
            $vnetTags = $fullTagsJson
            $kvTags = $fullTagsJson
            $lawTags = $fullTagsObj
        } elseif ($RgTaggedOnly) {
            # None of the 6 resources carry direct tags (only RG has them).
            $hpTags = '{}'
            $vmTags = '{}'
            $stTags = $null
            $vnetTags = '{}'
            $kvTags = '{}'
            $lawTags = @{}
        } else {
            # Mixed: 4 compliant (hp, vm via case-insensitive key, vnet via arm-resources, law via rebuild),
            # 2 non-compliant (st has whitespace value for CostCenter, kv is missing CustomSecretTagKey).
            $hpTags = $fullTagsJson
            $vmTags = '{"customsecrettagkey":"SensitiveValue","costcenter":"FinanceTeamSecret"}'
            $stTags = '{"CustomSecretTagKey":"SensitiveValue","CostCenter":"   "}'
            $vnetTags = $fullTagsJson
            $kvTags = '{"CostCenter":"FinanceTeamSecret"}'
            $lawTags = $fullTagsObj
        }

        Write-GovTestJson "$subDir/arm-resources.json" @(
            @{ Name = 'rg-contoso-avd'; ResourceGroupName = 'rg-contoso-avd'; ResourceType = 'microsoft.resources/subscriptions/resourcegroups'; Location = 'eastus2'; ResourceId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-avd"; Tags = $rgTags }
            @{ Name = 'vnet-contoso-gov'; ResourceGroupName = 'rg-contoso-avd'; ResourceType = 'microsoft.network/virtualnetworks'; Location = 'eastus2'; ResourceId = $vnetId; Tags = $vnetTags }
        )

        Write-GovTestJson "$subDir/avd-host-pools.json" @(@{
            Name = 'hp-contoso-gov'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'; HostPoolType = 'Pooled'
            LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10
            ValidationEnvironment = $false; StartVMOnConnect = $true; CustomRdpProperty = 'drivestoredirect:s:;'
            Tags = $hpTags; Id = $hpId
        })
        Write-GovTestJson "$subDir/avd-application-groups.json" @(@{
            Name = 'ag-contoso-gov'; ApplicationGroupType = 'Desktop'; HostPoolArmPath = $hpId; FriendlyName = 'Contoso Gov'
        })
        Write-GovTestJson "$subDir/avd-session-hosts.json" @(@{
            HostPool = 'hp-contoso-gov'; Name = 'hp-contoso-gov/avdvm-0.contoso.com'; ResourceId = $vmId
            Status = 'Available'; AllowNewSession = $true; AssignedUser = ''; Sessions = 0
            LastHeartBeat = $utc; OSVersion = '10.0.22631'; SxSStackVersion = 'rdp-sxs240919001'
            AgentVersion = '1.0.9742.2400'; UpdateState = 'Succeeded'
        })
        Write-GovTestJson "$subDir/virtual-machines.json" @(@{
            Name = 'avdvm-0'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
            VMSize = 'Standard_D4ads_v5'; OsType = 'Windows'; ImagePublisher = 'MicrosoftWindowsDesktop'
            ImageOffer = 'office-365'; ImageSku = 'win11-23h2-avd-m365'; PowerState = 'VM running'
            Tags = $vmTags; Id = $vmId
        })
        Write-GovTestJson "$subDir/storage-accounts.json" @(@{
            StorageAccountName = 'stcontosogov'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
            Kind = 'FileStorage'; SkuName = 'Premium_LRS'; EnableHttpsOnly = $true; MinimumTlsVersion = 'TLS1_2'
            AllowBlobPublicAccess = $false; NetworkRuleDefaultAction = 'Deny'; LargeFileShares = 'Enabled'
            Tags = $stTags; Id = $stId
        })
        # Note: virtual-networks.json has no Tags column (matching collector output); VNet tags come from arm-resources.json.
        Write-GovTestJson "$subDir/virtual-networks.json" @(@{
            Name = 'vnet-contoso-gov'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
            AddressSpace = '10.20.0.0/16'; DnsServers = '10.20.30.40'; SubnetCount = 1; EnableDdosProtection = $false
            Id = $vnetId
        })
        Write-GovTestJson "$subDir/key-vaults.json" @(@{
            VaultName = 'kv-contoso-gov'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
            EnableSoftDelete = $true; EnablePurgeProtection = $true; Tags = $kvTags; ResourceId = $kvId
        })
        # Note: log-analytics-workspaces.json has no Tags column; LAW tags come from rebuild/resources.
        Write-GovTestJson "$subDir/log-analytics-workspaces.json" @(@{
            Name = 'law-contoso-gov'; ResourceGroupName = 'rg-contoso-avd'; Location = 'eastus2'
            RetentionDays = 30; CustomerId = '2f1e2d3c-4b5a-4968-8778-695a4b3c2d1e'; ResourceId = $lawId
        })
        Write-GovTestJson "$subDir/rebuild/resources/microsoft.operationalinsights-workspaces.json" @(@{
            id = $lawId; name = 'law-contoso-gov'; tags = $lawTags
        })
        Write-GovTestJson "$subDir/subnets.json" @(@{
            Name = 'snet-hosts'; VNetName = 'vnet-contoso-gov'; AddressPrefix = '10.20.30.0/24'; NSG = 'nsg-gov'; RouteTable = ''; Delegations = ''
        })
        Write-GovTestJson "$subDir/route-tables.json" @()
        Write-GovTestJson "$subDir/public-ips.json" @()
        Write-GovTestJson "$subDir/private-endpoints.json" @()
        Write-GovTestJson "$subDir/policy-assignments.json" @()
        Write-GovTestJson "$subDir/role-assignments.json" @()
        return $pkg
    }

    function New-OrgBinding {
        param([string]$Path, [string[]]$RequiredKeys = @('CustomSecretTagKey', 'CostCenter'), [hashtable]$CustomTags = $null)
        $tagging = @{ requiredTagKeys = $RequiredKeys; standardTags = @{ owner = 'ContosoPlatformOwner' } }
        if ($null -ne $CustomTags) { $tagging.customTags = $CustomTags }
        Write-GovTestJson $Path @{
            schema                = 'avd-caf-binding/v1'
            layer                 = 'org'
            tenantId              = $script:tenantId
            approvedSubscriptions = @($script:subId)
            tagging               = $tagging
        }
    }

    function New-StampBinding {
        param([string]$Path, [string[]]$RequiredKeys = @('CostCenter'), [string]$Tenant = $script:tenantId)
        Write-GovTestJson $Path @{
            schema                   = 'avd-caf-binding/v1'
            layer                    = 'stamp'
            tenantId                 = $Tenant
            identifier               = 'avdstamp01'
            virtualMachineNamePrefix = 'avdvm'
            targetSubscriptionId     = $script:subId
            tagging                  = @{
                requiredTagKeys = $RequiredKeys
                customTags      = @{ BillingUnit = 'ContosoShared' }
            }
        }
    }
}

Describe 'AvdGovernanceTags C37 offline validation' {
    It 'validates org and stamp bindings and deduplicates exact-case requiredTagKeys' {
        $dir = Join-Path $TestDrive 'caf-valid'
        $orgPath = Join-Path $dir 'org-caf-binding-secret-path.json'
        $stampPath = Join-Path $dir 'stamp-caf-binding-secret-path.json'
        New-OrgBinding -Path $orgPath -RequiredKeys @('CustomSecretTagKey', 'CostCenter')
        New-StampBinding -Path $stampPath -RequiredKeys @('CostCenter')

        $res = Get-AvdCafBindingRequiredTag -Path @($orgPath, $stampPath)
        $res.requiredTagKeys | Should -Be @('CostCenter', 'CustomSecretTagKey')
    }

    It 'rejects case-insensitive duplicate tag keys within requiredTagKeys' {
        $p = Join-Path $TestDrive 'caf-dup/org.json'
        New-OrgBinding -Path $p -RequiredKeys @('CostCenter', 'costcenter')
        { Get-AvdCafBindingRequiredTag -Path @($p) } | Should -Throw '*duplicate*'
    }

    It 'rejects casing conflict for the same tag key across org and stamp layers' {
        $dir = Join-Path $TestDrive 'caf-case-conflict'
        $orgPath = Join-Path $dir 'org.json'
        $stampPath = Join-Path $dir 'stamp.json'
        New-OrgBinding -Path $orgPath -RequiredKeys @('CostCenter')
        New-StampBinding -Path $stampPath -RequiredKeys @('costcenter')
        { Get-AvdCafBindingRequiredTag -Path @($orgPath, $stampPath) } | Should -Throw '*casing conflict*'
    }

    It 'rejects reserved lab tag keys (case-insensitive)' {
        foreach ($reserved in @('avdops-lab-run', 'TEARDOWNDEADLINEUTC', 'AvdOps-Lab-Subscription')) {
            $p = Join-Path $TestDrive "caf-reserved-$reserved/org.json"
            New-OrgBinding -Path $p -RequiredKeys @('CostCenter', $reserved)
            { Get-AvdCafBindingRequiredTag -Path @($p) } | Should -Throw '*reserved lab tag*'
        }
    }

    It 'rejects invalid schema, duplicate layer, tenantId mismatch, and customTags/standardTags collisions' {
        $badSchema = Join-Path $TestDrive 'caf-bad-schema/org.json'
        Write-GovTestJson $badSchema @{ schema = 'avd-caf-binding/v99'; layer = 'org'; tenantId = $script:tenantId; approvedSubscriptions = @($script:subId) }
        { Get-AvdCafBindingRequiredTag -Path @($badSchema) } | Should -Throw '*avd-caf-binding/v1*'

        $org1 = Join-Path $TestDrive 'caf-dup-layer/org1.json'
        $org2 = Join-Path $TestDrive 'caf-dup-layer/org2.json'
        New-OrgBinding -Path $org1
        New-OrgBinding -Path $org2
        { Get-AvdCafBindingRequiredTag -Path @($org1, $org2) } | Should -Throw "*same 'org' layer*"

        $stampBadTenant = Join-Path $TestDrive 'caf-bad-tenant/stamp.json'
        New-StampBinding -Path $stampBadTenant -Tenant '99999999-9999-4999-8999-999999999999'
        { Get-AvdCafBindingRequiredTag -Path @($org1, $stampBadTenant) } | Should -Throw '*conflicting tenantId*'

        $collidingCustom = Join-Path $TestDrive 'caf-std-collision/org.json'
        New-OrgBinding -Path $collidingCustom -CustomTags @{ OWNER = 'someone' }
        { Get-AvdCafBindingRequiredTag -Path @($collidingCustom) } | Should -Throw '*collides with a standardTags*'
    }
}

Describe 'avd_current_state_facts.ps1 -CafBindingPath presence-only governance facts' {
    It 'omits governance block when -CafBindingPath is omitted' {
        $pk = Join-Path $TestDrive 'pkg-omitted'
        New-GovTestCollectorPackage -RootDir $pk | Out-Null
        $key = Join-Path $TestDrive 'keys/omitted.key'
        $out = Join-Path $TestDrive 'out-omitted'
        $factsFile = & $script:facts -PackagePath $pk -KeyPath $key -NewKey -OutputPath $out 6>$null
        $doc = Get-Content -LiteralPath $factsFile -Raw | ConvertFrom-Json
        $doc.PSObject.Properties['governance'] | Should -BeNullOrEmpty
    }

    It 'evaluates direct tags only (ignores RG tags, counts empty/whitespace as missing, matches keys case-insensitively)' {
        $orgPath = Join-Path $TestDrive 'caf-rg-test/caf-binding-secret-path.json'
        New-OrgBinding -Path $orgPath -RequiredKeys @('CustomSecretTagKey', 'CostCenter')

        # Case 1: Only RG has tags -> 0 of 6 compliant (0.0%)
        $pkRg = Join-Path $TestDrive 'pkg-rg-only'
        New-GovTestCollectorPackage -RootDir $pkRg -RgTaggedOnly | Out-Null
        $outRg = Join-Path $TestDrive 'out-rg-only'
        $fRg = & $script:facts -PackagePath $pkRg -KeyPath (Join-Path $TestDrive 'keys/rg.key') -NewKey -OutputPath $outRg -CafBindingPath $orgPath 6>$null
        $dRg = Get-Content -LiteralPath $fRg -Raw | ConvertFrom-Json
        $dRg.governance.requiredTagKeysChecked | Should -Be 2
        $dRg.governance.resourcesTotalForTagging | Should -Be 6
        $dRg.governance.resourcesMissingRequiredTags | Should -Be 6
        $dRg.governance.tagCompliancePercent | Should -Be 0

        # Case 2: Mixed (4 compliant, 1 whitespace value, 1 missing key) -> 66.67%
        $pkMix = Join-Path $TestDrive 'pkg-mixed'
        New-GovTestCollectorPackage -RootDir $pkMix | Out-Null
        $outMix = Join-Path $TestDrive 'out-mixed'
        $fMix = & $script:facts -PackagePath $pkMix -KeyPath (Join-Path $TestDrive 'keys/mix.key') -NewKey -OutputPath $outMix -CafBindingPath $orgPath 6>$null
        $mixText = Get-Content -LiteralPath $fMix -Raw
        $dMix = $mixText | ConvertFrom-Json
        $dMix.governance.requiredTagKeysChecked | Should -Be 2
        $dMix.governance.resourcesTotalForTagging | Should -Be 6
        $dMix.governance.resourcesMissingRequiredTags | Should -Be 2
        $dMix.governance.tagCompliancePercent | Should -Be 66.67

        # Case 3: All 6 compliant -> 100%
        $pkAll = Join-Path $TestDrive 'pkg-all'
        New-GovTestCollectorPackage -RootDir $pkAll -AllCompliant | Out-Null
        $outAll = Join-Path $TestDrive 'out-all'
        $fAll = & $script:facts -PackagePath $pkAll -KeyPath (Join-Path $TestDrive 'keys/all.key') -NewKey -OutputPath $outAll -CafBindingPath $orgPath 6>$null
        $dAll = Get-Content -LiteralPath $fAll -Raw | ConvertFrom-Json
        $dAll.governance.requiredTagKeysChecked | Should -Be 2
        $dAll.governance.resourcesTotalForTagging | Should -Be 6
        $dAll.governance.resourcesMissingRequiredTags | Should -Be 0
        $dAll.governance.tagCompliancePercent | Should -Be 100

        if (Test-Path -LiteralPath $script:m5aSchema -PathType Leaf) {
            $errs = $null
            Test-Json -Json $mixText -SchemaFile $script:m5aSchema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
        }
    }

    It 'never leaks raw tag keys, tag values, or C37 file paths into C11, C21, status reports, or logs' {
        $orgPath = Join-Path $TestDrive 'caf-leak-test/caf-binding-secret-path.json'
        $stampPath = Join-Path $TestDrive 'caf-leak-test/stamp-binding-secret-path.json'
        New-OrgBinding -Path $orgPath -RequiredKeys @('CustomSecretTagKey', 'CostCenter')
        New-StampBinding -Path $stampPath -RequiredKeys @('CostCenter')

        $pk = Join-Path $TestDrive 'pkg-leak'
        New-GovTestCollectorPackage -RootDir $pk | Out-Null
        $outDir = Join-Path $TestDrive 'out-leak'

        $capturedLogs = (& $script:facts -PackagePath $pk -KeyPath (Join-Path $TestDrive 'keys/leak.key') -NewKey -OutputPath $outDir -Assess -StatusReport -CafBindingPath @($orgPath, $stampPath) 6>&1 | Out-String)
        $artifactFiles = @(Get-ChildItem -LiteralPath $outDir -File | Where-Object { $_.Name -match '^avd-(current-state-facts|assessment|status)-' })
        $artifactFiles.Count | Should -BeGreaterOrEqual 5

        $sensitiveTokens = @(
            'CustomSecretTagKey',
            'SensitiveValue',
            'FinanceTeamSecret',
            'CostCenter',
            'ContosoPlatformOwner',
            'ContosoShared',
            'BillingUnit',
            'avdstamp01',
            'caf-binding-secret-path',
            'stamp-binding-secret-path'
        )
        foreach ($token in $sensitiveTokens) {
            $capturedLogs | Should -Not -Match ([regex]::Escape($token))
            foreach ($af in $artifactFiles) {
                $content = Get-Content -LiteralPath $af.FullName -Raw
                $content | Should -Not -Match ([regex]::Escape($token)) -Because "$($af.Name) must never leak '$token'"
            }
        }
    }
}

Describe 'AvdAssess.psm1 asm-required-tags-present evaluation' {
    BeforeAll {
        if (Test-Path -LiteralPath $script:m5aMethod -PathType Leaf) {
            $script:govMethod = Get-Content -LiteralPath $script:m5aMethod -Raw | ConvertFrom-Json
            $script:govRegister = Get-Content -LiteralPath $script:m5aRegister -Raw | ConvertFrom-Json
            $script:govCheck = @($script:govMethod.checks | Where-Object { $_.id -eq 'asm-required-tags-present' })[0]
        } else {
            $script:govMethod = $null
            $script:govRegister = (@{
                version = 1
                facts   = @(@{ id = 'c11.governance.resourcesMissingRequiredTags'; path = '/governance/resourcesMissingRequiredTags'; contract = 'C11'; status = 'built' })
            } | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
            $script:govCheck = (@{
                id     = 'asm-required-tags-present'
                plane  = 'azure'
                pillar = 'operations'
                facts  = @('c11.governance.resourcesMissingRequiredTags')
                rule   = @{ each = '/governance'; expect = @{ resourcesMissingRequiredTags = @{ eq = 0 } }; onFail = 'gap' }
            } | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
        }
    }

    It 'scores pass when resourcesMissingRequiredTags == 0, gap when > 0, and unknown when governance is omitted' {
        $baseSnap = @{
            schema = 'avd-current-state-facts/v1'; estate = 'est-0a1b2c3d'; generatedUtc = '2026-10-15T09:00:00Z'
            subscriptions = @(@{ id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @(); storageAccounts = @() })
        }

        $snapOmitted = $baseSnap | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $resOmitted = Invoke-AvdAssessCheck -Check $script:govCheck -Snapshot $snapOmitted -Register $script:govRegister
        $resOmitted.outcome | Should -Be 'unknown'
        @($resOmitted.facts).Count | Should -Be 0

        $snapPass = $baseSnap.Clone()
        $snapPass.governance = @{ requiredTagKeysChecked = 2; resourcesTotalForTagging = 6; resourcesMissingRequiredTags = 0; tagCompliancePercent = 100.0 }
        $snapPassObj = $snapPass | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $resPass = Invoke-AvdAssessCheck -Check $script:govCheck -Snapshot $snapPassObj -Register $script:govRegister
        $resPass.outcome | Should -Be 'pass'
        $resPass.subjects[0].id | Should -Be 'est-0a1b2c3d'
        $resPass.facts | Should -Contain 'c11.governance.resourcesMissingRequiredTags'

        $snapGap = $baseSnap.Clone()
        $snapGap.governance = @{ requiredTagKeysChecked = 2; resourcesTotalForTagging = 6; resourcesMissingRequiredTags = 2; tagCompliancePercent = 66.67 }
        $snapGapObj = $snapGap | ConvertTo-Json -Depth 8 | ConvertFrom-Json
        $resGap = Invoke-AvdAssessCheck -Check $script:govCheck -Snapshot $snapGapObj -Register $script:govRegister
        $resGap.outcome | Should -Be 'gap'
        $resGap.subjects[0].id | Should -Be 'est-0a1b2c3d'
    }

    It 'integrates with full Get-AvdAssessment against M5a method and register when present' {
        if ($null -eq $script:govMethod) {
            Set-ItResult -Skipped -Because 'M5a worktree method.json is not present on disk.'
            return
        }
        $snap = @{
            schema = 'avd-current-state-facts/v1'; estate = 'est-0a1b2c3d'; generatedUtc = '2026-10-15T09:00:00Z'
            subscriptions = @(@{ id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @(); storageAccounts = @() })
            governance = @{ requiredTagKeysChecked = 2; resourcesTotalForTagging = 6; resourcesMissingRequiredTags = 1; tagCompliancePercent = 83.33 }
            validations = @()
            redactedValues = 0
            sources = @(@{ kind = 'collector'; generatedUtc = '2026-10-15T09:00:00Z'; manifestSha256 = ('ab' * 32) })
            producer = @{ name = 'avd_current_state_facts.ps1'; version = '1.2.0' }
        } | ConvertTo-Json -Depth 8 | ConvertFrom-Json

        $report = Get-AvdAssessment -Method $script:govMethod -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
            -Register $script:govRegister -Snapshot $snap -SnapshotSha256 ('ef' * 32) `
            -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.2.0' -GeneratedUtc '2026-10-15T10:00:00Z'

        $row = @($report.results | Where-Object { $_.check -eq 'asm-required-tags-present' })[0]
        $row | Should -Not -BeNullOrEmpty
        $row.outcome | Should -Be 'gap'
        $row.plane | Should -Be 'azure'
    }
}
