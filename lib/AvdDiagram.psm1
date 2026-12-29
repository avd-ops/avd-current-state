<#
    Offline AVD Architecture Diagram engine (Topology IR, Redaction Projection, Multi-View Layout,
    Static SVG, Editable Draw.io XML, Mermaid Flowchart, and Fail-Closed Redaction Validator).

    Read-only community tool. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    100% offline, zero network calls, zero external modules, zero JavaScript: pure PowerShell + built-in
    .NET XML/cryptography only. Compatible with Windows PowerShell 5.1 and PowerShell 7+.
#>

Set-StrictMode -Version Latest

if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
}

$script:LibDir = $PSScriptRoot
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $script:LibDir 'AvdPseudonym.psm1') -Global -ErrorAction Stop
Import-Module (Join-Path $script:LibDir 'AvdAsBuilt.psm1') -Global -ErrorAction Stop
Import-Module (Join-Path $script:LibDir 'AvdReport.psm1') -Global -ErrorAction Stop

$script:FixedUtc = '2020-01-01T00:00:00Z'
$script:MiB = [long]1048576

# Unpacked package and diagram output byte ceilings
$script:MaxDirFiles = 5000
$script:MaxSingleFileBytes = 50 * $script:MiB
$script:MaxTotalDirBytes = 250 * $script:MiB
$script:MaxSvgBytes = 5 * $script:MiB
$script:MaxDrawioBytes = 10 * $script:MiB
$script:MaxMmdBytes = 2 * $script:MiB
$script:MaxReportJsonBytes = 5 * $script:MiB
$script:MaxBundleBytes = 30 * $script:MiB
$script:MaxLogBytes = 5 * $script:MiB

# Clutter ceilings (Phase 2 spec section 5.2)
$script:MaxVnetsPerView = 12
$script:MaxSubnetsPerVnet = 8
$script:MaxHostPoolsPerView = 16
$script:MaxWorkspacesPerView = 12
$script:MaxAppGroupsPerView = 24
$script:MaxSubscriptionsPerView = 16
$script:MaxNodesPerView = 120
$script:MaxEdgesPerView = 250

# Exact 8 managed filenames in OutputPath
$script:ManagedDiagramFiles = @(
    'avd-logical.svg',
    'network-topology.svg',
    'estate-hierarchy.svg',
    'avd-logical.mmd',
    'network-topology.mmd',
    'estate-hierarchy.mmd',
    'estate-diagrams.drawio',
    'diagram-report.json'
)

# Exact 42 Resource Graph topology datasets (Phase 2 spec section 4.1)
$script:TopologyDatasets = @(
    @{ Type = 'microsoft.resources/subscriptions'; Legacy = '' }
    @{ Type = 'microsoft.resources/subscriptions/resourcegroups'; Legacy = 'resource-groups' }
    @{ Type = 'microsoft.desktopvirtualization/hostpools'; Legacy = 'avd-host-pools' }
    @{ Type = 'microsoft.desktopvirtualization/applicationgroups'; Legacy = 'avd-application-groups' }
    @{ Type = 'microsoft.desktopvirtualization/workspaces'; Legacy = 'avd-workspaces' }
    @{ Type = 'microsoft.desktopvirtualization/scalingplans'; Legacy = 'scaling-plans' }
    @{ Type = 'microsoft.compute/virtualmachines'; Legacy = 'virtual-machines' }
    @{ Type = 'microsoft.compute/virtualmachines/extensions'; Legacy = 'vm-extensions' }
    @{ Type = 'microsoft.network/networkinterfaces'; Legacy = 'network-interfaces' }
    @{ Type = 'microsoft.network/virtualnetworks'; Legacy = 'virtual-networks' }
    @{ Type = 'microsoft.network/networksecuritygroups'; Legacy = 'nsgs' }
    @{ Type = 'microsoft.network/routetables'; Legacy = 'route-tables' }
    @{ Type = 'microsoft.network/natgateways'; Legacy = 'nat-gateways' }
    @{ Type = 'microsoft.network/publicipaddresses'; Legacy = 'public-ips' }
    @{ Type = 'microsoft.network/privateendpoints'; Legacy = 'private-endpoints' }
    @{ Type = 'microsoft.network/privatednszones'; Legacy = 'private-dns-zones' }
    @{ Type = 'microsoft.network/privatednszones/virtualnetworklinks'; Legacy = '' }
    @{ Type = 'microsoft.storage/storageaccounts'; Legacy = 'storage-accounts' }
    @{ Type = 'microsoft.keyvault/vaults'; Legacy = 'key-vaults' }
    @{ Type = 'microsoft.operationalinsights/workspaces'; Legacy = 'log-analytics-workspaces' }
    @{ Type = 'microsoft.network/virtualnetworkgateways'; Legacy = '' }
    @{ Type = 'microsoft.network/connections'; Legacy = '' }
    @{ Type = 'microsoft.network/localnetworkgateways'; Legacy = '' }
    @{ Type = 'microsoft.network/expressroutecircuits'; Legacy = '' }
    @{ Type = 'microsoft.network/virtualwans'; Legacy = '' }
    @{ Type = 'microsoft.network/virtualhubs'; Legacy = '' }
    @{ Type = 'microsoft.network/vpnsites'; Legacy = '' }
    @{ Type = 'microsoft.network/azurefirewalls'; Legacy = '' }
    @{ Type = 'microsoft.network/firewallpolicies'; Legacy = '' }
    @{ Type = 'microsoft.network/dnsresolvers'; Legacy = '' }
    @{ Type = 'microsoft.network/bastionhosts'; Legacy = '' }
    @{ Type = 'microsoft.network/loadbalancers'; Legacy = '' }
    @{ Type = 'microsoft.network/applicationgateways'; Legacy = '' }
    @{ Type = 'microsoft.compute/virtualmachinescalesets'; Legacy = '' }
    @{ Type = 'microsoft.containerservice/managedclusters'; Legacy = '' }
    @{ Type = 'microsoft.network/applicationsecuritygroups'; Legacy = '' }
    @{ Type = 'microsoft.network/ddosprotectionplans'; Legacy = 'ddos-plans' }
    @{ Type = 'microsoft.web/sites'; Legacy = '' }
    @{ Type = 'microsoft.netapp/netappaccounts'; Legacy = '' }
    @{ Type = 'microsoft.netapp/netappaccounts/capacitypools/volumes'; Legacy = '' }
    @{ Type = 'microsoft.authorization/locks'; Legacy = '' }
    @{ Type = 'microsoft.authorization/policyassignments'; Legacy = 'policy-assignments' }
)

# Closed public Azure / AVD vocabulary allowlist excluded from Redacted source-name denylist
$script:PublicAzureAllowlist = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($w in @(
    # Reserved subnet names
    'GatewaySubnet', 'AzureFirewallSubnet', 'AzureFirewallManagementSubnet',
    'AzureBastionSubnet', 'RouteServerSubnet', 'AzureNetAppFiles', 'ApplicationGatewaySubnet',
    # Azure regions
    'eastus', 'eastus2', 'westus', 'westus2', 'westus3', 'centralus', 'northcentralus', 'southcentralus',
    'westcentralus', 'canadacentral', 'canadaeast', 'uksouth', 'ukwest', 'northeurope', 'westeurope',
    'francecentral', 'francesouth', 'germanywestcentral', 'switzerlandnorth', 'switzerlandwest',
    'norwayeast', 'norwaywest', 'swedencentral', 'polandcentral', 'italynorth', 'spaincentral',
    'australiaeast', 'australiasoutheast', 'australiacentral', 'japaneast', 'japanwest',
    'southeastasia', 'eastasia', 'koreacentral', 'koreasouth', 'centralindia', 'southindia', 'westindia',
    'brazilsouth', 'brazilsoutheast', 'southafricanorth', 'uaenorth', 'qatarcentral', 'israelcentral',
    'mexicocentral', 'usgovvirginia', 'usgovarizona', 'usgovtexas', 'usgoviowa', 'usdodcentral', 'usdodeast',
    # AVD & Azure SKUs / enums / states / UI terms
    'pooled', 'personal', 'breadthfirst', 'depthfirst', 'desktop', 'remoteapp',
    'standard', 'basic', 'premium', 'premium_lrs', 'standard_lrs', 'standard_zrs', 'premium_zrs',
    'standard_grs', 'pergb2018', 'vpngw1', 'vpngw2', 'vpngw2az', 'ergw1az', 'azfw_vnet', 'azfw_hub',
    'connected', 'disconnected', 'initiated', 'reciprocal', 'nonconnected', 'missingreciprocal', 'remotenotcollected',
    'entraid', 'hybridentra', 'adds', 'unknown', 'mixed', 'default', 'succeeded', 'available', 'unavailable',
    'enabled', 'disabled', 'readonly', 'cannotdelete', 'true', 'false', 'none',
    # Generic diagram / Azure architectural vocabulary (>= 4 chars)
    'azure', 'microsoft', 'avd-ops', 'avd-current-state', 'hub', 'spoke', 'subnet', 'subnets',
    'vnet', 'vnets', 'host', 'hosts', 'pool', 'pools', 'hostpool', 'hostpools', 'workspace', 'workspaces',
    'appgroup', 'application', 'applications', 'group', 'groups', 'scaling', 'plan', 'plans',
    'storage', 'account', 'accounts', 'files', 'file', 'blob', 'vault', 'vaults', 'keyvault',
    'analytics', 'monitor', 'monitoring', 'private', 'endpoint', 'endpoints', 'firewall', 'firewalls',
    'gateway', 'gateways', 'bastion', 'expressroute', 'local', 'virtual', 'network', 'networks',
    'compute', 'session', 'control', 'plane', 'planes', 'access', 'identity', 'security', 'data',
    'custom', 'redacted', 'unredacted', 'ephemeral', 'created', 'collected', 'scope', 'uncollected',
    'logical', 'topology', 'hierarchy', 'estate', 'management', 'subscription', 'subscriptions',
    'resource', 'resources', 'hybrid', 'on-premises', 'connectivity', 'peering', 'peerings',
    'ddos', 'policy', 'policies', 'lock', 'locks', 'summary', 'legend', 'matrix', 'figure',
    'view', 'views', 'node', 'nodes', 'edge', 'edges', 'more', 'card', 'cards', 'status', 'state',
    'type', 'tier', 'role', 'size', 'region', 'count', 'counts', 'cidr', 'mask', 'diagram', 'diagrams',
    'entra', 'intune', 'fslogix', 'profiles', 'global', 'feed', 'connection', 'connections',
    'current', 'state', 'offline', 'generated', 'community', 'tool', 'provided', 'without',
    'warranty', 'affiliated', 'author', 'employer', 'pseudonyms', 'match', 'facts', 'missing',
    'evidence', 'partial', 'rbac', 'truncated', 'flow', 'premises', 'eastern', 'time', 'auth',
    'scales', 'dashed', 'unallocated',
    'remote', 'normal', 'broken', 'arrow', 'middle', 'round', 'translate', 'segoe', 'arial',
    'helvetica', 'sans', 'serif', 'read-only', 'snet', 'vmss', 'peer', 'vwan', 'vhub', 'dnsr',
    'users', 'risk', 'endpoint', 'key', 'log', 'resolver', 'group', 'domain', 'overview',
    'keypath', 'vector', 'readme', 'your', 'own', 'disclaimer', 'notice', 'mit', 'license',
    'report', 'discovered', 'missing', 'route', 'table', 'width', 'height', 'title', 'only',
    'this', 'that', 'with', 'from', 'category', 'environment', 'cloud', 'shell', 'defaults',
    'persistent', 'remove', 'after', 'review', 'needed', 'populate', 'collect', 'inventory',
    'production', 'certification', 'compliance', 'attestation', 'audit', 'under', 'incur',
    'incurred', 'charges', 'reports', 'hold', 'details', 'read', 'share', 'store', 'them',
    'where', 'holds', 'keep', 'approved', 'contributions', 'forks', 'welcome', 'encouraged',
    'designed', 'inspection', 'estates', 'netapp', 'volumes'
)) {
    [void]$script:PublicAzureAllowlist.Add($w)
}

# Design tokens fallback matching avd-ops design system v3.1.0 (light theme)
$script:DefaultTokens = @{
    'bg'          = '#f5f7f7'
    'surface'     = '#ffffff'
    'sunken'      = '#edf1f1'
    'fg'          = '#0f1c1e'
    'muted'       = '#4e5e62'
    'line'        = '#dae1e2'
    'line-strong' = '#b8c3c5'
    'accent'      = '#0b7a6e'
    'accent-soft' = '#e1f2ef'
    'bad'         = '#b42323'
    'bad-soft'    = '#fbe7e7'
    's-design-bg' = '#e4edfb'
    's-design-fg' = '#1d4785'
    'caution'     = '#8a5a00'
    'caution-soft'= '#fbf0d9'
}

# 19 MIT-native inline 16x16 SVG geometric glyphs (zero copyrighted artwork)
$script:SvgGlyphs = @{
    'hub'          = '<circle cx="8" cy="8" r="2.5" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M8 1.5V5.5M8 10.5V14.5M1.5 8H5.5M10.5 8H14.5" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'spoke'        = '<rect x="2" y="4" width="12" height="8" rx="1.5" fill="none" stroke="STROKE" stroke-width="1.5"/><circle cx="5.5" cy="8" r="1.2" fill="STROKE"/><circle cx="10.5" cy="8" r="1.2" fill="STROKE"/>'
    'subnet'       = '<rect x="2" y="2.5" width="12" height="11" rx="1" fill="none" stroke="STROKE" stroke-width="1.5" stroke-dasharray="2.5 1.5"/><line x1="5" y1="8" x2="11" y2="8" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'hostpool'     = '<rect x="2" y="2.5" width="12" height="9" rx="1.2" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M5.5 13.5H10.5M8 11.5V13.5" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'workspace'    = '<rect x="2" y="3" width="5" height="4.5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="9" y="3" width="5" height="4.5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="2" y="9" width="12" height="4" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/>'
    'appgroup'     = '<rect x="2" y="2" width="5" height="5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="9" y="2" width="5" height="5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="2" y="9" width="5" height="5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="9" y="9" width="5" height="5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/>'
    'scalingplan'  = '<circle cx="8" cy="8" r="5.8" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M8 4.8V8.2L10.6 9.6" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'vm'           = '<rect x="2.5" y="2.5" width="11" height="11" rx="1.2" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M5.5 6.5L8 9L10.5 6.5" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'storage'      = '<rect x="2.5" y="2.5" width="11" height="11" rx="1.2" fill="none" stroke="STROKE" stroke-width="1.5"/><line x1="2.5" y1="6.5" x2="13.5" y2="6.5" stroke="STROKE" stroke-width="1.5"/><line x1="2.5" y1="10" x2="13.5" y2="10" stroke="STROKE" stroke-width="1.5"/>'
    'keyvault'     = '<circle cx="6.2" cy="7.5" r="2.8" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M9 7.5H14M12 7.5V10" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'loganalytics' = '<rect x="2" y="2.5" width="12" height="11" rx="1" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M4.5 11V8M8 11V5.5M11.5 11V7" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
    'pe'           = '<circle cx="4.5" cy="8" r="2.2" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="9.5" y="5.5" width="4.5" height="5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><line x1="6.7" y1="8" x2="9.5" y2="8" stroke="STROKE" stroke-width="1.5"/>'
    'firewall'     = '<rect x="2.5" y="3" width="11" height="10" rx="1" fill="none" stroke="STROKE" stroke-width="1.5"/><line x1="2.5" y1="6.5" x2="13.5" y2="6.5" stroke="STROKE" stroke-width="1.5"/><line x1="2.5" y1="10" x2="13.5" y2="10" stroke="STROKE" stroke-width="1.5"/><line x1="8" y1="3" x2="8" y2="6.5" stroke="STROKE" stroke-width="1.5"/><line x1="5.5" y1="6.5" x2="5.5" y2="10" stroke="STROKE" stroke-width="1.5"/><line x1="10.5" y1="6.5" x2="10.5" y2="10" stroke="STROKE" stroke-width="1.5"/>'
    'gateway'      = '<path d="M3 8H13M9.5 4.5L13 8L9.5 11.5M6.5 4.5L3 8L6.5 11.5" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>'
    'er'           = '<circle cx="4" cy="8" r="2" fill="none" stroke="STROKE" stroke-width="1.5"/><circle cx="12" cy="8" r="2" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M6 8H10" fill="none" stroke="STROKE" stroke-width="1.5"/>'
    'vwan'         = '<circle cx="8" cy="4" r="2" fill="none" stroke="STROKE" stroke-width="1.5"/><circle cx="3.5" cy="12" r="2" fill="none" stroke="STROKE" stroke-width="1.5"/><circle cx="12.5" cy="12" r="2" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M6.8 5.6L4.7 10.4M9.2 5.6L11.3 10.4M5.5 12H10.5" fill="none" stroke="STROKE" stroke-width="1.2"/>'
    'mg'           = '<rect x="5" y="2" width="6" height="3.5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="2" y="10.5" width="5" height="3.5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><rect x="9" y="10.5" width="5" height="3.5" rx="0.8" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M8 5.5V8M4.5 8H11.5M4.5 8V10.5M11.5 8V10.5" fill="none" stroke="STROKE" stroke-width="1.3"/>'
    'sub'          = '<path d="M3 4.5L8 2L13 4.5V11.5L8 14L3 11.5Z" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linejoin="round"/>'
    'identity'     = '<circle cx="8" cy="5.5" r="2.5" fill="none" stroke="STROKE" stroke-width="1.5"/><path d="M3 13.5C3.5 10.8 5.5 9.5 8 9.5C10.5 9.5 12.5 10.8 13 13.5" fill="none" stroke="STROKE" stroke-width="1.5" stroke-linecap="round"/>'
}

# Static Draw.io style lookup table (zero untrusted interpolation; html=0 mandatory on every cell)
$script:DrawioStyles = @{
    'lane'          = 'rounded=1;whiteSpace=wrap;html=0;fillColor=#edf1f1;strokeColor=#b8c3c5;fontColor=#0f1c1e;fontStyle=1;verticalAlign=top;align=left;spacingLeft=10;spacingTop=8;arcSize=8;'
    'hub_container' = 'rounded=1;whiteSpace=wrap;html=0;fillColor=#e1f2ef;strokeColor=#0b7a6e;strokeWidth=2;fontColor=#0f1c1e;fontStyle=1;verticalAlign=top;align=left;spacingLeft=10;spacingTop=8;arcSize=8;'
    'spoke_container'='rounded=1;whiteSpace=wrap;html=0;fillColor=#ffffff;strokeColor=#b8c3c5;strokeWidth=1.5;fontColor=#0f1c1e;fontStyle=1;verticalAlign=top;align=left;spacingLeft=10;spacingTop=8;arcSize=8;'
    'avd_container' = 'rounded=1;whiteSpace=wrap;html=0;fillColor=#e4edfb;strokeColor=#1d4785;strokeWidth=1.5;fontColor=#1d4785;fontStyle=1;verticalAlign=top;align=left;spacingLeft=10;spacingTop=8;arcSize=8;'
    'overflow_card' = 'rounded=1;whiteSpace=wrap;html=0;dashed=1;fillColor=#fbf0d9;strokeColor=#8a5a00;strokeWidth=1.5;fontColor=#0f1c1e;fontStyle=1;verticalAlign=middle;align=center;arcSize=8;'
    'empty_card'    = 'rounded=1;whiteSpace=wrap;html=0;dashed=1;fillColor=#ffffff;strokeColor=#b8c3c5;strokeWidth=1.5;fontColor=#4e5e62;verticalAlign=middle;align=center;arcSize=8;'
    'banner'        = 'rounded=1;whiteSpace=wrap;html=0;fillColor=#ffffff;strokeColor=#dae1e2;fontColor=#0f1c1e;fontStyle=1;verticalAlign=middle;align=left;spacingLeft=10;'
    'hub'           = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Virtual_Networks.svg;html=0;fontColor=#0f1c1e;'
    'spoke'         = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Virtual_Networks.svg;html=0;fontColor=#0f1c1e;'
    'subnet'        = 'rounded=1;whiteSpace=wrap;html=0;fillColor=#ffffff;strokeColor=#dae1e2;fontColor=#0f1c1e;verticalAlign=middle;align=left;spacingLeft=6;arcSize=6;'
    'hostpool'      = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Azure_Virtual_Desktop.svg;html=0;fontColor=#0f1c1e;'
    'workspace'     = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Azure_Virtual_Desktop.svg;html=0;fontColor=#0f1c1e;'
    'appgroup'      = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Azure_Virtual_Desktop.svg;html=0;fontColor=#0f1c1e;'
    'scalingplan'   = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Azure_Virtual_Desktop.svg;html=0;fontColor=#0f1c1e;'
    'vm'            = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/compute/Virtual_Machine.svg;html=0;fontColor=#0f1c1e;'
    'storage'       = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/storage/Storage_Accounts.svg;html=0;fontColor=#0f1c1e;'
    'keyvault'      = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/security/Key_Vaults.svg;html=0;fontColor=#0f1c1e;'
    'loganalytics'  = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/analytics/Log_Analytics_Workspaces.svg;html=0;fontColor=#0f1c1e;'
    'pe'            = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Private_Endpoint.svg;html=0;fontColor=#0f1c1e;'
    'firewall'      = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Firewalls.svg;html=0;fontColor=#0f1c1e;'
    'gateway'       = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Virtual_Network_Gateways.svg;html=0;fontColor=#0f1c1e;'
    'er'            = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/ExpressRoute_Circuits.svg;html=0;fontColor=#0f1c1e;'
    'vwan'          = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/networking/Virtual_WANs.svg;html=0;fontColor=#0f1c1e;'
    'mg'            = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/general/Management_Groups.svg;html=0;fontColor=#0f1c1e;'
    'sub'           = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/general/Subscriptions.svg;html=0;fontColor=#0f1c1e;'
    'identity'      = 'shape=image;verticalLabelPosition=bottom;verticalAlign=top;imageAspect=0;aspect=fixed;image=img/lib/azure2/identity/Entra_ID_Protection.svg;html=0;fontColor=#0f1c1e;'
    'edge_normal'   = 'edgeStyle=orthogonalEdgeStyle;rounded=0;orthogonalLoop=1;jettySize=auto;html=0;strokeColor=#4e5e62;strokeWidth=1.5;fontColor=#0f1c1e;'
    'edge_broken'   = 'edgeStyle=orthogonalEdgeStyle;rounded=0;orthogonalLoop=1;jettySize=auto;html=0;dashed=1;strokeColor=#b42323;strokeWidth=1.8;fontColor=#b42323;'
    'edge_remote'   = 'edgeStyle=orthogonalEdgeStyle;rounded=0;orthogonalLoop=1;jettySize=auto;html=0;dashed=1;dashPattern=2 3;strokeColor=#4e5e62;strokeWidth=1.3;fontColor=#4e5e62;'
}

#region Internal Helpers

function ConvertTo-DiagramSafeLongPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    if ($PSVersionTable.PSEdition -ne 'Desktop') { return $Path }
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal)) { return $Path }
    $normalized = $Path -replace '/', '\'
    if ($normalized.Length -lt 240) { return $Path }
    if ($normalized -match '^\\\\') { return "\\?\UNC\$($normalized.Substring(2))" }
    if ($normalized -match '^[A-Za-z]:\\') { return "\\?\$normalized" }
    return $Path
}

function ConvertTo-DiagramArray {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string] -or $Value -is [ValueType]) { return @($Value) }
    if ($Value -is [System.Collections.IDictionary]) { return @($Value) }
    if ($Value -is [System.Collections.IEnumerable]) { return @($Value) }
    return @($Value)
}

function ConvertTo-XmlSafeText {
    param([AllowNull()][AllowEmptyString()][string]$Value = '')
    if ([string]::IsNullOrEmpty($Value)) { return '' }
    $sb = New-Object System.Text.StringBuilder ($Value.Length)
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($code -eq 0x09 -or $code -eq 0x0A -or $code -eq 0x0D -or ($code -ge 0x20 -and $code -le 0xD7FF) -or ($code -ge 0xE000 -and $code -le 0xFFFD)) {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}

function ConvertTo-NormalizedArmId {
    param([AllowNull()][AllowEmptyString()][string]$Id = '')
    if ([string]::IsNullOrWhiteSpace($Id)) { return '' }
    return $Id.Trim().ToLowerInvariant()
}

function Get-ArmIdSegment {
    param(
        [AllowNull()][string]$Id = '',
        [string]$Default = ''
    )
    if ([string]::IsNullOrWhiteSpace($Id)) { return $Default }
    $parts = @($Id.Trim().Trim('/') -split '/')
    if ($parts.Count -eq 0) { return $Default }
    return $parts[$parts.Count - 1]
}

function Get-ArmSubscriptionId {
    param([AllowNull()][string]$Id = '')
    if ($Id -match '(?i)/subscriptions/([0-9a-f-]{36}|[^/]+)') {
        return $Matches[1].ToLowerInvariant()
    }
    return ''
}

function Get-ArmResourceGroup {
    param([AllowNull()][string]$Id = '')
    if ($Id -match '(?i)/resourcegroups/([^/]+)') {
        return $Matches[1].ToLowerInvariant()
    }
    return ''
}

function Get-DiagramSorted {
    param(
        [AllowNull()][object[]]$Items,
        [scriptblock]$KeySelector
    )
    $list = New-Object 'System.Collections.Generic.List[object]'
    if ($null -ne $Items) {
        foreach ($it in $Items) { if ($null -ne $it) { $list.Add($it) } }
    }
    if ($list.Count -le 1) { return $list.ToArray() }
    $paired = New-Object 'System.Collections.Generic.List[object]'
    foreach ($it in $list) {
        $paired.Add([pscustomobject]@{ Key = "$(& $KeySelector $it)"; Item = $it })
    }
    $paired.Sort([System.Comparison[object]]{
        param($a, $b)
        $c = [System.StringComparer]::OrdinalIgnoreCase.Compare($a.Key, $b.Key)
        if ($c -ne 0) { return $c }
        return [System.StringComparer]::Ordinal.Compare($a.Key, $b.Key)
    })
    $out = New-Object 'System.Collections.Generic.List[object]'
    foreach ($p in $paired) { $out.Add($p.Item) }
    return $out.ToArray()
}

function Get-DiagramDirectoryMetric {
    param([Parameter(Mandatory = $true)][string]$RootDir)
    $count = 0
    $total = [long]0
    $stack = New-Object 'System.Collections.Generic.Stack[string]'
    $stack.Push($RootDir)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        foreach ($d in @(Get-ChildItem -LiteralPath $cur -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($d.Name -match '^(as-built|.*-as-built|\.as-built-staging-.*|diagrams|\.diagram-staging-.*)$') { continue }
            if (Test-AvdAsBuiltReparsePoint -Path $d.FullName) {
                throw "Refusing reparse point inside package directory: $($d.FullName)"
            }
            $stack.Push($d.FullName)
        }
        foreach ($f in @(Get-ChildItem -LiteralPath $cur -File -Force -ErrorAction SilentlyContinue)) {
            if (Test-AvdAsBuiltReparsePoint -Path $f.FullName) {
                throw "Refusing reparse file inside package directory: $($f.FullName)"
            }
            $count++
            $total += $f.Length
            if ($count -gt $script:MaxDirFiles) {
                throw "Package directory exceeds file count cap ($($script:MaxDirFiles))."
            }
            if ($f.Length -gt $script:MaxSingleFileBytes) {
                throw "Package file '$($f.Name)' exceeds single-file cap ($($script:MaxSingleFileBytes) bytes)."
            }
            if ($total -gt $script:MaxTotalDirBytes) {
                throw "Package directory exceeds total size cap ($($script:MaxTotalDirBytes) bytes)."
            }
        }
    }
    return @{ Files = $count; Bytes = $total }
}

function Add-DiagramSourceName {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object]$Set,
        [AllowNull()][string]$Value
    )
    if ([string]::IsNullOrWhiteSpace($Value)) { return }
    $trim = $Value.Trim()
    if ($trim.Length -ge 4 -and -not $script:PublicAzureAllowlist.Contains($trim)) {
        if ($trim -notmatch '^(?i)(true|false|\d+)$') {
            [void]$Set.Add($trim)
        }
    }
    foreach ($tok in @($trim -split '[^A-Za-z0-9]+')) {
        if ([string]::IsNullOrWhiteSpace($tok)) { continue }
        if ($tok.Length -ge 4 -and -not $script:PublicAzureAllowlist.Contains($tok) -and $tok -notmatch '^\d+$') {
            [void]$Set.Add($tok)
        }
    }
}

function Add-DiagramTagSourceName {
    param(
        [AllowNull()]$TagsObj,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object]$Set
    )
    if ($null -eq $TagsObj) { return }
    if ($TagsObj -is [System.Collections.IDictionary]) {
        foreach ($k in $TagsObj.Keys) {
            Add-DiagramSourceName -Set $Set -Value "$k"
            Add-DiagramSourceName -Set $Set -Value "$($TagsObj[$k])"
        }
    } elseif ($TagsObj -is [System.Management.Automation.PSCustomObject]) {
        foreach ($p in @($TagsObj.PSObject.Properties)) {
            Add-DiagramSourceName -Set $Set -Value "$($p.Name)"
            Add-DiagramSourceName -Set $Set -Value "$($p.Value)"
        }
    }
}

function Read-DiagramTopologyDataset {
    param(
        [Parameter(Mandatory = $true)][string]$SubDir,
        [Parameter(Mandatory = $true)][string]$ResourceType,
        [string]$LegacyName = ''
    )
    $rbName = ($ResourceType.ToLowerInvariant() -replace '/', '-') + '.json'
    $rbPath = Join-Path $SubDir "rebuild/resources/$rbName"
    if (Test-Path -LiteralPath $rbPath -PathType Leaf) {
        try {
            $data = Read-AvdAsBuiltJsonFile -Path $rbPath -MaxBytes $script:MaxSingleFileBytes
            $arr = @(ConvertTo-DiagramArray -Value $data)
            $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
            return @{ Rows = $arr; State = $state; Source = "rebuild/resources/$rbName" }
        } catch {
            return @{ Rows = @(); State = 'Failed'; Source = "rebuild/resources/$rbName" }
        }
    }
    if ($LegacyName) {
        $jPath = Join-Path $SubDir "$LegacyName.json"
        if (Test-Path -LiteralPath $jPath -PathType Leaf) {
            try {
                $data = Read-AvdAsBuiltJsonFile -Path $jPath -MaxBytes $script:MaxSingleFileBytes
                $arr = @(ConvertTo-DiagramArray -Value $data)
                $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
                return @{ Rows = $arr; State = $state; Source = "$LegacyName.json" }
            } catch {
                return @{ Rows = @(); State = 'Failed'; Source = "$LegacyName.json" }
            }
        }
        $cPath = Join-Path $SubDir "$LegacyName.csv"
        if (Test-Path -LiteralPath $cPath -PathType Leaf) {
            try {
                $arr = @(Read-AvdAsBuiltCsvFile -Path $cPath -MaxBytes $script:MaxSingleFileBytes)
                $state = if ($arr.Count -gt 0) { 'Collected' } else { 'CollectedEmpty' }
                return @{ Rows = $arr; State = $state; Source = "$LegacyName.csv" }
            } catch {
                return @{ Rows = @(); State = 'Failed'; Source = "$LegacyName.csv" }
            }
        }
    }
    return @{ Rows = @(); State = 'Missing'; Source = '' }
}

function ConvertTo-CidrMaskLabel {
    param([AllowNull()][string]$Prefix = '')
    if ([string]::IsNullOrWhiteSpace($Prefix)) { return '' }
    if ($Prefix -match '/(\d{1,3})\s*$') {
        return "/$($Matches[1])"
    }
    return ''
}

function Get-PeeringWorstSeverity {
    param([string]$State)
    switch ($State) {
        'NonConnected'       { return 3 }
        'MissingReciprocal'  { return 3 }
        'RemoteNotCollected' { return 2 }
        'Reciprocal'         { return 1 }
        default              { return 2 }
    }
}

function Get-DiagramCssTokenMap {
    param([string]$RepoRootPath = $script:RepoRoot)
    $tokens = @{}
    foreach ($k in $script:DefaultTokens.Keys) { $tokens[$k] = $script:DefaultTokens[$k] }
    $cssPath = Join-Path $RepoRootPath 'site/assets/avd-ops.css'
    if (Test-Path -LiteralPath $cssPath -PathType Leaf) {
        try {
            $cssText = [System.IO.File]::ReadAllText((ConvertTo-DiagramSafeLongPath -Path $cssPath), [System.Text.Encoding]::UTF8)
            $parsed = Get-AvdcsDesignToken -Css $cssText -Theme 'light'
            foreach ($k in $parsed.Keys) {
                $tokens[$k] = $parsed[$k]
            }
        } catch {
            $null = $_
        }
    }
    return $tokens
}

#endregion Internal Helpers

#region Parameter Resolution

function Resolve-AvdDiagramViews {
    <#
    .SYNOPSIS
        Canonicalizes and resolves requested diagram view IDs from -Views and the topology model.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][string[]]$Views = @('All'),
        [object]$Model = $null
    )
    $allowed = @('All', 'avd-logical', 'network-topology', 'estate-hierarchy')
    $raw = @($Views | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($raw.Count -eq 0) {
        throw 'At least one view must be specified.'
    }
    foreach ($v in $raw) {
        $m = $allowed | Where-Object { $_ -ieq $v.Trim() } | Select-Object -First 1
        if (-not $m) {
            throw "Unsupported diagram view '$v'."
        }
    }
    $hasAll = @($raw | Where-Object { $_ -ieq 'All' }).Count -gt 0
    if ($hasAll) {
        $resolved = New-Object 'System.Collections.Generic.List[string]'
        $resolved.Add('avd-logical')
        $resolved.Add('network-topology')
        $includeHierarchy = $false
        if ($null -ne $Model) {
            $subsCount = @($Model.subscriptions).Count
            $hasMg = [bool]$Model.hasManagementGroupChain
            if ($subsCount -gt 1 -or $hasMg) {
                $includeHierarchy = $true
            }
        }
        if ($includeHierarchy) {
            $resolved.Add('estate-hierarchy')
        }
        return $resolved.ToArray()
    }
    $canonicalOrder = @('avd-logical', 'network-topology', 'estate-hierarchy')
    $wanted = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($v in $raw) { [void]$wanted.Add($v.Trim().ToLowerInvariant()) }
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($c in $canonicalOrder) {
        if ($wanted.Contains($c)) { $out.Add($c) }
    }
    return $out.ToArray()
}

function Resolve-AvdDiagramFormats {
    <#
    .SYNOPSIS
        Canonicalizes and deduplicates requested diagram output formats; 'All' overrides explicit values.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowNull()][string[]]$Format = @('All')
    )
    $allowed = @('Svg', 'Drawio', 'Mermaid', 'Json')
    $raw = @($Format | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($raw.Count -eq 0) {
        throw 'At least one output format must be specified.'
    }
    foreach ($f in $raw) {
        if ($f -ieq 'All') {
            return @('Svg', 'Drawio', 'Mermaid', 'Json')
        }
    }
    $set = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in $raw) {
        $match = $allowed | Where-Object { $_ -ieq $f.Trim() } | Select-Object -First 1
        if (-not $match) {
            throw "Unsupported diagram format '$f'."
        }
        if (-not $set.Contains($match)) {
            $set.Add($match)
        }
    }
    return $set.ToArray()
}

#endregion Parameter Resolution

#region Topology IR Builder

function Build-AvdTopologyModel {
    <#
    .SYNOPSIS
        Builds the canonical, allowlisted topology Intermediate Representation (IR) from an
        unpacked avd-current-state collector package directory.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][string]$PackageRoot
    )
    if (-not (Test-Path -LiteralPath $PackageRoot -PathType Container)) {
        throw "PackageRoot directory not found: $PackageRoot"
    }
    Assert-NoReparseChain -Path $PackageRoot
    $resolvedRoot = [System.IO.Path]::GetFullPath($PackageRoot)
    $null = Get-DiagramDirectoryMetric -RootDir $resolvedRoot

    $sourceNameSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    # Read optional manifest.json (allowlisted summary metadata only)
    $manifest = $null
    $manifestPath = Join-Path $resolvedRoot 'manifest.json'
    if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
        $manifest = Read-AvdAsBuiltJsonFile -Path $manifestPath -MaxBytes $script:MaxSingleFileBytes
        $pkgName = "$(Get-AvdAsBuiltProp $manifest 'PackageName' '')"
        if ($pkgName) { Add-DiagramSourceName -Set $sourceNameSet -Value $pkgName }
        $tid = "$(Get-AvdAsBuiltProp $manifest 'TenantId' '')"
        if ($tid) { Add-DiagramSourceName -Set $sourceNameSet -Value $tid }
        $tDomain = "$(Get-AvdAsBuiltProp $manifest 'TenantDomain' '')"
        if ($tDomain) { Add-DiagramSourceName -Set $sourceNameSet -Value $tDomain }
    }

    # Optional Entra / Intune summary markers
    $planeMarkers = [ordered]@{
        entra  = [ordered]@{ present = (Test-Path -LiteralPath (Join-Path $resolvedRoot 'entra') -PathType Container); caPolicyCount = 0; groupCount = 0 }
        intune = [ordered]@{ present = (Test-Path -LiteralPath (Join-Path $resolvedRoot 'intune') -PathType Container); policyCount = 0; managedDeviceCount = 0 }
    }
    $caPath = Join-Path $resolvedRoot 'entra/conditionalAccessPolicies.json'
    if (Test-Path -LiteralPath $caPath -PathType Leaf) {
        $caRows = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $caPath -MaxBytes $script:MaxSingleFileBytes))
        $planeMarkers.entra.caPolicyCount = $caRows.Count
    }
    $grpPath = Join-Path $resolvedRoot 'entra/groups.json'
    if (Test-Path -LiteralPath $grpPath -PathType Leaf) {
        $grpRows = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $grpPath -MaxBytes $script:MaxSingleFileBytes))
        $planeMarkers.entra.groupCount = $grpRows.Count
    }
    $inPolPath = Join-Path $resolvedRoot 'intune/configurationPolicies.json'
    if (Test-Path -LiteralPath $inPolPath -PathType Leaf) {
        $inPolRows = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $inPolPath -MaxBytes $script:MaxSingleFileBytes))
        $planeMarkers.intune.policyCount = $inPolRows.Count
    }
    $inDevPath = Join-Path $resolvedRoot 'intune/managedDevices.json'
    if (Test-Path -LiteralPath $inDevPath -PathType Leaf) {
        $inDevRows = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $inDevPath -MaxBytes $script:MaxSingleFileBytes))
        $planeMarkers.intune.managedDeviceCount = $inDevRows.Count
    }

    # Discover subscription subdirectories (excluding control planes and generated dirs)
    $reservedDirs = @('rebuild', 'entra', 'intune', 'm365', 'power-platform', 'as-built', 'diagrams')
    $subDirs = @(Get-ChildItem -LiteralPath $resolvedRoot -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object {
            $reservedDirs -notcontains $_.Name.ToLowerInvariant() -and
            $_.Name -notmatch '^(.*-as-built|\.as-built-staging-.*|\.diagram-staging-.*)$' -and
            (
                (Test-Path -LiteralPath (Join-Path $_.FullName 'avd-host-pools.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'avd-host-pools.csv')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'avd-session-hosts.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-networks.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-networks.csv')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'virtual-machines.json')) -or
                (Test-Path -LiteralPath (Join-Path $_.FullName 'rebuild/resources'))
            )
        } | Sort-Object Name)

    # Track per-dataset coverage counts across subscription directories
    $dsPerSub = @{}
    foreach ($def in $script:TopologyDatasets) {
        $dsPerSub[$def.Type] = @{ Collected = 0; CollectedEmpty = 0; Missing = 0; Skipped = 0; Failed = 0 }
    }
    $shRestPerSub = @{ Collected = 0; CollectedEmpty = 0; Missing = 0; Skipped = 0; Failed = 0 }
    $pdzgPerSub = @{ Collected = 0; CollectedEmpty = 0; Missing = 0; Skipped = 0; Failed = 0 }

    $rawByType = @{}
    foreach ($def in $script:TopologyDatasets) {
        $rawByType[$def.Type] = New-Object 'System.Collections.Generic.List[object]'
    }
    $rawSessionHosts = New-Object 'System.Collections.Generic.List[object]'
    $rawPdzg = New-Object 'System.Collections.Generic.List[object]'
    $subFolderToGuid = @{}
    $subRecords = New-Object 'System.Collections.Generic.List[object]'

    foreach ($sd in $subDirs) {
        $subFolder = $sd.Name
        $sPath = $sd.FullName
        Add-DiagramSourceName -Set $sourceNameSet -Value $subFolder

        $subRowsThisDir = @{}
        foreach ($def in $script:TopologyDatasets) {
            $res = Read-DiagramTopologyDataset -SubDir $sPath -ResourceType $def.Type -LegacyName $def.Legacy
            $dsPerSub[$def.Type][$res.State]++
            $subRowsThisDir[$def.Type] = $res.Rows
            foreach ($row in $res.Rows) {
                if ($null -eq $row) { continue }
                $rawByType[$def.Type].Add([pscustomobject]@{ SubFolder = $subFolder; Row = $row })
            }
        }

        # Read avd-session-hosts.json (plus fallback rebuild resource if present)
        $shJsonPath = Join-Path $sPath 'avd-session-hosts.json'
        $shRbPath = Join-Path $sPath 'rebuild/resources/microsoft.desktopvirtualization-hostpools-sessionhosts.json'
        $shFound = $false
        if (Test-Path -LiteralPath $shJsonPath -PathType Leaf) {
            $shFound = $true
            try {
                $arr = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $shJsonPath -MaxBytes $script:MaxSingleFileBytes))
                if ($arr.Count -gt 0) { $shRestPerSub.Collected++ } else { $shRestPerSub.CollectedEmpty++ }
                foreach ($r in $arr) {
                    if ($null -ne $r) { $rawSessionHosts.Add([pscustomobject]@{ SubFolder = $subFolder; Source = 'dataset'; Row = $r }) }
                }
            } catch {
                $shRestPerSub.Failed++
            }
        }
        if (Test-Path -LiteralPath $shRbPath -PathType Leaf) {
            if (-not $shFound) {
                $shFound = $true
                try {
                    $arr = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $shRbPath -MaxBytes $script:MaxSingleFileBytes))
                    if ($arr.Count -gt 0) { $shRestPerSub.Collected++ } else { $shRestPerSub.CollectedEmpty++ }
                    foreach ($r in $arr) {
                        if ($null -ne $r) { $rawSessionHosts.Add([pscustomobject]@{ SubFolder = $subFolder; Source = 'rebuild'; Row = $r }) }
                    }
                } catch {
                    $shRestPerSub.Failed++
                }
            } else {
                try {
                    $arr = @(ConvertTo-DiagramArray -Value (Read-AvdAsBuiltJsonFile -Path $shRbPath -MaxBytes $script:MaxSingleFileBytes))
                    foreach ($r in $arr) {
                        if ($null -ne $r) { $rawSessionHosts.Add([pscustomobject]@{ SubFolder = $subFolder; Source = 'rebuild'; Row = $r }) }
                    }
                } catch { $null = $_ }
            }
        }
        if (-not $shFound) { $shRestPerSub.Missing++ }

        # Read rebuild/rest/private-dns-zone-groups.json
        $pdzgPath = Join-Path $sPath 'rebuild/rest/private-dns-zone-groups.json'
        if (Test-Path -LiteralPath $pdzgPath -PathType Leaf) {
            try {
                $pdzgRaw = Read-AvdAsBuiltJsonFile -Path $pdzgPath -MaxBytes $script:MaxSingleFileBytes
                $st = "$(Get-AvdAsBuiltProp $pdzgRaw 'status' '')"
                if ($st -in @('unauthorized', 'denied', 'skipped')) {
                    $pdzgPerSub.Skipped++
                } elseif ($st -in @('failed', 'error')) {
                    $pdzgPerSub.Failed++
                } else {
                    $pdzgItems = @(ConvertTo-DiagramArray -Value $pdzgRaw)
                    if ($pdzgItems.Count -gt 0) { $pdzgPerSub.Collected++ } else { $pdzgPerSub.CollectedEmpty++ }
                    foreach ($item in $pdzgItems) {
                        if ($null -ne $item) { $rawPdzg.Add([pscustomobject]@{ SubFolder = $subFolder; Row = $item }) }
                    }
                }
            } catch {
                $pdzgPerSub.Failed++
            }
        } else {
            $pdzgPerSub.Missing++
        }

        # Determine subscription GUID for this folder from any collected resource or subscriptions row
        $discoveredSubGuid = ''
        foreach ($sr in @($subRowsThisDir['microsoft.resources/subscriptions'])) {
            $sg = "$(Get-AvdAsBuiltProp $sr 'subscriptionId' (Get-ArmSubscriptionId "$(Get-AvdAsBuiltProp $sr 'id' '')"))"
            if ($sg) { $discoveredSubGuid = $sg.ToLowerInvariant(); break }
        }
        if (-not $discoveredSubGuid) {
            foreach ($tk in $subRowsThisDir.Keys) {
                foreach ($anyRow in @($subRowsThisDir[$tk])) {
                    $sg = "$(Get-AvdAsBuiltProp $anyRow 'subscriptionId' (Get-ArmSubscriptionId "$(Get-AvdAsBuiltProp $anyRow 'id' '')"))"
                    if ($sg) { $discoveredSubGuid = $sg.ToLowerInvariant(); break }
                }
                if ($discoveredSubGuid) { break }
            }
        }
        if (-not $discoveredSubGuid) { $discoveredSubGuid = $subFolder.ToLowerInvariant() }
        $subFolderToGuid[$subFolder] = $discoveredSubGuid
        $subRecords.Add([pscustomobject]@{
            SubFolder      = $subFolder
            SubscriptionId = $discoveredSubGuid
            Status         = 'Collected'
        })
    }

    # Include manifest-recorded skipped subscriptions if present
    foreach ($ms in @(Get-AvdAsBuiltProp $manifest 'Subscriptions' @())) {
        $msStatus = "$(Get-AvdAsBuiltProp $ms 'Status' '')"
        $msId = ("$(Get-AvdAsBuiltProp $ms 'SubscriptionId' '')").Trim().ToLowerInvariant()
        $msName = "$(Get-AvdAsBuiltProp $ms 'SubscriptionName' '')"
        if ($msName) { Add-DiagramSourceName -Set $sourceNameSet -Value $msName }
        if ($msId) { Add-DiagramSourceName -Set $sourceNameSet -Value $msId }
        if ($msStatus -and $msStatus -ine 'Collected' -and $msId) {
            $already = @($subRecords | Where-Object { $_.SubscriptionId -eq $msId }).Count -gt 0
            if (-not $already) {
                $subRecords.Add([pscustomobject]@{
                    SubFolder      = if ($msName) { $msName } else { $msId }
                    SubscriptionId = $msId
                    Status         = $msStatus
                })
            }
        }
    }

    # Build 7-state coverage map
    $manifestSkippedNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($mr in @(Get-AvdAsBuiltProp $manifest 'RebuildScope.Reads' @())) {
        if ("$(Get-AvdAsBuiltProp $mr 'status' '')" -in @('skipped', 'denied', 'unauthorized')) {
            [void]$manifestSkippedNames.Add("$(Get-AvdAsBuiltProp $mr 'name' '')")
        }
    }
    $resolveCoverageState = {
        param([hashtable]$Counts, [string]$KeyName, [bool]$NoApplicableParents = $false)
        $col = [int]$Counts.Collected
        $emp = [int]$Counts.CollectedEmpty
        $skp = [int]$Counts.Skipped
        $fld = [int]$Counts.Failed
        $mis = [int]$Counts.Missing
        $total = $col + $emp + $skp + $fld + $mis
        if ($total -eq 0) {
            if ($manifestSkippedNames.Contains($KeyName)) { return 'Skipped' }
            return 'Missing'
        }
        if ($fld -gt 0) {
            if (($col + $emp) -gt 0) { return 'Partial' }
            return 'Failed'
        }
        if ($skp -gt 0) {
            if (($col + $emp) -gt 0) { return 'Partial' }
            return 'Skipped'
        }
        if ($col -gt 0 -and $mis -gt 0) { return 'Partial' }
        if ($col -gt 0) { return 'Collected' }
        if ($emp -gt 0 -and $mis -gt 0) { return 'Partial' }
        if ($emp -gt 0) { return 'CollectedEmpty' }
        if ($NoApplicableParents) { return 'NotApplicable' }
        if ($manifestSkippedNames.Contains($KeyName)) { return 'Skipped' }
        return 'Missing'
    }

    $coverage = [ordered]@{}
    foreach ($def in $script:TopologyDatasets) {
        $coverage[$def.Type] = & $resolveCoverageState $dsPerSub[$def.Type] $def.Type $false
    }
    $coverage['avd-session-hosts'] = & $resolveCoverageState $shRestPerSub 'avd-session-hosts' $false
    $noPe = ($rawByType['microsoft.network/privateendpoints'].Count -eq 0)
    $coverage['private-dns-zone-groups'] = & $resolveCoverageState $pdzgPerSub 'private-dns-zone-groups' $noPe

    # Build allowlisted IR entities + collect sourceNames across all 37 kinds
    $subscriptions = New-Object 'System.Collections.Generic.List[object]'
    $subByGuid = @{}
    $hasMgChain = $false
    $subMetaRows = @{}
    foreach ($entry in $rawByType['microsoft.resources/subscriptions']) {
        $r = $entry.Row
        $sid = ("$(Get-AvdAsBuiltProp $r 'subscriptionId' (Get-ArmSubscriptionId "$(Get-AvdAsBuiltProp $r 'id' '')"))").Trim().ToLowerInvariant()
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        $sName = "$(Get-AvdAsBuiltProp $r 'name' $entry.SubFolder)"
        $tid = "$(Get-AvdAsBuiltProp $r 'tenantId' '')"
        if ($tid) { Add-DiagramSourceName -Set $sourceNameSet -Value $tid }
        Add-DiagramSourceName -Set $sourceNameSet -Value $sName
        Add-DiagramSourceName -Set $sourceNameSet -Value $sid
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet

        $chain = New-Object 'System.Collections.Generic.List[object]'
        foreach ($anc in @(Get-AvdAsBuiltProp $r 'properties.managementGroupAncestorsChain' @())) {
            if ($null -eq $anc) { continue }
            $mgName = "$(Get-AvdAsBuiltProp $anc 'name' '')"
            $mgDisp = "$(Get-AvdAsBuiltProp $anc 'displayName' $mgName)"
            if ($mgName) { Add-DiagramSourceName -Set $sourceNameSet -Value $mgName }
            if ($mgDisp) { Add-DiagramSourceName -Set $sourceNameSet -Value $mgDisp }
            if ($mgName -or $mgDisp) {
                $chain.Add([pscustomobject]@{
                    id          = if ($mgName) { $mgName.ToLowerInvariant() } else { $mgDisp.ToLowerInvariant() }
                    name        = if ($mgName) { $mgName } else { $mgDisp }
                    displayName = if ($mgDisp) { $mgDisp } else { $mgName }
                })
            }
        }
        if ($chain.Count -gt 0) { $hasMgChain = $true }
        $subMetaRows[$sid] = [pscustomobject]@{
            id          = "/subscriptions/$sid"
            subId       = $sid
            name        = $sName
            mgChain     = $chain.ToArray()
        }
    }

    # Count locks, policy assignments, and resource groups per subscription
    $lockCountBySub = @{}
    foreach ($entry in $rawByType['microsoft.authorization/locks']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        $nm = "$(Get-AvdAsBuiltProp $r 'name' '')"
        if ($nm) { Add-DiagramSourceName -Set $sourceNameSet -Value $nm }
        if ($sid) {
            if (-not $lockCountBySub.ContainsKey($sid)) { $lockCountBySub[$sid] = 0 }
            $lockCountBySub[$sid]++
        }
    }
    $polCountBySub = @{}
    foreach ($entry in $rawByType['microsoft.authorization/policyassignments']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' (Get-AvdAsBuiltProp $r 'ResourceId' ''))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'AssignmentName' ''))"
        $dn = "$(Get-AvdAsBuiltProp $r 'properties.displayName' (Get-AvdAsBuiltProp $r 'DisplayName' ''))"
        if ($nm) { Add-DiagramSourceName -Set $sourceNameSet -Value $nm }
        if ($dn) { Add-DiagramSourceName -Set $sourceNameSet -Value $dn }
        if ($sid) {
            if (-not $polCountBySub.ContainsKey($sid)) { $polCountBySub[$sid] = 0 }
            $polCountBySub[$sid]++
        }
    }
    $resourceGroups = New-Object 'System.Collections.Generic.List[object]'
    $rgDomainCounts = @{}
    foreach ($entry in $rawByType['microsoft.resources/subscriptions/resourcegroups']) {
        $r = $entry.Row
        $rgName = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'ResourceGroupName' ''))"
        $rgId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' (Get-AvdAsBuiltProp $r 'ResourceId' ''))"
        $sid = Get-ArmSubscriptionId $rgId
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $rgId -and $sid -and $rgName) { $rgId = "/subscriptions/$sid/resourcegroups/$($rgName.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $rgName
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        if ($rgId) {
            $resourceGroups.Add([pscustomobject]@{
                id             = $rgId
                name           = $rgName
                subscriptionId = $sid
                location       = "$(Get-AvdAsBuiltProp $r 'location' '')"
            })
            $rgDomainCounts[$rgId] = [ordered]@{ avd = 0; network = 0; compute = 0; storage = 0; ops = 0 }
        }
    }
    $bumpRgDomain = {
        param([string]$ArmId, [string]$Domain)
        $sid = Get-ArmSubscriptionId $ArmId
        $rgn = Get-ArmResourceGroup $ArmId
        if (-not $sid -or -not $rgn) { return }
        $key = "/subscriptions/$sid/resourcegroups/$rgn"
        if (-not $rgDomainCounts.ContainsKey($key)) {
            $rgDomainCounts[$key] = [ordered]@{ avd = 0; network = 0; compute = 0; storage = 0; ops = 0 }
        }
        $rgDomainCounts[$key][$Domain]++
    }

    foreach ($sr in $subRecords) {
        $sid = $sr.SubscriptionId
        if ($subByGuid.ContainsKey($sid)) { continue }
        $meta = if ($subMetaRows.ContainsKey($sid)) { $subMetaRows[$sid] } else { $null }
        $sObj = [pscustomobject]@{
            id             = "/subscriptions/$sid"
            subscriptionId = $sid
            name           = if ($meta) { $meta.name } else { $sr.SubFolder }
            status         = $sr.Status
            mgChain        = if ($meta) { $meta.mgChain } else { @() }
            lockCount      = if ($lockCountBySub.ContainsKey($sid)) { [int]$lockCountBySub[$sid] } else { 0 }
            policyCount    = if ($polCountBySub.ContainsKey($sid)) { [int]$polCountBySub[$sid] } else { 0 }
        }
        $subByGuid[$sid] = $sObj
        $subscriptions.Add($sObj)
    }

    # Gateways, Firewalls, Connections, LNGs, ER, vWAN, vHubs, VPN sites, Bastion, DNS resolvers, LBs, AppGWs
    $gwList = New-Object 'System.Collections.Generic.List[object]'
    $gwById = @{}
    foreach ($entry in $rawByType['microsoft.network/virtualnetworkgateways']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        if (-not $id -and $nm) { $id = "/subscriptions/$($subFolderToGuid[$entry.SubFolder])/providers/microsoft.network/virtualnetworkgateways/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $subIds = New-Object 'System.Collections.Generic.List[string]'
        foreach ($ipc in @(Get-AvdAsBuiltProp $r 'properties.ipConfigurations' @())) {
            $sidRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')"
            if ($sidRef) { $subIds.Add($sidRef) }
        }
        $obj = [pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = Get-ArmSubscriptionId $id
            location       = "$(Get-AvdAsBuiltProp $r 'location' '')"
            gatewayType    = "$(Get-AvdAsBuiltProp $r 'properties.gatewayType' 'Vpn')"
            sku            = "$(Get-AvdAsBuiltProp $r 'properties.sku.name' '')"
            subnetIds      = $subIds.ToArray()
            raw            = $r
        }
        $gwList.Add($obj)
        if ($id) { $gwById[$id] = $obj }
    }

    $fwList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/azurefirewalls']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        if (-not $id -and $nm) { $id = "/subscriptions/$($subFolderToGuid[$entry.SubFolder])/providers/microsoft.network/azurefirewalls/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $subIds = New-Object 'System.Collections.Generic.List[string]'
        foreach ($ipc in @(Get-AvdAsBuiltProp $r 'properties.ipConfigurations' @())) {
            $sidRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')"
            if ($sidRef) { $subIds.Add($sidRef) }
        }
        $fwList.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = Get-ArmSubscriptionId $id
            location       = "$(Get-AvdAsBuiltProp $r 'location' '')"
            sku            = "$(Get-AvdAsBuiltProp $r 'properties.sku.name' 'AZFW_VNet')"
            subnetIds      = $subIds.ToArray()
            raw            = $r
        })
    }

    foreach ($entry in $rawByType['microsoft.network/firewallpolicies']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
    }

    $lgwById = @{}
    $lgwList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/localnetworkgateways']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $gwIp = "$(Get-AvdAsBuiltProp $r 'properties.gatewayIpAddress' '')"
        $obj = [pscustomobject]@{
            id               = $id
            name             = $nm
            subscriptionId   = Get-ArmSubscriptionId $id
            location         = "$(Get-AvdAsBuiltProp $r 'location' '')"
            gatewayIpAddress = $gwIp
            addressPrefixes  = @((Get-AvdAsBuiltProp $r 'properties.localNetworkAddressSpace.addressPrefixes' @()) | ForEach-Object { "$_" })
        }
        $lgwList.Add($obj)
        if ($id) { $lgwById[$id] = $obj }
    }

    $erById = @{}
    $erList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/expressroutecircuits']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $obj = [pscustomobject]@{
            id              = $id
            name            = $nm
            subscriptionId  = Get-ArmSubscriptionId $id
            location        = "$(Get-AvdAsBuiltProp $r 'location' '')"
            peeringLocation = "$(Get-AvdAsBuiltProp $r 'properties.serviceProviderProperties.peeringLocation' '')"
            providerName    = "$(Get-AvdAsBuiltProp $r 'properties.serviceProviderProperties.serviceProviderName' '')"
            bandwidthMbps   = "$(Get-AvdAsBuiltProp $r 'properties.serviceProviderProperties.bandwidthInMbps' '')"
        }
        if ($obj.providerName) { Add-DiagramSourceName -Set $sourceNameSet -Value $obj.providerName }
        $erList.Add($obj)
        if ($id) { $erById[$id] = $obj }
    }

    $connList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/connections']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $connList.Add([pscustomobject]@{
            id               = $id
            name             = $nm
            connectionType   = "$(Get-AvdAsBuiltProp $r 'properties.connectionType' '')"
            connectionStatus = "$(Get-AvdAsBuiltProp $r 'properties.connectionStatus' '')"
            gw1Id            = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualNetworkGateway1.id' '')"
            gw2Id            = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualNetworkGateway2.id' '')"
            lgw2Id           = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.localNetworkGateway2.id' '')"
            peerId           = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.peer.id' '')"
        })
    }

    $vwanList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/virtualwans']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        $vwanList.Add([pscustomobject]@{ id = $id; name = $nm; location = "$(Get-AvdAsBuiltProp $r 'location' '')" })
    }

    $vpnSiteById = @{}
    $vpnSiteList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/vpnsites']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        $vwanRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualWan.id' '')"
        $obj = [pscustomobject]@{ id = $id; name = $nm; location = "$(Get-AvdAsBuiltProp $r 'location' '')"; virtualWanId = $vwanRef }
        $vpnSiteList.Add($obj)
        if ($id) { $vpnSiteById[$id] = $obj }
    }

    $vhubList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/virtualhubs']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $vnetConns = New-Object 'System.Collections.Generic.List[string]'
        foreach ($vc in @(Get-AvdAsBuiltProp $r 'properties.virtualNetworkConnections' @())) {
            $rvn = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $vc 'properties.remoteVirtualNetwork.id' '')"
            if ($rvn) { $vnetConns.Add($rvn) }
        }
        $vhubList.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = Get-ArmSubscriptionId $id
            location       = "$(Get-AvdAsBuiltProp $r 'location' '')"
            addressPrefix  = "$(Get-AvdAsBuiltProp $r 'properties.addressPrefix' '')"
            virtualWanId   = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualWan.id' '')"
            vnetConnIds    = $vnetConns.ToArray()
        })
    }

    # Route Tables (detect 0.0.0.0/0 -> VirtualAppliance for [UDR->FW])
    $rtInfoById = @{}
    foreach ($entry in $rawByType['microsoft.network/routetables']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $hasDefaultVa = $false
        foreach ($rt in @(Get-AvdAsBuiltProp $r 'properties.routes' @())) {
            $ap = "$(Get-AvdAsBuiltProp $rt 'properties.addressPrefix' '')"
            $nh = "$(Get-AvdAsBuiltProp $rt 'properties.nextHopType' '')"
            if ($ap -eq '0.0.0.0/0' -and $nh -ieq 'VirtualAppliance') {
                $hasDefaultVa = $true
                break
            }
        }
        if ($id) {
            $rtInfoById[$id] = [pscustomobject]@{ id = $id; name = $nm; hasUdrToFw = $hasDefaultVa }
        }
    }

    # NSGs, NAT Gateways, Public IPs, ASGs, DDoS Plans (sourceNames + subnet maps)
    foreach ($entry in $rawByType['microsoft.network/networksecuritygroups']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' ''))"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain (ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')") 'network'
    }
    foreach ($entry in $rawByType['microsoft.network/natgateways']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain (ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')") 'network'
    }
    foreach ($entry in $rawByType['microsoft.network/publicipaddresses']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' ''))"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
    }
    foreach ($entry in $rawByType['microsoft.network/applicationsecuritygroups']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
    }
    foreach ($entry in $rawByType['microsoft.network/ddosprotectionplans']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
    }

    # Bastion, DNS Resolvers, LBs, AppGWs, VMSS, AKS, Web Sites -> subnet attachments
    $subnetAttachments = @{} # subnetId -> List of attachment objects
    $addSubnetAttachment = {
        param([string]$SubnetId, [string]$Kind, [string]$Name, [string]$Id)
        $sidNorm = ConvertTo-NormalizedArmId $SubnetId
        if (-not $sidNorm) { return }
        if (-not $subnetAttachments.ContainsKey($sidNorm)) {
            $subnetAttachments[$sidNorm] = New-Object 'System.Collections.Generic.List[object]'
        }
        $subnetAttachments[$sidNorm].Add([pscustomobject]@{ kind = $Kind; name = $Name; id = $Id })
    }

    foreach ($entry in $rawByType['microsoft.network/bastionhosts']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'network'
        foreach ($ipc in @(Get-AvdAsBuiltProp $r 'properties.ipConfigurations' @())) {
            & $addSubnetAttachment "$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')" 'bastion' $nm $id
        }
    }
    foreach ($entry in $rawByType['microsoft.network/dnsresolvers']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'network'
    }
    foreach ($entry in $rawByType['microsoft.network/loadbalancers']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'network'
        foreach ($fe in @(Get-AvdAsBuiltProp $r 'properties.frontendIPConfigurations' @())) {
            & $addSubnetAttachment "$(Get-AvdAsBuiltProp $fe 'properties.subnet.id' '')" 'lb' $nm $id
        }
    }
    foreach ($entry in $rawByType['microsoft.network/applicationgateways']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'network'
        foreach ($gc in @(Get-AvdAsBuiltProp $r 'properties.gatewayIPConfigurations' @())) {
            & $addSubnetAttachment "$(Get-AvdAsBuiltProp $gc 'properties.subnet.id' '')" 'agw' $nm $id
        }
    }
    foreach ($entry in $rawByType['microsoft.compute/virtualmachinescalesets']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'compute'
    }
    foreach ($entry in $rawByType['microsoft.containerservice/managedclusters']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'compute'
    }
    foreach ($entry in $rawByType['microsoft.web/sites']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'compute'
    }

    # Private Endpoints + Private DNS Zones + Links + Zone Groups
    $pdnsZones = New-Object 'System.Collections.Generic.List[object]'
    $pdnsById = @{}
    foreach ($entry in $rawByType['microsoft.network/privatednszones']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        & $bumpRgDomain $id 'network'
        $obj = [pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = Get-ArmSubscriptionId $id
            vnetLinksCount = [int](Get-AvdAsBuiltProp $r 'properties.numberOfVirtualNetworkLinks' 0)
        }
        $pdnsZones.Add($obj)
        if ($id) { $pdnsById[$id] = $obj }
    }
    $pdnsLinks = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/privatednszones/virtualnetworklinks']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        $vnetRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualNetwork.id' '')"
        $zoneId = if ($id -match '^(.*?/providers/microsoft\.network/privatednszones/[^/]+)') { $Matches[1] } else { '' }
        $pdnsLinks.Add([pscustomobject]@{ id = $id; name = $nm; zoneId = $zoneId; vnetId = $vnetRef })
    }
    $peToDnsZoneIds = @{}
    foreach ($entry in $rawPdzg) {
        $r = $entry.Row
        $parentPeId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'parentId' '')"
        $items = if ($null -ne (Get-AvdAsBuiltProp $r 'items' $null)) { @(Get-AvdAsBuiltProp $r 'items' @()) } else { @($r) }
        foreach ($it in $items) {
            if (-not $parentPeId) {
                $itId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $it 'id' '')"
                if ($itId -match '^(.*?/providers/microsoft\.network/privateendpoints/[^/]+)') { $parentPeId = $Matches[1] }
            }
            foreach ($cfg in @(Get-AvdAsBuiltProp $it 'properties.privateDnsZoneConfigs' @())) {
                $zid = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $cfg 'properties.privateDnsZoneId' (Get-AvdAsBuiltProp $cfg 'privateDnsZoneId' ''))"
                if ($parentPeId -and $zid) {
                    if (-not $peToDnsZoneIds.ContainsKey($parentPeId)) {
                        $peToDnsZoneIds[$parentPeId] = New-Object 'System.Collections.Generic.List[string]'
                    }
                    if (-not $peToDnsZoneIds[$parentPeId].Contains($zid)) {
                        $peToDnsZoneIds[$parentPeId].Add($zid)
                    }
                }
            }
        }
    }

    $privateEndpoints = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.network/privateendpoints']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $subRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.subnet.id' '')"
        $targetIds = New-Object 'System.Collections.Generic.List[string]'
        $groupIds = New-Object 'System.Collections.Generic.List[string]'
        foreach ($plsc in @(Get-AvdAsBuiltProp $r 'properties.privateLinkServiceConnections' @())) {
            $tid = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $plsc 'properties.privateLinkServiceId' '')"
            if ($tid) { $targetIds.Add($tid) }
            foreach ($gid in @(Get-AvdAsBuiltProp $plsc 'properties.groupIds' @())) {
                if ("$gid") { $groupIds.Add("$gid") }
            }
        }
        foreach ($mplsc in @(Get-AvdAsBuiltProp $r 'properties.manualPrivateLinkServiceConnections' @())) {
            $tid = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $mplsc 'properties.privateLinkServiceId' '')"
            if ($tid) { $targetIds.Add($tid) }
            foreach ($gid in @(Get-AvdAsBuiltProp $mplsc 'properties.groupIds' @())) {
                if ("$gid") { $groupIds.Add("$gid") }
            }
        }
        if ($subRef) { & $addSubnetAttachment $subRef 'pe' $nm $id }
        $dnsZonesForPe = if ($id -and $peToDnsZoneIds.ContainsKey($id)) { $peToDnsZoneIds[$id].ToArray() } else { @() }
        $privateEndpoints.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = Get-ArmSubscriptionId $id
            subnetId       = $subRef
            targetIds      = $targetIds.ToArray()
            groupIds       = $groupIds.ToArray()
            dnsZoneIds     = $dnsZonesForPe
        })
    }

    # NICs -> Subnet mapping + VM attachments
    $nicById = @{}
    $vmToSubnetIds = @{}
    foreach ($entry in $rawByType['microsoft.network/networkinterfaces']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'
        $vmRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.virtualMachine.id' '')"
        $peRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.privateEndpoint.id' '')"
        $sids = New-Object 'System.Collections.Generic.List[string]'
        foreach ($ipc in @(Get-AvdAsBuiltProp $r 'properties.ipConfigurations' @())) {
            $sRef = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $ipc 'properties.subnet.id' '')"
            if ($sRef) { $sids.Add($sRef) }
        }
        if ($id) {
            $nicById[$id] = [pscustomobject]@{ id = $id; name = $nm; vmId = $vmRef; peId = $peRef; subnetIds = $sids.ToArray() }
        }
        if ($vmRef) {
            if (-not $vmToSubnetIds.ContainsKey($vmRef)) { $vmToSubnetIds[$vmRef] = New-Object 'System.Collections.Generic.List[string]' }
            foreach ($sRef in $sids) {
                if (-not $vmToSubnetIds[$vmRef].Contains($sRef)) { $vmToSubnetIds[$vmRef].Add($sRef) }
            }
        }
    }

    # VM Extensions -> Join model per VM (NEVER read settings or protectedSettings)
    $vmJoinMap = @{}
    foreach ($entry in $rawByType['microsoft.compute/virtualmachines/extensions']) {
        $r = $entry.Row
        $extId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $extName = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value $extName
        $extType = "$(Get-AvdAsBuiltProp $r 'properties.type' (Get-AvdAsBuiltProp $r 'ExtensionType' ''))"
        $ownerVm = if ($extId -match '^(.*?)/extensions/') { $Matches[1] } else { '' }
        if ($ownerVm) {
            if (-not $vmJoinMap.ContainsKey($ownerVm)) { $vmJoinMap[$ownerVm] = @{ entra = $false; adds = $false } }
            if ($extType -ieq 'AADLoginForWindows') { $vmJoinMap[$ownerVm].entra = $true }
            elseif ($extType -ieq 'JsonADDomainExtension') { $vmJoinMap[$ownerVm].adds = $true }
        }
    }

    # Virtual Machines (allowlist only: NO customData, userData, osProfile secrets)
    $vmsById = @{}
    $vmsByName = @{}
    $vmList = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.compute/virtualmachines']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        if (-not $id -and $nm) { $id = "/subscriptions/$($subFolderToGuid[$entry.SubFolder])/providers/microsoft.compute/virtualmachines/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'compute'
        $vmSize = "$(Get-AvdAsBuiltProp $r 'properties.hardwareProfile.vmSize' (Get-AvdAsBuiltProp $r 'VmSize' ''))"
        $osType = "$(Get-AvdAsBuiltProp $r 'properties.storageProfile.osDisk.osType' '')"
        $sids = New-Object 'System.Collections.Generic.List[string]'
        if ($vmToSubnetIds.ContainsKey($id)) {
            foreach ($sRef in $vmToSubnetIds[$id]) { if (-not $sids.Contains($sRef)) { $sids.Add($sRef) } }
        }
        foreach ($nicRefObj in @(Get-AvdAsBuiltProp $r 'properties.networkProfile.networkInterfaces' @())) {
            $nicId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $nicRefObj 'id' '')"
            if ($nicId -and $nicById.ContainsKey($nicId)) {
                foreach ($sRef in $nicById[$nicId].subnetIds) {
                    if (-not $sids.Contains($sRef)) { $sids.Add($sRef) }
                }
            }
        }
        $joinType = 'Unknown'
        if ($vmJoinMap.ContainsKey($id)) {
            $j = $vmJoinMap[$id]
            if ($j.entra -and $j.adds) { $joinType = 'HybridEntra' }
            elseif ($j.entra) { $joinType = 'EntraID' }
            elseif ($j.adds) { $joinType = 'ADDS' }
        }
        $vmObj = [pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = if (Get-ArmSubscriptionId $id) { Get-ArmSubscriptionId $id } else { $subFolderToGuid[$entry.SubFolder] }
            location       = "$(Get-AvdAsBuiltProp $r 'location' (Get-AvdAsBuiltProp $r 'Location' ''))"
            vmSize         = $vmSize
            osType         = $osType
            joinType       = $joinType
            subnetIds      = $sids.ToArray()
        }
        $vmList.Add($vmObj)
        if ($id) { $vmsById[$id] = $vmObj }
        if ($nm) { $vmsByName[$nm.ToLowerInvariant()] = $vmObj }
    }

    # Virtual Networks, Subnets, and Peerings (unified Get-AvdAsBuiltVnetRole)
    $rawGwObjs = @($gwList | ForEach-Object { $_.raw })
    $rawFwObjs = @($fwList | ForEach-Object { $_.raw })
    $vnets = New-Object 'System.Collections.Generic.List[object]'
    $vnetById = @{}
    $subnetById = @{}
    $rawPeerings = New-Object 'System.Collections.Generic.List[object]'

    foreach ($entry in $rawByType['microsoft.network/virtualnetworks']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.network/virtualnetworks/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'network'

        $roleInfo = Get-AvdAsBuiltVnetRole -Vnet $r -VirtualNetworkGateways $rawGwObjs -AzureFirewalls $rawFwObjs
        $prefixes = @((Get-AvdAsBuiltProp $r 'properties.addressSpace.addressPrefixes' @()) | ForEach-Object { "$_" } | Where-Object { $_ })
        $dnsServers = @((Get-AvdAsBuiltProp $r 'properties.dhcpOptions.dnsServers' @()) | ForEach-Object { "$_" } | Where-Object { $_ })
        $ddosEnabled = [bool](Get-AvdAsBuiltProp $r 'properties.enableDdosProtection' $false)

        $subnetsOut = New-Object 'System.Collections.Generic.List[object]'
        foreach ($sb in @(Get-AvdAsBuiltProp $r 'properties.subnets' @())) {
            if ($null -eq $sb) { continue }
            $sbn = "$(Get-AvdAsBuiltProp $sb 'name' '')"
            $sbid = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $sb 'id' '')"
            if (-not $sbid -and $id -and $sbn) { $sbid = "$id/subnets/$($sbn.ToLowerInvariant())" }
            Add-DiagramSourceName -Set $sourceNameSet -Value $sbn
            $sPrefix = "$(Get-AvdAsBuiltProp $sb 'properties.addressPrefix' '')"
            $nsgId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $sb 'properties.networkSecurityGroup.id' '')"
            $rtId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $sb 'properties.routeTable.id' '')"
            $natId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $sb 'properties.natGateway.id' '')"
            $delegations = @((Get-AvdAsBuiltProp $sb 'properties.delegations' @()) | ForEach-Object { "$(Get-AvdAsBuiltProp $_ 'properties.serviceName' '')" } | Where-Object { $_ })
            $hasUdrFw = ($rtId -and $rtInfoById.ContainsKey($rtId) -and $rtInfoById[$rtId].hasUdrToFw)
            $att = if ($sbid -and $subnetAttachments.ContainsKey($sbid)) { $subnetAttachments[$sbid].ToArray() } else { @() }
            $hasPe = (@($att | Where-Object { $_.kind -eq 'pe' }).Count -gt 0)

            $sbObj = [pscustomobject]@{
                id          = $sbid
                name        = $sbn
                vnetId      = $id
                prefix      = $sPrefix
                prefixMask  = (ConvertTo-CidrMaskLabel -Prefix $sPrefix)
                hasNsg      = (-not [string]::IsNullOrEmpty($nsgId))
                hasRt       = (-not [string]::IsNullOrEmpty($rtId))
                hasUdrToFw  = $hasUdrFw
                hasNat      = (-not [string]::IsNullOrEmpty($natId))
                hasPe       = $hasPe
                delegations = $delegations
                attachments = $att
            }
            $subnetsOut.Add($sbObj)
            if ($sbid) { $subnetById[$sbid] = $sbObj }
        }

        $vnetObj = [pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = $sid
            location       = "$(Get-AvdAsBuiltProp $r 'location' (Get-AvdAsBuiltProp $r 'Location' ''))"
            role           = $roleInfo.Role
            roleEvidence   = $roleInfo.Evidence
            prefixes       = $prefixes
            prefixMasks    = @($prefixes | ForEach-Object { ConvertTo-CidrMaskLabel -Prefix $_ } | Where-Object { $_ })
            customDnsCount = $dnsServers.Count
            ddos           = $ddosEnabled
            subnets        = $subnetsOut.ToArray()
            resourceCount  = $subnetsOut.Count
        }
        $vnets.Add($vnetObj)
        if ($id) { $vnetById[$id] = $vnetObj }

        foreach ($peer in @(Get-AvdAsBuiltProp $r 'properties.virtualNetworkPeerings' @())) {
            $pName = "$(Get-AvdAsBuiltProp $peer 'name' '')"
            Add-DiagramSourceName -Set $sourceNameSet -Value $pName
            $remoteId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $peer 'properties.remoteVirtualNetwork.id' '')"
            $remoteName = Get-ArmIdSegment $remoteId 'remote-vnet'
            Add-DiagramSourceName -Set $sourceNameSet -Value $remoteName
            $rawPeerings.Add([pscustomobject]@{
                localId       = $id
                localName     = $nm
                peeringName   = $pName
                remoteId      = $remoteId
                remoteName    = $remoteName
                peeringState  = "$(Get-AvdAsBuiltProp $peer 'properties.peeringState' 'Unknown')"
                allowFwd       = [bool](Get-AvdAsBuiltProp $peer 'properties.allowForwardedTraffic' $false)
                useRemoteGw    = [bool](Get-AvdAsBuiltProp $peer 'properties.useRemoteGateways' $false)
                allowGwTransit = [bool](Get-AvdAsBuiltProp $peer 'properties.allowGatewayTransit' $false)
            })
        }
    }

    # Evidence-qualified peering resolution & bidirectional deduplication (Phase 2 spec section 4.2)
    $peerByPair = @{}
    foreach ($rp in $rawPeerings) {
        if ($rp.localId -and $rp.remoteId) {
            $peerByPair["$($rp.localId)->$($rp.remoteId)"] = $rp
        }
    }
    $peerings = New-Object 'System.Collections.Generic.List[object]'
    $seenUndirected = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($rp in $rawPeerings) {
        $a = $rp.localId
        $b = $rp.remoteId
        if (-not $a -or -not $b) { continue }
        $pairKey = if ([System.StringComparer]::Ordinal.Compare($a, $b) -le 0) { "$a<->$b" } else { "$b<->$a" }
        if (-not $seenUndirected.Add($pairKey)) { continue }

        $remoteCollected = $vnetById.ContainsKey($b)
        $revKey = "$b->$a"
        $rev = if ($peerByPair.ContainsKey($revKey)) { $peerByPair[$revKey] } else { $null }

        $state = 'Reciprocal'
        $gwTransitActive = $false
        $asymNotes = New-Object 'System.Collections.Generic.List[string]'
        if (-not $remoteCollected) {
            if ($rp.peeringState -ine 'Connected') {
                $state = 'NonConnected'
                $asymNotes.Add("State=$($rp.peeringState)")
            } else {
                $state = 'RemoteNotCollected'
            }
        } elseif ($null -eq $rev) {
            if ($rp.peeringState -ine 'Connected') {
                $state = 'NonConnected'
                $asymNotes.Add("State=$($rp.peeringState)")
            } else {
                $state = 'MissingReciprocal'
            }
        } else {
            if ($rp.peeringState -ine 'Connected' -or $rev.peeringState -ine 'Connected') {
                $state = 'NonConnected'
                if ($rp.peeringState -ine $rev.peeringState) {
                    $asymNotes.Add("State mismatch ($($rp.peeringState)/$($rev.peeringState))")
                } else {
                    $asymNotes.Add("State=$($rp.peeringState)")
                }
            } else {
                $state = 'Reciprocal'
            }
            if ($rp.allowFwd -ne $rev.allowFwd) { $asymNotes.Add('AllowFwd mismatch') }
            $gwTransitMismatch = ($rp.useRemoteGw -and -not $rev.allowGwTransit) -or ($rev.useRemoteGw -and -not $rp.allowGwTransit)
            $gwTransitActive = ($rp.useRemoteGw -and $rev.allowGwTransit) -or ($rev.useRemoteGw -and $rp.allowGwTransit)
            if ($gwTransitMismatch) { $asymNotes.Add('UseRemoteGw mismatch') }
        }

        $peerings.Add([pscustomobject]@{
            sourceVnetId    = $a
            sourceVnetName  = $rp.localName
            targetVnetId    = $b
            targetVnetName  = if ($remoteCollected) { $vnetById[$b].name } else { $rp.remoteName }
            remoteCollected = $remoteCollected
            state           = $state
            bidirectional   = ($null -ne $rev)
            gatewayTransit  = [bool]$gwTransitActive
            asymmetryNote   = ($asymNotes -join '; ')
        })
    }

    # AVD Control Plane: Workspaces, App Groups, Host Pools, Scaling Plans, Session Hosts
    $hostPools = New-Object 'System.Collections.Generic.List[object]'
    $hpById = @{}
    $hpByName = @{}
    foreach ($entry in $rawByType['microsoft.desktopvirtualization/hostpools']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.desktopvirtualization/hostpools/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.friendlyName' '')"
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.description' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'avd'
        $hpObj = [pscustomobject]@{
            id                    = $id
            name                  = $nm
            subscriptionId        = $sid
            location              = "$(Get-AvdAsBuiltProp $r 'location' (Get-AvdAsBuiltProp $r 'Location' ''))"
            hostPoolType          = "$(Get-AvdAsBuiltProp $r 'properties.hostPoolType' (Get-AvdAsBuiltProp $r 'HostPoolType' 'Unknown'))"
            loadBalancerType      = "$(Get-AvdAsBuiltProp $r 'properties.loadBalancerType' (Get-AvdAsBuiltProp $r 'LoadBalancerType' ''))"
            maxSessionLimit       = "$(Get-AvdAsBuiltProp $r 'properties.maxSessionLimit' (Get-AvdAsBuiltProp $r 'MaxSessionLimit' ''))"
            validationEnvironment = [bool](Get-AvdAsBuiltProp $r 'properties.validationEnvironment' $false)
            publicNetworkAccess   = "$(Get-AvdAsBuiltProp $r 'properties.publicNetworkAccess' '')"
            sessionHostCount      = 0
            availableCount        = 0
            subnetIds             = New-Object 'System.Collections.Generic.List[string]'
            vnetIds               = New-Object 'System.Collections.Generic.List[string]'
            joinTypes             = New-Object 'System.Collections.Generic.List[string]'
            vmSizes               = New-Object 'System.Collections.Generic.List[string]'
        }
        $hostPools.Add($hpObj)
        if ($id) { $hpById[$id] = $hpObj }
        if ($nm) { $hpByName[$nm.ToLowerInvariant()] = $hpObj }
    }

    $appGroups = New-Object 'System.Collections.Generic.List[object]'
    $agById = @{}
    foreach ($entry in $rawByType['microsoft.desktopvirtualization/applicationgroups']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.desktopvirtualization/applicationgroups/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.friendlyName' (Get-AvdAsBuiltProp $r 'FriendlyName' ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.description' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'avd'
        $hpArm = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.hostPoolArmPath' (Get-AvdAsBuiltProp $r 'HostPoolArmPath' ''))"
        $agObj = [pscustomobject]@{
            id                   = $id
            name                 = $nm
            subscriptionId       = $sid
            applicationGroupType = "$(Get-AvdAsBuiltProp $r 'properties.applicationGroupType' (Get-AvdAsBuiltProp $r 'ApplicationGroupType' 'Desktop'))"
            hostPoolId           = $hpArm
        }
        $appGroups.Add($agObj)
        if ($id) { $agById[$id] = $agObj }
    }

    $workspaces = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.desktopvirtualization/workspaces']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.desktopvirtualization/workspaces/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.friendlyName' (Get-AvdAsBuiltProp $r 'FriendlyName' ''))"
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.description' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'avd'
        $agRefs = New-Object 'System.Collections.Generic.List[string]'
        foreach ($ar in @(Get-AvdAsBuiltProp $r 'properties.applicationGroupReferences' @())) {
            $arn = ConvertTo-NormalizedArmId "$ar"
            if ($arn) { $agRefs.Add($arn) }
        }
        $workspaces.Add([pscustomobject]@{
            id                  = $id
            name                = $nm
            subscriptionId      = $sid
            location            = "$(Get-AvdAsBuiltProp $r 'location' (Get-AvdAsBuiltProp $r 'Location' ''))"
            publicNetworkAccess = "$(Get-AvdAsBuiltProp $r 'properties.publicNetworkAccess' '')"
            appGroupRefs        = $agRefs.ToArray()
        })
    }

    $scalingPlans = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.desktopvirtualization/scalingplans']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.desktopvirtualization/scalingplans/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.friendlyName' '')"
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'properties.description' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'avd'
        $hpRefs = New-Object 'System.Collections.Generic.List[string]'
        foreach ($hr in @(Get-AvdAsBuiltProp $r 'properties.hostPoolReferences' @())) {
            $hrId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $hr 'hostPoolArmPath' '')"
            if ($hrId) { $hpRefs.Add($hrId) }
        }
        $scalingPlans.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = $sid
            timeZone       = "$(Get-AvdAsBuiltProp $r 'properties.timeZone' '')"
            hostPoolRefs   = $hpRefs.ToArray()
        })
    }

    # Join Session Hosts -> Host Pools -> VMs -> Subnets/VNets
    $seenSh = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $rawSessionHosts) {
        $r = $entry.Row
        $shRawName = "$(Get-AvdAsBuiltProp $r 'Name' (Get-AvdAsBuiltProp $r 'name' ''))"
        $shLeaf = Get-ArmIdSegment $shRawName ''
        $hpName = "$(Get-AvdAsBuiltProp $r 'HostPoolName' (Get-AvdAsBuiltProp $r 'HostPool' ''))"
        $shId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        if (-not $hpName -and $shRawName -match '^([^/]+)/') { $hpName = $Matches[1] }
        if (-not $hpName -and $shId -match '/hostpools/([^/]+)/sessionhosts/') { $hpName = $Matches[1] }
        if ($shLeaf) { Add-DiagramSourceName -Set $sourceNameSet -Value $shLeaf }
        $assignedUser = "$(Get-AvdAsBuiltProp $r 'AssignedUser' (Get-AvdAsBuiltProp $r 'properties.assignedUser' ''))"
        if ($assignedUser) { Add-DiagramSourceName -Set $sourceNameSet -Value $assignedUser }

        $dedupKey = if ($shId) { $shId } else { "$($entry.SubFolder)|$hpName|$shLeaf" }
        if (-not $seenSh.Add($dedupKey)) { continue }

        $hpObj = $null
        if ($shId -match '^(.+?)/sessionhosts/' -and $hpById.ContainsKey($Matches[1])) {
            $hpObj = $hpById[$Matches[1]]
        } elseif ($hpName -and $hpByName.ContainsKey($hpName.ToLowerInvariant())) {
            $hpObj = $hpByName[$hpName.ToLowerInvariant()]
        }
        $vmResId = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'ResourceId' (Get-AvdAsBuiltProp $r 'properties.resourceId' ''))"
        $vmObj = $null
        if ($vmResId -and $vmsById.ContainsKey($vmResId)) {
            $vmObj = $vmsById[$vmResId]
        } elseif ($shLeaf) {
            $hostShort = ($shLeaf -split '\.')[0].ToLowerInvariant()
            if ($vmsByName.ContainsKey($hostShort)) { $vmObj = $vmsByName[$hostShort] }
        }

        if ($null -ne $hpObj) {
            $hpObj.sessionHostCount++
            $status = "$(Get-AvdAsBuiltProp $r 'Status' (Get-AvdAsBuiltProp $r 'properties.status' ''))"
            if ($status -ieq 'Available') { $hpObj.availableCount++ }
            if ($null -ne $vmObj) {
                if ($vmObj.vmSize -and -not $hpObj.vmSizes.Contains($vmObj.vmSize)) { $hpObj.vmSizes.Add($vmObj.vmSize) }
                if ($vmObj.joinType -and -not $hpObj.joinTypes.Contains($vmObj.joinType)) { $hpObj.joinTypes.Add($vmObj.joinType) }
                foreach ($sbid in $vmObj.subnetIds) {
                    if (-not $hpObj.subnetIds.Contains($sbid)) { $hpObj.subnetIds.Add($sbid) }
                    if ($subnetById.ContainsKey($sbid)) {
                        $vid = $subnetById[$sbid].vnetId
                        if ($vid -and -not $hpObj.vnetIds.Contains($vid)) { $hpObj.vnetIds.Add($vid) }
                    }
                }
            }
        }
    }

    # Storage Accounts, ANF Accounts/Volumes, Key Vaults, Log Analytics
    $storageAccounts = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.storage/storageaccounts']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.storage/storageaccounts/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'storage'
        $storageAccounts.Add([pscustomobject]@{
            id                  = $id
            name                = $nm
            subscriptionId      = $sid
            sku                 = "$(Get-AvdAsBuiltProp $r 'sku.name' (Get-AvdAsBuiltProp $r 'Sku' ''))"
            publicNetworkAccess = "$(Get-AvdAsBuiltProp $r 'properties.publicNetworkAccess' '')"
            identityAuth        = "$(Get-AvdAsBuiltProp $r 'properties.azureFilesIdentityBasedAuthentication.directoryServiceOptions' '')"
        })
    }

    $anfVolumes = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.netapp/netappaccounts']) {
        $r = $entry.Row
        Add-DiagramSourceName -Set $sourceNameSet -Value "$(Get-AvdAsBuiltProp $r 'name' '')"
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain (ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')") 'storage'
    }
    foreach ($entry in $rawByType['microsoft.netapp/netappaccounts/capacitypools/volumes']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-ArmIdSegment $id ''))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'storage'
        $anfVolumes.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = $sid
            subnetId       = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'properties.subnetId' '')"
            serviceLevel   = "$(Get-AvdAsBuiltProp $r 'properties.serviceLevel' '')"
        })
    }

    $keyVaults = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.keyvault/vaults']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.keyvault/vaults/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'ops'
        $keyVaults.Add([pscustomobject]@{
            id                  = $id
            name                = $nm
            subscriptionId      = $sid
            publicNetworkAccess = "$(Get-AvdAsBuiltProp $r 'properties.publicNetworkAccess' '')"
        })
    }

    $logAnalytics = New-Object 'System.Collections.Generic.List[object]'
    foreach ($entry in $rawByType['microsoft.operationalinsights/workspaces']) {
        $r = $entry.Row
        $id = ConvertTo-NormalizedArmId "$(Get-AvdAsBuiltProp $r 'id' '')"
        $nm = "$(Get-AvdAsBuiltProp $r 'name' (Get-AvdAsBuiltProp $r 'Name' (Get-ArmIdSegment $id '')))"
        $sid = Get-ArmSubscriptionId $id
        if (-not $sid) { $sid = $subFolderToGuid[$entry.SubFolder] }
        if (-not $id -and $nm) { $id = "/subscriptions/$sid/providers/microsoft.operationalinsights/workspaces/$($nm.ToLowerInvariant())" }
        Add-DiagramSourceName -Set $sourceNameSet -Value $nm
        Add-DiagramTagSourceName -TagsObj (Get-AvdAsBuiltProp $r 'tags' $null) -Set $sourceNameSet
        & $bumpRgDomain $id 'ops'
        $logAnalytics.Add([pscustomobject]@{
            id             = $id
            name           = $nm
            subscriptionId = $sid
            sku            = "$(Get-AvdAsBuiltProp $r 'properties.sku.name' '')"
        })
    }

    # Finalize resource group summaries with domain counts
    $rgSummaries = New-Object 'System.Collections.Generic.List[object]'
    foreach ($rg in $resourceGroups) {
        $counts = if ($rgDomainCounts.ContainsKey($rg.id)) { $rgDomainCounts[$rg.id] } else { [ordered]@{ avd = 0; network = 0; compute = 0; storage = 0; ops = 0 } }
        $total = $counts.avd + $counts.network + $counts.compute + $counts.storage + $counts.ops
        $rgSummaries.Add([pscustomobject]@{
            id             = $rg.id
            name           = $rg.name
            subscriptionId = $rg.subscriptionId
            counts         = $counts
            totalResources = $total
        })
    }

    # Sort all top-level collections deterministically
    return [pscustomobject]@{
        schema                  = 'avd-current-state-topology-ir/v1'
        mode                    = 'Unredacted'
        pseudonymKeySource      = 'none'
        hasManagementGroupChain = $hasMgChain
        coverage                = $coverage
        planeMarkers            = $planeMarkers
        subscriptions           = @(Get-DiagramSorted $subscriptions.ToArray() { param($x) $x.name })
        resourceGroups          = @(Get-DiagramSorted $rgSummaries.ToArray() { param($x) "$($x.subscriptionId)|$($x.name)" })
        vnets                   = @(Get-DiagramSorted $vnets.ToArray() { param($x) "$($x.role)|$($x.name)" })
        peerings                = @(Get-DiagramSorted $peerings.ToArray() { param($x) "$($x.sourceVnetName)->$($x.targetVnetName)" })
        gateways                = @(Get-DiagramSorted ($gwList.ToArray() | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.name; subscriptionId = $_.subscriptionId; location = $_.location; gatewayType = $_.gatewayType; sku = $_.sku; subnetIds = $_.subnetIds } }) { param($x) $x.name })
        firewalls               = @(Get-DiagramSorted ($fwList.ToArray() | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.name; subscriptionId = $_.subscriptionId; location = $_.location; sku = $_.sku; subnetIds = $_.subnetIds } }) { param($x) $x.name })
        connections             = @(Get-DiagramSorted $connList.ToArray() { param($x) $x.name })
        localNetworkGateways    = @(Get-DiagramSorted $lgwList.ToArray() { param($x) $x.name })
        expressRouteCircuits    = @(Get-DiagramSorted $erList.ToArray() { param($x) $x.name })
        virtualWans             = @(Get-DiagramSorted $vwanList.ToArray() { param($x) $x.name })
        virtualHubs             = @(Get-DiagramSorted $vhubList.ToArray() { param($x) $x.name })
        vpnSites                = @(Get-DiagramSorted $vpnSiteList.ToArray() { param($x) $x.name })
        privateEndpoints        = @(Get-DiagramSorted $privateEndpoints.ToArray() { param($x) $x.name })
        privateDnsZones         = @(Get-DiagramSorted $pdnsZones.ToArray() { param($x) $x.name })
        privateDnsLinks         = @(Get-DiagramSorted $pdnsLinks.ToArray() { param($x) $x.name })
        vms                     = @(Get-DiagramSorted $vmList.ToArray() { param($x) $x.name })
        hostPools               = @(Get-DiagramSorted $hostPools.ToArray() { param($x) $x.name })
        appGroups               = @(Get-DiagramSorted $appGroups.ToArray() { param($x) $x.name })
        workspaces              = @(Get-DiagramSorted $workspaces.ToArray() { param($x) $x.name })
        scalingPlans            = @(Get-DiagramSorted $scalingPlans.ToArray() { param($x) $x.name })
        storageAccounts         = @(Get-DiagramSorted $storageAccounts.ToArray() { param($x) $x.name })
        anfVolumes              = @(Get-DiagramSorted $anfVolumes.ToArray() { param($x) $x.name })
        keyVaults               = @(Get-DiagramSorted $keyVaults.ToArray() { param($x) $x.name })
        logAnalytics            = @(Get-DiagramSorted $logAnalytics.ToArray() { param($x) $x.name })
        sourceNames             = @($sourceNameSet | Sort-Object)
    }
}

#endregion Topology IR Builder

#region Redaction Projection

function ConvertTo-AvdRedactedTopologyModel {
    <#
    .SYNOPSIS
        Projects an unredacted topology IR onto a zero-leak redacted IR using Get-AvdcsPseudonym
        across all 37 kinds while preserving reserved subnet names and public Azure vocabulary.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)][object]$Model,
        [Parameter(Mandatory = $true)][AllowNull()][byte[]]$Key,
        [ValidateSet('file', 'created', 'ephemeral')][string]$KeySource = 'ephemeral'
    )
    if ($null -eq $Key -or $Key.Length -lt 32) {
        throw 'Estate key must be at least 32 bytes for redaction.'
    }
    $reservedSubnets = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rs in @(Get-AvdcsReservedSubnetNames)) { [void]$reservedSubnets.Add($rs) }

    $idMap = @{}
    $mapId = {
        param([string]$Kind, [string]$RawId, [string]$FallbackName = '')
        $keyVal = if (-not [string]::IsNullOrWhiteSpace($RawId)) { $RawId.Trim().ToLowerInvariant() } else { $FallbackName.Trim().ToLowerInvariant() }
        if (-not $keyVal) { return '' }
        if ($idMap.ContainsKey("$Kind|$keyVal")) { return $idMap["$Kind|$keyVal"] }
        $p = Get-AvdcsPseudonym -Kind $Kind -Value $keyVal -Key $Key
        $idMap["$Kind|$keyVal"] = $p
        return $p
    }
    $inferKindFromArmId = {
        param([string]$ArmId)
        $l = "$ArmId".ToLowerInvariant()
        if ($l -match '/microsoft\.desktopvirtualization/hostpools') { return 'hp' }
        if ($l -match '/microsoft\.desktopvirtualization/applicationgroups') { return 'ag' }
        if ($l -match '/microsoft\.desktopvirtualization/workspaces') { return 'ws' }
        if ($l -match '/microsoft\.desktopvirtualization/scalingplans') { return 'sp' }
        if ($l -match '/microsoft\.storage/storageaccounts') { return 'st' }
        if ($l -match '/microsoft\.netapp/') { return 'anf' }
        if ($l -match '/microsoft\.keyvault/vaults') { return 'kv' }
        if ($l -match '/microsoft\.operationalinsights/workspaces') { return 'la' }
        if ($l -match '/microsoft\.network/virtualnetworks/') { return 'snet' }
        if ($l -match '/microsoft\.network/virtualnetworks') { return 'vnet' }
        if ($l -match '/microsoft\.network/privateendpoints') { return 'pe' }
        if ($l -match '/microsoft\.network/azurefirewalls') { return 'fw' }
        if ($l -match '/microsoft\.network/virtualnetworkgateways') { return 'gw' }
        if ($l -match '/microsoft\.network/localnetworkgateways') { return 'lgw' }
        if ($l -match '/microsoft\.network/expressroutecircuits') { return 'er' }
        if ($l -match '/microsoft\.network/virtualwans') { return 'vwan' }
        if ($l -match '/microsoft\.network/virtualhubs') { return 'vhub' }
        if ($l -match '/microsoft\.network/bastionhosts') { return 'bastion' }
        if ($l -match '/microsoft\.network/loadbalancers') { return 'lb' }
        if ($l -match '/microsoft\.network/applicationgateways') { return 'agw' }
        if ($l -match '/microsoft\.compute/virtualmachinescalesets') { return 'vmss' }
        if ($l -match '/microsoft\.compute/virtualmachines') { return 'vm' }
        if ($l -match '/microsoft\.containerservice/managedclusters') { return 'aks' }
        return 'res'
    }

    $subsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($s in @($Model.subscriptions)) {
        $subPseudo = & $mapId 'sub' $s.subscriptionId $s.name
        $mgOut = New-Object 'System.Collections.Generic.List[object]'
        foreach ($mg in @($s.mgChain)) {
            $mgPseudo = & $mapId 'mg' $mg.id $mg.name
            $mgOut.Add([pscustomobject]@{ id = $mgPseudo; name = $mgPseudo; displayName = $mgPseudo })
        }
        $subsOut.Add([pscustomobject]@{
            id             = $subPseudo
            subscriptionId = $subPseudo
            name           = $subPseudo
            status         = $s.status
            mgChain        = $mgOut.ToArray()
            lockCount      = $s.lockCount
            policyCount    = $s.policyCount
        })
    }

    $rgsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($rg in @($Model.resourceGroups)) {
        $rgPseudo = & $mapId 'rg' $rg.id $rg.name
        $rgsOut.Add([pscustomobject]@{
            id             = $rgPseudo
            name           = $rgPseudo
            subscriptionId = & $mapId 'sub' $rg.subscriptionId
            counts         = $rg.counts
            totalResources = $rg.totalResources
        })
    }

    $vnetsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($v in @($Model.vnets)) {
        $vPseudo = & $mapId 'vnet' $v.id $v.name
        $subPseudo = & $mapId 'sub' $v.subscriptionId
        $subnetsOut = New-Object 'System.Collections.Generic.List[object]'
        foreach ($sb in @($v.subnets)) {
            $sbPseudoId = & $mapId 'snet' $sb.id "$($v.name)/$($sb.name)"
            $sbLabel = if ($reservedSubnets.Contains($sb.name)) { $sb.name } else { $sbPseudoId }
            $attOut = New-Object 'System.Collections.Generic.List[object]'
            foreach ($at in @($sb.attachments)) {
                $aKind = if ($at.kind -in @('pe', 'lb', 'agw', 'bastion')) { $at.kind } else { 'res' }
                $aPseudo = & $mapId $aKind $at.id $at.name
                $attOut.Add([pscustomobject]@{ kind = $at.kind; name = $aPseudo; id = $aPseudo })
            }
            $safeDelegations = @($sb.delegations | Where-Object { $_ -match '^Microsoft\.[A-Za-z0-9]+(?:/[A-Za-z0-9._-]+)+$' })
            $subnetsOut.Add([pscustomobject]@{
                id          = $sbPseudoId
                name        = $sbLabel
                vnetId      = $vPseudo
                prefix      = $sb.prefixMask
                prefixMask  = $sb.prefixMask
                hasNsg      = $sb.hasNsg
                hasRt       = $sb.hasRt
                hasUdrToFw  = $sb.hasUdrToFw
                hasNat      = $sb.hasNat
                hasPe       = $sb.hasPe
                delegations = $safeDelegations
                attachments = $attOut.ToArray()
            })
        }
        $vnetsOut.Add([pscustomobject]@{
            id             = $vPseudo
            name           = $vPseudo
            subscriptionId = $subPseudo
            location       = $v.location
            role           = $v.role
            roleEvidence   = $v.roleEvidence
            prefixes       = $v.prefixMasks
            prefixMasks    = $v.prefixMasks
            customDnsCount = $v.customDnsCount
            ddos           = $v.ddos
            subnets        = $subnetsOut.ToArray()
            resourceCount  = $v.resourceCount
        })
    }

    $peeringsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pr in @($Model.peerings)) {
        $srcP = & $mapId 'vnet' $pr.sourceVnetId $pr.sourceVnetName
        $dstP = & $mapId 'vnet' $pr.targetVnetId $pr.targetVnetName
        $peeringsOut.Add([pscustomobject]@{
            sourceVnetId    = $srcP
            sourceVnetName  = $srcP
            targetVnetId    = $dstP
            targetVnetName  = $dstP
            remoteCollected = $pr.remoteCollected
            state           = $pr.state
            bidirectional   = $pr.bidirectional
            gatewayTransit  = [bool](Get-AvdAsBuiltProp $pr 'gatewayTransit' $false)
            asymmetryNote   = $pr.asymmetryNote
        })
    }

    $mapSubnetList = {
        param([string[]]$Ids)
        $res = New-Object 'System.Collections.Generic.List[string]'
        foreach ($i in @($Ids)) {
            $p = & $mapId 'snet' $i
            if ($p) { $res.Add($p) }
        }
        return $res.ToArray()
    }

    $gwsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($g in @($Model.gateways)) {
        $gp = & $mapId 'gw' $g.id $g.name
        $gwsOut.Add([pscustomobject]@{
            id             = $gp
            name           = $gp
            subscriptionId = & $mapId 'sub' $g.subscriptionId
            location       = $g.location
            gatewayType    = $g.gatewayType
            sku            = $g.sku
            subnetIds      = (& $mapSubnetList $g.subnetIds)
        })
    }

    $fwsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($f in @($Model.firewalls)) {
        $fp = & $mapId 'fw' $f.id $f.name
        $fwsOut.Add([pscustomobject]@{
            id             = $fp
            name           = $fp
            subscriptionId = & $mapId 'sub' $f.subscriptionId
            location       = $f.location
            sku            = $f.sku
            subnetIds      = (& $mapSubnetList $f.subnetIds)
        })
    }

    $connsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($c in @($Model.connections)) {
        $cp = & $mapId 'conn' $c.id $c.name
        $connsOut.Add([pscustomobject]@{
            id               = $cp
            name             = $cp
            connectionType   = $c.connectionType
            connectionStatus = $c.connectionStatus
            gw1Id            = & $mapId 'gw' $c.gw1Id
            gw2Id            = & $mapId 'gw' $c.gw2Id
            lgw2Id           = & $mapId 'lgw' $c.lgw2Id
            peerId           = & $mapId 'er' $c.peerId
        })
    }

    $lgwsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($l in @($Model.localNetworkGateways)) {
        $lp = & $mapId 'lgw' $l.id $l.name
        $lgwsOut.Add([pscustomobject]@{
            id               = $lp
            name             = $lp
            subscriptionId   = & $mapId 'sub' $l.subscriptionId
            location         = $l.location
            gatewayIpAddress = ''
            addressPrefixes  = @($l.addressPrefixes | ForEach-Object { ConvertTo-CidrMaskLabel -Prefix $_ } | Where-Object { $_ })
        })
    }

    $ersOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in @($Model.expressRouteCircuits)) {
        $ep = & $mapId 'er' $e.id $e.name
        $ersOut.Add([pscustomobject]@{
            id              = $ep
            name            = $ep
            subscriptionId  = & $mapId 'sub' $e.subscriptionId
            location        = $e.location
            peeringLocation = $e.peeringLocation
            providerName    = ''
            bandwidthMbps   = $e.bandwidthMbps
        })
    }

    $vwansOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($vw in @($Model.virtualWans)) {
        $vp = & $mapId 'vwan' $vw.id $vw.name
        $vwansOut.Add([pscustomobject]@{ id = $vp; name = $vp; location = $vw.location })
    }

    $vhubsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($vh in @($Model.virtualHubs)) {
        $vp = & $mapId 'vhub' $vh.id $vh.name
        $vhubsOut.Add([pscustomobject]@{
            id             = $vp
            name           = $vp
            subscriptionId = & $mapId 'sub' $vh.subscriptionId
            location       = $vh.location
            addressPrefix  = (ConvertTo-CidrMaskLabel -Prefix $vh.addressPrefix)
            virtualWanId   = & $mapId 'vwan' $vh.virtualWanId
            vnetConnIds    = @($vh.vnetConnIds | ForEach-Object { & $mapId 'vnet' $_ } | Where-Object { $_ })
        })
    }

    $vpnSitesOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($vs in @($Model.vpnSites)) {
        $vp = & $mapId 'res' $vs.id $vs.name
        $vpnSitesOut.Add([pscustomobject]@{ id = $vp; name = $vp; location = $vs.location; virtualWanId = & $mapId 'vwan' $vs.virtualWanId })
    }

    $pesOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($pe in @($Model.privateEndpoints)) {
        $pep = & $mapId 'pe' $pe.id $pe.name
        $tMapped = New-Object 'System.Collections.Generic.List[string]'
        foreach ($tid in @($pe.targetIds)) {
            $tk = & $inferKindFromArmId $tid
            $tMapped.Add((& $mapId $tk $tid))
        }
        $dzMapped = @($pe.dnsZoneIds | ForEach-Object { & $mapId 'res' $_ } | Where-Object { $_ })
        $pesOut.Add([pscustomobject]@{
            id             = $pep
            name           = $pep
            subscriptionId = & $mapId 'sub' $pe.subscriptionId
            subnetId       = & $mapId 'snet' $pe.subnetId
            targetIds      = $tMapped.ToArray()
            groupIds       = $pe.groupIds
            dnsZoneIds     = $dzMapped
        })
    }

    $pdnsZonesOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($dz in @($Model.privateDnsZones)) {
        $dzp = & $mapId 'res' $dz.id $dz.name
        $pdnsZonesOut.Add([pscustomobject]@{ id = $dzp; name = $dzp; subscriptionId = & $mapId 'sub' $dz.subscriptionId; vnetLinksCount = $dz.vnetLinksCount })
    }

    $pdnsLinksOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($dl in @($Model.privateDnsLinks)) {
        $dlp = & $mapId 'res' $dl.id $dl.name
        $pdnsLinksOut.Add([pscustomobject]@{ id = $dlp; name = $dlp; zoneId = & $mapId 'res' $dl.zoneId; vnetId = & $mapId 'vnet' $dl.vnetId })
    }

    $vmsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($vm in @($Model.vms)) {
        $vmp = & $mapId 'vm' $vm.id $vm.name
        $vmsOut.Add([pscustomobject]@{
            id             = $vmp
            name           = $vmp
            subscriptionId = & $mapId 'sub' $vm.subscriptionId
            location       = $vm.location
            vmSize         = $vm.vmSize
            osType         = $vm.osType
            joinType       = $vm.joinType
            subnetIds      = (& $mapSubnetList $vm.subnetIds)
        })
    }

    $hpsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($hp in @($Model.hostPools)) {
        $hpp = & $mapId 'hp' $hp.id $hp.name
        $hpsOut.Add([pscustomobject]@{
            id                    = $hpp
            name                  = $hpp
            subscriptionId        = & $mapId 'sub' $hp.subscriptionId
            location              = $hp.location
            hostPoolType          = $hp.hostPoolType
            loadBalancerType      = $hp.loadBalancerType
            maxSessionLimit       = $hp.maxSessionLimit
            validationEnvironment = $hp.validationEnvironment
            publicNetworkAccess   = $hp.publicNetworkAccess
            sessionHostCount      = $hp.sessionHostCount
            availableCount        = $hp.availableCount
            subnetIds             = (& $mapSubnetList $hp.subnetIds)
            vnetIds               = @($hp.vnetIds | ForEach-Object { & $mapId 'vnet' $_ } | Where-Object { $_ })
            joinTypes             = $hp.joinTypes
            vmSizes               = $hp.vmSizes
        })
    }

    $agsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($ag in @($Model.appGroups)) {
        $agp = & $mapId 'ag' $ag.id $ag.name
        $agsOut.Add([pscustomobject]@{
            id                   = $agp
            name                 = $agp
            subscriptionId       = & $mapId 'sub' $ag.subscriptionId
            applicationGroupType = $ag.applicationGroupType
            hostPoolId           = & $mapId 'hp' $ag.hostPoolId
        })
    }

    $wssOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($ws in @($Model.workspaces)) {
        $wsp = & $mapId 'ws' $ws.id $ws.name
        $wssOut.Add([pscustomobject]@{
            id                  = $wsp
            name                = $wsp
            subscriptionId      = & $mapId 'sub' $ws.subscriptionId
            location            = $ws.location
            publicNetworkAccess = $ws.publicNetworkAccess
            appGroupRefs        = @($ws.appGroupRefs | ForEach-Object { & $mapId 'ag' $_ } | Where-Object { $_ })
        })
    }

    $spsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($sp in @($Model.scalingPlans)) {
        $spp = & $mapId 'sp' $sp.id $sp.name
        $spsOut.Add([pscustomobject]@{
            id             = $spp
            name           = $spp
            subscriptionId = & $mapId 'sub' $sp.subscriptionId
            timeZone       = $sp.timeZone
            hostPoolRefs   = @($sp.hostPoolRefs | ForEach-Object { & $mapId 'hp' $_ } | Where-Object { $_ })
        })
    }

    $stsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($st in @($Model.storageAccounts)) {
        $stp = & $mapId 'st' $st.id $st.name
        $stsOut.Add([pscustomobject]@{
            id                  = $stp
            name                = $stp
            subscriptionId      = & $mapId 'sub' $st.subscriptionId
            sku                 = $st.sku
            publicNetworkAccess = $st.publicNetworkAccess
            identityAuth        = $st.identityAuth
        })
    }

    $anfOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($av in @($Model.anfVolumes)) {
        $avp = & $mapId 'anf' $av.id $av.name
        $anfOut.Add([pscustomobject]@{
            id             = $avp
            name           = $avp
            subscriptionId = & $mapId 'sub' $av.subscriptionId
            subnetId       = & $mapId 'snet' $av.subnetId
            serviceLevel   = $av.serviceLevel
        })
    }

    $kvsOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($kv in @($Model.keyVaults)) {
        $kvp = & $mapId 'kv' $kv.id $kv.name
        $kvsOut.Add([pscustomobject]@{ id = $kvp; name = $kvp; subscriptionId = & $mapId 'sub' $kv.subscriptionId; publicNetworkAccess = $kv.publicNetworkAccess })
    }

    $lasOut = New-Object 'System.Collections.Generic.List[object]'
    foreach ($la in @($Model.logAnalytics)) {
        $lap = & $mapId 'la' $la.id $la.name
        $lasOut.Add([pscustomobject]@{ id = $lap; name = $lap; subscriptionId = & $mapId 'sub' $la.subscriptionId; sku = $la.sku })
    }

    return [pscustomobject]@{
        schema                  = $Model.schema
        mode                    = 'Redacted'
        pseudonymKeySource      = $KeySource
        hasManagementGroupChain = $Model.hasManagementGroupChain
        coverage                = $Model.coverage
        planeMarkers            = $Model.planeMarkers
        subscriptions           = $subsOut.ToArray()
        resourceGroups          = $rgsOut.ToArray()
        vnets                   = $vnetsOut.ToArray()
        peerings                = $peeringsOut.ToArray()
        gateways                = $gwsOut.ToArray()
        firewalls               = $fwsOut.ToArray()
        connections             = $connsOut.ToArray()
        localNetworkGateways    = $lgwsOut.ToArray()
        expressRouteCircuits    = $ersOut.ToArray()
        virtualWans             = $vwansOut.ToArray()
        virtualHubs             = $vhubsOut.ToArray()
        vpnSites                = $vpnSitesOut.ToArray()
        privateEndpoints        = $pesOut.ToArray()
        privateDnsZones         = $pdnsZonesOut.ToArray()
        privateDnsLinks         = $pdnsLinksOut.ToArray()
        vms                     = $vmsOut.ToArray()
        hostPools               = $hpsOut.ToArray()
        appGroups               = $agsOut.ToArray()
        workspaces              = $wssOut.ToArray()
        scalingPlans            = $spsOut.ToArray()
        storageAccounts         = $stsOut.ToArray()
        anfVolumes              = $anfOut.ToArray()
        keyVaults               = $kvsOut.ToArray()
        logAnalytics            = $lasOut.ToArray()
        sourceNames             = $Model.sourceNames
    }
}

#endregion Redaction Projection

#region Multi-View Layout Engine

function New-AvdDiagramViewGraph {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param(
        [Parameter(Mandatory = $true)][object]$Model,
        [Parameter(Mandatory = $true)][ValidateSet('avd-logical', 'network-topology', 'estate-hierarchy')][string]$ViewId
    )
    $nodes = New-Object 'System.Collections.Generic.List[object]'
    $edges = New-Object 'System.Collections.Generic.List[object]'
    $groups = New-Object 'System.Collections.Generic.List[object]'
    $overflow = [ordered]@{}
    $layoutState = @{ truncated = $false }
    $nodeLookup = @{}

    $addNode = {
        param([string]$Id, [string]$Label, [string]$SubLabel, [string]$Kind, [string]$Icon, [int]$Col, [string]$GroupId = '', [string]$StyleKey = '')
        if ($nodeLookup.ContainsKey($Id)) { return }
        if ($nodes.Count -ge $script:MaxNodesPerView) {
            $layoutState.truncated = $true
            return
        }
        $n = [pscustomobject]@{
            id       = $Id
            label    = $Label
            subLabel = $SubLabel
            kind     = $Kind
            icon     = $Icon
            col      = $Col
            groupId  = $GroupId
            styleKey = if ($StyleKey) { $StyleKey } else { $Icon }
            x        = 0
            y        = 0
            w        = 210
            h        = 54
        }
        $nodeLookup[$Id] = $n
        $nodes.Add($n)
    }
    $addEdge = {
        param([string]$SourceId, [string]$TargetId, [string]$Label = '', [string]$Style = 'normal')
        if (-not $SourceId -or -not $TargetId) { return }
        if (-not $nodeLookup.ContainsKey($SourceId) -or -not $nodeLookup.ContainsKey($TargetId)) { return }
        if ($edges.Count -ge $script:MaxEdgesPerView) {
            $layoutState.truncated = $true
            return
        }
        $edges.Add([pscustomobject]@{
            source = $SourceId
            target = $TargetId
            label  = $Label
            style  = $Style
        })
    }

    if ($ViewId -eq 'avd-logical') {
        $title = 'AVD Logical and Data-Plane Flow'
        $laneTitles = @('1. Access & Identity', '2. AVD Control Plane', '3. Session Host Compute', '4. Data, Security & Ops')
        $hasData = (@($Model.workspaces).Count + @($Model.appGroups).Count + @($Model.hostPools).Count + @($Model.storageAccounts).Count + @($Model.anfVolumes).Count + @($Model.keyVaults).Count + @($Model.logAnalytics).Count) -gt 0

        if (-not $hasData) {
            & $addNode 'empty_avd' 'No AVD resources discovered in collected scope' 'Collect AVD Host Pools, Workspaces, or Storage to populate' 'empty' 'hostpool' 1 '' 'empty_card'
        } else {
            # Column 0: Identity / Access
            $caCount = [int](Get-AvdAsBuiltProp $Model 'planeMarkers.entra.caPolicyCount' 0)
            $inCount = [int](Get-AvdAsBuiltProp $Model 'planeMarkers.intune.policyCount' 0)
            $idSub = if ($caCount -gt 0 -or $inCount -gt 0) { "CA=$caCount, Intune=$inCount" } else { 'Entra ID / RDP Access' }
            & $addNode 'acc_entra' 'Users and Entra ID' $idSub 'identity' 'identity' 0 '' 'identity'

            # Column 1: Workspaces & AppGroups
            $allWs = @($Model.workspaces)
            $wsKeep = @($allWs | Select-Object -First $script:MaxWorkspacesPerView)
            $wsOverflow = $allWs.Count - $wsKeep.Count
            $wsNodeIdMap = @{}
            foreach ($ws in $wsKeep) {
                $nid = "ws_$($wsNodeIdMap.Count)"
                $wsNodeIdMap[$ws.id] = $nid
                $pna = if ($ws.publicNetworkAccess) { "PNA: $($ws.publicNetworkAccess)" } else { 'Workspace' }
                & $addNode $nid $ws.name $pna 'avd' 'workspace' 1 '' 'workspace'
                & $addEdge 'acc_entra' $nid 'Auth' 'normal'
            }
            if ($wsOverflow -gt 0) {
                $layoutState.truncated = $true
                $overflow['workspaces'] = $wsOverflow
                & $addNode 'ws_overflow' "+$wsOverflow more workspaces" 'See Topology Matrix & diagram-report.json' 'overflow' 'workspace' 1 '' 'overflow_card'
                & $addEdge 'acc_entra' 'ws_overflow' 'Auth' 'normal'
            }

            $allAg = @($Model.appGroups)
            $agKeep = @($allAg | Select-Object -First $script:MaxAppGroupsPerView)
            $agOverflow = $allAg.Count - $agKeep.Count
            $agNodeIdMap = @{}
            foreach ($ag in $agKeep) {
                $nid = "ag_$($agNodeIdMap.Count)"
                $agNodeIdMap[$ag.id] = $nid
                & $addNode $nid $ag.name $ag.applicationGroupType 'avd' 'appgroup' 1 '' 'appgroup'
            }
            if ($agOverflow -gt 0) {
                $layoutState.truncated = $true
                $overflow['appGroups'] = $agOverflow
                & $addNode 'ag_overflow' "+$agOverflow more app groups" 'See Topology Matrix & diagram-report.json' 'overflow' 'appgroup' 1 '' 'overflow_card'
            }

            foreach ($ws in $wsKeep) {
                $wNid = $wsNodeIdMap[$ws.id]
                foreach ($agRef in @($ws.appGroupRefs)) {
                    if ($agNodeIdMap.ContainsKey($agRef)) {
                        & $addEdge $wNid $agNodeIdMap[$agRef] '' 'normal'
                    } elseif ($agOverflow -gt 0) {
                        & $addEdge $wNid 'ag_overflow' '' 'normal'
                    }
                }
            }

            # Column 2: Host Pools + Scaling Plans + Session Host Compute summary
            $allHp = @($Model.hostPools)
            $hpKeep = @($allHp | Select-Object -First $script:MaxHostPoolsPerView)
            $hpOverflow = $allHp.Count - $hpKeep.Count
            $hpNodeIdMap = @{}
            foreach ($hp in $hpKeep) {
                $nid = "hp_$($hpNodeIdMap.Count)"
                $hpNodeIdMap[$hp.id] = $nid
                $joinBadge = if (@($hp.joinTypes).Count -gt 0) { ($hp.joinTypes -join '/') } else { 'Unknown' }
                $shText = "$($hp.availableCount)/$($hp.sessionHostCount) hosts ($joinBadge)"
                $meta = "$($hp.hostPoolType) | $shText"
                & $addNode $nid $hp.name $meta 'avd' 'hostpool' 2 '' 'hostpool'
            }
            if ($hpOverflow -gt 0) {
                $layoutState.truncated = $true
                $overflow['hostPools'] = $hpOverflow
                & $addNode 'hp_overflow' "+$hpOverflow more host pools" 'See Topology Matrix & diagram-report.json' 'overflow' 'hostpool' 2 '' 'overflow_card'
            }

            foreach ($ag in $agKeep) {
                $aNid = $agNodeIdMap[$ag.id]
                if ($ag.hostPoolId -and $hpNodeIdMap.ContainsKey($ag.hostPoolId)) {
                    & $addEdge $aNid $hpNodeIdMap[$ag.hostPoolId] '' 'normal'
                } elseif ($ag.hostPoolId -and $hpOverflow -gt 0) {
                    & $addEdge $aNid 'hp_overflow' '' 'normal'
                }
            }

            $spIdx = 0
            foreach ($sp in @($Model.scalingPlans | Select-Object -First 8)) {
                $nid = "sp_$spIdx"; $spIdx++
                $tz = if ($sp.timeZone) { "TZ: $($sp.timeZone)" } else { 'Scaling Plan' }
                & $addNode $nid $sp.name $tz 'avd' 'scalingplan' 2 '' 'scalingplan'
                foreach ($href in @($sp.hostPoolRefs)) {
                    if ($hpNodeIdMap.ContainsKey($href)) {
                        & $addEdge $nid $hpNodeIdMap[$href] 'Scales' 'normal'
                    }
                }
            }

            # Column 3: Storage, Private Endpoints, Key Vault, Log Analytics
            $dataNodeIds = New-Object 'System.Collections.Generic.List[string]'
            $stIdx = 0
            foreach ($st in @($Model.storageAccounts | Select-Object -First 12)) {
                $nid = "st_$stIdx"; $stIdx++
                $lbl = if ($st.sku) { "$($st.sku) | $($st.identityAuth)" } else { 'Storage Account' }
                & $addNode $nid $st.name $lbl 'resource' 'storage' 3 '' 'storage'
                $dataNodeIds.Add($nid)
            }
            $anfIdx = 0
            foreach ($av in @($Model.anfVolumes | Select-Object -First 6)) {
                $nid = "anf_$anfIdx"; $anfIdx++
                & $addNode $nid $av.name "ANF $($av.serviceLevel)" 'resource' 'storage' 3 '' 'storage'
                $dataNodeIds.Add($nid)
            }
            $peIdx = 0
            foreach ($pe in @($Model.privateEndpoints | Select-Object -First 8)) {
                $nid = "pe_l_$peIdx"; $peIdx++
                $grp = if (@($pe.groupIds).Count -gt 0) { $pe.groupIds -join ',' } else { 'PrivateLink' }
                & $addNode $nid $pe.name "PE ($grp)" 'resource' 'pe' 3 '' 'pe'
                $dataNodeIds.Add($nid)
            }
            $kvIdx = 0
            foreach ($kv in @($Model.keyVaults | Select-Object -First 6)) {
                $nid = "kv_$kvIdx"; $kvIdx++
                & $addNode $nid $kv.name 'Key Vault' 'resource' 'keyvault' 3 '' 'keyvault'
                $dataNodeIds.Add($nid)
            }
            $laIdx = 0
            foreach ($la in @($Model.logAnalytics | Select-Object -First 6)) {
                $nid = "la_$laIdx"; $laIdx++
                & $addNode $nid $la.name 'Log Analytics' 'resource' 'loganalytics' 3 '' 'loganalytics'
                $dataNodeIds.Add($nid)
            }

            if ($hpKeep.Count -gt 0 -and $dataNodeIds.Count -gt 0) {
                $firstHpNid = $hpNodeIdMap[$hpKeep[0].id]
                foreach ($dn in $dataNodeIds) {
                    & $addEdge $firstHpNid $dn '' 'normal'
                }
            }
        }
    }
    elseif ($ViewId -eq 'network-topology') {
        $title = 'Hub-Spoke and On-Premises Network Topology'
        $laneTitles = @('1. On-Premises & Hybrid', '2. Connectivity Hubs', '3. Spoke VNets & Subnets')
        $hasData = (@($Model.vnets).Count + @($Model.virtualHubs).Count + @($Model.localNetworkGateways).Count + @($Model.expressRouteCircuits).Count) -gt 0

        if (-not $hasData) {
            & $addNode 'empty_net' 'No Virtual Networks discovered in collected scope' 'Collect VNets, Gateways, or Virtual Hubs to populate' 'empty' 'spoke' 1 '' 'empty_card'
        } else {
            # Column 0: On-Premises / Hybrid
            $extNodeById = @{}
            $lgwIdx = 0
            foreach ($lgw in @($Model.localNetworkGateways | Select-Object -First 8)) {
                $nid = "lgw_$lgwIdx"; $lgwIdx++
                $subLbl = if (@($lgw.addressPrefixes).Count -gt 0) { ($lgw.addressPrefixes -join ', ') } else { 'Local Network Gateway' }
                & $addNode $nid $lgw.name $subLbl 'resource' 'gateway' 0 '' 'gateway'
                $extNodeById[$lgw.id] = $nid
            }
            $erIdx = 0
            foreach ($er in @($Model.expressRouteCircuits | Select-Object -First 8)) {
                $nid = "er_$erIdx"; $erIdx++
                $subLbl = if ($er.peeringLocation) { "$($er.peeringLocation) ($($er.bandwidthMbps) Mbps)" } else { 'ExpressRoute' }
                & $addNode $nid $er.name $subLbl 'resource' 'er' 0 '' 'er'
                $extNodeById[$er.id] = $nid
            }
            $vsIdx = 0
            foreach ($vs in @($Model.vpnSites | Select-Object -First 6)) {
                $nid = "vs_$vsIdx"; $vsIdx++
                & $addNode $nid $vs.name 'VPN Site' 'resource' 'gateway' 0 '' 'gateway'
                $extNodeById[$vs.id] = $nid
            }

            # Prioritize VNets: Hubs first, then AVD-hosting Spokes, then descending resourceCount, tie-break OrdinalIgnoreCase
            $avdVnetSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($hp in @($Model.hostPools)) {
                foreach ($vid in @($hp.vnetIds)) { [void]$avdVnetSet.Add($vid) }
            }
            $rankedVnets = @($Model.vnets | Sort-Object `
                @{ Expression = { if ($_.role -eq 'Hub') { 0 } elseif ($avdVnetSet.Contains($_.id)) { 1 } else { 2 } }; Ascending = $true }, `
                @{ Expression = { -[int]$_.resourceCount }; Ascending = $true }, `
                @{ Expression = { $_.name }; Ascending = $true })

            $keptVnets = @($rankedVnets | Select-Object -First $script:MaxVnetsPerView)
            $collapsedVnets = @($rankedVnets | Select-Object -Skip $script:MaxVnetsPerView)
            $keptVnetIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($kv in $keptVnets) { [void]$keptVnetIds.Add($kv.id) }

            # Map VNet -> node ID (and add subnet child nodes inside group)
            $vnetNodeIdMap = @{}
            $subnetToHostPoolNames = @{}
            foreach ($hp in @($Model.hostPools)) {
                foreach ($sbid in @($hp.subnetIds)) {
                    if (-not $subnetToHostPoolNames.ContainsKey($sbid)) { $subnetToHostPoolNames[$sbid] = New-Object 'System.Collections.Generic.List[string]' }
                    if (-not $subnetToHostPoolNames[$sbid].Contains($hp.name)) { $subnetToHostPoolNames[$sbid].Add($hp.name) }
                }
            }

            $vIdx = 0
            foreach ($vn in $keptVnets) {
                $col = if ($vn.role -eq 'Hub') { 1 } else { 2 }
                $vNid = "vnet_$vIdx"; $vIdx++
                $vnetNodeIdMap[$vn.id] = $vNid

                $maskStr = if (@($vn.prefixMasks).Count -gt 0) { ($vn.prefixMasks -join ', ') } else { 'No prefix' }
                $badges = New-Object 'System.Collections.Generic.List[string]'
                $badges.Add($vn.role)
                $badges.Add($maskStr)
                if ($vn.ddos) { $badges.Add('DDoS') }
                if ($vn.customDnsCount -gt 0) { $badges.Add("Custom DNS ($($vn.customDnsCount))") }

                $gId = "grp_$vNid"
                $gStyle = if ($vn.role -eq 'Hub') { 'hub_container' } else { 'spoke_container' }
                $groups.Add([pscustomobject]@{
                    id       = $gId
                    title    = "$($vn.name) [$($badges -join ' | ')]"
                    col      = $col
                    role     = $vn.role
                    styleKey = $gStyle
                })

                & $addNode $vNid $vn.name ($badges -join ' | ') ($vn.role.ToLowerInvariant()) ($vn.role.ToLowerInvariant()) $col $gId ($vn.role.ToLowerInvariant())

                # Prioritize Subnets: Gateway/Firewall/Bastion/AVD-SH/PE first, then alpha
                $rankedSubnets = @($vn.subnets | Sort-Object `
                    @{ Expression = {
                        if ($_.name -imatch '^(GatewaySubnet|AzureFirewallSubnet|AzureFirewallManagementSubnet|AzureBastionSubnet|RouteServerSubnet)$') { 0 }
                        elseif ($subnetToHostPoolNames.ContainsKey($_.id)) { 1 }
                        elseif ($_.hasPe) { 2 }
                        else { 3 }
                    }; Ascending = $true }, `
                    @{ Expression = { $_.name }; Ascending = $true })

                $keptSubs = @($rankedSubnets | Select-Object -First $script:MaxSubnetsPerVnet)
                $subOverflow = $rankedSubnets.Count - $keptSubs.Count
                $sIdx = 0
                foreach ($sb in $keptSubs) {
                    $sNid = "${vNid}_sn_$sIdx"; $sIdx++
                    $sbTags = New-Object 'System.Collections.Generic.List[string]'
                    if ($sb.prefixMask) { $sbTags.Add($sb.prefixMask) }
                    if ($sb.hasNsg) { $sbTags.Add('[NSG]') }
                    if ($sb.hasUdrToFw) { $sbTags.Add('[UDR->FW]') }
                    elseif ($sb.hasRt) { $sbTags.Add('[UDR]') }
                    if ($sb.hasNat) { $sbTags.Add('[NAT]') }
                    if ($sb.hasPe) { $sbTags.Add('[PE]') }
                    foreach ($del in @($sb.delegations)) { $sbTags.Add("[$del]") }
                    if ($subnetToHostPoolNames.ContainsKey($sb.id)) {
                        $sbTags.Add("AVD: $(($subnetToHostPoolNames[$sb.id] -join ','))")
                    }
                    & $addNode $sNid $sb.name ($sbTags -join ' ') 'subnet' 'subnet' $col $gId 'subnet'
                }
                if ($subOverflow -gt 0) {
                    $layoutState.truncated = $true
                    $overflow["subnets:$($vn.name)"] = $subOverflow
                    & $addNode "${vNid}_sn_more" "+$subOverflow more subnets" 'See Topology Matrix' 'overflow' 'subnet' $col $gId 'overflow_card'
                }
            }

            # vWAN Hubs in column 1
            $vhIdx = 0
            $vhNodeById = @{}
            foreach ($vh in @($Model.virtualHubs | Select-Object -First 6)) {
                $nid = "vhub_$vhIdx"; $vhIdx++
                $vhNodeById[$vh.id] = $nid
                $subLbl = if ($vh.addressPrefix) { "vWAN Hub ($($vh.addressPrefix))" } else { 'vWAN Hub' }
                & $addNode $nid $vh.name $subLbl 'hub' 'vwan' 1 '' 'vwan'
                foreach ($vcId in @($vh.vnetConnIds)) {
                    if ($vnetNodeIdMap.ContainsKey($vcId)) {
                        & $addEdge $nid $vnetNodeIdMap[$vcId] 'vWAN Conn' 'normal'
                    }
                }
            }

            # Overflow VNet card in Column 2 + worst-case collapsed edge redirection
            $vnetOverflowNodeId = ''
            if ($collapsedVnets.Count -gt 0) {
                $layoutState.truncated = $true
                $overflow['vnets'] = $collapsedVnets.Count
                $vnetOverflowNodeId = 'vnet_overflow'
                & $addNode $vnetOverflowNodeId "+$($collapsedVnets.Count) more VNets" 'See Topology Matrix & diagram-report.json' 'overflow' 'spoke' 2 '' 'overflow_card'
            }

            # Peering edges + RemoteNotCollected stub nodes + collapsed-edge worst-case rollup
            $remoteStubMap = @{}
            $collapsedEdgesBySource = @{} # srcNodeId -> @{ worstState; worstSev; count }
            foreach ($pr in @($Model.peerings)) {
                $srcIn = $vnetNodeIdMap.ContainsKey($pr.sourceVnetId)
                $dstIn = $vnetNodeIdMap.ContainsKey($pr.targetVnetId)

                $srcNid = if ($srcIn) { $vnetNodeIdMap[$pr.sourceVnetId] } elseif ($vnetOverflowNodeId) { $vnetOverflowNodeId } else { '' }
                $dstNid = ''
                if ($dstIn) {
                    $dstNid = $vnetNodeIdMap[$pr.targetVnetId]
                } elseif (-not $pr.remoteCollected) {
                    if (-not $remoteStubMap.ContainsKey($pr.targetVnetId)) {
                        $rnid = "rem_$($remoteStubMap.Count)"
                        $remoteStubMap[$pr.targetVnetId] = $rnid
                        & $addNode $rnid $pr.targetVnetName 'RemoteNotCollected' 'remote' 'spoke' 2 '' 'empty_card'
                    }
                    $dstNid = $remoteStubMap[$pr.targetVnetId]
                } elseif ($vnetOverflowNodeId) {
                    $dstNid = $vnetOverflowNodeId
                }

                if (-not $srcNid -or -not $dstNid) { continue }

                if ($srcNid -eq $vnetOverflowNodeId -or $dstNid -eq $vnetOverflowNodeId) {
                    $visibleEnd = if ($srcNid -eq $vnetOverflowNodeId) { $dstNid } else { $srcNid }
                    if ($visibleEnd -eq $vnetOverflowNodeId) { continue }
                    $sev = Get-PeeringWorstSeverity -State $pr.state
                    if (-not $collapsedEdgesBySource.ContainsKey($visibleEnd)) {
                        $collapsedEdgesBySource[$visibleEnd] = @{ worstState = $pr.state; worstSev = $sev; count = 1 }
                    } else {
                        $cur = $collapsedEdgesBySource[$visibleEnd]
                        $cur.count++
                        if ($sev -gt $cur.worstSev) {
                            $cur.worstSev = $sev
                            $cur.worstState = $pr.state
                        }
                    }
                } else {
                    $eStyle = if ($pr.state -in @('NonConnected', 'MissingReciprocal')) { 'broken' } elseif ($pr.state -eq 'RemoteNotCollected') { 'remote' } else { 'normal' }
                    $gwTransit = [bool](Get-AvdAsBuiltProp $pr 'gatewayTransit' $false)
                    $lbl = if ($pr.asymmetryNote) {
                        "$($pr.state) ($($pr.asymmetryNote))"
                    } elseif ($pr.state -eq 'Reciprocal' -and $gwTransit) {
                        'Peered (GW Transit)'
                    } elseif ($pr.state -eq 'Reciprocal') {
                        'Peered'
                    } else {
                        $pr.state
                    }
                    & $addEdge $srcNid $dstNid $lbl $eStyle
                }
            }
            foreach ($visKey in @($collapsedEdgesBySource.Keys | Sort-Object)) {
                $ce = $collapsedEdgesBySource[$visKey]
                $eStyle = if ($ce.worstState -in @('NonConnected', 'MissingReciprocal')) { 'broken' } elseif ($ce.worstState -eq 'RemoteNotCollected') { 'remote' } else { 'normal' }
                & $addEdge $visKey $vnetOverflowNodeId "$($ce.count)x ($($ce.worstState))" $eStyle
            }

            # Gateways & Connections -> Hub VNets
            $gwIdToVnetNode = @{}
            foreach ($gw in @($Model.gateways)) {
                foreach ($sbid in @($gw.subnetIds)) {
                    foreach ($vn in $keptVnets) {
                        if (@($vn.subnets | Where-Object { $_.id -eq $sbid }).Count -gt 0) {
                            $gwIdToVnetNode[$gw.id] = $vnetNodeIdMap[$vn.id]
                            break
                        }
                    }
                }
            }
            foreach ($conn in @($Model.connections)) {
                $hubNid = if ($conn.gw1Id -and $gwIdToVnetNode.ContainsKey($conn.gw1Id)) { $gwIdToVnetNode[$conn.gw1Id] } else { '' }
                $remoteNid = ''
                if ($conn.lgw2Id -and $extNodeById.ContainsKey($conn.lgw2Id)) { $remoteNid = $extNodeById[$conn.lgw2Id] }
                elseif ($conn.peerId -and $extNodeById.ContainsKey($conn.peerId)) { $remoteNid = $extNodeById[$conn.peerId] }
                elseif ($conn.gw2Id -and $gwIdToVnetNode.ContainsKey($conn.gw2Id)) { $remoteNid = $gwIdToVnetNode[$conn.gw2Id] }
                if ($hubNid -and $remoteNid) {
                    $cStyle = if ($conn.connectionStatus -and $conn.connectionStatus -ine 'Connected') { 'broken' } else { 'normal' }
                    $cLbl = if ($conn.connectionType) { "$($conn.connectionType) ($($conn.connectionStatus))" } else { $conn.connectionStatus }
                    & $addEdge $remoteNid $hubNid $cLbl $cStyle
                }
            }
        }
    }
    else {
        # estate-hierarchy
        $title = 'Estate Governance and Subscription Hierarchy'
        $laneTitles = @('1. Management Groups', '2. Subscriptions', '3. Resource Group Domains')
        $allSubs = @($Model.subscriptions)
        if ($allSubs.Count -eq 0) {
            & $addNode 'empty_est' 'No subscriptions discovered in collected scope' 'Collect subscription inventory to populate estate hierarchy' 'empty' 'sub' 1 '' 'empty_card'
        } else {
            $keptSubs = @($allSubs | Select-Object -First $script:MaxSubscriptionsPerView)
            $subOverflow = $allSubs.Count - $keptSubs.Count

            $anyChain = @($keptSubs | Where-Object { @($_.mgChain).Count -gt 0 }).Count -gt 0
            $mgNodes = @{}
            $seenMgEdges = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
            $unknownMgAdded = $false
            if (-not $anyChain) {
                & $addNode 'mg_collected' 'Collected Scope' 'No MG chain collected' 'mg' 'mg' 0 '' 'mg'
            }

            $sIdx = 0
            $subNidMap = @{}
            foreach ($sub in $keptSubs) {
                $sNid = "sub_$sIdx"; $sIdx++
                $subNidMap[$sub.subscriptionId] = $sNid
                $subMeta = if ($sub.status -ne 'Collected') { "Status: $($sub.status)" } else { "Locks=$($sub.lockCount) | Policies=$($sub.policyCount)" }
                & $addNode $sNid $sub.name $subMeta 'sub' 'sub' 1 '' 'sub'

                if (-not $anyChain) {
                    & $addEdge 'mg_collected' $sNid '' 'normal'
                } elseif (@($sub.mgChain).Count -eq 0) {
                    if (-not $unknownMgAdded) {
                        $unknownMgAdded = $true
                        & $addNode 'mg_unknown' 'Unknown / Uncollected MG' 'Missing chain evidence' 'mg' 'mg' 0 '' 'empty_card'
                    }
                    & $addEdge 'mg_unknown' $sNid 'Partial RBAC' 'remote'
                } else {
                    # Azure Resource Graph orders managementGroupAncestorsChain nearest-parent-first to root-last.
                    $orderedChain = @($sub.mgChain)
                    [Array]::Reverse($orderedChain)
                    $prevMgNid = ''
                    foreach ($mg in $orderedChain) {
                        if (-not $mgNodes.ContainsKey($mg.id)) {
                            $mNid = "mg_$($mgNodes.Count)"
                            $mgNodes[$mg.id] = $mNid
                            & $addNode $mNid $mg.displayName 'Management Group' 'mg' 'mg' 0 '' 'mg'
                        }
                        $curMgNid = $mgNodes[$mg.id]
                        if ($prevMgNid -and $prevMgNid -ne $curMgNid) {
                            $mgEdgeKey = "$prevMgNid->$curMgNid"
                            if ($seenMgEdges.Add($mgEdgeKey)) {
                                & $addEdge $prevMgNid $curMgNid '' 'normal'
                            }
                        }
                        $prevMgNid = $curMgNid
                    }
                    if ($prevMgNid) {
                        & $addEdge $prevMgNid $sNid '' 'normal'
                    }
                }
            }
            if ($subOverflow -gt 0) {
                $layoutState.truncated = $true
                $overflow['subscriptions'] = $subOverflow
                & $addNode 'sub_overflow' "+$subOverflow more subscriptions" 'See diagram-report.json' 'overflow' 'sub' 1 '' 'overflow_card'
            }

            # Resource groups per subscription (capped to stay under MaxNodesPerView)
            $rgIdx = 0
            $rgRemainingBudget = [Math]::Max(0, $script:MaxNodesPerView - $nodes.Count - 2)
            $allRgs = @($Model.resourceGroups)
            $keptRgs = @($allRgs | Select-Object -First ([Math]::Min(24, $rgRemainingBudget)))
            $rgOverflow = $allRgs.Count - $keptRgs.Count
            foreach ($rg in $keptRgs) {
                $rNid = "rg_$rgIdx"; $rgIdx++
                $cnts = $rg.counts
                $domSummary = "AVD=$($cnts.avd) Net=$($cnts.network) Comp=$($cnts.compute) Stor=$($cnts.storage) Ops=$($cnts.ops)"
                & $addNode $rNid $rg.name $domSummary 'rg' 'spoke' 2 '' 'subnet'
                if ($subNidMap.ContainsKey($rg.subscriptionId)) {
                    & $addEdge $subNidMap[$rg.subscriptionId] $rNid '' 'normal'
                }
            }
            if ($rgOverflow -gt 0) {
                $layoutState.truncated = $true
                $overflow['resourceGroups'] = $rgOverflow
                & $addNode 'rg_overflow' "+$rgOverflow more resource groups" 'See diagram-report.json' 'overflow' 'spoke' 2 '' 'overflow_card'
            }
        }
    }

    # Deterministic grid coordinates per column/group
    $colXStart = 36
    $nodeW = 244
    $groupW = $nodeW + 28
    $colGap = 156
    $colSpacing = $groupW + $colGap
    $headerH = 74
    $footerH = 76
    $maxCol = 0
    foreach ($n in $nodes) { if ($n.col -gt $maxCol) { $maxCol = $n.col } }

    $colMaxY = @{}
    for ($c = 0; $c -le $maxCol; $c++) { $colMaxY[$c] = $headerH + 24 }

    # Place grouped nodes inside their container boxes first
    $placedGroups = New-Object 'System.Collections.Generic.List[object]'
    foreach ($g in $groups) {
        $gNodes = @($nodes | Where-Object { $_.groupId -eq $g.id })
        if ($gNodes.Count -eq 0) { continue }
        $gx = $colXStart + ($g.col * $colSpacing)
        $gy = $colMaxY[$g.col]
        $gw = $groupW
        $curY = $gy + 34
        foreach ($gn in $gNodes) {
            $gn.x = $gx + 14
            $gn.y = $curY
            $gn.w = $nodeW
            $gn.h = 46
            $curY += 56
        }
        $gh = ($curY - $gy) + 10
        $placedGroups.Add([pscustomobject]@{
            id       = $g.id
            title    = $g.title
            col      = $g.col
            role     = $g.role
            styleKey = $g.styleKey
            x        = $gx
            y        = $gy
            w        = $gw
            h        = $gh
        })
        $colMaxY[$g.col] = $gy + $gh + 18
    }

    # Place ungrouped nodes
    foreach ($n in $nodes) {
        if (-not [string]::IsNullOrEmpty($n.groupId)) { continue }
        $nx = $colXStart + ($n.col * $colSpacing) + 14
        $ny = $colMaxY[$n.col]
        $n.x = $nx
        $n.y = $ny
        $n.w = if ($n.kind -in @('empty', 'overflow')) { 360 } else { $nodeW }
        $n.h = 54
        $colMaxY[$n.col] = $ny + 84
    }

    $maxY = $headerH + 140
    foreach ($c in $colMaxY.Keys) {
        if ($colMaxY[$c] -gt $maxY) { $maxY = $colMaxY[$c] }
    }
    $maxRight = $colXStart + ($maxCol * $colSpacing) + $groupW
    foreach ($n in $nodes) {
        if (($n.x + $n.w) -gt $maxRight) { $maxRight = $n.x + $n.w }
    }
    $canvasW = [Math]::Max(960, $maxRight + 36)
    $canvasH = [Math]::Max(360, $maxY + $footerH)

    return [pscustomobject]@{
        id             = $ViewId
        title          = $title
        laneTitles     = $laneTitles
        colSpacing     = [int]$colSpacing
        width          = [int]$canvasW
        height         = [int]$canvasH
        mode           = $Model.mode
        keySource      = $Model.pseudonymKeySource
        nodes          = $nodes.ToArray()
        edges          = $edges.ToArray()
        groups         = $placedGroups.ToArray()
        truncated      = [bool]$layoutState.truncated
        overflowCounts = $overflow
        coverage       = $Model.coverage
    }
}

#endregion Multi-View Layout Engine

#region Renderers (SVG, Draw.io, Mermaid)

function ConvertTo-AvdDiagramSvg {
    <#
    .SYNOPSIS
        Renders one topology view into a strict, zero-JS static SVG document using XmlWriter
        with UTF-8 (no BOM), LF line endings, avd-ops design tokens, and MIT-native inline glyphs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$View,
        [string]$RepoRoot = $script:RepoRoot,
        [switch]$Deterministic
    )
    $tokens = Get-DiagramCssTokenMap -RepoRootPath $RepoRoot
    $disclaimer = Get-AvdcsDisclaimer -Root $RepoRoot -ProfileName 'readonly'
    $ts = if ($Deterministic) { $script:FixedUtc } else { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
    $modeLabel = if ($View.mode -eq 'Redacted') { 'REDACTED (C11)' } else { "PRIVATE $([char]0x2014) UNREDACTED" }
    $modeBg = if ($View.mode -eq 'Redacted') { $tokens['accent-soft'] } else { $tokens['bad-soft'] }
    $modeFg = if ($View.mode -eq 'Redacted') { $tokens['accent'] } else { $tokens['bad'] }
    $fontStack = 'Segoe UI, Arial, Helvetica, sans-serif'

    $ms = New-Object System.IO.MemoryStream
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.Indent = $true
    $settings.IndentChars = '  '
    $settings.NewLineChars = "`n"
    $settings.OmitXmlDeclaration = $false

    $nodeById = @{}
    foreach ($n in @($View.nodes)) { $nodeById[$n.id] = $n }

    $xw = [System.Xml.XmlWriter]::Create($ms, $settings)
    try {
        $xw.WriteStartDocument()
        $xw.WriteStartElement('svg', 'http://www.w3.org/2000/svg')
        $xw.WriteAttributeString('width', "$($View.width)")
        $xw.WriteAttributeString('height', "$($View.height)")
        $xw.WriteAttributeString('viewBox', "0 0 $($View.width) $($View.height)")
        $xw.WriteAttributeString('role', 'img')
        $xw.WriteAttributeString('aria-label', (ConvertTo-XmlSafeText "$($View.title) ($modeLabel)"))

        $xw.WriteElementString('title', (ConvertTo-XmlSafeText "$($View.title)"))
        $xw.WriteElementString('desc', (ConvertTo-XmlSafeText "Offline avd-current-state diagram ($modeLabel) generated $ts"))

        # Marker defs (local fragment #arrow-* only)
        $xw.WriteStartElement('defs')
        foreach ($mk in @(
            @{ id = 'arrow-normal'; color = $tokens['muted'] },
            @{ id = 'arrow-broken'; color = $tokens['bad'] },
            @{ id = 'arrow-remote'; color = $tokens['line-strong'] }
        )) {
            $xw.WriteStartElement('marker')
            $xw.WriteAttributeString('id', $mk.id)
            $xw.WriteAttributeString('markerWidth', '8')
            $xw.WriteAttributeString('markerHeight', '8')
            $xw.WriteAttributeString('refX', '7')
            $xw.WriteAttributeString('refY', '4')
            $xw.WriteAttributeString('orient', 'auto')
            $xw.WriteStartElement('path')
            $xw.WriteAttributeString('d', 'M 0 1 L 7 4 L 0 7 z')
            $xw.WriteAttributeString('fill', $mk.color)
            $xw.WriteEndElement()
            $xw.WriteEndElement()
        }
        $xw.WriteEndElement() # defs

        # Canvas background
        $xw.WriteStartElement('rect')
        $xw.WriteAttributeString('x', '0')
        $xw.WriteAttributeString('y', '0')
        $xw.WriteAttributeString('width', "$($View.width)")
        $xw.WriteAttributeString('height', "$($View.height)")
        $xw.WriteAttributeString('fill', $tokens['bg'])
        $xw.WriteEndElement()

        # Header bar
        $xw.WriteStartElement('rect')
        $xw.WriteAttributeString('x', '0')
        $xw.WriteAttributeString('y', '0')
        $xw.WriteAttributeString('width', "$($View.width)")
        $xw.WriteAttributeString('height', '60')
        $xw.WriteAttributeString('fill', $tokens['surface'])
        $xw.WriteEndElement()

        $xw.WriteStartElement('line')
        $xw.WriteAttributeString('x1', '0')
        $xw.WriteAttributeString('y1', '60')
        $xw.WriteAttributeString('x2', "$($View.width)")
        $xw.WriteAttributeString('y2', '60')
        $xw.WriteAttributeString('stroke', $tokens['line'])
        $xw.WriteAttributeString('stroke-width', '1')
        $xw.WriteEndElement()

        $xw.WriteStartElement('text')
        $xw.WriteAttributeString('x', '24')
        $xw.WriteAttributeString('y', '28')
        $xw.WriteAttributeString('font-family', $fontStack)
        $xw.WriteAttributeString('font-size', '16')
        $xw.WriteAttributeString('font-weight', '700')
        $xw.WriteAttributeString('fill', $tokens['fg'])
        $xw.WriteString((ConvertTo-XmlSafeText $View.title))
        $xw.WriteEndElement()

        $scopeMeta = "Nodes: $(@($View.nodes).Count) | Edges: $(@($View.edges).Count)"
        if ($View.mode -eq 'Redacted' -and $View.keySource -eq 'ephemeral') {
            $scopeMeta += ' | Ephemeral pseudonyms (pass -KeyPath to match C11 facts.json)'
        }
        $xw.WriteStartElement('text')
        $xw.WriteAttributeString('x', '24')
        $xw.WriteAttributeString('y', '47')
        $xw.WriteAttributeString('font-family', $fontStack)
        $xw.WriteAttributeString('font-size', '11')
        $xw.WriteAttributeString('fill', $tokens['muted'])
        $xw.WriteString((ConvertTo-XmlSafeText $scopeMeta))
        $xw.WriteEndElement()

        # Mode pill
        $pillW = if ($View.mode -eq 'Redacted') { 132 } else { 174 }
        $pillX = $View.width - $pillW - 20
        $xw.WriteStartElement('rect')
        $xw.WriteAttributeString('x', "$pillX")
        $xw.WriteAttributeString('y', '16')
        $xw.WriteAttributeString('width', "$pillW")
        $xw.WriteAttributeString('height', '26')
        $xw.WriteAttributeString('rx', '13')
        $xw.WriteAttributeString('fill', $modeBg)
        $xw.WriteAttributeString('stroke', $modeFg)
        $xw.WriteAttributeString('stroke-width', '1')
        $xw.WriteEndElement()

        $xw.WriteStartElement('text')
        $xw.WriteAttributeString('x', "$([int]($pillX + ($pillW / 2)))")
        $xw.WriteAttributeString('y', '33')
        $xw.WriteAttributeString('font-family', $fontStack)
        $xw.WriteAttributeString('font-size', '11')
        $xw.WriteAttributeString('font-weight', '700')
        $xw.WriteAttributeString('text-anchor', 'middle')
        $xw.WriteAttributeString('fill', $modeFg)
        $xw.WriteString((ConvertTo-XmlSafeText $modeLabel))
        $xw.WriteEndElement()

        # Swimlane column titles
        $colStep = if ($null -ne $View.PSObject.Properties['colSpacing'] -and [int]$View.colSpacing -gt 0) { [int]$View.colSpacing } else { 428 }
        for ($c = 0; $c -lt @($View.laneTitles).Count; $c++) {
            $lx = 36 + ($c * $colStep)
            $xw.WriteStartElement('text')
            $xw.WriteAttributeString('x', "$lx")
            $xw.WriteAttributeString('y', '84')
            $xw.WriteAttributeString('font-family', $fontStack)
            $xw.WriteAttributeString('font-size', '12')
            $xw.WriteAttributeString('font-weight', '700')
            $xw.WriteAttributeString('fill', $tokens['muted'])
            $xw.WriteString((ConvertTo-XmlSafeText $View.laneTitles[$c]))
            $xw.WriteEndElement()
        }

        # Container groups (Hub / Spoke VNets)
        foreach ($g in @($View.groups)) {
            $gFill = if ($g.role -eq 'Hub') { $tokens['accent-soft'] } else { $tokens['surface'] }
            $gStroke = if ($g.role -eq 'Hub') { $tokens['accent'] } else { $tokens['line-strong'] }
            $xw.WriteStartElement('rect')
            $xw.WriteAttributeString('x', "$($g.x)")
            $xw.WriteAttributeString('y', "$($g.y)")
            $xw.WriteAttributeString('width', "$($g.w)")
            $xw.WriteAttributeString('height', "$($g.h)")
            $xw.WriteAttributeString('rx', '8')
            $xw.WriteAttributeString('fill', $gFill)
            $xw.WriteAttributeString('stroke', $gStroke)
            $xw.WriteAttributeString('stroke-width', '1.5')
            $xw.WriteEndElement()

            $gTitle = $g.title
            if ($gTitle.Length -gt 42) { $gTitle = $gTitle.Substring(0, 39) + '...' }
            $xw.WriteStartElement('text')
            $xw.WriteAttributeString('x', "$($g.x + 10)")
            $xw.WriteAttributeString('y', "$($g.y + 20)")
            $xw.WriteAttributeString('font-family', $fontStack)
            $xw.WriteAttributeString('font-size', '11')
            $xw.WriteAttributeString('font-weight', '700')
            $xw.WriteAttributeString('fill', $tokens['fg'])
            $xw.WriteString((ConvertTo-XmlSafeText $gTitle))
            $xw.WriteEndElement()
        }

        # Nodes (rendered beneath edge lines and pill labels so labels are never occluded)
        foreach ($n in @($View.nodes)) {
            $nFill = $tokens['surface']
            $nStroke = $tokens['line-strong']
            $nStrokeDash = ''
            $iconStroke = $tokens['accent']
            if ($n.kind -eq 'hub') { $nFill = $tokens['accent-soft']; $nStroke = $tokens['accent'] }
            elseif ($n.kind -eq 'avd') { $nFill = $tokens['s-design-bg']; $nStroke = $tokens['s-design-fg']; $iconStroke = $tokens['s-design-fg'] }
            elseif ($n.kind -eq 'overflow') { $nFill = $tokens['caution-soft']; $nStroke = $tokens['caution']; $nStrokeDash = '4 3'; $iconStroke = $tokens['caution'] }
            elseif ($n.kind -eq 'remote' -or $n.kind -eq 'empty') { $nFill = $tokens['sunken']; $nStroke = $tokens['line-strong']; $nStrokeDash = '4 3' }

            $xw.WriteStartElement('g')
            $xw.WriteAttributeString('transform', "translate($($n.x),$($n.y))")

            $xw.WriteStartElement('rect')
            $xw.WriteAttributeString('x', '0')
            $xw.WriteAttributeString('y', '0')
            $xw.WriteAttributeString('width', "$($n.w)")
            $xw.WriteAttributeString('height', "$($n.h)")
            $xw.WriteAttributeString('rx', '6')
            $xw.WriteAttributeString('fill', $nFill)
            $xw.WriteAttributeString('stroke', $nStroke)
            $xw.WriteAttributeString('stroke-width', '1.2')
            if ($nStrokeDash) { $xw.WriteAttributeString('stroke-dasharray', $nStrokeDash) }
            $xw.WriteEndElement()

            # Inline MIT-native 16x16 glyph
            if ($script:SvgGlyphs.ContainsKey($n.icon)) {
                $glyphXml = $script:SvgGlyphs[$n.icon].Replace('STROKE', $iconStroke)
                $xw.WriteStartElement('g')
                $xw.WriteAttributeString('transform', 'translate(8,14)')
                $xw.WriteRaw($glyphXml)
                $xw.WriteEndElement()
            }

            $lbl = $n.label
            $maxLblLen = if ($n.kind -in @('empty', 'overflow')) { 52 } else { 29 }
            if ($lbl.Length -gt $maxLblLen) { $lbl = $lbl.Substring(0, $maxLblLen - 3) + '...' }
            $xw.WriteStartElement('text')
            $xw.WriteAttributeString('x', '30')
            $xw.WriteAttributeString('y', '21')
            $xw.WriteAttributeString('font-family', $fontStack)
            $xw.WriteAttributeString('font-size', '12')
            $xw.WriteAttributeString('font-weight', '600')
            $xw.WriteAttributeString('fill', $tokens['fg'])
            $xw.WriteString((ConvertTo-XmlSafeText $lbl))
            $xw.WriteEndElement()

            if ($n.subLabel) {
                $sLbl = $n.subLabel
                $maxSubLen = if ($n.kind -in @('empty', 'overflow')) { 56 } else { 34 }
                if ($sLbl.Length -gt $maxSubLen) { $sLbl = $sLbl.Substring(0, $maxSubLen - 3) + '...' }
                $xw.WriteStartElement('text')
                $xw.WriteAttributeString('x', '30')
                $xw.WriteAttributeString('y', '37')
                $xw.WriteAttributeString('font-family', $fontStack)
                $xw.WriteAttributeString('font-size', '11')
                $xw.WriteAttributeString('fill', $tokens['muted'])
                $xw.WriteString((ConvertTo-XmlSafeText $sLbl))
                $xw.WriteEndElement()
            }
            $xw.WriteEndElement() # g node
        }

        # Edge lines/paths (collect pill labels for dedicated top layer)
        $edgePills = New-Object 'System.Collections.Generic.List[object]'
        $placedPills = New-Object 'System.Collections.Generic.List[object]'
        foreach ($e in @($View.edges)) {
            if (-not $nodeById.ContainsKey($e.source) -or -not $nodeById.ContainsKey($e.target)) { continue }
            $sNode = $nodeById[$e.source]
            $tNode = $nodeById[$e.target]
            $eColor = if ($e.style -eq 'broken') { $tokens['bad'] } elseif ($e.style -eq 'remote') { $tokens['muted'] } else { $tokens['muted'] }
            $eDash = if ($e.style -eq 'broken') { '5 3' } elseif ($e.style -eq 'remote') { '2 3' } else { '' }
            $eMarker = if ($e.style -eq 'broken') { 'url(#arrow-broken)' } elseif ($e.style -eq 'remote') { 'url(#arrow-remote)' } else { 'url(#arrow-normal)' }

            $labelX = 0
            $labelY = 0
            if ($sNode.col -eq $tNode.col) {
                $minY = [Math]::Min($sNode.y, $tNode.y)
                $maxSpanY = [Math]::Max($sNode.y, $tNode.y)
                $hasIntermediate = $false
                foreach ($other in @($View.nodes)) {
                    if ($other.id -eq $sNode.id -or $other.id -eq $tNode.id) { continue }
                    if ($other.col -eq $sNode.col -and $other.y -gt $minY -and $other.y -lt $maxSpanY) {
                        $hasIntermediate = $true
                        break
                    }
                }
                if ($hasIntermediate) {
                    $sx = $sNode.x + $sNode.w
                    $sy = $sNode.y + [int]($sNode.h / 2)
                    $tx = $tNode.x + $tNode.w
                    $ty = $tNode.y + [int]($tNode.h / 2)
                    $gx = [Math]::Max($sx, $tx) + 20
                    $xw.WriteStartElement('path')
                    $xw.WriteAttributeString('d', "M $sx $sy L $gx $sy L $gx $ty L $tx $ty")
                    $xw.WriteAttributeString('fill', 'none')
                    $xw.WriteAttributeString('stroke', $eColor)
                    $xw.WriteAttributeString('stroke-width', '1.5')
                    if ($eDash) { $xw.WriteAttributeString('stroke-dasharray', $eDash) }
                    $xw.WriteAttributeString('marker-end', $eMarker)
                    $xw.WriteEndElement()
                    $labelX = $gx
                    $labelY = [int](($sy + $ty) / 2)
                } else {
                    $x1 = $sNode.x + [int]($sNode.w / 2)
                    $x2 = $tNode.x + [int]($tNode.w / 2)
                    if ($sNode.y -lt $tNode.y) {
                        $y1 = $sNode.y + $sNode.h
                        $y2 = $tNode.y
                    } else {
                        $y1 = $sNode.y
                        $y2 = $tNode.y + $tNode.h
                    }
                    $xw.WriteStartElement('line')
                    $xw.WriteAttributeString('x1', "$x1")
                    $xw.WriteAttributeString('y1', "$y1")
                    $xw.WriteAttributeString('x2', "$x2")
                    $xw.WriteAttributeString('y2', "$y2")
                    $xw.WriteAttributeString('stroke', $eColor)
                    $xw.WriteAttributeString('stroke-width', '1.5')
                    if ($eDash) { $xw.WriteAttributeString('stroke-dasharray', $eDash) }
                    $xw.WriteAttributeString('marker-end', $eMarker)
                    $xw.WriteEndElement()
                    $labelX = $x1
                    $labelY = [int](($y1 + $y2) / 2)
                }
            } else {
                $x1 = $sNode.x + $sNode.w
                $y1 = $sNode.y + [int]($sNode.h / 2)
                $x2 = $tNode.x
                $y2 = $tNode.y + [int]($tNode.h / 2)
                if ($sNode.col -gt $tNode.col) {
                    $x1 = $sNode.x
                    $x2 = $tNode.x + $tNode.w
                }
                $xw.WriteStartElement('line')
                $xw.WriteAttributeString('x1', "$x1")
                $xw.WriteAttributeString('y1', "$y1")
                $xw.WriteAttributeString('x2', "$x2")
                $xw.WriteAttributeString('y2', "$y2")
                $xw.WriteAttributeString('stroke', $eColor)
                $xw.WriteAttributeString('stroke-width', '1.5')
                if ($eDash) { $xw.WriteAttributeString('stroke-dasharray', $eDash) }
                $xw.WriteAttributeString('marker-end', $eMarker)
                $xw.WriteEndElement()
                $labelX = [int](($x1 + $x2) / 2)
                $labelY = [int](($y1 + $y2) / 2)
            }

            if ($e.label) {
                $eLbl = $e.label
                if ($eLbl.Length -gt 34) { $eLbl = $eLbl.Substring(0, 31) + '...' }
                $lx = $labelX
                $ly = $labelY
                for ($shiftTry = 0; $shiftTry -lt 4; $shiftTry++) {
                    $collides = $false
                    foreach ($pp in $placedPills) {
                        if ([Math]::Abs($pp.x - $lx) -lt 80 -and [Math]::Abs($pp.y - $ly) -lt 20) {
                            $collides = $true
                            break
                        }
                    }
                    if (-not $collides) { break }
                    $ly += 22
                }
                $pillFill = if ($e.style -eq 'broken') { $tokens['bad-soft'] } else { $tokens['surface'] }
                $pillStroke = if ($e.style -eq 'broken') { $tokens['bad'] } else { $tokens['line'] }
                $pillEntry = [pscustomobject]@{
                    x      = $lx
                    y      = $ly
                    text   = $eLbl
                    color  = $eColor
                    bg     = $pillFill
                    stroke = $pillStroke
                }
                $placedPills.Add($pillEntry)
                $edgePills.Add($pillEntry)
            }
        }

        # Edge label pills (dedicated top layer, after all nodes and edge lines)
        foreach ($pill in $edgePills) {
            $pillW = [Math]::Max(44, [int]([Math]::Ceiling($pill.text.Length * 6.0)) + 14)
            $pillH = 18
            $pillX = [int]($pill.x - ($pillW / 2))
            $pillY = [int]($pill.y - ($pillH / 2))
            $xw.WriteStartElement('rect')
            $xw.WriteAttributeString('x', "$pillX")
            $xw.WriteAttributeString('y', "$pillY")
            $xw.WriteAttributeString('width', "$pillW")
            $xw.WriteAttributeString('height', "$pillH")
            $xw.WriteAttributeString('rx', '9')
            $xw.WriteAttributeString('fill', $pill.bg)
            $xw.WriteAttributeString('stroke', $pill.stroke)
            $xw.WriteAttributeString('stroke-width', '1')
            $xw.WriteEndElement()

            $xw.WriteStartElement('text')
            $xw.WriteAttributeString('x', "$($pill.x)")
            $xw.WriteAttributeString('y', "$($pill.y + 4)")
            $xw.WriteAttributeString('font-family', $fontStack)
            $xw.WriteAttributeString('font-size', '10')
            $xw.WriteAttributeString('font-weight', '600')
            $xw.WriteAttributeString('text-anchor', 'middle')
            $xw.WriteAttributeString('fill', $pill.color)
            $xw.WriteString((ConvertTo-XmlSafeText $pill.text))
            $xw.WriteEndElement()
        }

        # Footer legend + readonly disclaimer notice + UTC timestamp
        $footY = $View.height - 64
        $xw.WriteStartElement('rect')
        $xw.WriteAttributeString('x', '0')
        $xw.WriteAttributeString('y', "$footY")
        $xw.WriteAttributeString('width', "$($View.width)")
        $xw.WriteAttributeString('height', '64')
        $xw.WriteAttributeString('fill', $tokens['surface'])
        $xw.WriteEndElement()

        $xw.WriteStartElement('line')
        $xw.WriteAttributeString('x1', '0')
        $xw.WriteAttributeString('y1', "$footY")
        $xw.WriteAttributeString('x2', "$($View.width)")
        $xw.WriteAttributeString('y2', "$footY")
        $xw.WriteAttributeString('stroke', $tokens['line'])
        $xw.WriteAttributeString('stroke-width', '1')
        $xw.WriteEndElement()

        $legendItems = @(
            @{ x = 24;  fill = $tokens['accent-soft']; stroke = $tokens['accent'];      label = 'Hub' },
            @{ x = 104; fill = $tokens['sunken'];      stroke = $tokens['line-strong']; label = 'Spoke' },
            @{ x = 196; fill = $tokens['s-design-bg']; stroke = $tokens['s-design-fg']; label = 'AVD' },
            @{ x = 276; fill = $tokens['bad-soft'];    stroke = $tokens['bad'];         label = 'MissingReciprocal / NonConnected (dashed)' }
        )
        foreach ($li in $legendItems) {
            $xw.WriteStartElement('rect')
            $xw.WriteAttributeString('x', "$($li.x)")
            $xw.WriteAttributeString('y', "$($footY + 12)")
            $xw.WriteAttributeString('width', '12')
            $xw.WriteAttributeString('height', '12')
            $xw.WriteAttributeString('rx', '2')
            $xw.WriteAttributeString('fill', $li.fill)
            $xw.WriteAttributeString('stroke', $li.stroke)
            $xw.WriteAttributeString('stroke-width', '1.2')
            $xw.WriteEndElement()

            $xw.WriteStartElement('text')
            $xw.WriteAttributeString('x', "$($li.x + 18)")
            $xw.WriteAttributeString('y', "$($footY + 22)")
            $xw.WriteAttributeString('font-family', $fontStack)
            $xw.WriteAttributeString('font-size', '11')
            $xw.WriteAttributeString('fill', $tokens['fg'])
            $xw.WriteString($li.label)
            $xw.WriteEndElement()
        }

        $noticeLine = "$($disclaimer.OneLine) | Generated (UTC): $ts"
        $xw.WriteStartElement('text')
        $xw.WriteAttributeString('x', '24')
        $xw.WriteAttributeString('y', "$($footY + 46)")
        $xw.WriteAttributeString('font-family', $fontStack)
        $xw.WriteAttributeString('font-size', '11')
        $xw.WriteAttributeString('fill', $tokens['muted'])
        $xw.WriteString((ConvertTo-XmlSafeText $noticeLine))
        $xw.WriteEndElement()

        $xw.WriteEndElement() # svg
        $xw.WriteEndDocument()
        $xw.Flush()
    } finally {
        $xw.Dispose()
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $svgStr = $utf8NoBom.GetString($ms.ToArray())
    $ms.Dispose()
    return ($svgStr -replace "`r`n", "`n")
}

function ConvertTo-AvdDiagramDrawio {
    <#
    .SYNOPSIS
        Renders one or more topology views into a multi-tab Draw.io (<mxfile>) workbook using XmlWriter,
        static-only img/lib/azure2/... shape styles, and mandatory html=0 on every mxCell.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object[]]$Views,
        [switch]$Deterministic
    )
    $ts = if ($Deterministic) { $script:FixedUtc } else { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
    $ms = New-Object System.IO.MemoryStream
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $settings.Indent = $true
    $settings.IndentChars = '  '
    $settings.NewLineChars = "`n"
    $settings.OmitXmlDeclaration = $false

    $xw = [System.Xml.XmlWriter]::Create($ms, $settings)
    try {
        $xw.WriteStartDocument()
        $xw.WriteStartElement('mxfile')
        $xw.WriteAttributeString('host', 'avd-ops.dev')
        $xw.WriteAttributeString('modified', $ts)
        $xw.WriteAttributeString('agent', 'avd-current-state')
        $xw.WriteAttributeString('version', '1.0')
        $xw.WriteAttributeString('type', 'device')

        foreach ($view in @($Views)) {
            $xw.WriteStartElement('diagram')
            $xw.WriteAttributeString('id', (ConvertTo-XmlSafeText "$($view.id)"))
            $xw.WriteAttributeString('name', (ConvertTo-XmlSafeText "$($view.title)"))

            $xw.WriteStartElement('mxGraphModel')
            $xw.WriteAttributeString('dx', '1200')
            $xw.WriteAttributeString('dy', '800')
            $xw.WriteAttributeString('grid', '1')
            $xw.WriteAttributeString('gridSize', '10')
            $xw.WriteAttributeString('guides', '1')
            $xw.WriteAttributeString('tooltips', '1')
            $xw.WriteAttributeString('connect', '1')
            $xw.WriteAttributeString('arrows', '1')
            $xw.WriteAttributeString('fold', '1')
            $xw.WriteAttributeString('page', '1')
            $xw.WriteAttributeString('pageScale', '1')
            $xw.WriteAttributeString('pageWidth', "$($view.width)")
            $xw.WriteAttributeString('pageHeight', "$($view.height)")
            $xw.WriteAttributeString('math', '0')
            $xw.WriteAttributeString('shadow', '0')

            $xw.WriteStartElement('root')
            $tabPrefix = ($view.id -replace '[^A-Za-z0-9_]', '_')
            $cell0Id = "${tabPrefix}_0"
            $cell1Id = "${tabPrefix}_1"

            $xw.WriteStartElement('mxCell')
            $xw.WriteAttributeString('id', $cell0Id)
            $xw.WriteEndElement()

            $xw.WriteStartElement('mxCell')
            $xw.WriteAttributeString('id', $cell1Id)
            $xw.WriteAttributeString('parent', $cell0Id)
            $xw.WriteEndElement()

            # Header banner cell
            $modeLabel = if ($view.mode -eq 'Redacted') { 'REDACTED (C11)' } else { "PRIVATE $([char]0x2014) UNREDACTED" }
            $xw.WriteStartElement('mxCell')
            $xw.WriteAttributeString('id', "${tabPrefix}_banner")
            $xw.WriteAttributeString('value', (ConvertTo-XmlSafeText "$($view.title) [$modeLabel]"))
            $xw.WriteAttributeString('style', $script:DrawioStyles['banner'])
            $xw.WriteAttributeString('vertex', '1')
            $xw.WriteAttributeString('parent', $cell1Id)
            $xw.WriteStartElement('mxGeometry')
            $xw.WriteAttributeString('x', '20')
            $xw.WriteAttributeString('y', '12')
            $xw.WriteAttributeString('width', "$($view.width - 40)")
            $xw.WriteAttributeString('height', '40')
            $xw.WriteAttributeString('as', 'geometry')
            $xw.WriteEndElement()
            $xw.WriteEndElement()

            # Container groups
            $groupCellMap = @{}
            $gIdx = 0
            foreach ($g in @($view.groups)) {
                $cid = "${tabPrefix}_grp_$gIdx"; $gIdx++
                $groupCellMap[$g.id] = $cid
                $gStyle = if ($script:DrawioStyles.ContainsKey($g.styleKey)) { $script:DrawioStyles[$g.styleKey] } else { $script:DrawioStyles['spoke_container'] }
                $xw.WriteStartElement('mxCell')
                $xw.WriteAttributeString('id', $cid)
                $xw.WriteAttributeString('value', (ConvertTo-XmlSafeText "$($g.title)"))
                $xw.WriteAttributeString('style', $gStyle)
                $xw.WriteAttributeString('vertex', '1')
                $xw.WriteAttributeString('parent', $cell1Id)
                $xw.WriteStartElement('mxGeometry')
                $xw.WriteAttributeString('x', "$($g.x)")
                $xw.WriteAttributeString('y', "$($g.y)")
                $xw.WriteAttributeString('width', "$($g.w)")
                $xw.WriteAttributeString('height', "$($g.h)")
                $xw.WriteAttributeString('as', 'geometry')
                $xw.WriteEndElement()
                $xw.WriteEndElement()
            }

            # Nodes
            $nodeCellMap = @{}
            $nIdx = 0
            foreach ($n in @($view.nodes)) {
                $cid = "${tabPrefix}_n_$nIdx"; $nIdx++
                $nodeCellMap[$n.id] = $cid
                $nStyle = if ($script:DrawioStyles.ContainsKey($n.styleKey)) { $script:DrawioStyles[$n.styleKey] } else { $script:DrawioStyles['spoke'] }
                $parentCid = if ($n.groupId -and $groupCellMap.ContainsKey($n.groupId)) { $groupCellMap[$n.groupId] } else { $cell1Id }
                $relX = $n.x
                $relY = $n.y
                if ($n.groupId -and $groupCellMap.ContainsKey($n.groupId)) {
                    $gObj = @($view.groups | Where-Object { $_.id -eq $n.groupId })[0]
                    if ($null -ne $gObj) {
                        $relX = $n.x - $gObj.x
                        $relY = $n.y - $gObj.y
                    }
                }
                $valText = if ($n.subLabel) { "$($n.label)`n$($n.subLabel)" } else { $n.label }
                $xw.WriteStartElement('mxCell')
                $xw.WriteAttributeString('id', $cid)
                $xw.WriteAttributeString('value', (ConvertTo-XmlSafeText $valText))
                $xw.WriteAttributeString('style', $nStyle)
                $xw.WriteAttributeString('vertex', '1')
                $xw.WriteAttributeString('parent', $parentCid)
                $xw.WriteStartElement('mxGeometry')
                $xw.WriteAttributeString('x', "$relX")
                $xw.WriteAttributeString('y', "$relY")
                $xw.WriteAttributeString('width', $(if ($nStyle -match 'shape=image') { '44' } else { "$($n.w)" }))
                $xw.WriteAttributeString('height', $(if ($nStyle -match 'shape=image') { '44' } else { "$($n.h)" }))
                $xw.WriteAttributeString('as', 'geometry')
                $xw.WriteEndElement()
                $xw.WriteEndElement()
            }

            # Edges
            $eIdx = 0
            foreach ($e in @($view.edges)) {
                if (-not $nodeCellMap.ContainsKey($e.source) -or -not $nodeCellMap.ContainsKey($e.target)) { continue }
                $cid = "${tabPrefix}_e_$eIdx"; $eIdx++
                $eStyleKey = if ($e.style -eq 'broken') { 'edge_broken' } elseif ($e.style -eq 'remote') { 'edge_remote' } else { 'edge_normal' }
                $xw.WriteStartElement('mxCell')
                $xw.WriteAttributeString('id', $cid)
                $xw.WriteAttributeString('value', (ConvertTo-XmlSafeText "$($e.label)"))
                $xw.WriteAttributeString('style', $script:DrawioStyles[$eStyleKey])
                $xw.WriteAttributeString('edge', '1')
                $xw.WriteAttributeString('parent', $cell1Id)
                $xw.WriteAttributeString('source', $nodeCellMap[$e.source])
                $xw.WriteAttributeString('target', $nodeCellMap[$e.target])
                $xw.WriteStartElement('mxGeometry')
                $xw.WriteAttributeString('relative', '1')
                $xw.WriteAttributeString('as', 'geometry')
                $xw.WriteEndElement()
                $xw.WriteEndElement()
            }

            $xw.WriteEndElement() # root
            $xw.WriteEndElement() # mxGraphModel
            $xw.WriteEndElement() # diagram
        }

        $xw.WriteEndElement() # mxfile
        $xw.WriteEndDocument()
        $xw.Flush()
    } finally {
        $xw.Dispose()
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $xmlStr = $utf8NoBom.GetString($ms.ToArray())
    $ms.Dispose()
    return ($xmlStr -replace "`r`n", "`n")
}

function ConvertTo-SafeMermaidNodeId {
    param([Parameter(Mandatory = $true)][string]$Raw)
    $clean = [regex]::Replace($Raw, '[^A-Za-z0-9_]', '_')
    if (-not $clean -or $clean[0] -notmatch '[A-Za-z]') { $clean = 'n_' + $clean }
    if ($clean.Length -gt 64) { $clean = $clean.Substring(0, 64) }
    if ($clean -cmatch '^(?i)(end|subgraph|class|classDef|style|linkStyle|click|href|accTitle|accDescr)$') {
        $clean = 'n_' + $clean
    }
    return $clean
}

function ConvertTo-SafeMermaidText {
    param([AllowNull()][AllowEmptyString()][string]$Raw = '')
    if ([string]::IsNullOrEmpty($Raw)) { return '' }
    $s = $Raw
    # Strip Unicode line/paragraph separators, ASCII control chars, HTML/Mermaid injection punctuation
    $s = [regex]::Replace($s, '[\x00-\x1F\x7F\u2028\u2029<>\\:"''\x60\[\]\{\};|]', ' ')
    $s = $s.Replace('%%', ' ')
    # Neutralize Mermaid #entity; sequences and raw '#'
    $s = [regex]::Replace($s, '#[A-Za-z0-9]+;?', ' ')
    $s = $s.Replace('#', ' ')
    # Neutralize Mermaid directive keywords when they appear as standalone words
    $s = [regex]::Replace($s, '(?i)\b(click|href|style|classDef|class|linkStyle|subgraph|end|accTitle|accDescr)\b', '$1_')
    $s = [regex]::Replace($s, '\s+', ' ').Trim()
    if ($s.Length -gt 72) { $s = $s.Substring(0, 69) + '...' }
    return $s
}

function ConvertTo-AvdDiagramMermaid {
    <#
    .SYNOPSIS
        Renders one topology view into a plain, GitHub-compatible Mermaid flowchart with
        Get-AvdcsMermaidTheme styling and strict label/ID sanitization.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][object]$View,
        [string]$RepoRoot = $script:RepoRoot
    )
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $cssPath = Join-Path $RepoRoot 'site/assets/avd-ops.css'
    $theme = $null
    if (Test-Path -LiteralPath $cssPath -PathType Leaf) {
        try {
            $cssRaw = [System.IO.File]::ReadAllText((ConvertTo-DiagramSafeLongPath -Path $cssPath), [System.Text.Encoding]::UTF8)
            $theme = Get-AvdcsMermaidTheme -Css $cssRaw -Theme 'light'
            $lines.Add($theme.Init)
        } catch { $null = $_ }
    }
    $dir = if ($View.id -eq 'estate-hierarchy') { 'TD' } else { 'LR' }
    $lines.Add("flowchart $dir")

    $idMap = @{}
    $usedIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($n in @($View.nodes)) {
        $cand = ConvertTo-SafeMermaidNodeId -Raw $n.id
        while (-not $usedIds.Add($cand)) {
            $cand = $cand.Substring(0, [Math]::Min(58, $cand.Length)) + '_' + $usedIds.Count
        }
        $idMap[$n.id] = $cand
    }

    foreach ($n in @($View.nodes)) {
        $mid = $idMap[$n.id]
        $lbl = ConvertTo-SafeMermaidText -Raw $(if ($n.subLabel) { "$($n.label) - $($n.subLabel)" } else { $n.label })
        if (-not $lbl) { $lbl = $mid }
        $cls = switch ($n.kind) {
            'hub'      { 'hub' }
            'spoke'    { 'spoke' }
            'avd'      { 'avd' }
            'overflow' { 'broken' }
            default    { 'resource' }
        }
        $lines.Add("  $mid[""$lbl""]:::$cls")
    }

    $brokenEdgeIndices = New-Object 'System.Collections.Generic.List[int]'
    $eIdx = 0
    foreach ($e in @($View.edges)) {
        if (-not $idMap.ContainsKey($e.source) -or -not $idMap.ContainsKey($e.target)) { continue }
        $sMid = $idMap[$e.source]
        $tMid = $idMap[$e.target]
        $eLbl = ConvertTo-SafeMermaidText -Raw "$($e.label)"
        if ($e.style -eq 'broken') {
            $brokenEdgeIndices.Add($eIdx)
            if ($eLbl) { $lines.Add("  $sMid -. ""$eLbl"" .-> $tMid") } else { $lines.Add("  $sMid -.-> $tMid") }
        } elseif ($e.style -eq 'remote') {
            if ($eLbl) { $lines.Add("  $sMid -. ""$eLbl"" .-> $tMid") } else { $lines.Add("  $sMid -.-> $tMid") }
        } else {
            if ($eLbl) { $lines.Add("  $sMid -->|""$eLbl""| $tMid") } else { $lines.Add("  $sMid --> $tMid") }
        }
        $eIdx++
    }

    if ($null -ne $theme) {
        foreach ($cd in @($theme.ClassDefs)) { $lines.Add("  $cd") }
        foreach ($bi in $brokenEdgeIndices) {
            $lines.Add("  linkStyle $bi $($theme.BrokenLink)")
        }
    }

    return ($lines -join "`n")
}

#endregion Renderers (SVG, Draw.io, Mermaid)

#region Fail-Closed Redaction & Secret Validator

function Get-XmlDecodedContent {
    param([Parameter(Mandatory = $true)][string]$XmlText)
    $textSb = New-Object System.Text.StringBuilder
    $attrSb = New-Object System.Text.StringBuilder
    $settings = New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.IgnoreProcessingInstructions = $false
    $settings.MaxCharactersInDocument = $script:MaxDrawioBytes
    $settings.MaxCharactersFromEntities = 1024

    $sr = New-Object System.IO.StringReader ($XmlText)
    try {
        $reader = [System.Xml.XmlReader]::Create($sr, $settings)
        try {
            while ($reader.Read()) {
                switch ($reader.NodeType) {
                    ([System.Xml.XmlNodeType]::Text) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::CDATA) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::Comment) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::SignificantWhitespace) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::Whitespace) { [void]$textSb.Append($reader.Value) }
                    ([System.Xml.XmlNodeType]::Element) {
                        if ($reader.HasAttributes) {
                            while ($reader.MoveToNextAttribute()) {
                                if ($attrSb.Length -gt 0) { [void]$attrSb.Append(' ') }
                                [void]$attrSb.Append($reader.Value)
                            }
                            [void]$reader.MoveToElement()
                        }
                    }
                }
            }
        } finally {
            $reader.Dispose()
        }
    } finally {
        $sr.Dispose()
    }
    return @{
        Text  = $textSb.ToString()
        Attrs = $attrSb.ToString()
    }
}

function Test-AvdDiagramRedaction {
    <#
    .SYNOPSIS
        Fail-closed validator for diagram artifacts (.svg, .drawio, .mmd, diagram-report.json, -Log).
        Runs Layer-3 secret scans (raw + XML-decoded concatenated text & attributes) in both modes,
        and enforces zero GUID, email, UNC, workstation path, IPv4, IPv6, non-allowlisted FQDN,
        and source-name denylist checks in Redacted mode.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowEmptyString()][AllowNull()][string]$Content = '',
        [string]$Path = '',
        [ValidateSet('Svg', 'Drawio', 'Mermaid', 'Json', 'Log', 'Text')][string]$Format = 'Text',
        [ValidateSet('Redacted', 'Unredacted')][string]$Mode = 'Redacted',
        [AllowNull()][string[]]$SourceNames = @(),
        [switch]$ThrowOnFailure
    )
    $raw = $Content
    if (-not [string]::IsNullOrWhiteSpace($Path)) {
        Assert-NoReparseChain -Path $Path
        $raw = [System.IO.File]::ReadAllText((ConvertTo-DiagramSafeLongPath -Path $Path), [System.Text.Encoding]::UTF8)
    }
    if ($null -eq $raw) { $raw = '' }

    $findings = New-Object 'System.Collections.Generic.List[object]'
    $surfaces = New-Object 'System.Collections.Generic.List[hashtable]'
    $surfaces.Add(@{ Label = 'raw'; Text = $raw })

    if ($Format -in @('Svg', 'Drawio') -and -not [string]::IsNullOrWhiteSpace($raw)) {
        try {
            $decoded = Get-XmlDecodedContent -XmlText $raw
            if ($decoded.Text) { $surfaces.Add(@{ Label = 'xml-text'; Text = $decoded.Text }) }
            if ($decoded.Attrs) { $surfaces.Add(@{ Label = 'xml-attrs'; Text = $decoded.Attrs }) }
        } catch {
            $findings.Add([pscustomobject]@{ Rule = 'xml-parse-error'; Surface = 'xml'; Location = $Format })
        }
    }

    # Layer-3 secrets (always enforced in both Redacted and Unredacted modes)
    foreach ($sf in $surfaces) {
        foreach ($ruleHit in @(Get-AsBuiltSecretFinding -Text $sf.Text)) {
            $findings.Add([pscustomobject]@{ Rule = "secret:$ruleHit"; Surface = $sf.Label; Location = $Format })
        }
    }

    if ($Mode -eq 'Redacted') {
        $timeout = [TimeSpan]::FromSeconds(2)
        $rxGuid = New-Object System.Text.RegularExpressions.Regex ('(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxEmail = New-Object System.Text.RegularExpressions.Regex ('(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxUnc = New-Object System.Text.RegularExpressions.Regex ('\\\\[A-Za-z0-9_.-]+\\[A-Za-z0-9_.$\/-]+', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxWinPath = New-Object System.Text.RegularExpressions.Regex ('(?i)\b[A-Z]:\\[^\s"''<>]+', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxUnixPath = New-Object System.Text.RegularExpressions.Regex ('(?i)(?:^|[\s"''(=])/(?:Users|home|root|tmp|var|opt|mnt)/[A-Za-z0-9_.-]+', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxIpv4 = New-Object System.Text.RegularExpressions.Regex ('\b(?:\d{1,3}\.){3}\d{1,3}\b', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxIpv6 = New-Object System.Text.RegularExpressions.Regex ('(?i)(?<![0-9a-z-])(?:(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}|(?:[0-9a-f]{1,4}:){1,6}:[0-9a-f]{0,4}|(?:[0-9a-f]{1,4}:){1,5}(?::[0-9a-f]{1,4}){1,2}|(?:[0-9a-f]{1,4}:){1,4}(?::[0-9a-f]{1,4}){1,3}|(?:[0-9a-f]{1,4}:){1,3}(?::[0-9a-f]{1,4}){1,4}|(?:[0-9a-f]{1,4}:){1,2}(?::[0-9a-f]{1,4}){1,5}|[0-9a-f]{1,4}:(?::[0-9a-f]{1,4}){1,6}|:(?::[0-9a-f]{1,4}){1,7}|[0-9a-f]{1,4}::)(?![0-9a-z-])', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)
        $rxFqdn = New-Object System.Text.RegularExpressions.Regex ('\b[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+', [System.Text.RegularExpressions.RegexOptions]::None, $timeout)

        # Build compiled batched alternation regexes for source-name denylist
        $subNames = New-Object 'System.Collections.Generic.List[string]'
        $wordNames = New-Object 'System.Collections.Generic.List[string]'
        foreach ($sn in @($SourceNames)) {
            if ([string]::IsNullOrWhiteSpace($sn)) { continue }
            $t = $sn.Trim()
            if ($t.Length -lt 4) { continue }
            if ($script:PublicAzureAllowlist.Contains($t)) { continue }
            $isAllowlistSubstring = $false
            if ($t.Length -ge 6) {
                foreach ($aw in $script:PublicAzureAllowlist) {
                    if ($aw.IndexOf($t, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        $isAllowlistSubstring = $true
                        break
                    }
                }
            }
            if ($t.Length -ge 6 -and -not $isAllowlistSubstring) {
                $subNames.Add([regex]::Escape($t))
            } else {
                $wordNames.Add([regex]::Escape($t))
            }
        }
        $rxSubNames = if ($subNames.Count -gt 0) {
            New-Object System.Text.RegularExpressions.Regex ("(?i)(?:" + (($subNames | Sort-Object -Unique) -join '|') + ")"), ([System.Text.RegularExpressions.RegexOptions]::Compiled), $timeout
        } else { $null }
        $rxWordNames = if ($wordNames.Count -gt 0) {
            New-Object System.Text.RegularExpressions.Regex ("(?i)(?<![A-Za-z0-9])(?:" + (($wordNames | Sort-Object -Unique) -join '|') + ")(?![A-Za-z0-9])"), ([System.Text.RegularExpressions.RegexOptions]::Compiled), $timeout
        } else { $null }

        foreach ($sf in $surfaces) {
            $txt = $sf.Text
            if (-not $txt) { continue }
            if ($rxGuid.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'guid'; Surface = $sf.Label; Location = $Format }) }
            if ($rxEmail.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'email'; Surface = $sf.Label; Location = $Format }) }
            if ($rxUnc.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'unc-path'; Surface = $sf.Label; Location = $Format }) }
            if ($rxWinPath.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'workstation-path'; Surface = $sf.Label; Location = $Format }) }
            if ($rxUnixPath.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'workstation-path'; Surface = $sf.Label; Location = $Format }) }
            if ($rxIpv4.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'ipv4'; Surface = $sf.Label; Location = $Format }) }
            if ($rxIpv6.IsMatch($txt)) { $findings.Add([pscustomobject]@{ Rule = 'ipv6'; Surface = $sf.Label; Location = $Format }) }

            # FQDNs (strip safe exact schema/managed filenames/drawio stencil paths before evaluating)
            $fqdnWork = $txt
            if ($Format -eq 'Drawio') {
                $fqdnWork = [regex]::Replace($fqdnWork, 'img/lib/azure2/[A-Za-z0-9_/-]+\.svg', '')
            }
            if ($Format -eq 'Json') {
                foreach ($dsType in @($script:TopologyDatasets | ForEach-Object { $_.Type } | Sort-Object -Property Length -Descending)) {
                    $fqdnWork = $fqdnWork.Replace($dsType, '')
                }
                $fqdnWork = $fqdnWork.Replace('avd-session-hosts', '').Replace('private-dns-zone-groups', '')
            }
            $fqdnWork = $fqdnWork.Replace('http://www.w3.org/2000/svg', '').Replace('avd-ops.dev', '').Replace('facts.json', '')
            $fqdnWork = [regex]::Replace($fqdnWork, '(?i)\bMicrosoft\.[A-Za-z0-9]+(?:/[A-Za-z0-9._-]+)+\b', '')
            foreach ($fn in $script:ManagedDiagramFiles) {
                $fqdnWork = $fqdnWork.Replace($fn, '')
            }
            foreach ($fm in $rxFqdn.Matches($fqdnWork)) {
                $cand = $fm.Value
                if ($cand -match '^[0-9.]+$' -or $cand -match '^v\d+\.\d+') { continue }
                $lastSeg = ($cand -split '\.')[-1]
                if ($lastSeg -match '^[A-Za-z]{2,15}$') {
                    $findings.Add([pscustomobject]@{ Rule = 'fqdn'; Surface = $sf.Label; Location = $Format })
                    break
                }
            }

            # For XML formats (Svg/Drawio), skip raw tag-markup syntax on source-name checks (still scanned on xml-text, comments, and xml-attrs)
            $checkSourceNameHere = ($Format -notin @('Svg', 'Drawio')) -or ($sf.Label -ne 'raw')
            if ($checkSourceNameHere) {
                $snTxt = $txt
                if ($Format -eq 'Drawio') {
                    if ($sf.Label -eq 'xml-attrs') {
                        foreach ($stVal in $script:DrawioStyles.Values) {
                            $snTxt = $snTxt.Replace($stVal, ' ')
                        }
                    }
                    $snTxt = [regex]::Replace($snTxt, 'img/lib/azure2/[A-Za-z0-9_/-]+\.svg', '')
                } elseif ($Format -eq 'Json') {
                    foreach ($dsType in @($script:TopologyDatasets | ForEach-Object { $_.Type } | Sort-Object -Property Length -Descending)) {
                        $snTxt = $snTxt.Replace($dsType, '')
                    }
                    $snTxt = $snTxt.Replace('avd-session-hosts', '').Replace('private-dns-zone-groups', '')
                    foreach ($fn in $script:ManagedDiagramFiles) {
                        $snTxt = $snTxt.Replace($fn, '')
                    }
                } elseif ($Format -eq 'Mermaid') {
                    $snTxt = [regex]::Replace($snTxt, '\b(?:empty_avd|empty_net|empty_est)\b', '')
                }
                if ($null -ne $rxSubNames -and $rxSubNames.IsMatch($snTxt)) {
                    $findings.Add([pscustomobject]@{ Rule = 'source-name'; Surface = $sf.Label; Location = $Format })
                } elseif ($null -ne $rxWordNames -and $rxWordNames.IsMatch($snTxt)) {
                    $findings.Add([pscustomobject]@{ Rule = 'source-name'; Surface = $sf.Label; Location = $Format })
                }
            }
        }
    }

    if ($ThrowOnFailure -and $findings.Count -gt 0) {
        $summary = ($findings | ForEach-Object { "$($_.Location):$($_.Surface):$($_.Rule)" } | Sort-Object -Unique) -join '; '
        throw "Fail-closed diagram redaction/secret check rejected $Format output ($summary)."
    }

    return [pscustomobject]@{
        Passed   = ($findings.Count -eq 0)
        Findings = $findings.ToArray()
    }
}

#endregion Fail-Closed Redaction & Secret Validator

#region Bundle Export & Staging

function Export-AvdDiagramBundle {
    <#
    .SYNOPSIS
        End-to-end offline diagram bundle generator: reads collector package (or already-expanded
        PackageRoot), optionally redacts via AvdPseudonym, renders selected views/formats,
        validates every file (Test-AvdAsBuiltSvgBytes + Test-AvdDiagramRedaction), and publishes
        with recoverable .bak rollback and stale-view pruning.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$PackagePath = '',
        [string]$PackageRoot = '',
        [string]$OutputPath = '',
        [ValidateSet('Redacted', 'Unredacted')][string]$Mode = 'Redacted',
        [AllowNull()][byte[]]$Key = $null,
        [string]$KeySource = 'none',
        [ValidateSet('All', 'avd-logical', 'network-topology', 'estate-hierarchy')]
        [string[]]$Views = @('All'),
        [ValidateSet('Svg', 'Drawio', 'Mermaid', 'Json', 'All')]
        [string[]]$Format = @('All'),
        [switch]$Deterministic,
        [switch]$Log,
        [switch]$StageOnly,
        [string]$RepoRoot = $script:RepoRoot
    )
    if ([string]::IsNullOrWhiteSpace($PackageRoot) -and [string]::IsNullOrWhiteSpace($PackagePath)) {
        throw 'Either -PackagePath or -PackageRoot must be specified.'
    }
    if ($Mode -eq 'Unredacted' -and ($null -ne $Key -or ($KeySource -notin @('none', '')))) {
        throw '-Key / -KeySource are only valid with -Mode Redacted.'
    }

    $formats = @(Resolve-AvdDiagramFormats -Format $Format)
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $tempExtractDir = ''
    $stagingDir = ''
    $logPath = ''

    try {
        # Resolve PackageRoot (expand ZIP if needed)
        $resolvedPkgRoot = ''
        $defaultOutBase = ''
        if (-not [string]::IsNullOrWhiteSpace($PackageRoot)) {
            Assert-NoReparseChain -Path $PackageRoot
            $resolvedPkgRoot = Resolve-AvdAsBuiltPackageRoot -Path $PackageRoot
            $defaultOutBase = Join-Path $resolvedPkgRoot 'diagrams'
        } else {
            Assert-NoReparseChain -Path $PackagePath
            $resolvedPkg = (Resolve-Path -LiteralPath $PackagePath -ErrorAction Stop).ProviderPath
            $isZip = (Test-Path -LiteralPath $resolvedPkg -PathType Leaf) -and $resolvedPkg.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)
            if (-not $isZip -and -not (Test-Path -LiteralPath $resolvedPkg -PathType Container)) {
                throw "PackagePath must be an existing collector directory or .zip archive: $PackagePath"
            }
            if ($isZip) {
                $tempExtractDir = New-AvdAsBuiltPrivateDir -ParentDir ([System.IO.Path]::GetTempPath()) -Prefix 'avd-diagram-pkg-'
                $ex = Expand-AvdAsBuiltArchive -ZipPath $resolvedPkg -DestinationDir $tempExtractDir
                $resolvedPkgRoot = Resolve-AvdAsBuiltPackageRoot -Path $ex.Root
                $zipParent = Split-Path -Parent $resolvedPkg
                $zipBase = [System.IO.Path]::GetFileNameWithoutExtension($resolvedPkg)
                $defaultOutBase = Join-Path $zipParent "$zipBase-diagrams"
            } else {
                $resolvedPkgRoot = Resolve-AvdAsBuiltPackageRoot -Path $resolvedPkg
                $defaultOutBase = Join-Path $resolvedPkgRoot 'diagrams'
            }
        }

        if ([string]::IsNullOrWhiteSpace($OutputPath)) { $OutputPath = $defaultOutBase }
        $resolvedOut = [System.IO.Path]::GetFullPath($OutputPath)
        Assert-NoReparseChain -Path $resolvedOut

        if (-not (Test-Path -LiteralPath $resolvedOut)) {
            [void][System.IO.Directory]::CreateDirectory((ConvertTo-DiagramSafeLongPath -Path $resolvedOut))
        }
        $workStageDir = if ($StageOnly) {
            $resolvedOut
        } else {
            $stagingDir = New-AvdAsBuiltPrivateDir -ParentDir $resolvedOut -Prefix '.diagram-staging-'
            $stagingDir
        }

        if ($Log) {
            $logPath = Join-Path $workStageDir 'diagram.log'
            Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'START' -Detail "mode=$Mode formats=$($formats -join ',')" -MaxLogBytes $script:MaxLogBytes -Deterministic:$Deterministic
        }

        # Build canonical IR
        $rawModel = Build-AvdTopologyModel -PackageRoot $resolvedPkgRoot
        $activeModel = $rawModel
        $effectiveKeySource = 'none'
        if ($Mode -eq 'Redacted') {
            $useKey = $Key
            $effectiveKeySource = $KeySource
            if ($null -eq $useKey) {
                $ephem = Resolve-AvdcsEstateKey -Ephemeral
                $useKey = $ephem.Key
                $effectiveKeySource = $ephem.Source
            } elseif (-not $effectiveKeySource -or $effectiveKeySource -eq 'none') {
                $effectiveKeySource = 'file'
            }
            $activeModel = ConvertTo-AvdRedactedTopologyModel -Model $rawModel -Key $useKey -KeySource $effectiveKeySource
        }

        $activeViewIds = @(Resolve-AvdDiagramViews -Views $Views -Model $activeModel)
        $viewGraphs = New-Object 'System.Collections.Generic.List[object]'
        foreach ($vid in $activeViewIds) {
            $viewGraphs.Add((New-AvdDiagramViewGraph -Model $activeModel -ViewId $vid))
        }

        $stagedFiles = New-Object 'System.Collections.Generic.List[string]'
        $fileHashes = New-Object 'System.Collections.Generic.List[object]'
        $renderedViews = New-Object 'System.Collections.Generic.List[object]'
        $totalBundleBytes = [long]0
        $sha = [System.Security.Cryptography.SHA256]::Create()

        $recordArtifact = {
            param([string]$RelName, [byte[]]$Bytes, [string]$ValFormat)
            $null = Test-AvdDiagramRedaction -Content ($utf8NoBom.GetString($Bytes)) -Format $ValFormat -Mode $Mode -SourceNames $rawModel.sourceNames -ThrowOnFailure
            $totalBundleBytes += $Bytes.Length
            if ($totalBundleBytes -gt $script:MaxBundleBytes) {
                throw "Diagram bundle exceeded 30 MiB ceiling ($totalBundleBytes bytes)."
            }
            $target = Join-Path $workStageDir $RelName
            [System.IO.File]::WriteAllBytes((ConvertTo-DiagramSafeLongPath -Path $target), $Bytes)
            $stagedFiles.Add($RelName)
            $hashHex = (-join ($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') }))
            $fileHashes.Add([pscustomobject]@{
                path   = $RelName
                bytes  = [long]$Bytes.Length
                sha256 = $hashHex
            })
        }

        try {
            foreach ($vg in $viewGraphs) {
                $svgFileName = "$($vg.id).svg"
                $mmdFileName = "$($vg.id).mmd"
                $svgBytes = [byte[]]@()
                $svgWidth = [int]$vg.width
                $svgHeight = [int]$vg.height
                $dataUri = ''
                $mmdText = ''

                if ($formats -contains 'Svg') {
                    $svgText = ConvertTo-AvdDiagramSvg -View $vg -RepoRoot $RepoRoot -Deterministic:$Deterministic
                    $svgBytes = $utf8NoBom.GetBytes($svgText)
                    if ($svgBytes.Length -gt $script:MaxSvgBytes) {
                        throw "Generated $svgFileName exceeded 5 MiB ceiling ($($svgBytes.Length) bytes)."
                    }
                    $svgMeta = Test-AvdAsBuiltSvgBytes -Bytes $svgBytes -Name $svgFileName
                    $svgWidth = $svgMeta.Width
                    $svgHeight = $svgMeta.Height
                    $dataUri = $svgMeta.DataUri
                    & $recordArtifact $svgFileName $svgBytes 'Svg'
                }

                if ($formats -contains 'Mermaid') {
                    $mmdText = ConvertTo-AvdDiagramMermaid -View $vg -RepoRoot $RepoRoot
                    $mmdBytes = $utf8NoBom.GetBytes($mmdText)
                    if ($mmdBytes.Length -gt $script:MaxMmdBytes) {
                        throw "Generated $mmdFileName exceeded 2 MiB ceiling ($($mmdBytes.Length) bytes)."
                    }
                    & $recordArtifact $mmdFileName $mmdBytes 'Mermaid'
                }

                $caption = if ($vg.truncated) {
                    "$($vg.title) ($($vg.nodes.Count) nodes, $($vg.edges.Count) edges; truncated $([char]0x2014) see Topology Matrix)"
                } else {
                    "$($vg.title) ($($vg.nodes.Count) nodes, $($vg.edges.Count) edges)"
                }

                $renderedViews.Add([pscustomobject]@{
                    Id             = $vg.id
                    Title          = $vg.title
                    Caption        = $caption
                    SvgBytes       = $svgBytes
                    SvgWidth       = $svgWidth
                    SvgHeight      = $svgHeight
                    DataUri        = $dataUri
                    MmdText        = $mmdText
                    SvgFileName    = $svgFileName
                    MmdFileName    = $mmdFileName
                    NodeCount      = @($vg.nodes).Count
                    EdgeCount      = @($vg.edges).Count
                    Truncated      = $vg.truncated
                    OverflowCounts = $vg.overflowCounts
                })
            }

            if ($formats -contains 'Drawio') {
                $drawioText = ConvertTo-AvdDiagramDrawio -Views $viewGraphs.ToArray() -Deterministic:$Deterministic
                $drawioBytes = $utf8NoBom.GetBytes($drawioText)
                if ($drawioBytes.Length -gt $script:MaxDrawioBytes) {
                    throw "Generated estate-diagrams.drawio exceeded 10 MiB ceiling ($($drawioBytes.Length) bytes)."
                }
                & $recordArtifact 'estate-diagrams.drawio' $drawioBytes 'Drawio'
            }

            $reportObj = $null
            if ($formats -contains 'Json') {
                $disclaimer = Get-AvdcsDisclaimer -Root $RepoRoot -ProfileName 'readonly'
                $genUtc = if ($Deterministic) { $script:FixedUtc } else { (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture) }
                $isCloudShell = (-not [string]::IsNullOrWhiteSpace($env:ACC_CLOUD)) -or (-not [string]::IsNullOrWhiteSpace($env:CLOUDSHELL_HOST))
                $reportViews = @($renderedViews | ForEach-Object {
                    $vFiles = New-Object 'System.Collections.Generic.List[string]'
                    if ($formats -contains 'Svg') { $vFiles.Add($_.SvgFileName) }
                    if ($formats -contains 'Mermaid') { $vFiles.Add($_.MmdFileName) }
                    [ordered]@{
                        id             = $_.Id
                        title          = $_.Title
                        nodeCount      = $_.NodeCount
                        edgeCount      = $_.EdgeCount
                        truncated      = $_.Truncated
                        overflowCounts = $_.OverflowCounts
                        files          = $vFiles.ToArray()
                    }
                })
                $reportObj = [ordered]@{
                    schema             = 'avd-current-state-diagram-report/v1'
                    mode               = $Mode
                    pseudonymKeySource = $effectiveKeySource
                    generatedUtc       = $genUtc
                    views              = $reportViews
                    coverage           = $activeModel.coverage
                    files              = $fileHashes.ToArray()
                    disclaimer         = [ordered]@{
                        profile     = 'readonly'
                        summaryLong = $disclaimer.SummaryLong
                        oneLine     = $disclaimer.OneLine
                    }
                }
                if ($isCloudShell) {
                    $reportObj['cloudShellNote'] = 'Azure Cloud Shell defaults to persistent Azure Files storage; remove generated diagrams after review if not needed.'
                }
                $jsonText = (($reportObj | ConvertTo-Json -Depth 10) -replace "`r`n", "`n")
                $jsonBytes = $utf8NoBom.GetBytes($jsonText)
                if ($jsonBytes.Length -gt $script:MaxReportJsonBytes) {
                    throw "Generated diagram-report.json exceeded 5 MiB ceiling ($($jsonBytes.Length) bytes)."
                }
                & $recordArtifact 'diagram-report.json' $jsonBytes 'Json'
            }

            if ($logPath) {
                Write-AvdAsBuiltLogEntry -LogPath $logPath -EventCode 'BUNDLE_OK' -Detail "views=$($renderedViews.Count) files=$($stagedFiles.Count) bytes=$totalBundleBytes" -MaxLogBytes $script:MaxLogBytes -Deterministic:$Deterministic
                $logText = [System.IO.File]::ReadAllText((ConvertTo-DiagramSafeLongPath -Path $logPath), $utf8NoBom)
                $null = Test-AvdDiagramRedaction -Content $logText -Format 'Log' -Mode $Mode -SourceNames $rawModel.sourceNames -ThrowOnFailure
                $stagedFiles.Add('diagram.log')
            }
        } finally {
            $sha.Dispose()
        }

        if (-not $StageOnly) {
            $pruneList = @($script:ManagedDiagramFiles + @('diagram.log'))
            Publish-AvdAsBuiltStagedFiles -StagingDir $workStageDir -DestinationDir $resolvedOut -FileNames $stagedFiles.ToArray() -PruneFiles $pruneList
        }

        return [pscustomobject]@{
            OutputPath         = $resolvedOut
            Mode               = $Mode
            PseudonymKeySource = $effectiveKeySource
            Views              = $renderedViews.ToArray()
            Files              = $stagedFiles.ToArray()
            TotalBytes         = [long]$totalBundleBytes
            ReportJson         = $reportObj
        }
    } finally {
        if ($stagingDir -and (Test-Path -LiteralPath $stagingDir)) {
            try { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction Stop } catch { Write-Warning "Staging cleanup skipped for '$stagingDir': $($_.Exception.Message)" }
        }
        if ($tempExtractDir -and (Test-Path -LiteralPath $tempExtractDir)) {
            try { Remove-Item -LiteralPath $tempExtractDir -Recurse -Force -ErrorAction Stop } catch { Write-Warning "Temp extraction cleanup skipped for '$tempExtractDir': $($_.Exception.Message)" }
        }
    }
}

#endregion Bundle Export & Staging

Export-ModuleMember -Function `
    Resolve-AvdDiagramViews, `
    Resolve-AvdDiagramFormats, `
    Build-AvdTopologyModel, `
    ConvertTo-AvdRedactedTopologyModel, `
    ConvertTo-AvdDiagramSvg, `
    ConvertTo-AvdDiagramDrawio, `
    ConvertTo-AvdDiagramMermaid, `
    Test-AvdDiagramRedaction, `
    Export-AvdDiagramBundle
