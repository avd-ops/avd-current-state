<#
    Any-estate classification and discovery helpers (docs/any-estate-current-state-spec.md, ADR 0053).

    Read-only community tool, provided as is without warranty (MIT License,
    see LICENSE); not affiliated with the author's employer or Microsoft.

    Pure, read-only functions over already-collected Resource Graph and Graph objects. Zero Azure, Graph,
    or vendor API calls; never reads custom tag values or JsonADDomainExtension.properties.settings.
    Windows PowerShell 5.1 and PowerShell 7 compatible.
#>

Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'AvdRebuild.psm1')

$script:AllowedMatchKinds = @('resource-type', 'marketplace-plan', 'extension', 'tag-key-prefix', 'tag-key-set')
$script:ConfidenceRank = @{
    'confirmed-resource'  = 3
    'confirmed-extension' = 2
    'heuristic-tag'       = 1
}
$script:NonAvdBrokerVendors = @('citrix-daas', 'omnissa-horizon', 'parallels-ras', 'microsoft-linux-broker', 'nerdio', 'login-enterprise', 'liquidware-profileunity', 'liquidware-stratusphere', 'liquidware-commandctrl', 'third-party-overlay')

function Get-AnyTagKeys {
    # Returns tag KEYS only; tag values are never read or returned.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Exported helper name retained for caller/test compatibility.')]
    param($Row)
    $tags = Get-RebuildValue $Row 'tags'
    if ($null -eq $tags) { return @() }
    if ($tags -is [System.Collections.IDictionary]) {
        return @($tags.Keys | ForEach-Object { "$_" })
    }
    if ($tags -is [System.Management.Automation.PSCustomObject]) {
        return @($tags.PSObject.Properties | ForEach-Object { $_.Name })
    }
    return @()
}

function Get-AnyHmacPseudonym {
    param(
        [Parameter(Mandatory)][string]$Prefix,
        [Parameter(Mandatory)][string]$InputText,
        [Parameter(Mandatory)][string]$Key
    )
    $hmac = New-Object System.Security.Cryptography.HMACSHA256
    try {
        $hmac.Key = [System.Text.Encoding]::UTF8.GetBytes($Key)
        $bytes = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($InputText.ToLowerInvariant()))
        $hex = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 8)
        return "$Prefix-$hex"
    } finally {
        $hmac.Dispose()
    }
}

function Get-AvdVendorSignatures {
    <#
    .SYNOPSIS
        Loads and validates signatures/vendors.json, failing closed on tagValue matchers or unknown enums.
    #>
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Exported helper name retained for caller/test compatibility.')]
    param(
        [string]$Path = (Join-Path (Split-Path -Parent $PSScriptRoot) 'signatures/vendors.json')
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Vendor signature file not found: $Path"
    }
    $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ("$(Get-RebuildValue $doc 'schema' '')" -ne 'avd-current-state-vendor-signatures/v1') {
        throw "Invalid vendor signature schema in $Path."
    }
    $vendors = @(Get-RebuildValue $doc 'allowedVendors' @())
    $roles = @(Get-RebuildValue $doc 'allowedRoles' @())
    $confidences = @(Get-RebuildValue $doc 'allowedConfidences' @())
    $rules = @(Get-RebuildValue $doc 'rules' @())
    if ($rules.Count -eq 0) {
        throw "Vendor signature file $Path defines zero rules."
    }
    foreach ($r in $rules) {
        $id = "$(Get-RebuildValue $r 'id' 'unnamed')"
        $vendor = "$(Get-RebuildValue $r 'vendor' '')"
        $role = "$(Get-RebuildValue $r 'role' '')"
        $conf = "$(Get-RebuildValue $r 'confidence' '')"
        $kind = "$(Get-RebuildValue $r 'matchKind' '')"
        if ($vendors -notcontains $vendor) { throw "Signature rule '$id' uses unknown vendor '$vendor'." }
        if ($roles -notcontains $role) { throw "Signature rule '$id' uses unknown role '$role'." }
        if ($confidences -notcontains $conf) { throw "Signature rule '$id' uses unknown confidence '$conf'." }
        if ($script:AllowedMatchKinds -notcontains $kind) { throw "Signature rule '$id' uses disallowed matchKind '$kind'." }
        $matchObj = Get-RebuildValue $r 'match'
        if ($null -eq $matchObj) { throw "Signature rule '$id' is missing match object." }
        $matchKeys = if ($matchObj -is [System.Collections.IDictionary]) { @($matchObj.Keys) } else { @($matchObj.PSObject.Properties | ForEach-Object { $_.Name }) }
        foreach ($mk in $matchKeys) {
            if ("$mk" -match '(?i)tagValue|valuePattern|valueExact') {
                throw "Signature rule '$id' violates zero-leak policy by inspecting tag values ('$mk')."
            }
        }
    }
    return $doc
}

function Get-AvdJoinModel {
    <#
    .SYNOPSIS
        Classifies session host identity join posture without reading JsonADDomainExtension.properties.settings.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Extensions = @(),
        [object[]]$EntraDevices = @(),
        [object[]]$DomainServices = @(),
        [object[]]$VmIds = @()
    )

    $entraVmSet = @{}
    $addsVmSet = @{}
    $null = $VmIds

    foreach ($ext in @($Extensions | Where-Object { $null -ne $_ })) {
        $extType = "$(Get-RebuildValue $ext 'properties.type' '')"
        $extId = "$(Get-RebuildValue $ext 'id' '')".ToLowerInvariant()
        $ownerVm = if ($extId -match '^(.*)/extensions/') { $Matches[1] } else { $extId }
        if ($extType -eq 'AADLoginForWindows') {
            $entraVmSet[$ownerVm] = $true
        } elseif ($extType -eq 'JsonADDomainExtension') {
            $addsVmSet[$ownerVm] = $true
        }
    }

    $entraCount = $entraVmSet.Count
    $addsCount = $addsVmSet.Count
    $hybridCount = 0
    foreach ($dev in @($EntraDevices | Where-Object { $null -ne $_ })) {
        $trust = "$(Get-RebuildValue $dev 'trustType' '')"
        if ($trust -eq 'ServerAd') {
            $hybridCount++
        }
    }
    $entraDsDetected = (@($DomainServices | Where-Object { $null -ne $_ }).Count -gt 0)

    $model = 'unknown'
    if ($entraCount -gt 0 -and $addsCount -gt 0) {
        $model = 'mixed'
    } elseif ($addsCount -gt 0) {
        if ($hybridCount -gt 0) {
            $model = 'hybrid-entra'
        } elseif ($entraDsDetected) {
            $model = 'entra-ds'
        } else {
            $model = 'adds'
        }
    } elseif ($entraCount -gt 0) {
        $model = 'entra-id'
    }

    return [ordered]@{
        joinModel       = $model
        entraCount      = [int]$entraCount
        addsCount       = [int]$addsCount
        hybridCount     = [int]$hybridCount
        entraDsDetected = [bool]$entraDsDetected
    }
}

function Get-AvdConnectivityTopology {
    <#
    .SYNOPSIS
        Classifies VNet egress topology across Standalone, HubPeered, VirtualWan, ExpressRoute, AzureFirewallDirect, DefaultOutbound, and Custom.
    #>
    [CmdletBinding()]
    param(
        $Vnet,
        [object[]]$HostSubnets = @(),
        [object[]]$RouteTables = @(),
        [object[]]$VirtualHubs = @(),
        [object[]]$ExpressRouteCircuits = @(),
        [object[]]$AzureFirewalls = @()
    )

    if ($null -eq $Vnet) {
        return [ordered]@{
            connectivityMode = 'Unknown'
            prefixCount      = 0
            multiPrefix      = $false
            primaryPrefix    = ''
            hasCustomDns     = $false
        }
    }

    $vnetId = "$(Get-RebuildValue $Vnet 'id' '')".ToLowerInvariant()
    $prefixes = @(Get-RebuildValue $Vnet 'properties.addressSpace.addressPrefixes' @() | Where-Object { $_ })
    $dnsServers = @(Get-RebuildValue $Vnet 'properties.dhcpOptions.dnsServers' @() | Where-Object { $_ })
    $peerings = @(Get-RebuildValue $Vnet 'properties.virtualNetworkPeerings' @())
    $rawSubnets = if (@($HostSubnets).Count -gt 0) { $HostSubnets } else { Get-RebuildValue $Vnet 'properties.subnets' @() }
    $subnets = @($rawSubnets | Where-Object { $null -ne $_ })

    $natCount = @($subnets | Where-Object { $null -ne (Get-RebuildValue $_ 'properties.natGateway.id') }).Count
    $rtIds = @($subnets | ForEach-Object { "$(Get-RebuildValue $_ 'properties.routeTable.id' '')".ToLowerInvariant() } | Where-Object { $_ })
    $defaultVaRoutes = @($RouteTables | Where-Object {
            $rtIds -contains "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant()
        } | ForEach-Object {
            @(Get-RebuildValue $_ 'properties.routes' @()) | Where-Object {
                "$(Get-RebuildValue $_ 'properties.addressPrefix' '')" -eq '0.0.0.0/0' -and
                "$(Get-RebuildValue $_ 'properties.nextHopType' '')" -eq 'VirtualAppliance'
            }
        })

    $vwanLinked = $false
    foreach ($vh in @($VirtualHubs | Where-Object { $null -ne $_ })) {
        $vhJson = ($vh | ConvertTo-Json -Depth 8 -Compress).ToLowerInvariant()
        if ($vnetId -and $vhJson.Contains($vnetId)) { $vwanLinked = $true; break }
    }
    if (-not $vwanLinked) {
        $vwanLinked = (@($VirtualHubs | Where-Object { $null -ne $_ }).Count -gt 0 -and $peerings.Count -eq 0 -and $natCount -eq 0 -and $defaultVaRoutes.Count -eq 0)
    }

    $erLinked = (@($ExpressRouteCircuits | Where-Object { $null -ne $_ }).Count -gt 0)
    if (-not $erLinked) {
        foreach ($s in $subnets) {
            if ("$(Get-RebuildValue $s 'name' '')" -ieq 'GatewaySubnet') { $erLinked = $true; break }
        }
    }

    $fwInVnet = $false
    foreach ($fw in @($AzureFirewalls | Where-Object { $null -ne $_ })) {
        $fwJson = ($fw | ConvertTo-Json -Depth 8 -Compress).ToLowerInvariant()
        if ($vnetId -and $fwJson.Contains($vnetId)) { $fwInVnet = $true; break }
    }

    $explicitNoDefault = (@($subnets | Where-Object { (Get-RebuildValue $_ 'properties.defaultOutboundAccess') -eq $false }).Count -eq $subnets.Count -and $subnets.Count -gt 0)

    $mode = 'Custom'
    if ($subnets.Count -gt 0 -and $natCount -eq $subnets.Count) {
        $mode = 'Standalone'
    } elseif ($vwanLinked) {
        $mode = 'VirtualWan'
    } elseif ($defaultVaRoutes.Count -gt 0 -and $peerings.Count -gt 0) {
        $mode = 'HubPeered'
    } elseif ($defaultVaRoutes.Count -gt 0 -and $fwInVnet) {
        $mode = 'AzureFirewallDirect'
    } elseif ($erLinked -and $defaultVaRoutes.Count -eq 0 -and $natCount -eq 0) {
        $mode = 'ExpressRoute'
    } elseif (-not $explicitNoDefault -and $defaultVaRoutes.Count -eq 0 -and $natCount -eq 0 -and $peerings.Count -eq 0) {
        $mode = 'DefaultOutbound'
    }

    return [ordered]@{
        connectivityMode = $mode
        prefixCount      = [int]$prefixes.Count
        multiPrefix      = ($prefixes.Count -gt 1)
        primaryPrefix    = $(if ($prefixes.Count -gt 0) { "$($prefixes[0])" } else { '' })
        hasCustomDns     = ($dnsServers.Count -gt 0)
    }
}

function Test-AnySignatureRuleMatch {
    param(
        [Parameter(Mandatory)]$Rule,
        [Parameter(Mandatory)][hashtable]$Rows
    )
    $kind = "$(Get-RebuildValue $Rule 'matchKind' '')"
    $match = Get-RebuildValue $Rule 'match'
    switch ($kind) {
        'resource-type' {
            $rt = "$(Get-RebuildValue $match 'resourceType' '')".ToLowerInvariant()
            return ($Rows.ContainsKey($rt) -and @($Rows[$rt] | Where-Object { $null -ne $_ }).Count -gt 0)
        }
        'marketplace-plan' {
            $pubPat = "$(Get-RebuildValue $match 'publisherPattern' '')"
            $prodPat = "$(Get-RebuildValue $match 'productPattern' '')"
            foreach ($typeKey in @($Rows.Keys)) {
                foreach ($row in @($Rows[$typeKey] | Where-Object { $null -ne $_ })) {
                    $planPub = "$(Get-RebuildValue $row 'plan.publisher' '')"
                    $planProd = "$(Get-RebuildValue $row 'plan.product' '')"
                    if ($planPub -and $planPub -match "(?i)$pubPat" -and $planProd -match "(?i)$prodPat") { return $true }
                    $imgPub = "$(Get-RebuildValue $row 'properties.storageProfile.imageReference.publisher' '')"
                    $imgOffer = "$(Get-RebuildValue $row 'properties.storageProfile.imageReference.offer' '')"
                    if ($imgPub -and $imgPub -match "(?i)$pubPat" -and $imgOffer -match "(?i)$prodPat") { return $true }
                }
            }
            return $false
        }
        'extension' {
            $typePat = "$(Get-RebuildValue $match 'typePattern' '')"
            foreach ($extKey in @('microsoft.compute/virtualmachines/extensions', 'microsoft.hybridcompute/machines/extensions')) {
                if (-not $Rows.ContainsKey($extKey)) { continue }
                foreach ($ext in @($Rows[$extKey] | Where-Object { $null -ne $_ })) {
                    $et = "$(Get-RebuildValue $ext 'properties.type' '')"
                    if (-not $et) { $et = "$(Get-RebuildValue $ext 'name' '')" }
                    if ($et -and $et -match "(?i)$typePat") { return $true }
                }
            }
            return $false
        }
        'tag-key-prefix' {
            $prefix = "$(Get-RebuildValue $match 'keyPrefix' '')"
            foreach ($typeKey in @($Rows.Keys)) {
                foreach ($row in @($Rows[$typeKey] | Where-Object { $null -ne $_ })) {
                    foreach ($tk in (Get-AnyTagKeys $row)) {
                        if ($tk.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
                    }
                }
            }
            return $false
        }
        'tag-key-set' {
            $reqKeys = @(Get-RebuildValue $match 'requiredKeys' @())
            if ($reqKeys.Count -eq 0) { return $false }
            foreach ($typeKey in @($Rows.Keys)) {
                foreach ($row in @($Rows[$typeKey] | Where-Object { $null -ne $_ })) {
                    $rowKeys = @(Get-AnyTagKeys $row | ForEach-Object { $_.ToLowerInvariant() })
                    $missing = $false
                    foreach ($rk in $reqKeys) {
                        if ($rowKeys -notcontains "$rk".ToLowerInvariant()) { $missing = $true; break }
                    }
                    if (-not $missing) { return $true }
                }
            }
            return $false
        }
    }
    return $false
}

function Get-AvdManagementPlaneClassification {
    <#
    .SYNOPSIS
        Classifies AVD and third-party VDI management planes and overlays from Resource Graph rows.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Rows,
        $Signatures = $null
    )
    if ($null -eq $Signatures) {
        $Signatures = Get-AvdVendorSignatures
    }
    $hits = @{}
    foreach ($rule in @(Get-RebuildValue $Signatures 'rules' @())) {
        if (-not (Test-AnySignatureRuleMatch -Rule $rule -Rows $Rows)) { continue }
        $vendor = "$(Get-RebuildValue $rule 'vendor' '')"
        $role = "$(Get-RebuildValue $rule 'role' '')"
        $conf = "$(Get-RebuildValue $rule 'confidence' '')"
        $key = "$vendor|$role"
        if (-not $hits.ContainsKey($key) -or $script:ConfidenceRank[$conf] -gt $script:ConfidenceRank[$hits[$key].confidence]) {
            $hits[$key] = [ordered]@{
                vendor     = $vendor
                role       = $role
                confidence = $conf
            }
        }
    }
    $orderedKeys = @($hits.Keys | Sort-Object)
    return @($orderedKeys | ForEach-Object { $hits[$_] })
}

function ConvertTo-AvdClusterBand {
    <#
    .SYNOPSIS
        Maps a VDI cluster host count to a privacy-preserving band, enforcing the Decision 0035 estate floor (>= 3-9).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Count,
        [ValidateSet('lab', 'sandbox', 'estate')][string]$Source = 'lab'
    )
    if ($Count -lt 1) {
        throw "Cluster host count must be at least 1 (got $Count)."
    }
    if ($Source -eq 'estate' -and $Count -lt 3) {
        throw "Estate small-cell privacy floor requires clusterHostsBand >= '3-9' (got count $Count)."
    }
    if ($Count -le 2) { return '1-2' }
    if ($Count -le 9) { return '3-9' }
    if ($Count -le 25) { return '10-25' }
    if ($Count -le 100) { return '26-100' }
    return '100+'
}

function Get-AvdVdiClusterSummary {
    <#
    .SYNOPSIS
        Discovers Tier B non-AVD VDI VM/VMSS and Azure Local clusters without misclassifying ordinary IaaS VMs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Rows,
        [string]$PseudonymKey = 'offline-default-key',
        [ValidateSet('lab', 'sandbox', 'estate')][string]$Source = 'lab',
        $Signatures = $null
    )
    if ($null -eq $Signatures) {
        $Signatures = Get-AvdVendorSignatures
    }

    $nativeVmIds = @{}
    if ($Rows.ContainsKey('microsoft.desktopvirtualization/hostpools/sessionhosts')) {
        foreach ($sh in @($Rows['microsoft.desktopvirtualization/hostpools/sessionhosts'] | Where-Object { $null -ne $_ })) {
            $rid = "$(Get-RebuildValue $sh 'properties.resourceId' '')".ToLowerInvariant()
            if ($rid) { $nativeVmIds[$rid] = $true }
        }
    }

    $extByVm = @{}
    foreach ($extKey in @('microsoft.compute/virtualmachines/extensions', 'microsoft.hybridcompute/machines/extensions')) {
        if (-not $Rows.ContainsKey($extKey)) { continue }
        foreach ($ext in @($Rows[$extKey] | Where-Object { $null -ne $_ })) {
            $eid = "$(Get-RebuildValue $ext 'id' '')".ToLowerInvariant()
            $owner = if ($eid -match '^(.*)/extensions/') { $Matches[1] } else { '' }
            if (-not $owner) { continue }
            if (-not $extByVm.ContainsKey($owner)) { $extByVm[$owner] = @() }
            $extByVm[$owner] += , $ext
        }
    }

    $hciParentMachineIds = @{}
    if ($Rows.ContainsKey('microsoft.azurestackhci/virtualmachineinstances')) {
        foreach ($vmi in @($Rows['microsoft.azurestackhci/virtualmachineinstances'] | Where-Object { $null -ne $_ })) {
            $vmiId = "$(Get-RebuildValue $vmi 'id' '')".ToLowerInvariant()
            if ($vmiId -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)/providers/microsoft\.azurestackhci/virtualmachineinstances') {
                $hciParentMachineIds[$Matches[1]] = $true
            }
        }
    }

    $clusters = @{}
    $unattributed = 0
    $computeTypes = @(
        @{ Type = 'microsoft.compute/virtualmachines'; Placement = 'azure' },
        @{ Type = 'microsoft.compute/virtualmachinescalesets'; Placement = 'azure' },
        @{ Type = 'microsoft.azurestackhci/virtualmachineinstances'; Placement = 'azure-local' },
        @{ Type = 'microsoft.hybridcompute/machines'; Placement = 'avd-hybrid' }
    )

    foreach ($ct in $computeTypes) {
        if (-not $Rows.ContainsKey($ct.Type)) { continue }
        foreach ($vm in @($Rows[$ct.Type] | Where-Object { $null -ne $_ })) {
            $vmId = "$(Get-RebuildValue $vm 'id' '')".ToLowerInvariant()
            if ($vmId -and $nativeVmIds.ContainsKey($vmId)) { continue }
            if ($ct.Type -eq 'microsoft.hybridcompute/machines' -and $vmId -and $hciParentMachineIds.ContainsKey($vmId)) { continue }
            if ($ct.Type -eq 'microsoft.azurestackhci/virtualmachineinstances' -and $vmId -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)/providers/microsoft\.azurestackhci/virtualmachineinstances') {
                $parentMachineId = $Matches[1]
                if ($nativeVmIds.ContainsKey($parentMachineId)) { continue }
            }

            $vmExts = @()
            if ($vmId -and $extByVm.ContainsKey($vmId)) { $vmExts = @($extByVm[$vmId]) }
            if ($ct.Type -eq 'microsoft.azurestackhci/virtualmachineinstances' -and @($vmExts).Count -eq 0 -and $vmId -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)/providers/microsoft\.azurestackhci/virtualmachineinstances') {
                $parentMachineId = $Matches[1]
                if ($extByVm.ContainsKey($parentMachineId)) { $vmExts = @($extByVm[$parentMachineId]) }
            }
            $unitExtKey = if ($ct.Type -in @('microsoft.hybridcompute/machines', 'microsoft.azurestackhci/virtualmachineinstances')) {
                'microsoft.hybridcompute/machines/extensions'
            } else {
                'microsoft.compute/virtualmachines/extensions'
            }
            $unitRows = @{
                $ct.Type    = @($vm)
                $unitExtKey = @($vmExts)
            }
            $unitPlanes = @(Get-AvdManagementPlaneClassification -Rows $unitRows -Signatures $Signatures | Where-Object {
                    $script:NonAvdBrokerVendors -contains $_.vendor
                })
            if ($unitPlanes.Count -eq 0) {
                $unattributed++
                continue
            }

            $parts = $vmId -split '/'
            $rgScope = if ($parts.Count -ge 5) { ($parts[0..4] -join '/') } else { 'unknown-rg' }
            $loc = "$(Get-RebuildValue $vm 'location' 'unknown')".ToLowerInvariant()
            $clusterKey = "$rgScope|$loc"
            if (-not $clusters.ContainsKey($clusterKey)) {
                $clusters[$clusterKey] = @{
                    id          = Get-AnyHmacPseudonym -Prefix 'vdi' -InputText $clusterKey -Key $PseudonymKey
                    region      = $loc
                    placements  = @{}
                    vmSizes     = [ordered]@{}
                    extensions  = @()
                    planes      = @{}
                    count       = 0
                }
            }
            $c = $clusters[$clusterKey]
            $c.count++
            $c.placements[$ct.Placement] = $true
            $c.extensions += $vmExts
            $size = "$(Get-RebuildValue $vm 'properties.hardwareProfile.vmSize' '')"
            if (-not $size) { $size = "$(Get-RebuildValue $vm 'sku.name' 'unknown')" }
            if (-not $c.vmSizes.Contains($size)) { $c.vmSizes[$size] = 0 }
            $c.vmSizes[$size]++
            foreach ($p in $unitPlanes) {
                $pk = "$($p.vendor)|$($p.role)"
                if (-not $c.planes.ContainsKey($pk) -or $script:ConfidenceRank[$p.confidence] -gt $script:ConfidenceRank[$c.planes[$pk].confidence]) {
                    $c.planes[$pk] = $p
                }
            }
        }
    }

    $resultClusters = @()
    foreach ($ck in @($clusters.Keys | Sort-Object)) {
        $c = $clusters[$ck]
        $placement = if ($c.placements.Count -gt 1) { 'mixed' } else { @($c.placements.Keys)[0] }
        $join = (Get-AvdJoinModel -Extensions $c.extensions).joinModel
        $band = ConvertTo-AvdClusterBand -Count $c.count -Source $Source
        $orderedPlaneKeys = @($c.planes.Keys | Sort-Object)
        $resultClusters += [ordered]@{
            id               = $c.id
            hostPlacement    = $placement
            region           = $c.region
            joinModel        = $join
            clusterHostsBand = $band
            vmSizes          = $c.vmSizes
            managementPlanes = @($orderedPlaneKeys | ForEach-Object { $c.planes[$_] })
        }
    }

    return [ordered]@{
        vdiClusters         = $resultClusters
        unattributedVmCount = [int]$unattributed
    }
}

function Get-AvdAnyEstateProfile {
    <#
    .SYNOPSIS
        Builds a unified, zero-PII any-estate profile across native AVD pools, Tier B VDI clusters, and management planes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Rows,
        [object[]]$EntraDevices = @(),
        [string]$PseudonymKey = 'offline-default-key',
        [ValidateSet('lab', 'sandbox', 'estate')][string]$Source = 'lab',
        $Signatures = $null
    )
    if ($null -eq $Signatures) {
        $Signatures = Get-AvdVendorSignatures
    }

    $planes = @(Get-AvdManagementPlaneClassification -Rows $Rows -Signatures $Signatures)
    $tierB = Get-AvdVdiClusterSummary -Rows $Rows -PseudonymKey $PseudonymKey -Source $Source -Signatures $Signatures

    $hostPools = @(if ($Rows.ContainsKey('microsoft.desktopvirtualization/hostpools')) { @($Rows['microsoft.desktopvirtualization/hostpools']) } else { @() })
    $sessionHosts = @(if ($Rows.ContainsKey('microsoft.desktopvirtualization/hostpools/sessionhosts')) { @($Rows['microsoft.desktopvirtualization/hostpools/sessionhosts']) } else { @() })
    $allExts = @(
        if ($Rows.ContainsKey('microsoft.compute/virtualmachines/extensions')) { @($Rows['microsoft.compute/virtualmachines/extensions']) }
        if ($Rows.ContainsKey('microsoft.hybridcompute/machines/extensions')) { @($Rows['microsoft.hybridcompute/machines/extensions']) }
    )
    $allVms = @(if ($Rows.ContainsKey('microsoft.compute/virtualmachines')) { @($Rows['microsoft.compute/virtualmachines']) } else { @() })
    $allNics = @(if ($Rows.ContainsKey('microsoft.network/networkinterfaces')) { @($Rows['microsoft.network/networkinterfaces']) } else { @() })
    $allVnets = @(if ($Rows.ContainsKey('microsoft.network/virtualnetworks')) { @($Rows['microsoft.network/virtualnetworks']) } else { @() })
    $allRts = @(if ($Rows.ContainsKey('microsoft.network/routetables')) { @($Rows['microsoft.network/routetables']) } else { @() })
    $allHubs = @(if ($Rows.ContainsKey('microsoft.network/virtualhubs')) { @($Rows['microsoft.network/virtualhubs']) } else { @() })
    $allEr = @(if ($Rows.ContainsKey('microsoft.network/expressroutecircuits')) { @($Rows['microsoft.network/expressroutecircuits']) } else { @() })
    $allFw = @(if ($Rows.ContainsKey('microsoft.network/azurefirewalls')) { @($Rows['microsoft.network/azurefirewalls']) } else { @() })
    $allDs = @(if ($Rows.ContainsKey('microsoft.aad/domainservices')) { @($Rows['microsoft.aad/domainservices']) } else { @() })

    $nativePools = @()
    foreach ($hp in $hostPools) {
        $hpId = "$(Get-RebuildValue $hp 'id' '')".ToLowerInvariant()
        $poolHosts = @($sessionHosts | Where-Object { "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant().StartsWith("$hpId/") })
        $vmIds = @($poolHosts | ForEach-Object { "$(Get-RebuildValue $_ 'properties.resourceId' '')".ToLowerInvariant() } | Where-Object { $_ })
        $poolExts = @($allExts | Where-Object { $eid = "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant(); @($vmIds | Where-Object { $eid.StartsWith("$_/") }).Count -gt 0 })
        $poolVms = @($allVms | Where-Object { $vmIds -contains "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant() })
        $nicIds = @($poolVms | ForEach-Object { @(Get-RebuildValue $_ 'properties.networkProfile.networkInterfaces' @()) | ForEach-Object { "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant() } })
        $poolNics = @($allNics | Where-Object { $nicIds -contains "$(Get-RebuildValue $_ 'id' '')".ToLowerInvariant() })
        $subnetIds = @($poolNics | ForEach-Object { @(Get-RebuildValue $_ 'properties.ipConfigurations' @()) | ForEach-Object { "$(Get-RebuildValue $_ 'properties.subnet.id' '')".ToLowerInvariant() } } | Where-Object { $_ } | Sort-Object -Unique)
        $vnet = $null; $hostSubnets = @()
        foreach ($v in $allVnets) {
            foreach ($s in @(Get-RebuildValue $v 'properties.subnets' @())) {
                if ($subnetIds -contains "$(Get-RebuildValue $s 'id' '')".ToLowerInvariant()) { $vnet = $v; $hostSubnets += , $s }
            }
        }
        $join = Get-AvdJoinModel -Extensions $poolExts -EntraDevices $EntraDevices -DomainServices $allDs -VmIds $vmIds
        $conn = Get-AvdConnectivityTopology -Vnet $vnet -HostSubnets $hostSubnets -RouteTables $allRts -VirtualHubs $allHubs -ExpressRouteCircuits $allEr -AzureFirewalls $allFw
        $nativePools += [ordered]@{
            id               = Get-AnyHmacPseudonym -Prefix 'hp' -InputText $hpId -Key $PseudonymKey
            region           = "$(Get-RebuildValue $hp 'location' 'unknown')".ToLowerInvariant()
            joinModel        = $join.joinModel
            connectivityMode = $conn.connectivityMode
            multiPrefix      = $conn.multiPrefix
            hasCustomDns     = $conn.hasCustomDns
        }
    }

    return [ordered]@{
        schema              = 'avd-current-state-any-estate/v1'
        managementPlanes    = $planes
        nativeHostPools     = $nativePools
        vdiClusters         = $tierB.vdiClusters
        unattributedVmCount = $tierB.unattributedVmCount
    }
}

Export-ModuleMember -Function Get-AvdVendorSignatures, Get-AvdJoinModel, Get-AvdConnectivityTopology,
    Get-AvdManagementPlaneClassification, ConvertTo-AvdClusterBand, Get-AvdVdiClusterSummary, Get-AvdAnyEstateProfile
