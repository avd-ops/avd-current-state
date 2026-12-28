<#
    Shared deterministic HMAC-SHA256 pseudonymization and estate key management for avd-current-state.

    Personal project, not for production use. Provided as is, without warranty of any kind (MIT License,
    see LICENSE). Not affiliated with the author's employer or with Microsoft.

    Pure PowerShell + built-in .NET cryptography only: zero network calls, zero external modules,
    compatible with Windows PowerShell 5.1 and PowerShell 7+ (Windows, Linux, Azure Cloud Shell).
#>

Set-StrictMode -Version Latest

$script:PseudonymKinds = @(
    'est', 'mg', 'sub', 'rg', 'vnet', 'snet', 'nic', 'vm', 'vmss', 'pe',
    'peer', 'gw', 'conn', 'lgw', 'er', 'vwan', 'vhub', 'fw', 'lb', 'agw',
    'nsg', 'rt', 'pip', 'nat', 'bastion', 'dnsr', 'aks', 'hp', 'ag', 'ws',
    'sh', 'sp', 'st', 'anf', 'kv', 'la', 'res'
)

$script:PseudonymKindSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
foreach ($k in $script:PseudonymKinds) {
    [void]$script:PseudonymKindSet.Add($k)
}

$script:ReservedSubnetNames = @(
    'GatewaySubnet',
    'AzureFirewallSubnet',
    'AzureFirewallManagementSubnet',
    'AzureBastionSubnet',
    'RouteServerSubnet',
    'AzureNetAppFiles',
    'ApplicationGatewaySubnet'
)

function ConvertTo-AvdcsSafeLongPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    if ($PSVersionTable.PSEdition -ne 'Desktop') { return $Path }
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

function Test-AvdcsReparsePoint {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Assert-AvdcsNoReparseChain {
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if (Test-Path -LiteralPath $full) {
        if (Test-AvdcsReparsePoint -Path $full) {
            throw "Refusing to access reparse point or symlink: $full"
        }
    }
    $cur = $full
    for ($i = 0; $i -lt 32; $i++) {
        $parent = Split-Path -Parent $cur
        if (-not $parent -or $parent -eq $cur) { break }
        if ((Test-Path -LiteralPath $parent) -and (Test-AvdcsReparsePoint -Path $parent)) {
            throw "Refusing path traversing reparse point or symlink: $parent"
        }
        $cur = $parent
    }
}

function Set-AvdcsPrivateFilePermission {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '')]
    param([Parameter(Mandatory = $true)][string]$Path)
    try {
        if ($env:OS -eq 'Windows_NT') {
            $getAclCmd = Get-Command -Name 'Get-Acl' -ErrorAction Stop
            $setAclCmd = Get-Command -Name 'Set-Acl' -ErrorAction Stop
            $acl = & $getAclCmd -LiteralPath $Path
            $acl.SetAccessRuleProtection($true, $false)
            $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
            $rule = New-Object 'System.Security.AccessControl.FileSystemAccessRule' @(
                $userSid,
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $acl.SetAccessRule($rule)
            & $setAclCmd -LiteralPath $Path -AclObject $acl
        } else {
            if (Test-Path -LiteralPath '/bin/chmod' -PathType Leaf) {
                & '/bin/chmod' '600' $Path
            } else {
                & 'chmod' '600' $Path
            }
        }
    } catch {
        Write-Warning "Could not apply owner-only permissions to key file '$Path': $($_.Exception.Message)"
    }
}

function Get-AvdcsPseudonymKinds {
    <#
    .SYNOPSIS
        Returns the allowlisted pseudonym kind prefixes supported by Get-AvdcsPseudonym.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return [string[]]@($script:PseudonymKinds)
}

function Get-AvdcsReservedSubnetNames {
    <#
    .SYNOPSIS
        Returns Azure reserved subnet names preserved verbatim in redacted diagrams.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '')]
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    return [string[]]@($script:ReservedSubnetNames)
}

function Get-AvdcsPseudonym {
    <#
    .SYNOPSIS
        Computes a deterministic HMAC-SHA256 pseudonym "<kind>-<8hex>" matching C11 facts.json.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [AllowNull()][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory = $true)][AllowNull()][byte[]]$Key
    )
    if (-not $script:PseudonymKindSet.Contains($Kind)) {
        throw "Unknown pseudonym kind '$Kind'."
    }
    if ($null -eq $Key -or $Key.Length -lt 32) {
        throw 'Estate key must be at least 32 bytes.'
    }
    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }
    $hmac = New-Object System.Security.Cryptography.HMACSHA256 (, $Key)
    try {
        $bytes = $hmac.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("$Kind|$($Value.Trim().ToLowerInvariant())"))
    } finally {
        $hmac.Dispose()
    }
    return "$Kind-" + (-join ($bytes[0..3] | ForEach-Object { $_.ToString('x2') }))
}

function Resolve-AvdcsEstateKey {
    <#
    .SYNOPSIS
        Loads, creates, or ephemerally generates a 32-byte+ estate pseudonymization key.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [string]$KeyPath = '',
        [switch]$NewKey,
        [switch]$Ephemeral
    )
    $hasKeyPath = -not [string]::IsNullOrWhiteSpace($KeyPath)
    if ($Ephemeral) {
        if ($hasKeyPath -or $NewKey) {
            throw '-Ephemeral cannot be combined with -KeyPath or -NewKey.'
        }
        $bytes = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            $rng.GetBytes($bytes)
        } finally {
            $rng.Dispose()
        }
        return @{
            Key    = [byte[]]$bytes
            Source = 'ephemeral'
        }
    }

    if (-not $hasKeyPath) {
        throw 'Either -KeyPath or -Ephemeral must be specified.'
    }

    $fullPath = [System.IO.Path]::GetFullPath($KeyPath)
    Assert-AvdcsNoReparseChain -Path $fullPath

    if (-not (Test-Path -LiteralPath $fullPath)) {
        if (-not $NewKey) {
            throw "Key file not found: $KeyPath. Pass -NewKey to create one for a new estate."
        }
        $parentDir = Split-Path -Parent $fullPath
        if ($parentDir) {
            Assert-AvdcsNoReparseChain -Path $parentDir
            if (-not (Test-Path -LiteralPath $parentDir)) {
                [void][System.IO.Directory]::CreateDirectory((ConvertTo-AvdcsSafeLongPath -Path $parentDir))
            }
            Assert-AvdcsNoReparseChain -Path $parentDir
        }
        $bytes = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try {
            $rng.GetBytes($bytes)
        } finally {
            $rng.Dispose()
        }
        $b64 = [Convert]::ToBase64String($bytes)
        $enc = New-Object System.Text.UTF8Encoding($false)
        $payload = $enc.GetBytes($b64)
        $safePath = ConvertTo-AvdcsSafeLongPath -Path $fullPath
        $fs = [System.IO.File]::Open($safePath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $fs.Write($payload, 0, $payload.Length)
        } finally {
            $fs.Dispose()
        }
        Set-AvdcsPrivateFilePermission -Path $fullPath
        return @{
            Key    = [byte[]]$bytes
            Source = 'created'
        }
    }

    if ($NewKey) {
        throw "Key file already exists: $KeyPath. Refusing to overwrite existing estate key."
    }
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw "Key path is not a file: $KeyPath"
    }
    $safeExisting = ConvertTo-AvdcsSafeLongPath -Path $fullPath
    $fi = New-Object System.IO.FileInfo ($safeExisting)
    if ($fi.Length -eq 0 -or $fi.Length -gt 4096) {
        throw "Key file '$KeyPath' size ($($fi.Length) bytes) is outside allowed range (1..4096 bytes)."
    }
    $raw = ([System.IO.File]::ReadAllText($safeExisting, [System.Text.Encoding]::UTF8)).Trim()
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Key file '$KeyPath' is empty."
    }
    $keyBytes = [Convert]::FromBase64String($raw)
    if ($null -eq $keyBytes -or $keyBytes.Length -lt 32) {
        throw "The key in $KeyPath is shorter than 32 bytes."
    }
    return @{
        Key    = [byte[]]$keyBytes
        Source = 'file'
    }
}

Export-ModuleMember -Function `
    Get-AvdcsPseudonymKinds, `
    Get-AvdcsReservedSubnetNames, `
    Get-AvdcsPseudonym, `
    Resolve-AvdcsEstateKey
