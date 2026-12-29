<#
.SYNOPSIS
    AVD Current State Facts -- turns collector and validator evidence packages into one
    redacted facts snapshot (avd-current-state-facts/v1) for avd-second-brain and avd-swarm.

.DESCRIPTION
    The collector and validator packages hold tenant data: subscription and object IDs,
    resource names, user principal names, IP addresses, tags. They feed the customer's
    private estate vault (avd-second-brain contract C1). This script makes the form of the
    same evidence that the brain's agents read, that a model prompt may hold, and that a
    playbook proposal to avd-swarm may cite (contract C11):

      - Allowlisted fields only. Every value is a count, a boolean, a public Azure value
        (region, VM size, marketplace image, built-in role name, check name) or a keyed
        pseudonym. Names, IDs, IPs, tags, user names and free text are never copied.
      - Keyed pseudonyms. Subscriptions, host pools and storage accounts become
        `sub-3fa2c1d0`, `hp-...`, `st-...`: HMAC-SHA256 of the resource ID with the estate's
        key. The same key gives the same pseudonyms on every run, so the brain sees trends.
        Nobody can reverse one without the key and the resource IDs.
      - A final scan refuses to write the snapshot if anything that looks like a GUID, an
        email address, a UNC path or a non-documentation IPv4 address got through, and
        redacts any validator check name that contains a collected resource name.

    The key is the estate's secret. Keep it with the vault (or, with the landing zone's
    operations brain, in its Key Vault), never in a repository and never in the snapshot.
    Losing or rotating it breaks the link to earlier snapshots, by design.

    Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author's employer or Microsoft.

    OFFLINE AND LOCAL
    ------------------------------------------------------------------
    Reads package folders and ZIPs from disk and writes one JSON file. No Azure call, no
    network. Windows PowerShell 5.1 and PowerShell 7.

.PARAMETER PackagePath
    Collector or validator package folders, their ZIPs, or folders that contain them. The
    latest collector run per subscription and the latest validator run per subscription
    and mode are used.

.PARAMETER KeyPath
    File holding the estate's pseudonymization key (base64, 32 bytes).

.PARAMETER NewKey
    Create the key file when it doesn't exist. Without it a missing key is an error, so a
    typo can't silently start a new set of pseudonyms.

.PARAMETER OutputPath
    Folder for avd-current-state-facts-<timestamp>.json. Defaults to the current folder.

.PARAMETER Assess
    Also run the avd-assess method pinned in assess/ over the snapshot and write
    avd-assessment-<timestamp>.json (contract C21) beside it: one outcome per check (pass, warn,
    gap, unknown), the pillar scores with their coverage, and each design decision's readiness.
    It holds only pseudonyms, fact IDs and outcomes. Nothing is fetched; the method's copy must
    match its hash in assess/PINS.json.

.PARAMETER IntakePath
    With -Assess, the estate's intake.json (contract C19, written by the assessment portal's
    Discover stage). It must be for the same estate as the snapshot. Without it, the decisions
    that need intake answers report needs-intake.

.PARAMETER StatusReport
    Also write avd-status-<timestamp>.md and avd-status-<timestamp>.html beside the snapshot:
    a redacted estate status dashboard in the avd-ops look built from the C11 snapshot (and the
    C21 assessment report when -Assess is set).

.PARAMETER EmergencyAccessIds
    Optional Entra user or group object IDs representing emergency-access (break-glass) accounts.
    When supplied, caAvdBreakGlassExcluded checks that every active AVD Conditional Access policy
    excludes at least one listed ID instead of treating arbitrary exclusions as break-glass.
    Every supplied ID is registered for redaction and never emitted in the snapshot.

.PARAMETER EstateIndexRoot
    Optional path to a redacted C36 Estate RAG index directory. When supplied, writes a separate
    avd-narrative-<timestamp>.json sidecar (trust: data-not-instructions) beside the C11/C21 outputs.
    Fails open across absent, stale, corrupt, incompatible-v2, timed-out, and degraded states.
    Canonical C11 and C21 outputs never depend on this parameter.

.PARAMETER CafBindingPath
    Optional paths to 1 or 2 local C37 CAF binding files (avd-caf-binding/v1, org and/or stamp).
    When supplied, validates the local bindings offline, evaluates direct resource tags across
    collected AVD resources (never inherited resource-group tags), and emits presence-only counts
    under governance (never raw tag keys, tag values, or file paths). When omitted, governance is
    omitted from the snapshot.

.PARAMETER SchemaPath
    Optional path to the C11 current-state-facts.schema.json file used to gate optional
    schema-dependent fields (policy.builtInDefinitions, hostPools/*/sizing, and
    hostPools/*/regionalCapacityStatus). Defaults to the vendored
    contracts/current-state-facts.schema.json; suppressed automatically when the schema does not
    declare those fields (such as pinned v5.8.0 or v5.9.0).

.PARAMETER DeployConfigPath
    Optional path to a local deploy-config/v2 JSON file. When supplied, validates securityWaivers[]
    offline against the vendored C38 threat register (contracts/threat-register.json) and attaches
    aggregate-only counts (activeWaiverCount, expiredWaiverCount, invalidWaiverCount,
    isLabDeployment) into subscriptions[].counts for the matching targetSubscriptionId only.
    Sensitive fields (IDs, approvers, reasons, tags) are registered for redaction and never emitted.

.PARAMETER NowUtc
    Optional ISO-8601 UTC timestamp string (for deterministic offline waiver evaluation). Defaults to
    the current UTC clock when omitted.

.EXAMPLE
    .\avd_current_state_facts.ps1 -PackagePath .\avd-current-state-20261015T091500, .\avd-validation-20261016T100000.zip -KeyPath ..\avd-brain\.brain\facts.key -NewKey

.EXAMPLE
    .\avd_current_state_facts.ps1 -PackagePath D:\Assessments -KeyPath ..\avd-brain\.brain\facts.key -OutputPath ..\avd-brain\facts

.EXAMPLE
    .\avd_current_state_facts.ps1 -PackagePath $out -KeyPath (Join-Path $out 'estate.key') -OutputPath $out -Assess -IntakePath (Join-Path $out 'intake.json')
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$PackagePath,
    [Parameter(Mandatory = $true)][string]$KeyPath,
    [switch]$NewKey,
    [string]$OutputPath = (Get-Location).Path,
    [switch]$Assess,
    [string]$IntakePath,
    [switch]$StatusReport,
    [string[]]$EmergencyAccessIds = @(),
    [string]$EstateIndexRoot,
    [string[]]$CafBindingPath = @(),
    [string]$SchemaPath = '',
    [string]$DeployConfigPath = '',
    [object]$NowUtc = $null
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:FactsVersion = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()
$script:TempDirs = New-Object System.Collections.Generic.List[string]
$script:RedactedValues = 0
$script:PseudonymModule = Join-Path $PSScriptRoot 'lib/AvdPseudonym.psm1'
if (-not (Test-Path -LiteralPath $script:PseudonymModule -PathType Leaf)) {
    throw 'Missing lib/AvdPseudonym.psm1 beside avd_current_state_facts.ps1.'
}
Import-Module $script:PseudonymModule -Global -Force -ErrorAction Stop

# Values from these fields may name customer things. They feed the leak check, never the output.
$script:NameFields = @('Name', 'ResourceGroupName', 'VaultName', 'StorageAccountName', 'HostPool', 'VMName',
    'VNetName', 'NSGName', 'NSG', 'RouteTable', 'Subnet', 'VNet', 'TargetResource', 'DisplayName', 'SignInName',
    'AssignedUser', 'FriendlyName', 'Description', 'SubscriptionName', 'AssignmentName', 'AvailabilitySet')

# Built-in roles worth counting for AVD. Any other role, custom roles included, counts as 'other'.
$script:PublicRoles = @('Owner', 'Contributor', 'Reader', 'User Access Administrator',
    'Role Based Access Control Administrator', 'Virtual Machine Contributor', 'Virtual Machine User Login',
    'Virtual Machine Administrator Login', 'Network Contributor', 'Storage Account Contributor',
    'Storage File Data SMB Share Reader', 'Storage File Data SMB Share Contributor',
    'Storage File Data SMB Share Elevated Contributor', 'Storage File Data Privileged Contributor',
    'Storage File Data Privileged Reader', 'Log Analytics Reader', 'Log Analytics Contributor',
    'Monitoring Reader', 'Monitoring Contributor', 'Key Vault Administrator', 'Key Vault Secrets User')

# region Helpers

function Write-FactsLog {
    param([string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $color = @{ INFO = 'Gray'; WARN = 'Yellow'; ERROR = 'Red' }[$Level]
    Write-Host "[$Level] $Message" -ForegroundColor $color
}

function Get-Prop {
    # StrictMode-safe property read on PSCustomObjects and hashtables.
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name) -and $null -ne $InputObject[$Name]) { return $InputObject[$Name] }
        return $Default
    }
    $prop = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $Default }
    return $prop.Value
}

function ConvertTo-SafeLongPath {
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

function Read-JsonFile {
    param([string]$Path)
    $safePath = ConvertTo-SafeLongPath -Path $Path
    if (-not [System.IO.File]::Exists($safePath)) { return $null }
    try {
        $text = [System.IO.File]::ReadAllText($safePath)
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        return ($text | ConvertFrom-Json)
    } catch {
        Write-FactsLog "Could not parse ${Path}: $($_.Exception.Message)" -Level WARN
        return $null
    }
}

function Read-Dataset {
    # A single-row dataset is serialized as a bare object; an empty one may be missing.
    param([string]$Directory, [string]$Name)
    $data = Read-JsonFile -Path (Join-Path $Directory "$Name.json")
    if ($null -eq $data) { return }
    foreach ($row in @($data)) { $row }
}

function ConvertTo-Utc {
    # PowerShell 7 turns ISO strings into DateTime on ConvertFrom-Json; 5.1 doesn't.
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    try {
        if ($Value -is [datetime]) { $dt = $Value }
        else { $dt = [datetime]::Parse("$Value", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
        return $dt.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    } catch { return $null }
}

function Get-Sha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return (-join ($sha.ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') })) } finally { $sha.Dispose() }
}

function Get-Pseudonym {
    # <kind>-<8 hex>: HMAC-SHA256 over "<kind>|<lowercased resource ID>" with the estate key.
    param([string]$Kind, [string]$Value)
    return (Get-AvdcsPseudonym -Kind $Kind -Value $Value -Key $script:Key)
}

function Get-PublicValue {
    # A value from a fixed vocabulary or a public Azure name, else 'other'.
    param($Value, [string]$Pattern = '^[A-Za-z0-9][A-Za-z0-9 ._/+()-]{0,63}$')
    $text = "$Value".Trim()
    if ($text -eq '') { return 'unknown' }
    if ($text -cmatch $Pattern) { return $text }
    $script:RedactedValues++
    return 'other'
}

function Get-CountMap {
    param([object[]]$Values, [string]$Pattern = '^[A-Za-z0-9][A-Za-z0-9 ._/+()-]{0,63}$')
    $map = @{}
    foreach ($v in $Values) {
        $k = Get-PublicValue -Value $v -Pattern $Pattern
        if ($map.ContainsKey($k)) { $map[$k]++ } else { $map[$k] = 1 }
    }
    $ordered = [ordered]@{}
    foreach ($k in ($map.Keys | Sort-Object)) { $ordered[$k] = $map[$k] }
    return $ordered
}

function Test-True {
    param($Value)
    return ("$Value" -eq 'True' -or "$Value" -eq '1' -or $Value -eq $true)
}

function Get-OptionalBool {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    return (Test-True $Value)
}

function Get-PathValue {
    # StrictMode-safe dotted path read (properties.securityProfile.securityType). ARM omits empty
    # properties, so a missing segment returns the default.
    param([object]$InputObject, [string]$Path, $Default = $null)
    $current = $InputObject
    foreach ($segment in ($Path -split '\.')) {
        $current = Get-Prop $current $segment
        if ($null -eq $current) { return $Default }
    }
    return $current
}

function Get-ResourceTagValue {
    # Case-insensitive tag lookup checking rebuild row tags first, then dataset Tags (dictionary, object, or JSON string).
    param([object]$Row, [object]$RebuildRow, [string]$TagName)
    if ($null -ne $RebuildRow) {
        $rbTags = Get-Prop $RebuildRow 'tags'
        if ($rbTags -is [System.Collections.IDictionary]) {
            foreach ($k in $rbTags.Keys) {
                if ("$k".Equals($TagName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return "$($rbTags[$k])".Trim()
                }
            }
        } elseif ($null -ne $rbTags) {
            foreach ($p in $rbTags.PSObject.Properties) {
                if ($p.Name.Equals($TagName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return "$($p.Value)".Trim()
                }
            }
        }
    }
    if ($null -ne $Row) {
        $rawTags = Get-Prop $Row 'Tags'
        if ($rawTags -is [System.Collections.IDictionary]) {
            foreach ($k in $rawTags.Keys) {
                if ("$k".Equals($TagName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return "$($rawTags[$k])".Trim()
                }
            }
        } elseif ($rawTags -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($rawTags)) {
                try {
                    $parsed = $rawTags | ConvertFrom-Json -ErrorAction Stop
                    if ($null -ne $parsed) {
                        foreach ($p in $parsed.PSObject.Properties) {
                            if ($p.Name.Equals($TagName, [System.StringComparison]::OrdinalIgnoreCase)) {
                                return "$($p.Value)".Trim()
                            }
                        }
                    }
                } catch {
                    $escaped = [regex]::Escape($TagName)
                    if ($rawTags -match "(?i)`"$escaped`"\s*:\s*`"([^`"]*)`"") {
                        return $Matches[1].Trim()
                    }
                }
            }
        } elseif ($null -ne $rawTags) {
            foreach ($p in $rawTags.PSObject.Properties) {
                if ($p.Name.Equals($TagName, [System.StringComparison]::OrdinalIgnoreCase)) {
                    return "$($p.Value)".Trim()
                }
            }
        }
    }
    return ''
}

function Get-RedirectionFact {
    # Device redirection from a host pool's custom RDP properties: 'on' or 'off' per kind when the
    # property is set, 'default' when it isn't. The property's value (a drive or device list) is
    # never copied.
    param([string]$CustomRdpProperty)
    $set = @{}
    foreach ($pair in ($CustomRdpProperty -split ';')) {
        $parts = $pair -split ':', 3
        if ($parts.Count -lt 3) { continue }
        $set[$parts[0].Trim().ToLowerInvariant()] = $parts[2].Trim()
    }
    $kinds = [ordered]@{
        drives = 'drivestoredirect'; clipboard = 'redirectclipboard'; printers = 'redirectprinters'; usb = 'usbdevicestoredirect'
        comPorts = 'redirectcomports'; smartCards = 'redirectsmartcards'; camera = 'camerastoredirect'; webAuthn = 'redirectwebauthn'
    }
    $result = [ordered]@{}
    foreach ($k in $kinds.Keys) {
        $name = $kinds[$k]
        if (-not $set.ContainsKey($name)) { $result[$k] = 'default'; continue }
        $value = $set[$name]
        if ($name -like 'redirect*') { $result[$k] = $(if ($value -eq '0') { 'off' } else { 'on' }) }
        else { $result[$k] = $(if ($value -eq '') { 'off' } else { 'on' }) }
    }
    return $result
}

function Get-SmbChannelEncryptionFact {
    # avd-assess obs:smb-channel-aes128-gcm-needed: AES-256-GCM alone denies Entra Kerberos sessions.
    param([string]$Value)
    $algs = @($Value -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($algs.Count -eq 0) { return 'default' }
    if (@($algs | Where-Object { $_ -like '*CCM' }).Count -gt 0) { return 'includes-ccm' }
    if ($algs -contains 'AES-128-GCM') { return 'gcm' }
    return 'aes256-gcm-only'
}

function Test-TrustedLaunch {
    # Trusted launch (or a confidential VM) with Secure Boot and vTPM on, from a VM's Resource Graph row.
    param([object]$Vm)
    $type = "$(Get-PathValue $Vm 'properties.securityProfile.securityType' '')"
    return ($type -in @('TrustedLaunch', 'ConfidentialVM') -and
        (Test-True (Get-PathValue $Vm 'properties.securityProfile.uefiSettings.secureBootEnabled')) -and
        (Test-True (Get-PathValue $Vm 'properties.securityProfile.uefiSettings.vTpmEnabled')))
}

function Test-CostAllocationTag {
    # True when a row's Tags JSON or rebuild tags object carries a cost allocation tag key; never emits tag names or values.
    param([object]$Row, [object]$RebuildRow = $null)
    $keys = @()
    $hasTagProp = $false
    if ($null -ne $Row -and $Row.PSObject.Properties['Tags']) {
        $hasTagProp = $true
        $raw = Get-Prop $Row 'Tags'
        if ($raw) {
            try {
                $parsed = "$raw" | ConvertFrom-Json
                if ($parsed) { $keys += @($parsed.PSObject.Properties | ForEach-Object { $_.Name }) }
            } catch {
                $null = $_
            }
        }
    }
    if ($null -ne $RebuildRow -and $RebuildRow.PSObject.Properties['tags']) {
        $hasTagProp = $true
        $rbTags = Get-Prop $RebuildRow 'tags'
        if ($rbTags -is [System.Collections.IDictionary]) {
            $keys += @($rbTags.Keys)
        } elseif ($null -ne $rbTags) {
            $keys += @($rbTags.PSObject.Properties | ForEach-Object { $_.Name })
        }
    }
    if (-not $hasTagProp) { return $null }
    foreach ($k in $keys) {
        if ("$k" -match '(?i)^(cm-resource-parent|costcenter|cost-center|cost_center|application|app|environment|env|owner|department|project|workload|billing|service)$') {
            return $true
        }
    }
    return $false
}

# endregion

# region Packages

function Resolve-Package {
    # Same discovery as avd-second-brain's vault: folders, ZIPs, or a parent folder one level down.
    param([string[]]$Paths)
    $byName = [ordered]@{}
    foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path)) { Write-FactsLog "Package path not found: $path" -Level WARN; continue }
        $item = Get-Item -LiteralPath $path
        $manifests = @()
        $zips = @()
        if (-not $item.PSIsContainer) {
            if ($item.Extension -eq '.zip') { $zips = @($item) }
            else { Write-FactsLog "Not a package folder or ZIP: $path" -Level WARN; continue }
        } elseif (Test-Path -LiteralPath (Join-Path $item.FullName 'manifest.json')) {
            $manifests = @(Join-Path $item.FullName 'manifest.json')
        } else {
            $manifests = @(Get-ChildItem -LiteralPath $item.FullName -Directory |
                ForEach-Object { Join-Path $_.FullName 'manifest.json' } |
                Where-Object { Test-Path -LiteralPath $_ })
            $zips = @(Get-ChildItem -LiteralPath $item.FullName -Filter '*.zip' -File)
        }
        foreach ($zip in $zips) {
            $temp = Join-Path ([System.IO.Path]::GetTempPath()) ('avd-facts-' + [guid]::NewGuid().ToString('N'))
            $script:TempDirs.Add($temp)
            Expand-Archive -LiteralPath $zip.FullName -DestinationPath $temp -Force
            $manifests += @(Get-ChildItem -LiteralPath $temp -Filter 'manifest.json' -File -Recurse -Depth 1 |
                ForEach-Object { $_.FullName })
        }
        foreach ($manifestPath in $manifests) {
            $manifest = Read-JsonFile -Path $manifestPath
            if ($null -eq $manifest) { continue }
            $kind = $null
            if ($null -ne (Get-Prop $manifest 'Verdict')) { $kind = 'validator' }
            elseif ($null -ne $manifest.PSObject.Properties['SubscriptionDetails'] -or $null -ne $manifest.PSObject.Properties['PlanesCollected']) { $kind = 'collector' }
            if (-not $kind) { Write-FactsLog "Unrecognized manifest: $manifestPath" -Level WARN; continue }
            $name = "$(Get-Prop $manifest 'PackageName' (Split-Path -Leaf (Split-Path -Parent $manifestPath)))"
            if ($byName.Contains($name)) { continue }
            $utc = ConvertTo-Utc (Get-Prop $manifest 'GeneratedUtc')
            if (-not $utc) { Write-FactsLog "Manifest has no GeneratedUtc, skipped: $manifestPath" -Level WARN; continue }
            $byName[$name] = [pscustomobject]@{
                Kind           = $kind
                Name           = $name
                Directory      = Split-Path -Parent $manifestPath
                Manifest       = $manifest
                GeneratedUtc   = $utc
                ManifestSha256 = Get-Sha256Hex ([System.IO.File]::ReadAllBytes($manifestPath))
            }
        }
    }
    return , @($byName.Values | Sort-Object GeneratedUtc, Name)
}

function Add-KnownName {
    # Remembers a customer string so the leak check can look for it in the output.
    param($Value)
    $text = "$Value".Trim()
    if ($text.Length -ge 4) { [void]$script:KnownNames.Add($text.ToLowerInvariant()) }
}

function Add-KnownNamesFrom {
    param([object[]]$Rows)
    foreach ($row in $Rows) {
        if ($null -eq $row) { continue }
        foreach ($field in $script:NameFields) { Add-KnownName (Get-Prop $row $field) }
        $tags = Get-Prop $row 'Tags'
        if ($tags) {
            try {
                $parsed = "$tags" | ConvertFrom-Json
                if ($parsed) { foreach ($p in $parsed.PSObject.Properties) { Add-KnownName $p.Name; Add-KnownName $p.Value } }
            } catch { Add-KnownName $tags }
        }
    }
}

# endregion

# region Facts

function Test-AvdFactsSchemaProperty {
    <#
    .SYNOPSIS
        Returns $true when the C11 JSON schema at -SchemaPath (defaulting to the vendored
        contracts/current-state-facts.schema.json) declares the given property path.
    #>
    [CmdletBinding()]
    param(
        [string]$SchemaPath = '',
        [Parameter(Mandatory)][string[]]$PropertyPath
    )

    $resolvedPath = if (-not [string]::IsNullOrWhiteSpace($SchemaPath)) {
        $SchemaPath
    } elseif ($PSScriptRoot) {
        Join-Path $PSScriptRoot 'contracts/current-state-facts.schema.json'
    } else {
        'contracts/current-state-facts.schema.json'
    }
    if ([string]::IsNullOrWhiteSpace($resolvedPath) -or -not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        return $false
    }
    try {
        $schemaText = [System.IO.File]::ReadAllText($resolvedPath)
        if ([string]::IsNullOrWhiteSpace($schemaText)) { return $false }
        $node = $schemaText | ConvertFrom-Json
        foreach ($seg in $PropertyPath) {
            if ($null -eq $node) { return $false }
            if ($node -is [System.Collections.IDictionary]) {
                if (-not $node.Contains($seg) -or $null -eq $node[$seg]) { return $false }
                $node = $node[$seg]
            } else {
                $p = $node.PSObject.Properties[$seg]
                if ($null -eq $p -or $null -eq $p.Value) { return $false }
                $node = $p.Value
            }
        }
        return $true
    } catch {
        return $false
    }
}

function Get-AvdBuiltInPolicyDefinitionNames {
    <#
    .SYNOPSIS
        Returns sorted unique allowlisted official Microsoft AVD built-in policy/initiative
        DisplayNames from collected policy assignments ONLY when the target C11 schema
        declares properties.subscriptions.items.properties.policy.properties.builtInDefinitions.
        Returns $null when suppressed by the schema (e.g., pinned v5.8.0). Zero GUIDs.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Required contract helper name Get-AvdBuiltInPolicyDefinitionNames')]
    [CmdletBinding()]
    param(
        [object[]]$PolicyAssignments = @(),
        [string]$SchemaPath = $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'contracts/current-state-facts.schema.json' } else { 'contracts/current-state-facts.schema.json' })
    )

    $schemaHasField = $false
    if (-not [string]::IsNullOrWhiteSpace($SchemaPath) -and (Test-Path -LiteralPath $SchemaPath -PathType Leaf)) {
        try {
            $schemaText = [System.IO.File]::ReadAllText($SchemaPath)
            if (-not [string]::IsNullOrWhiteSpace($schemaText)) {
                $node = $schemaText | ConvertFrom-Json
                $ok = $true
                foreach ($seg in @('properties', 'subscriptions', 'items', 'properties', 'policy', 'properties', 'builtInDefinitions')) {
                    if ($null -eq $node) { $ok = $false; break }
                    if ($node -is [System.Collections.IDictionary]) {
                        if (-not $node.Contains($seg) -or $null -eq $node[$seg]) { $ok = $false; break }
                        $node = $node[$seg]
                    } else {
                        $p = $node.PSObject.Properties[$seg]
                        if ($null -eq $p -or $null -eq $p.Value) { $ok = $false; break }
                        $node = $p.Value
                    }
                }
                $schemaHasField = $ok
            }
        } catch {
            $schemaHasField = $false
        }
    }
    if (-not $schemaHasField) { return $null }

    $officialNames = @(
        # Desktop Virtualization (11)
        'Configure Azure Virtual Desktop hostpool resources to use private DNS zones',
        'Configure Azure Virtual Desktop hostpools with private endpoints',
        'Azure Virtual Desktop hostpools should disable public network access only on session hosts',
        'Configure Azure Virtual Desktop hostpools to disable public network access only for session hosts',
        'Configure Azure Virtual Desktop workspace resources to use private DNS zones',
        'Configure Azure Virtual Desktop workspaces with private endpoints',
        'Azure Virtual Desktop workspaces should disable public network access',
        'Azure Virtual Desktop hostpools should disable public network access',
        'Configure Azure Virtual Desktop hostpools to disable public network access',
        'Azure Virtual Desktop service should use private link',
        'Configure Azure Virtual Desktop workspaces to disable public network access',
        # Monitoring DINE (15 Commercial + 3 Azure Government sharing singular Log Analytics names)
        'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Event Hub',
        'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Event Hub',
        'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Event Hub',
        'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Event Hub',
        'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Log Analytics',
        'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Log Analytics',
        'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Log Analytics',
        'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Log Analytics',
        'Enable logging by category group for Application groups (microsoft.desktopvirtualization/applicationgroups) to Storage',
        'Enable logging by category group for Host pools (microsoft.desktopvirtualization/hostpools) to Storage',
        'Enable logging by category group for Scaling plans (microsoft.desktopvirtualization/scalingplans) to Storage',
        'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Storage',
        'Enable logging by category group for Application group (microsoft.desktopvirtualization/applicationgroups) to Log Analytics',
        'Enable logging by category group for Host pool (microsoft.desktopvirtualization/hostpools) to Log Analytics',
        'Enable logging by category group for Workspace (microsoft.desktopvirtualization/workspaces) to Log Analytics',
        # Mission (3 Commercial + 3 Azure Government)
        'Azure Virtual Desktop Host Pools should restrict RDP property configurations',
        'Azure Virtual Desktop Host Pools should not allow links to external private endpoints',
        'Azure Virtual Desktop Workspaces should not allow links to external private endpoints',
        # Initiatives (4 commercial allLogs/Mission + 1 Azure Gov Mission sharing displayName)
        'Enable allLogs category group resource logging for supported resources to Event Hub',
        'Enable allLogs category group resource logging for supported resources to Log Analytics',
        'Enable allLogs category group resource logging for supported resources to storage',
        'Control the use of AVD for Cloud in Mission Platforms'
    )
    $allowlist = @{}
    foreach ($n in $officialNames) { $allowlist[$n] = $n }

    $matched = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($row in @($PolicyAssignments)) {
        if ($null -eq $row) { continue }
        $candidate = ''
        if ($row -is [System.Collections.IDictionary]) {
            if ($row.Contains('BuiltInDefinitionName') -and $null -ne $row['BuiltInDefinitionName']) {
                $candidate = "$($row['BuiltInDefinitionName'])".Trim()
            } elseif ($row.Contains('Properties') -and $row['Properties'] -is [System.Collections.IDictionary] -and $row['Properties'].Contains('BuiltInDefinitionName') -and $null -ne $row['Properties']['BuiltInDefinitionName']) {
                $candidate = "$($row['Properties']['BuiltInDefinitionName'])".Trim()
            }
        } else {
            $p = $row.PSObject.Properties['BuiltInDefinitionName']
            if ($null -ne $p -and $null -ne $p.Value) {
                $candidate = "$($p.Value)".Trim()
            } else {
                $propsObj = $row.PSObject.Properties['Properties']
                if ($null -ne $propsObj -and $null -ne $propsObj.Value) {
                    $nested = $propsObj.Value.PSObject.Properties['BuiltInDefinitionName']
                    if ($null -ne $nested -and $null -ne $nested.Value) {
                        $candidate = "$($nested.Value)".Trim()
                    }
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and $allowlist.ContainsKey($candidate)) {
            [void]$matched.Add($allowlist[$candidate])
        }
    }

    $sorted = @($matched | Sort-Object)
    return , $sorted
}

function Get-SubscriptionFact {
    param([string]$Directory, [string]$SubscriptionId, [string]$CollectedUtc, [object[]]$ManagedDevices = $null, [hashtable]$AzureLocalAccumulator = $null, [string]$SchemaPath = '', [bool]$SkipTagWaiverFallback = $false)

    $ds = @{}
    foreach ($n in @('resource-groups', 'arm-resources', 'virtual-networks', 'subnets', 'nsgs', 'nsg-rules',
            'route-tables', 'public-ips', 'virtual-machines', 'vm-extensions', 'storage-accounts', 'key-vaults',
            'log-analytics-workspaces', 'recovery-services-vaults', 'private-endpoints', 'policy-assignments',
            'role-assignments', 'avd-host-pools', 'avd-workspaces', 'avd-application-groups', 'avd-session-hosts')) {
        $ds[$n] = @(Read-Dataset -Directory $Directory -Name $n)
        Add-KnownNamesFrom $ds[$n]
    }

    # The collector's rebuild/ rows hold what the datasets don't: VM security profiles, file service
    # settings, the storage identity source and Defender plans. An older package has none of them,
    # and those facts are left out (a check then reads them as unknown).
    $rebuild = Join-Path $Directory 'rebuild'
    $emitHpSizing = Test-AvdFactsSchemaProperty -SchemaPath $SchemaPath -PropertyPath @('properties', 'subscriptions', 'items', 'properties', 'hostPools', 'items', 'properties', 'sizing')
    $emitHpCapacity = Test-AvdFactsSchemaProperty -SchemaPath $SchemaPath -PropertyPath @('properties', 'subscriptions', 'items', 'properties', 'hostPools', 'items', 'properties', 'regionalCapacityStatus')
    $rbById = @{}
    foreach ($type in @('microsoft.compute-virtualmachines', 'microsoft.storage-storageaccounts', 'microsoft.keyvault-vaults', 'microsoft.desktopvirtualization-hostpools')) {
        foreach ($row in @(Read-JsonFile -Path (Join-Path $rebuild "resources/$type.json"))) {
            if ($type -eq 'microsoft.keyvault-vaults') {
                Add-KnownName (Get-Prop $row 'name')
                Add-KnownName (Get-Prop $row 'id')
            }
            $rid = "$(Get-Prop $row 'id' '')".ToLowerInvariant()
            if ($rid) { $rbById[$rid] = $row }
        }
    }
    $diskById = @{}
    if ($emitHpSizing) {
        foreach ($dk in @(Read-JsonFile -Path (Join-Path $rebuild 'resources/microsoft.compute-disks.json'))) {
            Add-KnownName (Get-Prop $dk 'name')
            Add-KnownName (Get-Prop $dk 'id')
            $dkId = "$(Get-Prop $dk 'id' '')".ToLowerInvariant()
            if ($dkId) { $diskById[$dkId] = $dk }
        }
    }
    $capRows = @()
    if ($emitHpCapacity) {
        $capFile = Join-Path $rebuild 'rest/compute-capacity.json'
        if (Test-Path -LiteralPath $capFile) {
            $capRows = @(Read-JsonFile -Path $capFile | Where-Object { $null -ne $_ })
        }
    }
    $extRows = @(Read-JsonFile -Path (Join-Path $rebuild 'resources/microsoft.compute-virtualmachines-extensions.json'))
    $epFile = Join-Path $rebuild 'resources/microsoft.powerplatform-enterprisepolicies.json'
    $epRows = if (Test-Path -LiteralPath $epFile) { @(Read-JsonFile -Path $epFile) } else { $null }
    $spFile = Join-Path $rebuild 'resources/microsoft.desktopvirtualization-scalingplans.json'
    $scaledPools = $null
    if (Test-Path -LiteralPath $spFile) {
        $scaledPools = @{}
        foreach ($sp in @(Read-JsonFile -Path $spFile)) {
            Add-KnownName (Get-Prop $sp 'name')
            Add-KnownName (Get-Prop $sp 'id')
            foreach ($ref in @(Get-PathValue $sp 'properties.hostPoolReferences' @())) {
                $hpRef = "$(Get-Prop $ref 'hostPoolArmPath' '')".ToLowerInvariant()
                $enabled = Get-Prop $ref 'scalingPlanEnabled'
                if ($hpRef -and "$enabled".ToLowerInvariant() -ne 'false') {
                    $scaledPools[$hpRef] = $true
                }
            }
        }
    }
    $budgetsFile = Join-Path $rebuild 'rest/budgets.json'
    $budgetsFact = $null
    if (Test-Path -LiteralPath $budgetsFile) {
        $budgetItems = @()
        $hasOkRead = $false
        foreach ($row in @(Read-JsonFile -Path $budgetsFile)) {
            if ($null -ne (Get-Prop $row 'status')) {
                if ("$(Get-Prop $row 'status' '')" -eq 'ok') {
                    $hasOkRead = $true
                    $budgetItems += @(Get-Prop $row 'items' @())
                }
            } elseif ($null -ne $row) {
                $hasOkRead = $true
                $budgetItems += $row
            }
        }
        if ($hasOkRead) {
            foreach ($b in $budgetItems) { Add-KnownName (Get-Prop $b 'name'); Add-KnownName (Get-Prop $b 'id') }
            $withAg = 0
            foreach ($b in $budgetItems) {
                $notifs = Get-PathValue $b 'properties.notifications'
                $hasAg = $false
                if ($notifs -is [System.Collections.IDictionary]) {
                    foreach ($n in $notifs.Values) {
                        if ("$(Get-Prop $n 'enabled' 'true')".ToLowerInvariant() -ne 'false' -and @(Get-Prop $n 'contactGroups' @()).Count -gt 0) { $hasAg = $true }
                    }
                } elseif ($null -ne $notifs) {
                    foreach ($p in $notifs.PSObject.Properties) {
                        $n = $p.Value
                        if ("$(Get-Prop $n 'enabled' 'true')".ToLowerInvariant() -ne 'false' -and @(Get-Prop $n 'contactGroups' @()).Count -gt 0) { $hasAg = $true }
                    }
                }
                if ($hasAg) { $withAg++ }
            }
            $budgetsFact = [ordered]@{
                total           = [int]$budgetItems.Count
                withActionGroup = [int]$withAg
            }
        }
    }
    $advisorFile = Join-Path $rebuild 'resources/microsoft.advisor-recommendations.json'
    $advisorFact = $null
    if (Test-Path -LiteralPath $advisorFile) {
        $advRows = @(Read-JsonFile -Path $advisorFile)
        foreach ($adv in $advRows) {
            Add-KnownName (Get-Prop $adv 'name')
            Add-KnownName (Get-Prop $adv 'id')
            Add-KnownName (Get-PathValue $adv 'properties.impactedValue')
        }
        $costRows = @($advRows | Where-Object { "$(Get-PathValue $_ 'properties.category' '')" -eq 'Cost' })
        $unattachedDisks = @($costRows | Where-Object {
                "$(Get-PathValue $_ 'properties.impactedField' '')" -match '(?i)disks$' -or
                "$(Get-PathValue $_ 'properties.shortDescription.problem' '')" -match '(?i)unattached.*disk'
            }).Count
        $rightSizeVms = @($costRows | Where-Object {
                "$(Get-PathValue $_ 'properties.impactedField' '')" -match '(?i)virtualMachines$' -or
                "$(Get-PathValue $_ 'properties.shortDescription.problem' '')" -match '(?i)(right-size|rightsize|underutilized)'
            }).Count
        $commitmentRecs = @($costRows | Where-Object {
                "$(Get-PathValue $_ 'properties.impactedField' '')" -match '(?i)(reservedInstances|reservation|savingsPlan)' -or
                "$(Get-PathValue $_ 'properties.shortDescription.problem' '')" -match '(?i)(reserved instance|reservation|savings plan|virtual machine.*reserved)' -or
                "$(Get-PathValue $_ 'properties.shortDescription.solution' '')" -match '(?i)(reserved instance|reservation|savings plan)' -or
                "$(Get-PathValue $_ 'properties.extendedProperties.recommendationType' '')" -match '(?i)(ReservedInstance|SavingsPlan)' -or
                "$(Get-PathValue $_ 'properties.extendedProperties.reservedResourceType' '')" -ne ''
            }).Count
        $advisorFact = [ordered]@{
            recommendations           = Get-CountMap @($advRows | ForEach-Object { Get-PathValue $_ 'properties.category' }) '^[A-Za-z]{2,40}$'
            unattachedDisks           = [int]$unattachedDisks
            rightSizeVms              = [int]$rightSizeVms
            commitmentRecommendations = [int]$commitmentRecs
        }
    }
    $fileServices = @{}
    foreach ($read in @(Read-JsonFile -Path (Join-Path $rebuild 'rest/file-services.json'))) {
        if ("$(Get-Prop $read 'status' '')" -ne 'ok') { continue }
        $item = @(Get-Prop $read 'items' @()) | Select-Object -First 1
        if ($null -ne $item) { $fileServices["$(Get-Prop $read 'parentId' '')".ToLowerInvariant()] = $item }
    }
    $hpGraphicsDiag = @{}
    foreach ($read in @(Read-JsonFile -Path (Join-Path $rebuild 'rest/diagnostic-settings.json'))) {
        if ("$(Get-Prop $read 'status' '')" -ne 'ok') { continue }
        $parentId = "$(Get-Prop $read 'parentId' '')".ToLowerInvariant()
        if (-not $parentId) { continue }
        $hasGfxDiag = $false
        foreach ($dsItem in @(Get-Prop $read 'items' @())) {
            $wsId = "$(Get-PathValue $dsItem 'properties.workspaceId' '')".Trim()
            if (-not $wsId) { continue }
            foreach ($logCfg in @(Get-PathValue $dsItem 'properties.logs' @())) {
                $isEnabled = (Get-Prop $logCfg 'enabled')
                if ($null -eq $isEnabled -or "$isEnabled".ToLowerInvariant() -ne 'true') { continue }
                $cat = "$(Get-Prop $logCfg 'category' '')"
                $grp = "$(Get-Prop $logCfg 'categoryGroup' '')"
                if ($cat -eq 'ConnectionGraphics' -or $grp -eq 'allLogs') {
                    $hasGfxDiag = $true
                    break
                }
            }
            if ($hasGfxDiag) { break }
        }
        $hpGraphicsDiag[$parentId] = $hasGfxDiag
    }
    $diagCheckedForSt = @{}
    $selfLoopBySt = @{}
    $storageDiagItemCount = 0
    $hasAnyStorageDiagFile = $false
    foreach ($diagRel in @('rest/storage-blob-diagnostic-settings.json', 'rest/storage-account-diagnostic-settings.json', 'rest/storage-diagnostic-settings.json')) {
        $diagPath = Join-Path $rebuild $diagRel
        if (-not (Test-Path -LiteralPath $diagPath)) { continue }
        $hasAnyStorageDiagFile = $true
        foreach ($read in @(Read-JsonFile -Path $diagPath)) {
            $parentId = "$(Get-Prop $read 'parentId' '')".ToLowerInvariant()
            if (-not $parentId) { continue }
            $status = "$(Get-Prop $read 'status' 'ok')"
            if ($status -in @('ok', 'none')) { $diagCheckedForSt[$parentId] = $true }
            if ($status -ne 'ok') { continue }
            foreach ($dsItem in @(Get-Prop $read 'items' @())) {
                $storageDiagItemCount++
                Add-KnownName (Get-Prop $dsItem 'name')
                Add-KnownName (Get-Prop $dsItem 'id')
                $targetSaId = "$(Get-PathValue $dsItem 'properties.storageAccountId' '')".Trim().ToLowerInvariant()
                if ($targetSaId -eq $parentId) {
                    $logsCfg = @(Get-PathValue $dsItem 'properties.logs' @())
                    $metricsCfg = @(Get-PathValue $dsItem 'properties.metrics' @())
                    $hasEnabledSink = (@($logsCfg | Where-Object { Test-True (Get-Prop $_ 'enabled') }).Count -gt 0) -or (@($metricsCfg | Where-Object { Test-True (Get-Prop $_ 'enabled') }).Count -gt 0)
                    if ($hasEnabledSink -or ($logsCfg.Count -eq 0 -and $metricsCfg.Count -eq 0)) {
                        $selfLoopBySt[$parentId] = $true
                    }
                }
            }
        }
    }
    $containersCheckedForSt = @{}
    $lockedWormBySt = @{}
    $containersPath = Join-Path $rebuild 'rest/blob-containers.json'
    if (Test-Path -LiteralPath $containersPath) {
        foreach ($read in @(Read-JsonFile -Path $containersPath)) {
            $parentId = "$(Get-Prop $read 'parentId' '')".ToLowerInvariant()
            if (-not $parentId) { continue }
            $status = "$(Get-Prop $read 'status' 'ok')"
            if ($status -in @('ok', 'none')) { $containersCheckedForSt[$parentId] = $true }
            if ($status -ne 'ok') { continue }
            foreach ($cItem in @(Get-Prop $read 'items' @())) {
                Add-KnownName (Get-Prop $cItem 'name')
                Add-KnownName (Get-Prop $cItem 'id')
                $hasImp = Test-True (Get-PathValue $cItem 'properties.hasImmutabilityPolicy')
                $hasHold = Test-True (Get-PathValue $cItem 'properties.hasLegalHold')
                $impState = "$(Get-PathValue $cItem 'properties.immutabilityPolicy.state' '')".ToLowerInvariant()
                if (($hasImp -and $impState -ne 'unlocked') -or $impState -eq 'locked' -or $hasHold) {
                    $lockedWormBySt[$parentId] = $true
                }
            }
        }
    }
    $pricingFile = Join-Path $rebuild 'resources/microsoft.security-pricings.json'
    $defenderPlans = $null
    if (Test-Path -LiteralPath $pricingFile) {
        $defenderPlans = [ordered]@{}
        foreach ($row in @(Read-JsonFile -Path $pricingFile | Sort-Object { "$(Get-Prop $_ 'name' '')" })) {
            $plan = "$(Get-Prop $row 'name' '')"
            $tier = "$(Get-PathValue $row 'properties.pricingTier' '')"
            if ($plan -cmatch '^[A-Za-z][A-Za-z0-9]{1,40}$' -and $tier -in @('Free', 'Standard')) { $defenderPlans[$plan] = $tier }
        }
    }
    $galleryVerFile = Join-Path $rebuild 'resources/microsoft.compute-galleries-images-versions.json'
    $galleryRegionsById = $null
    if (Test-Path -LiteralPath $galleryVerFile) {
        $galleryRegionsById = @{}
        foreach ($gv in @(Read-JsonFile -Path $galleryVerFile)) {
            Add-KnownName (Get-Prop $gv 'name')
            Add-KnownName (Get-Prop $gv 'id')
            $gvId = "$(Get-Prop $gv 'id' '')".ToLowerInvariant()
            $regCount = @(Get-PathValue $gv 'properties.publishingProfile.targetRegions' @()).Count
            if ($gvId) {
                $galleryRegionsById[$gvId] = [int]$regCount
                if ($gvId -match '^(.*?/galleries/[^/]+/images/[^/]+)/versions/') {
                    $defId = $Matches[1]
                    if (-not $galleryRegionsById.ContainsKey($defId) -or $regCount -gt $galleryRegionsById[$defId]) {
                        $galleryRegionsById[$defId] = [int]$regCount
                    }
                }
            }
        }
    }
    $backupItemsFile = Join-Path $rebuild 'resources/microsoft.recoveryservices-vaults-backupfabrics-protectioncontainers-protecteditems.json'
    $hasBackupItems = Test-Path -LiteralPath $backupItemsFile
    $backupVmIds = @{}
    $backupStById = @{}
    if ($hasBackupItems) {
        foreach ($bi in @(Read-JsonFile -Path $backupItemsFile)) {
            Add-KnownName (Get-Prop $bi 'name')
            Add-KnownName (Get-Prop $bi 'id')
            $srcId = "$(Get-PathValue $bi 'properties.sourceResourceId' (Get-PathValue $bi 'properties.virtualMachineId' ''))".ToLowerInvariant()
            if ($srcId) {
                Add-KnownName $srcId
                if ($srcId -match '/providers/microsoft\.compute/virtualmachines/') {
                    $backupVmIds[$srcId] = $true
                } elseif ($srcId -match '/providers/microsoft\.storage/storageaccounts/') {
                    $rawTier = "$(Get-PathValue $bi 'properties.protectionPolicyType' (Get-PathValue $bi 'properties.backupTier' 'vaulted'))".ToLowerInvariant()
                    $tierVal = if ($rawTier -match 'snapshot') { 'snapshot' } else { 'vaulted' }
                    $rawJob = "$(Get-PathValue $bi 'properties.lastBackupStatus' '')".ToLowerInvariant()
                    $jobVal = if ($rawJob -in @('completed', 'succeeded')) { 'succeeded' }
                    elseif ($rawJob -eq 'failed') { 'failed' }
                    elseif ($rawJob -in @('inprogress', 'in-progress')) { 'in-progress' }
                    else { 'none' }
                    $backupStById[$srcId] = @{ Tier = $tierVal; LastJob = $jobVal }
                }
            }
        }
    }
    $asrItemsFile = Join-Path $rebuild 'resources/microsoft.recoveryservices-vaults-replicationfabrics-replicationprotectioncontainers-replicationprotecteditems.json'
    $hasAsrItems = [System.IO.File]::Exists((ConvertTo-SafeLongPath -Path $asrItemsFile))
    $replicatedVmIds = @{}
    if ($hasAsrItems) {
        foreach ($ri in @(Read-JsonFile -Path $asrItemsFile)) {
            Add-KnownName (Get-Prop $ri 'name')
            Add-KnownName (Get-Prop $ri 'id')
            $srcVmId = "$(Get-PathValue $ri 'properties.providerSpecificDetails.dataSourceInfo.resourceId' (Get-PathValue $ri 'properties.sourceResourceId' ''))".ToLowerInvariant()
            if ($srcVmId) {
                Add-KnownName $srcVmId
                $replicatedVmIds[$srcVmId] = $true
            }
        }
    }
    $secAssessFile = Join-Path $rebuild 'resources/microsoft.security-assessments.json'
    $hasSecAssess = Test-Path -LiteralPath $secAssessFile
    $edrMissingVms = @{}
    $vulnFindingVms = @{}
    if ($hasSecAssess) {
        foreach ($sa in @(Read-JsonFile -Path $secAssessFile)) {
            Add-KnownName (Get-Prop $sa 'name')
            Add-KnownName (Get-Prop $sa 'id')
            $resId = "$(Get-PathValue $sa 'properties.resourceDetails.Id' (Get-PathValue $sa 'properties.resourceDetails.id' ''))".ToLowerInvariant()
            if (-not $resId) {
                $saId = "$(Get-Prop $sa 'id' '')".ToLowerInvariant()
                if ($saId -match '^(.*?)/providers/microsoft\.security/assessments/') { $resId = $Matches[1] }
            }
            if ($resId) { Add-KnownName $resId }
            $code = "$(Get-PathValue $sa 'properties.status.code' '')".ToLowerInvariant()
            if ($resId -and $code -eq 'unhealthy') {
                $disp = "$(Get-PathValue $sa 'properties.displayName' '') $(Get-Prop $sa 'name' '')"
                if ($disp -match '(?i)(endpoint protection|edr|mde|defender for endpoint)') { $edrMissingVms[$resId] = $true }
                if ($disp -match '(?i)(vulnerability|vulnerabilities)') { $vulnFindingVms[$resId] = $true }
            }
        }
    }

    $vmById = @{}
    foreach ($vm in $ds['virtual-machines']) {
        $id = "$(Get-Prop $vm 'Id' '')".ToLowerInvariant()
        if ($id) { $vmById[$id] = $vm }
    }
    $collected = $null
    if ($CollectedUtc) { $collected = [datetime]::Parse($CollectedUtc, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime() }

    # Azure Local and Arc-enabled server inventory (optional rebuild datasets)
    $hciClustersFile = Join-Path $rebuild 'resources/microsoft.azurestackhci-clusters.json'
    $customLocFile = Join-Path $rebuild 'resources/microsoft.extendedlocation-customlocations.json'
    $hciVmInstFile = Join-Path $rebuild 'resources/microsoft.azurestackhci-virtualmachineinstances.json'
    $arcMachinesFile = Join-Path $rebuild 'resources/microsoft.hybridcompute-machines.json'
    $arcExtFile = Join-Path $rebuild 'resources/microsoft.hybridcompute-machines-extensions.json'
    $hasAzureLocalData = (Test-Path -LiteralPath $hciClustersFile) -or (Test-Path -LiteralPath $customLocFile) -or (Test-Path -LiteralPath $hciVmInstFile) -or (Test-Path -LiteralPath $arcMachinesFile)
    $hciClusters = if (Test-Path -LiteralPath $hciClustersFile) { @(Read-JsonFile -Path $hciClustersFile | Where-Object { $null -ne $_ }) } else { @() }
    $hciClusters23h2Plus = 0
    foreach ($cl in $hciClusters) {
        Add-KnownName (Get-Prop $cl 'name')
        Add-KnownName (Get-Prop $cl 'id')
        $status = "$(Get-PathValue $cl 'properties.status' '')".ToLowerInvariant()
        $osVer = "$(Get-PathValue $cl 'properties.reportedProperties.clusterVersion' (Get-PathValue $cl 'properties.softwareAssuranceProperties.softwareAssuranceStatus' ''))"
        $is23h2Plus = ($osVer -match '(^|[^0-9])(2[3-9]|[3-9][0-9])H[12]' -or $osVer -match '^10\.0\.(25398|26[0-9]{3})')
        if ($status -in @('connected', 'connectedrecently', 'succeeded') -and ($is23h2Plus -or $osVer -eq '')) {
            $hciClusters23h2Plus++
        }
    }
    $customLocations = if (Test-Path -LiteralPath $customLocFile) { @(Read-JsonFile -Path $customLocFile | Where-Object { $null -ne $_ }) } else { @() }
    foreach ($loc in $customLocations) {
        Add-KnownName (Get-Prop $loc 'name')
        Add-KnownName (Get-Prop $loc 'id')
    }
    $hciVmInstances = if (Test-Path -LiteralPath $hciVmInstFile) { @(Read-JsonFile -Path $hciVmInstFile | Where-Object { $null -ne $_ }) } else { @() }
    $hciVmInstanceIds = @{}
    foreach ($vmi in $hciVmInstances) {
        Add-KnownName (Get-Prop $vmi 'name')
        Add-KnownName (Get-Prop $vmi 'id')
        $vmiId = "$(Get-Prop $vmi 'id' '')".ToLowerInvariant()
        if ($vmiId) { $hciVmInstanceIds[$vmiId] = $true }
    }
    $arcMachines = if (Test-Path -LiteralPath $arcMachinesFile) { @(Read-JsonFile -Path $arcMachinesFile | Where-Object { $null -ne $_ }) } else { @() }
    $arcMachineById = @{}
    $arcMachineMetaById = @{}
    $arcConnectedMachines = 0
    foreach ($am in $arcMachines) {
        Add-KnownName (Get-Prop $am 'name')
        Add-KnownName (Get-Prop $am 'id')
        Add-KnownName (Get-PathValue $am 'properties.domainName')
        Add-KnownName (Get-PathValue $am 'properties.dnsFqdn')
        Add-KnownName (Get-PathValue $am 'properties.adFqdn')
        Add-KnownName (Get-PathValue $am 'properties.detectedProperties.domainName')
        Add-KnownName (Get-PathValue $am 'properties.osProfile.computerName')
        $amId = "$(Get-Prop $am 'id' '')".ToLowerInvariant()
        $amStatus = "$(Get-PathValue $am 'properties.status' '')".ToLowerInvariant()
        if ($amStatus -eq 'connected') { $arcConnectedMachines++ }
        if ($amId) {
            $arcMachineById[$amId] = $amStatus
            $arcMachineMetaById[$amId] = $am
        }
    }
    $arcCloudDevExtFailedByMachine = @{}
    $arcJoinExtByMachine = @{}
    if (Test-Path -LiteralPath $arcExtFile) {
        foreach ($aext in @(Read-JsonFile -Path $arcExtFile)) {
            Add-KnownName (Get-Prop $aext 'name')
            Add-KnownName (Get-Prop $aext 'id')
            $aextId = "$(Get-Prop $aext 'id' '')".ToLowerInvariant()
            $aextType = "$(Get-PathValue $aext 'properties.type' (Get-Prop $aext 'name' ''))"
            $aextState = "$(Get-PathValue $aext 'properties.provisioningState' '')"
            if ($aextId -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)/extensions/') {
                $mKey = $Matches[1]
                if ($aextType -match 'CloudDeviceExtension' -and $aextState -ne 'Succeeded') {
                    $arcCloudDevExtFailedByMachine[$mKey] = $true
                }
                if (-not $arcJoinExtByMachine.ContainsKey($mKey)) {
                    $arcJoinExtByMachine[$mKey] = @{ hasAad = $false; hasAdJoin = $false }
                }
                if ($aextType -eq 'AADLoginForWindows') { $arcJoinExtByMachine[$mKey].hasAad = $true }
                elseif ($aextType -eq 'JsonADDomainExtension') { $arcJoinExtByMachine[$mKey].hasAdJoin = $true }
            }
        }
    }
    $arcRbacByPoolId = @{}
    $arcRbacFile = Join-Path $rebuild 'rest/arc-rbac.json'
    if (Test-Path -LiteralPath $arcRbacFile) {
        foreach ($r in @(Read-JsonFile -Path $arcRbacFile)) {
            $pidKey = "$(Get-Prop $r 'parentId' (Get-Prop $r 'hostPoolId' ''))".ToLowerInvariant()
            if (-not $pidKey) { continue }
            $assigned = Get-Prop $r 'assigned'
            if ($assigned -is [bool]) {
                $arcRbacByPoolId[$pidKey] = [bool]$assigned
            }
        }
    }

    # Host pools, keyed by name for the session hosts and by ID for the application groups
    $hostPools = @()
    $hpByName = @{}
    $hpById = @{}
    $hpRowByName = @{}
    foreach ($hp in $ds['avd-host-pools']) {
        $id = "$(Get-Prop $hp 'Id' '')"
        $rdp = @()
        foreach ($pair in ("$(Get-Prop $hp 'CustomRdpProperty' '')" -split ';')) {
            $propName = ($pair -split ':')[0].Trim().ToLowerInvariant()
            if ($propName -match '^[a-z][a-z0-9 ]{1,40}$') { $rdp += $propName }
        }
        $entry = [ordered]@{
            id                    = Get-Pseudonym 'hp' $id
            region                = Get-PublicValue (Get-Prop $hp 'Location') '^[a-z0-9]{2,40}$'
            type                  = Get-PublicValue (Get-Prop $hp 'HostPoolType') '^[A-Za-z]{2,40}$'
            loadBalancer          = Get-PublicValue (Get-Prop $hp 'LoadBalancerType') '^[A-Za-z]{2,40}$'
            preferredAppGroupType = Get-PublicValue (Get-Prop $hp 'PreferredAppGroupType') '^[A-Za-z]{2,40}$'
            maxSessionLimit       = $null
            validationEnvironment = Get-OptionalBool (Get-Prop $hp 'ValidationEnvironment')
            startVmOnConnect      = Get-OptionalBool (Get-Prop $hp 'StartVMOnConnect')
            rdpProperties         = @($rdp | Sort-Object -Unique)
            redirection           = Get-RedirectionFact "$(Get-Prop $hp 'CustomRdpProperty' '')"
            appGroups             = [ordered]@{}
            sessionHosts          = $null
            vmSizes               = [ordered]@{}
            images                = @()
        }
        $limit = Get-Prop $hp 'MaxSessionLimit'
        if ($null -ne $limit -and "$limit" -match '^\d+$') { $entry.maxSessionLimit = [int]"$limit" }
        $rawRdp = "$(Get-Prop $hp 'CustomRdpProperty' '')"
        if ($null -ne (Get-Prop $hp 'CustomRdpProperty')) {
            $entry.entraSso = if ($rawRdp -match '(?i)(^|;)enablerdsaadauth:i:1($|;)') { 'enabled' } else { 'disabled' }
        }
        if ($ds['role-assignments'].Count -gt 0) {
            $entry.directUserAssignments = [int]@($ds['role-assignments'] | Where-Object {
                    "$(Get-Prop $_ 'RoleDefinitionName' '')" -eq 'Desktop Virtualization User' -and "$(Get-Prop $_ 'ObjectType' '')" -eq 'User'
                }).Count
        }
        if ($null -ne $scaledPools -and $id) {
            $spMethod = if ($scaledPools.ContainsKey($id.ToLowerInvariant())) { 'power-management' } else { 'none' }
            $entry.scalingPlan = [ordered]@{ method = $spMethod }
        }
        if ($id -and $hpGraphicsDiag.ContainsKey($id.ToLowerInvariant())) {
            $entry.graphicsDiagnosticsEnabled = [bool]$hpGraphicsDiag[$id.ToLowerInvariant()]
        }
        $hostPools += $entry
        $poolKey = "$(Get-Prop $hp 'Name' '')".ToLowerInvariant()
        $hpByName[$poolKey] = $entry
        $hpRowByName[$poolKey] = $hp
        if ($id) { $hpById[$id.ToLowerInvariant()] = $entry }
    }

    $agTypes = @{}
    foreach ($ag in $ds['avd-application-groups']) {
        $hpId = "$(Get-Prop $ag 'HostPoolArmPath' '')".ToLowerInvariant()
        if (-not $hpById.ContainsKey($hpId)) { continue }
        if (-not $agTypes.ContainsKey($hpId)) { $agTypes[$hpId] = @() }
        $agTypes[$hpId] += Get-Prop $ag 'ApplicationGroupType'
    }
    foreach ($k in $agTypes.Keys) { $hpById[$k].appGroups = Get-CountMap $agTypes[$k] '^[A-Za-z]{2,40}$' }

    $shByPool = @{}
    foreach ($sh in $ds['avd-session-hosts']) {
        $pool = "$(Get-Prop $sh 'HostPool' '')".ToLowerInvariant()
        if (-not $shByPool.ContainsKey($pool)) { $shByPool[$pool] = @() }
        $shByPool[$pool] += $sh
    }
    foreach ($pool in $hpByName.Keys) {
        $entry = $hpByName[$pool]
        $hosts = @()
        if ($shByPool.ContainsKey($pool)) { $hosts = @($shByPool[$pool]) }
        $stale = 0
        $sessions = 0
        foreach ($h in $hosts) {
            $s = Get-Prop $h 'Sessions'
            if ("$s" -match '^\d+$') { $sessions += [int]"$s" }
            $beat = ConvertTo-Utc (Get-Prop $h 'LastHeartBeat')
            if ($collected -and $beat) {
                $age = $collected - [datetime]::Parse($beat, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
                if ($age.TotalMinutes -gt 30) { $stale++ }
            }
        }
        $vms = @($hosts | ForEach-Object {
                $vmId = "$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()
                if ($vmById.ContainsKey($vmId)) { $vmById[$vmId] }
            })
        $entry.sessionHosts = [ordered]@{
            total            = $hosts.Count
            status           = Get-CountMap @($hosts | ForEach-Object { Get-Prop $_ 'Status' }) '^[A-Za-z]{2,40}$'
            allowNewSession  = @($hosts | Where-Object { Test-True (Get-Prop $_ 'AllowNewSession') }).Count
            assigned         = @($hosts | Where-Object { "$(Get-Prop $_ 'AssignedUser' '')" -ne '' }).Count
            sessions         = $sessions
            staleHeartbeat   = $stale
            agentVersions    = Get-CountMap @($hosts | ForEach-Object { Get-Prop $_ 'AgentVersion' }) '^[0-9][0-9.]{0,30}$'
            sxsStackVersions = Get-CountMap @($hosts | ForEach-Object { Get-Prop $_ 'SxSStackVersion' }) '^[A-Za-z0-9][A-Za-z0-9._-]{0,40}$'
            osVersions       = Get-CountMap @($hosts | ForEach-Object { Get-Prop $_ 'OSVersion' }) '^[0-9][0-9.]{0,30}$'
            updateStates     = Get-CountMap @($hosts | ForEach-Object { Get-Prop $_ 'UpdateState' }) '^[A-Za-z]{2,40}$'
        }
        $rbVms = @($hosts | ForEach-Object {
                $vmId = "$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()
                if ($rbById.ContainsKey($vmId)) { $rbById[$vmId] }
            })
        if ($rbVms.Count -gt 0) {
            $trusted = @($rbVms | Where-Object { Test-TrustedLaunch $_ }).Count
            $entry.sessionHosts.trustedLaunch = $trusted
            $entry.sessionHosts.notTrustedLaunch = $rbVms.Count - $trusted
            $hibernating = @($rbVms | Where-Object { Test-True (Get-PathValue $_ 'properties.additionalCapabilities.hibernationEnabled') }).Count
            $entry.sessionHosts.hibernation = [int]$hibernating
            if (@($rbVms | Where-Object { $null -ne (Get-Prop $_ 'zones') }).Count -gt 0) {
                $distinctZones = @($rbVms | ForEach-Object { @(Get-Prop $_ 'zones' @()) } | Where-Object { "$_" -ne '' } | ForEach-Object { "$_" } | Sort-Object -Unique)
                $unpinned = @($rbVms | Where-Object { @(Get-Prop $_ 'zones' @()).Count -eq 0 }).Count
                $entry.sessionHosts.zones = [int]$distinctZones.Count
                $entry.sessionHosts.unpinnedZones = [int]$unpinned
            }
            $imgRefs = @($rbVms | ForEach-Object { Get-PathValue $_ 'properties.storageProfile.imageReference' } | Where-Object { $null -ne $_ })
            if ($imgRefs.Count -gt 0) {
                $firstRef = $imgRefs[0]
                $imgRefId = "$(Get-Prop $firstRef 'id' '')".ToLowerInvariant()
                $imgPub = "$(Get-Prop $firstRef 'publisher' '')"
                if ($imgRefId -match '/providers/microsoft\.compute/galleries/') {
                    $entry.imageSource = 'gallery'
                    if ($null -ne $galleryRegionsById) {
                        if ($galleryRegionsById.ContainsKey($imgRefId)) {
                            $entry.imageRegions = [int]$galleryRegionsById[$imgRefId]
                        } elseif ($imgRefId -match '^(.*?/galleries/[^/]+/images/[^/]+)' -and $galleryRegionsById.ContainsKey($Matches[1])) {
                            $entry.imageRegions = [int]$galleryRegionsById[$Matches[1]]
                        }
                    }
                } elseif ($imgRefId -match '/providers/microsoft\.compute/images/') {
                    $entry.imageSource = 'managed'
                } elseif ($imgPub -ne '') {
                    $entry.imageSource = 'marketplace'
                } else {
                    $entry.imageSource = 'custom'
                }
            }
            $hpRow = $hpRowByName[$pool]
            $hpArmId = "$(Get-Prop $hpRow 'Id' '')".ToLowerInvariant()
            $hpCostTag = Test-CostAllocationTag -Row $hpRow -RebuildRow $(if ($hpArmId -and $rbById.ContainsKey($hpArmId)) { $rbById[$hpArmId] } else { $null })
            if ($null -ne $hpCostTag) { $entry.costAllocationTag = [bool]$hpCostTag }
            $tagChecked = 0
            $untagged = 0
            foreach ($h in $hosts) {
                $vmId = "$(Get-Prop $h 'ResourceId' '')".ToLowerInvariant()
                $vmRow = if ($vmById.ContainsKey($vmId)) { $vmById[$vmId] } else { $null }
                $rbVmRow = if ($rbById.ContainsKey($vmId)) { $rbById[$vmId] } else { $null }
                $hasCostTag = Test-CostAllocationTag -Row $vmRow -RebuildRow $rbVmRow
                if ($null -ne $hasCostTag) {
                    $tagChecked++
                    if (-not $hasCostTag) { $untagged++ }
                }
            }
            if ($tagChecked -gt 0) {
                $entry.sessionHosts.untaggedForCost = [int]$untagged
            }
        }
        $azureVmHosts = 0; $azureLocalHostCount = 0; $hybridArcHostCount = 0; $arcHostCount = 0; $arcAgentDisconnected = 0; $cloudDevExtFailed = 0
        $clientMultisessionOnHybrid = 0; $windowsServerEntraOnlyOnHybrid = 0
        foreach ($h in $hosts) {
            $resId = "$(Get-Prop $h 'ResourceId' '')".ToLowerInvariant()
            if (-not $resId) { continue }
            $isHci = ($resId -match '/providers/microsoft\.azurestackhci/virtualmachineinstances/' -or $hciVmInstanceIds.ContainsKey($resId))
            $isArc = (-not $isHci) -and ($resId -match '/providers/microsoft\.hybridcompute/machines/' -or $arcMachineById.ContainsKey($resId))
            if ($isHci) {
                $azureLocalHostCount++
                $arcHostCount++
                $arcMachineId = if ($resId -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)') { $Matches[1] } else { '' }
                if ($arcMachineId -and $arcMachineById.ContainsKey($arcMachineId)) {
                    if ($arcMachineById[$arcMachineId] -ne 'connected') { $arcAgentDisconnected++ }
                    if ($arcCloudDevExtFailedByMachine.ContainsKey($arcMachineId)) { $cloudDevExtFailed++ }
                }
            } elseif ($isArc) {
                $hybridArcHostCount++
                $arcHostCount++
                if ($arcMachineById.ContainsKey($resId) -and $arcMachineById[$resId] -ne 'connected') { $arcAgentDisconnected++ }
                if ($arcCloudDevExtFailedByMachine.ContainsKey($resId)) { $cloudDevExtFailed++ }
                $am = if ($arcMachineMetaById.ContainsKey($resId)) { $arcMachineMetaById[$resId] } else { $null }
                $osName = "$(Get-PathValue $am 'properties.osName' (Get-Prop $h 'OSName' ''))"
                $osSku = "$(Get-PathValue $am 'properties.osSku' (Get-PathValue $am 'properties.osEdition' (Get-Prop $h 'OSSku' '')))"
                $osCombined = "$osName $osSku".Trim()
                if ($osCombined -match '(?i)(multi-?session|serverrdsh|enterprise\s+for\s+virtual\s+desktops)' -and $osCombined -notmatch '(?i)windows\s+server') {
                    $clientMultisessionOnHybrid++
                }
                if ($osCombined -match '(?i)windows\s+server') {
                    $domainName = "$(Get-PathValue $am 'properties.domainName' (Get-PathValue $am 'properties.detectedProperties.domainName' ''))".Trim()
                    $joinType = "$(Get-PathValue $am 'properties.osProfile.windowsConfiguration.joinType' (Get-PathValue $am 'properties.joinType' (Get-PathValue $am 'properties.detectedProperties.joinType' '')))".Trim()
                    $extInfo = if ($arcJoinExtByMachine.ContainsKey($resId)) { $arcJoinExtByMachine[$resId] } else { $null }
                    $hasAd = [bool]($domainName -or ($null -ne $extInfo -and $extInfo.hasAdJoin) -or ($joinType -match '(?i)(adds|active\s*directory|hybrid|serverad)'))
                    $hasEntra = [bool](($null -ne $extInfo -and $extInfo.hasAad) -or ($joinType -match '(?i)^(azuread|entra|entra-?only)$'))
                    if ($hasEntra -and -not $hasAd) {
                        $windowsServerEntraOnlyOnHybrid++
                    }
                }
            } elseif ($resId -match '/providers/microsoft\.compute/virtualmachines/') {
                $azureVmHosts++
            }
        }
        if ($hasAzureLocalData -or $azureLocalHostCount -gt 0 -or $arcHostCount -gt 0) {
            $activeBuckets = ([int]($azureVmHosts -gt 0)) + ([int]($azureLocalHostCount -gt 0)) + ([int]($hybridArcHostCount -gt 0))
            if ($activeBuckets -ge 2) {
                $entry.hostPlacement = 'mixed'
            } elseif ($azureLocalHostCount -gt 0) {
                $entry.hostPlacement = 'azure-local'
            } elseif ($hybridArcHostCount -gt 0) {
                $entry.hostPlacement = 'avd-hybrid'
            } elseif ($azureVmHosts -gt 0) {
                $entry.hostPlacement = 'azure'
            }
            $entry.sessionHosts.azureLocalHosts = [int]$azureLocalHostCount
            $entry.sessionHosts.arcConnected = [int]$arcHostCount
            $entry.sessionHosts.arcAgentDisconnected = [int]$arcAgentDisconnected
            $entry.sessionHosts.cloudDeviceExtensionFailed = [int]$cloudDevExtFailed
            if ($entry.Contains('hostPlacement') -and $entry.hostPlacement -in @('avd-hybrid', 'mixed')) {
                $entry.sessionHosts.clientMultisessionOnHybrid = [int]$clientMultisessionOnHybrid
                $entry.sessionHosts.windowsServerEntraOnlyOnHybrid = [int]$windowsServerEntraOnlyOnHybrid
            }
            $hpArmIdLower = "$(Get-Prop $hpRowByName[$pool] 'Id' '')".ToLowerInvariant()
            if ($arcHostCount -gt 0 -and $hpArmIdLower -and $arcRbacByPoolId.ContainsKey($hpArmIdLower)) {
                $entry.arcResourceGroupReaderAssigned = [bool]$arcRbacByPoolId[$hpArmIdLower]
            }
        }
        if ($hasBackupItems) {
            $entry.sessionHosts.backupProtected = [int]@($hosts | Where-Object { $backupVmIds.ContainsKey("$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()) }).Count
        }
        if ($hasAsrItems) {
            $repCount = [int]@($hosts | Where-Object { $replicatedVmIds.ContainsKey("$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()) }).Count
            $entry.sessionHosts.replicated = $repCount
            $entry.sessionHosts.notReplicated = [int]($hosts.Count - $repCount)
        }
        if ($hasSecAssess) {
            $entry.sessionHosts.edrMissing = [int]@($hosts | Where-Object { $edrMissingVms.ContainsKey("$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()) }).Count
            $entry.sessionHosts.vulnerabilityFindings = [int]@($hosts | Where-Object { $vulnFindingVms.ContainsKey("$(Get-Prop $_ 'ResourceId' '')".ToLowerInvariant()) }).Count
        }
        $gpuExtByVm = @{}
        if ($extRows.Count -gt 0 -or $ds['vm-extensions'].Count -gt 0) {
            $hostVmNames = @{}
            foreach ($h in $hosts) {
                $vmId = "$(Get-Prop $h 'ResourceId' '')"
                if ($vmId) { $hostVmNames[(($vmId -split '/')[-1]).ToLowerInvariant()] = $true }
            }
            $entraJoined = 0; $domainJoined = 0; $intuneEnroll = 0
            if ($extRows.Count -gt 0) {
                foreach ($ext in $extRows) {
                    $extId = "$(Get-Prop $ext 'id' '')"
                    $parts = $extId -split '/'
                    $vmName = if ($parts.Count -gt 8) { $parts[8].ToLowerInvariant() } else { '' }
                    if (-not $hostVmNames.ContainsKey($vmName)) { continue }
                    $extType = "$(Get-PathValue $ext 'properties.type' '')"
                    if ($extType -in @('NvidiaGpuDriverWindows', 'AmdGpuDriverWindows')) { $gpuExtByVm[$vmName] = $true }
                    if ($extType -eq 'AADLoginForWindows') {
                        $entraJoined++
                        if ("$(Get-PathValue $ext 'properties.settings.mdmId' '')" -ne '') { $intuneEnroll++ }
                    } elseif ($extType -eq 'JsonADDomainExtension') {
                        $domainJoined++
                    }
                }
            } else {
                foreach ($ext in $ds['vm-extensions']) {
                    $vmName = "$(Get-Prop $ext 'VMName' '')".ToLowerInvariant()
                    if (-not $hostVmNames.ContainsKey($vmName)) { continue }
                    $extType = "$(Get-Prop $ext 'ExtensionType' '')"
                    if ($extType -in @('NvidiaGpuDriverWindows', 'AmdGpuDriverWindows')) { $gpuExtByVm[$vmName] = $true }
                    if ($extType -eq 'AADLoginForWindows') { $entraJoined++ }
                    elseif ($extType -eq 'JsonADDomainExtension') { $domainJoined++ }
                }
            }
            $entry.sessionHosts.entraJoined = [int]$entraJoined
            $entry.sessionHosts.domainJoined = [int]$domainJoined
            $entry.sessionHosts.intuneEnrollRequested = [int]$intuneEnroll
        }
        if ($null -ne $ManagedDevices) {
            $hostShortNames = @{}
            foreach ($h in $hosts) {
                $leaf = ("$(Get-Prop $h 'Name' '')" -split '/')[-1]
                $short = ($leaf -split '\.')[0].ToLowerInvariant()
                if ($short) { $hostShortNames[$short] = $true }
            }
            $matched = @($ManagedDevices | Where-Object { $hostShortNames.ContainsKey("$(Get-Prop $_ 'deviceName' '')".ToLowerInvariant()) })
            $entry.sessionHosts.intuneManaged = [int]$matched.Count
            $entry.sessionHosts.intuneCompliant = [int]@($matched | Where-Object { "$(Get-Prop $_ 'complianceState' '')" -eq 'compliant' }).Count
            $entry.sessionHosts.intuneNoncompliant = [int]@($matched | Where-Object { "$(Get-Prop $_ 'complianceState' '')" -eq 'noncompliant' }).Count
            $entry.sessionHosts.intuneSyncStale = [int]@($matched | Where-Object {
                    $sync = ConvertTo-Utc (Get-Prop $_ 'lastSyncDateTime')
                    $collected -and $sync -and (($collected - [datetime]::Parse($sync, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()).TotalDays -gt 7)
                }).Count
            $entry.sessionHosts.intuneConfigErrors = [int]@($matched | Where-Object { [int](Get-Prop $_ 'configurationErrorCount' 0) -gt 0 }).Count
            $entry.sessionHosts.intuneBaselineApplied = [int]@($matched | Where-Object { Test-True (Get-Prop $_ 'baselineApplied') }).Count
            $entry.intuneOrphans = [int]@($ManagedDevices | Where-Object {
                    $dn = "$(Get-Prop $_ 'deviceName' '')".ToLowerInvariant()
                    $dn -and -not $hostShortNames.ContainsKey($dn) -and [bool](Get-Prop $_ 'isAvdSessionHost' $false)
                }).Count
        }
        $entry.vmSizes = Get-CountMap @($vms | ForEach-Object { Get-Prop $_ 'VMSize' }) '^Standard_[A-Za-z0-9_]{1,40}$'
        $knownVmSkus = @($entry.vmSizes.Keys | Where-Object { $_ -ne 'unknown' })
        if ($vms.Count -gt 0 -and $knownVmSkus.Count -gt 0) {
            $entry.sessionHosts.vmSkuMixed = [bool]($knownVmSkus.Count -gt 1)
        }
        if ($vms.Count -gt 0) {
            $gpuHosts = 0; $gpuComputeSkus = 0; $gpuRetiredSkus = 0; $gpuDriverMissing = 0; $gpuMaxSessionOver25 = 0
            $hasExtData = ($extRows.Count -gt 0 -or $ds['vm-extensions'].Count -gt 0)
            foreach ($vm in $vms) {
                $sz = "$(Get-Prop $vm 'VMSize' '')"
                if ($sz -match '^Standard_(NV|NC|ND)') { $gpuHosts++ }
                if ($sz -match '^Standard_(NC|ND)') { $gpuComputeSkus++ }
                if ($sz -match '^Standard_NV[0-9]+(s_v3|as_v4)$') { $gpuRetiredSkus++ }
                if ($sz -match '^Standard_NV') {
                    $vmKey = ("$(Get-Prop $vm 'VMName' '')" -split '/')[-1].ToLowerInvariant()
                    if ($hasExtData -and $vmKey -and -not $gpuExtByVm.ContainsKey($vmKey)) { $gpuDriverMissing++ }
                    if ($entry.type -eq 'Pooled' -and $null -ne $entry.maxSessionLimit -and $entry.maxSessionLimit -gt 25 -and $sz -notmatch '(as_v4|V710)') {
                        $gpuMaxSessionOver25++
                    }
                }
            }
            $entry.sessionHosts.gpuHosts = [int]$gpuHosts
            $entry.sessionHosts.gpuComputeSkus = [int]$gpuComputeSkus
            $entry.sessionHosts.gpuRetiredSkus = [int]$gpuRetiredSkus
            $entry.sessionHosts.gpuMaxSessionOver25 = [int]$gpuMaxSessionOver25
            if ($hasExtData) { $entry.sessionHosts.gpuDriverMissing = [int]$gpuDriverMissing }
            $vmRebuildFile = Join-Path $rebuild 'resources/microsoft.compute-virtualmachines.json'
            if ($ds['role-assignments'].Count -gt 0 -and (Test-Path -LiteralPath $vmRebuildFile)) {
                $broadRoles = @('Owner', 'Contributor', 'User Access Administrator', 'Key Vault Administrator')
                $broadPids = @{}
                foreach ($ra in $ds['role-assignments']) {
                    $rn = "$(Get-Prop $ra 'RoleDefinitionName' '')"
                    $oid = "$(Get-Prop $ra 'ObjectId' '')".ToLowerInvariant()
                    $sc = "$(Get-Prop $ra 'Scope' '')"
                    if ($oid -and $rn -in $broadRoles -and $sc -notmatch '/providers/Microsoft\.Compute/virtualMachines/') {
                        $broadPids[$oid] = $true
                    }
                }
                $miBroadCount = 0
                foreach ($vm in $vms) {
                    $vmId = "$(Get-Prop $vm 'Id' (Get-Prop $vm 'ResourceId' ''))".ToLowerInvariant()
                    $vmRb = if ($vmId -and $rbById.ContainsKey($vmId)) { $rbById[$vmId] } else { $null }
                    if ($null -eq $vmRb) { continue }
                    $sysPid = "$(Get-PathValue $vmRb 'identity.principalId' '')".ToLowerInvariant()
                    if ($sysPid -and $broadPids.ContainsKey($sysPid)) { $miBroadCount++ }
                }
                $entry.sessionHosts.managedIdentityBroadRbac = [int]$miBroadCount
            }
        }
        $images = @{}
        foreach ($vm in $vms) {
            $publisher = "$(Get-Prop $vm 'ImagePublisher' '')"
            if ($publisher -eq '') { $key = 'custom||' }
            else {
                $key = (Get-PublicValue $publisher '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') + '|' +
                    (Get-PublicValue (Get-Prop $vm 'ImageOffer') '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$') + '|' +
                    (Get-PublicValue (Get-Prop $vm 'ImageSku') '^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
            }
            if ($images.ContainsKey($key)) { $images[$key]++ } else { $images[$key] = 1 }
        }
        $entry.images = @($images.Keys | Sort-Object | ForEach-Object {
                $p = $_ -split '\|'
                $img = [ordered]@{ publisher = $p[0] }
                if ($p[0] -ne 'custom') { $img.offer = $p[1]; $img.sku = $p[2] }
                $img.hosts = $images[$_]
                $img
            })

        if ($emitHpSizing) {
            $sizingVmSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
            $osDiskSkuCounts = @{}
            $osDiskGiBCounts = @{}
            $deallocatedCount = 0

            foreach ($h in $hosts) {
                $vmId = "$(Get-Prop $h 'ResourceId' '')".ToLowerInvariant()
                $vmRow = if ($vmId -and $vmById.ContainsKey($vmId)) { $vmById[$vmId] } else { $null }
                $rbVmRow = if ($vmId -and $rbById.ContainsKey($vmId)) { $rbById[$vmId] } else { $null }

                $szCandidate = "$(Get-PathValue $rbVmRow 'properties.hardwareProfile.vmSize' (Get-Prop $vmRow 'VMSize' ''))".Trim()
                if ($szCandidate -cmatch '^Standard_[A-Za-z0-9_]{1,40}$') {
                    [void]$sizingVmSet.Add($szCandidate)
                }

                $psDisplay = "$(Get-Prop $vmRow 'PowerState' (Get-PathValue $rbVmRow 'properties.extended.instanceView.powerState.displayStatus' ''))"
                $psCode = "$(Get-PathValue $rbVmRow 'properties.extended.instanceView.powerState.code' '')"
                if ($psDisplay -match '(?i)\bdeallocated\b' -or $psCode -match '(?i)\bdeallocated\b') {
                    $deallocatedCount++
                }

                $diffOpt = "$(Get-PathValue $rbVmRow 'properties.storageProfile.osDisk.diffDiskSettings.option' '')".Trim()
                $diskSkuCandidate = ''
                if ($diffOpt -and $diffOpt -ine 'None') {
                    $diskSkuCandidate = 'Ephemeral'
                } else {
                    $diskSkuCandidate = "$(Get-PathValue $rbVmRow 'properties.storageProfile.osDisk.managedDisk.storageAccountType' '')".Trim()
                    if (-not $diskSkuCandidate) {
                        $osDiskId = "$(Get-PathValue $rbVmRow 'properties.storageProfile.osDisk.managedDisk.id' '')".Trim().ToLowerInvariant()
                        if ($osDiskId -and $diskById.ContainsKey($osDiskId)) {
                            $diskSkuCandidate = "$(Get-PathValue $diskById[$osDiskId] 'sku.name' '')".Trim()
                        }
                    }
                    if (-not $diskSkuCandidate -and $null -ne $vmRow) {
                        $diskSkuCandidate = "$(Get-Prop $vmRow 'OsDiskSku' (Get-Prop $vmRow 'OsDiskType' ''))".Trim()
                    }
                }
                if ($diskSkuCandidate -cmatch '^[A-Za-z0-9_]{2,40}$') {
                    if ($osDiskSkuCounts.ContainsKey($diskSkuCandidate)) { $osDiskSkuCounts[$diskSkuCandidate]++ }
                    else { $osDiskSkuCounts[$diskSkuCandidate] = 1 }
                }

                $rawDiskGiB = Get-PathValue $rbVmRow 'properties.storageProfile.osDisk.diskSizeGB'
                if ($null -eq $rawDiskGiB -or "$rawDiskGiB" -eq '') {
                    $rawDiskGiB = Get-Prop $vmRow 'OsDiskSize'
                }
                if ($null -eq $rawDiskGiB -or "$rawDiskGiB" -eq '') {
                    $osDiskId = "$(Get-PathValue $rbVmRow 'properties.storageProfile.osDisk.managedDisk.id' '')".Trim().ToLowerInvariant()
                    if ($osDiskId -and $diskById.ContainsKey($osDiskId)) {
                        $rawDiskGiB = Get-PathValue $diskById[$osDiskId] 'properties.diskSizeGB'
                    }
                }
                $parsedGiB = 0
                if ($null -ne $rawDiskGiB -and [int]::TryParse("$rawDiskGiB", [ref]$parsedGiB) -and $parsedGiB -ge 1) {
                    if ($osDiskGiBCounts.ContainsKey($parsedGiB)) { $osDiskGiBCounts[$parsedGiB]++ }
                    else { $osDiskGiBCounts[$parsedGiB] = 1 }
                }
            }

            $sizingVmSize = if ($sizingVmSet.Count -eq 1) { @($sizingVmSet)[0] } else { $null }
            $dominantOsDiskSku = $null
            if ($osDiskSkuCounts.Count -gt 0) {
                $dominantOsDiskSku = @($osDiskSkuCounts.Keys | Sort-Object -Property @(
                        @{ Expression = { -$osDiskSkuCounts[$_] } },
                        @{ Expression = { $_ } }
                    ))[0]
            }
            $dominantOsDiskGiB = $null
            if ($osDiskGiBCounts.Count -gt 0) {
                $dominantOsDiskGiB = [int]@($osDiskGiBCounts.Keys | Sort-Object -Property @(
                        @{ Expression = { -$osDiskGiBCounts[$_] } },
                        @{ Expression = { -$_ } }
                    ))[0]
            }

            $hpRowSizing = $hpRowByName[$pool]
            $hpArmIdSizing = "$(Get-Prop $hpRowSizing 'Id' '')".ToLowerInvariant()
            $hpRbSizing = if ($hpArmIdSizing -and $rbById.ContainsKey($hpArmIdSizing)) { $rbById[$hpArmIdSizing] } else { $null }
            $mgmtType = "$(Get-PathValue $hpRbSizing 'properties.managementType' (Get-Prop $hpRowSizing 'ManagementType' ''))".Trim()
            $shConfigObj = Get-PathValue $hpRbSizing 'properties.sessionHostConfiguration'
            $shConfigFlag = Get-Prop $hpRowSizing 'SessionHostConfigEnabled' (Get-PathValue $hpRbSizing 'properties.sessionHostConfigEnabled')
            $shConfigEnabled = ($mgmtType -ieq 'Automated' -or $null -ne $shConfigObj -or (Test-True $shConfigFlag))

            $entry.sizing = [ordered]@{
                vmSize                   = $sizingVmSize
                osDiskSku                = $dominantOsDiskSku
                osDiskGiB                = $dominantOsDiskGiB
                maxSessionLimit          = $entry.maxSessionLimit
                currentHostCount         = [int]$hosts.Count
                deallocatedHostCount     = [int]$deallocatedCount
                sessionHostConfigEnabled = [bool]$shConfigEnabled
            }
        }

        if ($emitHpCapacity) {
            $capRankMap = @{
                'available'      = 0
                'constrained'    = 1
                'quota-exceeded' = 2
                'unknown'        = 3
            }
            $capRankToStatus = @('available', 'constrained', 'quota-exceeded', 'unknown')
            $poolKnownSkus = @($entry.vmSizes.Keys | Where-Object { $_ -ne 'unknown' })
            $matchedStatuses = New-Object System.Collections.Generic.List[string]
            $regionOnlyStatuses = New-Object System.Collections.Generic.List[string]

            foreach ($cr in $capRows) {
                $crRegion = "$(Get-Prop $cr 'region' '')".Trim().ToLowerInvariant()
                if (-not $crRegion -or $crRegion -ne "$($entry.region)".ToLowerInvariant()) { continue }
                $crStatus = "$(Get-Prop $cr 'regionalCapacityStatus' '')".Trim().ToLowerInvariant()
                if (-not $capRankMap.ContainsKey($crStatus)) { continue }

                $crSizes = @()
                $rawSizes = Get-Prop $cr 'vmSizes'
                if ($null -ne $rawSizes) {
                    $crSizes += @($rawSizes | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") } | ForEach-Object { "$_".Trim() })
                }
                $rawSingle = "$(Get-Prop $cr 'vmSize' '')".Trim()
                if ($rawSingle) { $crSizes += $rawSingle }

                if ($crSizes.Count -eq 0) {
                    [void]$regionOnlyStatuses.Add($crStatus)
                } elseif ($poolKnownSkus.Count -gt 0) {
                    $intersects = $false
                    foreach ($ks in $poolKnownSkus) {
                        if (@($crSizes | Where-Object { $_ -ieq $ks }).Count -gt 0) { $intersects = $true; break }
                    }
                    if ($intersects) { [void]$matchedStatuses.Add($crStatus) }
                }
            }

            $selectedStatuses = @(if ($matchedStatuses.Count -gt 0) { @($matchedStatuses) } else { @($regionOnlyStatuses) })
            if ($selectedStatuses.Count -eq 0) {
                $entry.regionalCapacityStatus = 'unknown'
            } else {
                $worstCapRank = 0
                foreach ($st in $selectedStatuses) {
                    $worstCapRank = [math]::Max($worstCapRank, $capRankMap[$st])
                }
                $entry.regionalCapacityStatus = $capRankToStatus[$worstCapRank]
            }
        }
    }

    # Storage accounts, with whether a private endpoint targets them
    $peTargets = @{}
    foreach ($pe in $ds['private-endpoints']) {
        foreach ($t in ("$(Get-Prop $pe 'TargetResource' '')" -split ',\s*')) { if ($t) { $peTargets[$t.ToLowerInvariant()] = $true } }
    }
    $storage = @($ds['storage-accounts'] | ForEach-Object {
            $name = "$(Get-Prop $_ 'StorageAccountName' '')".ToLowerInvariant()
            $stId = "$(Get-Prop $_ 'Id' '')".ToLowerInvariant()
            $isColdLake = $false
            $rawTags = Get-Prop $_ 'Tags'
            if ($null -ne $rawTags -and "$rawTags" -match '"avd-siem-role"\s*:\s*"cold-lake"') {
                $isColdLake = $true
            }
            $st = [ordered]@{
                id                   = Get-Pseudonym 'st' (Get-Prop $_ 'Id' '')
                region               = Get-PublicValue (Get-Prop $_ 'Location') '^[a-z0-9]{2,40}$'
                kind                 = Get-PublicValue (Get-Prop $_ 'Kind') '^[A-Za-z0-9]{2,40}$'
                sku                  = Get-PublicValue (Get-Prop $_ 'SkuName') '^[A-Za-z0-9_]{2,40}$'
                httpsOnly            = Get-OptionalBool (Get-Prop $_ 'EnableHttpsOnly')
                minimumTls           = Get-PublicValue (Get-Prop $_ 'MinimumTlsVersion') '^TLS[0-9_]{1,6}$'
                blobPublicAccess     = Get-OptionalBool (Get-Prop $_ 'AllowBlobPublicAccess')
                networkDefaultAction = Get-PublicValue (Get-Prop $_ 'NetworkRuleDefaultAction') '^[A-Za-z]{2,20}$'
                largeFileShares      = Get-PublicValue (Get-Prop $_ 'LargeFileShares') '^[A-Za-z]{2,20}$'
                privateEndpoint      = $peTargets.ContainsKey($name)
            }
            if ($fileServices.ContainsKey($stId)) {
                $st.smbChannelEncryption = Get-SmbChannelEncryptionFact "$(Get-PathValue $fileServices[$stId] 'properties.protocolSettings.smb.channelEncryption' '')"
            }
            if ($rbById.ContainsKey($stId)) {
                $rbTags = Get-Prop $rbById[$stId] 'tags'
                if ($null -ne $rbTags -and "$(Get-Prop $rbTags 'avd-siem-role' '')" -eq 'cold-lake') {
                    $isColdLake = $true
                }
                $source = "$(Get-PathValue $rbById[$stId] 'properties.azureFilesIdentityBasedAuthentication.directoryServiceOptions' 'None')"
                $st.filesIdentity = $(if ($source -in @('AADKERB', 'AD', 'AADDS', 'None')) { $source } else { 'other' })
                $rawSharedKey = Get-PathValue $rbById[$stId] 'properties.allowSharedKeyAccess'
                if ($null -ne $rawSharedKey) {
                    $st.sharedKeyAccess = (Test-True $rawSharedKey)
                }
                $netAcls = Get-PathValue $rbById[$stId] 'properties.networkAcls'
                if ($null -ne $netAcls) {
                    $bypassVal = "$(Get-Prop $netAcls 'bypass' '')"
                    $st.trustedServicesBypass = ($bypassVal -match '(?i)\bAzureServices\b')
                }
            }
            if ($hasAnyStorageDiagFile -and $diagCheckedForSt.ContainsKey($stId)) {
                $st.selfTargetingDiagnostics = [bool]$selfLoopBySt.ContainsKey($stId)
            }
            $st.isColdLake = [bool]$isColdLake
            $acctWorm = if ($rbById.ContainsKey($stId)) { Get-PathValue $rbById[$stId] 'properties.immutableStorageWithVersioning' } else { $null }
            if ($containersCheckedForSt.ContainsKey($stId) -or $null -ne $acctWorm) {
                $acctLocked = $false
                if ($null -ne $acctWorm -and (Test-True (Get-PathValue $acctWorm 'enabled'))) {
                    $acctState = "$(Get-PathValue $acctWorm 'immutabilityPolicy.state' '')".ToLowerInvariant()
                    if ($acctState -ne 'unlocked') { $acctLocked = $true }
                }
                $st.hasLockedImmutability = [bool]($lockedWormBySt.ContainsKey($stId) -or $acctLocked)
            }
            if ($hasBackupItems) {
                if ($backupStById.ContainsKey($stId)) {
                    $st.backupProtected = $true
                    $st.backupTier = $backupStById[$stId].Tier
                    $st.lastBackupJob = $backupStById[$stId].LastJob
                } else {
                    $st.backupProtected = $false
                    $st.backupTier = 'none'
                    $st.lastBackupJob = 'none'
                }
            }
            $st
        } | Where-Object { $_.id })

    $routes = @($ds['route-tables'] | ForEach-Object {
            foreach ($r in ("$(Get-Prop $_ 'Routes' '')" -split ';\s*')) {
                if ($r -match ':0\.0\.0\.0/0->(\w+)$') { $Matches[1] }
            }
        })
    $pes = @($ds['private-endpoints'] | ForEach-Object { ("$(Get-Prop $_ 'GroupIds' '')" -split '[;,]\s*') | Where-Object { $_ } })
    $roles = @($ds['role-assignments'] | ForEach-Object {
            $r = "$(Get-Prop $_ 'RoleDefinitionName' '')"
            if ($script:PublicRoles -contains $r -or $r -match '^Desktop Virtualization [A-Za-z ]{2,40}$') { $r } else { 'other' }
        })

    $regions = @(@($ds['resource-groups']) + @($ds['arm-resources']) | ForEach-Object { "$(Get-Prop $_ 'Location' '')".ToLowerInvariant() } |
            Where-Object { $_ -match '^[a-z0-9]{2,40}$' } | Sort-Object -Unique)

    $counts = [ordered]@{}
    foreach ($n in ($ds.Keys | Sort-Object)) {
        # resource-groups -> resourceGroups
        $key = [regex]::Replace($n, '-([a-z])', { param($m) $m.Groups[1].Value.ToUpperInvariant() })
        $counts[$key] = $ds[$n].Count
    }
    if (-not $SkipTagWaiverFallback) {
        $tagWaiverMax = -1
        foreach ($tagRow in (@($ds['resource-groups']) + @($ds['arm-resources']))) {
            $rawWc = Get-ResourceTagValue -Row $tagRow -RebuildRow $null -TagName 'avd-security-waivers-count'
            if ($rawWc -match '^\d+$') {
                $parsedWc = 0
                if ([int]::TryParse($rawWc, [ref]$parsedWc) -and $parsedWc -ge 0 -and $parsedWc -gt $tagWaiverMax) {
                    $tagWaiverMax = $parsedWc
                }
            }
        }
        if ($tagWaiverMax -ge 0) {
            $counts['tagDerivedWaiverCount'] = [int]$tagWaiverMax
        }
    }

    $laFact = [ordered]@{
        total         = $ds['log-analytics-workspaces'].Count
        retentionDays = Get-CountMap @($ds['log-analytics-workspaces'] | ForEach-Object { Get-Prop $_ 'RetentionDays' }) '^[0-9]{1,5}$'
    }
    $laRebuildFile = Join-Path $rebuild 'resources/microsoft.operationalinsights-workspaces.json'
    if (Test-Path -LiteralPath $laRebuildFile) {
        $sumPositiveQuotaGb = 0.0
        $hasPositiveCap = $false
        $uncappedCount = 0
        $wsRowCount = 0
        foreach ($wsRow in @(Read-JsonFile -Path $laRebuildFile)) {
            $wsRowCount++
            Add-KnownName (Get-Prop $wsRow 'name')
            Add-KnownName (Get-Prop $wsRow 'id')
            $capObj = Get-PathValue $wsRow 'properties.workspaceCapping'
            $dq = if ($null -ne $capObj) { Get-Prop $capObj 'dailyQuotaGb' } else { $null }
            if ($null -ne $dq -and "$dq" -ne '' -and [double]$dq -ge 0) {
                $sumPositiveQuotaGb += [double]$dq
                $hasPositiveCap = $true
            } else {
                $uncappedCount++
            }
        }
        if ($wsRowCount -gt 0) {
            $laFact.uncappedWorkspaces = [int]$uncappedCount
            if ($hasPositiveCap) {
                $laFact.dailyQuotaGb = [Math]::Round($sumPositiveQuotaGb, 4)
            }
        }
    }
    $solFile = Join-Path $rebuild 'resources/microsoft.operationsmanagement-solutions.json'
    $sentinelOnboardFile = Join-Path $rebuild 'rest/sentinel-onboarding-states.json'
    $sentinelSettingsFile = Join-Path $rebuild 'rest/sentinel-settings.json'
    $siemRuntimeFile = Join-Path $rebuild 'rest/siem-runtime.json'
    $hasSentinelSignal = (Test-Path -LiteralPath $solFile) -or (Test-Path -LiteralPath $sentinelOnboardFile)
    $sentinelEnabled = $false
    if (Test-Path -LiteralPath $solFile) {
        foreach ($sol in @(Read-JsonFile -Path $solFile)) {
            Add-KnownName (Get-Prop $sol 'name')
            Add-KnownName (Get-Prop $sol 'id')
            if ("$(Get-PathValue $sol 'plan.product' '')" -match '(?i)SecurityInsights' -or "$(Get-Prop $sol 'name' '')" -match '(?i)^SecurityInsights\(') {
                $sentinelEnabled = $true
            }
        }
    }
    if (Test-Path -LiteralPath $sentinelOnboardFile) {
        foreach ($read in @(Read-JsonFile -Path $sentinelOnboardFile)) {
            if ("$(Get-Prop $read 'status' '')" -eq 'ok') {
                foreach ($item in @(Get-Prop $read 'items' @())) {
                    Add-KnownName (Get-Prop $item 'name')
                    Add-KnownName (Get-Prop $item 'id')
                }
                if (@(Get-Prop $read 'items' @()).Count -gt 0) { $sentinelEnabled = $true }
            }
        }
    }
    $defLinked = $null
    $lakeAttached = $null
    if (Test-Path -LiteralPath $sentinelSettingsFile) {
        foreach ($read in @(Read-JsonFile -Path $sentinelSettingsFile)) {
            if ("$(Get-Prop $read 'status' '')" -ne 'ok') { continue }
            foreach ($item in @(Get-Prop $read 'items' @())) {
                Add-KnownName (Get-Prop $item 'name')
                Add-KnownName (Get-Prop $item 'id')
                $kind = "$(Get-Prop $item 'kind' '')"
                $isEnabled = Get-PathValue $item 'properties.isEnabled'
                if ($kind -match '(?i)(UnifiedPortal|DefenderPortal|Defender)' -and "$isEnabled".ToLowerInvariant() -ne 'false') { $defLinked = $true }
                if ($kind -match '(?i)DataLake' -and "$isEnabled".ToLowerInvariant() -ne 'false') { $lakeAttached = $true }
            }
        }
    }
    if (Test-Path -LiteralPath $siemRuntimeFile) {
        $hasQuotaSat = $false
        $quotaSatTotal = 0
        $quotaStatusVal = $null
        $headroomVal = $null
        foreach ($read in @(Read-JsonFile -Path $siemRuntimeFile)) {
            if ("$(Get-Prop $read 'status' '')" -ne 'ok') { continue }
            foreach ($item in @(Get-Prop $read 'items' @())) {
                $qs = "$(Get-Prop $item 'quotaQueryStatus' '')"
                if ($qs -in @('ok', 'partial', 'failed', 'skipped')) {
                    if ($qs -eq 'failed') { $quotaStatusVal = 'failed' }
                    elseif ($qs -eq 'skipped' -and $quotaStatusVal -ne 'failed') { $quotaStatusVal = 'skipped' }
                    elseif ($qs -eq 'partial' -and $quotaStatusVal -notin @('failed', 'skipped')) { $quotaStatusVal = 'partial' }
                    elseif ($null -eq $quotaStatusVal) { $quotaStatusVal = 'ok' }
                }
                $qSat = Get-Prop $item 'quotaSaturatedEvents'
                if ($null -ne $qSat -and $qs -in @('ok', 'partial', '')) { $hasQuotaSat = $true; $quotaSatTotal += [int]$qSat }
                $hb = "$(Get-Prop $item 'billingAccountHeadroomStatus' '')"
                if ($hb -in @('ok', 'warning-unverified-billing-read', 'exceeded')) {
                    if ($hb -eq 'exceeded') { $headroomVal = 'exceeded' }
                    elseif ($hb -eq 'warning-unverified-billing-read' -and $headroomVal -ne 'exceeded') { $headroomVal = 'warning-unverified-billing-read' }
                    elseif ($null -eq $headroomVal) { $headroomVal = 'ok' }
                }
                $se = Get-OptionalBool (Get-Prop $item 'sentinelEnabled')
                if ($null -ne $se) {
                    $hasSentinelSignal = $true
                    if ($se) { $sentinelEnabled = $true }
                }
                $dl = Get-OptionalBool (Get-Prop $item 'defenderPortalLinked')
                if ($null -ne $dl) { $defLinked = if ($null -eq $defLinked) { $dl } else { $defLinked -or $dl } }
                $sl = Get-OptionalBool (Get-Prop $item 'sentinelDataLakeAttached')
                if ($null -ne $sl) { $lakeAttached = if ($null -eq $lakeAttached) { $sl } else { $lakeAttached -or $sl } }
            }
        }
        if ($null -ne $quotaStatusVal) { $laFact.quotaQueryStatus = $quotaStatusVal }
        if ($hasQuotaSat -and $quotaStatusVal -in @($null, 'ok', 'partial')) { $laFact.quotaSaturatedEvents = [int]$quotaSatTotal }
        if ($null -ne $headroomVal) { $laFact.billingAccountHeadroomStatus = $headroomVal }
    }
    if ($null -ne $defLinked) { $laFact.defenderPortalLinked = [bool]$defLinked }
    if ($null -ne $lakeAttached) { $laFact.sentinelDataLakeAttached = [bool]$lakeAttached }
    if ($hasSentinelSignal) { $laFact.sentinelEnabled = [bool]$sentinelEnabled }

    $monitoringFact = [ordered]@{}
    $actAlertFile = Join-Path $rebuild 'resources/microsoft.insights-activitylogalerts.json'
    $sqRuleFile = Join-Path $rebuild 'resources/microsoft.insights-scheduledqueryrules.json'
    $subDiagFile = Join-Path $rebuild 'rest/subscription-diagnostic-settings.json'
    $genDiagFile = Join-Path $rebuild 'rest/diagnostic-settings.json'
    $hasActAlerts = Test-Path -LiteralPath $actAlertFile
    $hasSqRules = Test-Path -LiteralPath $sqRuleFile
    $actCount = 0
    $shCount = 0
    $sqCount = 0
    if ($hasActAlerts) {
        foreach ($ar in @(Read-JsonFile -Path $actAlertFile)) {
            Add-KnownName (Get-Prop $ar 'name')
            Add-KnownName (Get-Prop $ar 'id')
            $en = Get-PathValue $ar 'properties.enabled'
            if ($null -ne $en -and "$en".ToLowerInvariant() -eq 'false') { continue }
            $actCount++
            $isSh = $false
            foreach ($cond in @(Get-PathValue $ar 'properties.condition.allOf' @())) {
                if ("$(Get-Prop $cond 'field' '')" -match '(?i)^category$' -and "$(Get-Prop $cond 'equals' '')" -match '(?i)^ServiceHealth$') {
                    $isSh = $true
                }
            }
            if ($isSh) { $shCount++ }
        }
        $monitoringFact.activityLogAlerts = [int]$actCount
        $monitoringFact.serviceHealthAlerts = [int]$shCount
    }
    if ($hasSqRules) {
        foreach ($qr in @(Read-JsonFile -Path $sqRuleFile)) {
            Add-KnownName (Get-Prop $qr 'name')
            Add-KnownName (Get-Prop $qr 'id')
            $en = Get-PathValue $qr 'properties.enabled'
            if ($null -ne $en -and "$en".ToLowerInvariant() -eq 'false') { continue }
            $sqCount++
        }
    }
    if ($hasActAlerts -or $hasSqRules) {
        $monitoringFact.alerts = [int]($actCount + $sqCount)
    }
    $hasGenDiag = Test-Path -LiteralPath $genDiagFile
    $hasSubDiag = Test-Path -LiteralPath $subDiagFile
    if ($hasGenDiag -or $hasSubDiag -or $hasAnyStorageDiagFile) {
        $totalDiag = $storageDiagItemCount
        foreach ($df in @($genDiagFile, $subDiagFile)) {
            if (-not (Test-Path -LiteralPath $df)) { continue }
            foreach ($read in @(Read-JsonFile -Path $df)) {
                if ("$(Get-Prop $read 'status' 'ok')" -ne 'ok') { continue }
                foreach ($di in @(Get-Prop $read 'items' @())) {
                    $totalDiag++
                    Add-KnownName (Get-Prop $di 'name')
                    Add-KnownName (Get-Prop $di 'id')
                }
            }
        }
        $monitoringFact.diagnostics = [int]$totalDiag
    }

    # Opt-in ADR 0047 Gap D canary counts (emit only when > 0 so legacy 6/10-check C34 output stays unchanged).
    $canaryKvCount = 0
    foreach ($kv in $ds['key-vaults']) {
        $kvId = "$(Get-Prop $kv 'ResourceId' (Get-Prop $kv 'Id' ''))".ToLowerInvariant()
        $kvRb = if ($kvId -and $rbById.ContainsKey($kvId)) { $rbById[$kvId] } else { $null }
        if ((Get-ResourceTagValue -Row $kv -RebuildRow $kvRb -TagName 'avd-security-canary').ToLowerInvariant() -eq 'true') {
            $canaryKvCount++
        }
    }
    $canaryHpCount = 0
    $ghostTrapCount = 0
    foreach ($hp in $ds['avd-host-pools']) {
        $hpId = "$(Get-Prop $hp 'Id' (Get-Prop $hp 'ResourceId' ''))".ToLowerInvariant()
        $hpRb = if ($hpId -and $rbById.ContainsKey($hpId)) { $rbById[$hpId] } else { $null }
        if ((Get-ResourceTagValue -Row $hp -RebuildRow $hpRb -TagName 'avd-security-canary').ToLowerInvariant() -eq 'true') {
            $siemRole = (Get-ResourceTagValue -Row $hp -RebuildRow $hpRb -TagName 'avd-siem-role').ToLowerInvariant()
            if ($siemRole -eq 'canary-ghost-trap') {
                $ghostTrapCount++
            } else {
                $canaryHpCount++
            }
        }
    }
    # DART 4582026: Azure Automation local auth, Recovery Services vault immutability, Bastion count, and Tenant-Root KV SP roles
    $autoFile = Join-Path $rebuild 'resources/microsoft.automation-automationaccounts.json'
    if (Test-Path -LiteralPath $autoFile) {
        $autoRows = @(Read-JsonFile -Path $autoFile)
        $autoLocalAuth = 0
        foreach ($aa in $autoRows) {
            Add-KnownName (Get-Prop $aa 'name')
            Add-KnownName (Get-Prop $aa 'id')
            if (-not (Test-True (Get-PathValue $aa 'properties.disableLocalAuth'))) {
                $autoLocalAuth++
            }
        }
        $monitoringFact.automationAccounts = [int]$autoRows.Count
        $monitoringFact.automationLocalAuthEnabled = [int]$autoLocalAuth
    }
    if ($canaryHpCount -gt 0) { $monitoringFact.canaryHostPoolCount = [int]$canaryHpCount }
    if ($ghostTrapCount -gt 0) { $monitoringFact.ghostTrapCount = [int]$ghostTrapCount }

    $kvFact = [ordered]@{
        total           = $ds['key-vaults'].Count
        softDelete      = @($ds['key-vaults'] | Where-Object { Test-True (Get-Prop $_ 'EnableSoftDelete') }).Count
        purgeProtection = @($ds['key-vaults'] | Where-Object { Test-True (Get-Prop $_ 'EnablePurgeProtection') }).Count
    }
    if ($canaryKvCount -gt 0) { $kvFact.canaryCount = [int]$canaryKvCount }
    $tenantRootRaFile = Join-Path $rebuild 'rest/tenant-root-role-assignments.json'
    if (Test-Path -LiteralPath $tenantRootRaFile) {
        $trDocs = @(Read-JsonFile -Path $tenantRootRaFile)
        $trDoc = if ($trDocs.Count -gt 0) { $trDocs[0] } else { $null }
        if ($null -ne $trDoc -and "$(Get-Prop $trDoc 'status' '')" -eq 'ok') {
            $kvSpCount = 0
            foreach ($ra in @(Get-Prop $trDoc 'items' @())) {
                $raScope = "$(Get-Prop $ra 'scope' (Get-PathValue $ra 'properties.scope' ''))".Trim()
                $raPt = "$(Get-Prop $ra 'principalType' (Get-PathValue $ra 'properties.principalType' ''))"
                $raRole = "$(Get-Prop $ra 'role' '')"
                $raRoleDef = "$(Get-PathValue $ra 'properties.roleDefinitionId' '')"
                $isKvRole = ($raRole -in @('Key Vault Administrator', 'Key Vault Secrets User')) -or
                    ($raRoleDef -match '(?i)(00482a5a-887f-4fb3-b363-3b7fe8e74483|4633458b-17de-408a-b874-0445c86b69e6)$')
                if ($raScope -eq '/' -and $raPt -eq 'ServicePrincipal' -and $isKvRole) {
                    $kvSpCount++
                }
            }
            $kvFact.tenantRootServicePrincipalRoles = [int]$kvSpCount
        }
    }

    $rvFact = $null
    $rvFile = Join-Path $rebuild 'resources/microsoft.recoveryservices-vaults.json'
    if (Test-Path -LiteralPath $rvFile) {
        $rvRows = @(Read-JsonFile -Path $rvFile)
        $rvImm = 0
        foreach ($rv in $rvRows) {
            Add-KnownName (Get-Prop $rv 'name')
            Add-KnownName (Get-Prop $rv 'id')
            $immState = "$(Get-PathValue $rv 'properties.securitySettings.immutabilitySettings.state' '')".ToLowerInvariant()
            if ($immState -in @('locked', 'unlocked')) { $rvImm++ }
        }
        $rvFact = [ordered]@{
            total           = [int]$rvRows.Count
            immutableVaults = [int]$rvImm
        }
    }

    $bastionFile = Join-Path $rebuild 'resources/microsoft.network-bastionhosts.json'
    $bastionCount = $null
    if (Test-Path -LiteralPath $bastionFile) {
        $bastionRows = @(Read-JsonFile -Path $bastionFile)
        foreach ($bh in $bastionRows) {
            Add-KnownName (Get-Prop $bh 'name')
            Add-KnownName (Get-Prop $bh 'id')
        }
        $bastionCount = [int]$bastionRows.Count
    }

    $policyFact = [ordered]@{
        assignments  = $ds['policy-assignments'].Count
        doNotEnforce = @($ds['policy-assignments'] | Where-Object { "$(Get-Prop $_ 'EnforcementMode' '')" -eq 'DoNotEnforce' }).Count
    }
    $builtInDefs = if ([string]::IsNullOrWhiteSpace($SchemaPath)) {
        Get-AvdBuiltInPolicyDefinitionNames -PolicyAssignments $ds['policy-assignments']
    } else {
        Get-AvdBuiltInPolicyDefinitionNames -PolicyAssignments $ds['policy-assignments'] -SchemaPath $SchemaPath
    }
    if ($null -ne $builtInDefs) {
        $policyFact.builtInDefinitions = @($builtInDefs)
    }

    $result = [ordered]@{
        id              = Get-Pseudonym 'sub' $SubscriptionId
        collectedUtc    = $CollectedUtc
        regions         = $regions
        counts          = $counts
        hostPools       = @($hostPools)
        virtualMachines = [ordered]@{
            total       = $ds['virtual-machines'].Count
            sizes       = Get-CountMap @($ds['virtual-machines'] | ForEach-Object { Get-Prop $_ 'VMSize' }) '^Standard_[A-Za-z0-9_]{1,40}$'
            powerStates = Get-CountMap @($ds['virtual-machines'] | ForEach-Object { Get-Prop $_ 'PowerState' }) '^[A-Za-z][A-Za-z ]{1,40}$'
            osTypes     = Get-CountMap @($ds['virtual-machines'] | ForEach-Object { Get-Prop $_ 'OsType' }) '^[A-Za-z]{2,20}$'
        }
        storageAccounts = $storage
        network         = [ordered]@{
            virtualNetworks              = $ds['virtual-networks'].Count
            customDnsVirtualNetworks     = @($ds['virtual-networks'] | Where-Object { "$(Get-Prop $_ 'DnsServers' '')" -ne '' }).Count
            ddosProtectedVirtualNetworks = @($ds['virtual-networks'] | Where-Object { Test-True (Get-Prop $_ 'EnableDdosProtection') }).Count
            subnets                      = $ds['subnets'].Count
            subnetsWithNsg               = @($ds['subnets'] | Where-Object { "$(Get-Prop $_ 'NSG' '')" -ne '' }).Count
            subnetsWithRouteTable        = @($ds['subnets'] | Where-Object { "$(Get-Prop $_ 'RouteTable' '')" -ne '' }).Count
            subnetDelegations            = Get-CountMap @($ds['subnets'] | ForEach-Object { "$(Get-Prop $_ 'Delegations' '')" -split ',\s*' | Where-Object { $_ } }) '^[A-Za-z][A-Za-z0-9./]{2,63}$'
            defaultRoutes                = Get-CountMap $routes '^[A-Za-z]{2,40}$'
            publicIps                    = $ds['public-ips'].Count
            privateEndpoints             = Get-CountMap $pes '^[A-Za-z][A-Za-z0-9_]{1,40}$'
        }
        keyVaults       = $kvFact
        logAnalytics    = $laFact
        policy          = $policyFact
        roleAssignments = [ordered]@{
            roles       = Get-CountMap $roles '^[A-Za-z][A-Za-z ]{1,63}$'
            objectTypes = Get-CountMap @($ds['role-assignments'] | ForEach-Object { Get-Prop $_ 'ObjectType' }) '^[A-Za-z]{2,40}$'
        }
    }
    if ($null -ne $bastionCount) { $result.network.bastionHosts = [int]$bastionCount }
    if ($null -ne $rvFact) { $result.recoveryVaults = $rvFact }
    if ($monitoringFact.Count -gt 0) { $result.monitoring = $monitoringFact }
    if ($hasAzureLocalData -and $null -ne $AzureLocalAccumulator) {
        $AzureLocalAccumulator.present = $true
        $AzureLocalAccumulator.clusters += [int]@($hciClusters).Count
        $AzureLocalAccumulator.clustersRegistered23h2Plus += [int]$hciClusters23h2Plus
        $AzureLocalAccumulator.customLocations += [int]@($customLocations).Count
        $AzureLocalAccumulator.vmInstances += [int]@($hciVmInstances).Count
        $AzureLocalAccumulator.connectedMachineAgentConnected += [int]$arcConnectedMachines
    }
    $nsgRebuildFile = Join-Path $rebuild 'resources/microsoft.network-networksecuritygroups.json'
    if ($ds['nsg-rules'].Count -gt 0 -or (Test-Path -LiteralPath $nsgRebuildFile)) {
        $publicRdp = 0
        if ($ds['nsg-rules'].Count -gt 0) {
            foreach ($r in $ds['nsg-rules']) {
                $dir = "$(Get-Prop $r 'Direction' '')".ToLowerInvariant()
                $acc = "$(Get-Prop $r 'Access' '')".ToLowerInvariant()
                $src = "$(Get-Prop $r 'SourceAddressPrefix' '')".ToLowerInvariant()
                $dstPort = "$(Get-Prop $r 'DestinationPortRange' '')"
                if ($dir -eq 'inbound' -and $acc -eq 'allow' -and $src -match '(^|,\s*)(\*|internet|any|0\.0\.0\.0/0)($|,)' -and $dstPort -match '(^|,\s*)(\*|3389)($|,)') {
                    $publicRdp++
                }
            }
        } else {
            foreach ($nsg in @(Read-JsonFile -Path $nsgRebuildFile)) {
                Add-KnownName (Get-Prop $nsg 'name')
                Add-KnownName (Get-Prop $nsg 'id')
                foreach ($r in @(Get-PathValue $nsg 'properties.securityRules' @())) {
                    Add-KnownName (Get-Prop $r 'name')
                    $dir = "$(Get-PathValue $r 'properties.direction' '')".ToLowerInvariant()
                    $acc = "$(Get-PathValue $r 'properties.access' '')".ToLowerInvariant()
                    $srcs = @(@(Get-PathValue $r 'properties.sourceAddressPrefix') + @(Get-PathValue $r 'properties.sourceAddressPrefixes' @())) | Where-Object { $null -ne $_ -and "$_" -ne '' }
                    $ports = @(@(Get-PathValue $r 'properties.destinationPortRange') + @(Get-PathValue $r 'properties.destinationPortRanges' @())) | Where-Object { $null -ne $_ -and "$_" -ne '' }
                    $isPub = @($srcs | Where-Object { "$_" -match '^(?i)(\*|internet|any|0\.0\.0\.0/0)$' }).Count -gt 0
                    $isRdp = @($ports | Where-Object { "$_" -in @('*', '3389') }).Count -gt 0
                    if ($dir -eq 'inbound' -and $acc -eq 'allow' -and $isPub -and $isRdp) { $publicRdp++ }
                }
            }
        }
        $result.network.hostPublicRdp = [int]$publicRdp
    }
    if ($null -ne $defenderPlans) { $result.defenderPlans = $defenderPlans }
    if ($null -ne $budgetsFact) { $result.budgets = $budgetsFact }
    if ($null -ne $advisorFact) { $result.advisor = $advisorFact }
    $ppDelegated = @($ds['subnets'] | Where-Object { "$(Get-Prop $_ 'Delegations' '')" -match '(?i)Microsoft\.PowerPlatform/enterprisePolicies' }).Count
    if ($null -ne $epRows -or $ppDelegated -gt 0) {
        $result.powerPlatform = [ordered]@{
            enterprisePoliciesCount = $(if ($null -ne $epRows) { [int]$epRows.Count } else { 0 })
            vnetInjectedSubnets     = [int]$ppDelegated
        }
    }
    return $result
}

function Test-CaAuthStrengthSatisfiesMfa {
    param($AuthStrength, [hashtable]$AuthStrengthById = @{})
    if ($null -eq $AuthStrength) { return $false }
    $req = "$(Get-Prop $AuthStrength 'requirementsSatisfied' '')".Trim()
    if (-not $req) {
        $id = "$(Get-Prop $AuthStrength 'id' '')".Trim().ToLowerInvariant()
        if ($id -and $AuthStrengthById.ContainsKey($id)) {
            $req = "$($AuthStrengthById[$id])".Trim()
        }
    }
    return $req -ieq 'mfa'
}

function Test-CaPolicyGrantEnforced {
    param(
        $Policy,
        [ValidateSet('mfa', 'compliantDevice')][string]$Control,
        [hashtable]$AuthStrengthById = @{}
    )
    $gc = Get-Prop $Policy 'grantControls'
    if ($null -eq $gc) { return $false }
    $builtIn = @(Get-Prop $gc 'builtInControls' @() | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $custom = @(Get-Prop $gc 'customAuthenticationFactors' @() | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $tou = @(Get-Prop $gc 'termsOfUse' @() | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $authStrength = Get-Prop $gc 'authenticationStrength'
    if ($builtIn -contains 'block') { return $false }
    $hasAs = $null -ne $authStrength
    $asMfa = if ($hasAs) { Test-CaAuthStrengthSatisfiesMfa -AuthStrength $authStrength -AuthStrengthById $AuthStrengthById } else { $false }
    $total = $builtIn.Count + $custom.Count + $tou.Count + $(if ($hasAs) { 1 } else { 0 })
    if ($total -eq 0) { return $false }
    $op = "$(Get-Prop $gc 'operator' '')".Trim().ToUpperInvariant()
    if (-not $op) { $op = 'AND' }
    if ($Control -eq 'mfa') {
        $hasMfa = ($builtIn -contains 'mfa') -or $asMfa
        if (-not $hasMfa) { return $false }
        if ($op -eq 'OR' -and $total -gt 1) {
            $otherBuiltIn = @($builtIn | Where-Object { $_ -ne 'mfa' })
            return ($custom.Count -eq 0 -and $tou.Count -eq 0 -and $otherBuiltIn.Count -eq 0 -and (-not $hasAs -or $asMfa))
        }
        return $true
    }
    if ($builtIn -notcontains 'compliantDevice') { return $false }
    if ($op -eq 'OR' -and $total -gt 1) {
        $otherBuiltIn = @($builtIn | Where-Object { $_ -ne 'compliantDevice' })
        return ($custom.Count -eq 0 -and $tou.Count -eq 0 -and (-not $hasAs) -and $otherBuiltIn.Count -eq 0)
    }
    return $true
}

function Test-KerberosStoragePrincipalReady {
    param(
        [object]$ServicePrincipal,
        [object[]]$OAuth2Grants = @(),
        [object[]]$Applications = @(),
        [bool]$RequireCloudGroupSidTag = $false
    )
    if ((Test-True (Get-Prop $ServicePrincipal 'kerberosReady')) -or ("$(Get-Prop $ServicePrincipal 'servicePrincipalType' '')" -eq 'StorageAccountKerberos')) {
        return $true
    }
    $spName = "$(Get-Prop $ServicePrincipal 'displayName' '')".Trim()
    $spNames = @(Get-Prop $ServicePrincipal 'servicePrincipalNames' @())
    $isStorageKerberos = ($spName -match '(?i)^\[Storage Account\]\s+.+\.file\.core\.(windows|usgovcloudapi)\.net$')
    if (-not $isStorageKerberos) {
        foreach ($n in $spNames) {
            if ("$n" -match '(?i)^(https?://|cifs/)[^/]+\.file\.core\.(windows|usgovcloudapi)\.net') {
                $isStorageKerberos = $true
                break
            }
        }
    }
    if (-not $isStorageKerberos) { return $false }

    $spId = "$(Get-Prop $ServicePrincipal 'id' '')".Trim().ToLowerInvariant()
    if (-not $spId) { return $false }
    $hasConsent = $false
    foreach ($g in @($OAuth2Grants)) {
        $clientId = "$(Get-Prop $g 'clientId' '')".Trim().ToLowerInvariant()
        $consentType = "$(Get-Prop $g 'consentType' '')".Trim()
        if ($clientId -ne $spId -or $consentType -ine 'AllPrincipals') { continue }
        $scopes = @("$(Get-Prop $g 'scope' '')" -split '\s+' | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() })
        if ($scopes -contains 'openid' -and $scopes -contains 'profile' -and $scopes -contains 'user.read') {
            $hasConsent = $true
            break
        }
    }
    if (-not $hasConsent) { return $false }

    if ($RequireCloudGroupSidTag) {
        $spAppId = "$(Get-Prop $ServicePrincipal 'appId' '')".Trim().ToLowerInvariant()
        if ($spAppId) {
            $matchedApp = @($Applications | Where-Object { "$(Get-Prop $_ 'appId' '')".Trim().ToLowerInvariant() -eq $spAppId } | Select-Object -First 1)
            if ($matchedApp.Count -gt 0) {
                $tags = @(Get-Prop $matchedApp[0] 'tags' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() })
                $kerbClaims = @(Get-PathValue $matchedApp[0] 'optionalClaims.kerberosTicket' @())
                if (($tags -notcontains 'kdc_enable_cloud_group_sids') -and $kerbClaims.Count -eq 0) {
                    return $false
                }
            }
        }
    }
    return $true
}

function Get-EntraFact {
    param([string]$PackageDir, [int]$GroupRoleAssignments = 0, [string[]]$EmergencyAccessIds = @(), [bool]$RequireCloudGroupSidTag = $false)
    $dir = Join-Path $PackageDir 'entra'
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $groups = @(Read-Dataset -Directory $dir -Name 'groups')
    $caPolicies = @(Read-Dataset -Directory $dir -Name 'conditionalAccessPolicies')
    $authStrengthPolicies = @(Read-Dataset -Directory $dir -Name 'authenticationStrengthPolicies')
    $oauth2Grants = @(Read-Dataset -Directory $dir -Name 'oauth2PermissionGrants')
    $applications = @(Read-Dataset -Directory $dir -Name 'applications')
    $sps = @(Read-Dataset -Directory $dir -Name 'servicePrincipals')
    $skus = @(Read-Dataset -Directory $dir -Name 'subscribedSkus')
    foreach ($bgId in @($EmergencyAccessIds)) {
        if (-not [string]::IsNullOrWhiteSpace($bgId)) { Add-KnownName $bgId.Trim() }
    }
    foreach ($row in @($groups + $caPolicies + $authStrengthPolicies + $sps)) {
        Add-KnownName (Get-Prop $row 'displayName')
        Add-KnownName (Get-Prop $row 'id')
    }
    foreach ($sp in $sps) { Add-KnownName (Get-Prop $sp 'appId') }
    foreach ($app in $applications) {
        Add-KnownName (Get-Prop $app 'displayName')
        Add-KnownName (Get-Prop $app 'id')
        Add-KnownName (Get-Prop $app 'appId')
    }
    foreach ($grant in $oauth2Grants) {
        Add-KnownName (Get-Prop $grant 'clientId')
        Add-KnownName (Get-Prop $grant 'resourceId')
    }
    $authStrengthById = @{}
    foreach ($asp in $authStrengthPolicies) {
        $aspId = "$(Get-Prop $asp 'id' '')".Trim().ToLowerInvariant()
        $aspReq = "$(Get-Prop $asp 'requirementsSatisfied' '')".Trim()
        if ($aspId -and $aspReq) { $authStrengthById[$aspId] = $aspReq }
    }
    $dynamicGroups = @($groups | Where-Object { @(Get-Prop $_ 'groupTypes' @()) -contains 'DynamicMembership' }).Count
    $avdAppIds = @('9cdead84-a844-4324-93f2-b2e6bb768d07', 'a4a365df-50f1-4397-bc59-1a1564b8bb9c', '270efc09-cd0d-444b-a71f-39af4910ec45', '00cb2876-7ebd-4aa4-9cc9-d28bd4d359a9', '0af06dc6-e4b5-4f28-818e-e78e62d137a5')
    $avdCa = @($caPolicies | Where-Object {
            $incApps = @(Get-PathValue $_ 'conditions.applications.includeApplications' @())
            $incApps -contains 'All' -or @($incApps | Where-Object { $avdAppIds -contains "$_" }).Count -gt 0
        })
    $caStates = Get-CountMap @($avdCa | ForEach-Object { Get-Prop $_ 'state' }) '^[A-Za-z]{2,40}$'
    $mfaEnforced = @($avdCa | Where-Object { "$(Get-Prop $_ 'state' '')" -eq 'enabled' -and (Test-CaPolicyGrantEnforced -Policy $_ -Control 'mfa' -AuthStrengthById $authStrengthById) }).Count
    $mfaReportOnly = @($avdCa | Where-Object { "$(Get-Prop $_ 'state' '')" -eq 'enabledForReportingButNotEnforced' -and (Test-CaPolicyGrantEnforced -Policy $_ -Control 'mfa' -AuthStrengthById $authStrengthById) }).Count
    $compEnforced = @($avdCa | Where-Object { "$(Get-Prop $_ 'state' '')" -eq 'enabled' -and (Test-CaPolicyGrantEnforced -Policy $_ -Control 'compliantDevice' -AuthStrengthById $authStrengthById) }).Count
    $compReportOnly = @($avdCa | Where-Object { "$(Get-Prop $_ 'state' '')" -eq 'enabledForReportingButNotEnforced' -and (Test-CaPolicyGrantEnforced -Policy $_ -Control 'compliantDevice' -AuthStrengthById $authStrengthById) }).Count
    $sifConfigured = @($avdCa | Where-Object { Test-True (Get-PathValue $_ 'sessionControls.signInFrequency.isEnabled') }).Count -gt 0
    $activeAvdCa = @($avdCa | Where-Object { "$(Get-Prop $_ 'state' '')" -in @('enabled', 'enabledForReportingButNotEnforced') })
    $configuredBg = @($EmergencyAccessIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim().ToLowerInvariant() })
    $breakGlassExcluded = $activeAvdCa.Count -gt 0 -and @($activeAvdCa | Where-Object {
            $exUsers = @(Get-PathValue $_ 'conditions.users.excludeUsers' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -notin @('none', 'guestsorexternalusers') })
            $exGroups = @(Get-PathValue $_ 'conditions.users.excludeGroups' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -ne 'none' })
            $exAll = @($exUsers + $exGroups)
            if ($configuredBg.Count -gt 0) {
                @($exAll | Where-Object { $configuredBg -contains $_ }).Count -eq 0
            } else {
                $exAll.Count -eq 0
            }
        }).Count -eq 0
    $kerberosReady = @($sps | Where-Object { Test-KerberosStoragePrincipalReady -ServicePrincipal $_ -OAuth2Grants $oauth2Grants -Applications $applications -RequireCloudGroupSidTag $RequireCloudGroupSidTag }).Count
    $eligibleSeats = 0
    $win365Seats = 0
    $skuCounts = @{}
    foreach ($sku in $skus) {
        $rawEnabled = Get-PathValue $sku 'prepaidUnits.enabled' 0
        $enabled = if ("$rawEnabled" -match '^-?\d+$') { [int]$rawEnabled } else { 0 }
        $consumed = [int](Get-Prop $sku 'consumedUnits' 0)
        $part = "$(Get-Prop $sku 'skuPartNumber' '')"
        if ($enabled -gt $consumed) {
            if ($part -match '(?i)^(CPC_|WINDOWS_365)') {
                $win365Seats += ($enabled - $consumed)
            } else {
                $eligibleSeats += ($enabled - $consumed)
            }
        }
        if ($enabled -ge 0) {
            $safePart = Get-PublicValue -Value $part -Pattern '^[A-Za-z0-9][A-Za-z0-9 ._/+()-]{0,63}$'
            if ($skuCounts.ContainsKey($safePart)) {
                $skuCounts[$safePart] += $enabled
            } else {
                $skuCounts[$safePart] = $enabled
            }
        }
    }
    $skuMap = [ordered]@{}
    foreach ($k in ($skuCounts.Keys | Sort-Object)) {
        $skuMap[$k] = [int]$skuCounts[$k]
    }
    $result = [ordered]@{
        userGroupsAssigned             = [int]$GroupRoleAssignments
        dynamicHostGroups              = [int]$dynamicGroups
        caPoliciesTargetingAvd         = $caStates
        caAvdRequiresMfa               = $(if ($mfaEnforced -gt 0) { 'enforced' } elseif ($mfaReportOnly -gt 0) { 'report-only' } else { 'none' })
        caAvdRequiresCompliantDevice   = $(if ($compEnforced -gt 0) { 'enforced' } elseif ($compReportOnly -gt 0) { 'report-only' } else { 'none' })
        caAvdSignInFrequencyConfigured = [bool]$sifConfigured
        caAvdBreakGlassExcluded        = [bool]$breakGlassExcluded
        kerberosStoragePrincipalsReady = [int]$kerberosReady
        skuAvdEligibleAvailable        = [int]$eligibleSeats
        skuWin365Available             = [int]$win365Seats
    }
    if ($skus.Count -gt 0 -and $skuMap.Count -gt 0) {
        $result.subscribedSkus = $skuMap
    }
    return $result
}

function Get-IntuneFact {
    param([string]$PackageDir)
    $dir = Join-Path $PackageDir 'intune'
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $settings = @(Read-Dataset -Directory $dir -Name 'settings')
    $mdm = @(Read-Dataset -Directory $dir -Name 'mdmPolicies')
    $profiles = @(Read-Dataset -Directory $dir -Name 'configurationPolicies')
    $filters = @(Read-Dataset -Directory $dir -Name 'assignmentFilters')
    $devices = @(Read-Dataset -Directory $dir -Name 'managedDevices')
    $cloudPcs = @(Read-Dataset -Directory $dir -Name 'cloudPcs')
    $provPolicies = @(Read-Dataset -Directory $dir -Name 'provisioningPolicies')
    $userSettings = @(Read-Dataset -Directory $dir -Name 'userSettings')
    $ancs = @(Read-Dataset -Directory $dir -Name 'onPremisesConnections')
    foreach ($row in @($mdm + $profiles + $filters + $devices + $cloudPcs + $provPolicies + $userSettings + $ancs)) {
        Add-KnownName (Get-Prop $row 'name')
        Add-KnownName (Get-Prop $row 'displayName')
        Add-KnownName (Get-Prop $row 'deviceName')
        Add-KnownName (Get-Prop $row 'managedDeviceName')
        Add-KnownName (Get-Prop $row 'id')
    }
    $firstSetting = $settings | Select-Object -First 1
    $secureByDefault = Test-True (Get-Prop $firstSetting 'secureByDefault' $true)
    $firstMdm = $mdm | Select-Object -First 1
    $mdmScopeRaw = "$(Get-Prop $firstMdm 'appliesTo' 'none')".ToLowerInvariant()
    $mdmScope = if ($mdmScopeRaw -in @('all', 'some', 'none')) { $mdmScopeRaw } else { 'none' }
    $multiSession = @($profiles | Where-Object { "$(Get-Prop $_ 'technologies' '')" -match 'windowsEnterpriseMultiSession|mdm' })
    $fslogix = @($profiles | Where-Object { Test-True (Get-Prop $_ 'fslogixConfigured') -or "$(Get-Prop $_ 'category' '')" -eq 'fslogix' }).Count -gt 0
    $shortpath = @($profiles | Where-Object { Test-True (Get-Prop $_ 'rdpShortpathConfigured') -or "$(Get-Prop $_ 'category' '')" -eq 'rdpShortpath' }).Count -gt 0
    $timeLimits = @($profiles | Where-Object { Test-True (Get-Prop $_ 'sessionTimeLimitsConfigured') -or "$(Get-Prop $_ 'category' '')" -eq 'sessionTimeLimits' }).Count -gt 0
    $updateRing = @($profiles | Where-Object { Test-True (Get-Prop $_ 'multiSessionUpdateRingAssigned') -or "$(Get-Prop $_ 'category' '')" -eq 'updateRing' }).Count -gt 0
    $msFilter = @($filters | Where-Object { "$(Get-Prop $_ 'rule' '')" -match 'ServerRdsh' }).Count -gt 0
    $cpcFilter = @($filters | Where-Object { "$(Get-Prop $_ 'rule' '')" -match 'Cloud PC' }).Count -gt 0
    $isoFilter = @($filters | Where-Object { "$(Get-Prop $_ 'rule' '')" -match 'avd-iso-' }).Count -gt 0
    $unfilteredAll = @($profiles | Where-Object { Test-True (Get-Prop $_ 'unfilteredAllDevices') }).Count
    $cpcCompliant = @($devices | Where-Object { "$(Get-Prop $_ 'model' '')" -like 'Cloud PC*' -and "$(Get-Prop $_ 'complianceState' '')" -eq 'compliant' }).Count
    $cpcNoncompliant = @($devices | Where-Object { "$(Get-Prop $_ 'model' '')" -like 'Cloud PC*' -and "$(Get-Prop $_ 'complianceState' '')" -eq 'noncompliant' }).Count

    $result = [ordered]@{
        noPolicyMeansNoncompliant      = [bool]$secureByDefault
        mdmAutoEnrollmentScope         = $mdmScope
        multiSessionCatalogProfiles    = [int]$multiSession.Count
        fslogixProfileConfigured       = [bool]$fslogix
        rdpShortpathConfigured         = [bool]$shortpath
        sessionTimeLimitsConfigured    = [bool]$timeLimits
        multiSessionUpdateRingAssigned = [bool]$updateRing
        assignmentFiltersCount         = [int]$filters.Count
        multiSessionFilterPresent      = [bool]$msFilter
        cloudPcFilterPresent           = [bool]$cpcFilter
        isolatedFilterPresent          = [bool]$isoFilter
        unfilteredAllDevicesPolicies   = [int]$unfilteredAll
        cloudPcManagedCompliant        = [int]$cpcCompliant
        cloudPcManagedNoncompliant     = [int]$cpcNoncompliant
    }
    if ((Test-Path -LiteralPath (Join-Path $dir 'cloudPcs.json')) -or
        (Test-Path -LiteralPath (Join-Path $dir 'provisioningPolicies.json')) -or
        (Test-Path -LiteralPath (Join-Path $dir 'userSettings.json')) -or
        (Test-Path -LiteralPath (Join-Path $dir 'onPremisesConnections.json'))) {
        $ssoAll = $provPolicies.Count -gt 0 -and @($provPolicies | Where-Object { -not (Test-True (Get-Prop $_ 'enableSingleSignOn')) }).Count -eq 0
        $hasAnc = $false
        $hasMhn = $false
        foreach ($pp in $provPolicies) {
            foreach ($djc in @(Get-Prop $pp 'domainJoinConfigurations' @())) {
                if (Get-Prop $djc 'onPremisesConnectionId') { $hasAnc = $true } else { $hasMhn = $true }
            }
        }
        $netMode = if ($hasAnc -and $hasMhn) { 'mixed' } elseif ($hasAnc) { 'azure-network-connection' } elseif ($hasMhn) { 'microsoft-hosted' } else { 'none' }
        $localAdminDisabled = $userSettings.Count -gt 0 -and @($userSettings | Where-Object { Test-True (Get-Prop $_ 'localAdminEnabled') }).Count -eq 0
        $rpHours = 0
        foreach ($us in $userSettings) {
            $freq = Get-PathValue $us 'restorePointSetting.frequencyInHours'
            if ($null -ne $freq -and "$freq" -match '^\d+$') {
                $h = [int]"$freq"
                if ($h -gt $rpHours) { $rpHours = $h }
            }
        }
        $ancFailed = @($ancs | Where-Object { "$(Get-Prop $_ 'healthCheckStatus' '')" -eq 'failed' }).Count
        $result.win365 = [ordered]@{
            cloudPcCountByStatus          = Get-CountMap @($cloudPcs | ForEach-Object { Get-Prop $_ 'status' }) '^[A-Za-z]{2,40}$'
            provisioningPoliciesCount     = [int]$provPolicies.Count
            ssoEnabledOnAllPolicies       = [bool]$ssoAll
            networkMode                   = $netMode
            ancCountByHealth              = Get-CountMap @($ancs | ForEach-Object { Get-Prop $_ 'healthCheckStatus' }) '^[A-Za-z]{2,40}$'
            ancFailedCount                = [int]$ancFailed
            userSettingsCount             = [int]$userSettings.Count
            localAdminDisabled            = [bool]$localAdminDisabled
            restorePointFrequencyHoursMax = [int]$rpHours
            customImagesReady             = 0
        }
    }
    return $result
}

function Get-M365Fact {
    param([string]$PackageDir)
    $dir = Join-Path $PackageDir 'm365'
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $profiles = @(Read-Dataset -Directory $dir -Name 'configurationPolicies')
    $teams = @(Read-Dataset -Directory $dir -Name 'teamsVdiPolicies')
    $spSettings = @(Read-Dataset -Directory $dir -Name 'sharepointSettings')
    foreach ($row in @($profiles + $teams)) {
        Add-KnownName (Get-Prop $row 'name')
        Add-KnownName (Get-Prop $row 'displayName')
        Add-KnownName (Get-Prop $row 'id')
    }
    $silent = @($profiles | Where-Object { Test-True (Get-Prop $_ 'oneDriveSilentConfigEnabled') }).Count -gt 0
    $kfm = if (@($profiles | Where-Object { "$(Get-Prop $_ 'oneDriveKfmState' '')" -eq 'enforced' }).Count -gt 0) { 'enforced' }
        elseif (@($profiles | Where-Object { "$(Get-Prop $_ 'oneDriveKfmState' '')" -eq 'prompt' }).Count -gt 0) { 'prompt' } else { 'none' }
    $fod = @($profiles | Where-Object { Test-True (Get-Prop $_ 'oneDriveFilesOnDemandEnabled') }).Count -gt 0
    $sca = @($profiles | Where-Object { Test-True (Get-Prop $_ 'm365AppsSharedComputerActivation') }).Count -gt 0
    $outlook = @($profiles | Where-Object { Test-True (Get-Prop $_ 'outlookCachedModeConfigured') }).Count -gt 0
    $teamsOpt = if (@($profiles | Where-Object { "$(Get-Prop $_ 'teamsMediaOptimizationState' '')" -eq 'enabled' }).Count -gt 0 -or
        @($teams | Where-Object { "$(Get-Prop $_ 'VdiMediaOptimization' '')" -eq 'Enabled' }).Count -gt 0) { 'enabled' } else { 'disabled' }
    $mmr = @($profiles | Where-Object { Test-True (Get-Prop $_ 'mmrConfigured') }).Count -gt 0
    $fact = [ordered]@{
        oneDriveSilentConfigEnabled      = [bool]$silent
        oneDriveKfmState                 = $kfm
        oneDriveFilesOnDemandEnabled     = [bool]$fod
        m365AppsSharedComputerActivation = [bool]$sca
        outlookCachedModeConfigured      = [bool]$outlook
        teamsMediaOptimizationState      = $teamsOpt
        mmrConfigured                    = [bool]$mmr
    }
    if ($spSettings.Count -gt 0) {
        $spRow = $spSettings[0]
        $sharingCap = "$(Get-Prop $spRow 'sharingCapability' '')"
        $idleObj = Get-Prop $spRow 'idleSessionSignOut'
        $idleEnabled = if ($null -ne $idleObj) { Test-True (Get-Prop $idleObj 'isEnabled') } else { $false }
        if ($sharingCap) { $fact['sharePointSharingCapability'] = $sharingCap }
        $fact['sharePointIdleSessionSignOutEnabled'] = [bool]$idleEnabled
    }
    return $fact
}

function Get-PowerPlatformFact {
    param([string]$PackageDir)
    $dir = Join-Path $PackageDir 'power-platform'
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $envs = @(Read-Dataset -Directory $dir -Name 'environments')
    $dlp = @(Read-Dataset -Directory $dir -Name 'dlpPolicies')
    $solutions = @(Read-Dataset -Directory $dir -Name 'solutions')
    $workflows = @(Read-Dataset -Directory $dir -Name 'workflows')
    foreach ($row in @($envs + $dlp + $solutions + $workflows)) {
        Add-KnownName (Get-Prop $row 'name')
        Add-KnownName (Get-Prop $row 'displayName')
        Add-KnownName (Get-Prop $row 'id')
    }
    $dedicated = @($envs | Where-Object { "$(Get-PathValue $_ 'properties.environmentSku' '')" -ne 'Default' -and "$(Get-Prop $_ 'type' '')" -ne 'Default' }).Count
    $defaultClass = 'General'
    if ($dlp.Count -gt 0) {
        $rawClass = "$(Get-Prop ($dlp | Select-Object -First 1) 'defaultConnectorsClassification' 'General')"
        if ($rawClass -in @('Blocked', 'Confidential', 'General')) { $defaultClass = $rawClass }
    }
    $flowStates = Get-CountMap @($workflows | ForEach-Object { Get-Prop $_ 'state' }) '^[A-Za-z]{2,40}$'
    return [ordered]@{
        dedicatedEnvironments         = [int]$dedicated
        dlpPoliciesCoveringAvdEnv     = [int]$dlp.Count
        dlpDefaultGroupClassification = $defaultClass
        avdDay2SolutionsDeployed      = [int]$solutions.Count
        avdDay2FlowsActive            = $flowStates
    }
}

function Get-InsightsFact {
    param([string]$PackageDir)
    $benchMod = Join-Path $PSScriptRoot 'lib/AvdBenchmark.psm1'
    if (-not (Test-Path -LiteralPath $benchMod)) { return $null }
    $insightsDir = Join-Path $PackageDir 'insights'
    if (Test-Path -LiteralPath $insightsDir) {
        Import-Module $benchMod -Force
        return Get-AvdInsightsFact -Directory $insightsDir
    }
    foreach ($child in @(Get-ChildItem -LiteralPath $PackageDir -Directory -ErrorAction SilentlyContinue)) {
        $subInsights = Join-Path $child.FullName 'insights'
        if (Test-Path -LiteralPath $subInsights) {
            Import-Module $benchMod -Force
            return Get-AvdInsightsFact -Directory $subInsights
        }
    }
    return $null
}

function Get-ValidationFact {
    param($Package, [hashtable]$Targets)
    $m = $Package.Manifest
    $subId = "$(Get-Prop $m 'SubscriptionId' '')"
    Add-KnownName (Get-Prop $m 'SubscriptionName')
    Add-KnownName (Get-Prop $m 'Identity')
    $inputs = Get-Prop $m 'Inputs'
    if ($inputs) {
        foreach ($p in $inputs.PSObject.Properties) {
            if ($p.Name -notin @('Location', 'MetadataLocation', 'SessionHostCount', 'SessionHostVmSize', 'MaxHeartbeatAgeMinutes', 'IpBufferPercent', 'IncludeNetworkProbe')) { Add-KnownName $p.Value }
        }
    }
    $rows = @(Read-Dataset -Directory $Package.Directory -Name 'validation-results')
    foreach ($r in $rows) { Add-KnownName (Get-Prop $r 'Scope') }

    $subPseudonym = Get-Pseudonym 'sub' $subId
    $checks = @($rows | ForEach-Object {
            $check = [ordered]@{
                phase    = Get-PublicValue (Get-Prop $_ 'Phase') '^[A-Za-z]{2,40}$'
                category = Get-PublicValue (Get-Prop $_ 'Category') '^[A-Za-z]{2,40}$'
                check    = Get-PublicValue (Get-Prop $_ 'Check') "^[A-Za-z0-9][A-Za-z0-9 ._:/()+,'-]{0,99}$"
                status   = Get-PublicValue (Get-Prop $_ 'Status') '^(PASS|WARN|FAIL|INFO|SKIP)$'
            }
            $scope = "$(Get-Prop $_ 'Scope' '')".Trim().ToLowerInvariant()
            if ($scope -and $Targets.ContainsKey($scope)) { $check.target = $Targets[$scope] }
            elseif ($scope -and ($scope -eq $subId.ToLowerInvariant() -or $scope -eq "$(Get-Prop $m 'SubscriptionName' '')".ToLowerInvariant())) { $check.target = $subPseudonym }
            $check
        })

    $counts = Get-Prop $m 'Counts'
    $facts = [ordered]@{
        subscription = $subPseudonym
        mode         = Get-PublicValue (Get-Prop $m 'Mode') '^[A-Za-z]{2,30}$'
        generatedUtc = $Package.GeneratedUtc
        verdict      = Get-PublicValue (Get-Prop $m 'Verdict') '^[A-Z]{2,10}$'
        counts       = [ordered]@{}
        inputs       = [ordered]@{}
        checks       = $checks
    }
    foreach ($k in @('Fail', 'Warn', 'Pass', 'Info', 'Skip')) {
        $v = Get-Prop $counts $k
        if ("$v" -match '^\d+$') { $facts.counts[$k.ToLowerInvariant()] = [int]"$v" }
    }
    if ($inputs) {
        $loc = "$(Get-Prop $inputs 'Location' '')".ToLowerInvariant()
        if ($loc -match '^[a-z0-9]{2,40}$') { $facts.inputs.region = $loc }
        $count = Get-Prop $inputs 'SessionHostCount'
        if ("$count" -match '^\d+$' -and [int]"$count" -gt 0) { $facts.inputs.sessionHostCount = [int]"$count" }
        $size = "$(Get-Prop $inputs 'SessionHostVmSize' '')"
        if ($size -match '^Standard_[A-Za-z0-9_]{1,40}$') { $facts.inputs.sessionHostVmSize = $size }
    }
    return $facts
}

function Get-IsolationEdge {
    # Derives deduplicated, canonically sorted cross-scope resource sharing edges (ADR 0061)
    # using only sub-* and hp-* pseudonyms. Never emits GUIDs, names, or paths.
    param(
        [hashtable]$SubscriptionDirs = @{},
        [string]$CollectorPackageDir = ''
    )

    $edgeSet = @{}
    $edgeList = New-Object System.Collections.Generic.List[object]

    $getSubGuid = {
        param([string]$ArmId)
        if ([string]::IsNullOrWhiteSpace($ArmId)) { return '' }
        if ($ArmId -match '(?i)/subscriptions/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') {
            return $Matches[1].ToLowerInvariant()
        }
        return ''
    }

    $addEdge = {
        param([string]$ScopeA, [string]$ScopeB, [string]$Surface)
        if ([string]::IsNullOrWhiteSpace($ScopeA) -or [string]::IsNullOrWhiteSpace($ScopeB) -or [string]::IsNullOrWhiteSpace($Surface)) { return }
        if ($ScopeA -cnotmatch '^(sub|hp)-[0-9a-f]{8}$') { return }
        if ($ScopeB -cnotmatch '^(sub|hp)-[0-9a-f]{8}$') { return }
        if ($ScopeA -ceq $ScopeB) { return }
        $left = $ScopeA
        $right = $ScopeB
        if ([string]::CompareOrdinal($left, $right) -gt 0) {
            $left = $ScopeB
            $right = $ScopeA
        }
        $key = "$left|$right|$Surface"
        if (-not $edgeSet.ContainsKey($key)) {
            $edgeSet[$key] = $true
            $edgeList.Add([ordered]@{
                    scopeId           = $left
                    sharedWithScopeId = $right
                    surface           = $Surface
                })
        }
    }

    $addPairwiseEdges = {
        param([string[]]$ScopeIds, [string]$Surface)
        $unique = @($ScopeIds | Where-Object { $_ } | Sort-Object -Unique)
        for ($i = 0; $i -lt $unique.Count; $i++) {
            for ($j = $i + 1; $j -lt $unique.Count; $j++) {
                & $addEdge $unique[$i] $unique[$j] $Surface
            }
        }
    }

    $hpArmToInfo = @{}
    $vmToHp = @{}
    $storageIdsByName = @{}
    $storageSubById = @{}
    $dcrWorkspaces = @{}
    $hpsByVnetKey = @{}

    # Pass 1: index host pools, session host VMs, storage accounts, DCRs, and VM->VNet links across all collected subscriptions.
    foreach ($subGuidRaw in ($SubscriptionDirs.Keys | Sort-Object)) {
        $subGuid = "$subGuidRaw".Trim().ToLowerInvariant()
        if (-not $subGuid) { continue }
        $subPseudo = Get-Pseudonym 'sub' $subGuid
        $subDir = $SubscriptionDirs[$subGuidRaw]
        $rebuildDir = Join-Path $subDir 'rebuild'

        $hpByNameInSub = @{}
        $hpsInSub = New-Object System.Collections.Generic.List[string]
        $hpRows = @(Read-Dataset -Directory $subDir -Name 'avd-host-pools')
        if ($hpRows.Count -eq 0) {
            foreach ($rbHp in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.desktopvirtualization-hostpools.json'))) {
                $hpRows += [pscustomobject]@{
                    Name = Get-Prop $rbHp 'name'
                    Id   = Get-Prop $rbHp 'id'
                }
            }
        }
        foreach ($hp in $hpRows) {
            $hpArmId = "$(Get-Prop $hp 'Id' '')".Trim()
            if (-not $hpArmId) { continue }
            $hpPseudo = Get-Pseudonym 'hp' $hpArmId
            $hpArmLower = $hpArmId.ToLowerInvariant()
            $hpNameLower = "$(Get-Prop $hp 'Name' '')".Trim().ToLowerInvariant()
            $info = [pscustomobject]@{
                HpPseudo  = $hpPseudo
                HpArmId   = $hpArmLower
                SubGuid   = $subGuid
                SubPseudo = $subPseudo
            }
            $hpArmToInfo[$hpArmLower] = $info
            if ($hpNameLower) { $hpByNameInSub[$hpNameLower] = $info }
            [void]$hpsInSub.Add($hpPseudo)
        }
        if ($hpsInSub.Count -gt 1) {
            & $addPairwiseEdges @($hpsInSub.ToArray()) 'subscription'
        }

        foreach ($sh in @(Read-Dataset -Directory $subDir -Name 'avd-session-hosts')) {
            $poolLower = "$(Get-Prop $sh 'HostPool' '')".Trim().ToLowerInvariant()
            $vmArmLower = "$(Get-Prop $sh 'ResourceId' '')".Trim().ToLowerInvariant()
            if ($vmArmLower -and $hpByNameInSub.ContainsKey($poolLower)) {
                $vmToHp[$vmArmLower] = $hpByNameInSub[$poolLower]
            }
        }
        foreach ($rbSh in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.desktopvirtualization-hostpools-sessionhosts.json'))) {
            $rbShId = "$(Get-Prop $rbSh 'id' '')".ToLowerInvariant()
            $vmArmLower = "$(Get-PathValue $rbSh 'properties.resourceId' '')".Trim().ToLowerInvariant()
            if ($vmArmLower -and -not $vmToHp.ContainsKey($vmArmLower) -and $rbShId -match '^(.+?)/sessionhosts/') {
                $hpKey = $Matches[1]
                if ($hpArmToInfo.ContainsKey($hpKey)) {
                    $vmToHp[$vmArmLower] = $hpArmToInfo[$hpKey]
                }
            }
        }

        foreach ($st in @(Read-Dataset -Directory $subDir -Name 'storage-accounts')) {
            $stId = "$(Get-Prop $st 'Id' '')".Trim().ToLowerInvariant()
            $stName = "$(Get-Prop $st 'StorageAccountName' '')".Trim().ToLowerInvariant()
            if ($stId) {
                $stSub = & $getSubGuid $stId
                if (-not $stSub) { $stSub = $subGuid }
                $storageSubById[$stId] = $stSub
                if ($stName) {
                    if (-not $storageIdsByName.ContainsKey($stName)) {
                        $storageIdsByName[$stName] = New-Object System.Collections.Generic.List[string]
                    }
                    if (-not $storageIdsByName[$stName].Contains($stId)) {
                        [void]$storageIdsByName[$stName].Add($stId)
                    }
                }
            }
        }

        foreach ($dcr in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.insights-datacollectionrules.json'))) {
            Add-KnownName (Get-Prop $dcr 'name')
            Add-KnownName (Get-Prop $dcr 'id')
            $dcrId = "$(Get-Prop $dcr 'id' '')".Trim().ToLowerInvariant()
            if (-not $dcrId) { continue }
            $wsList = New-Object System.Collections.Generic.List[string]
            foreach ($laDest in @(Get-PathValue $dcr 'properties.destinations.logAnalytics' @())) {
                $wsId = "$(Get-Prop $laDest 'workspaceResourceId' '')".Trim()
                if ($wsId) {
                    Add-KnownName $wsId
                    $wsLower = $wsId.ToLowerInvariant()
                    if (-not $wsList.Contains($wsLower)) { [void]$wsList.Add($wsLower) }
                }
            }
            if ($wsList.Count -gt 0) { $dcrWorkspaces[$dcrId] = @($wsList.ToArray()) }
        }

        # Map NICs -> VNet keys for PE-to-HostPool correlation
        $nicIdToVmId = @{}
        foreach ($rbVm in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.compute-virtualmachines.json'))) {
            $vmIdLower = "$(Get-Prop $rbVm 'id' '')".Trim().ToLowerInvariant()
            if (-not $vmIdLower) { continue }
            foreach ($nicRef in @(Get-PathValue $rbVm 'properties.networkProfile.networkInterfaces' @())) {
                $nicId = "$(Get-Prop $nicRef 'id' '')".Trim().ToLowerInvariant()
                if ($nicId) { $nicIdToVmId[$nicId] = $vmIdLower }
            }
        }
        foreach ($nic in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.network-networkinterfaces.json'))) {
            Add-KnownName (Get-Prop $nic 'name')
            Add-KnownName (Get-Prop $nic 'id')
            $nicId = "$(Get-Prop $nic 'id' '')".Trim().ToLowerInvariant()
            $vmIdLower = "$(Get-PathValue $nic 'properties.virtualMachine.id' '')".Trim().ToLowerInvariant()
            if (-not $vmIdLower -and $nicId -and $nicIdToVmId.ContainsKey($nicId)) {
                $vmIdLower = $nicIdToVmId[$nicId]
            }
            if (-not $vmIdLower -or -not $vmToHp.ContainsKey($vmIdLower)) { continue }
            $hpInfo = $vmToHp[$vmIdLower]
            foreach ($ipCfg in @(Get-PathValue $nic 'properties.ipConfigurations' @())) {
                $subnetId = "$(Get-PathValue $ipCfg 'properties.subnet.id' '')".Trim().ToLowerInvariant()
                if (-not $subnetId) { continue }
                if ($subnetId -match '^(.+?/providers/microsoft\.network/virtualnetworks/([^/]+))/subnets/') {
                    $vnetArmId = $Matches[1]
                    $vnetNameKey = "$subGuid|$($Matches[2])"
                    foreach ($vk in @($vnetArmId, $vnetNameKey)) {
                        if (-not $hpsByVnetKey.ContainsKey($vk)) {
                            $hpsByVnetKey[$vk] = New-Object System.Collections.Generic.List[object]
                        }
                        if (@($hpsByVnetKey[$vk] | Where-Object { $_.HpPseudo -ceq $hpInfo.HpPseudo }).Count -eq 0) {
                            [void]$hpsByVnetKey[$vk].Add($hpInfo)
                        }
                    }
                }
            }
        }
    }

    $resolveStorageKey = {
        param([string]$StorageArmId, [string]$AccountName)
        if (-not [string]::IsNullOrWhiteSpace($StorageArmId)) {
            $idLower = $StorageArmId.Trim().ToLowerInvariant()
            $stSub = & $getSubGuid $idLower
            return [pscustomobject]@{ Key = $idLower; SubGuid = $stSub }
        }
        if (-not [string]::IsNullOrWhiteSpace($AccountName)) {
            $nameLower = $AccountName.Trim().ToLowerInvariant()
            if ($storageIdsByName.ContainsKey($nameLower) -and $storageIdsByName[$nameLower].Count -eq 1) {
                $resolvedId = $storageIdsByName[$nameLower][0]
                $stSub = if ($storageSubById.ContainsKey($resolvedId)) { $storageSubById[$resolvedId] } else { & $getSubGuid $resolvedId }
                return [pscustomobject]@{ Key = $resolvedId; SubGuid = $stSub }
            }
            return [pscustomobject]@{ Key = "name:$nameLower"; SubGuid = '' }
        }
        return $null
    }

    $hpsByStorageKey = @{}
    $linkHpToStorage = {
        param($HpInfo, $StorageRef)
        if ($null -eq $HpInfo -or $null -eq $StorageRef) { return }
        if (-not $hpsByStorageKey.ContainsKey($StorageRef.Key)) {
            $hpsByStorageKey[$StorageRef.Key] = New-Object System.Collections.Generic.List[string]
        }
        if (-not $hpsByStorageKey[$StorageRef.Key].Contains($HpInfo.HpPseudo)) {
            [void]$hpsByStorageKey[$StorageRef.Key].Add($HpInfo.HpPseudo)
        }
        if ($StorageRef.SubGuid -and ($StorageRef.SubGuid -cne $HpInfo.SubGuid)) {
            Add-KnownName $StorageRef.SubGuid
            & $addEdge $HpInfo.HpPseudo (Get-Pseudonym 'sub' $StorageRef.SubGuid) 'storage'
        }
    }

    $galleryHps = @{}
    $laScopes = @{}
    $subsByRolePrincipal = @{}

    # Pass 2: collect peering, storage, gallery, log-analytics, private-dns, and role-assignment links per subscription.
    foreach ($subGuidRaw in ($SubscriptionDirs.Keys | Sort-Object)) {
        $subGuid = "$subGuidRaw".Trim().ToLowerInvariant()
        if (-not $subGuid) { continue }
        $subPseudo = Get-Pseudonym 'sub' $subGuid
        $subDir = $SubscriptionDirs[$subGuidRaw]
        $rebuildDir = Join-Path $subDir 'rebuild'

        # 1. VNet Peering
        foreach ($vnet in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.network-virtualnetworks.json'))) {
            Add-KnownName (Get-Prop $vnet 'name')
            Add-KnownName (Get-Prop $vnet 'id')
            foreach ($peering in @(Get-PathValue $vnet 'properties.virtualNetworkPeerings' @())) {
                $remoteId = "$(Get-PathValue $peering 'properties.remoteVirtualNetwork.id' (Get-PathValue $peering 'remoteVirtualNetwork.id' ''))".Trim()
                if (-not $remoteId) { continue }
                Add-KnownName $remoteId
                $remoteSubGuid = & $getSubGuid $remoteId
                if ($remoteSubGuid -and ($remoteSubGuid -cne $subGuid)) {
                    Add-KnownName $remoteSubGuid
                    & $addEdge $subPseudo (Get-Pseudonym 'sub' $remoteSubGuid) 'peering'
                }
            }
        }

        # 2. Storage (run-commands, host-pool/RG FSLogixPath or storage links, private endpoints)
        foreach ($rcRead in @(Read-JsonFile -Path (Join-Path $rebuildDir 'rest/run-commands.json'))) {
            if ("$(Get-Prop $rcRead 'status' '')" -ne 'ok') { continue }
            $parentVmId = "$(Get-Prop $rcRead 'parentId' '')".Trim().ToLowerInvariant()
            if (-not $parentVmId -or -not $vmToHp.ContainsKey($parentVmId)) { continue }
            $hpInfo = $vmToHp[$parentVmId]
            foreach ($rcItem in @(Get-Prop $rcRead 'items' @())) {
                foreach ($prm in @(Get-PathValue $rcItem 'properties.parameters' @())) {
                    $pval = "$(Get-Prop $prm 'value' '')"
                    if ($pval -match '(?i)\\\\([a-z0-9]{3,24})\.file\.core\.') {
                        $acct = $Matches[1]
                        Add-KnownName $acct
                        $stRef = & $resolveStorageKey '' $acct
                        & $linkHpToStorage $hpInfo $stRef
                    }
                }
            }
        }

        $rbHpById = @{}
        foreach ($rbHp in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.desktopvirtualization-hostpools.json'))) {
            $rbHpId = "$(Get-Prop $rbHp 'id' '')".Trim().ToLowerInvariant()
            if ($rbHpId) { $rbHpById[$rbHpId] = $rbHp }
        }
        $hpByRgName = @{}
        foreach ($hpRow in @(Read-Dataset -Directory $subDir -Name 'avd-host-pools')) {
            $hpArmId = "$(Get-Prop $hpRow 'Id' '')".Trim().ToLowerInvariant()
            if (-not $hpArmId -or -not $hpArmToInfo.ContainsKey($hpArmId)) { continue }
            $hpInfo = $hpArmToInfo[$hpArmId]
            $rbHp = if ($rbHpById.ContainsKey($hpArmId)) { $rbHpById[$hpArmId] } else { $null }
            $rgName = "$(Get-Prop $hpRow 'ResourceGroupName' '')".Trim().ToLowerInvariant()
            if (-not $rgName -and $hpArmId -match '/resourcegroups/([^/]+)/') { $rgName = $Matches[1] }
            if ($rgName) {
                if (-not $hpByRgName.ContainsKey($rgName)) { $hpByRgName[$rgName] = New-Object System.Collections.Generic.List[object] }
                [void]$hpByRgName[$rgName].Add($hpInfo)
            }
            $fslTag = Get-ResourceTagValue -Row $hpRow -RebuildRow $rbHp -TagName 'FSLogixPath'
            if ($fslTag -match '(?i)\\\\([a-z0-9]{3,24})\.file\.core\.') {
                $acct = $Matches[1]
                Add-KnownName $acct
                $stRef = & $resolveStorageKey '' $acct
                & $linkHpToStorage $hpInfo $stRef
            }
            $linkedStId = Get-ResourceTagValue -Row $hpRow -RebuildRow $rbHp -TagName 'StorageAccountId'
            if (-not $linkedStId) {
                $linkedStId = "$(Get-Prop $hpRow 'StorageAccountId' (Get-PathValue $rbHp 'properties.storageAccountId' ''))".Trim()
            }
            if ($linkedStId -match '(?i)/providers/microsoft\.storage/storageaccounts/') {
                Add-KnownName $linkedStId
                $stRef = & $resolveStorageKey $linkedStId ''
                & $linkHpToStorage $hpInfo $stRef
            }
        }
        foreach ($rgRow in @(Read-Dataset -Directory $subDir -Name 'resource-groups')) {
            $rgName = "$(Get-Prop $rgRow 'ResourceGroupName' '')".Trim().ToLowerInvariant()
            if (-not $rgName -or -not $hpByRgName.ContainsKey($rgName)) { continue }
            $fslTag = Get-ResourceTagValue -Row $rgRow -RebuildRow $null -TagName 'FSLogixPath'
            if ($fslTag -match '(?i)\\\\([a-z0-9]{3,24})\.file\.core\.') {
                $acct = $Matches[1]
                Add-KnownName $acct
                $stRef = & $resolveStorageKey '' $acct
                foreach ($hpInfo in $hpByRgName[$rgName]) {
                    & $linkHpToStorage $hpInfo $stRef
                }
            }
        }

        $rbPes = @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.network-privateendpoints.json'))
        if ($rbPes.Count -gt 0) {
            foreach ($pe in $rbPes) {
                Add-KnownName (Get-Prop $pe 'name')
                Add-KnownName (Get-Prop $pe 'id')
                $peSubnetId = "$(Get-PathValue $pe 'properties.subnet.id' '')".Trim().ToLowerInvariant()
                $peVnetId = if ($peSubnetId -match '^(.+?/providers/microsoft\.network/virtualnetworks/[^/]+)/subnets/') { $Matches[1] } else { '' }
                $conns = @(Get-PathValue $pe 'properties.privateLinkServiceConnections' @()) + @(Get-PathValue $pe 'properties.manualPrivateLinkServiceConnections' @())
                foreach ($c in $conns) {
                    $plsId = "$(Get-PathValue $c 'properties.privateLinkServiceId' '')".Trim()
                    if ($plsId -match '(?i)/providers/microsoft\.storage/storageaccounts/') {
                        Add-KnownName $plsId
                        $stRef = & $resolveStorageKey $plsId ''
                        if ($stRef.SubGuid -and ($stRef.SubGuid -cne $subGuid)) {
                            Add-KnownName $stRef.SubGuid
                            & $addEdge $subPseudo (Get-Pseudonym 'sub' $stRef.SubGuid) 'storage'
                        }
                        if ($peVnetId -and $hpsByVnetKey.ContainsKey($peVnetId)) {
                            foreach ($hpInfo in $hpsByVnetKey[$peVnetId]) {
                                & $linkHpToStorage $hpInfo $stRef
                            }
                        }
                    }
                }
            }
        } else {
            foreach ($pe in @(Read-Dataset -Directory $subDir -Name 'private-endpoints')) {
                $peVnetName = "$(Get-Prop $pe 'VNet' '')".Trim().ToLowerInvariant()
                $grpIds = "$(Get-Prop $pe 'GroupIds' '')".ToLowerInvariant()
                foreach ($t in ("$(Get-Prop $pe 'TargetResource' '')" -split ',\s*')) {
                    $tTrim = "$t".Trim()
                    if (-not $tTrim) { continue }
                    $tLower = $tTrim.ToLowerInvariant()
                    $isStorageTarget = ($storageIdsByName.ContainsKey($tLower)) -or ($grpIds -match '\b(file|blob|dfs|table|queue)\b')
                    if (-not $isStorageTarget) { continue }
                    $stRef = & $resolveStorageKey '' $tTrim
                    if ($stRef.SubGuid -and ($stRef.SubGuid -cne $subGuid)) {
                        Add-KnownName $stRef.SubGuid
                        & $addEdge $subPseudo (Get-Pseudonym 'sub' $stRef.SubGuid) 'storage'
                    }
                    if ($peVnetName) {
                        $vnetNameKey = "$subGuid|$peVnetName"
                        if ($hpsByVnetKey.ContainsKey($vnetNameKey)) {
                            foreach ($hpInfo in $hpsByVnetKey[$vnetNameKey]) {
                                & $linkHpToStorage $hpInfo $stRef
                            }
                        }
                    }
                }
            }
        }

        # 3. Shared Image Gallery
        foreach ($vmRow in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.compute-virtualmachines.json'))) {
            $vmIdLower = "$(Get-Prop $vmRow 'id' '')".Trim().ToLowerInvariant()
            if (-not $vmIdLower -or -not $vmToHp.ContainsKey($vmIdLower)) { continue }
            $hpInfo = $vmToHp[$vmIdLower]
            $imgRefId = "$(Get-PathValue $vmRow 'properties.storageProfile.imageReference.id' '')".Trim()
            if ($imgRefId -match '(?i)^(.*?/providers/microsoft\.compute/galleries/[^/]+)') {
                $galId = $Matches[1].ToLowerInvariant()
                Add-KnownName $imgRefId
                Add-KnownName $galId
                if (-not $galleryHps.ContainsKey($galId)) {
                    $galleryHps[$galId] = New-Object System.Collections.Generic.List[string]
                }
                if (-not $galleryHps[$galId].Contains($hpInfo.HpPseudo)) {
                    [void]$galleryHps[$galId].Add($hpInfo.HpPseudo)
                }
                $galSubGuid = & $getSubGuid $galId
                if ($galSubGuid -and ($galSubGuid -cne $hpInfo.SubGuid)) {
                    Add-KnownName $galSubGuid
                    & $addEdge $hpInfo.HpPseudo (Get-Pseudonym 'sub' $galSubGuid) 'gallery'
                }
            }
        }

        # 4. Log Analytics (diagnostic settings & DCR associations)
        foreach ($diagRel in @('rest/diagnostic-settings.json', 'rest/subscription-diagnostic-settings.json', 'rest/storage-diagnostic-settings.json', 'rest/storage-account-diagnostic-settings.json', 'rest/storage-blob-diagnostic-settings.json')) {
            $diagPath = Join-Path $rebuildDir $diagRel
            if (-not (Test-Path -LiteralPath $diagPath)) { continue }
            foreach ($read in @(Read-JsonFile -Path $diagPath)) {
                if ("$(Get-Prop $read 'status' 'ok')" -ne 'ok') { continue }
                $parentLower = "$(Get-Prop $read 'parentId' '')".Trim().ToLowerInvariant()
                $scopePseudo = $subPseudo
                $scopeSubGuid = $subGuid
                if ($parentLower -and $hpArmToInfo.ContainsKey($parentLower)) {
                    $scopePseudo = $hpArmToInfo[$parentLower].HpPseudo
                    $scopeSubGuid = $hpArmToInfo[$parentLower].SubGuid
                } elseif ($parentLower -and $vmToHp.ContainsKey($parentLower)) {
                    $scopePseudo = $vmToHp[$parentLower].HpPseudo
                    $scopeSubGuid = $vmToHp[$parentLower].SubGuid
                } elseif ($parentLower) {
                    $pSub = & $getSubGuid $parentLower
                    if ($pSub) {
                        $scopeSubGuid = $pSub
                        $scopePseudo = Get-Pseudonym 'sub' $pSub
                    }
                }
                foreach ($item in @(Get-Prop $read 'items' @())) {
                    $wsId = "$(Get-PathValue $item 'properties.workspaceId' '')".Trim()
                    if (-not $wsId) { continue }
                    Add-KnownName $wsId
                    $wsLower = $wsId.ToLowerInvariant()
                    if (-not $laScopes.ContainsKey($wsLower)) {
                        $laScopes[$wsLower] = New-Object System.Collections.Generic.List[string]
                    }
                    if (-not $laScopes[$wsLower].Contains($scopePseudo)) {
                        [void]$laScopes[$wsLower].Add($scopePseudo)
                    }
                    $wsSubGuid = & $getSubGuid $wsLower
                    if ($wsSubGuid -and $scopeSubGuid -and ($wsSubGuid -cne $scopeSubGuid)) {
                        Add-KnownName $wsSubGuid
                        & $addEdge $scopePseudo (Get-Pseudonym 'sub' $wsSubGuid) 'log-analytics'
                    }
                }
            }
        }
        foreach ($dcra in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.insights-datacollectionruleassociations.json'))) {
            Add-KnownName (Get-Prop $dcra 'name')
            Add-KnownName (Get-Prop $dcra 'id')
            $dcraId = "$(Get-Prop $dcra 'id' '')".Trim().ToLowerInvariant()
            $dcrId = "$(Get-PathValue $dcra 'properties.dataCollectionRuleId' '')".Trim().ToLowerInvariant()
            if (-not $dcrId -or -not $dcrWorkspaces.ContainsKey($dcrId)) { continue }
            $targetId = if ($dcraId -match '^(.+?)/providers/microsoft\.insights/datacollectionruleassociations/') { $Matches[1] } else { '' }
            $scopePseudo = $subPseudo
            $scopeSubGuid = $subGuid
            if ($targetId -and $vmToHp.ContainsKey($targetId)) {
                $scopePseudo = $vmToHp[$targetId].HpPseudo
                $scopeSubGuid = $vmToHp[$targetId].SubGuid
            } elseif ($targetId -and $hpArmToInfo.ContainsKey($targetId)) {
                $scopePseudo = $hpArmToInfo[$targetId].HpPseudo
                $scopeSubGuid = $hpArmToInfo[$targetId].SubGuid
            } elseif ($targetId) {
                $tSub = & $getSubGuid $targetId
                if ($tSub) {
                    $scopeSubGuid = $tSub
                    $scopePseudo = Get-Pseudonym 'sub' $tSub
                }
            }
            foreach ($wsLower in @($dcrWorkspaces[$dcrId])) {
                if (-not $laScopes.ContainsKey($wsLower)) {
                    $laScopes[$wsLower] = New-Object System.Collections.Generic.List[string]
                }
                if (-not $laScopes[$wsLower].Contains($scopePseudo)) {
                    [void]$laScopes[$wsLower].Add($scopePseudo)
                }
                $wsSubGuid = & $getSubGuid $wsLower
                if ($wsSubGuid -and $scopeSubGuid -and ($wsSubGuid -cne $scopeSubGuid)) {
                    Add-KnownName $wsSubGuid
                    & $addEdge $scopePseudo (Get-Pseudonym 'sub' $wsSubGuid) 'log-analytics'
                }
            }
        }

        # 5. Private DNS (private-dns-zone-groups & privateDnsZones/virtualNetworkLinks)
        foreach ($pdzg in @(Read-JsonFile -Path (Join-Path $rebuildDir 'rest/private-dns-zone-groups.json'))) {
            if ("$(Get-Prop $pdzg 'status' '')" -ne 'ok') { continue }
            $parentPeId = "$(Get-Prop $pdzg 'parentId' '')".Trim()
            $peSubGuid = & $getSubGuid $parentPeId
            if (-not $peSubGuid) { $peSubGuid = $subGuid }
            foreach ($item in @(Get-Prop $pdzg 'items' @())) {
                foreach ($cfg in @(Get-PathValue $item 'properties.privateDnsZoneConfigs' @())) {
                    $zoneId = "$(Get-PathValue $cfg 'properties.privateDnsZoneId' (Get-Prop $cfg 'privateDnsZoneId' ''))".Trim()
                    if (-not $zoneId) { continue }
                    Add-KnownName $zoneId
                    $dnsSubGuid = & $getSubGuid $zoneId
                    if ($dnsSubGuid -and ($dnsSubGuid -cne $peSubGuid)) {
                        Add-KnownName $dnsSubGuid
                        & $addEdge (Get-Pseudonym 'sub' $peSubGuid) (Get-Pseudonym 'sub' $dnsSubGuid) 'private-dns'
                    }
                }
            }
        }
        foreach ($vlink in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.network-privatednszones-virtualnetworklinks.json'))) {
            $linkId = "$(Get-Prop $vlink 'id' '')".Trim()
            Add-KnownName (Get-Prop $vlink 'name')
            Add-KnownName $linkId
            $dnsSubGuid = & $getSubGuid $linkId
            if (-not $dnsSubGuid) { $dnsSubGuid = $subGuid }
            $vnetId = "$(Get-PathValue $vlink 'properties.virtualNetwork.id' '')".Trim()
            if (-not $vnetId) { continue }
            Add-KnownName $vnetId
            $vnetSubGuid = & $getSubGuid $vnetId
            if ($vnetSubGuid -and ($vnetSubGuid -cne $dnsSubGuid)) {
                Add-KnownName $vnetSubGuid
                & $addEdge (Get-Pseudonym 'sub' $vnetSubGuid) (Get-Pseudonym 'sub' $dnsSubGuid) 'private-dns'
            }
        }

        # 6. Role assignment principal -> subscription mapping for CA exclusion correlation
        foreach ($ra in @(Read-Dataset -Directory $subDir -Name 'role-assignments')) {
            $oid = "$(Get-Prop $ra 'ObjectId' '')".Trim().ToLowerInvariant()
            if (-not $oid) { continue }
            $raScope = "$(Get-Prop $ra 'Scope' '')".Trim()
            $raSub = & $getSubGuid $raScope
            if (-not $raSub) { $raSub = $subGuid }
            $raSubPseudo = Get-Pseudonym 'sub' $raSub
            if (-not $subsByRolePrincipal.ContainsKey($oid)) {
                $subsByRolePrincipal[$oid] = New-Object System.Collections.Generic.List[string]
            }
            if (-not $subsByRolePrincipal[$oid].Contains($raSubPseudo)) {
                [void]$subsByRolePrincipal[$oid].Add($raSubPseudo)
            }
        }
        foreach ($rbRa in @(Read-JsonFile -Path (Join-Path $rebuildDir 'resources/microsoft.authorization-roleassignments.json'))) {
            $oid = "$(Get-PathValue $rbRa 'properties.principalId' '')".Trim().ToLowerInvariant()
            if (-not $oid) { continue }
            $raScope = "$(Get-PathValue $rbRa 'properties.scope' '')".Trim()
            $raSub = & $getSubGuid $raScope
            if (-not $raSub) { $raSub = $subGuid }
            $raSubPseudo = Get-Pseudonym 'sub' $raSub
            if (-not $subsByRolePrincipal.ContainsKey($oid)) {
                $subsByRolePrincipal[$oid] = New-Object System.Collections.Generic.List[string]
            }
            if (-not $subsByRolePrincipal[$oid].Contains($raSubPseudo)) {
                [void]$subsByRolePrincipal[$oid].Add($raSubPseudo)
            }
        }
    }

    foreach ($stKey in $hpsByStorageKey.Keys) {
        & $addPairwiseEdges @($hpsByStorageKey[$stKey].ToArray()) 'storage'
    }
    foreach ($galKey in $galleryHps.Keys) {
        & $addPairwiseEdges @($galleryHps[$galKey].ToArray()) 'gallery'
    }
    foreach ($wsKey in $laScopes.Keys) {
        & $addPairwiseEdges @($laScopes[$wsKey].ToArray()) 'log-analytics'
    }

    # 7. Conditional Access exclusions shared across scopes
    if (-not [string]::IsNullOrWhiteSpace($CollectorPackageDir)) {
        $entraDir = Join-Path $CollectorPackageDir 'entra'
        if (Test-Path -LiteralPath $entraDir) {
            $avdAppIds = @('9cdead84-a844-4324-93f2-b2e6bb768d07', 'a4a365df-50f1-4397-bc59-1a1564b8bb9c', '270efc09-cd0d-444b-a71f-39af4910ec45', '00cb2876-7ebd-4aa4-9cc9-d28bd4d359a9', '0af06dc6-e4b5-4f28-818e-e78e62d137a5')
            foreach ($ca in @(Read-Dataset -Directory $entraDir -Name 'conditionalAccessPolicies')) {
                $state = "$(Get-Prop $ca 'state' 'enabled')"
                if ($state -eq 'disabled') { continue }
                $incApps = @(Get-PathValue $ca 'conditions.applications.includeApplications' @())
                $targetsAvd = ($incApps -contains 'All') -or (@($incApps | Where-Object { $avdAppIds -contains "$_" }).Count -gt 0)
                if (-not $targetsAvd) { continue }
                $exUsers = @(Get-PathValue $ca 'conditions.users.excludeUsers' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -notin @('none', 'guestsorexternalusers', 'all') })
                $exGroups = @(Get-PathValue $ca 'conditions.users.excludeGroups' @() | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -notin @('none', 'all') })
                foreach ($pidLower in @($exUsers + $exGroups | Sort-Object -Unique)) {
                    Add-KnownName $pidLower
                    if ($subsByRolePrincipal.ContainsKey($pidLower)) {
                        & $addPairwiseEdges @($subsByRolePrincipal[$pidLower].ToArray()) 'ca-exclusion'
                    }
                }
            }
        }
    }

    $sortedEdges = @($edgeList | Sort-Object -Property @(
            @{ Expression = { $_.scopeId } },
            @{ Expression = { $_.sharedWithScopeId } },
            @{ Expression = { $_.surface } }
        ))
    return , [object[]]$sortedEdges
}

function Find-Leak {
    # Walks the snapshot. Returns category+path findings for anything resembling tenant data or secrets.
    # Never includes matched raw values in the returned strings. Version fields are exempt from the IP check.
    param($Node, [string]$Path = '$')
    if ($null -eq $Node) { return }
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in @($Node.Keys)) {
            foreach ($hit in (Find-Leak -Node "$k" -Path "$Path[key]")) { $hit }
            foreach ($hit in (Find-Leak -Node $Node[$k] -Path "$Path.$k")) { $hit }
        }
        return
    }
    if ($Node -is [System.Collections.IEnumerable] -and $Node -isnot [string]) {
        $i = 0
        foreach ($item in $Node) { foreach ($hit in (Find-Leak -Node $item -Path "$Path[$i]")) { $hit }; $i++ }
        return
    }
    $text = "$Node"
    $safeTenantPrefixes = @('contoso', 'example', 'fabrikam', 'northwind', 'tailspin', 'wingtiptoys', 'placeholder', 'tenant', 'yourtenant', 'mytenant', 'org')
    $safeUserDirs = @('user', 'username', 'runner', 'ubuntu', 'admin', 'administrator', 'contoso', 'example', 'yourname', 'default', 'public', 'all users', 'desktop', 'me', 'alice', 'bob')
    $safeSecretValues = @('changeme', 'placeholder', 'example', 'dummy', 'test', 'redacted', 'secret', 'password', 'none', 'null', 'true', 'false', 'your_secret_here', 'your-secret-here', 'your_password_here', 'your-password-here', 'xxx', 'xxxx', '...')
    $isSafeSecretVal = {
        param([string]$Val)
        $v = $Val.Trim().Trim('"', "'").ToLowerInvariant()
        if (-not $v) { return $true }
        if ($v.StartsWith('<') -or $v.StartsWith('$') -or $v.StartsWith('%') -or $v.StartsWith('*')) { return $true }
        if ($safeSecretValues -contains $v) { return $true }
        return ($v -match '^[*x.-]+$')
    }
    $isSafeHostPrefix = {
        param([string]$Prefix)
        $parts = @($Prefix.ToLowerInvariant().Trim('.') -split '\.' | Where-Object { $_ })
        if ($parts.Count -eq 0) { return $true }
        foreach ($part in $parts) {
            if ($safeTenantPrefixes -notcontains $part -and $part -notmatch '^(contoso|example|fabrikam|<)') { return $false }
        }
        return $true
    }

    if ($text -match '(?i)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----') { "pem-private-key at $Path" }
    if ($text -match '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{6,}') { "jwt-token at $Path" }
    if ($text -match '(?i)\bBearer\s+(?![<$])[A-Za-z0-9._~+/=-]{20,}') { "bearer-token at $Path" }
    if ($text -match '(?i)[?&]sig=(?![<$])[^&\s"''<>]{10,}') { "sas-signature at $Path" }
    if ($text -match '(?i)\bSharedAccessSignature\s*=\s*(?![<$])[^\s;"''<>]{10,}') { "shared-access-signature at $Path" }
    if ($text -match '(?i)(?:\bDefaultEndpointsProtocol\s*=\s*https?;[^\r\n]*\bAccountName\s*=|\bAccountName\s*=[^\r\n;]+;\s*AccountKey\s*=|\bBlobEndpoint\s*=[^\r\n]*SharedAccessSignature\s*=)') { "storage-connection-string at $Path" }
    foreach ($m in [regex]::Matches($text, '(?i)\b(?:AccountKey|SharedAccessKey|InstrumentationKey)\s*=\s*(?![<$])["'']?([A-Za-z0-9+/=_-]{16,})')) {
        if (-not (& $isSafeSecretVal $m.Groups[1].Value)) { "azure-key at $Path"; break }
    }
    foreach ($m in [regex]::Matches($text, '(?i)\b(?:clientSecret|client_secret|password|passwd|apiKey|api_key)\s*["'']?\s*[:=]\s*["'']?([^"''\s,;}\r\n]{6,})["'']?')) {
        if (-not (& $isSafeSecretVal $m.Groups[1].Value)) { "assigned-secret at $Path"; break }
    }

    if ($text -match '(?i)(?<![0-9a-f])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![0-9a-f])') { "guid at $Path" }
    if ($text -match '[A-Za-z0-9._%+-]+@([A-Za-z0-9-]+\.)+[A-Za-z]{2,}') { "email at $Path" }
    foreach ($m in [regex]::Matches($text, '(?i)\b((?:[A-Za-z0-9-]+\.)+)onmicrosoft\.(?:com|us)\b')) {
        if (-not (& $isSafeHostPrefix $m.Groups[1].Value)) { "onmicrosoft-domain at $Path"; break }
    }
    if ($text -match '\\\\[A-Za-z0-9]') { "unc-path at $Path" }
    foreach ($m in [regex]::Matches($text, '(?i)[A-Za-z]:\\Users\\([^\\/\r\n"''<>:*?|]+)')) {
        $u = $m.Groups[1].Value.Trim().ToLowerInvariant()
        if ($safeUserDirs -notcontains $u -and -not $u.StartsWith('<')) { "local-user-path at $Path"; break }
    }
    foreach ($m in [regex]::Matches($text, '(?<![A-Za-z0-9_])/(?:Users|home)/([^/\s"''<>]+)')) {
        $u = $m.Groups[1].Value.Trim().ToLowerInvariant()
        if ($safeUserDirs -notcontains $u -and -not $u.StartsWith('<')) { "local-user-path at $Path"; break }
    }
    if ($Path -notmatch '(?i)version') {
        foreach ($ip in [regex]::Matches($text, '(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])')) {
            if (@($ip.Value -split '\.' | Where-Object { [int]$_ -gt 255 }).Count) { continue }
            if ($ip.Value -notmatch '^(0\.0\.0\.0|127\.|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.)') { "ip-address at $Path" }
        }
        foreach ($ip6 in [regex]::Matches($text, '(?i)(?<![0-9a-f:])(?:(?:[0-9a-f]{1,4}:){7}[0-9a-f]{1,4}|(?:[0-9a-f]{1,4}:){1,7}:|(?:[0-9a-f]{1,4}:){1,6}:[0-9a-f]{1,4}|(?:[0-9a-f]{1,4}:){1,5}(?::[0-9a-f]{1,4}){1,2}|(?:[0-9a-f]{1,4}:){1,4}(?::[0-9a-f]{1,4}){1,3}|(?:[0-9a-f]{1,4}:){1,3}(?::[0-9a-f]{1,4}){1,4}|(?:[0-9a-f]{1,4}:){1,2}(?::[0-9a-f]{1,4}){1,5}|[0-9a-f]{1,4}:(?::[0-9a-f]{1,4}){1,6}|:(?::[0-9a-f]{1,4}){1,7}|::)(?![0-9a-f:])')) {
            $cand = $ip6.Value
            # Skip bare :: and timestamps like 12:34:56 (no double-colon and fewer than 7 colons)
            if ($cand -eq '::' -or $cand -eq '::1') { continue }
            if (($cand.Split(':').Count - 1) -lt 2) { continue }
            $parsedIp = $null
            if ([System.Net.IPAddress]::TryParse($cand, [ref]$parsedIp) -and $parsedIp.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
                $norm = $parsedIp.ToString().ToLowerInvariant()
                if ($norm -eq '::' -or $norm -eq '::1' -or $norm -match '^2001:(0?db8):') { continue }
                "ipv6-address at $Path"
                break
            }
        }
    }
}

function ConvertTo-AvdWaiverUtc {
    param([object]$Value)
    if ($null -eq $Value -or $Value -isnot [string]) { return $null }
    $s = [string]$Value
    if ($s -cnotmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z$') { return $null }
    $dt = [datetime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]([System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal)
    $formats = [string[]]@(
        "yyyy-MM-dd'T'HH:mm:ss'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.f'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.ffffff'Z'",
        "yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'"
    )
    if ([datetime]::TryParseExact($s, $formats, [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$dt)) {
        return $dt.ToUniversalTime()
    }
    return $null
}

function Test-AvdWaiverReasonClean {
    param([object]$ReasonValue)
    if ($ReasonValue -isnot [string]) { return $false }
    $reason = [string]$ReasonValue
    if ($reason.Length -lt 12 -or $reason.Length -gt 480) { return $false }
    if ($reason -notmatch '\S') { return $false }
    $runeCount = 0
    for ($idx = 0; $idx -lt $reason.Length; $idx++) {
        $ch = $reason[$idx]
        if ([char]::IsHighSurrogate($ch)) {
            if (($idx + 1) -lt $reason.Length -and [char]::IsLowSurrogate($reason[$idx + 1])) {
                $cp = [char]::ConvertToUtf32($reason, $idx)
                $idx++
            } else {
                return $false
            }
        } elseif ([char]::IsLowSurrogate($ch)) {
            return $false
        } else {
            $cp = [int]$ch
        }
        $runeCount++
        if (
            ($cp -ge 0x0000 -and $cp -le 0x001F) -or
            ($cp -ge 0x007F -and $cp -le 0x009F) -or
            $cp -eq 0x00AD -or
            $cp -eq 0x034F -or
            $cp -eq 0x061C -or
            ($cp -ge 0x200B -and $cp -le 0x200F) -or
            ($cp -ge 0x2028 -and $cp -le 0x202E) -or
            ($cp -ge 0x2060 -and $cp -le 0x2064) -or
            ($cp -ge 0x2066 -and $cp -le 0x2069) -or
            ($cp -ge 0xFE00 -and $cp -le 0xFE0F) -or
            $cp -eq 0xFEFF -or
            $cp -eq 0xFFFD -or
            ($cp -ge 0xFFF9 -and $cp -le 0xFFFB) -or
            ($cp -ge 0xE0000 -and $cp -le 0xE007F) -or
            ($cp -ge 0xE0100 -and $cp -le 0xE01EF)
        ) {
            return $false
        }
    }
    if ($runeCount -lt 12 -or $runeCount -gt 240) { return $false }
    return $true
}

function Get-AvdDeployConfigWaiverSummary {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)][string]$ThreatRegisterPath,
        [object]$EvaluationNowUtc = $null
    )
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "DeployConfigPath not found: $ConfigPath"
    }
    if (-not (Test-Path -LiteralPath $ThreatRegisterPath -PathType Leaf)) {
        throw "Threat register not found: $ThreatRegisterPath"
    }
    $nowDt = if ($null -eq $EvaluationNowUtc -or ($EvaluationNowUtc -is [string] -and [string]::IsNullOrWhiteSpace($EvaluationNowUtc))) {
        [datetime]::UtcNow
    } elseif ($EvaluationNowUtc -is [datetime]) {
        $EvaluationNowUtc.ToUniversalTime()
    } elseif ($EvaluationNowUtc -is [DateTimeOffset]) {
        $EvaluationNowUtc.UtcDateTime
    } else {
        $parsedNow = ConvertTo-AvdWaiverUtc -Value $EvaluationNowUtc
        if ($null -eq $parsedNow) {
            throw "Invalid NowUtc timestamp: '$EvaluationNowUtc'"
        }
        $parsedNow
    }

    $cfgText = [System.IO.File]::ReadAllText((ConvertTo-SafeLongPath -Path (Resolve-Path -LiteralPath $ConfigPath).ProviderPath), [System.Text.Encoding]::UTF8)
    $jsonParseParams = @{ ErrorAction = 'Stop' }
    if ($PSVersionTable.PSVersion.Major -ge 7) { $jsonParseParams['DateKind'] = 'String' }
    $cfg = $cfgText | ConvertFrom-Json @jsonParseParams
    if ($null -eq $cfg) { throw "DeployConfigPath parsed to null: $ConfigPath" }
    $cfgSchema = "$(Get-Prop $cfg 'schema' '')".Trim()
    if ($cfgSchema -and $cfgSchema -cne 'deploy-config/v2') {
        throw "Expected deploy-config/v2 schema, got '$cfgSchema'"
    }

    $trText = [System.IO.File]::ReadAllText((ConvertTo-SafeLongPath -Path (Resolve-Path -LiteralPath $ThreatRegisterPath).ProviderPath), [System.Text.Encoding]::UTF8)
    $tr = $trText | ConvertFrom-Json -ErrorAction Stop
    $c38Controls = @{}
    foreach ($t in @(Get-Prop $tr 'threats' @())) {
        $tid = "$(Get-Prop $t 'id' '')".Trim()
        foreach ($c in @(Get-Prop $t 'controls' @())) {
            $cid = "$(Get-Prop $c 'controlId' '')".Trim()
            if ($tid -and $cid) {
                $c38Controls["$tid|$cid"] = [bool](Get-Prop $c 'waivable' $false)
            }
        }
    }

    $targetSub = "$(Get-Prop $cfg 'targetSubscriptionId' '')".Trim().ToLowerInvariant()
    $rawIsLab = Get-Prop $cfg 'isLab' $null
    $isLabBool = if ($null -eq $rawIsLab) { $null } else { [bool](Test-True $rawIsLab) }

    $sensitiveStrings = New-Object System.Collections.Generic.List[string]
    foreach ($sf in @('tenantId', 'targetSubscriptionId', 'labRunId', 'identifier', 'virtualMachineNamePrefix')) {
        $sv = "$(Get-Prop $cfg $sf '')".Trim()
        if ($sv) { [void]$sensitiveStrings.Add($sv) }
    }
    foreach ($subItem in @(Get-Prop $cfg 'approvedSubscriptions' @())) {
        $sv = "$subItem".Trim()
        if ($sv) { [void]$sensitiveStrings.Add($sv) }
    }
    $cfgTags = Get-Prop $cfg 'tags' $null
    if ($cfgTags -is [System.Collections.IDictionary]) {
        foreach ($tv in $cfgTags.Values) {
            $sv = "$tv".Trim()
            if ($sv) { [void]$sensitiveStrings.Add($sv) }
        }
    } elseif ($null -ne $cfgTags) {
        foreach ($tp in $cfgTags.PSObject.Properties) {
            $sv = "$($tp.Value)".Trim()
            if ($sv) { [void]$sensitiveStrings.Add($sv) }
        }
    }

    $waiversRaw = Get-Prop $cfg 'securityWaivers' $null
    $waivers = @(if ($null -ne $waiversRaw) { $waiversRaw })
    $activeCount = 0
    $expiredCount = 0
    $invalidCount = 0
    $seenPairs = @{}

    $allowedWaiverProps = @('controlId', 'threatId', 'reason', 'issuedUtc', 'expiresUtc', 'approvedBy')
    for ($idx = 0; $idx -lt $waivers.Count; $idx++) {
        $w = $waivers[$idx]
        if ($null -eq $w -or $w -is [string] -or $w -is [ValueType] -or $w -is [System.Collections.IList]) {
            $invalidCount++
            continue
        }
        $rawApprover = Get-Prop $w 'approvedBy' $null
        $rawReason = Get-Prop $w 'reason' $null
        if ($null -ne $rawApprover -and "$rawApprover".Trim()) { [void]$sensitiveStrings.Add("$rawApprover".Trim()) }
        if ($null -ne $rawReason -and "$rawReason".Trim()) { [void]$sensitiveStrings.Add("$rawReason".Trim()) }

        if ($idx -ge 25) {
            $invalidCount++
            continue
        }

        $wPropNames = if ($w -is [System.Collections.IDictionary]) {
            @($w.Keys | ForEach-Object { "$_" })
        } else {
            @($w.PSObject.Properties | ForEach-Object { $_.Name })
        }
        $hasDisallowedProp = $false
        if ($wPropNames.Count -gt 6) {
            $hasDisallowedProp = $true
        } else {
            foreach ($pName in $wPropNames) {
                if ($allowedWaiverProps -cnotcontains $pName) {
                    $hasDisallowedProp = $true
                    break
                }
            }
        }
        if ($hasDisallowedProp) {
            $invalidCount++
            continue
        }

        $cid = Get-Prop $w 'controlId' $null
        $tid = Get-Prop $w 'threatId' $null
        $issuedRaw = Get-Prop $w 'issuedUtc' $null
        $expiresRaw = Get-Prop $w 'expiresUtc' $null

        if ($cid -isnot [string] -or $cid.Length -lt 1 -or $cid.Length -gt 64 -or $cid -cnotmatch '^[A-Za-z0-9._-]+$') {
            $invalidCount++
            continue
        }
        if ($tid -isnot [string] -or $tid.Length -lt 1 -or $tid.Length -gt 16 -or $tid -cnotmatch '^AVD-T\d{2}$') {
            $invalidCount++
            continue
        }

        $pairKey = "$tid|$cid"
        if ($seenPairs.ContainsKey($pairKey)) {
            $invalidCount++
            continue
        }
        $seenPairs[$pairKey] = $true

        if ($rawApprover -isnot [string] -or $rawApprover -cnotmatch '^[a-z0-9][a-z0-9._-]{1,63}$') {
            $invalidCount++
            continue
        }
        if (-not (Test-AvdWaiverReasonClean -ReasonValue $rawReason)) {
            $invalidCount++
            continue
        }

        $issuedDt = ConvertTo-AvdWaiverUtc -Value $issuedRaw
        $expiresDt = ConvertTo-AvdWaiverUtc -Value $expiresRaw
        if ($null -eq $issuedDt -or $null -eq $expiresDt) {
            $invalidCount++
            continue
        }
        if ($expiresDt -lt $issuedDt) {
            $invalidCount++
            continue
        }
        if (($expiresDt - $issuedDt).TotalDays -gt 180) {
            $invalidCount++
            continue
        }
        if ($issuedDt -gt $nowDt) {
            $invalidCount++
            continue
        }
        if (-not $c38Controls.ContainsKey($pairKey) -or -not $c38Controls[$pairKey]) {
            $invalidCount++
            continue
        }
        if ($expiresDt -lt $nowDt) {
            $expiredCount++
            continue
        }
        $activeCount++
    }

    return [pscustomobject]@{
        TargetSubscriptionId = $targetSub
        IsLab                = $isLabBool
        ActiveWaiverCount    = [int]$activeCount
        ExpiredWaiverCount   = [int]$expiredCount
        InvalidWaiverCount   = [int]$invalidCount
        SensitiveStrings     = @($sensitiveStrings.ToArray())
    }
}

# endregion

function Get-PointerValue {
    # Every value a JSON pointer names, with * for every array item. Missing steps give nothing.
    param([object]$Node, [string]$Pointer)
    $current = @(, $Node)
    foreach ($seg in ($Pointer.Trim('/') -split '/')) {
        $next = New-Object System.Collections.Generic.List[object]
        foreach ($n in $current) {
            if ($null -eq $n) { continue }
            if ($seg -eq '*') { foreach ($item in @($n)) { $next.Add($item) } }
            else { $v = Get-Prop $n $seg; if ($null -ne $v) { $next.Add($v) } }
        }
        $current = $next.ToArray()
    }
    return , $current
}

function Get-ManifestCoverage {
    # Which design decisions of a target-state manifest (avd-second-brain C14) this snapshot can
    # support, from the fact register (C15): a decision counts when the register says Azure-side
    # facts can decide it and at least one built C11 fact for it has data in this snapshot.
    param([object]$Snapshot, [object]$Register)
    $supported = @(); $needs = @()
    foreach ($d in @($Register.decisions)) {
        $has = $false
        if (@($d.decidableFrom) -contains 'azure') {
            foreach ($f in @($Register.facts | Where-Object { $_.contract -eq 'C11' -and $_.status -eq 'built' -and @($_.evidences) -contains $d.id })) {
                $values = @(Get-PointerValue -Node $Snapshot -Pointer $f.path | Where-Object { $null -ne $_ -and -not ($_ -is [array] -and $_.Count -eq 0) })
                if ($values.Count) { $has = $true; break }
            }
        }
        if ($has) { $supported += $d.label } else { $needs += $d.label }
    }
    [pscustomobject]@{ Total = @($Register.decisions).Count; Supported = $supported; Needs = $needs }
}

function Read-AssessInput {
    # Everything -Assess needs, read and checked before any package is: every pinned copy in assess/ and
    # contracts/ against its hash (the run uses the method, the register and the schemas), and the intake
    # against C19. A mistake here stops the run before it writes anything.
    param([string]$IntakeFile)
    Import-Module (Join-Path $PSScriptRoot 'lib/AvdAssess.psm1') -Force
    $pins = $null
    foreach ($dir in @('assess', 'contracts')) {
        $p = Get-Content -LiteralPath (Join-Path $PSScriptRoot "$dir/PINS.json") -Raw | ConvertFrom-Json
        if ("$($p.commit)" -notmatch '^[0-9a-f]{40}$') { throw "$dir/PINS.json has no full commit." }
        foreach ($f in $p.files.PSObject.Properties) {
            $sha = Get-Sha256Hex ([System.IO.File]::ReadAllBytes((Join-Path $PSScriptRoot "$dir/$($f.Name)")))
            if ($sha -ne "$($f.Value)") { throw "$dir/$($f.Name) does not match its hash in $dir/PINS.json. Re-copy it from avd-assess at the pinned commit." }
        }
        if ($dir -eq 'assess') { $pins = $p }
    }
    $methodFile = Join-Path $PSScriptRoot 'assess/method.json'
    $mapFile = Join-Path $PSScriptRoot 'assess/map.json'
    $mapDoc = if (Test-Path -LiteralPath $mapFile -PathType Leaf) { Get-Content -LiteralPath $mapFile -Raw | ConvertFrom-Json } else { $null }
    $result = [ordered]@{
        Commit            = "$($pins.commit)"
        MethodSha256      = "$($pins.files.'method.json')"
        Method            = Get-Content -LiteralPath $methodFile -Raw | ConvertFrom-Json
        DesignConstraints = Get-Prop $mapDoc 'designConstraints' $null
        Register          = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'contracts/fact-register.json') -Raw | ConvertFrom-Json
        Intake            = $null
        IntakeSha256      = $null
    }
    if ($IntakeFile) {
        $intakeBytes = [System.IO.File]::ReadAllBytes($IntakeFile)
        $intakeText = [System.Text.Encoding]::UTF8.GetString($intakeBytes).TrimStart([char]0xFEFF)
        $result.Intake = $intakeText | ConvertFrom-Json
        $intakeSchema = "$(Get-Prop $result.Intake 'schema' '')"
        $schemaRel = switch ($intakeSchema) {
            'avd-intake/v1' { 'contracts/intake.schema.json' }
            'avd-intake/v2' { 'contracts/intake-v2.schema.json' }
            default { throw "The intake isn't avd-intake/v1 or avd-intake/v2 (got '$intakeSchema')." }
        }
        if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
            $errs = $null
            if (-not (Test-Json -Json $intakeText -SchemaFile (Join-Path $PSScriptRoot $schemaRel) -ErrorVariable errs -ErrorAction SilentlyContinue)) { throw "The intake isn't valid ${intakeSchema}: $errs" }
        } else {
            Write-FactsLog 'Windows PowerShell has no Test-Json: the intake is checked for its schema and estate only.' -Level WARN
        }
        $result.IntakeSha256 = Get-Sha256Hex $intakeBytes
    }
    return $result
}

function Write-Assessment {
    # Runs the pinned method over the snapshot just written (lib/AvdAssess.psm1) and writes the C21
    # report; refuses one the leak scan flags.
    param($AssessInput, [string]$SnapshotJson, [object]$Snapshot, [string]$Destination)
    $report = Get-AvdAssessment -Method $AssessInput.Method -MethodCommit $AssessInput.Commit -MethodSha256 $AssessInput.MethodSha256 -Register $AssessInput.Register `
        -Snapshot $Snapshot -SnapshotSha256 (Get-Sha256Hex ((New-Object System.Text.UTF8Encoding $false).GetBytes($SnapshotJson))) `
        -Intake $AssessInput.Intake -IntakeSha256 $AssessInput.IntakeSha256 -DesignConstraints $AssessInput.DesignConstraints `
        -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion $script:FactsVersion
    $leaks = @(Find-Leak -Node $report)
    if ($leaks.Count) { throw "Refusing to write the assessment: it looks like it holds tenant data ($(($leaks | Select-Object -First 5) -join '; '))." }
    [System.IO.File]::WriteAllText($Destination, ($report | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding $false))
    Write-FactsLog "Assessment: $Destination (avd-assess method v$($AssessInput.Method.version) at $($AssessInput.Commit.Substring(0, 7)))"
    return $report
}

# region Main

try {
    if ($IntakePath -and -not $Assess) { throw '-IntakePath goes with -Assess.' }
    $assessInput = $null
    if ($Assess) {
        $intakeFile = $null
        if ($IntakePath) {
            # Resolved against PowerShell's location, which .NET's file calls don't follow.
            if (-not (Test-Path -LiteralPath $IntakePath -PathType Leaf)) { throw "Intake file not found: $IntakePath" }
            $intakeFile = (Resolve-Path -LiteralPath $IntakePath).ProviderPath
        }
        $assessInput = Read-AssessInput -IntakeFile $intakeFile
    }
    $cafReqTags = $null
    if (@($CafBindingPath).Count -gt 0) {
        $govMod = Join-Path $PSScriptRoot 'lib/AvdGovernanceTags.psm1'
        if (-not (Test-Path -LiteralPath $govMod)) { throw 'Missing lib/AvdGovernanceTags.psm1 beside avd_current_state_facts.ps1.' }
        Import-Module $govMod -Force
        $cafReqTags = Get-AvdCafBindingRequiredTag -Path $CafBindingPath
    }
    $deployConfigSummary = $null
    if (-not [string]::IsNullOrWhiteSpace($DeployConfigPath)) {
        $threatRegPath = Join-Path $PSScriptRoot 'contracts/threat-register.json'
        $deployConfigSummary = Get-AvdDeployConfigWaiverSummary -ConfigPath $DeployConfigPath -ThreatRegisterPath $threatRegPath -EvaluationNowUtc $NowUtc
    }
    $keyRes = Resolve-AvdcsEstateKey -KeyPath $KeyPath -NewKey:$NewKey
    if ($keyRes.Source -eq 'created') {
        Write-FactsLog "Created a new estate key at $KeyPath. Keep it with the vault; never commit it." -Level WARN
    }
    $script:Key = $keyRes.Key

    $packages = Resolve-Package -Paths $PackagePath
    if ($packages.Count -eq 0) { throw 'No collector or validator package found.' }

    $tenants = @($packages | ForEach-Object { "$(Get-Prop $_.Manifest 'TenantId' '')".ToLowerInvariant() } | Where-Object { $_ } | Sort-Object -Unique)
    if ($tenants.Count -gt 1) { throw "The packages come from $($tenants.Count) tenants. Make one snapshot per tenant." }
    if ($tenants.Count -eq 0) { throw 'No package records a TenantId, so the estate has no pseudonym. Re-run the collector or validator.' }

    $clouds = @($packages | ForEach-Object {
            $mc = "$(Get-Prop $_.Manifest 'Cloud' (Get-Prop $_.Manifest 'cloud' (Get-PathValue $_.Manifest 'Inputs.Cloud' (Get-PathValue $_.Manifest 'Inputs.cloud' ''))))".Trim().ToLowerInvariant()
            if ($mc) { $mc }
        } | Where-Object { $_ } | Sort-Object -Unique)
    if ($clouds.Count -gt 1) { throw "The packages come from different cloud environments ($($clouds -join ', ')). Make one snapshot per cloud environment." }
    $snapshotCloud = if ($clouds.Count -eq 1 -and $clouds[0] -in @('commercial', 'usgov')) { $clouds[0] } else { 'commercial' }

    $script:KnownNames = New-Object 'System.Collections.Generic.HashSet[string]'
    Add-KnownName $tenants[0]
    if ($null -ne $deployConfigSummary) {
        foreach ($sVal in @($deployConfigSummary.SensitiveStrings)) {
            Add-KnownName $sVal
        }
    }

    # Latest collector run per subscription
    $latestSub = @{}
    $latestCollectorPkg = $null
    foreach ($p in @($packages | Where-Object Kind -eq 'collector')) {
        $latestCollectorPkg = $p
        Add-KnownName (Get-Prop $p.Manifest 'Identity')
        foreach ($sub in @(Get-Prop $p.Manifest 'SubscriptionDetails' @())) {
            Add-KnownName (Get-Prop $sub 'SubscriptionName')
            if ("$(Get-Prop $sub 'Status' '')" -ne 'Collected') { continue }
            $id = "$(Get-Prop $sub 'SubscriptionId' '')".ToLowerInvariant()
            if ($id) { $latestSub[$id] = [pscustomobject]@{ Package = $p; Subscription = $sub } }
        }
    }

    $managedDevices = $null
    if ($null -ne $latestCollectorPkg) {
        $mdFile = Join-Path $latestCollectorPkg.Directory 'intune/managedDevices.json'
        if (Test-Path -LiteralPath $mdFile) {
            $managedDevices = @(Read-JsonFile -Path $mdFile)
            foreach ($md in $managedDevices) {
                Add-KnownName (Get-Prop $md 'deviceName')
                Add-KnownName (Get-Prop $md 'id')
            }
        }
    }

    $subscriptions = @()
    $subDirs = @{}
    $targetsBySub = @{}
    $groupRoleAssignments = 0
    $govTotalResources = 0
    $govMissingResources = 0
    $azureLocalTotals = @{
        present                        = $false
        clusters                       = 0
        clustersRegistered23h2Plus     = 0
        customLocations                = 0
        vmInstances                    = 0
        connectedMachineAgentConnected = 0
    }
    $matchedDeploySub = $false
    foreach ($id in ($latestSub.Keys | Sort-Object)) {
        $p = $latestSub[$id].Package
        $subName = "$(Get-Prop $latestSub[$id].Subscription 'SubscriptionName' '')"
        # Same folder naming as the collector's Sanitize-FolderName
        $folder = Join-Path $p.Directory ($subName -replace '[^\w\-\.\s]', '_' -replace '\s+', '_')
        if (-not (Test-Path -LiteralPath $folder)) { Write-FactsLog "A subscription folder is missing from $($p.Name); skipped." -Level WARN; continue }
        $subDirs[$id] = $folder
        $facts = Get-SubscriptionFact -Directory $folder -SubscriptionId $id -CollectedUtc $p.GeneratedUtc -ManagedDevices $managedDevices -AzureLocalAccumulator $azureLocalTotals -SchemaPath $SchemaPath -SkipTagWaiverFallback:($null -ne $deployConfigSummary)
        if ($null -ne $deployConfigSummary -and $deployConfigSummary.TargetSubscriptionId -and ($id -ceq $deployConfigSummary.TargetSubscriptionId)) {
            $matchedDeploySub = $true
            $facts.counts['activeWaiverCount'] = [int]$deployConfigSummary.ActiveWaiverCount
            $facts.counts['expiredWaiverCount'] = [int]$deployConfigSummary.ExpiredWaiverCount
            $facts.counts['invalidWaiverCount'] = [int]$deployConfigSummary.InvalidWaiverCount
            if ($null -ne $deployConfigSummary.IsLab) {
                $facts.counts['isLabDeployment'] = $(if ($deployConfigSummary.IsLab) { 1 } else { 0 })
            }
        }
        if ($null -ne $cafReqTags) {
            $subTagCounts = Get-AvdSubscriptionDirectTagCount -SubscriptionDirectory $folder -RequiredTagKeys $cafReqTags.requiredTagKeys
            $govTotalResources += [int]$subTagCounts.total
            $govMissingResources += [int]$subTagCounts.missing
        }
        foreach ($ra in @(Read-Dataset -Directory $folder -Name 'role-assignments')) {
            if ("$(Get-Prop $ra 'RoleDefinitionName' '')" -eq 'Desktop Virtualization User' -and "$(Get-Prop $ra 'ObjectType' '')" -eq 'Group') { $groupRoleAssignments++ }
        }

        $targets = @{}
        foreach ($hp in @(Read-Dataset -Directory $folder -Name 'avd-host-pools')) { $targets["$(Get-Prop $hp 'Name' '')".ToLowerInvariant()] = Get-Pseudonym 'hp' (Get-Prop $hp 'Id' '') }
        foreach ($st in @(Read-Dataset -Directory $folder -Name 'storage-accounts')) { $targets["$(Get-Prop $st 'StorageAccountName' '')".ToLowerInvariant()] = Get-Pseudonym 'st' (Get-Prop $st 'Id' '') }
        $targetsBySub[$id] = $targets
        $subscriptions += $facts
    }
    if ($null -ne $deployConfigSummary -and -not $matchedDeploySub) {
        Write-FactsLog 'DeployConfig targetSubscriptionId did not match any collected subscription; waiver and isLab counts were not attached.' -Level WARN
    }

    # Latest validator run per subscription and mode
    $latestVal = @{}
    foreach ($p in @($packages | Where-Object Kind -eq 'validator')) {
        $latestVal["$(Get-Prop $p.Manifest 'SubscriptionId' '')|$(Get-Prop $p.Manifest 'Mode' '')".ToLowerInvariant()] = $p
    }
    $validations = @()
    foreach ($k in ($latestVal.Keys | Sort-Object)) {
        $subId = ($k -split '\|')[0]
        $targets = @{}
        if ($targetsBySub.ContainsKey($subId)) { $targets = $targetsBySub[$subId] }
        $validations += Get-ValidationFact -Package $latestVal[$k] -Targets $targets
    }

    # Check names are code literals with few exceptions; one that carries a collected name is redacted.
    foreach ($v in $validations) {
        foreach ($c in $v.checks) {
            $lower = $c.check.ToLowerInvariant()
            if ($lower -match '(?i)\b[a-z0-9-]+\.onmicrosoft\.(com|us)\b') {
                $c.check = 'redacted'; $script:RedactedValues++; continue
            }
            foreach ($name in $script:KnownNames) {
                if ($lower.Contains($name)) { $c.check = 'redacted'; $script:RedactedValues++; break }
            }
        }
    }

    $usedNames = @{}
    if ($null -ne $latestCollectorPkg) { $usedNames[$latestCollectorPkg.Name] = $true }
    foreach ($v in $latestSub.Values) { $usedNames[$v.Package.Name] = $true }
    foreach ($v in $latestVal.Values) { $usedNames[$v.Name] = $true }
    $sources = @($packages | Where-Object { $usedNames.ContainsKey($_.Name) } | ForEach-Object {
            [ordered]@{ kind = $_.Kind; generatedUtc = $_.GeneratedUtc; manifestSha256 = $_.ManifestSha256 }
        })

    $snapshot = [ordered]@{
        schema       = 'avd-current-state-facts/v1'
        estate       = Get-Pseudonym 'est' $tenants[0]
        cloud        = $snapshotCloud
        generatedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    }
    if ($null -ne $latestCollectorPkg -and $null -ne (Get-Prop $latestCollectorPkg.Manifest 'PlanesCollected')) {
        $rawPlanes = Get-Prop $latestCollectorPkg.Manifest 'PlanesCollected'
        $pc = [ordered]@{}
        $validStatuses = @('collected', 'partial', 'skipped', 'unconsented')
        $validReasons = @('not-selected', 'insufficient-scope', 'no-license', 'teams-ps-unavailable', 'bap-unavailable', 'not-applicable-intake', 'unsupported-in-cloud', 'azure-local-host')
        foreach ($pn in @('azure', 'entra', 'intune', 'm365', 'power-platform')) {
            $pObj = Get-Prop $rawPlanes $pn
            $st = "$(Get-Prop $pObj 'status' 'skipped')"
            if ($st -notin $validStatuses) { $st = 'skipped' }
            $entry = [ordered]@{ status = $st }
            $rsn = "$(Get-Prop $pObj 'reason' '')"
            if ($rsn -and $rsn -in $validReasons) { $entry.reason = $rsn }
            $pc[$pn] = $entry
        }
        $snapshot.planesCollected = $pc
    }
    $snapshot.producer = [ordered]@{ name = 'avd_current_state_facts.ps1'; version = $script:FactsVersion }
    $snapshot.sources = $sources
    $snapshot.subscriptions = $subscriptions
    if ($null -ne $latestCollectorPkg) {
        $totalEntraJoined = 0; $totalDomainJoined = 0
        foreach ($s in @($subscriptions)) {
            foreach ($hp in @(Get-Prop $s 'hostPools' @())) {
                $sh = Get-Prop $hp 'sessionHosts'
                if ($null -ne $sh) {
                    $totalEntraJoined += [int](Get-Prop $sh 'entraJoined' 0)
                    $totalDomainJoined += [int](Get-Prop $sh 'domainJoined' 0)
                }
            }
        }
        $entraFact = Get-EntraFact -PackageDir $latestCollectorPkg.Directory -GroupRoleAssignments $groupRoleAssignments -EmergencyAccessIds $EmergencyAccessIds -RequireCloudGroupSidTag:($totalEntraJoined -gt 0 -and $totalDomainJoined -eq 0)
        if ($null -ne $entraFact) { $snapshot.entra = $entraFact }
        $intuneFact = Get-IntuneFact -PackageDir $latestCollectorPkg.Directory
        if ($null -ne $intuneFact) { $snapshot.intune = $intuneFact }
        $m365Fact = Get-M365Fact -PackageDir $latestCollectorPkg.Directory
        if ($null -ne $m365Fact) { $snapshot.m365 = $m365Fact }
        $ppFact = Get-PowerPlatformFact -PackageDir $latestCollectorPkg.Directory
        if ($null -ne $ppFact) { $snapshot.powerPlatform = $ppFact }
        $insightsFact = Get-InsightsFact -PackageDir $latestCollectorPkg.Directory
        if ($null -ne $insightsFact) { $snapshot.insights = $insightsFact }
    }
    if ($azureLocalTotals.present) {
        $snapshot.azureLocal = [ordered]@{
            clusters                       = [int]$azureLocalTotals.clusters
            clustersRegistered23h2Plus     = [int]$azureLocalTotals.clustersRegistered23h2Plus
            customLocations                = [int]$azureLocalTotals.customLocations
            vmInstances                    = [int]$azureLocalTotals.vmInstances
            connectedMachineAgentConnected = [int]$azureLocalTotals.connectedMachineAgentConnected
        }
    }
    if ($null -ne $cafReqTags) {
        $snapshot.governance = Get-AvdGovernanceTagSummary -RequiredTagKeyCount $cafReqTags.requiredTagKeys.Count -TotalResources $govTotalResources -MissingResources $govMissingResources
    }
    $snapshot.validations = $validations
    $collectorDirForEdges = if ($null -ne $latestCollectorPkg) { $latestCollectorPkg.Directory } else { '' }
    $isolationEdges = Get-IsolationEdge -SubscriptionDirs $subDirs -CollectorPackageDir $collectorDirForEdges
    if ($isolationEdges.Count -gt 0) {
        $edgeLeaks = @(Find-Leak -Node $isolationEdges -Path '$.isolationEdges')
        if ($edgeLeaks.Count) {
            throw "Refusing isolationEdges: it looks like it holds tenant data ($(($edgeLeaks | Select-Object -First 5) -join '; '))."
        }
        $snapshot.isolationEdges = $isolationEdges
    }
    $snapshot.redactedValues = $script:RedactedValues

    if ($assessInput -and $assessInput.Intake -and "$(Get-Prop $assessInput.Intake 'estate' '')" -cne $snapshot.estate) {
        throw "The intake is for another estate than these packages ($($snapshot.estate)). Use the intake.json the Discover stage wrote for this estate."
    }

    $leaks = @(Find-Leak -Node $snapshot)
    if ($leaks.Count) {
        throw "Refusing to write the snapshot: it looks like it holds tenant data ($(($leaks | Select-Object -First 5) -join '; ')). Report this with the check or dataset name, never the value."
    }

    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $stamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd'T'HHmmss")
    $outFile = Join-Path (Resolve-Path -LiteralPath $OutputPath).Path "avd-current-state-facts-$stamp.json"
    $json = $snapshot | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($outFile, $json, (New-Object System.Text.UTF8Encoding $false))

    Write-FactsLog "Facts snapshot: $outFile"
    Write-FactsLog "  $($subscriptions.Count) subscription(s), $(@($subscriptions | ForEach-Object { $_.hostPools }).Count) host pool(s), $($validations.Count) validator run(s), $($script:RedactedValues) value(s) redacted."
    # What this snapshot can and can't decide, and what the rest needs.
    # With -Assess the method's readiness rows answer this instead (below), so the run gives one answer.
    $registerFile = Join-Path $PSScriptRoot 'contracts/fact-register.json'
    if (-not $Assess -and (Test-Path -LiteralPath $registerFile)) {
        $coverage = Get-ManifestCoverage -Snapshot ($json | ConvertFrom-Json) -Register (Get-Content -LiteralPath $registerFile -Raw | ConvertFrom-Json)
        $line = "Manifest coverage: $($coverage.Supported.Count) of $($coverage.Total) design decisions can come from this snapshot"
        if ($coverage.Supported.Count) { $line += " ($(($coverage.Supported | ForEach-Object { $_.ToLowerInvariant() }) -join ', '))" }
        Write-FactsLog "$line."
        if ($coverage.Needs.Count) {
            Write-FactsLog "  $(($coverage.Needs -join ', ')) need measured usage: a Stratusphere UX assessment over a 2-4 week window turns them into a deployment-ready manifest."
        }
    }
    $assessFile = $null
    $assessment = $null
    if ($Assess) {
        $assessFile = Join-Path (Split-Path -Parent $outFile) "avd-assessment-$stamp.json"
        $assessment = Write-Assessment -AssessInput $assessInput -SnapshotJson $json -Snapshot ($json | ConvertFrom-Json) -Destination $assessFile
        foreach ($p in $assessment.pillars) {
            $score = if ($null -eq $p.score) { 'no score' } else { 'score {0:0.00}' -f $p.score }
            Write-FactsLog ("  {0}: {1}, {2} of {3} checks assessed (coverage {4:0%})." -f $p.pillar, $score, $p.assessed, $p.checks, $p.coverage)
        }
        $byOutcome = @{}
        foreach ($r in $assessment.results) { $byOutcome[$r.outcome] = 1 + [int]$byOutcome[$r.outcome] }
        Write-FactsLog ("  Checks: {0} pass, {1} warn, {2} gap, {3} unknown." -f [int]$byOutcome['pass'], [int]$byOutcome['warn'], [int]$byOutcome['gap'], [int]$byOutcome['unknown'])
        $supported = @($assessment.decisions | Where-Object { $_.status -eq 'supported' })
        $line = "Assessment readiness: $($supported.Count) of $(@($assessment.decisions).Count) design decisions are supported"
        if ($supported.Count) { $line += " ($(($supported | ForEach-Object { $_.decision }) -join ', '))" }
        Write-FactsLog "$line."
        foreach ($status in @('needs-intake', 'missing-facts', 'needs-measurement')) {
            $rows = @($assessment.decisions | Where-Object { $_.status -eq $status })
            if ($rows.Count) { Write-FactsLog "  ${status}: $(($rows | ForEach-Object { $_.decision }) -join ', ')" }
        }
    }
    if ($StatusReport) {
        $reportMod = Join-Path $PSScriptRoot 'lib/AvdReport.psm1'
        if (-not (Test-Path -LiteralPath $reportMod)) {
            throw 'The status report needs lib/AvdReport.psm1 beside avd_current_state_facts.ps1.'
        }
        Import-Module $reportMod -Force
        $statusMd = ConvertTo-AvdcsStatusMarkdown -Snapshot ($json | ConvertFrom-Json) -Assessment $assessment
        $statusLeaks = @(Find-Leak -Node $statusMd)
        if ($statusLeaks.Count) {
            throw "Refusing to write the status report: it looks like it holds tenant data ($(($statusLeaks | Select-Object -First 5) -join '; '))."
        }
        $statusMdFile = Join-Path (Split-Path -Parent $outFile) "avd-status-$stamp.md"
        [System.IO.File]::WriteAllText($statusMdFile, (($statusMd -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))
        Write-FactsLog "Status report: $statusMdFile"
        $statusJsonObj = [ordered]@{
            schema       = 'avd-status-bundle/v1'
            estate       = $snapshot.estate
            generatedUtc = $snapshot.generatedUtc
            facts        = ($json | ConvertFrom-Json)
            assessment   = $assessment
        }
        $statusJsonText = ($statusJsonObj | ConvertTo-Json -Depth 14) + "`n"
        $statusJsonLeaks = @(Find-Leak -Node $statusJsonObj)
        if ($statusJsonLeaks.Count) {
            throw "Refusing to write the status JSON bundle: it looks like it holds tenant data ($(($statusJsonLeaks | Select-Object -First 5) -join '; '))."
        }
        $statusJsonFile = Join-Path (Split-Path -Parent $outFile) "avd-status-$stamp.json"
        [System.IO.File]::WriteAllText($statusJsonFile, $statusJsonText, (New-Object System.Text.UTF8Encoding $false))
        Write-FactsLog "Status JSON bundle: $statusJsonFile"
        $asset = Get-AvdcsReportAsset -Root $PSScriptRoot
        if ($null -ne $asset) {
            $statusHtml = ConvertTo-AvdcsReportHtml -Markdown $statusMd -Asset $asset -Kind 'Estate status'
            $statusHtmlFile = Join-Path (Split-Path -Parent $outFile) "avd-status-$stamp.html"
            [System.IO.File]::WriteAllText($statusHtmlFile, ($statusHtml + "`n"), (New-Object System.Text.UTF8Encoding $false))
            Write-FactsLog "Status dashboard HTML: $statusHtmlFile"
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($EstateIndexRoot)) {
        $ragMod = Join-Path $PSScriptRoot 'lib/AvdEstateRag.psm1'
        if (Test-Path -LiteralPath $ragMod) {
            Import-Module $ragMod -Force
            $ragContext = Get-AvdEstateRagContext -IndexRoot $EstateIndexRoot -Operation 'check_index'
            $narrativeFile = Write-AvdEstateNarrativeSidecar -OutputPath (Split-Path -Parent $outFile) -Stamp $stamp -Estate $snapshot.estate -Context $ragContext
            Write-FactsLog "Narrative sidecar ($($ragContext.state)): $narrativeFile"
        } else {
            Write-FactsLog 'Skipping narrative sidecar: lib/AvdEstateRag.psm1 not found (fail-open).' -Level WARN
        }
    }
    # The assessment portal's state line (docs/assessment-portal-spec.md, section 3): the estate pseudonym
    # the intake and the review are keyed by, and the snapshot's file name. No name or ID.
    $portalState = Join-Path $PSScriptRoot 'lib/AvdPortalState.psm1'
    if (Test-Path -LiteralPath $portalState) {
        Import-Module $portalState -Force
        $context = @{ estate = $snapshot.estate; snapshot = (Split-Path -Leaf $outFile) }
        if ($assessFile) { $context.assessment = Split-Path -Leaf $assessFile }
        Write-Host (Get-AvdcsStateLine -Stage 'facts' -Status 'done' -Context $context -Counts @{
                subscriptions = [int]$subscriptions.Count; hostPools = [int]@($subscriptions | ForEach-Object { $_.hostPools }).Count
                validations = [int]$validations.Count; redacted = [int]$script:RedactedValues })
    }
    Write-Output $outFile
} finally {
    foreach ($dir in $script:TempDirs) { if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue } }
}

# endregion
