<#
    Rebuild-fidelity reads for the collector (docs/rebuild-fidelity-spec.md).

    Read-only community tool, provided as is without warranty (MIT License,
    see LICENSE); not affiliated with the author's employer or Microsoft.

    Pure functions over data, so they test offline: the scope file, Resource Graph query text, the
    never-collect scrubber and its final scan, and the mapping from saved Resource Graph rows to the
    collector's existing dataset columns. The two Invoke- functions page through Resource Graph and REST
    through an invoker script block the caller supplies (Invoke-AzRestMethod in the collector, a fake in
    the tests); they never call Azure themselves. Windows PowerShell 5.1 and PowerShell 7.
#>

Set-StrictMode -Version Latest

$script:Tables = @('resources', 'resourcecontainers', 'desktopvirtualizationresources', 'insightsresources',
    'recoveryservicesresources', 'authorizationresources', 'policyresources', 'securityresources', 'advisorresources')

# Property names whose values are never written, even to the private package (spec section 5.2). The key
# stays, with a marker, so a rebuild knows a secret existed there and has to be recreated (section 5.3).
$script:SecretNames = @('token', 'registrationToken', 'primaryKey', 'secondaryKey', 'primaryConnectionString',
    'secondaryConnectionString', 'connectionString', 'accessKeys', 'protectedSettings', 'protectedParameters',
    'adminPassword', 'password', 'sasToken', 'sasUri', 'sasUrl', 'sharedKey', 'storageAccountKey',
    'secret', 'authorizationKey', 'serviceKey')

$script:SecretPatterns = [ordered]@{
    'signed URL'          = 'sig=[A-Za-z0-9%/+=]{16,}'
    'JWT'                 = 'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.'
    'account key'         = '(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{86}==(?![A-Za-z0-9+/=])'
    'connection string'   = '(?i)(AccountKey|SharedAccessKey|SharedAccessSignature)='
}

function Get-RebuildValue {
    <#
    .SYNOPSIS
        StrictMode-safe read of a dotted path from a row (PSCustomObject or dictionary). ARM omits
        empty properties, so a missing segment returns the default instead of throwing.
    #>
    param($InputObject, [string]$Path, $Default = $null)
    $current = $InputObject
    foreach ($segment in ($Path -split '\.')) {
        if ($null -eq $current) { return $Default }
        if ($current -is [System.Collections.IDictionary]) {
            if (-not $current.Contains($segment)) { return $Default }
            $current = $current[$segment]
        } else {
            $prop = $current.PSObject.Properties[$segment]
            if ($null -eq $prop) { return $Default }
            $current = $prop.Value
        }
    }
    if ($null -eq $current) { return $Default }
    return $current
}

function Get-RebuildScope {
    <#
    .SYNOPSIS Reads and checks rebuild/scope.json: known tables, unique types, a REST path per read.
    #>
    param([Parameter(Mandatory)] [string]$Path)
    $scope = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($scope.schema -ne 'avd-current-state-rebuild-scope/v1') { throw "Unknown rebuild scope schema '$($scope.schema)'." }
    $seen = @{}
    foreach ($t in @($scope.resourceGraph)) {
        if ($script:Tables -notcontains $t.table) { throw "Unknown Resource Graph table '$($t.table)'." }
        if ($t.type -cne $t.type.ToLowerInvariant()) { throw "Resource type '$($t.type)' must be lowercase." }
        if ($seen.ContainsKey($t.type)) { throw "Resource type '$($t.type)' is listed twice." }
        if (@($t.serves | Where-Object { $_ }).Count -eq 0) { throw "Resource type '$($t.type)' serves nothing." }
        $seen[$t.type] = $true
    }
    foreach ($r in @($scope.rest)) {
        if ($r.path -notmatch '^\{id\}/') { throw "REST read '$($r.name)' must start at '{id}/'." }
        if ($r.apiVersion -notmatch '^\d{4}-\d{2}-\d{2}(-preview)?$') { throw "REST read '$($r.name)' has no API version." }
        foreach ($p in @($r.parentTypes)) {
            if ($p -ne 'subscription' -and -not $seen.ContainsKey($p)) { throw "REST read '$($r.name)' hangs off '$p', which the scope doesn't read." }
        }
    }
    $planes = Get-RebuildValue $scope 'planes'
    if ($null -ne $planes) {
        foreach ($prop in $planes.PSObject.Properties) {
            $planeDef = $prop.Value
            foreach ($perm in @(Get-RebuildValue $planeDef 'permissions' @())) {
                if ("$perm" -match '(\.ReadWrite(\.|$)|\.Write(\.|$)|\.Manage(\.|$)|Directory\.AccessAsUser\.All)') {
                    throw "Plane '$($prop.Name)' requests write permission '$perm'."
                }
            }
            foreach ($call in @(Get-RebuildValue $planeDef 'calls' @())) {
                if ("$($call.method)" -notin @('GET', 'SELECT/PROJECT', 'Get-*', 'list')) {
                    throw "Plane '$($prop.Name)' has non-read method '$($call.method)'."
                }
            }
        }
    }
    return $scope
}

function Resolve-AvdPlanes {
    <#
    .SYNOPSIS
        Expands -Planes ('all' or a subset) into the canonical five-plane order.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    param([string[]]$Planes = @('all'))
    $canonical = @('azure', 'entra', 'intune', 'm365', 'power-platform')
    $lower = @($Planes | Where-Object { $_ } | ForEach-Object { "$_".ToLowerInvariant() })
    if ($lower.Count -eq 0 -or $lower -contains 'all') { return $canonical }
    foreach ($p in $lower) {
        if ($canonical -notcontains $p) { throw "Unknown control plane '$p'." }
    }
    return @($canonical | Where-Object { $lower -contains $_ })
}

function Test-AvdReadOnlyToken {
    <#
    .SYNOPSIS
        Runtime read-only guard: inspects a JWT access token's scp and roles claims and refuses to run
        on missing/malformed tokens, empty claims, write-capable scopes, or non-allowlisted scopes.
    #>
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Token = '',
        [Parameter()]
        [string[]]$AllowedScopes = @(
            'Group.Read.All', 'Policy.Read.All', 'Application.Read.All',
            'Directory.Read.All', 'RoleManagement.Read.Directory',
            'DeviceManagementConfiguration.Read.All',
            'DeviceManagementManagedDevices.Read.All',
            'DeviceManagementServiceConfig.Read.All',
            'CloudPC.Read.All', 'Organization.Read.All',
            'SharePointTenantSettings.Read.All',
            'openid', 'profile', 'email', 'offline_access', 'User.Read'
        )
    )
    if ([string]::IsNullOrWhiteSpace($Token)) {
        throw 'Read-only guard failed: bearer token is missing or empty.'
    }
    $parts = $Token.Trim() -split '\.'
    if ($parts.Count -ne 3 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1]) -or [string]::IsNullOrWhiteSpace($parts[2])) {
        throw 'Read-only guard failed: malformed JWT bearer token.'
    }
    $payloadB64 = $parts[1].Replace('-', '+').Replace('_', '/')
    switch ($payloadB64.Length % 4) {
        0 { }
        2 { $payloadB64 += '==' }
        3 { $payloadB64 += '=' }
        default { throw 'Read-only guard failed: malformed JWT bearer token.' }
    }
    try {
        $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payloadB64))
        $claims = $json | ConvertFrom-Json -ErrorAction Stop
    } catch {
        throw 'Read-only guard failed: malformed JWT bearer token.'
    }
    if ($null -eq $claims) {
        throw 'Read-only guard failed: malformed JWT bearer token.'
    }
    $scopes = [System.Collections.Generic.List[string]]::new()
    $scp = Get-RebuildValue $claims 'scp'
    if ($null -ne $scp) {
        if ($scp -is [string]) {
            foreach ($item in ($scp -split '\s+')) {
                if (-not [string]::IsNullOrWhiteSpace($item)) { $scopes.Add($item.Trim()) }
            }
        } else {
            foreach ($item in @($scp)) {
                if (-not [string]::IsNullOrWhiteSpace("$item")) { $scopes.Add("$item".Trim()) }
            }
        }
    }
    $roles = Get-RebuildValue $claims 'roles'
    if ($null -ne $roles) {
        if ($roles -is [string]) {
            foreach ($item in ($roles -split '\s+')) {
                if (-not [string]::IsNullOrWhiteSpace($item)) { $scopes.Add($item.Trim()) }
            }
        } else {
            foreach ($item in @($roles)) {
                if (-not [string]::IsNullOrWhiteSpace("$item")) { $scopes.Add("$item".Trim()) }
            }
        }
    }
    if ($scopes.Count -eq 0) {
        throw 'Read-only guard failed: JWT contains no scopes or application roles.'
    }
    $allowedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($a in @($AllowedScopes)) {
        if (-not [string]::IsNullOrWhiteSpace("$a")) { [void]$allowedSet.Add("$a".Trim()) }
    }
    foreach ($s in $scopes) {
        if ($s -match '(?i)(\.ReadWrite(\.|$)|\.Write(\.|$)|\.Manage(\.|$)|^Directory\.AccessAsUser\.All$)') {
            throw "Refusing token with write-capable scope or role '$s'. Only read-only (.Read.All) scopes are permitted."
        }
        if (-not $allowedSet.Contains($s)) {
            throw "Read-only guard failed: scope or role '$s' is not in the read-only allowlist."
        }
    }
    return $true
}

function Assert-AvdReadOnlyMgContext {
    <#
    .SYNOPSIS
        Runtime read-only guard: asserts an active Microsoft.Graph context has non-empty Scopes
        within the read-only allowlist and refuses any write-capable scope.
    #>
    param(
        [Parameter()][object]$Context = $null,
        [Parameter()][string[]]$AllowedScopes = @(
            'Group.Read.All', 'Policy.Read.All', 'Application.Read.All',
            'Directory.Read.All', 'RoleManagement.Read.Directory',
            'DeviceManagementConfiguration.Read.All',
            'DeviceManagementManagedDevices.Read.All',
            'DeviceManagementServiceConfig.Read.All',
            'CloudPC.Read.All', 'Organization.Read.All',
            'SharePointTenantSettings.Read.All',
            'openid', 'profile', 'email', 'offline_access', 'User.Read'
        )
    )
    if ($null -eq $Context) {
        throw 'Read-only guard failed: Microsoft.Graph context is missing.'
    }
    $rawScopes = Get-RebuildValue $Context 'Scopes'
    $scopes = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $rawScopes) {
        if ($rawScopes -is [string]) {
            foreach ($item in ($rawScopes -split '\s+')) {
                if (-not [string]::IsNullOrWhiteSpace($item)) { $scopes.Add($item.Trim()) }
            }
        } else {
            foreach ($item in @($rawScopes)) {
                if (-not [string]::IsNullOrWhiteSpace("$item")) { $scopes.Add("$item".Trim()) }
            }
        }
    }
    if ($scopes.Count -eq 0) {
        throw 'Read-only guard failed: Microsoft.Graph context contains no scopes.'
    }
    $allowedSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($a in @($AllowedScopes)) {
        if (-not [string]::IsNullOrWhiteSpace("$a")) { [void]$allowedSet.Add("$a".Trim()) }
    }
    foreach ($s in $scopes) {
        if ($s -match '(?i)(\.ReadWrite(\.|$)|\.Write(\.|$)|\.Manage(\.|$)|^Directory\.AccessAsUser\.All$)') {
            throw "Refusing Microsoft.Graph context with write-capable scope '$s'. Only read-only scopes are permitted."
        }
        if (-not $allowedSet.Contains($s)) {
            throw "Read-only guard failed: Microsoft.Graph context scope '$s' is not in the read-only allowlist."
        }
    }
    return $true
}

function Resolve-AvdCloudEnvironment {
    <#
    .SYNOPSIS
        Loads the C26 cloud-environments.json map and returns the environment descriptor
        for 'commercial' or 'usgov'.
    #>
    param(
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud = 'commercial',
        [string]$Path = (Join-Path (Split-Path -Parent $PSScriptRoot) 'contracts/cloud-environments.json')
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Cloud environments contract (C26) not found at $Path"
    }
    $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $envObj = Get-RebuildValue $doc "clouds.$Cloud"
    if ($null -eq $envObj) {
        throw "Cloud '$Cloud' not defined in $Path"
    }
    if ($null -eq (Get-RebuildValue $envObj 'azure')) {
        $envObj | Add-Member -NotePropertyName 'azure' -NotePropertyValue ([pscustomobject]@{
            environmentName       = Get-RebuildValue $envObj 'azCloudName'
            armEndpoint           = Get-RebuildValue $envObj 'armEndpoint'
            storageEndpointSuffix = Get-RebuildValue $envObj 'storageEndpointSuffix'
            keyVaultDnsSuffix     = Get-RebuildValue $envObj 'keyVaultDnsSuffix'
        }) -Force
    }
    if ($null -eq (Get-RebuildValue $envObj 'entra')) {
        $envObj | Add-Member -NotePropertyName 'entra' -NotePropertyValue ([pscustomobject]@{
            environmentName = Get-RebuildValue $envObj 'entraEnvironment'
            loginEndpoint   = Get-RebuildValue $envObj 'loginEndpoint'
            graphEndpoint   = Get-RebuildValue $envObj 'graphEndpoint'
        }) -Force
    }
    return $envObj
}

function Resolve-AvdScopeUri {
    <#
    .SYNOPSIS
        Expands {armHost}, {graphHost}, {bapHost}, {dataverseSuffix}, and {logAnalyticsHost}
        tokens in a scope.json uriPattern using C26 cloud-environments.json.
    #>
    param(
        [Parameter(Mandatory)]
        [Alias('Uri')]
        [string]$UriPattern,
        [ValidateSet('commercial', 'usgov')][string]$Cloud = 'commercial',
        [string]$Org = ''
    )
    $envObj = Resolve-AvdCloudEnvironment -Cloud $Cloud
    $armHost   = ("$(Get-RebuildValue $envObj 'armEndpoint' 'https://management.azure.com')" -replace '^https?://', '').TrimEnd('/')
    $graphHost = ("$(Get-RebuildValue $envObj 'graphEndpoint' 'https://graph.microsoft.com')" -replace '^https?://', '').TrimEnd('/')
    $bapRaw    = Get-RebuildValue $envObj 'powerPlatform.bapEndpoint' (Get-RebuildValue $envObj 'bapEndpoint' 'https://api.bap.microsoft.com')
    $bapHost   = ("$bapRaw" -replace '^https?://', '').TrimEnd('/')
    $dvArr     = @(Get-RebuildValue $envObj 'powerPlatform.dataverseSuffixes' @())
    $dvRaw     = if ($dvArr.Count -gt 0 -and $dvArr[0]) { "$($dvArr[0])" } else { "$(Get-RebuildValue $envObj 'dataverseSuffix' 'crm.dynamics.com')" }
    $dvSuffix  = $dvRaw.TrimStart('.')
    $defaultLa = if ($Cloud -eq 'usgov') { 'api.loganalytics.us' } else { 'api.loganalytics.io' }
    $laHost    = ("$(Get-RebuildValue $envObj 'logAnalyticsApiHost' $defaultLa)" -replace '^https?://', '').TrimEnd('/')

    $resolved = $UriPattern -replace '\{armHost\}', $armHost `
        -replace '\{graphHost\}', $graphHost `
        -replace '\{bapHost\}', $bapHost `
        -replace '\{dataverseSuffix\}', $dvSuffix `
        -replace '\{logAnalyticsHost\}', $laHost
    if ($Org) {
        $resolved = $resolved -replace '\{org\}', $Org
    }
    return $resolved
}

function Get-AvdStateEntra {
    <#
    .SYNOPSIS
        Read-only Entra ID plane collector (Graph v1.0 groups, Conditional Access policies and named locations,
        servicePrincipals, subscribedSkus, and directory role definitions/assignments).
    #>
    param(
        [scriptblock]$Invoker = $null,
        [object]$Scope = $null,
        [string]$Token = '',
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud = 'commercial'
    )
    if ($PSBoundParameters.ContainsKey('Token')) {
        $null = Test-AvdReadOnlyToken -Token $Token
    }
    if ($null -eq $Invoker) {
        return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
    }
    $graphV1 = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}/v1.0' -Cloud $Cloud
    $endpoints = [ordered]@{
        groups                    = "$graphV1/groups"
        conditionalAccessPolicies = "$graphV1/identity/conditionalAccess/policies"
        servicePrincipals         = "$graphV1/servicePrincipals"
        subscribedSkus            = "$graphV1/subscribedSkus"
    }
    $optionalEndpoints = [ordered]@{
        namedLocations                 = "$graphV1/identity/conditionalAccess/namedLocations"
        authenticationStrengthPolicies = "$graphV1/policies/authenticationStrengthPolicies"
        oauth2PermissionGrants         = "$graphV1/oauth2PermissionGrants"
        applications                   = "$graphV1/applications"
        roleDefinitions                = "$graphV1/roleManagement/directory/roleDefinitions"
        roleAssignments                = "$graphV1/roleManagement/directory/roleAssignments"
    }
    $data = [ordered]@{}
    foreach ($k in $endpoints.Keys) {
        $r = Invoke-RebuildRestRead -Path $endpoints[$k] -Invoker $Invoker
        if ($r.Status -eq 'failed') {
            if ($r.Error -match 'HTTP (401|403)') {
                return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
            }
            return @{ Status = 'partial'; Reason = 'insufficient-scope'; Data = $data }
        }
        $data[$k] = @($r.Items)
    }
    foreach ($optKey in $optionalEndpoints.Keys) {
        $optRead = Invoke-RebuildRestRead -Path $optionalEndpoints[$optKey] -Invoker $Invoker
        $data[$optKey] = if ($optRead.Status -eq 'ok') { @($optRead.Items) } else { @() }
    }
    return @{
        Status                         = 'collected'
        Data                           = $data
        groups                         = $data['groups']
        conditionalAccessPolicies      = $data['conditionalAccessPolicies']
        namedLocations                 = $data['namedLocations']
        authenticationStrengthPolicies = $data['authenticationStrengthPolicies']
        oauth2PermissionGrants         = $data['oauth2PermissionGrants']
        applications                   = $data['applications']
        servicePrincipals              = $data['servicePrincipals']
        subscribedSkus                 = $data['subscribedSkus']
        roleDefinitions                = $data['roleDefinitions']
        roleAssignments                = $data['roleAssignments']
    }
}

function Get-AvdStateIntune {
    <#
    .SYNOPSIS
        Read-only Intune and Windows 365 plane collector (deviceManagement settings, MDM auto-enrollment,
        Settings Catalog policies + settings + assignments, assignmentFilters, managedDevices, and virtualEndpoint).
    #>
    param(
        [scriptblock]$Invoker = $null,
        [object]$Scope = $null,
        [string]$Token = '',
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud = 'commercial'
    )
    if ($PSBoundParameters.ContainsKey('Token')) {
        $null = Test-AvdReadOnlyToken -Token $Token
    }
    if ($null -eq $Invoker) {
        return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
    }
    $graphV1   = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}/v1.0' -Cloud $Cloud
    $graphBeta = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}/beta' -Cloud $Cloud
    $endpoints = [ordered]@{
        settings              = "$graphV1/deviceManagement/settings"
        mdmPolicies           = "$graphV1/policies/mobileDeviceManagementPolicies"
        configurationPolicies = "$graphBeta/deviceManagement/configurationPolicies"
        managedDevices        = "$graphV1/deviceManagement/managedDevices"
    }
    $optionalEndpoints = [ordered]@{
        assignmentFilters     = "$graphBeta/deviceManagement/assignmentFilters"
        cloudPcs              = "$graphV1/deviceManagement/virtualEndpoint/cloudPCs"
        provisioningPolicies  = "$graphV1/deviceManagement/virtualEndpoint/provisioningPolicies"
        userSettings          = "$graphV1/deviceManagement/virtualEndpoint/userSettings"
        onPremisesConnections = "$graphV1/deviceManagement/virtualEndpoint/onPremisesConnections"
    }
    $data = [ordered]@{}
    foreach ($k in $endpoints.Keys) {
        $r = Invoke-RebuildRestRead -Path $endpoints[$k] -Invoker $Invoker
        if ($r.Status -eq 'none' -and $k -eq 'settings') {
            return @{ Status = 'skipped'; Reason = 'no-license'; Data = @{} }
        }
        if ($r.Status -eq 'failed') {
            if ($r.Error -match 'HTTP (401|403)') {
                return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
            }
            return @{ Status = 'skipped'; Reason = 'no-license'; Data = @{} }
        }
        $data[$k] = @($r.Items)
    }
    foreach ($optKey in $optionalEndpoints.Keys) {
        $optRead = Invoke-RebuildRestRead -Path $optionalEndpoints[$optKey] -Invoker $Invoker
        $data[$optKey] = if ($optRead.Status -eq 'ok') { @($optRead.Items) } else { @() }
    }
    $policySettings = [System.Collections.Generic.List[object]]::new()
    $policyAssignments = [System.Collections.Generic.List[object]]::new()
    foreach ($pol in @($data['configurationPolicies'])) {
        $polId = "$(Get-RebuildValue $pol 'id' '')"
        if ([string]::IsNullOrWhiteSpace($polId)) { continue }
        $sRead = Invoke-RebuildRestRead -Path "$graphBeta/deviceManagement/configurationPolicies/$polId/settings" -Invoker $Invoker
        if ($sRead.Status -eq 'ok') {
            $policySettings.Add([pscustomobject]@{ policyId = $polId; items = @($sRead.Items) })
        }
        $aRead = Invoke-RebuildRestRead -Path "$graphBeta/deviceManagement/configurationPolicies/$polId/assignments" -Invoker $Invoker
        if ($aRead.Status -eq 'ok') {
            $policyAssignments.Add([pscustomobject]@{ policyId = $polId; items = @($aRead.Items) })
        }
    }
    $data['configurationPolicySettings']    = @($policySettings.ToArray())
    $data['configurationPolicyAssignments'] = @($policyAssignments.ToArray())
    return @{
        Status                         = 'collected'
        Data                           = $data
        managedDevices                 = $data['managedDevices']
        configurationPolicies          = $data['configurationPolicies']
        configurationPolicySettings    = $data['configurationPolicySettings']
        configurationPolicyAssignments = $data['configurationPolicyAssignments']
    }
}

function Get-AvdStateM365 {
    <#
    .SYNOPSIS
        Read-only Microsoft 365 plane collector (Intune Settings Catalog M365/OneDrive/Teams policies,
        organization profile, SharePoint tenant settings, and optional Teams VDI policy).
    #>
    param(
        [scriptblock]$Invoker = $null,
        [object]$Scope = $null,
        [scriptblock]$TeamsInvoker = $null,
        [string]$Token = '',
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud = 'commercial'
    )
    if ($PSBoundParameters.ContainsKey('Token')) {
        $null = Test-AvdReadOnlyToken -Token $Token
    }
    if ($null -eq $Invoker) {
        return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
    }
    $graphBeta = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}/beta' -Cloud $Cloud
    $graphV1   = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}/v1.0' -Cloud $Cloud
    $r = Invoke-RebuildRestRead -Path "$graphBeta/deviceManagement/configurationPolicies" -Invoker $Invoker
    if ($r.Status -eq 'failed') {
        if ($r.Error -match 'HTTP (401|403)') {
            return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
        }
        return @{ Status = 'skipped'; Reason = 'no-license'; Data = @{} }
    }
    $orgResp = Invoke-RebuildRestRead -Path "$graphV1/organization" -Invoker $Invoker
    $orgItems = if ($orgResp.Status -eq 'ok') { @($orgResp.Items) } else { @() }
    $spResp = Invoke-RebuildRestRead -Path "$graphV1/admin/sharepoint/settings" -Invoker $Invoker
    $spItems = if ($spResp.Status -eq 'ok') { @($spResp.Items) } else { @() }
    $data = [ordered]@{
        configurationPolicies = @($r.Items)
        organization          = $orgItems
        sharepointSettings    = $spItems
        teamsVdiPolicies      = @()
    }
    if ($null -eq $TeamsInvoker) {
        return @{ Status = 'partial'; Reason = 'teams-ps-unavailable'; Data = $data; configurationPolicies = $data['configurationPolicies']; organization = $data['organization']; sharepointSettings = $data['sharepointSettings'] }
    }
    try {
        $teams = @(& $TeamsInvoker 'Get-CsTeamsVdiPolicy')
        $data['teamsVdiPolicies'] = $teams
        return @{ Status = 'collected'; Data = $data; configurationPolicies = $data['configurationPolicies']; organization = $data['organization']; sharepointSettings = $data['sharepointSettings'] }
    } catch {
        return @{ Status = 'partial'; Reason = 'teams-ps-unavailable'; Data = $data; configurationPolicies = $data['configurationPolicies']; organization = $data['organization']; sharepointSettings = $data['sharepointSettings'] }
    }
}

function Get-AvdStatePowerPlatform {
    <#
    .SYNOPSIS
        Read-only Power Platform plane collector (BAP environments and DLP policies, plus Dataverse solutions/workflows).
    #>
    param(
        [scriptblock]$Invoker = $null,
        [object]$Scope = $null,
        [string]$SubscriptionId = '',
        [string]$Token = '',
        [ValidateSet('commercial', 'usgov')]
        [string]$Cloud = 'commercial'
    )
    if ($PSBoundParameters.ContainsKey('Token')) {
        $null = Test-AvdReadOnlyToken -Token $Token
    }
    if ($null -eq $Invoker) {
        return @{ Status = 'skipped'; Reason = 'bap-unavailable'; Data = @{} }
    }
    $envUri = Resolve-AvdScopeUri -UriPattern 'https://{bapHost}/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' -Cloud $Cloud
    $dlpUri = Resolve-AvdScopeUri -UriPattern 'https://{bapHost}/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies?api-version=2016-11-01' -Cloud $Cloud
    $envRead = Invoke-RebuildRestRead -Path $envUri -Invoker $Invoker
    if ($envRead.Status -eq 'failed') {
        if ($envRead.Error -match 'HTTP (401|403)') {
            return @{ Status = 'unconsented'; Reason = 'insufficient-scope'; Data = @{} }
        }
        return @{ Status = 'skipped'; Reason = 'bap-unavailable'; Data = @{} }
    }
    if ($envRead.Status -eq 'none') {
        return @{ Status = 'skipped'; Reason = 'bap-unavailable'; Data = @{} }
    }
    $dlpRead = Invoke-RebuildRestRead -Path $dlpUri -Invoker $Invoker
    $solutions = [System.Collections.Generic.List[object]]::new()
    $workflows = [System.Collections.Generic.List[object]]::new()
    foreach ($envItem in @($envRead.Items)) {
        $apiUrl = "$(Get-RebuildValue $envItem 'properties.linkedEnvironmentMetadata.instanceApiUrl' '')"
        if ([string]::IsNullOrWhiteSpace($apiUrl)) { continue }
        $baseUrl = $apiUrl.TrimEnd('/')
        $envName = "$(Get-RebuildValue $envItem 'name' '')"
        $solRead = Invoke-RebuildRestRead -Path "$baseUrl/api/data/v9.2/solutions" -Invoker $Invoker
        if ($solRead.Status -eq 'ok') {
            $solutions.Add([pscustomobject]@{ environmentName = $envName; instanceApiUrl = $baseUrl; items = @($solRead.Items) })
        }
        $wfRead = Invoke-RebuildRestRead -Path "$baseUrl/api/data/v9.2/workflows" -Invoker $Invoker
        if ($wfRead.Status -eq 'ok') {
            $workflows.Add([pscustomobject]@{ environmentName = $envName; instanceApiUrl = $baseUrl; items = @($wfRead.Items) })
        }
    }
    $data = [ordered]@{
        environments = @($envRead.Items)
        dlpPolicies  = $(if ($dlpRead.Status -eq 'ok') { @($dlpRead.Items) } else { @() })
        solutions    = @($solutions.ToArray())
        workflows    = @($workflows.ToArray())
    }
    return @{ Status = 'collected'; Data = $data; enterprisePolicies = @(); environments = $data['environments'] }
}

function Get-RebuildFileName {
    <#
    .SYNOPSIS microsoft.compute/virtualmachines/extensions -> microsoft.compute-virtualmachines-extensions.json
    #>
    param([Parameter(Mandatory)] [string]$Type)
    return ($Type.ToLowerInvariant() -replace '/', '-') + '.json'
}

function Get-RebuildQuery {
    <#
    .SYNOPSIS Resource Graph query for one type: whole objects, in a stable order.
    #>
    param([Parameter(Mandatory)] [string]$Table, [Parameter(Mandatory)] [string]$Type)
    if ($script:Tables -notcontains $Table) { throw "Unknown Resource Graph table '$Table'." }
    if ($Type -notmatch '^[a-z0-9./]+$') { throw "Unexpected resource type '$Type'." }
    return "$Table | where type =~ '$Type' | order by id asc"
}

function Get-RebuildRestPath {
    <#
    .SYNOPSIS Path of a REST read under one parent ID, with its API version.
    #>
    param([Parameter(Mandatory)] $Read, [Parameter(Mandatory)] [string]$ParentId)
    return ($Read.path -replace '\{id\}', $ParentId.TrimEnd('/')) + "?api-version=$($Read.apiVersion)"
}

function ConvertTo-RebuildSafeValue {
    # Recursive worker for ConvertTo-RebuildSafeObject; $Counter is a one-element array it increments.
    param($Node, [int[]]$Counter)
    if ($null -eq $Node) { return $null }
    if ($Node -is [string]) {
        if ($Node -match $script:SecretPatterns['signed URL']) { $Counter[0]++; return '[removed: signed URL]' }
        return $Node
    }
    if ($Node -is [System.ValueType]) { return $Node }
    # [pscustomobject] is an alias of [psobject], which -is matches for any wrapped value; test the real type.
    $isObject = $Node -is [System.Collections.IDictionary] -or $Node.GetType().FullName -eq 'System.Management.Automation.PSCustomObject'
    if (-not $isObject -and $Node -is [System.Collections.IEnumerable]) {
        $items = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Node) { $items.Add((ConvertTo-RebuildSafeValue -Node $item -Counter $Counter)) }
        return , $items.ToArray()
    }
    if ($isObject) {
        $names = @(if ($Node -is [System.Collections.IDictionary]) { $Node.Keys } else { $Node.PSObject.Properties | ForEach-Object { $_.Name } })
        $copy = [ordered]@{}
        foreach ($name in $names) {
            # Not an if-expression: its output would unroll a one-element array into a scalar.
            $value = $null
            if ($Node -is [System.Collections.IDictionary]) { $value = $Node[$name] } else { $value = $Node.PSObject.Properties[$name].Value }
            # A PSCustomObject stringifies to '', so emptiness is tested by type, not by "$value".
            $empty = $null -eq $value -or ($value -is [string] -and $value -eq '') -or ($value -is [array] -and $value.Count -eq 0)
            if ($script:SecretNames -contains "$name" -and -not $empty) {
                $Counter[0]++
                $copy["$name"] = '[removed]'
            } else {
                $copy["$name"] = ConvertTo-RebuildSafeValue -Node $value -Counter $Counter
            }
        }
        return [pscustomobject]$copy
    }
    return $Node
}

function ConvertTo-RebuildSafeObject {
    <#
    .SYNOPSIS
        Copies a row, replacing never-collect values with a marker (spec section 5.2). Returns
        @{ Object = <copy>; Removed = <count> }.
    #>
    param($InputObject)
    $counter = [int[]]@(0)
    $object = ConvertTo-RebuildSafeValue -Node $InputObject -Counter $counter
    return @{ Object = $object; Removed = $counter[0] }
}

function Get-RebuildSecretFinding {
    <#
    .SYNOPSIS The final scan: names of secret patterns found in text about to be written. Empty means clean.
    #>
    param([AllowEmptyString()] [string]$Text)
    $found = @()
    foreach ($k in $script:SecretPatterns.Keys) {
        if ($Text -match $script:SecretPatterns[$k]) { $found += $k }
    }
    return $found
}

function Get-RebuildRetryDelaySeconds {
    <#
    .SYNOPSIS
        Computes a clamped retry delay (seconds) for HTTP 429/503 responses, honoring Retry-After
        (integer seconds or HTTP date) when present and falling back to capped exponential backoff.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Exported helper name retained for caller/test compatibility.')]
    param(
        $Response,
        [int]$Attempt = 0,
        [int]$MaxDelaySeconds = 30
    )
    $cap = [math]::Max(1, $MaxDelaySeconds)
    $retryAfterRaw = $null
    $headers = Get-RebuildValue $Response 'Headers'
    if ($null -ne $headers) {
        if ($headers -is [System.Collections.IDictionary]) {
            foreach ($key in $headers.Keys) {
                if ("$key" -ieq 'Retry-After') { $retryAfterRaw = $headers[$key]; break }
            }
        } elseif ($headers -is [System.Net.Http.Headers.HttpHeaders]) {
            $vals = $null
            if ($headers.TryGetValues('Retry-After', [ref]$vals)) {
                $retryAfterRaw = @($vals) | Select-Object -First 1
            }
        } elseif ($null -ne $headers.PSObject) {
            foreach ($prop in $headers.PSObject.Properties) {
                if ($prop.Name -ieq 'Retry-After') { $retryAfterRaw = $prop.Value; break }
            }
        }
    }
    if ($retryAfterRaw -is [System.Collections.IEnumerable] -and -not ($retryAfterRaw -is [string])) {
        $retryAfterRaw = @($retryAfterRaw) | Select-Object -First 1
    }
    $rawText = if ($null -ne $retryAfterRaw) { "$retryAfterRaw".Trim() } else { '' }
    if ($rawText) {
        $parsedSeconds = 0
        if ([int]::TryParse($rawText, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSeconds) -and $parsedSeconds -gt 0) {
            return [math]::Min($cap, $parsedSeconds)
        }
        $parsedDate = [datetimeoffset]::MinValue
        if ([datetimeoffset]::TryParse($rawText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedDate)) {
            $delta = [int][math]::Ceiling(($parsedDate - [datetimeoffset]::UtcNow).TotalSeconds)
            if ($delta -gt 0) {
                return [math]::Min($cap, $delta)
            }
        }
    }
    $exp = [int][math]::Pow(2, [math]::Max(0, $Attempt))
    return [math]::Min($cap, $exp)
}

function Invoke-RebuildGraphQuery {
    <#
    .SYNOPSIS
        Pages a Resource Graph query for one subscription with bounded HTTP 429/503 retry and
        Retry-After / exponential backoff. $Invoker takes a request body (hashtable) and returns
        @{ StatusCode; Content; Headers? }. Stops on an error or an empty page (avd-landing-zone
        lesson 0008) and reports the full error (lesson 0012).
    #>
    param(
        [Parameter(Mandatory)] [string]$Query,
        [Parameter(Mandatory)] [string]$SubscriptionId,
        [Parameter(Mandatory)] [scriptblock]$Invoker,
        [int]$MaxPages = 500,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null
    )
    $rows = [System.Collections.Generic.List[object]]::new()
    $skipToken = $null
    for ($page = 0; $page -lt $MaxPages; $page++) {
        $options = @{ '$top' = 1000; resultFormat = 'objectArray' }
        if ($skipToken) { $options['$skipToken'] = $skipToken }
        $body = @{ subscriptions = @($SubscriptionId); query = $Query; options = $options }
        $response = $null
        for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
            $response = & $Invoker $body
            $code = if ($response) { [int]$response.StatusCode } else { 0 }
            if ($code -in @(429, 503) -and $attempt -lt $MaxRetries) {
                $delay = Get-RebuildRetryDelaySeconds -Response $response -Attempt $attempt -MaxDelaySeconds $MaxRetryDelaySeconds
                if ($null -ne $SleepAction) { & $SleepAction $delay } else { Start-Sleep -Seconds $delay }
                continue
            }
            break
        }
        if ($null -eq $response -or [int]$response.StatusCode -ne 200) {
            $status = if ($response) { $response.StatusCode } else { 'none' }
            $content = if ($response) { $response.Content } else { '' }
            throw "Resource Graph query failed (HTTP $status): $content"
        }
        $result = $response.Content | ConvertFrom-Json
        $data = @(Get-RebuildValue $result 'data' @() | Where-Object { $null -ne $_ })
        foreach ($row in $data) { $rows.Add($row) }
        $skipToken = Get-RebuildValue $result '$skipToken'
        if ($data.Count -eq 0 -or -not $skipToken) { break }
    }
    return $rows.ToArray()
}

function Invoke-RebuildRestRead {
    <#
    .SYNOPSIS
        GET one REST path and follow @odata.nextLink / nextLink with origin validation and bounded
        HTTP 429/503 retry and Retry-After / exponential backoff. $Invoker takes a path and returns
        @{ StatusCode; Content; Headers? }. Returns @{ Status; Items; Error; Complete }: 'ok', 'none'
        (404, or 400 when the parent lacks the requested capability), or 'failed'; Complete is false
        when it stopped with pages left or rejected an untrusted nextLink URL.
    #>
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [scriptblock]$Invoker,
        [int]$MaxPages = 100,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null,
        [string[]]$AllowedNextLinkHosts = @()
    )
    $allowedHosts = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($AllowedNextLinkHosts.Count -gt 0) {
        foreach ($h in $AllowedNextLinkHosts) {
            if (-not [string]::IsNullOrWhiteSpace("$h")) {
                [void]$allowedHosts.Add("$h".Trim().ToLowerInvariant())
            }
        }
    } elseif ($Path -match '^https?://') {
        $pathUri = $null
        if ([System.Uri]::TryCreate($Path, [System.UriKind]::Absolute, [ref]$pathUri) -and -not [string]::IsNullOrWhiteSpace($pathUri.Host)) {
            [void]$allowedHosts.Add($pathUri.Host.ToLowerInvariant())
        }
    } else {
        [void]$allowedHosts.Add('management.azure.com')
    }
    $pathIsRelative = $Path.StartsWith('/', [System.StringComparison]::Ordinal)

    $items = [System.Collections.Generic.List[object]]::new()
    $next = $Path
    $stoppedEarly = $false
    for ($page = 0; $page -lt $MaxPages -and $next; $page++) {
        $response = $null
        $code = 0
        for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
            try {
                $response = & $Invoker $next
            } catch {
                return @{ Status = 'failed'; Items = $items.ToArray(); Error = $_.Exception.Message; Complete = $false }
            }
            $code = if ($response) { [int]$response.StatusCode } else { 0 }
            if ($code -in @(429, 503) -and $attempt -lt $MaxRetries) {
                $delay = Get-RebuildRetryDelaySeconds -Response $response -Attempt $attempt -MaxDelaySeconds $MaxRetryDelaySeconds
                if ($null -ne $SleepAction) { & $SleepAction $delay } else { Start-Sleep -Seconds $delay }
                continue
            }
            break
        }
        if ($code -eq 404 -and $page -eq 0) { return @{ Status = 'none'; Items = @(); Error = ''; Complete = $true } }
        if ($code -ne 200) {
            $content = if ($response) { $response.Content } else { '' }
            if ($code -eq 400 -and $page -eq 0 -and "$content" -match 'FeatureNotSupportedForAccount|is not onboarded to Microsoft Sentinel') {
                return @{ Status = 'none'; Items = @(); Error = ''; Complete = $true }
            }
            return @{ Status = 'failed'; Items = $items.ToArray(); Error = "HTTP ${code}: $content"; Complete = $false }
        }
        $result = $null
        try {
            $result = $response.Content | ConvertFrom-Json -ErrorAction Stop
        } catch {
            return @{ Status = 'failed'; Items = $items.ToArray(); Error = "Malformed JSON response: $($_.Exception.Message)"; Complete = $false }
        }
        if ($null -eq $result) {
            return @{ Status = 'failed'; Items = $items.ToArray(); Error = 'Empty JSON response.'; Complete = $false }
        }
        $value = Get-RebuildValue $result 'value'
        if ($null -ne $value -or $null -ne $result.PSObject.Properties['value']) {
            $pageItems = @($value | Where-Object { $null -ne $_ })
            foreach ($i in $pageItems) { $items.Add($i) }
            $nextRaw = $null
            if ($result -is [System.Collections.IDictionary]) {
                if ($result.Contains('@odata.nextLink') -and -not [string]::IsNullOrWhiteSpace("$($result['@odata.nextLink'])")) {
                    $nextRaw = $result['@odata.nextLink']
                } elseif ($result.Contains('nextLink')) {
                    $nextRaw = $result['nextLink']
                }
            } else {
                $nlProp = $result.PSObject.Properties['@odata.nextLink']
                if ($null -eq $nlProp -or [string]::IsNullOrWhiteSpace("$($nlProp.Value)")) {
                    $nlProp = $result.PSObject.Properties['nextLink']
                }
                if ($null -ne $nlProp) {
                    $nextRaw = $nlProp.Value
                }
            }
            $nextText = if ($null -ne $nextRaw) { "$nextRaw".Trim() } else { '' }
            $validatedNext = $null
            if (-not [string]::IsNullOrWhiteSpace($nextText)) {
                if ($nextText.StartsWith('//', [System.StringComparison]::Ordinal) -or $nextText.StartsWith('/\', [System.StringComparison]::Ordinal)) {
                    return @{ Status = 'failed'; Items = $items.ToArray(); Error = 'Rejected untrusted nextLink URL.'; Complete = $false }
                } elseif ($nextText.StartsWith('/', [System.StringComparison]::Ordinal)) {
                    $validatedNext = $nextText
                } else {
                    $nextUri = $null
                    $parsed = [System.Uri]::TryCreate($nextText, [System.UriKind]::Absolute, [ref]$nextUri)
                    if (-not $parsed -or $nextUri.Scheme -ine 'https' -or -not [string]::IsNullOrEmpty($nextUri.UserInfo) -or -not $nextUri.IsDefaultPort -or -not $allowedHosts.Contains($nextUri.Host.ToLowerInvariant())) {
                        return @{ Status = 'failed'; Items = $items.ToArray(); Error = 'Rejected untrusted nextLink URL.'; Complete = $false }
                    }
                    $validatedNext = if ($pathIsRelative) { $nextUri.PathAndQuery } else { $nextUri.AbsoluteUri }
                }
            }
            # An empty page ends the loop (avd-landing-zone lesson 0008); a next link it still carried means
            # the read may be incomplete, which Complete says.
            if ($pageItems.Count -eq 0) {
                if ($validatedNext) { $stoppedEarly = $true }
                $next = $null
            } else {
                $next = $validatedNext
            }
        } else {
            $items.Add($result)
            $next = $null
        }
    }
    # Complete is false when the loop stopped at MaxPages with pages left, or at an empty page with a next link.
    return @{ Status = 'ok'; Items = $items.ToArray(); Error = ''; Complete = (-not $stoppedEarly -and -not $next) }
}

function Get-RebuildEvidence {
    <#
    .SYNOPSIS
        Reads every Resource Graph type and REST read in the scope (rebuild/scope.json) for one
        subscription through the two invokers, and returns @{ Rows (type -> rows); Rest (read name ->
        @{ parentId; status; error; complete; items }); Reads (one status row per read) }. Nothing is
        scrubbed or written: the collector writes files, the drift check keeps them in memory. $Log takes
        a message and a level (INFO or WARN) and prints a line before each slow read.
    #>
    param(
        [Parameter(Mandatory)] $Scope,
        [Parameter(Mandatory)] [string]$SubscriptionId,
        [Parameter(Mandatory)] [scriptblock]$GraphInvoker,
        [Parameter(Mandatory)] [scriptblock]$RestInvoker,
        [scriptblock]$Log = { param($Message, $Level) $null = $Message, $Level }
    )
    $rows = @{}
    $rest = @{}
    $reads = [System.Collections.Generic.List[object]]::new()
    foreach ($t in @($Scope.resourceGraph)) {
        & $Log "  Reading $($t.type) through Resource Graph ..." 'INFO'
        $status = 'ok'; $err = ''
        try {
            $found = @(Invoke-RebuildGraphQuery -Query (Get-RebuildQuery -Table $t.table -Type $t.type) -SubscriptionId $SubscriptionId -Invoker $GraphInvoker)
        } catch {
            $found = @(); $status = 'failed'; $err = $_.Exception.Message
            & $Log "  $($t.type) read failed: $err" 'WARN'
        }
        $rows[$t.type] = $found
        $reads.Add([pscustomobject]@{ Read = $t.type; Source = $t.table; Items = $found.Count; Status = $status; Error = $err })
    }
    $sessionHostVms = @{}
    foreach ($sh in @($rows['microsoft.desktopvirtualization/hostpools/sessionhosts'])) {
        $vmId = "$(Get-RebuildValue $sh 'properties.resourceId' '')".ToLowerInvariant()
        if ($vmId) { $sessionHostVms[$vmId] = $true }
    }
    foreach ($read in @($Scope.rest)) {
        $parents = @()
        foreach ($p in @($read.parentTypes)) {
            if ($p -eq 'subscription') { $parents += "/subscriptions/$SubscriptionId" }
            else { $parents += @($rows[$p] | ForEach-Object { $_.id }) }
        }
        # Run Commands are read only on session hosts: that's where the landing zone keeps FSLogix's.
        if ($read.name -eq 'run-commands') { $parents = @($parents | Where-Object { $sessionHostVms.ContainsKey("$_".ToLowerInvariant()) }) }
        if ($parents.Count -eq 0) { continue }
        & $Log "  Reading $($read.name) for $($parents.Count) resource(s) ..." 'INFO'
        $results = @(foreach ($parentId in $parents) {
                $r = Invoke-RebuildRestRead -Path (Get-RebuildRestPath -Read $read -ParentId $parentId) -Invoker $RestInvoker
                if ($r.Status -eq 'failed') { & $Log "  $($read.name) failed for ${parentId}: $($r.Error)" 'WARN' }
                if ($r.Status -ne 'failed' -and $r.Complete -eq $false) { & $Log "  $($read.name) stopped with pages left for ${parentId}." 'WARN' }
                [pscustomobject][ordered]@{ parentId = $parentId; status = $r.Status; error = $r.Error; complete = ($r.Complete -ne $false); items = @($r.Items) }
            })
        $rest[$read.name] = $results
        $failed = @($results | Where-Object { $_.status -eq 'failed' -or -not $_.complete }).Count
        $reads.Add([pscustomobject]@{ Read = $read.name; Source = 'rest'; Items = $results.Count; Status = $(if ($failed) { "failed for $failed" } else { 'ok' }); Error = '' })
    }
    return @{ Rows = $rows; Rest = $rest; Reads = $reads.ToArray() }
}

function Get-RebuildIdPart {
    param([string]$Id, [int]$Index)
    $parts = "$Id" -split '/'
    if ($parts.Count -gt $Index) { return $parts[$Index] }
    return ''
}

function Get-RebuildTagsJson {
    # The cmdlet datasets wrote tags as compressed JSON, and nothing when there were none.
    param($Tags)
    if ($null -eq $Tags) { return $null }
    $names = @(if ($Tags -is [System.Collections.IDictionary]) { $Tags.Keys } else { $Tags.PSObject.Properties | ForEach-Object { $_.Name } })
    if ($names.Count -eq 0) { return $null }
    return ($Tags | ConvertTo-Json -Compress -Depth 5 -WarningAction SilentlyContinue)
}

function Get-RebuildList {
    # Joins a list the way the cmdlet datasets did; ARM omits empty lists, so null becomes ''.
    param($Value, [string]$Separator = ', ')
    return (@($Value | Where-Object { $null -ne $_ -and "$_" -ne '' }) -join $Separator)
}

function Get-RebuildCount {
    # ARM omits empty properties and @($null).Count is 1 (avd-landing-zone lesson 0021).
    param($Value)
    return @($Value | Where-Object { $_ }).Count
}

function Get-RebuildDataset {
    <#
    .SYNOPSIS
        Builds one of the collector's existing datasets from saved Resource Graph rows, with the same
        file name and columns the cmdlet version wrote (spec section 5.1). $Rows maps a resource type
        to its rows. Each column's ARM path is pinned by tests/Rebuild.Tests.ps1.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'Rows', Justification = 'Read by the $of script block.')]
    param(
        [Parameter(Mandatory)] [string]$Name,
        [Parameter(Mandatory)] [hashtable]$Rows
    )
    $of = { param($t) if ($Rows.ContainsKey($t)) { @($Rows[$t] | Where-Object { $null -ne $_ }) } else { @() } }
    $rg = { param($r) Get-RebuildIdPart $r.id 4 }
    switch ($Name) {
        'resource-groups' {
            return @(& $of 'microsoft.resources/subscriptions/resourcegroups' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        ResourceGroupName = $_.name
                        Location          = $_.location
                        ProvisioningState = Get-RebuildValue $_ 'properties.provisioningState'
                        Tags              = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                    } })
        }
        'arm-resources' {
            return @(& $of '*' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        ResourceType      = $_.type
                        Location          = $_.location
                        ResourceId        = $_.id
                        Tags              = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                    } })
        }
        'virtual-networks' {
            return @(& $of 'microsoft.network/virtualnetworks' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name                 = $_.name
                        ResourceGroupName    = & $rg $_
                        Location             = $_.location
                        AddressSpace         = Get-RebuildList (Get-RebuildValue $_ 'properties.addressSpace.addressPrefixes')
                        DnsServers           = Get-RebuildList (Get-RebuildValue $_ 'properties.dhcpOptions.dnsServers')
                        SubnetCount          = Get-RebuildCount (Get-RebuildValue $_ 'properties.subnets')
                        EnableDdosProtection = [bool](Get-RebuildValue $_ 'properties.enableDdosProtection' $false)
                        Id                   = $_.id
                    } })
        }
        'subnets' {
            return @(& $of 'microsoft.network/virtualnetworks' | ForEach-Object {
                    $vnetName = $_.name
                    @(Get-RebuildValue $_ 'properties.subnets' @()) | Where-Object { $_ } | ForEach-Object {
                        $prefix = Get-RebuildValue $_ 'properties.addressPrefix'
                        if ($null -eq $prefix) { $prefix = Get-RebuildValue $_ 'properties.addressPrefixes' }
                        [pscustomobject][ordered]@{
                            Name                           = $_.name
                            VNetName                       = $vnetName
                            AddressPrefix                  = Get-RebuildList $prefix
                            NSG                            = Get-RebuildIdPart (Get-RebuildValue $_ 'properties.networkSecurityGroup.id') 8
                            RouteTable                     = Get-RebuildIdPart (Get-RebuildValue $_ 'properties.routeTable.id') 8
                            ServiceEndpoints               = Get-RebuildList @(Get-RebuildValue $_ 'properties.serviceEndpoints' @() | ForEach-Object { Get-RebuildValue $_ 'service' })
                            Delegations                    = Get-RebuildList @(Get-RebuildValue $_ 'properties.delegations' @() | ForEach-Object { Get-RebuildValue $_ 'properties.serviceName' })
                            PrivateEndpointNetworkPolicies = Get-RebuildValue $_ 'properties.privateEndpointNetworkPolicies'
                            Id                             = $_.id
                        }
                    }
                })
        }
        'nsgs' {
            return @(& $of 'microsoft.network/networksecuritygroups' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        Location          = $_.location
                        SecurityRuleCount = Get-RebuildCount (Get-RebuildValue $_ 'properties.securityRules')
                        DefaultRuleCount  = Get-RebuildCount (Get-RebuildValue $_ 'properties.defaultSecurityRules')
                        Id                = $_.id
                    } })
        }
        'nsg-rules' {
            return @(& $of 'microsoft.network/networksecuritygroups' | ForEach-Object {
                    $nsgName = $_.name
                    @(Get-RebuildValue $_ 'properties.securityRules' @()) | Where-Object { $_ } | ForEach-Object {
                        $p = Get-RebuildValue $_ 'properties'
                        $pick = { param($single, $plural) $v = Get-RebuildValue $p $single; if ($null -eq $v -or "$v" -eq '') { $v = Get-RebuildValue $p $plural }; Get-RebuildList $v }
                        [pscustomobject][ordered]@{
                            Name                     = $_.name
                            NSGName                  = $nsgName
                            Direction                = Get-RebuildValue $p 'direction'
                            Priority                 = Get-RebuildValue $p 'priority'
                            Access                   = Get-RebuildValue $p 'access'
                            Protocol                 = Get-RebuildValue $p 'protocol'
                            SourceAddressPrefix      = & $pick 'sourceAddressPrefix' 'sourceAddressPrefixes'
                            SourcePortRange          = & $pick 'sourcePortRange' 'sourcePortRanges'
                            DestinationAddressPrefix = & $pick 'destinationAddressPrefix' 'destinationAddressPrefixes'
                            DestinationPortRange     = & $pick 'destinationPortRange' 'destinationPortRanges'
                        }
                    }
                })
        }
        'route-tables' {
            return @(& $of 'microsoft.network/routetables' | ForEach-Object {
                    $routes = @(Get-RebuildValue $_ 'properties.routes' @() | Where-Object { $_ })
                    [pscustomobject][ordered]@{
                        Name                       = $_.name
                        ResourceGroupName          = & $rg $_
                        Location                   = $_.location
                        RouteCount                 = $routes.Count
                        DisableBgpRoutePropagation = [bool](Get-RebuildValue $_ 'properties.disableBgpRoutePropagation' $false)
                        Routes                     = (@($routes | ForEach-Object { "$($_.name):$(Get-RebuildValue $_ 'properties.addressPrefix')->$(Get-RebuildValue $_ 'properties.nextHopType')" }) -join '; ')
                        Id                         = $_.id
                    } })
        }
        'public-ips' {
            return @(& $of 'microsoft.network/publicipaddresses' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name                     = $_.name
                        ResourceGroupName        = & $rg $_
                        Location                 = $_.location
                        PublicIpAllocationMethod = Get-RebuildValue $_ 'properties.publicIPAllocationMethod'
                        IpAddress                = Get-RebuildValue $_ 'properties.ipAddress'
                        Sku                      = Get-RebuildValue $_ 'sku.name'
                        AssociatedTo             = Get-RebuildIdPart (Get-RebuildValue $_ 'properties.ipConfiguration.id') 8
                        Id                       = $_.id
                    } })
        }
        'virtual-machines' {
            return @(& $of 'microsoft.compute/virtualmachines' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        Location          = $_.location
                        VMSize            = Get-RebuildValue $_ 'properties.hardwareProfile.vmSize'
                        OsType            = Get-RebuildValue $_ 'properties.storageProfile.osDisk.osType'
                        OsDiskSize        = Get-RebuildValue $_ 'properties.storageProfile.osDisk.diskSizeGB'
                        ImagePublisher    = Get-RebuildValue $_ 'properties.storageProfile.imageReference.publisher'
                        ImageOffer        = Get-RebuildValue $_ 'properties.storageProfile.imageReference.offer'
                        ImageSku          = Get-RebuildValue $_ 'properties.storageProfile.imageReference.sku'
                        ImageVersion      = Get-RebuildValue $_ 'properties.storageProfile.imageReference.exactVersion'
                        DataDiskCount     = Get-RebuildCount (Get-RebuildValue $_ 'properties.storageProfile.dataDisks')
                        PowerState        = Get-RebuildValue $_ 'properties.extended.instanceView.powerState.displayStatus'
                        ProvisioningState = Get-RebuildValue $_ 'properties.provisioningState'
                        AvailabilitySet   = Get-RebuildIdPart (Get-RebuildValue $_ 'properties.availabilitySet.id') 8
                        Tags              = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        Id                = $_.id
                    } })
        }
        'vm-extensions' {
            return @(& $of 'microsoft.compute/virtualmachines/extensions' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        VMName             = Get-RebuildIdPart $_.id 8
                        Name               = Get-RebuildIdPart $_.id 10
                        Publisher          = Get-RebuildValue $_ 'properties.publisher'
                        ExtensionType      = Get-RebuildValue $_ 'properties.type'
                        TypeHandlerVersion = Get-RebuildValue $_ 'properties.typeHandlerVersion'
                        ProvisioningState  = Get-RebuildValue $_ 'properties.provisioningState'
                        AutoUpgrade        = Get-RebuildValue $_ 'properties.autoUpgradeMinorVersion'
                    } })
        }
        'storage-accounts' {
            return @(& $of 'microsoft.storage/storageaccounts' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        StorageAccountName       = $_.name
                        ResourceGroupName        = & $rg $_
                        Location                 = $_.location
                        Kind                     = Get-RebuildValue $_ 'kind'
                        SkuName                  = Get-RebuildValue $_ 'sku.name'
                        AccessTier               = Get-RebuildValue $_ 'properties.accessTier'
                        EnableHttpsOnly          = Get-RebuildValue $_ 'properties.supportsHttpsTrafficOnly'
                        MinimumTlsVersion        = Get-RebuildValue $_ 'properties.minimumTlsVersion'
                        AllowBlobPublicAccess    = Get-RebuildValue $_ 'properties.allowBlobPublicAccess'
                        NetworkRuleDefaultAction = Get-RebuildValue $_ 'properties.networkAcls.defaultAction'
                        LargeFileShares          = Get-RebuildValue $_ 'properties.largeFileSharesState'
                        Tags                     = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        Id                       = $_.id
                    } })
        }
        'key-vaults' {
            return @(& $of 'microsoft.keyvault/vaults' | ForEach-Object {
                    # Soft delete can't be turned off any more and ARM may omit it; absent means on.
                    [pscustomobject][ordered]@{
                        VaultName             = $_.name
                        ResourceGroupName     = & $rg $_
                        Location              = $_.location
                        EnableSoftDelete      = [bool](Get-RebuildValue $_ 'properties.enableSoftDelete' $true)
                        EnablePurgeProtection = Get-RebuildValue $_ 'properties.enablePurgeProtection'
                        SkuName               = Get-RebuildValue $_ 'properties.sku.name'
                        Tags                  = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        ResourceId            = $_.id
                    } })
        }
        'log-analytics-workspaces' {
            return @(& $of 'microsoft.operationalinsights/workspaces' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        Location          = $_.location
                        Sku               = Get-RebuildValue $_ 'properties.sku.name'
                        RetentionDays     = Get-RebuildValue $_ 'properties.retentionInDays'
                        CustomerId        = Get-RebuildValue $_ 'properties.customerId'
                        ResourceId        = $_.id
                    } })
        }
        'recovery-services-vaults' {
            return @(& $of 'microsoft.recoveryservices/vaults' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        Location          = $_.location
                        Type              = $_.type
                        ProvisioningState = Get-RebuildValue $_ 'properties.provisioningState' ''
                        Tags              = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        ID                = $_.id
                    } })
        }
        'private-endpoints' {
            return @(& $of 'microsoft.network/privateendpoints' | ForEach-Object {
                    $subnetId = Get-RebuildValue $_ 'properties.subnet.id'
                    $conns = @(Get-RebuildValue $_ 'properties.privateLinkServiceConnections' @() | Where-Object { $_ })
                    [pscustomobject][ordered]@{
                        Name              = $_.name
                        ResourceGroupName = & $rg $_
                        Location          = $_.location
                        Subnet            = Get-RebuildIdPart $subnetId 10
                        VNet              = Get-RebuildIdPart $subnetId 8
                        TargetResource    = (@($conns | ForEach-Object { ("$(Get-RebuildValue $_ 'properties.privateLinkServiceId')" -split '/')[-1] }) -join ', ')
                        GroupIds          = (@($conns | ForEach-Object { @(Get-RebuildValue $_ 'properties.groupIds' @()) -join ',' }) -join '; ')
                        ConnectionStatus  = (@($conns | ForEach-Object { Get-RebuildValue $_ 'properties.privateLinkServiceConnectionState.status' }) -join ', ')
                        Id                = $_.id
                    } })
        }
        'avd-host-pools' {
            return @(& $of 'microsoft.desktopvirtualization/hostpools' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name                  = $_.name
                        ResourceGroupName     = & $rg $_
                        Location              = $_.location
                        HostPoolType          = Get-RebuildValue $_ 'properties.hostPoolType'
                        LoadBalancerType      = Get-RebuildValue $_ 'properties.loadBalancerType'
                        PreferredAppGroupType = Get-RebuildValue $_ 'properties.preferredAppGroupType'
                        MaxSessionLimit       = Get-RebuildValue $_ 'properties.maxSessionLimit'
                        ValidationEnvironment = Get-RebuildValue $_ 'properties.validationEnvironment'
                        StartVMOnConnect      = Get-RebuildValue $_ 'properties.startVMOnConnect'
                        CustomRdpProperty     = Get-RebuildValue $_ 'properties.customRdpProperty'
                        Tags                  = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        Id                    = $_.id
                    } })
        }
        'avd-workspaces' {
            return @(& $of 'microsoft.desktopvirtualization/workspaces' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name               = $_.name
                        ResourceGroupName  = & $rg $_
                        Location           = $_.location
                        FriendlyName       = Get-RebuildValue $_ 'properties.friendlyName'
                        Description        = Get-RebuildValue $_ 'properties.description'
                        AppGroupReferences = Get-RebuildList (Get-RebuildValue $_ 'properties.applicationGroupReferences') '; '
                        Tags               = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        Id                 = $_.id
                    } })
        }
        'avd-application-groups' {
            return @(& $of 'microsoft.desktopvirtualization/applicationgroups' | ForEach-Object {
                    [pscustomobject][ordered]@{
                        Name                 = $_.name
                        ResourceGroupName    = & $rg $_
                        Location             = $_.location
                        ApplicationGroupType = Get-RebuildValue $_ 'properties.applicationGroupType'
                        HostPoolArmPath      = Get-RebuildValue $_ 'properties.hostPoolArmPath'
                        FriendlyName         = Get-RebuildValue $_ 'properties.friendlyName'
                        Description          = Get-RebuildValue $_ 'properties.description'
                        Tags                 = Get-RebuildTagsJson (Get-RebuildValue $_ 'tags')
                        Id                   = $_.id
                    } })
        }
        'avd-session-hosts' {
            return @(& $of 'microsoft.desktopvirtualization/hostpools/sessionhosts' | ForEach-Object {
                    $hostPool = Get-RebuildIdPart $_.id 8
                    [pscustomobject][ordered]@{
                        HostPool        = $hostPool
                        Name            = "$hostPool/$(Get-RebuildIdPart $_.id 10)"
                        ResourceId      = Get-RebuildValue $_ 'properties.resourceId'
                        Status          = Get-RebuildValue $_ 'properties.status'
                        AllowNewSession = Get-RebuildValue $_ 'properties.allowNewSession'
                        AssignedUser    = Get-RebuildValue $_ 'properties.assignedUser'
                        Sessions        = Get-RebuildValue $_ 'properties.sessions'
                        LastHeartBeat   = Get-RebuildValue $_ 'properties.lastHeartBeat'
                        OSVersion       = Get-RebuildValue $_ 'properties.osVersion'
                        SxSStackVersion = Get-RebuildValue $_ 'properties.sxSStackVersion'
                        AgentVersion    = Get-RebuildValue $_ 'properties.agentVersion'
                        UpdateState     = Get-RebuildValue $_ 'properties.updateState'
                        StatusTimestamp = Get-RebuildValue $_ 'properties.statusTimestamp'
                    } })
        }
        default { throw "No Resource Graph mapping for dataset '$Name'." }
    }
}

function New-AvdRebuildBlueprint {
    <#
    .SYNOPSIS
        Builds the unified multi-plane rebuild blueprint index (avd-current-state-rebuild-blueprint/v1)
        summarizing all in-scope control planes, their scrubbed output files, and the secret-stripping policy.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Pure function returning an in-memory ordered dictionary; no external state change.')]
    param(
        [Parameter(Mandatory)] [string]$Cloud,
        [string]$LandingZoneCommit = '',
        [Parameter(Mandatory)] [System.Collections.IDictionary]$PlanesCollected,
        [System.Collections.IDictionary]$PlaneFiles = @{},
        [object[]]$Withheld = @(),
        [string]$GeneratedUtc = (Get-Date).ToUniversalTime().ToString('o')
    )
    $planeEntries = [ordered]@{}
    foreach ($plane in @('azure', 'entra', 'intune', 'm365', 'power-platform')) {
        $state = if ($PlanesCollected.Contains($plane)) { $PlanesCollected[$plane] } else { [ordered]@{ status = 'skipped'; reason = 'not-selected' } }
        $files = if ($PlaneFiles.Contains($plane)) { @($PlaneFiles[$plane]) } else { @() }
        $entry = [ordered]@{
            status = Get-RebuildValue $state 'status' 'skipped'
            files  = $files
        }
        $reason = Get-RebuildValue $state 'reason' ''
        if (-not [string]::IsNullOrWhiteSpace("$reason")) { $entry['reason'] = "$reason" }
        $planeEntries[$plane] = $entry
    }
    return [ordered]@{
        schema            = 'avd-current-state-rebuild-blueprint/v1'
        generatedUtc      = $GeneratedUtc
        cloud             = $Cloud
        landingZoneCommit = $LandingZoneCommit
        secretPolicy      = [ordered]@{
            mode               = 'stripped-and-must-recreate'
            strippedProperties = @($script:SecretNames)
            blockedPatterns    = @($script:SecretPatterns.Keys)
            withheldCount      = @($Withheld).Count
            withheld           = @($Withheld)
        }
        planes            = $planeEntries
    }
}

function Get-AvdSiemRuntimeTelemetry {
    <#
    .SYNOPSIS
        Read-only collector helper for Near-Zero SIEM runtime telemetry: free daily _LogOperation
        quota-saturation KQL count, billing-account 5 GB/month PAYG headroom status, and
        Defender portal / Sentinel Data Lake signals across collected workspaces.
    #>
    param(
        [Parameter(Mandatory)] [string]$SubscriptionId,
        [object[]]$WorkspaceRows = @(),
        [System.Collections.IDictionary]$RestEvidence = @{},
        [object[]]$Solutions = @(),
        [ValidateSet('commercial', 'usgov')] [string]$Cloud = 'commercial',
        [scriptblock]$KqlInvoker = $null,
        [scriptblock]$RestInvoker = $null,
        [scriptblock]$BillingPostInvoker = $null,
        [double]$EstimatedBurstGb = 0.25,
        [scriptblock]$Log = { param($Message, $Level) $null = $Message, $Level }
    )

    $quotaSatTotal = 0
    $quotaQuerySucceeded = $false
    $quotaQueryFailed = $false
    $quotaQuery = "_LogOperation | where TimeGenerated > ago(24h) | where Category =~ 'Ingestion' and (Detail contains 'OverQuota' or Operation == 'Data collection stopped') | summarize Events = count()"

    $sumPositiveQuotaGb = 0.0
    $hasPositiveCap = $false
    $uncappedCount = 0
    $wsIdx = 0
    foreach ($ws in @($WorkspaceRows | Where-Object { $null -ne $_ })) {
        $wsIdx++
        $capObj = Get-RebuildValue $ws 'properties.workspaceCapping'
        $dq = if ($null -ne $capObj) { Get-RebuildValue $capObj 'dailyQuotaGb' } else { $null }
        if ($null -ne $dq -and "$dq" -ne '' -and [double]$dq -ge 0) {
            $sumPositiveQuotaGb += [double]$dq
            $hasPositiveCap = $true
        } else {
            $uncappedCount++
        }
        $custId = "$(Get-RebuildValue $ws 'properties.customerId' '')".Trim()
        if ($custId -and $null -ne $KqlInvoker) {
            $laBase = Resolve-AvdScopeUri -UriPattern 'https://{logAnalyticsHost}' -Cloud $Cloud
            try {
                $resp = & $KqlInvoker $laBase $custId $quotaQuery
                if ($null -ne $resp -and [int]$resp.StatusCode -eq 200 -and $resp.Content) {
                    $parsed = $resp.Content | ConvertFrom-Json
                    $tables = @(Get-RebuildValue $parsed 'tables' @())
                    if ($tables.Count -gt 0) {
                        $rows = @(Get-RebuildValue $tables[0] 'rows' @())
                        if ($rows.Count -gt 0) {
                            $quotaSatTotal += [int]$rows[0][0]
                        }
                    }
                    $quotaQuerySucceeded = $true
                } else {
                    $code = if ($resp) { $resp.StatusCode } else { 'none' }
                    $quotaQueryFailed = $true
                    & $Log "  _LogOperation query failed for workspace #${wsIdx}: HTTP $code" 'WARN'
                }
            } catch {
                $quotaQueryFailed = $true
                & $Log "  _LogOperation query failed for workspace #${wsIdx}: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    $quotaStatus = if ($quotaQuerySucceeded -and -not $quotaQueryFailed) { 'ok' } elseif ($quotaQuerySucceeded) { 'partial' } elseif ($quotaQueryFailed) { 'failed' } else { 'skipped' }

    # Billing-account 5 GB/mo PAYG headroom check across all readable billing accounts (Analytics + Basic ingestion meters only).
    $billingReadAccess = $false
    $existingPaygGb = 0.0
    $headroomStatus = 'warning-unverified-billing-read'
    if ($null -ne $RestInvoker) {
        $baRes = Invoke-RebuildRestRead -Path '/providers/Microsoft.Billing/billingAccounts?api-version=2024-04-01' -Invoker $RestInvoker
        if ($baRes.Status -eq 'ok' -and @($baRes.Items).Count -gt 0 -and $null -ne $BillingPostInvoker) {
            $nowUtc = (Get-Date).ToUniversalTime()
            $monthStart = [datetime]::new($nowUtc.Year, $nowUtc.Month, 1, 0, 0, 0, [DateTimeKind]::Utc)
            $cmBody = @{
                type       = 'Usage'
                timeframe  = 'Custom'
                timePeriod = @{ from = $monthStart.ToString('o'); to = $nowUtc.ToString('o') }
                dataset    = @{
                    granularity = 'None'
                    aggregation = @{ totalUsage = @{ name = 'UsageQuantity'; function = 'Sum' } }
                    filter      = @{
                        and = @(
                            @{ dimensions = @{ name = 'MeterCategory'; operator = 'In'; values = @('Log Analytics', 'Azure Monitor') } }
                            @{ dimensions = @{ name = 'MeterName'; operator = 'In'; values = @('Analytics Logs Data Ingestion', 'Basic Logs Data Ingestion') } }
                        )
                    }
                }
            }
            $anyAccountOk = $false
            foreach ($acct in @($baRes.Items | Where-Object { $null -ne $_ })) {
                $acctName = "$(Get-RebuildValue $acct 'name' '')".Trim()
                if (-not $acctName) { continue }
                try {
                    $cmResp = & $BillingPostInvoker $acctName $cmBody
                    if ($null -ne $cmResp -and [int]$cmResp.StatusCode -eq 200 -and $cmResp.Content) {
                        $cmJson = $cmResp.Content | ConvertFrom-Json
                        if ($null -ne (Get-RebuildValue $cmJson 'properties')) {
                            $cmRows = @(Get-RebuildValue $cmJson 'properties.rows' @())
                            foreach ($r in $cmRows) {
                                if ($null -ne $r -and @($r).Count -gt 0) {
                                    $existingPaygGb += [double]$r[0]
                                }
                            }
                            $anyAccountOk = $true
                        }
                    }
                } catch {
                    # Ignore per-account Cost Management query failure and continue checking remaining accounts.
                    & $Log '  Cost Management query failed for a billing account; continuing.' 'WARN'
                }
            }
            $billingReadAccess = $anyAccountOk
        }
    }

    $capForProjection = if ($hasPositiveCap) { [double]$sumPositiveQuotaGb } else { 0.0 }
    $projectedMonthlyGb = [Math]::Round(($existingPaygGb + ($capForProjection * 31.0) + $EstimatedBurstGb), 3)
    if ($billingReadAccess) {
        $headroomStatus = if ($projectedMonthlyGb -gt 5.0) { 'exceeded' } else { 'ok' }
    }

    # Sentinel / Defender portal / Sentinel Data Lake posture signals.
    # Defender portal & Data Lake are portal-only states without a documented ARM GET: return $null when unverified.
    $sentinelOn = $false
    foreach ($sol in @($Solutions | Where-Object { $null -ne $_ })) {
        $prod = "$(Get-RebuildValue $sol 'plan.product' '')"
        $sName = "$(Get-RebuildValue $sol 'name' '')"
        if ($prod -match '(?i)SecurityInsights' -or $sName -match '(?i)^SecurityInsights\(') {
            $sentinelOn = $true
        }
    }
    $onboardReads = if ($RestEvidence.Contains('sentinel-onboarding-states')) { @($RestEvidence['sentinel-onboarding-states']) } else { @() }
    foreach ($orow in $onboardReads) {
        if ("$(Get-RebuildValue $orow 'status' '')" -eq 'ok' -and @(Get-RebuildValue $orow 'items' @()).Count -gt 0) {
            $sentinelOn = $true
        }
    }

    $defenderLinked = $null
    $dataLakeAttached = $null
    $settingReads = if ($RestEvidence.Contains('sentinel-settings')) { @($RestEvidence['sentinel-settings']) } else { @() }
    foreach ($sread in $settingReads) {
        if ("$(Get-RebuildValue $sread 'status' '')" -ne 'ok') { continue }
        foreach ($item in @(Get-RebuildValue $sread 'items' @())) {
            $kind = "$(Get-RebuildValue $item 'kind' '')"
            $isEnabled = Get-RebuildValue $item 'properties.isEnabled'
            if ($kind -match '(?i)(UnifiedPortal|DefenderPortal|Defender)' -and "$isEnabled".ToLowerInvariant() -ne 'false') {
                $defenderLinked = $true
            }
            if ($kind -match '(?i)DataLake' -and "$isEnabled".ToLowerInvariant() -ne 'false') {
                $dataLakeAttached = $true
            }
        }
    }
    if ($null -eq $defenderLinked -and $sentinelOn) {
        foreach ($orow in $onboardReads) {
            foreach ($item in @(Get-RebuildValue $orow 'items' @())) {
                if ("$(Get-RebuildValue $item 'properties.defenderPortalLinked' '')" -match '(?i)^true$') {
                    $defenderLinked = $true
                }
                if ("$(Get-RebuildValue $item 'properties.dataLakeAttached' '')" -match '(?i)^true$') {
                    $dataLakeAttached = $true
                }
            }
        }
    }

    $runtimeItem = [ordered]@{
        uncappedWorkspaces           = [int]$uncappedCount
        quotaQueryStatus             = $quotaStatus
        billingAccountReadAccess     = $billingReadAccess
        billingAccountHeadroomStatus = $headroomStatus
        projectedMonthlyGb           = $projectedMonthlyGb
        sentinelEnabled              = $sentinelOn
        defenderPortalLinked         = $defenderLinked
        sentinelDataLakeAttached     = $dataLakeAttached
    }
    if ($quotaQuerySucceeded) {
        $runtimeItem['quotaSaturatedEvents'] = [int]$quotaSatTotal
    }

    return @(
        [pscustomobject][ordered]@{
            parentId = "/subscriptions/$SubscriptionId"
            status   = 'ok'
            error    = ''
            complete = $true
            items    = @([pscustomobject]$runtimeItem)
        }
    )
}

function Get-AvdRegionalCapacityStatus {
    <#
    .SYNOPSIS
        Least-privilege read-only probe for regional Compute SKU availability and vCPU quota
        headroom (microsoft/capacity-toolkit pattern).

    .DESCRIPTION
        Queries Microsoft.Compute/skus/read and Microsoft.Compute/locations/usages/read via an
        injectable -RestInvoker and evaluates SKU location restrictions and family vCPU quota:
        - currentValue + RequestedVcpu > limit   -> 'quota-exceeded'
        - currentValue + RequestedVcpu >= 0.85 * limit -> 'constrained'
        - otherwise                               -> 'available'

        Fails closed to 'unknown' on missing/failed -RestInvoker, HTTP 401/403/404/429/5xx,
        empty responses, truncated pagination, missing SKU, or missing family usage.
        Never emits subscription GUIDs, VM names, or ARM resource IDs.

    .PARAMETER SubscriptionId
        Azure subscription GUID used solely to construct the read-only ARM request paths.

    .PARAMETER Region
        Target Azure region name (for example 'eastus2' or 'usgovvirginia').

    .PARAMETER VmSizes
        One or more Azure VM SKU names (for example 'Standard_D4ads_v5') to evaluate.

    .PARAMETER RequestedVcpu
        Optional additional vCPU demand to test against remaining family quota. Defaults to 0.

    .PARAMETER Cloud
        Target Azure cloud ('commercial' or 'usgov'). Defaults to 'commercial'.

    .PARAMETER RestInvoker
        Injectable scriptblock taking a relative ARM path and returning @{ StatusCode; Content; Headers? }.
        When omitted ($null), fails closed to 'unknown'.

    .PARAMETER MaxRetries
        Maximum bounded retries on HTTP 429/503 responses. Defaults to 3.

    .PARAMETER MaxRetryDelaySeconds
        Maximum per-retry backoff delay in seconds. Defaults to 30.

    .PARAMETER SleepAction
        Optional injectable sleep callback for deterministic offline retry tests.

    .PARAMETER AsDetail
        When set, returns a sanitized detail object { region, vmSizes, regionalCapacityStatus }
        instead of a plain status string. Never contains subscription GUIDs, VM names, or ARM IDs.

    .PARAMETER Log
        Optional logging callback taking ($Message, $Level).

    .EXAMPLE
        Get-AvdRegionalCapacityStatus -SubscriptionId $subId -Region 'eastus2' -VmSizes @('Standard_D4ads_v5') -RestInvoker $invoker
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$SubscriptionId,
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Region,
        [string[]]$VmSizes = @(),
        [int]$RequestedVcpu = 0,
        [ValidateSet('commercial', 'usgov')] [string]$Cloud = 'commercial',
        [scriptblock]$RestInvoker = $null,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null,
        [switch]$AsDetail,
        [scriptblock]$Log = { param($Message, $Level) $null = $Message, $Level }
    )

    $cleanVmSizes = @(
        $VmSizes |
            Where-Object { -not [string]::IsNullOrWhiteSpace("$_") } |
            ForEach-Object { "$_".Trim() } |
            Sort-Object -Unique
    )
    $regionNorm = if ([string]::IsNullOrWhiteSpace($Region)) { '' } else { ($Region.Trim().ToLowerInvariant() -replace '\s+', '') }
    $subTrim = if ([string]::IsNullOrWhiteSpace($SubscriptionId)) { '' } else { $SubscriptionId.Trim() }
    $returnDetail = [bool]$AsDetail

    $formatResult = {
        param([string]$StatusValue)
        if ($returnDetail) {
            return [pscustomobject][ordered]@{
                region                 = $(if ($regionNorm) { $regionNorm } else { 'unknown' })
                vmSizes                = @($cleanVmSizes)
                regionalCapacityStatus = $StatusValue
            }
        }
        return $StatusValue
    }

    if ($null -eq $RestInvoker) {
        return (& $formatResult 'unknown')
    }
    if ([string]::IsNullOrWhiteSpace($subTrim) -or $subTrim -match '[\r\n/?#]') {
        return (& $formatResult 'unknown')
    }
    if ([string]::IsNullOrWhiteSpace($regionNorm) -or $regionNorm -notmatch '^[a-z0-9]{2,40}$') {
        return (& $formatResult 'unknown')
    }
    if ($cleanVmSizes.Count -eq 0 -or $RequestedVcpu -lt 0) {
        return (& $formatResult 'unknown')
    }

    $armHost = 'management.azure.com'
    try {
        $envObj = Resolve-AvdCloudEnvironment -Cloud $Cloud
        $ep = "$(Get-RebuildValue $envObj 'armEndpoint' 'https://management.azure.com')"
        $parsedHost = ($ep -replace '^https?://', '').TrimEnd('/')
        if (-not [string]::IsNullOrWhiteSpace($parsedHost)) {
            $armHost = $parsedHost
        }
    } catch {
        $armHost = 'management.azure.com'
    }

    $skusPath = "/subscriptions/$subTrim/providers/Microsoft.Compute/skus?api-version=2021-07-01&`$filter=location eq '$regionNorm'"
    $usagesPath = "/subscriptions/$subTrim/providers/Microsoft.Compute/locations/$regionNorm/usages?api-version=2024-03-01"

    $skusRes = Invoke-RebuildRestRead -Path $skusPath -Invoker $RestInvoker -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction -AllowedNextLinkHosts @($armHost)
    if ($null -eq $skusRes -or $skusRes.Status -ne 'ok' -or -not $skusRes.Complete -or @($skusRes.Items).Count -eq 0) {
        & $Log "  Compute SKUs probe unavailable for region '$regionNorm'; failing closed to unknown." 'WARN'
        return (& $formatResult 'unknown')
    }

    $usagesRes = Invoke-RebuildRestRead -Path $usagesPath -Invoker $RestInvoker -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction -AllowedNextLinkHosts @($armHost)
    if ($null -eq $usagesRes -or $usagesRes.Status -ne 'ok' -or -not $usagesRes.Complete -or @($usagesRes.Items).Count -eq 0) {
        & $Log "  Compute usages probe unavailable for region '$regionNorm'; failing closed to unknown." 'WARN'
        return (& $formatResult 'unknown')
    }

    $skuByName = @{}
    foreach ($item in @($skusRes.Items | Where-Object { $null -ne $_ })) {
        $resType = "$(Get-RebuildValue $item 'resourceType' '')".Trim()
        if ($resType -and $resType -ine 'virtualMachines') { continue }
        $skuLocs = @(Get-RebuildValue $item 'locations' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ })
        if ($skuLocs.Count -gt 0 -and $skuLocs -notcontains $regionNorm) { continue }
        $skuKey = "$(Get-RebuildValue $item 'name' '')".Trim().ToLowerInvariant()
        if ($skuKey) { $skuByName[$skuKey] = $item }
    }

    $usageByFamily = @{}
    foreach ($u in @($usagesRes.Items | Where-Object { $null -ne $_ })) {
        $rawName = Get-RebuildValue $u 'name'
        $famKey = if ($rawName -is [string]) {
            $rawName.Trim().ToLowerInvariant()
        } else {
            "$(Get-RebuildValue $u 'name.value' '')".Trim().ToLowerInvariant()
        }
        if ($famKey) { $usageByFamily[$famKey] = $u }
    }

    $rankMap = @{
        'available'      = 0
        'constrained'    = 1
        'quota-exceeded' = 2
        'unknown'        = 3
    }
    $rankToStatus = @('available', 'constrained', 'quota-exceeded', 'unknown')
    $worstRank = 0

    foreach ($skuName in $cleanVmSizes) {
        $skuKey = $skuName.ToLowerInvariant()
        if (-not $skuByName.ContainsKey($skuKey)) {
            $worstRank = [math]::Max($worstRank, $rankMap['unknown'])
            continue
        }
        $skuObj = $skuByName[$skuKey]
        $locationRestricted = $false
        foreach ($r in @(Get-RebuildValue $skuObj 'restrictions' @())) {
            if ($null -eq $r) { continue }
            $rType = "$(Get-RebuildValue $r 'type' '')".Trim()
            if ($rType -ine 'Location') { continue }
            $rValues = @(Get-RebuildValue $r 'values' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ })
            $rLocs = @(Get-RebuildValue $r 'restrictionInfo.locations' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ })
            if (($rValues.Count -eq 0 -and $rLocs.Count -eq 0) -or ($rValues -contains $regionNorm) -or ($rLocs -contains $regionNorm)) {
                $locationRestricted = $true
                break
            }
        }
        if ($locationRestricted) {
            $worstRank = [math]::Max($worstRank, $rankMap['quota-exceeded'])
            continue
        }

        $famName = "$(Get-RebuildValue $skuObj 'family' '')".Trim().ToLowerInvariant()
        if (-not $famName -or -not $usageByFamily.ContainsKey($famName)) {
            $worstRank = [math]::Max($worstRank, $rankMap['unknown'])
            continue
        }
        $usageObj = $usageByFamily[$famName]
        $rawCurrent = Get-RebuildValue $usageObj 'currentValue'
        $rawLimit = Get-RebuildValue $usageObj 'limit'
        $curVal = 0.0
        $limVal = 0.0
        $okCur = ($null -ne $rawCurrent -and [double]::TryParse("$rawCurrent", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$curVal))
        $okLim = ($null -ne $rawLimit -and [double]::TryParse("$rawLimit", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$limVal))
        if (-not $okCur -or -not $okLim -or [double]::IsNaN($curVal) -or [double]::IsInfinity($curVal) -or [double]::IsNaN($limVal) -or [double]::IsInfinity($limVal) -or $curVal -lt 0 -or $limVal -lt 0) {
            $worstRank = [math]::Max($worstRank, $rankMap['unknown'])
            continue
        }

        $projected = $curVal + [double]$RequestedVcpu
        $skuStatus = if ($limVal -le 0 -or $projected -gt $limVal) {
            'quota-exceeded'
        } elseif (($projected / $limVal) -ge 0.85) {
            'constrained'
        } else {
            'available'
        }
        $worstRank = [math]::Max($worstRank, $rankMap[$skuStatus])
    }

    return (& $formatResult $rankToStatus[$worstRank])
}

function ConvertTo-SafeLongPath {
    <#
    .SYNOPSIS
        Adds the Windows extended-length path prefix (`\\?\` or `\\?\UNC\`) on Windows PowerShell 5.1
        (.NET Framework 4.8) when a normalized path approaches or exceeds the 260-character MAX_PATH limit.
        Avoids calling [System.IO.Path]::GetFullPath() on paths already >= 260 chars, which throws on .NET 4.8.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    $isDesktop = ($PSVersionTable.PSEdition -eq 'Desktop')
    if (-not $Force -and -not $isDesktop) { return $Path }
    if ($Path.StartsWith('\\?\', [System.StringComparison]::Ordinal)) { return $Path }
    $normalized = $Path -replace '/', '\'
    if ($normalized.Length -lt 240) { return $Path }
    if ($normalized -match '^\\\\') {
        return "\\?\UNC\$($normalized.Substring(2))"
    }
    if ($normalized -match '^[A-Za-z]:\\') {
        return "\\?\$normalized"
    }
    return $Path
}

Export-ModuleMember -Function Get-RebuildValue, Get-RebuildScope, Get-RebuildFileName, Get-RebuildQuery, Get-RebuildRestPath,
    ConvertTo-RebuildSafeObject, Get-RebuildSecretFinding, Get-RebuildRetryDelaySeconds, Invoke-RebuildGraphQuery, Invoke-RebuildRestRead, Get-RebuildEvidence, Get-RebuildDataset,
    Resolve-AvdPlanes, Test-AvdReadOnlyToken, Assert-AvdReadOnlyMgContext, Resolve-AvdCloudEnvironment, Resolve-AvdScopeUri, Get-AvdStateEntra, Get-AvdStateIntune, Get-AvdStateM365, Get-AvdStatePowerPlatform,
    New-AvdRebuildBlueprint, Get-AvdSiemRuntimeTelemetry, Get-AvdRegionalCapacityStatus, ConvertTo-SafeLongPath
