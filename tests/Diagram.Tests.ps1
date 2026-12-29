#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline Phase 2 Architecture Diagram Engine & CLI tests (SPEC.md & phase2-diagram-spec.md section 9).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:entry = Join-Path $script:root 'Export-AvdDiagram.ps1'
  Import-Module (Join-Path $script:root 'lib/AvdPseudonym.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdAsBuilt.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdReport.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdDiagram.psm1') -Force

  if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  }

  function Write-DiagJson {
    param([string]$Path, $Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
    $json = $Data | ConvertTo-Json -Depth 14
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
  }

  function New-RichTopologyPackage {
    param(
      [string]$BaseDir,
      [switch]$MultiSub,
      [switch]$MixedMgChain,
      [int]$ExtraSpokeCount = 0,
      [string]$HostileName = ''
    )
    $pkg = Join-Path $BaseDir 'pkg'
    $sub1Guid = '00000000-0000-0000-0000-000000000001'
    $sub2Guid = '00000000-0000-0000-0000-000000000002'
    $sub1 = Join-Path $pkg 'sub-contoso-avd'
    $res1 = Join-Path $sub1 'rebuild/resources'
    $rest1 = Join-Path $sub1 'rebuild/rest'

    Write-DiagJson -Path (Join-Path $pkg 'manifest.json') -Data @{
      PackageName  = 'avd-current-state-test'
      GeneratedUtc = '2026-12-28T00:00:00Z'
      TenantId     = '00000000-0000-0000-0000-000000000099'
      TenantDomain = 'contoso.example'
    }

    $subRows1 = @(
      @{
        id             = "/subscriptions/$sub1Guid"
        subscriptionId = $sub1Guid
        name           = 'sub-contoso-avd'
        properties     = @{
          managementGroupAncestorsChain = @(
            @{ name = 'mg-root'; displayName = 'Contoso Root MG' },
            @{ name = 'mg-avd'; displayName = 'AVD Landing Zone MG' }
          )
        }
      }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.resources-subscriptions.json') -Data $subRows1
    Write-DiagJson -Path (Join-Path $res1 'microsoft.resources-subscriptions-resourcegroups.json') -Data @(
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net"; name = 'rg-contoso-net'; location = 'eastus' },
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd"; name = 'rg-contoso-avd'; location = 'eastus' }
    )

    $hubId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworks/vnet-contoso-hub"
    $spoke1Id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworks/vnet-contoso-spoke1"
    $spoke2Id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworks/vnet-contoso-spoke2"
    $remoteId = '/subscriptions/00000000-0000-0000-0000-000000000009/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-external-remote'

    $fwSubnetId = "$hubId/subnets/AzureFirewallSubnet"
    $gwSubnetId = "$hubId/subnets/GatewaySubnet"
    $avdSubnetId = "$spoke1Id/subnets/snet-contoso-hosts"
    $peSubnetId = "$spoke1Id/subnets/snet-contoso-pe"
    $rtId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/routeTables/rt-contoso-fw"

    $vnets1 = @(
      @{
        id         = $hubId
        name       = 'vnet-contoso-hub'
        location   = 'eastus'
        tags       = @{ Environment = 'ContosoProd' }
        properties = @{
          addressSpace         = @{ addressPrefixes = @('10.10.0.0/16') }
          dhcpOptions          = @{ dnsServers = @('10.10.1.4', '10.10.1.5') }
          enableDdosProtection = $true
          subnets              = @(
            @{ id = $gwSubnetId; name = 'GatewaySubnet'; properties = @{ addressPrefix = '10.10.0.0/27' } },
            @{ id = $fwSubnetId; name = 'AzureFirewallSubnet'; properties = @{ addressPrefix = '10.10.1.0/26' } }
          )
          virtualNetworkPeerings = @(
            @{ name = 'hub-to-spoke1'; properties = @{ remoteVirtualNetwork = @{ id = $spoke1Id }; peeringState = 'Connected'; allowForwardedTraffic = $true; useRemoteGateways = $false } },
            @{ name = 'hub-to-spoke2'; properties = @{ remoteVirtualNetwork = @{ id = $spoke2Id }; peeringState = 'Connected'; allowForwardedTraffic = $true; useRemoteGateways = $false } },
            @{ name = 'hub-to-remote'; properties = @{ remoteVirtualNetwork = @{ id = $remoteId }; peeringState = 'Connected' } }
          )
        }
      },
      @{
        id         = $spoke1Id
        name       = 'vnet-contoso-spoke1'
        location   = 'eastus'
        properties = @{
          addressSpace = @{ addressPrefixes = @('10.20.0.0/16') }
          subnets      = @(
            @{
              id         = $avdSubnetId
              name       = 'snet-contoso-hosts'
              properties = @{
                addressPrefix        = '10.20.1.0/24'
                networkSecurityGroup = @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/networkSecurityGroups/nsg-hosts" }
                routeTable           = @{ id = $rtId }
              }
            },
            @{
              id         = $peSubnetId
              name       = 'snet-contoso-pe'
              properties = @{ addressPrefix = '10.20.2.0/24' }
            }
          )
          virtualNetworkPeerings = @(
            @{ name = 'spoke1-to-hub'; properties = @{ remoteVirtualNetwork = @{ id = $hubId }; peeringState = 'Connected'; allowForwardedTraffic = $false; useRemoteGateways = $true } }
          )
        }
      },
      @{
        id         = $spoke2Id
        name       = 'vnet-contoso-spoke2'
        location   = 'eastus'
        properties = @{
          addressSpace           = @{ addressPrefixes = @('10.30.0.0/16') }
          subnets                = @(@{ id = "$spoke2Id/subnets/snet-app"; name = 'snet-app'; properties = @{ addressPrefix = '10.30.1.0/24' } })
          virtualNetworkPeerings = @() # MissingReciprocal from hub-to-spoke2!
        }
      }
    )

    for ($i = 1; $i -le $ExtraSpokeCount; $i++) {
      $spId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworks/vnet-extra-$('{0:D2}' -f $i)"
      $state = if ($i -eq $ExtraSpokeCount) { 'Disconnected' } else { 'Connected' }
      $vnets1 += @{
        id         = $spId
        name       = "vnet-extra-$('{0:D2}' -f $i)"
        location   = 'eastus'
        properties = @{
          addressSpace           = @{ addressPrefixes = @("10.$(40 + $i).0.0/16") }
          subnets                = @(@{ id = "$spId/subnets/snet-w"; name = 'snet-w'; properties = @{ addressPrefix = "10.$(40 + $i).1.0/24" } })
          virtualNetworkPeerings = @(@{ name = "p-$i"; properties = @{ remoteVirtualNetwork = @{ id = $hubId }; peeringState = $state } })
        }
      }
    }

    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-virtualnetworks.json') -Data $vnets1
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-routetables.json') -Data @(
      @{ id = $rtId; name = 'rt-contoso-fw'; properties = @{ routes = @(@{ name = 'default'; properties = @{ addressPrefix = '0.0.0.0/0'; nextHopType = 'VirtualAppliance' } }) } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-azurefirewalls.json') -Data @(
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/azureFirewalls/fw-contoso"; name = 'fw-contoso'; location = 'eastus'; properties = @{ sku = @{ name = 'AZFW_VNet' }; ipConfigurations = @(@{ properties = @{ subnet = @{ id = $fwSubnetId } } }) } }
    )
    $gwId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworkGateways/gw-contoso"
    $lgwId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/localNetworkGateways/lgw-onprem"
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-virtualnetworkgateways.json') -Data @(
      @{ id = $gwId; name = 'gw-contoso'; location = 'eastus'; properties = @{ gatewayType = 'Vpn'; sku = @{ name = 'VpnGw2AZ' }; ipConfigurations = @(@{ properties = @{ subnet = @{ id = $gwSubnetId } } }) } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-localnetworkgateways.json') -Data @(
      @{ id = $lgwId; name = 'lgw-onprem'; location = 'eastus'; properties = @{ gatewayIpAddress = '198.51.100.10'; localNetworkAddressSpace = @{ addressPrefixes = @('192.168.0.0/16') } } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-connections.json') -Data @(
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/connections/conn-onprem"; name = 'conn-onprem'; properties = @{ connectionType = 'IPsec'; connectionStatus = 'Connected'; virtualNetworkGateway1 = @{ id = $gwId }; localNetworkGateway2 = @{ id = $lgwId } } }
    )

    $hpName = if ($HostileName) { $HostileName } else { 'hp-contoso-pooled' }
    $hpId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostPools/$hpName"
    $agId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-contoso-desktop"
    $wsId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/workspaces/ws-contoso"
    $spId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/scalingPlans/sp-contoso"
    $vmId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.Compute/virtualMachines/vm-contoso-01"
    $nicId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.Network/networkInterfaces/nic-contoso-01"
    $stId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.Storage/storageAccounts/stcontosoprofiles"
    $peId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/privateEndpoints/pe-contoso-fslogix"
    $dzId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/privateDnsZones/privatelink.file.core.windows.net"

    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-hostpools.json') -Data @(
      @{ id = $hpId; name = $hpName; location = 'eastus'; properties = @{ hostPoolType = 'Pooled'; loadBalancerType = 'BreadthFirst'; maxSessionLimit = 8; friendlyName = 'Contoso Pooled Pool'; description = 'corp.contoso.local pool' } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-applicationgroups.json') -Data @(
      @{ id = $agId; name = 'ag-contoso-desktop'; location = 'eastus'; properties = @{ applicationGroupType = 'Desktop'; hostPoolArmPath = $hpId; friendlyName = 'Contoso Desktops' } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-workspaces.json') -Data @(
      @{ id = $wsId; name = 'ws-contoso'; location = 'eastus'; properties = @{ publicNetworkAccess = 'Enabled'; applicationGroupReferences = @($agId); friendlyName = 'Contoso Workspace' } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-scalingplans.json') -Data @(
      @{ id = $spId; name = 'sp-contoso'; location = 'eastus'; properties = @{ timeZone = 'Eastern Standard Time'; hostPoolReferences = @(@{ hostPoolArmPath = $hpId; scalingPlanEnabled = $true }) } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.compute-virtualmachines.json') -Data @(
      @{ id = $vmId; name = 'vm-contoso-01'; location = 'eastus'; properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' }; networkProfile = @{ networkInterfaces = @(@{ id = $nicId }) }; osProfile = @{ customData = 'Password=ExcludedCustomDataSecret123!' } } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.compute-virtualmachines-extensions.json') -Data @(
      @{ id = "$vmId/extensions/AADLoginForWindows"; name = 'AADLoginForWindows'; properties = @{ type = 'AADLoginForWindows'; settings = @{ mdmId = 'EXCLUDED_SETTINGS_SECRET' } } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-networkinterfaces.json') -Data @(
      @{ id = $nicId; name = 'nic-contoso-01'; properties = @{ virtualMachine = @{ id = $vmId }; ipConfigurations = @(@{ properties = @{ subnet = @{ id = $avdSubnetId } } }) } }
    )
    Write-DiagJson -Path (Join-Path $sub1 'avd-session-hosts.json') -Data @(
      @{ HostPoolName = $hpName; Name = "$hpName/vm-contoso-01.corp.contoso.local"; ResourceId = $vmId; Status = 'Available'; AssignedUser = 'alice@contoso.com' }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.storage-storageaccounts.json') -Data @(
      @{ id = $stId; name = 'stcontosoprofiles'; sku = @{ name = 'Premium_ZRS' }; properties = @{ azureFilesIdentityBasedAuthentication = @{ directoryServiceOptions = 'AADKERB' } } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-privateendpoints.json') -Data @(
      @{ id = $peId; name = 'pe-contoso-fslogix'; properties = @{ subnet = @{ id = $peSubnetId }; privateLinkServiceConnections = @(@{ properties = @{ privateLinkServiceId = $stId; groupIds = @('file') } }) } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-privatednszones.json') -Data @(
      @{ id = $dzId; name = 'privatelink.file.core.windows.net'; properties = @{ numberOfVirtualNetworkLinks = 1 } }
    )
    Write-DiagJson -Path (Join-Path $rest1 'private-dns-zone-groups.json') -Data @{
      status   = 'ok'
      parentId = $peId
      items    = @(@{ name = 'default'; properties = @{ privateDnsZoneConfigs = @(@{ properties = @{ privateDnsZoneId = $dzId } }) } })
    }

    if ($MultiSub) {
      $sub2 = Join-Path $pkg 'sub-contoso-shared'
      $res2 = Join-Path $sub2 'rebuild/resources'
      $sub2Row = if ($MixedMgChain) {
        @{ id = "/subscriptions/$sub2Guid"; subscriptionId = $sub2Guid; name = 'sub-contoso-shared' }
      } else {
        @{
          id             = "/subscriptions/$sub2Guid"
          subscriptionId = $sub2Guid
          name           = 'sub-contoso-shared'
          properties     = @{ managementGroupAncestorsChain = @(@{ name = 'mg-root'; displayName = 'Contoso Root MG' }) }
        }
      }
      Write-DiagJson -Path (Join-Path $res2 'microsoft.resources-subscriptions.json') -Data @($sub2Row)
      Write-DiagJson -Path (Join-Path $res2 'microsoft.network-virtualnetworks.json') -Data @()
      Write-DiagJson -Path (Join-Path $sub2 'avd-session-hosts.json') -Data @()
      Write-DiagJson -Path (Join-Path $sub2 'rebuild/rest/private-dns-zone-groups.json') -Data @{ status = 'ok'; items = @() }
    }

    return $pkg
  }
}

Describe 'Parameter resolution and conditional views' {
  It 'canonicalizes -Views and -Format with All overriding explicit entries' {
    Resolve-AvdDiagramFormats -Format @('Json', 'svg', 'Json') | Should -Be @('Json', 'Svg')
    Resolve-AvdDiagramFormats -Format @('Svg', 'All') | Should -Be @('Svg', 'Drawio', 'Mermaid', 'Json')
    { Resolve-AvdDiagramFormats -Format @() } | Should -Throw

    Resolve-AvdDiagramViews -Views @('network-topology', 'avd-logical', 'avd-logical') | Should -Be @('avd-logical', 'network-topology')
    { Resolve-AvdDiagramViews -Views @() } | Should -Throw

    $singleNoMg = [pscustomobject]@{ subscriptions = @([pscustomobject]@{ name = 's1' }); hasManagementGroupChain = $false }
    Resolve-AvdDiagramViews -Views @('All') -Model $singleNoMg | Should -Be @('avd-logical', 'network-topology')
    Resolve-AvdDiagramViews -Views @('estate-hierarchy') -Model $singleNoMg | Should -Be @('estate-hierarchy')

    $multiSub = [pscustomobject]@{ subscriptions = @([pscustomobject]@{ name = 's1' }, [pscustomobject]@{ name = 's2' }); hasManagementGroupChain = $false }
    Resolve-AvdDiagramViews -Views @('All') -Model $multiSub | Should -Be @('avd-logical', 'network-topology', 'estate-hierarchy')
  }
}

Describe 'Topology IR, Hub unification, peering evidence, and mixed MG fallback' {
  It 'resolves all 3 views, unified Hub, peering classification, and mixed MG-chain fallback' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'rich') -MultiSub -MixedMgChain
    $ir = Build-AvdTopologyModel -PackageRoot $pkg

    $ir.coverage.Keys.Count | Should -Be 44
    $ir.coverage['microsoft.network/virtualnetworks'] | Should -Be 'Collected'
    $ir.coverage['avd-session-hosts'] | Should -Be 'Collected'
    $ir.coverage['private-dns-zone-groups'] | Should -Be 'Collected'

    $hub = @($ir.vnets | Where-Object { $_.name -eq 'vnet-contoso-hub' })[0]
    $hub.role | Should -Be 'Hub'
    $hub.roleEvidence | Should -Contain 'GatewaySubnet'
    $hub.roleEvidence | Should -Contain 'AzureFirewallSubnet'
    $hub.roleEvidence | Should -Contain 'AzureFirewall'

    $pRecip = @($ir.peerings | Where-Object { $_.targetVnetName -eq 'vnet-contoso-spoke1' -or $_.sourceVnetName -eq 'vnet-contoso-spoke1' })[0]
    $pRecip.state | Should -Be 'Reciprocal'
    $pRecip.asymmetryNote | Should -Match 'AllowFwd mismatch'
    $pRecip.asymmetryNote | Should -Match 'UseRemoteGw mismatch'

    $pMiss = @($ir.peerings | Where-Object { $_.targetVnetName -eq 'vnet-contoso-spoke2' })[0]
    $pMiss.state | Should -Be 'MissingReciprocal'

    $pRem = @($ir.peerings | Where-Object { $_.targetVnetName -eq 'vnet-external-remote' })[0]
    $pRem.state | Should -Be 'RemoteNotCollected'

    # Redacted projection preserves reserved subnet names, masks prefixes, and emits C11-matching pseudonyms
    $keyRes = Resolve-AvdcsEstateKey -Ephemeral
    $red = ConvertTo-AvdRedactedTopologyModel -Model $ir -Key $keyRes.Key -KeySource $keyRes.Source
    $redHub = @($red.vnets | Where-Object { $_.role -eq 'Hub' })[0]
    $redHub.id | Should -Match '^vnet-[0-9a-f]{8}$'
    $redHub.prefixes | Should -Be @('/16')
    @($redHub.subnets | ForEach-Object { $_.name }) | Should -Contain 'GatewaySubnet'
    @($redHub.subnets | ForEach-Object { $_.name }) | Should -Contain 'AzureFirewallSubnet'

    $outDir = Join-Path $TestDrive 'rich-out'
    $bundle = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $outDir -Mode Redacted -Key $keyRes.Key -KeySource 'file' -Deterministic -Log
    $bundle.Files | Should -Contain 'avd-logical.svg'
    $bundle.Files | Should -Contain 'network-topology.svg'
    $bundle.Files | Should -Contain 'estate-hierarchy.svg'
    $bundle.Files | Should -Contain 'estate-diagrams.drawio'
    $bundle.Files | Should -Contain 'diagram-report.json'
    $bundle.Files | Should -Contain 'diagram.log'

    $estSvg = [System.IO.File]::ReadAllText((Join-Path $outDir 'estate-hierarchy.svg'))
    $estSvg | Should -Match 'Unknown / Uncollected MG'

    foreach ($svgFile in @('avd-logical.svg', 'network-topology.svg', 'estate-hierarchy.svg')) {
      $val = Test-AvdAsBuiltSvg -Path (Join-Path $outDir $svgFile)
      $val.DataUri | Should -Match '^data:image/svg\+xml;base64,'
    }
  }

  It 'classifies RouteServerSubnet VNets as Hub and emits empty-state cards on empty collector scope' {
    $emptyPkg = Join-Path $TestDrive 'empty-pkg'
    $subDir = Join-Path $emptyPkg 'sub-empty'
    [void][System.IO.Directory]::CreateDirectory((Join-Path $subDir 'rebuild/resources'))
    Write-DiagJson -Path (Join-Path $emptyPkg 'manifest.json') -Data @{ PackageName = 'empty' }

    $outEmpty = Join-Path $TestDrive 'empty-out'
    $bundle = Export-AvdDiagramBundle -PackagePath $emptyPkg -OutputPath $outEmpty -Mode Redacted -Deterministic
    $bundle.Views.Count | Should -Be 2
    $svgTxt = [System.IO.File]::ReadAllText((Join-Path $outEmpty 'network-topology.svg'))
    $svgTxt | Should -Match 'No Virtual Networks discovered in collected scope'
    (Test-AvdAsBuiltSvg -Path (Join-Path $outEmpty 'network-topology.svg')).Width | Should -BeGreaterThan 0

    $rsVnet = [pscustomobject]@{
      id = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/vnet-rs'
      properties = @{ subnets = @(@{ name = 'RouteServerSubnet' }) }
    }
    (Get-AvdAsBuiltVnetRole -Vnet $rsVnet).Role | Should -Be 'Hub'
  }
}

Describe 'Clutter ceilings and overflow edge worst-case rollup' {
  It 'collapses >12 VNets into an overflow card carrying worst-case collapsed peering state' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'big') -ExtraSpokeCount 14
    $out = Join-Path $TestDrive 'big-out'
    $bundle = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $out -Mode Redacted -Views @('network-topology') -Deterministic
    $netView = @($bundle.Views | Where-Object { $_.Id -eq 'network-topology' })[0]
    $netView.Truncated | Should -BeTrue
    $netView.OverflowCounts['vnets'] | Should -BeGreaterThan 0
    $svg = [System.IO.File]::ReadAllText((Join-Path $out 'network-topology.svg'))
    $svg | Should -Match '\+\d+ more VNets'
    $svg | Should -Match 'NonConnected'
  }
}

Describe 'Fail-closed redaction, Draw.io html=0, Mermaid sanitization, and secret falsifiers' {
  It 'rejects GUID, IPv4, full & compressed IPv6, email, UNC, workstation paths, FQDN, raw names, entity-encoded & split-tspan secrets' {
    $names = @('contoso', 'stcontosoprofiles', 'hp-contoso-pooled', 'Contoso Workspace')
    $redactedCases = @(
      @{ Label = 'guid';       Format = 'Text'; Content = 'sub 12345678-1234-1234-1234-1234567890ab' },
      @{ Label = 'ipv4';       Format = 'Text'; Content = 'address 10.20.30.40' },
      @{ Label = 'ipv6-full';  Format = 'Text'; Content = 'addr 2001:0db8:85a3:0000:0000:8a2e:0370:7334' },
      @{ Label = 'ipv6-comp';  Format = 'Text'; Content = 'addr 2001:db8::1' },
      @{ Label = 'ipv6-lo';    Format = 'Text'; Content = 'addr ::1' },
      @{ Label = 'email';      Format = 'Text'; Content = 'user alice@contoso.com' },
      @{ Label = 'unc';        Format = 'Text'; Content = 'share \\fileserver01\profiles' },
      @{ Label = 'win-path';   Format = 'Text'; Content = 'path C:\Users\alice\work\pkg' },
      @{ Label = 'unix-path';  Format = 'Text'; Content = 'path /home/alice/pkg' },
      @{ Label = 'fqdn';       Format = 'Text'; Content = 'host privatelink.file.core.windows.net' },
      @{ Label = 'joined-raw'; Format = 'Text'; Content = 'node contoso_avd_01' },
      @{ Label = 'raw-st';     Format = 'Text'; Content = 'storage stcontosoprofiles' },
      @{ Label = 'xml-sig';    Format = 'Svg';  Content = '<svg xmlns="http://www.w3.org/2000/svg"><text>https://x.blob.core.windows.net/c?sv=2023-01-01&amp;sig=abcdefghijklmnop</text></svg>' },
      @{ Label = 'split-span'; Format = 'Svg';  Content = '<svg xmlns="http://www.w3.org/2000/svg"><text>Bearer<tspan> </tspan>eyJhbGciOiJIUzI1NiJ9_abcdef12345</text></svg>' },
      @{ Label = 'split-pw';   Format = 'Svg';  Content = '<svg xmlns="http://www.w3.org/2000/svg"><text>Pass<tspan>word=</tspan>SuperSecret123!</text></svg>' }
    )
    foreach ($tc in $redactedCases) {
      $r = Test-AvdDiagramRedaction -Content $tc.Content -Format $tc.Format -Mode Redacted -SourceNames $names
      $r.Passed | Should -BeFalse -Because $tc.Label
    }

    # Unredacted mode rejects XML-escaped & split-tspan secrets too, while allowing real names
    $uSig = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>https://x.blob.core.windows.net/c?sv=2023-01-01&amp;sig=abcdefghijklmnop</text></svg>' -Format Svg -Mode Unredacted
    $uSig.Passed | Should -BeFalse
    $uSplit = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>Bearer<tspan> </tspan>eyJhbGciOiJIUzI1NiJ9_abcdef12345</text></svg>' -Format Svg -Mode Unredacted
    $uSplit.Passed | Should -BeFalse
    $uOk = Test-AvdDiagramRedaction -Content 'hp-contoso-pooled' -Format Text -Mode Unredacted -SourceNames $names
    $uOk.Passed | Should -BeTrue
  }

  It 'neutralizes hostile Draw.io HTML payloads with html=0 and sanitizes Mermaid directives and backticks' {
    $hostile = "hp<img src=x onerror=alert(1)>``alert(1)```u{2028}%%{init}%%#35;click subgraph end class linkStyle accTitle"
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'hostile') -HostileName $hostile
    $out = Join-Path $TestDrive 'hostile-out'

    $null = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $out -Mode Unredacted -Views @('avd-logical') -Deterministic
    $drawio = [System.IO.File]::ReadAllText((Join-Path $out 'estate-diagrams.drawio'))
    $mmd = [System.IO.File]::ReadAllText((Join-Path $out 'avd-logical.mmd'))

    # Every styled mxCell carries html=0 and hostile payload is XML-escaped
    $drawio | Should -Not -Match 'html=1'
    $drawio | Should -Not -Match '<img\s'
    $drawio | Should -Match '&lt;img src=x onerror=alert\(1\)&gt;'
    $drawio | Should -Match 'img/lib/azure2/'

    # Mermaid strips <, >, `, #35;, directives from labels, and emits valid node IDs only
    $hpLabelLine = ($mmd -split "`n" | Where-Object { $_ -match '^  hp_0\[' })[0]
    $hpLabelLine | Should -Not -BeNullOrEmpty
    $hpLabelLine | Should -Not -Match '<|>|`|#35;|%%\{init\}%%|\bclick\b|\bsubgraph\b|\bclass\b|\blinkStyle\b|\baccTitle\b'
    $mmd | Should -Not -Match '(?m)^\s*(click|subgraph|linkStyle\s+\D|accTitle)\b'
    foreach ($line in ($mmd -split "`n")) {
      if ($line -match '^\s*([A-Za-z0-9_]+)\[') {
        $Matches[1] | Should -Match '^[A-Za-z][A-Za-z0-9_]{0,63}$'
      }
    }
  }

  It 'allows Azure subnet delegations and avoids false positives on chrome/disclaimer words (Users, Risk) while blocking real leaks in Redacted mode' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'deleg-chrome') -MultiSub
    $sub1 = Join-Path $pkg 'sub-contoso-avd'
    $res1 = Join-Path $sub1 'rebuild/resources'
    $sub1Guid = '00000000-0000-0000-0000-000000000001'

    # Add rg-avd-users + tag { Category = Risk } + Microsoft.NetApp/volumes delegation + workstation path in description
    Write-DiagJson -Path (Join-Path $res1 'microsoft.resources-subscriptions-resourcegroups.json') -Data @(
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-avd-users"; name = 'rg-avd-users'; location = 'eastus'; tags = @{ Category = 'Risk' } },
      @{ id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net"; name = 'rg-contoso-net'; location = 'eastus' }
    )
    $vnets = Get-Content (Join-Path $res1 'microsoft.network-virtualnetworks.json') -Raw | ConvertFrom-Json
    $vnets[1].properties.subnets += [pscustomobject]@{
      id         = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-net/providers/Microsoft.Network/virtualNetworks/vnet-contoso-spoke1/subnets/snet-anf"
      name       = 'snet-anf'
      properties = @{
        addressPrefix = '10.20.3.0/24'
        delegations   = @(@{ name = 'anf'; properties = @{ serviceName = 'Microsoft.NetApp/volumes' } })
      }
    }
    Write-DiagJson -Path (Join-Path $res1 'microsoft.network-virtualnetworks.json') -Data $vnets

    $hps = Get-Content (Join-Path $res1 'microsoft.desktopvirtualization-hostpools.json') -Raw | ConvertFrom-Json
    $hps[0].properties.description = 'C:\Users\alice\secret'
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-hostpools.json') -Data $hps

    $out = Join-Path $TestDrive 'deleg-chrome-out'
    $bundle = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $out -Mode Redacted -Deterministic
    $bundle.Files | Should -Contain 'network-topology.svg'
    $bundle.Files | Should -Contain 'diagram-report.json'

    $netSvg = [System.IO.File]::ReadAllText((Join-Path $out 'network-topology.svg'))
    $netSvg | Should -Match '\[Microsoft\.NetApp/volumes\]'
    foreach ($fn in $bundle.Files) {
      $txt = [System.IO.File]::ReadAllText((Join-Path $out $fn))
      $txt | Should -Not -Match 'rg-avd-users|alice|secret'
    }
  }
}

Describe 'CLI Export-AvdDiagram.ps1, determinism, and stale-view pruning' {
  It 'produces byte-identical outputs across two -Deterministic runs and emits diagram-report.json only when Json is requested' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'det') -MultiSub
    $keyPath = Join-Path $TestDrive 'estate.key'
    $out1 = Join-Path $TestDrive 'det-1'
    $out2 = Join-Path $TestDrive 'det-2'

    $null = & $script:entry -PackagePath $pkg -OutputPath (Join-Path $TestDrive 'det-0') -KeyPath $keyPath -NewKey -Deterministic
    $null = & $script:entry -PackagePath $pkg -OutputPath $out1 -KeyPath $keyPath -Deterministic -Log
    $null = & $script:entry -PackagePath $pkg -OutputPath $out2 -KeyPath $keyPath -Deterministic -Log

    foreach ($fn in @('avd-logical.svg', 'network-topology.svg', 'estate-hierarchy.svg', 'avd-logical.mmd', 'network-topology.mmd', 'estate-hierarchy.mmd', 'estate-diagrams.drawio', 'diagram-report.json', 'diagram.log')) {
      [System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $out1 $fn))) |
        Should -Be ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $out2 $fn)))) -Because $fn
    }

    # Unredacted mode stamps PRIVATE - UNREDACTED and allows real names
    $outUnred = Join-Path $TestDrive 'det-unredacted'
    $null = & $script:entry -PackagePath $pkg -OutputPath $outUnred -Mode Unredacted -Deterministic -Log
    [System.IO.File]::ReadAllText((Join-Path $outUnred 'avd-logical.svg')) | Should -Match 'PRIVATE'
    [System.IO.File]::ReadAllText((Join-Path $outUnred 'avd-logical.svg')) | Should -Match 'hp-contoso-pooled'

    # -Log redaction/secret scanner fails closed on leaked raw names or secrets
    (Test-AvdDiagramRedaction -Content '2020-01-01T00:00:00Z [START] hp=hp-contoso-pooled' -Format Log -Mode Redacted -SourceNames @('hp-contoso-pooled')).Passed | Should -BeFalse
    (Test-AvdDiagramRedaction -Content '2020-01-01T00:00:00Z [START] Password=SuperSecret123!' -Format Log -Mode Unredacted).Passed | Should -BeFalse

    # Omitting Json omits diagram-report.json and prunes stale managed files on rerun
    $null = & $script:entry -PackagePath $pkg -OutputPath $out1 -KeyPath $keyPath -Views @('avd-logical') -Format @('Svg') -Deterministic
    Test-Path (Join-Path $out1 'avd-logical.svg') | Should -BeTrue
    Test-Path (Join-Path $out1 'estate-hierarchy.svg') | Should -BeFalse
    Test-Path (Join-Path $out1 'estate-diagrams.drawio') | Should -BeFalse
    Test-Path (Join-Path $out1 'diagram-report.json') | Should -BeFalse
  }

  It 'fails closed on invalid parameter combinations and OutputPath inside repo root' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'cli-bad')
    $keyPath = Join-Path $TestDrive 'cli.key'

    { & $script:entry -PackagePath $pkg -Mode Unredacted -KeyPath $keyPath } | Should -Throw '*-KeyPath and -NewKey*'
    { & $script:entry -PackagePath $pkg -Mode Unredacted -NewKey -KeyPath $keyPath } | Should -Throw '*-KeyPath and -NewKey*'
    { & $script:entry -PackagePath $pkg -NewKey } | Should -Throw '*-NewKey requires -KeyPath*'
    { & $script:entry -PackagePath $pkg -OutputPath (Join-Path $script:root 'bad-diagrams-out') } | Should -Throw '*must not reside inside the script directory*'
  }
}

Describe 'Peering gateway transit, MG chain order, and SVG label Z-order & routing' {
  It 'labels valid allowGatewayTransit + useRemoteGateways peering as Peered (GW Transit) without false mismatch' {
    $pkg = Join-Path $TestDrive 'gw-transit-pkg'
    $subId = '00000000-0000-0000-0000-000000000101'
    $subDir = Join-Path $pkg 'sub-transit'
    $resDir = Join-Path $subDir 'rebuild/resources'
    $restDir = Join-Path $subDir 'rebuild/rest'
    $hubId = "/subscriptions/$subId/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-hub"
    $spokeId = "/subscriptions/$subId/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
    Write-DiagJson -Path (Join-Path $pkg 'manifest.json') -Data @{
      PackageName  = 'avd-current-state-test'
      GeneratedUtc = '2026-12-28T00:00:00Z'
      TenantId     = '00000000-0000-0000-0000-000000000099'
    }
    Write-DiagJson -Path (Join-Path $resDir 'microsoft.resources-subscriptions.json') -Data @(
      @{
        id             = "/subscriptions/$subId"
        subscriptionId = $subId
        name           = 'Contoso Transit'
        properties     = @{
          managementGroupAncestorsChain = @(
            @{ name = 'mg-avd'; displayName = 'AVD Workloads' },
            @{ name = 'mg-root'; displayName = 'Contoso Root' }
          )
        }
      }
    )
    Write-DiagJson -Path (Join-Path $resDir 'microsoft.network-virtualnetworks.json') -Data @(
      @{
        id         = $hubId
        name       = 'vnet-hub'
        location   = 'eastus'
        properties = @{
          addressSpace           = @{ addressPrefixes = @('10.10.0.0/16') }
          subnets                = @(@{ id = "$hubId/subnets/GatewaySubnet"; name = 'GatewaySubnet'; properties = @{ addressPrefix = '10.10.0.0/27' } })
          virtualNetworkPeerings = @(
            @{ name = 'hub-to-spoke'; properties = @{ remoteVirtualNetwork = @{ id = $spokeId }; peeringState = 'Connected'; allowForwardedTraffic = $true; allowGatewayTransit = $true; useRemoteGateways = $false } }
          )
        }
      },
      @{
        id         = $spokeId
        name       = 'vnet-spoke'
        location   = 'eastus'
        properties = @{
          addressSpace           = @{ addressPrefixes = @('10.20.0.0/16') }
          subnets                = @(@{ id = "$spokeId/subnets/snet-avd"; name = 'snet-avd'; properties = @{ addressPrefix = '10.20.1.0/24' } })
          virtualNetworkPeerings = @(
            @{ name = 'spoke-to-hub'; properties = @{ remoteVirtualNetwork = @{ id = $hubId }; peeringState = 'Connected'; allowForwardedTraffic = $true; allowGatewayTransit = $false; useRemoteGateways = $true } }
          )
        }
      }
    )
    Write-DiagJson -Path (Join-Path $subDir 'avd-session-hosts.json') -Data @()
    Write-DiagJson -Path (Join-Path $restDir 'private-dns-zone-groups.json') -Data @{ status = 'ok'; items = @() }

    $ir = Build-AvdTopologyModel -PackageRoot $pkg
    $p = $ir.peerings[0]
    $p.state | Should -Be 'Reciprocal'
    $p.gatewayTransit | Should -BeTrue
    $p.asymmetryNote | Should -BeNullOrEmpty

    $outDir = Join-Path $TestDrive 'gw-transit-out'
    $null = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $outDir -Mode Unredacted -Views @('network-topology', 'estate-hierarchy') -Format @('Svg') -Deterministic
    $netSvg = [System.IO.File]::ReadAllText((Join-Path $outDir 'network-topology.svg'))
    $netSvg | Should -Match 'Peered \(GW Transit\)'

    # Estate hierarchy reverses ARG nearest-parent-first chain to root -> child -> subscription
    $estSvg = [System.IO.File]::ReadAllText((Join-Path $outDir 'estate-hierarchy.svg'))
    $rootPos = $estSvg.IndexOf('>Contoso Root</text>')
    $childPos = $estSvg.IndexOf('>AVD Workloads</text>')
    $rootPos | Should -BeGreaterThan 0
    $childPos | Should -BeGreaterThan $rootPos
    # Root (y=98) sits directly above Child (y=182) with downward edge y1=152 -> y2=182
    $estSvg | Should -Match 'y1="152" x2="172" y2="182"'
  }

  It 'places SVG edge label pills after all node cards and routes upward/skip-row same-column edges cleanly' {
    $pkg = New-RichTopologyPackage -BaseDir (Join-Path $TestDrive 'zorder-pkg') -MultiSub
    $res1 = Join-Path $pkg 'sub-contoso-avd/rebuild/resources'
    $sub1Guid = '00000000-0000-0000-0000-000000000001'
    $hpId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-contoso-pooled"
    $ag1Id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-contoso-desktop"
    $ag2Id = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/applicationGroups/ag-contoso-apps"
    $wsId = "/subscriptions/$sub1Guid/resourceGroups/rg-contoso-avd/providers/Microsoft.DesktopVirtualization/workspaces/ws-contoso"
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-applicationgroups.json') -Data @(
      @{ id = $ag1Id; name = 'ag-contoso-desktop'; location = 'eastus'; properties = @{ applicationGroupType = 'Desktop'; hostPoolArmPath = $hpId } },
      @{ id = $ag2Id; name = 'ag-contoso-apps'; location = 'eastus'; properties = @{ applicationGroupType = 'RemoteApp'; hostPoolArmPath = $hpId } }
    )
    Write-DiagJson -Path (Join-Path $res1 'microsoft.desktopvirtualization-workspaces.json') -Data @(
      @{ id = $wsId; name = 'ws-contoso'; location = 'eastus'; properties = @{ publicNetworkAccess = 'Enabled'; applicationGroupReferences = @($ag1Id, $ag2Id) } }
    )

    $outDir = Join-Path $TestDrive 'zorder-out'
    $null = Export-AvdDiagramBundle -PackagePath $pkg -OutputPath $outDir -Mode Unredacted -Views @('avd-logical') -Format @('Svg') -Deterministic
    $avdSvg = [System.IO.File]::ReadAllText((Join-Path $outDir 'avd-logical.svg'))

    $lastNodePos = $avdSvg.LastIndexOf('<g transform="translate(')
    $scalesLabelPos = $avdSvg.IndexOf('>Scales</text>')
    $scalesLabelPos | Should -BeGreaterThan $lastNodePos

    # Skip-row same-column edge (ws -> ag desktop) uses an orthogonal path in the right gutter
    $avdSvg | Should -Match '<path d="M \d+ \d+ L \d+ \d+ L \d+ \d+ L \d+ \d+" fill="none"'

    # Upward same-column edge (sp at y=182 -> hp at y=98) starts at top of sp (182) and ends at bottom of hp (152)
    $avdSvg | Should -Match 'y1="182" x2="1028" y2="152"'
  }

  It 'routes allowlist-substring source tokens to boundary checks without false-flagging Subscription' {
    $names = @('script', 'contoso')
    $ok = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>Subscription Summary</text></svg>' -Format Svg -Mode Redacted -SourceNames $names
    $ok.Passed | Should -BeTrue

    $tagLeak = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>&lt;script&gt;alert(1)&lt;/script&gt;</text></svg>' -Format Svg -Mode Redacted -SourceNames $names
    $tagLeak.Passed | Should -BeFalse

    $underscoreLeak = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>my_script</text></svg>' -Format Svg -Mode Redacted -SourceNames $names
    $underscoreLeak.Passed | Should -BeFalse

    $subLeak = Test-AvdDiagramRedaction -Content '<svg xmlns="http://www.w3.org/2000/svg"><text>contosoprod</text></svg>' -Format Svg -Mode Redacted -SourceNames $names
    $subLeak.Passed | Should -BeFalse

    # Static Draw.io style tokens (e.g. shape=image) are ignored in xml-attrs, while real node labels still fail closed
    $drawioStyleOk = Test-AvdDiagramRedaction -Content '<mxfile><diagram><mxGraphModel><root><mxCell id="2" value="Safe Node" style="shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Virtual_Machine.svg;html=0;fontColor=#0f1c1e;" vertex="1"/></root></mxGraphModel></diagram></mxfile>' -Format Drawio -Mode Redacted -SourceNames @('image')
    $drawioStyleOk.Passed | Should -BeTrue
    $drawioLabelLeak = Test-AvdDiagramRedaction -Content '<mxfile><diagram><mxGraphModel><root><mxCell id="2" value="image" style="rounded=1;html=0;" vertex="1"/></root></mxGraphModel></diagram></mxfile>' -Format Drawio -Mode Redacted -SourceNames @('image')
    $drawioLabelLeak.Passed | Should -BeFalse

    # JSON coverage key stripping matches longest dataset types first so /resourcegroups and /virtualnetworklinks do not leak prefixes
    $jsonOk = Test-AvdDiagramRedaction -Content '{"coverage":{"microsoft.resources/subscriptions":"Collected","microsoft.resources/subscriptions/resourcegroups":"Collected","microsoft.network/privatednszones":"Collected","microsoft.network/privatednszones/virtualnetworklinks":"Collected"}}' -Format Json -Mode Redacted -SourceNames @('resourceGroups', 'link')
    $jsonOk.Passed | Should -BeTrue
  }
}
