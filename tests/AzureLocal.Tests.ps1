#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for Azure Local and Arc-enabled session host facts in avd_current_state_facts.ps1.

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    $script:facts = Join-Path $script:root 'avd_current_state_facts.ps1'
    $script:schema = Join-Path $script:root 'contracts/current-state-facts.schema.json'
    $script:subId = '11111111-2222-4333-8444-555555555555'
    $script:subId2 = '22222222-3333-4444-8555-666666666666'
    $script:tenant = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'

    function Write-AzLTestJson {
        param($Path, $Data)
        New-Item -ItemType Directory -Force (Split-Path $Path) | Out-Null
        ConvertTo-Json -InputObject $Data -Depth 8 | Set-Content $Path
    }

    function New-AzLPackage {
        param([string]$Dir, [string]$Stamp = '20261116T120000')
        $pkg = Join-Path $Dir "avd-current-state-$Stamp"
        $utc = '2026-11-16T12:00:00Z'
        Write-AzLTestJson "$pkg/manifest.json" @{
            PackageName = "avd-current-state-$Stamp"
            GeneratedUtc = $utc
            TenantId = $script:tenant
            SubscriptionDetails = @(@{ SubscriptionName = 'Contoso Local'; SubscriptionId = $script:subId; Status = 'Collected' })
        }
        $sub = Join-Path $pkg 'Contoso_Local'
        $hpId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.DesktopVirtualization/hostpools/hp-local-vdi"
        Write-AzLTestJson "$sub/resource-groups.json" @(@{ ResourceGroupName = 'rg-contoso-local'; Location = 'eastus2' })
        Write-AzLTestJson "$sub/arm-resources.json" @(@{ Name = 'hp-local-vdi'; ResourceGroupName = 'rg-contoso-local'; Location = 'eastus2'; ResourceId = $hpId })
        Write-AzLTestJson "$sub/avd-host-pools.json" @(@{
            Name = 'hp-local-vdi'; ResourceGroupName = 'rg-contoso-local'; Location = 'eastus2'; HostPoolType = 'Pooled'
            LoadBalancerType = 'BreadthFirst'; PreferredAppGroupType = 'Desktop'; MaxSessionLimit = 10
            ValidationEnvironment = $false; StartVMOnConnect = $false; CustomRdpProperty = ''; Id = $hpId
        })
        Write-AzLTestJson "$sub/avd-application-groups.json" @()
        Write-AzLTestJson "$sub/virtual-machines.json" @()
        Write-AzLTestJson "$sub/storage-accounts.json" @()
        Write-AzLTestJson "$sub/private-endpoints.json" @()
        Write-AzLTestJson "$sub/virtual-networks.json" @()
        Write-AzLTestJson "$sub/subnets.json" @()
        Write-AzLTestJson "$sub/route-tables.json" @()
        Write-AzLTestJson "$sub/public-ips.json" @()
        Write-AzLTestJson "$sub/role-assignments.json" @()
        Write-AzLTestJson "$sub/policy-assignments.json" @()
        Write-AzLTestJson "$sub/log-analytics-workspaces.json" @()
        Write-AzLTestJson "$sub/key-vaults.json" @()
        return @{ Package = $pkg; Sub = $sub; Utc = $utc; HpId = $hpId }
    }
}

Describe 'Azure Local fact collection' {
    It 'classifies an azure-local host pool, counts Arc status, and emits estate azureLocal counts without leaking names' {
        $tmp = Join-Path $TestDrive 'azl-pure'
        $p = New-AzLPackage -Dir $tmp
        $m0 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.HybridCompute/machines/azlhost-0"
        $m1 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.HybridCompute/machines/azlhost-1"
        $vmi0 = "$m0/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"
        $vmi1 = "$m1/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"

        Write-AzLTestJson "$($p.Sub)/avd-session-hosts.json" @(
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azlhost-0.contoso.com'; ResourceId = $vmi0; Status = 'Available'; AllowNewSession = $true; Sessions = 1; LastHeartBeat = $p.Utc },
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azlhost-1.contoso.com'; ResourceId = $vmi1; Status = 'Unavailable'; AllowNewSession = $false; Sessions = 0; LastHeartBeat = $p.Utc }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.azurestackhci-clusters.json" @(
            @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.AzureStackHCI/clusters/hcl-contoso-01"; name = 'hcl-contoso-01'; properties = @{ status = 'Connected'; reportedProperties = @{ clusterVersion = '10.0.25398.1' } } }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.extendedlocation-customlocations.json" @(
            @{ id = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.ExtendedLocation/customLocations/cl-contoso-01"; name = 'cl-contoso-01' }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.azurestackhci-virtualmachineinstances.json" @(
            @{ id = $vmi0; name = 'default' },
            @{ id = $vmi1; name = 'default' }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.hybridcompute-machines.json" @(
            @{ id = $m0; name = 'azlhost-0'; properties = @{ status = 'Connected' } },
            @{ id = $m1; name = 'azlhost-1'; properties = @{ status = 'Disconnected' } }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.hybridcompute-machines-extensions.json" @(
            @{ id = "$m0/extensions/CloudDeviceExtension"; name = 'CloudDeviceExtension'; properties = @{ type = 'CloudDeviceExtension'; provisioningState = 'Succeeded' } },
            @{ id = "$m1/extensions/CloudDeviceExtension"; name = 'CloudDeviceExtension'; properties = @{ type = 'CloudDeviceExtension'; provisioningState = 'Failed' } }
        )

        $outDir = Join-Path $tmp 'out'
        $key = Join-Path $tmp 'facts.key'
        $out = & $script:facts -PackagePath $p.Package -KeyPath $key -NewKey -OutputPath $outDir 6>$null
        $raw = Get-Content -LiteralPath $out -Raw
        $facts = $raw | ConvertFrom-Json

        $facts.azureLocal.clusters | Should -Be 1
        $facts.azureLocal.clustersRegistered23h2Plus | Should -Be 1
        $facts.azureLocal.customLocations | Should -Be 1
        $facts.azureLocal.vmInstances | Should -Be 2
        $facts.azureLocal.connectedMachineAgentConnected | Should -Be 1

        $subFact = $facts.subscriptions[0]
        $subFact.PSObject.Properties.Name | Should -Not -Contain 'azureLocal'

        $errs = $null
        Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

        $hp = $subFact.hostPools[0]
        $hp.hostPlacement | Should -Be 'azure-local'
        $hp.sessionHosts.azureLocalHosts | Should -Be 2
        $hp.sessionHosts.arcConnected | Should -Be 2
        $hp.sessionHosts.arcAgentDisconnected | Should -Be 1
        $hp.sessionHosts.cloudDeviceExtensionFailed | Should -Be 1

        $raw | Should -Not -Match 'azlhost|hcl-contoso|cl-contoso|contoso'
    }

    It 'flags a mixed host pool when Azure VMs and Azure Local VM instances share one pool' {
        $tmp = Join-Path $TestDrive 'azl-mixed'
        $p = New-AzLPackage -Dir $tmp
        $azVm = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.Compute/virtualMachines/azvm-0"
        $vmi0 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.HybridCompute/machines/azlhost-0/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"

        Write-AzLTestJson "$($p.Sub)/avd-session-hosts.json" @(
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azvm-0'; ResourceId = $azVm; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc },
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azlhost-0'; ResourceId = $vmi0; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
        )

        $outDir = Join-Path $tmp 'out'
        $key = Join-Path $tmp 'facts.key'
        $out = & $script:facts -PackagePath $p.Package -KeyPath $key -NewKey -OutputPath $outDir 6>$null
        $raw = Get-Content -LiteralPath $out -Raw
        $facts = $raw | ConvertFrom-Json

        $errs = $null
        Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

        $hp = $facts.subscriptions[0].hostPools[0]
        $hp.hostPlacement | Should -Be 'mixed'
        $hp.sessionHosts.azureLocalHosts | Should -Be 1
    }

    It 'classifies an Azure VM host pool as azure when Azure Local inventory is present, and omits azureLocal when absent' {
        $tmp = Join-Path $TestDrive 'azl-azure'
        $p = New-AzLPackage -Dir $tmp
        $azVm = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.Compute/virtualMachines/azvm-0"

        Write-AzLTestJson "$($p.Sub)/avd-session-hosts.json" @(
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azvm-0'; ResourceId = $azVm; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
        )

        $outDir = Join-Path $tmp 'out'
        $key = Join-Path $tmp 'facts.key'
        $out = & $script:facts -PackagePath $p.Package -KeyPath $key -NewKey -OutputPath $outDir 6>$null
        $raw = Get-Content -LiteralPath $out -Raw
        $facts = $raw | ConvertFrom-Json

        $facts.PSObject.Properties.Name | Should -Not -Contain 'azureLocal'
        $subFact = $facts.subscriptions[0]
        $subFact.PSObject.Properties.Name | Should -Not -Contain 'azureLocal'
        $subFact.hostPools[0].PSObject.Properties.Name | Should -Not -Contain 'hostPlacement'

        $errs = $null
        Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.azurestackhci-clusters.json" @()
        $outDir2 = Join-Path $tmp 'out2'
        $out2 = & $script:facts -PackagePath $p.Package -KeyPath $key -OutputPath $outDir2 6>$null
        $raw2 = Get-Content -LiteralPath $out2 -Raw
        $facts2 = $raw2 | ConvertFrom-Json
        $facts2.azureLocal.clusters | Should -Be 0
        $facts2.subscriptions[0].PSObject.Properties.Name | Should -Not -Contain 'azureLocal'
        $facts2.subscriptions[0].hostPools[0].hostPlacement | Should -Be 'azure'

        $errs2 = $null
        Test-Json -Json $raw2 -SchemaFile $script:schema -ErrorVariable errs2 -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs2"
    }

    It 'aggregates Azure Local counts across multiple subscriptions at snapshot root and validates against C11 schema' {
        $tmp = Join-Path $TestDrive 'azl-multisub'
        $pkg = Join-Path $tmp 'avd-current-state-20261116T120000'
        $utc = '2026-11-16T12:00:00Z'
        Write-AzLTestJson "$pkg/manifest.json" @{
            PackageName = 'avd-current-state-20261116T120000'
            GeneratedUtc = $utc
            TenantId = $script:tenant
            SubscriptionDetails = @(
                @{ SubscriptionName = 'Contoso Local A'; SubscriptionId = $script:subId; Status = 'Collected' },
                @{ SubscriptionName = 'Contoso Local B'; SubscriptionId = $script:subId2; Status = 'Collected' }
            )
        }
        foreach ($entry in @(
            @{ Name = 'Contoso_Local_A'; Id = $script:subId; Clusters = 1; Cl23 = $true; CustomLocs = 1; Vms = 2; ArcConnected = 1 },
            @{ Name = 'Contoso_Local_B'; Id = $script:subId2; Clusters = 2; Cl23 = $false; CustomLocs = 3; Vms = 4; ArcConnected = 2 }
        )) {
            $sub = Join-Path $pkg $entry.Name
            foreach ($empty in @('resource-groups', 'arm-resources', 'avd-host-pools', 'avd-application-groups', 'avd-session-hosts', 'virtual-machines', 'storage-accounts', 'private-endpoints', 'virtual-networks', 'subnets', 'route-tables', 'public-ips', 'role-assignments', 'policy-assignments', 'log-analytics-workspaces', 'key-vaults')) {
                Write-AzLTestJson "$sub/$empty.json" @()
            }
            $clVer = if ($entry.Cl23) { '10.0.25398.1' } else { '10.0.20348.1' }
            $clusters = @(for ($i = 0; $i -lt $entry.Clusters; $i++) {
                @{ id = "/subscriptions/$($entry.Id)/resourceGroups/rg-local/providers/Microsoft.AzureStackHCI/clusters/hcl-$i"; name = "hcl-$i"; properties = @{ status = 'Connected'; reportedProperties = @{ clusterVersion = $clVer } } }
            })
            $locs = @(for ($i = 0; $i -lt $entry.CustomLocs; $i++) {
                @{ id = "/subscriptions/$($entry.Id)/resourceGroups/rg-local/providers/Microsoft.ExtendedLocation/customLocations/cl-$i"; name = "cl-$i" }
            })
            $vms = @(for ($i = 0; $i -lt $entry.Vms; $i++) {
                @{ id = "/subscriptions/$($entry.Id)/resourceGroups/rg-local/providers/Microsoft.HybridCompute/machines/m-$i/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"; name = 'default' }
            })
            $arcs = @(for ($i = 0; $i -lt $entry.ArcConnected; $i++) {
                @{ id = "/subscriptions/$($entry.Id)/resourceGroups/rg-local/providers/Microsoft.HybridCompute/machines/m-$i"; name = "m-$i"; properties = @{ status = 'Connected' } }
            })
            Write-AzLTestJson "$sub/rebuild/resources/microsoft.azurestackhci-clusters.json" $clusters
            Write-AzLTestJson "$sub/rebuild/resources/microsoft.extendedlocation-customlocations.json" $locs
            Write-AzLTestJson "$sub/rebuild/resources/microsoft.azurestackhci-virtualmachineinstances.json" $vms
            Write-AzLTestJson "$sub/rebuild/resources/microsoft.hybridcompute-machines.json" $arcs
        }

        $outDir = Join-Path $tmp 'out'
        $key = Join-Path $tmp 'facts.key'
        $out = & $script:facts -PackagePath $pkg -KeyPath $key -NewKey -OutputPath $outDir 6>$null
        $raw = Get-Content -LiteralPath $out -Raw
        $facts = $raw | ConvertFrom-Json

        $facts.subscriptions.Count | Should -Be 2
        foreach ($sf in $facts.subscriptions) {
            $sf.PSObject.Properties.Name | Should -Not -Contain 'azureLocal'
        }
        $facts.azureLocal.clusters | Should -Be 3
        $facts.azureLocal.clustersRegistered23h2Plus | Should -Be 1
        $facts.azureLocal.customLocations | Should -Be 4
        $facts.azureLocal.vmInstances | Should -Be 6
        $facts.azureLocal.connectedMachineAgentConnected | Should -Be 3

        $errs = $null
        Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    }

    It 'classifies a pure avd-hybrid pool, detects unsupported client multi-session and Entra-only Server, and preserves arcResourceGroupReaderAssigned' {
        $tmp = Join-Path $TestDrive 'avd-hybrid-pure'
        $p = New-AzLPackage -Dir $tmp
        $m0 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-hybrid/providers/Microsoft.HybridCompute/machines/hybridhost-0"
        $m1 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-hybrid/providers/Microsoft.HybridCompute/machines/hybridhost-1"
        $m2 = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-hybrid/providers/Microsoft.HybridCompute/machines/hybridhost-2"

        Write-AzLTestJson "$($p.Sub)/avd-session-hosts.json" @(
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/hybridhost-0.contoso.com'; ResourceId = $m0; Status = 'Available'; AllowNewSession = $true; Sessions = 1; LastHeartBeat = $p.Utc },
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/hybridhost-1.contoso.com'; ResourceId = $m1; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc },
            @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/hybridhost-2.contoso.com'; ResourceId = $m2; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.hybridcompute-machines.json" @(
            @{ id = $m0; name = 'hybridhost-0'; properties = @{ status = 'Connected'; osName = 'Windows Server 2022 Datacenter'; domainName = 'corp.contoso.local' } },
            @{ id = $m1; name = 'hybridhost-1'; properties = @{ status = 'Connected'; osName = 'Windows 11 Enterprise multi-session'; osSku = 'ServerRdsh'; domainName = 'corp.contoso.local' } },
            @{ id = $m2; name = 'hybridhost-2'; properties = @{ status = 'Connected'; osName = 'Windows Server 2022 Standard'; osProfile = @{ windowsConfiguration = @{ joinType = 'EntraOnly' } } } }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.hybridcompute-machines-extensions.json" @(
            @{ id = "$m0/extensions/CloudDeviceExtension"; name = 'CloudDeviceExtension'; properties = @{ type = 'CloudDeviceExtension'; provisioningState = 'Succeeded' } },
            @{ id = "$m1/extensions/CloudDeviceExtension"; name = 'CloudDeviceExtension'; properties = @{ type = 'CloudDeviceExtension'; provisioningState = 'Succeeded' } },
            @{ id = "$m2/extensions/CloudDeviceExtension"; name = 'CloudDeviceExtension'; properties = @{ type = 'CloudDeviceExtension'; provisioningState = 'Succeeded' } },
            @{ id = "$m2/extensions/AADLoginForWindows"; name = 'AADLoginForWindows'; properties = @{ type = 'AADLoginForWindows'; provisioningState = 'Succeeded' } }
        )
        Write-AzLTestJson "$($p.Sub)/rebuild/rest/arc-rbac.json" @(
            @{ parentId = $p.HpId; status = 'ok'; errorCode = 'RBAC_OK'; assigned = $true }
        )

        $outDir = Join-Path $tmp 'out'
        $key = Join-Path $tmp 'facts.key'
        $out = & $script:facts -PackagePath $p.Package -KeyPath $key -NewKey -OutputPath $outDir 6>$null
        $raw = Get-Content -LiteralPath $out -Raw
        $facts = $raw | ConvertFrom-Json

        $errs = $null
        Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"

        $hp = $facts.subscriptions[0].hostPools[0]
        $hp.hostPlacement | Should -Be 'avd-hybrid'
        $hp.arcResourceGroupReaderAssigned | Should -BeTrue
        $hp.sessionHosts.azureLocalHosts | Should -Be 0
        $hp.sessionHosts.arcConnected | Should -Be 3
        $hp.sessionHosts.clientMultisessionOnHybrid | Should -Be 1
        $hp.sessionHosts.windowsServerEntraOnlyOnHybrid | Should -Be 1

        $raw | Should -Not -Match 'hybridhost|corp\.contoso|contoso|rg-contoso'
    }

    It 'classifies all mixed hostPlacement combinations and omits arcResourceGroupReaderAssigned when RBAC read is omitted' {
        foreach ($combo in @(
            @{ Name = 'az-plus-hybrid'; Hosts = @('azure', 'hybrid') },
            @{ Name = 'azl-plus-hybrid'; Hosts = @('azl', 'hybrid') },
            @{ Name = 'three-way'; Hosts = @('azure', 'azl', 'hybrid') }
        )) {
            $tmp = Join-Path $TestDrive $combo.Name
            $p = New-AzLPackage -Dir $tmp
            $shList = @()
            $arcList = @()
            if ($combo.Hosts -contains 'azure') {
                $shList += @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azvm-0'; ResourceId = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.Compute/virtualMachines/azvm-0"; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
            }
            if ($combo.Hosts -contains 'azl') {
                $vmi = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-local/providers/Microsoft.HybridCompute/machines/azl-0/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"
                $shList += @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/azl-0'; ResourceId = $vmi; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
            }
            if ($combo.Hosts -contains 'hybrid') {
                $hm = "/subscriptions/$($script:subId)/resourceGroups/rg-contoso-hybrid/providers/Microsoft.HybridCompute/machines/hyb-0"
                $shList += @{ HostPool = 'hp-local-vdi'; Name = 'hp-local-vdi/hyb-0'; ResourceId = $hm; Status = 'Available'; AllowNewSession = $true; Sessions = 0; LastHeartBeat = $p.Utc }
                $arcList += @{ id = $hm; name = 'hyb-0'; properties = @{ status = 'Connected'; osName = 'Windows Server 2022 Datacenter'; domainName = 'corp.contoso.local' } }
            }
            Write-AzLTestJson "$($p.Sub)/avd-session-hosts.json" $shList
            Write-AzLTestJson "$($p.Sub)/rebuild/resources/microsoft.hybridcompute-machines.json" $arcList
            Write-AzLTestJson "$($p.Sub)/rebuild/rest/arc-rbac.json" @(
                @{ parentId = $p.HpId; status = 'omit'; errorCode = 'RBAC_READ_FORBIDDEN'; assigned = $null }
            )

            $outDir = Join-Path $tmp 'out'
            $key = Join-Path $tmp 'facts.key'
            $out = & $script:facts -PackagePath $p.Package -KeyPath $key -NewKey -OutputPath $outDir 6>$null
            $raw = Get-Content -LiteralPath $out -Raw
            $facts = $raw | ConvertFrom-Json

            $errs = $null
            Test-Json -Json $raw -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
            $hp = $facts.subscriptions[0].hostPools[0]
            $hp.hostPlacement | Should -Be 'mixed' -Because $combo.Name
            $hp.PSObject.Properties.Name | Should -Not -Contain 'arcResourceGroupReaderAssigned'
            $hp.sessionHosts.clientMultisessionOnHybrid | Should -Be 0
            $hp.sessionHosts.windowsServerEntraOnlyOnHybrid | Should -Be 0
            $raw | Should -Not -Match 'corp\.contoso|hyb-0|azvm-0|azl-0'
        }
    }
}
