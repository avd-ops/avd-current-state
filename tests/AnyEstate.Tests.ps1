#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline unit tests for any-estate discovery, vendor signatures, Tier B VDI clusters,
# brownfield rebuild mode, and scoped vendorActors drift rules (ADR 0053).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdAnyEstate.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdRebuildMap.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdDrift.psm1') -Force
  $script:params = Get-Content (Join-Path $script:root 'rebuild/lz-parameters.json') -Raw | ConvertFrom-Json
  $script:sub = '/subscriptions/11111111-2222-4333-8444-555555555555'

  function ConvertTo-Obj { param($Hashtable) $Hashtable | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
}

Describe 'signatures/vendors.json and Get-AvdVendorSignatures' {
  It 'loads and validates the checked-in vendor signature table cleanly' {
    $sigs = Get-AvdVendorSignatures
    $sigs.schema | Should -Be 'avd-current-state-vendor-signatures/v1'
    @($sigs.rules).Count | Should -BeGreaterOrEqual 12
    @($sigs.allowedVendors) | Should -Contain 'federalavd'
    @($sigs.allowedVendors) | Should -Contain 'nerdio'
    @($sigs.allowedVendors) | Should -Contain 'citrix-daas'
    @($sigs.allowedVendors) | Should -Contain 'liquidware-profileunity'
  }

  It 'rejects signature rules that attempt to inspect tag values or use unknown vendors' {
    $badVal = Join-Path $TestDrive 'bad-tagval.json'
    @{
      schema             = 'avd-current-state-vendor-signatures/v1'
      allowedVendors     = @('nerdio')
      allowedRoles       = @('autoscaler')
      allowedConfidences = @('heuristic-tag')
      rules              = @(@{
          id         = 'bad-tag-val'
          vendor     = 'nerdio'
          role       = 'autoscaler'
          confidence = 'heuristic-tag'
          matchKind  = 'tag-key-prefix'
          match      = @{ keyPrefix = 'NMW_'; tagValue = 'secret-customer-name' }
        })
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $badVal -Encoding ascii
    { Get-AvdVendorSignatures -Path $badVal } | Should -Throw '*tag values*'

    $badVendor = Join-Path $TestDrive 'bad-vendor.json'
    @{
      schema             = 'avd-current-state-vendor-signatures/v1'
      allowedVendors     = @('nerdio')
      allowedRoles       = @('autoscaler')
      allowedConfidences = @('heuristic-tag')
      rules              = @(@{
          id         = 'bad-v'
          vendor     = 'unknown-vendor'
          role       = 'autoscaler'
          confidence = 'heuristic-tag'
          matchKind  = 'tag-key-prefix'
          match      = @{ keyPrefix = 'X_' }
        })
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $badVendor -Encoding ascii
    { Get-AvdVendorSignatures -Path $badVendor } | Should -Throw '*unknown vendor*'
  }
}

Describe 'Get-AvdJoinModel (zero-PII scrubbing)' {
  It 'classifies entra-id, adds, hybrid-entra, entra-ds, mixed, and unknown without leaking DomainName/OUPath' {
    $extEntra = ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm1/extensions/aad"; properties = @{ type = 'AADLoginForWindows' } }
    $extAdds = ConvertTo-Obj @{
      id         = "$($script:sub)/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm2/extensions/joindomain"
      properties = @{
        type     = 'JsonADDomainExtension'
        settings = @{ DomainName = 'corp.secret.example'; OUPath = 'OU=Sensitive,DC=corp'; User = 'svc_join@secret.example' }
      }
    }
    $devHybrid = ConvertTo-Obj @{ trustType = 'ServerAd' }
    $edsRow = ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg/providers/Microsoft.AAD/domainServices/eds" }

    (Get-AvdJoinModel -Extensions @($extEntra)).joinModel | Should -Be 'entra-id'
    $addsOut = Get-AvdJoinModel -Extensions @($extAdds)
    $addsOut.joinModel | Should -Be 'adds'
    ($addsOut | ConvertTo-Json) | Should -Not -Match 'corp\.secret\.example|OU=Sensitive|svc_join'

    (Get-AvdJoinModel -Extensions @($extAdds) -EntraDevices @($devHybrid)).joinModel | Should -Be 'hybrid-entra'
    (Get-AvdJoinModel -Extensions @($extAdds) -DomainServices @($edsRow)).joinModel | Should -Be 'entra-ds'
    (Get-AvdJoinModel -Extensions @($extEntra, $extAdds)).joinModel | Should -Be 'mixed'
    (Get-AvdJoinModel -Extensions @()).joinModel | Should -Be 'unknown'
  }
}

Describe 'Get-AvdConnectivityTopology' {
  It 'recognizes Standalone, VirtualWan, HubPeered, ExpressRoute, AzureFirewallDirect, DefaultOutbound, and multi-prefix without leaking DNS IPs' {
    $vnetId = "$($script:sub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-1"
    $rtId = "$($script:sub)/resourceGroups/rg-net/providers/Microsoft.Network/routeTables/rt-1"

    $vnetNat = ConvertTo-Obj @{
      id = $vnetId
      properties = @{
        addressSpace = @{ addressPrefixes = @('10.10.0.0/22', '10.11.0.0/22') }
        dhcpOptions  = @{ dnsServers = @('10.10.0.4', '10.10.0.5') }
        subnets      = @(@{ id = "$vnetId/subnets/hosts"; name = 'hosts'; properties = @{ natGateway = @{ id = "$vnetId/nat" } } })
      }
    }
    $natTopo = Get-AvdConnectivityTopology -Vnet $vnetNat
    $natTopo.connectivityMode | Should -Be 'Standalone'
    $natTopo.multiPrefix | Should -BeTrue
    $natTopo.prefixCount | Should -Be 2
    $natTopo.hasCustomDns | Should -BeTrue
    ($natTopo | ConvertTo-Json) | Should -Not -Match '10\.10\.0\.4|10\.10\.0\.5'

    $vnetVwan = ConvertTo-Obj @{
      id = $vnetId
      properties = @{ addressSpace = @{ addressPrefixes = @('10.10.0.0/22') }; subnets = @(@{ id = "$vnetId/subnets/hosts"; name = 'hosts'; properties = @{} }) }
    }
    $vhub = ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-vwan/providers/Microsoft.Network/virtualHubs/vhub-1"; remote = $vnetId }
    (Get-AvdConnectivityTopology -Vnet $vnetVwan -VirtualHubs @($vhub)).connectivityMode | Should -Be 'VirtualWan'

    $vnetEr = ConvertTo-Obj @{
      id = $vnetId
      properties = @{ addressSpace = @{ addressPrefixes = @('10.10.0.0/22') }; subnets = @(@{ id = "$vnetId/subnets/gw"; name = 'GatewaySubnet'; properties = @{} }) }
    }
    (Get-AvdConnectivityTopology -Vnet $vnetEr).connectivityMode | Should -Be 'ExpressRoute'

    $rt = ConvertTo-Obj @{ id = $rtId; properties = @{ routes = @(@{ properties = @{ addressPrefix = '0.0.0.0/0'; nextHopType = 'VirtualAppliance' } }) } }
    $vnetFw = ConvertTo-Obj @{
      id = $vnetId
      properties = @{ addressSpace = @{ addressPrefixes = @('10.10.0.0/22') }; subnets = @(@{ id = "$vnetId/subnets/hosts"; name = 'hosts'; properties = @{ routeTable = @{ id = $rtId } } }) }
    }
    $fw = ConvertTo-Obj @{ id = "$vnetId/fw"; properties = @{ ipConfigurations = @(@{ subnet = "$vnetId/subnets/AzureFirewallSubnet" }) } }
    (Get-AvdConnectivityTopology -Vnet $vnetFw -RouteTables @($rt) -AzureFirewalls @($fw)).connectivityMode | Should -Be 'AzureFirewallDirect'

    $vnetDef = ConvertTo-Obj @{
      id = $vnetId
      properties = @{ addressSpace = @{ addressPrefixes = @('10.10.0.0/22') }; subnets = @(@{ id = "$vnetId/subnets/hosts"; name = 'hosts'; properties = @{} }) }
    }
    (Get-AvdConnectivityTopology -Vnet $vnetDef).connectivityMode | Should -Be 'DefaultOutbound'
    (Get-AvdConnectivityTopology -Vnet $null).connectivityMode | Should -Be 'Unknown'
  }

  It 'handles single-subnet VNets cleanly under StrictMode Latest' {
    Set-StrictMode -Version Latest
    $vnetId = "$($script:sub)/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-single"
    $vnetSingle = ConvertTo-Obj @{
      id = $vnetId
      properties = @{
        addressSpace = @{ addressPrefixes = @('10.20.0.0/24') }
        subnets      = @(@{ id = "$vnetId/subnets/hosts"; name = 'hosts'; properties = @{} })
      }
    }
    $natSubnet = ConvertTo-Obj @{
      id         = "$vnetId/subnets/hosts"
      name       = 'hosts'
      properties = @{ natGateway = @{ id = "$vnetId/nat" } }
    }

    (Get-AvdConnectivityTopology -Vnet $vnetSingle).connectivityMode | Should -Be 'DefaultOutbound'
    (Get-AvdConnectivityTopology -Vnet $vnetSingle -HostSubnets @($natSubnet)).connectivityMode | Should -Be 'Standalone'
  }
}

Describe 'Get-AvdManagementPlaneClassification and Tier B VDI Clusters' {
  It 'classifies vendor planes with confidence precedence and never leaks tag values' {
    $rows = @{
      'microsoft.desktopvirtualization/hostpools' = @(ConvertTo-Obj @{
          id   = "$($script:sub)/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp1"
          tags = @{ NMW_ENV = 'secret-customer-tag-value'; ServiceWorkload = 'AVD'; FSLogixPath = '\\secret\share'; FederalAVDVersion = '2.0' }
        })
      'microsoft.compute/virtualmachines' = @(ConvertTo-Obj @{
          id   = "$($script:sub)/resourceGroups/rg-avd/providers/Microsoft.Compute/virtualMachines/vm1"
          plan = @{ publisher = 'nerdio'; product = 'nerdio-manager-enterprise' }
        })
      'microsoft.compute/virtualmachines/extensions' = @(
        ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-avd/providers/Microsoft.Compute/virtualMachines/vm1/extensions/pu"; properties = @{ type = 'ProfileUnityAgent' } }
        ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-avd/providers/Microsoft.Compute/virtualMachines/vm1/extensions/cid"; properties = @{ type = 'StratusphereCIDKey' } }
      )
    }
    $planes = @(Get-AvdManagementPlaneClassification -Rows $rows)
    ($planes | Where-Object { $_.vendor -eq 'nerdio' }).confidence | Should -Be 'confirmed-resource'
    ($planes | Where-Object { $_.vendor -eq 'native-avd' }).confidence | Should -Be 'confirmed-resource'
    ($planes | Where-Object { $_.vendor -eq 'federalavd' }).confidence | Should -Be 'heuristic-tag'
    ($planes | Where-Object { $_.vendor -eq 'microsoft-lza' }).confidence | Should -Be 'heuristic-tag'
    ($planes | Where-Object { $_.vendor -eq 'liquidware-profileunity' }).confidence | Should -Be 'confirmed-extension'
    ($planes | Where-Object { $_.vendor -eq 'liquidware-stratusphere' }).confidence | Should -Be 'confirmed-extension'
    ($planes | ConvertTo-Json) | Should -Not -Match 'secret-customer-tag-value|\\\\secret'
  }

  It 'separates Tier B non-AVD VDI & Azure Local clusters from ordinary IaaS VMs and enforces estate floor' {
    $ctxVms = 1..3 | ForEach-Object {
      ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-ctx/providers/Microsoft.Compute/virtualMachines/ctx$_"; location = 'eastus2'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' } } }
    }
    $hciVm = ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-ctx/providers/Microsoft.AzureStackHCI/virtualMachineInstances/hci1"; location = 'eastus2'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' } } }
    $iaasVm = ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-app/providers/Microsoft.Compute/virtualMachines/sql01"; location = 'eastus2'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_E8s_v5' } } }
    $exts = @(
      (1..3 | ForEach-Object { ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-ctx/providers/Microsoft.Compute/virtualMachines/ctx$_/extensions/vda"; properties = @{ type = 'CitrixVDA' } } })
      (ConvertTo-Obj @{ id = "$($script:sub)/resourceGroups/rg-ctx/providers/Microsoft.AzureStackHCI/virtualMachineInstances/hci1/extensions/vda"; properties = @{ type = 'CitrixVDA' } })
    )
    $rows = @{
      'microsoft.compute/virtualmachines'              = @($ctxVms + $iaasVm)
      'microsoft.azurestackhci/virtualmachineinstances' = @($hciVm)
      'microsoft.compute/virtualmachines/extensions'   = $exts
    }
    $summary = Get-AvdVdiClusterSummary -Rows $rows -Source 'estate'
    $summary.unattributedVmCount | Should -Be 1
    @($summary.vdiClusters).Count | Should -Be 1
    $summary.vdiClusters[0].id | Should -Match '^vdi-[0-9a-f]{8}$'
    $summary.vdiClusters[0].hostPlacement | Should -Be 'mixed'
    $summary.vdiClusters[0].clusterHostsBand | Should -Be '3-9'
    ($summary.vdiClusters[0] | ConvertTo-Json) | Should -Not -Match 'rg-ctx|ctx1|sql01'

    { ConvertTo-AvdClusterBand -Count 2 -Source 'estate' } | Should -Throw '*small-cell*'
    ConvertTo-AvdClusterBand -Count 2 -Source 'lab' | Should -Be '1-2'
  }
}

Describe 'Get-LzRebuildMap -Mode brownfield' {
  It 'resolves custom names, AD DS Intune, multi-prefix VNet, no-PE spoke, and VirtualWan without breaking greenfield mode' {
    $rg = "$($script:sub)/resourceGroups/rg-custom-vdi"
    $hp = "$rg/providers/Microsoft.DesktopVirtualization/hostPools/hp-custom-apps"
    $vnet = "$rg/providers/Microsoft.Network/virtualNetworks/vnet-custom"
    $vm = "$rg/providers/Microsoft.Compute/virtualMachines/customvm01"
    $rows = @{
      'microsoft.desktopvirtualization/hostpools' = @(ConvertTo-Obj @{ id = $hp; name = 'hp-custom-apps'; location = 'eastus2'; properties = @{ hostPoolType = 'Pooled'; maxSessionLimit = 10 } })
      'microsoft.desktopvirtualization/hostpools/sessionhosts' = @(ConvertTo-Obj @{ id = "$hp/sessionHosts/customvm01"; properties = @{ resourceId = $vm } })
      'microsoft.compute/virtualmachines' = @(ConvertTo-Obj @{ id = $vm; name = 'customvm01'; properties = @{ networkProfile = @{ networkInterfaces = @(@{ id = "$vm-nic" }) } } })
      'microsoft.compute/virtualmachines/extensions' = @(ConvertTo-Obj @{ id = "$vm/extensions/joindomain"; properties = @{ type = 'JsonADDomainExtension' } })
      'microsoft.network/networkinterfaces' = @(ConvertTo-Obj @{ id = "$vm-nic"; properties = @{ ipConfigurations = @(@{ properties = @{ subnet = @{ id = "$vnet/subnets/vdi" } } }) } })
      'microsoft.network/virtualnetworks' = @(ConvertTo-Obj @{ id = $vnet; name = 'vnet-custom'; properties = @{ addressSpace = @{ addressPrefixes = @('10.10.0.0/16', '10.11.0.0/16') }; subnets = @(@{ id = "$vnet/subnets/vdi"; name = 'vdi'; properties = @{ addressPrefix = '10.10.1.0/24' } }) } })
      'microsoft.network/virtualhubs' = @(ConvertTo-Obj @{ id = "$rg/providers/Microsoft.Network/virtualHubs/vhub"; remote = $vnet })
    }
    $gf = (Get-LzRebuildMap -Rows $rows -ParameterList $script:params)[0].parameters
    $gf.namePrefix.status | Should -Be 'ambiguous'
    $gf.enrollInIntune.status | Should -Be 'unexpressible'
    $gf.connectivityMode.status | Should -Be 'unexpressible'
    $gf.spokeAddressPrefix.status | Should -Be 'unexpressible'
    $gf.privateEndpointSubnetPrefix.status | Should -Be 'unexpressible'

    $bfMap = (Get-LzRebuildMap -Rows $rows -ParameterList $script:params -Mode brownfield)[0]
    $bf = $bfMap.parameters
    $bf.namePrefix.status | Should -Be 'derived'
    $bf.enrollInIntune.status | Should -Be 'derived'
    $bf.connectivityMode.value | Should -Be 'VirtualWan'
    $bf.spokeAddressPrefix.value | Should -Be '10.10.0.0/16'
    $bf.privateEndpointSubnetPrefix.status | Should -Be 'derived'
    $bfMap.joinModel | Should -Be 'adds'
    $bfMap.connectivityTopology.multiPrefix | Should -BeTrue
  }
}

Describe 'AvdDrift vendorActors safety rules' {
  It 'rejects vendorActor rules targeting IAM, Key Vault, NSG, or route tables' {
    $goodSpn = '11111111-2222-3333-4444-555555555555'
    (Test-DriftVendorActorRule -Rule (ConvertTo-Obj @{ id = 'nerdio-vm'; actorType = 'AppId'; actor = $goodSpn; types = @('microsoft.compute/virtualmachines') })).IsValid | Should -BeTrue
    (Test-DriftVendorActorRule -Rule (ConvertTo-Obj @{ id = 'bad-wildcard'; actorType = 'AppId'; actor = '*'; types = @('microsoft.compute/virtualmachines') })).IsValid | Should -BeFalse
    foreach ($forbidden in @('microsoft.authorization/roleassignments', 'microsoft.keyvault/vaults', 'microsoft.network/networksecuritygroups', 'microsoft.network/routetables')) {
      (Test-DriftVendorActorRule -Rule (ConvertTo-Obj @{ id = 'bad-sec'; actorType = 'AppId'; actor = $goodSpn; types = @($forbidden) })).IsValid | Should -BeFalse
    }
  }

  It 'attributes approved vendorActor compute changes as vendor-automation and blocks unapproved or security changes' {
    $spn = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    $vRule = ConvertTo-Obj @{ id = 'nerdio-scale'; actorType = 'AppId'; actor = $spn; types = @('microsoft.desktopvirtualization/hostpools/sessionhosts') }
    $vmChange = ConvertTo-Obj @{
      id = 'c1'; source = 'activity-log'; resourceId = '/subscriptions/s/resourcegroups/rg/providers/microsoft.desktopvirtualization/hostpools/hp/sessionhosts/h1'
      type = 'microsoft.desktopvirtualization/hostpools/sessionhosts'; changeType = 'Update'; timestamp = [datetime]::UtcNow
      actorType = 'AppId'; actor = $spn; clientType = ''; operation = 'microsoft.desktopvirtualization/hostpools/sessionhosts/write'; correlationId = ''; properties = @()
    }
    $iamChange = ConvertTo-Obj @{
      id = 'c2'; source = 'activity-log'; resourceId = '/subscriptions/s/providers/microsoft.authorization/roleassignments/r1'
      type = 'microsoft.authorization/roleassignments'; changeType = 'Update'; timestamp = [datetime]::UtcNow
      actorType = 'AppId'; actor = $spn; clientType = ''; operation = 'microsoft.authorization/roleassignments/write'; correlationId = ''; properties = @()
    }

    $unapproved = Get-DriftAttribution -Changes @($vmChange) -VendorActors @($vRule) -Approval @{}
    $unapproved[0].by | Should -Be 'unexplained'
    $unapproved[0].wouldMatch | Should -Contain 'nerdio-scale'

    $approved = Get-DriftAttribution -Changes @($vmChange, $iamChange) -VendorActors @($vRule) -Approval @{ 'nerdio-scale' = 'approved' }
    $approved[0].by | Should -Be 'vendor-automation'
    $approved[1].by | Should -Be 'unexplained'
  }
}

Describe 'Microsoft Linux Broker for AVD Access detection and drift guard' {
  It 'detects microsoft-linux-broker from broker-role tag key without leaking tag values and clusters Linux VMs into Tier B' {
    $linuxVms = 1..3 | ForEach-Object {
      ConvertTo-Obj @{
        id         = "$($script:sub)/resourceGroups/rg-lbroker/providers/Microsoft.Compute/virtualMachines/lx$_"
        location   = 'eastus2'
        tags       = @{ 'broker-role' = 'linux-host'; 'custom-secret' = 'never-leak-this-value' }
        properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' } }
      }
    }
    $rows = @{
      'microsoft.compute/virtualmachines' = @($linuxVms)
    }

    $planes = @(Get-AvdManagementPlaneClassification -Rows $rows)
    $lbPlane = $planes | Where-Object { $_.vendor -eq 'microsoft-linux-broker' }
    $lbPlane | Should -Not -BeNullOrEmpty
    $lbPlane.role | Should -Be 'broker'
    $lbPlane.confidence | Should -Be 'heuristic-tag'
    ($planes | ConvertTo-Json) | Should -Not -Match 'linux-host|never-leak-this-value'

    $summary = Get-AvdVdiClusterSummary -Rows $rows -Source 'estate'
    $summary.unattributedVmCount | Should -Be 0
    @($summary.vdiClusters).Count | Should -Be 1
    $summary.vdiClusters[0].clusterHostsBand | Should -Be '3-9'
    ($summary.vdiClusters[0].managementPlanes | Where-Object { $_.vendor -eq 'microsoft-linux-broker' }).role | Should -Be 'broker'
    ($summary.vdiClusters[0] | ConvertTo-Json) | Should -Not -Match 'rg-lbroker|lx1|linux-host|never-leak-this-value'
  }

  It 'allows scoped microsoft-linux-broker scaling Function AppId rule for VMs and rejects security types' {
    $fnSpn = '22222222-3333-4444-5555-666666666666'
    $goodRule = ConvertTo-Obj @{ id = 'linux-broker-scale'; actorType = 'AppId'; actor = $fnSpn; types = @('microsoft.compute/virtualmachines') }
    (Test-DriftVendorActorRule -Rule $goodRule).IsValid | Should -BeTrue
    (Test-DriftVendorActorRule -Rule (ConvertTo-Obj @{ id = 'linux-broker-kv'; actorType = 'AppId'; actor = $fnSpn; types = @('microsoft.keyvault/vaults') })).IsValid | Should -BeFalse
    (Test-DriftVendorActorRule -Rule (ConvertTo-Obj @{ id = 'linux-broker-iam'; actorType = 'AppId'; actor = $fnSpn; types = @('microsoft.authorization/roleassignments') })).IsValid | Should -BeFalse

    $vmPower = ConvertTo-Obj @{
      id = 'lb1'; source = 'activity-log'; resourceId = '/subscriptions/s/resourcegroups/rg/providers/microsoft.compute/virtualmachines/lx1'
      type = 'microsoft.compute/virtualmachines'; changeType = 'Update'; timestamp = [datetime]::UtcNow
      actorType = 'AppId'; actor = $fnSpn; clientType = ''; operation = 'microsoft.compute/virtualmachines/start/action'; correlationId = ''; properties = @()
    }
    $attr = Get-DriftAttribution -Changes @($vmPower) -VendorActors @($goodRule) -Approval @{ 'linux-broker-scale' = 'approved' }
    $attr[0].by | Should -Be 'vendor-automation'
  }
}

Describe 'Microsoft.HybridCompute/machines classification in Get-AvdVdiClusterSummary' {
  It 'classifies non-HCI Arc servers as avd-hybrid without double-counting Azure Local VMI parent machines' {
    $hybMachines = 1..3 | ForEach-Object {
      ConvertTo-Obj @{
        id       = "$($script:sub)/resourceGroups/rg-hyb-vdi/providers/Microsoft.HybridCompute/machines/hybnode-$_"
        location = 'eastus2'
      }
    }
    $hciParent = ConvertTo-Obj @{
      id       = "$($script:sub)/resourceGroups/rg-azl-vdi/providers/Microsoft.HybridCompute/machines/azlnode-1"
      location = 'eastus2'
    }
    $hciVmi = ConvertTo-Obj @{
      id       = "$($script:sub)/resourceGroups/rg-azl-vdi/providers/Microsoft.HybridCompute/machines/azlnode-1/providers/Microsoft.AzureStackHCI/virtualMachineInstances/default"
      location = 'eastus2'
    }
    $unattributedArc = ConvertTo-Obj @{
      id       = "$($script:sub)/resourceGroups/rg-app-arc/providers/Microsoft.HybridCompute/machines/apparc-1"
      location = 'eastus2'
    }
    $arcExts = @(
      (1..3 | ForEach-Object {
        ConvertTo-Obj @{
          id         = "$($script:sub)/resourceGroups/rg-hyb-vdi/providers/Microsoft.HybridCompute/machines/hybnode-$_/extensions/vda"
          properties = @{ type = 'CitrixVDA' }
        }
      })
      (ConvertTo-Obj @{
        id         = "$($script:sub)/resourceGroups/rg-azl-vdi/providers/Microsoft.HybridCompute/machines/azlnode-1/extensions/vda"
        properties = @{ type = 'CitrixVDA' }
      })
    )
    $rows = @{
      'microsoft.hybridcompute/machines'                = @($hybMachines + $hciParent + $unattributedArc)
      'microsoft.azurestackhci/virtualmachineinstances' = @($hciVmi)
      'microsoft.hybridcompute/machines/extensions'     = $arcExts
    }

    $summary = Get-AvdVdiClusterSummary -Rows $rows -Source 'lab'
    $summary.unattributedVmCount | Should -Be 1
    @($summary.vdiClusters).Count | Should -Be 2
    $hybCluster = @($summary.vdiClusters | Where-Object { $_.hostPlacement -eq 'avd-hybrid' })
    $azlCluster = @($summary.vdiClusters | Where-Object { $_.hostPlacement -eq 'azure-local' })
    $hybCluster.Count | Should -Be 1
    $azlCluster.Count | Should -Be 1
    $hybCluster[0].clusterHostsBand | Should -Be '3-9'
    $azlCluster[0].clusterHostsBand | Should -Be '1-2'
    ($summary | ConvertTo-Json -Depth 10) | Should -Not -Match 'hybnode|azlnode|apparc|rg-hyb|rg-azl|rg-app'
  }
}
