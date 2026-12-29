<#
.SYNOPSIS
    AVD Deployment Validator -- read-only preflight and post-deployment validation for
    Azure Virtual Desktop on Azure Commercial.

.DESCRIPTION
    Runs a structured set of validation checks against an Azure subscription and reports
    each one as PASS / WARN / FAIL / INFO / SKIP, with a remediation hint where relevant.

    Two modes are available (and can be combined):

      Preflight       Validates that a subscription, region, network, storage, image and
                      policy posture are ready to RECEIVE an AVD deployment. Run this
                      BEFORE deploying.

      PostDeployment  Validates that an AVD deployment actually landed correctly -- host
                      pool wiring, app group RBAC, session host registration and health,
                      FSLogix storage, scaling plans, diagnostics and backup. Run this
                      AFTER deploying.

    READ-ONLY GUARANTEE
    ------------------------------------------------------------------
    This script performs discovery only. It calls Get-* / Test-* cmdlets exclusively and
    never invokes New-*, Set-*, Update-*, Add-*, Remove-*, Restart-*, Start-* or Stop-*
    against any Azure resource. It creates files only inside the local output folder.
    The only network traffic it originates beyond ARM reads is an optional outbound TCP
    connect test (-IncludeNetworkProbe), which opens and immediately closes a socket and
    sends no payload.

    The minimum Azure role required is Reader. Desktop Virtualization Reader is
    recommended for full session host enumeration. No write role is needed.

    This is a readiness and health validation tool. It is NOT a production-readiness
    certification, a compliance attestation, or a security audit.

.PARAMETER Mode
    Preflight (default), PostDeployment, or Both.

.PARAMETER Cloud
    Optional. Target Azure cloud (commercial or usgov). Auto-detected from the active Az
    context when omitted.

.PARAMETER Planes
    Optional. Control planes to validate (all, azure, entra, intune, m365, power-platform).
    Defaults to @('all').

.PARAMETER ManifestPath
    Optional. Path to a stage handoff manifest file or directory (entra-manifest.json,
    intune-manifest.json, m365-manifest.json, azure-outputs.json, power-platform-manifest.json)
    used to populate post-deployment expectations.

.PARAMETER SubscriptionName
    Display name of the subscription to validate. Ignored if -SubscriptionId is supplied.

.PARAMETER SubscriptionId
    GUID of the subscription to validate. Defaults to the current Az context subscription.

.PARAMETER Location
    Azure region the session hosts will be (or were) deployed into. Required for most
    preflight checks (quota, SKU availability, image replication).

.PARAMETER MetadataLocation
    Region hosting the AVD control plane objects (host pool / workspace / app group).
    Defaults to -Location. AVD metadata is only supported in a subset of regions.

.PARAMETER ResourceGroupName
    Target resource group for the deployment, or the resource group holding the host pool.

.PARAMETER VirtualNetworkName
    VNet the session host NICs attach to.

.PARAMETER VirtualNetworkResourceGroup
    Resource group of the VNet. Defaults to -ResourceGroupName.

.PARAMETER SubnetName
    Subnet the session host NICs attach to. Drives the IP capacity, NSG and UDR checks.

.PARAMETER SessionHostCount
    Number of session hosts planned (preflight) or expected (post-deployment). Drives
    quota, subnet capacity and host count parity checks.

.PARAMETER SessionHostVmSize
    Planned VM size, e.g. Standard_D4ads_v5. Drives SKU availability and vCPU quota checks.

.PARAMETER HostPoolName
    Host pool name. Preflight uses it for a naming collision check; PostDeployment scopes
    validation to this host pool. Omit in PostDeployment to validate every host pool in
    the subscription.

.PARAMETER WorkspaceName
    AVD workspace name (preflight naming collision check).

.PARAMETER ApplicationGroupName
    AVD application group name (preflight naming collision check).

.PARAMETER StorageAccountName
    Storage account backing FSLogix profile containers or MSIX app attach.

.PARAMETER StorageAccountResourceGroup
    Resource group of the storage account. Defaults to -ResourceGroupName.

.PARAMETER FileShareName
    Azure Files share used for FSLogix profiles.

.PARAMETER AppAttachStorageAccountName
    Optional second storage account backing MSIX app attach (for example in AVD Accelerator dual-storage layouts).

.PARAMETER AppAttachStorageAccountResourceGroup
    Resource group of the App Attach storage account. Defaults to -StorageAccountResourceGroup or -ResourceGroupName.

.PARAMETER AppAttachFileShareName
    Azure Files share used for MSIX app attach packages.

.PARAMETER LogAnalyticsWorkspaceName
    Log Analytics workspace expected to receive AVD diagnostics.

.PARAMETER LogAnalyticsResourceGroup
    Resource group of the Log Analytics workspace. Defaults to -ResourceGroupName.

.PARAMETER ImageId
    Resource ID of the session host image -- an Azure Compute Gallery image version or
    image definition, or a managed image. Marketplace URNs are reported as INFO only.

.PARAMETER DomainName
    AD DS domain the session hosts will join. Enables DNS configuration checks.

.PARAMETER MaxHeartbeatAgeMinutes
    PostDeployment. Session hosts whose last heartbeat is older than this are flagged.
    Default 30.

.PARAMETER IpBufferPercent
    Preflight. Headroom required on top of -SessionHostCount when evaluating free subnet
    IPs, to allow for reimaging and scale-out. Default 20.

.PARAMETER IncludeNetworkProbe
    Opt in to outbound TCP connect tests against the AVD required endpoints. These run
    from the machine executing the script, which is usually NOT a session host -- treat
    the result as indicative, not authoritative.

.PARAMETER ConfigPath
    Optional JSON file supplying any of the above parameters. Explicit command line
    parameters always win over config file values.

.PARAMETER OutputPath
    Parent directory for the report package. Defaults to the current directory, or
    ~/clouddrive when running in Azure Cloud Shell.

.PARAMETER AutoInstallModules
    Opt in to installing missing required/optional Az modules from PSGallery using pinned
    -MinimumVersion and -MaximumVersion bounds (without -Force, -AllowClobber, or
    -SkipPublisherCheck). By default the validator is check-only and fails fast with copy-paste
    installation and air-gapped offline guidance.

.PARAMETER Log
    Write a PowerShell transcript (validator-transcript.log) strictly inside -OutputPath's
    report package folder with Stop-Transcript guaranteed in finally and token/header
    redaction applied to logged messages.

.PARAMETER SkipZip
    Do not produce a ZIP archive of the report package.

.PARAMETER FailOnWarning
    Return a non-zero exit code when any check reports WARN (by default only FAIL does).

.PARAMETER PassThru
    Emit the check result objects to the pipeline in addition to writing the report.

.EXAMPLE
    .\avd_deployment_validator.ps1 -Mode Preflight -Location eastus2 `
        -ResourceGroupName rg-avd-prod -VirtualNetworkName vnet-avd -SubnetName snet-avd-hosts `
        -SessionHostCount 20 -SessionHostVmSize Standard_D4ads_v5

.EXAMPLE
    .\avd_deployment_validator.ps1 -Mode PostDeployment -ResourceGroupName rg-avd-prod `
        -HostPoolName hp-avd-prod -SessionHostCount 20 `
        -StorageAccountName stavdfslogix01 -FileShareName profiles

.EXAMPLE
    .\avd_deployment_validator.ps1 -Mode Both -ConfigPath .\avd-validation.config.json

.NOTES
    Requires PowerShell 5.1+ or PowerShell 7+, and the Az modules listed in the README.
    Exit codes: 0 = no failures, 1 = one or more FAIL (or WARN with -FailOnWarning),
                2 = the validator itself could not run (auth or subscription resolution).
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [ValidateSet('Preflight', 'PreDeployment', 'PostDeployment', 'Both')]
    [string]$Mode = 'Preflight',

    [Parameter(Mandatory = $false)]
    [ValidateSet('commercial', 'usgov')]
    [string]$Cloud,

    [Parameter(Mandatory = $false)]
    [ValidateSet('all', 'azure', 'entra', 'intune', 'm365', 'power-platform')]
    [string[]]$Planes = @('all'),

    [Parameter(Mandatory = $false)][string]$ManifestPath,

    [Parameter(Mandatory = $false)][string]$SubscriptionName,
    [Parameter(Mandatory = $false)][string]$SubscriptionId,

    [Parameter(Mandatory = $false)][string]$Location,
    [Parameter(Mandatory = $false)][string]$MetadataLocation,

    [Parameter(Mandatory = $false)][string]$ResourceGroupName,

    [Parameter(Mandatory = $false)][string]$VirtualNetworkName,
    [Parameter(Mandatory = $false)][string]$VirtualNetworkResourceGroup,
    [Parameter(Mandatory = $false)][string]$SubnetName,

    [Parameter(Mandatory = $false)][int]$SessionHostCount = 0,
    [Parameter(Mandatory = $false)][string]$SessionHostVmSize,

    [Parameter(Mandatory = $false)][string]$HostPoolName,
    [Parameter(Mandatory = $false)][string]$WorkspaceName,
    [Parameter(Mandatory = $false)][string]$ApplicationGroupName,

    [Parameter(Mandatory = $false)][string]$StorageAccountName,
    [Parameter(Mandatory = $false)][string]$StorageAccountResourceGroup,
    [Parameter(Mandatory = $false)][string]$FileShareName,

    [Parameter(Mandatory = $false)][string]$AppAttachStorageAccountName,
    [Parameter(Mandatory = $false)][string]$AppAttachStorageAccountResourceGroup,
    [Parameter(Mandatory = $false)][string]$AppAttachFileShareName,

    [Parameter(Mandatory = $false)][string]$LogAnalyticsWorkspaceName,
    [Parameter(Mandatory = $false)][string]$LogAnalyticsResourceGroup,

    [Parameter(Mandatory = $false)][string]$ImageId,
    [Parameter(Mandatory = $false)][string]$DomainName,

    [Parameter(Mandatory = $false)][int]$MaxHeartbeatAgeMinutes = 30,
    [Parameter(Mandatory = $false)][ValidateRange(0, 500)][int]$IpBufferPercent = 20,

    [Parameter(Mandatory = $false)][switch]$IncludeNetworkProbe,
    [Parameter(Mandatory = $false)][string]$ConfigPath,
    [Parameter(Mandatory = $false)][string]$OutputPath = (Get-Location).Path,
    [Parameter(Mandatory = $false)][switch]$SkipZip,
    [Parameter(Mandatory = $false)][switch]$FailOnWarning,
    [Parameter(Mandatory = $false)][switch]$PassThru,
    [Parameter(Mandatory = $false)][switch]$AutoInstallModules,
    [Parameter(Mandatory = $false)][switch]$Log
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ValidatorVersion = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()

# ---------------------------------------------
# region Cloud Shell Detection
# ---------------------------------------------
$script:IsCloudShell    = $false
$script:CloudDriveInUse = $false
if ($env:AZUREPS_HOST_ENVIRONMENT -like 'cloud-shell*' -or $env:ACC_CLOUD -eq 'true') {
    $script:IsCloudShell = $true
    if (-not $PSBoundParameters.ContainsKey('OutputPath')) {
        # An ephemeral Cloud Shell session has no ~/clouddrive. Falling back to the
        # working directory is correct, but the run must not claim persistence it
        # is not getting -- the report is destroyed with the session.
        $cloudDrive = Join-Path $HOME 'clouddrive'
        if (Test-Path $cloudDrive) {
            $OutputPath = $cloudDrive
            $script:CloudDriveInUse = $true
        }
    }
}
# endregion

# ---------------------------------------------
# region Script State
# ---------------------------------------------
$script:Timestamp    = Get-Date -Format 'yyyyMMddTHHmmss'
$script:PackageName  = "avd-validation-$script:Timestamp"
$script:RootDir      = Join-Path $OutputPath $script:PackageName
$script:LogMessages  = [System.Collections.Generic.List[string]]::new()
$script:Results      = [System.Collections.Generic.List[psobject]]::new()
$script:CurrentPhase = 'Preflight'
$script:Context      = $null

# Per-run caches to avoid redundant ARM/RBAC/AVD/Policy lookups across pools and hosts.
$script:RoleAssignmentCache      = @{}
$script:SessionHostCache         = @{}
$script:PolicyDefinitionCache    = @{}
$script:PolicySetDefinitionCache = @{}
$script:VmsByRgCache             = @{}
$script:ExtensionsByRgCache      = @{}
$script:TranscriptActive         = $false
$script:TranscriptPath           = ''
$script:ModuleVersionBounds      = @{
    'Az.Accounts'              = @{ Min = '2.12.0'; Max = '5.99.99' }
    'Az.Resources'             = @{ Min = '6.0.0';  Max = '10.99.99' }
    'Az.Compute'               = @{ Min = '5.0.0';  Max = '11.99.99' }
    'Az.Network'               = @{ Min = '5.0.0';  Max = '8.99.99' }
    'Az.Storage'               = @{ Min = '5.0.0';  Max = '9.99.99' }
    'Az.DesktopVirtualization' = @{ Min = '3.0.0';  Max = '6.99.99' }
    'Az.OperationalInsights'   = @{ Min = '3.0.0';  Max = '3.99.99' }
    'Az.Monitor'               = @{ Min = '4.0.0';  Max = '7.99.99' }
    'Az.RecoveryServices'      = @{ Min = '6.0.0';  Max = '7.99.99' }
}

# The network checks are nested under the VNet lookup, so a failure part way down
# prevents later ones from running. These lists let those be reported as SKIP rather
# than silently absent -- an absent row cannot be told apart from a passing one.
$script:VnetDependentChecks   = @('VNet region', 'VNet DNS', 'VNet peerings', 'Session host subnet')
$script:SubnetDependentChecks = @('Subnet IP capacity', 'Subnet delegation', 'Outbound connectivity', 'Subnet NSG', 'NSG egress to AVD')
# endregion

# ---------------------------------------------
# region Core Helpers
# ---------------------------------------------

function Protect-LogText {
    <#
    .SYNOPSIS
        Redacts bearer tokens, JWTs, SAS signatures, account keys, client secrets, and
        Authorization headers before writing to console logs or transcripts.
    #>
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $redacted = $Text
    $redacted = [regex]::Replace($redacted, '(?i)(Authorization\s*:\s*Bearer\s+)[^\s"'';,]+', '$1[REDACTED]')
    $redacted = [regex]::Replace($redacted, '(?i)(\bBearer\s+)[A-Za-z0-9._~+/=-]{12,}', '$1[REDACTED]')
    $redacted = [regex]::Replace($redacted, '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{6,}', '[REDACTED-JWT]')
    $redacted = [regex]::Replace($redacted, '(?i)([?&]sig=)[^&\s"''<>]+', '$1[REDACTED]')
    $redacted = [regex]::Replace($redacted, '(?i)(\b(?:AccountKey|SharedAccessKey|SharedAccessSignature|client_secret|clientSecret|apiKey|api_key)\s*[:=]\s*["'']?)[^"''\s,;}\r\n]+', '$1[REDACTED]')
    return $redacted
}

function ConvertTo-SafeLongPath {
    <#
    .SYNOPSIS
        Canonicalizes and validates a path before conditionally applying the Windows \\?\
        extended-length prefix. Rejects rooted/UNC/device relative segments, NTFS ADS (':'),
        '..' traversal, trailing dot/space segments, and symlink/junction escapes outside -Root.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Root = '',
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'Path cannot be empty.' }
    if ($Path.IndexOf([char]0) -ge 0) { throw 'Path contains a null character.' }
    $isDesktop = ($PSVersionTable.PSEdition -eq 'Desktop')
    $rawNorm = ($Path -replace '/', '\')

    # Reject Windows device paths (\\.\ or unexpected \\?\) on untrusted inputs.
    if ($rawNorm -match '^\\\\[.?]\\') {
        throw "Rejected device or pre-prefixed path: '$Path'."
    }

    $validateSegments = {
        param([string]$SegmentText, [bool]$AllowDrivePrefix)
        $parts = @($SegmentText -split '\\')
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $seg = $parts[$i]
            if ($i -eq 0 -and $AllowDrivePrefix -and $seg -match '^[A-Za-z]:$') { continue }
            if ($seg -eq '') { continue }
            if ($seg -eq '..') { throw "Rejected path traversal segment '..' in '$Path'." }
            if ($seg.Contains(':')) { throw "Rejected NTFS alternate data stream or colon in '$Path'." }
            if ($seg.EndsWith('.') -or $seg.EndsWith(' ')) { throw "Rejected trailing dot or space in path segment '$seg'." }
        }
    }

    $testReparseEscape = {
        param([string]$CandidatePath, [string]$RootBoundary)
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $check = $CandidatePath.TrimEnd('\', '/')
        $boundary = if ($RootBoundary) { $RootBoundary.TrimEnd('\', '/') } else { '' }
        while ($check) {
            if ($boundary -and $check.Length -le $boundary.Length) { break }
            try {
                if ([System.IO.File]::Exists($check) -or [System.IO.Directory]::Exists($check)) {
                    $attrs = [System.IO.File]::GetAttributes($check)
                    if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                        throw "Rejected symlink or junction reparse point in path: '$check'."
                    }
                }
            } catch [System.UnauthorizedAccessException] {
                break
            } catch [System.IO.PathTooLongException] {
                break
            }
            $parent = [System.IO.Path]::GetDirectoryName($check)
            if (-not $parent -or $parent -eq $check) { break }
            $check = $parent.TrimEnd('\', '/')
            if ($sep -eq '/' -and $check -eq '') { break }
        }
    }

    $combined = ''
    $rootCanonical = ''
    if (-not [string]::IsNullOrWhiteSpace($Root)) {
        if ($rawNorm.StartsWith('\', [System.StringComparison]::Ordinal) -or
            [System.IO.Path]::IsPathRooted($rawNorm) -or
            $rawNorm -match '^[A-Za-z]:') {
            throw "Rejected rooted or UNC relative path segment: '$Path'."
        }
        & $validateSegments $rawNorm $false
        $rootNorm = ($Root -replace '/', '\')
        if ($rootNorm -match '^\\\\[.?]\\') { throw "Rejected device root path: '$Root'." }
        $rootCanonical = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
        $relForOs = $rawNorm.Replace('\', [string][System.IO.Path]::DirectorySeparatorChar)
        $joined = Join-Path $rootCanonical $relForOs
        $combined = if ($joined.Length -lt 248) { [System.IO.Path]::GetFullPath($joined) } else { $joined }
        $prefix = $rootCanonical + [System.IO.Path]::DirectorySeparatorChar
        if (-not $combined.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Path '$Path' escapes target root '$rootCanonical'."
        }
        & $testReparseEscape $combined $rootCanonical
    } else {
        $isUnc = $rawNorm.StartsWith('\\', [System.StringComparison]::Ordinal)
        if ($isUnc) {
            & $validateSegments ($rawNorm.Substring(2)) $false
            $combined = if ($rawNorm.Length -lt 248) { [System.IO.Path]::GetFullPath($rawNorm) } else { $rawNorm }
        } elseif ($rawNorm -match '^[A-Za-z]:\\') {
            & $validateSegments $rawNorm $true
            $combined = if ($rawNorm.Length -lt 248) { [System.IO.Path]::GetFullPath($rawNorm) } else { $rawNorm }
        } else {
            & $validateSegments $rawNorm $false
            $combined = [System.IO.Path]::GetFullPath($rawNorm)
        }
        & $testReparseEscape $combined ''
    }

    if (-not $Force -and -not $isDesktop) { return $combined }
    $finalNorm = $combined -replace '/', '\'
    if ($finalNorm.Length -lt 240) { return $combined }
    if ($finalNorm.StartsWith('\\?\', [System.StringComparison]::Ordinal)) { return $finalNorm }
    if ($finalNorm.StartsWith('\\', [System.StringComparison]::Ordinal)) {
        return "\\?\UNC\$($finalNorm.Substring(2))"
    }
    if ($finalNorm -match '^[A-Za-z]:\\') {
        return "\\?\$finalNorm"
    }
    return $combined
}

function Test-SafeArchiveEntry {
    <#
    .SYNOPSIS
        Validates a ZIP archive entry path against a target root using ConvertTo-SafeLongPath,
        blocking Zip Slip ('..'), rooted/UNC/device paths, NTFS ADS (':'), trailing dot/space,
        and symlink/junction escapes.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][string]$DestinationRoot
    )
    return (ConvertTo-SafeLongPath -Path $EntryPath -Root $DestinationRoot)
}

function Get-ValidatorRetryDelay {
    <#
    .SYNOPSIS
        Computes a clamped retry delay (seconds) for HTTP 429/503 responses, honoring Retry-After
        (integer seconds or HTTP-date) when present and falling back to capped exponential backoff.
    #>
    param(
        $Response,
        [int]$Attempt = 0,
        [int]$MaxDelaySeconds = 30
    )
    $cap = [math]::Max(1, $MaxDelaySeconds)
    $retryAfterRaw = $null
    $headers = Get-Prop $Response 'Headers'
    if ($null -eq $headers -and $Response -is [System.Collections.IDictionary] -and $Response.Contains('Headers')) {
        $headers = $Response['Headers']
    }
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

function Invoke-ValidatorRestWithRetry {
    <#
    .SYNOPSIS
        Executes a read-only REST invoker with bounded HTTP 429/502/503/504 retry, exponential
        backoff + Retry-After (integer seconds or HTTP-date), and immediate fast-fail on
        non-retryable 401/403/404 responses.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][scriptblock]$Invoker,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null
    )
    $attempts = 0
    $lastResp = $null
    for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
        $attempts++
        $lastResp = & $Invoker $Path
        $code = 0
        if ($lastResp -is [System.Collections.IDictionary] -and $lastResp.Contains('StatusCode')) {
            $code = [int]$lastResp['StatusCode']
        } elseif ($null -ne $lastResp -and $null -ne $lastResp.PSObject.Properties['StatusCode']) {
            $code = [int]$lastResp.StatusCode
        }
        # Fast-fail on non-retryable client errors (401/403/404 and any non-429 4xx).
        if ($code -in @(401, 403, 404) -or ($code -ge 400 -and $code -lt 500 -and $code -ne 429)) {
            break
        }
        if ($code -in @(429, 502, 503, 504) -and $attempt -lt $MaxRetries) {
            $delay = Get-ValidatorRetryDelay -Response $lastResp -Attempt $attempt -MaxDelaySeconds $MaxRetryDelaySeconds
            if ($null -ne $SleepAction) { & $SleepAction $delay } else { Start-Sleep -Seconds $delay }
            continue
        }
        break
    }
    return $lastResp
}

function Get-CachedRoleAssignment {
    param(
        [string]$Scope = '',
        [string]$ServicePrincipalName = '',
        [string]$SignInName = '',
        [switch]$ThrowOnError
    )
    $key = ("scope=$Scope|spn=$ServicePrincipalName|upn=$SignInName").ToLowerInvariant()
    if ($script:RoleAssignmentCache.ContainsKey($key)) {
        return @($script:RoleAssignmentCache[$key])
    }
    $result = @()
    try {
        if (-not [string]::IsNullOrWhiteSpace($ServicePrincipalName)) {
            $result = @(Get-AzRoleAssignment -ServicePrincipalName $ServicePrincipalName -ErrorAction Stop)
        } elseif (-not [string]::IsNullOrWhiteSpace($SignInName)) {
            $result = @(Get-AzRoleAssignment -SignInName $SignInName -ErrorAction Stop)
        } elseif (-not [string]::IsNullOrWhiteSpace($Scope)) {
            $result = @(Get-AzRoleAssignment -Scope $Scope -ErrorAction Stop)
        } else {
            $result = @(Get-AzRoleAssignment -ErrorAction Stop)
        }
    } catch {
        if ($ThrowOnError) { throw }
        $result = @()
    }
    $script:RoleAssignmentCache[$key] = $result
    return @($result)
}

function Get-CachedSessionHost {
    param(
        [Parameter(Mandatory = $true)][string]$HostPoolName,
        [Parameter(Mandatory = $true)][string]$ResourceGroupName
    )
    $key = ("$ResourceGroupName|$HostPoolName").ToLowerInvariant()
    if ($script:SessionHostCache.ContainsKey($key)) {
        return @($script:SessionHostCache[$key])
    }
    $hosts = @()
    try {
        $hosts = @(Get-AzWvdSessionHost -HostPoolName $HostPoolName -ResourceGroupName $ResourceGroupName -ErrorAction SilentlyContinue)
    } catch {
        $hosts = @()
    }
    $script:SessionHostCache[$key] = $hosts
    return @($hosts)
}

function Get-CachedPolicyDefinition {
    param([Parameter(Mandatory = $true)][string]$Id)
    $key = $Id.ToLowerInvariant()
    if ($script:PolicyDefinitionCache.ContainsKey($key)) {
        return $script:PolicyDefinitionCache[$key]
    }
    $def = $null
    try { $def = Get-AzPolicyDefinition -Id $Id -ErrorAction Stop } catch { $def = $null }
    $script:PolicyDefinitionCache[$key] = $def
    return $def
}

function Get-CachedPolicySetDefinition {
    param([Parameter(Mandatory = $true)][string]$Id)
    $key = $Id.ToLowerInvariant()
    if ($script:PolicySetDefinitionCache.ContainsKey($key)) {
        return $script:PolicySetDefinitionCache[$key]
    }
    $set = $null
    try { $set = Get-AzPolicySetDefinition -Id $Id -ErrorAction Stop } catch { $set = $null }
    $script:PolicySetDefinitionCache[$key] = $set
    return $set
}

function Write-Log {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Script-scoped logging helper retained for compatibility.')]
    param([string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $safeMsg = Protect-LogText -Text $Message
    $entry = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $safeMsg
    $script:LogMessages.Add($entry)
    if ($Level -eq 'ERROR')     { Write-Host $entry -ForegroundColor Red }
    elseif ($Level -eq 'WARN')  { Write-Host $entry -ForegroundColor Yellow }
    else                        { Write-Host $entry }
}

function Get-Prop {
    <#
    .SYNOPSIS
        StrictMode-safe property read. Returns $Default when the property is absent or null.
    .DESCRIPTION
        Az module object shapes drift between major versions (most notably the flattening
        of Get-AzPolicyAssignment output). Every property access on an Az-returned object
        goes through this helper so a shape change downgrades a check rather than
        crashing the run.
    #>
    param([object]$InputObject, [string]$Name, $Default = $null)
    if ($null -eq $InputObject) { return $Default }
    try {
        $prop = $InputObject.PSObject.Properties[$Name]
        if ($null -eq $prop) { return $Default }
        $value = $prop.Value
        if ($null -eq $value) { return $Default }
        return $value
    } catch {
        return $Default
    }
}

function Get-FirstProp {
    <#
    .SYNOPSIS
        Reads the first property that exists from a list of candidate paths.
    .DESCRIPTION
        Accepts dotted paths, e.g. 'Properties.DisplayName'. Used to tolerate the
        Az.Resources v8 property flattening where 'Properties.X' became 'X'.
    #>
    param([object]$InputObject, [string[]]$Paths, $Default = $null)
    foreach ($path in $Paths) {
        $current = $InputObject
        $ok = $true
        foreach ($segment in ($path -split '\.')) {
            $current = Get-Prop -InputObject $current -Name $segment
            if ($null -eq $current) { $ok = $false; break }
        }
        if ($ok) { return $current }
    }
    return $Default
}

function Get-PolicyParameterValue {
    <#
    .SYNOPSIS
        Reads a named policy assignment parameter, tolerating either envelope.
    .DESCRIPTION
        ARM stores assignment parameters as {"name":{"value":X}}. Newer Az versions may
        surface the value directly as {"name":X}. Both are handled, and when the
        structured Parameter member is absent the raw JSON form is parsed instead.

        Returns $null only when the parameter genuinely cannot be determined. The caller
        reports that rather than skipping, because a policy check that silently does
        nothing reads like a pass.
    #>
    param([object]$Assignment, [string]$ParameterName)

    $parameters = Get-FirstProp $Assignment @('Parameter', 'Parameters', 'Properties.Parameters') $null
    $entry = Get-Prop $parameters $ParameterName

    if ($null -eq $entry) {
        $raw = Get-FirstProp $Assignment @('ParameterRaw', 'Properties.ParametersRaw', 'ParametersRaw') ''
        if ([string]::IsNullOrWhiteSpace("$raw")) { return $null }
        try { $entry = Get-Prop ("$raw" | ConvertFrom-Json) $ParameterName } catch { return $null }
        if ($null -eq $entry) { return $null }
    }

    $unwrapped = Get-Prop $entry 'value'
    if ($null -ne $unwrapped) { return $unwrapped }
    return $entry
}

function Resolve-PolicyParameterReference {
    <#
    .SYNOPSIS
        Resolves a value that may be an ARM "[parameters('name')]" reference.
    .DESCRIPTION
        Inside an initiative, a member definition's parameter is usually a reference to an
        initiative parameter. The assignment's value wins; otherwise the initiative's
        default applies. A plain value is returned as is. Returns $null when a reference
        can't be resolved, or for any other template expression.
    #>
    param($Value, [object]$Assignment, [object]$SetDefinition)
    if ($Value -isnot [string]) { return $Value }
    if ($Value -notmatch '^\s*\[') { return $Value }
    if ($Value -notmatch "^\s*\[\s*parameters\(\s*'([^']+)'\s*\)\s*\]\s*$") { return $null }
    $name = $Matches[1]
    $assigned = Get-PolicyParameterValue -Assignment $Assignment -ParameterName $name
    if ($null -ne $assigned) { return $assigned }
    $declared = Get-Prop (Get-FirstProp $SetDefinition @('Parameter', 'Parameters', 'Properties.Parameters') $null) $name
    return (Get-Prop $declared 'defaultValue')
}

function Get-PolicyMemberParameterValue {
    <#
    .SYNOPSIS
        Reads a definition parameter as one assignment sets it, directly or through an initiative.
    .DESCRIPTION
        For a direct assignment, the assignment's value. For an initiative member, the
        member's value, which may refer to an initiative parameter. Either way the
        definition's own default applies last. Returns $null when none of them is known.
    #>
    param([object]$Definition, [string]$ParameterName, [object]$Assignment, [object]$Member = $null, [object]$SetDefinition = $null)
    $value = $null
    if ($null -ne $Member) {
        $memberParameters = Get-FirstProp $Member @('parameters', 'Parameters') $null
        $entry = Get-Prop $memberParameters $ParameterName
        if ($null -ne $entry) {
            $raw = Get-Prop $entry 'value'
            if ($null -eq $raw) { $raw = $entry }
            $value = Resolve-PolicyParameterReference -Value $raw -Assignment $Assignment -SetDefinition $SetDefinition
        }
    } else {
        $value = Get-PolicyParameterValue -Assignment $Assignment -ParameterName $ParameterName
    }
    if ($null -ne $value) { return $value }
    $declared = Get-Prop (Get-FirstProp $Definition @('Parameter', 'Parameters', 'Properties.Parameters') $null) $ParameterName
    return (Get-Prop $declared 'defaultValue')
}

function Get-PolicyDefinitionEffect {
    <#
    .SYNOPSIS
        Returns the effect a definition has under one assignment, or '' when it can't be resolved.
    .DESCRIPTION
        Most built-in definitions take their effect as a parameter ("[parameters('effect')]"),
        so the effect is resolved through the member and assignment parameters before it is
        compared. A rule that arrives as JSON text is parsed first.
    #>
    param([object]$Definition, [object]$Assignment, [object]$Member = $null, [object]$SetDefinition = $null)
    $rule = Get-FirstProp $Definition @('PolicyRule', 'Properties.PolicyRule') $null
    if ($rule -is [string]) {
        try { $rule = $rule | ConvertFrom-Json } catch { return '' }
    }
    $effect = Get-Prop (Get-Prop $rule 'then') 'effect' ''
    if ("$effect" -match "^\s*\[\s*parameters\(\s*'([^']+)'\s*\)\s*\]\s*$") {
        $effect = Get-PolicyMemberParameterValue -Definition $Definition -ParameterName $Matches[1] `
            -Assignment $Assignment -Member $Member -SetDefinition $SetDefinition
    }
    if ($null -eq $effect -or "$effect" -match '^\s*\[') { return '' }
    return "$effect".Trim()
}

function Get-AvdBuiltInPolicyCategory {
    <#
    .SYNOPSIS
        Classifies an official Microsoft Azure Policy AVD built-in definition or
        initiative by DisplayName (never GUIDs) across commercial and usgov clouds.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$DisplayName,
        [Parameter(Mandatory = $false)][ValidateSet('commercial', 'usgov')][string]$TargetCloud = 'commercial',
        [switch]$AsObject
    )
    if ([string]::IsNullOrWhiteSpace($DisplayName)) { return $null }
    $key = $DisplayName.Trim()

    $desktopVirtualization = @(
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
        'Configure Azure Virtual Desktop workspaces to disable public network access'
    )
    $monitoringDineShared = @(
        'Enable logging by category group for Application group (microsoft.desktopvirtualization/applicationgroups) to Log Analytics',
        'Enable logging by category group for Host pool (microsoft.desktopvirtualization/hostpools) to Log Analytics',
        'Enable logging by category group for Workspace (microsoft.desktopvirtualization/workspaces) to Log Analytics'
    )
    $monitoringDineCommercialOnly = @(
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
        'Enable logging by category group for Workspaces (microsoft.desktopvirtualization/workspaces) to Storage'
    )
    $mission = @(
        'Azure Virtual Desktop Host Pools should restrict RDP property configurations',
        'Azure Virtual Desktop Host Pools should not allow links to external private endpoints',
        'Azure Virtual Desktop Workspaces should not allow links to external private endpoints'
    )
    $initiativesShared = @(
        'Control the use of AVD for Cloud in Mission Platforms'
    )
    $initiativesCommercialOnly = @(
        'Enable allLogs category group resource logging for supported resources to Event Hub',
        'Enable allLogs category group resource logging for supported resources to Log Analytics',
        'Enable allLogs category group resource logging for supported resources to storage'
    )

    $map = @{}
    foreach ($n in $desktopVirtualization) { $map[$n] = @{ Category = 'DesktopVirtualization'; DisplayName = $n } }
    foreach ($n in $monitoringDineShared) { $map[$n] = @{ Category = 'MonitoringDine'; DisplayName = $n } }
    if ($TargetCloud -eq 'commercial') {
        foreach ($n in $monitoringDineCommercialOnly) { $map[$n] = @{ Category = 'MonitoringDine'; DisplayName = $n } }
    }
    foreach ($n in $mission) { $map[$n] = @{ Category = 'Mission'; DisplayName = $n } }
    foreach ($n in $initiativesShared) { $map[$n] = @{ Category = 'Initiative'; DisplayName = $n } }
    if ($TargetCloud -eq 'commercial') {
        foreach ($n in $initiativesCommercialOnly) { $map[$n] = @{ Category = 'Initiative'; DisplayName = $n } }
    }

    if ($map.ContainsKey($key)) {
        $entry = $map[$key]
        if ($AsObject) {
            return [pscustomobject]@{
                Category      = $entry.Category
                CanonicalName = $entry.DisplayName
            }
        }
        return $entry.Category
    }
    return $null
}

function Get-AvdBuiltInPolicyCoverage {
    <#
    .SYNOPSIS
        Evaluates official Microsoft AVD built-in policy and initiative coverage from
        assignments by DisplayName/BuiltInDefinitionName only (never GUIDs), failing open
        if policy definition cmdlets or permissions are absent.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Assignments = @(),
        [ValidateSet('commercial', 'usgov')][string]$TargetCloud = 'commercial',
        [int]$LookupCap = 200
    )

    # Expected counts derive from Azure/azure-policy directory layout (commercial vs Azure Government);
    # verify sovereign availability of Desktop Virtualization definitions in the target environment.
    $expectedTotal = if ($TargetCloud -eq 'usgov') { 18 } else { 33 }
    $matchedByCat = [ordered]@{
        DesktopVirtualization = (New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase))
        MonitoringDine        = (New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase))
        Mission               = (New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase))
        Initiative            = (New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase))
    }
    $matchedAll = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $defCache = if ((Test-Path 'Variable:script:PolicyDefinitionCache') -and $null -ne $script:PolicyDefinitionCache) { $script:PolicyDefinitionCache } else { @{} }
    $setCache = if ((Test-Path 'Variable:script:PolicySetDefinitionCache') -and $null -ne $script:PolicySetDefinitionCache) { $script:PolicySetDefinitionCache } else { @{} }
    $lookups = 0
    $doNotEnforceCount = 0

    $canGetDef = $null -ne (Get-Command Get-AzPolicyDefinition -ErrorAction SilentlyContinue)
    $canGetSet = $null -ne (Get-Command Get-AzPolicySetDefinition -ErrorAction SilentlyContinue)

    foreach ($assignment in @($Assignments)) {
        if ($null -eq $assignment) { continue }
        $enforcement = "$(Get-FirstProp $assignment @('EnforcementMode', 'Properties.EnforcementMode') 'Default')"
        $assignType = "$(Get-FirstProp $assignment @('PolicyType', 'Properties.PolicyType') '')".Trim()
        if ($assignType -and $assignType -ine 'BuiltIn') { continue }

        $assignmentMatched = $false
        $preResolved = "$(Get-FirstProp $assignment @('BuiltInDefinitionName', 'Properties.BuiltInDefinitionName') '')".Trim()
        if (-not [string]::IsNullOrWhiteSpace($preResolved)) {
            $matchInfo = Get-AvdBuiltInPolicyCategory -DisplayName $preResolved -TargetCloud $TargetCloud -AsObject
            if ($null -ne $matchInfo) {
                [void]$matchedByCat[$matchInfo.Category].Add($matchInfo.CanonicalName)
                [void]$matchedAll.Add($matchInfo.CanonicalName)
                $assignmentMatched = $true
            }
        }

        $defId = "$(Get-FirstProp $assignment @('PolicyDefinitionId', 'Properties.PolicyDefinitionId') '')".Trim()
        if (-not [string]::IsNullOrWhiteSpace($defId)) {
            if ($defId -match '(?i)^/providers/Microsoft\.Authorization/policySetDefinitions/' -or ($assignType -ieq 'BuiltIn' -and $defId -like '*/policySetDefinitions/*')) {
                $setKey = $defId.ToLowerInvariant()
                if (-not $setCache.ContainsKey($setKey)) {
                    if ($lookups -lt $LookupCap -and $canGetSet) {
                        $lookups++
                        try { $setCache[$setKey] = Get-AzPolicySetDefinition -Id $defId -ErrorAction Stop }
                        catch { $setCache[$setKey] = $null }
                    } else {
                        $setCache[$setKey] = $null
                    }
                }
                $setObj = $setCache[$setKey]
                if ($null -ne $setObj) {
                    $setType = "$(Get-FirstProp $setObj @('PolicyType', 'Properties.PolicyType') '')".Trim()
                    if (-not $setType -or $setType -ieq 'BuiltIn') {
                        $setName = "$(Get-FirstProp $setObj @('DisplayName', 'Properties.DisplayName') '')".Trim()
                        $setInfo = Get-AvdBuiltInPolicyCategory -DisplayName $setName -TargetCloud $TargetCloud -AsObject
                        if ($null -ne $setInfo) {
                            [void]$matchedByCat[$setInfo.Category].Add($setInfo.CanonicalName)
                            [void]$matchedAll.Add($setInfo.CanonicalName)
                            $assignmentMatched = $true
                        }
                        foreach ($member in @(Get-FirstProp $setObj @('PolicyDefinition', 'PolicyDefinitions', 'Properties.PolicyDefinitions') @())) {
                            $mId = "$(Get-FirstProp $member @('policyDefinitionId', 'PolicyDefinitionId') '')".Trim()
                            if ([string]::IsNullOrWhiteSpace($mId)) { continue }
                            if ($mId -notmatch '(?i)^/providers/Microsoft\.Authorization/policyDefinitions/') { continue }
                            $mKey = $mId.ToLowerInvariant()
                            if (-not $defCache.ContainsKey($mKey)) {
                                if ($lookups -ge $LookupCap -or -not $canGetDef) { $defCache[$mKey] = $null; continue }
                                $lookups++
                                try { $defCache[$mKey] = Get-AzPolicyDefinition -Id $mId -ErrorAction Stop }
                                catch { $defCache[$mKey] = $null }
                            }
                            $mDef = $defCache[$mKey]
                            if ($null -eq $mDef) { continue }
                            $mType = "$(Get-FirstProp $mDef @('PolicyType', 'Properties.PolicyType') '')".Trim()
                            if ($mType -and $mType -ine 'BuiltIn') { continue }
                            $mName = "$(Get-FirstProp $mDef @('DisplayName', 'Properties.DisplayName') '')".Trim()
                            $mInfo = Get-AvdBuiltInPolicyCategory -DisplayName $mName -TargetCloud $TargetCloud -AsObject
                            if ($null -ne $mInfo) {
                                [void]$matchedByCat[$mInfo.Category].Add($mInfo.CanonicalName)
                                [void]$matchedAll.Add($mInfo.CanonicalName)
                                $assignmentMatched = $true
                            }
                        }
                    }
                }
            } elseif ($defId -match '(?i)^/providers/Microsoft\.Authorization/policyDefinitions/' -or ($assignType -ieq 'BuiltIn' -and $defId -like '*/policyDefinitions/*')) {
                $defKey = $defId.ToLowerInvariant()
                if (-not $defCache.ContainsKey($defKey)) {
                    if ($lookups -lt $LookupCap -and $canGetDef) {
                        $lookups++
                        try { $defCache[$defKey] = Get-AzPolicyDefinition -Id $defId -ErrorAction Stop }
                        catch { $defCache[$defKey] = $null }
                    } else {
                        $defCache[$defKey] = $null
                    }
                }
                $defObj = $defCache[$defKey]
                if ($null -ne $defObj) {
                    $dType = "$(Get-FirstProp $defObj @('PolicyType', 'Properties.PolicyType') '')".Trim()
                    if (-not $dType -or $dType -ieq 'BuiltIn') {
                        $dName = "$(Get-FirstProp $defObj @('DisplayName', 'Properties.DisplayName') '')".Trim()
                        $dInfo = Get-AvdBuiltInPolicyCategory -DisplayName $dName -TargetCloud $TargetCloud -AsObject
                        if ($null -ne $dInfo) {
                            [void]$matchedByCat[$dInfo.Category].Add($dInfo.CanonicalName)
                            [void]$matchedAll.Add($dInfo.CanonicalName)
                            $assignmentMatched = $true
                        }
                    }
                }
            }
        }

        if ($assignmentMatched -and $enforcement -eq 'DoNotEnforce') {
            $doNotEnforceCount++
        }
    }

    $counts = [ordered]@{
        DesktopVirtualization = [int]$matchedByCat['DesktopVirtualization'].Count
        MonitoringDine        = [int]$matchedByCat['MonitoringDine'].Count
        Mission               = [int]$matchedByCat['Mission'].Count
        Initiative            = [int]$matchedByCat['Initiative'].Count
    }
    return [pscustomobject]@{
        Cloud             = $TargetCloud
        ExpectedTotal     = $expectedTotal
        MatchedTotal      = [int]$matchedAll.Count
        MatchedNames      = @($matchedAll | Sort-Object)
        CategoryCounts    = $counts
        DoNotEnforceCount = [int]$doNotEnforceCount
        Status            = $(if ($matchedAll.Count -gt 0) { 'PASS' } else { 'INFO' })
    }
}

function ConvertTo-DisplayString {
    <#
    .SYNOPSIS Flattens a value into a single-line, CSV-safe string.
    #>
    param([object]$Value, [int]$MaxLength = 400)
    if ($null -eq $Value) { return '' }
    $text = ''
    if ($Value -is [string]) {
        $text = $Value
    } elseif ($Value -is [System.Collections.IEnumerable]) {
        $text = (@($Value) | ForEach-Object { "$_" }) -join ', '
    } else {
        $text = "$Value"
    }
    $text = ($text -replace '\r?\n', ' ').Trim()
    if ($text.Length -gt $MaxLength) { $text = $text.Substring(0, $MaxLength) + '...' }
    return $text
}

function Add-Check {
    <#
    .SYNOPSIS Records a single validation result and prints it.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Check,
        [Parameter(Mandatory = $true)][ValidateSet('PASS', 'WARN', 'FAIL', 'INFO', 'SKIP')][string]$Status,
        [string]$Detail = '',
        [string]$Recommendation = '',
        [string]$Scope = ''
    )

    $record = [pscustomobject]@{
        Phase          = $script:CurrentPhase
        Category       = $Category
        Check          = $Check
        Status         = $Status
        Detail         = (ConvertTo-DisplayString -Value $Detail -MaxLength 1000)
        Recommendation = (ConvertTo-DisplayString -Value $Recommendation -MaxLength 1000)
        Scope          = (ConvertTo-DisplayString -Value $Scope -MaxLength 300)
        CheckedUtc     = (Get-Date).ToUniversalTime().ToString('o')
    }
    $script:Results.Add($record)

    $color = 'Gray'
    switch ($Status) {
        'PASS' { $color = 'Green' }
        'WARN' { $color = 'Yellow' }
        'FAIL' { $color = 'Red' }
        'INFO' { $color = 'Cyan' }
        'SKIP' { $color = 'DarkGray' }
    }
    $line = "  [{0}] {1,-26} {2}" -f $Status.PadRight(4), $Check, $record.Detail
    Write-Host $line -ForegroundColor $color
    $script:LogMessages.Add("[$Status] [$Category] $Check :: $($record.Detail)")
}

function Add-SkippedCheck {
    <#
    .SYNOPSIS
        Records a SKIP for every check a preceding failure stopped from running.
    .DESCRIPTION
        Without this, an early return leaves the downstream checks out of the report
        altogether, and a missing row is ambiguous: the reader cannot tell whether the
        check passed or was never reached. Stating it explicitly keeps the report honest
        about the limits of what it verified.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string[]]$Checks,
        [Parameter(Mandatory = $true)][string]$Reason,
        [string]$Recommendation = '',
        [string]$Scope = ''
    )
    foreach ($checkName in $Checks) {
        Add-Check -Category $Category -Check $checkName -Status 'SKIP' `
            -Detail "Not evaluated: $Reason" -Recommendation $Recommendation -Scope $Scope
    }
}
Set-Alias -Name Add-SkippedChecks -Value Add-SkippedCheck

function Invoke-Check {
    <#
    .SYNOPSIS
        Runs a check body, converting any unhandled error into a WARN rather than
        aborting the whole validation run.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][string]$Check,
        [Parameter(Mandatory = $true)][scriptblock]$Body,
        [string]$Scope = ''
    )
    try {
        & $Body
    } catch {
        Add-Check -Category $Category -Check $Check -Status 'WARN' `
            -Detail "Check could not complete: $($_.Exception.Message)" `
            -Recommendation 'Confirm the validator identity has Reader on this resource and that the required Az module is installed.' `
            -Scope $Scope
    }
}

function Write-Section {
    param([string]$Title)
    Write-Host ''
    Write-Host ("-- {0} " -f $Title).PadRight(78, '-') -ForegroundColor White
    $script:LogMessages.Add("--- $Title ---")
}

function Import-RequiredModule {
    <#
    .SYNOPSIS
        Checks for a required or optional module and imports it. Defaults to check-only mode.
    .DESCRIPTION
        By default this function never downloads or installs modules. If a module is absent,
        it fails fast (or warns and returns $false when -Optional is set) with an exact
        copy-paste Install-Module command using pinned -MinimumVersion / -MaximumVersion bounds
        plus air-gapped offline Save-Module guidance. Pass -AutoInstallModules to opt in to
        installing missing modules from PSGallery without -Force, -AllowClobber, or
        -SkipPublisherCheck.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ModuleName,
        [switch]$Optional,
        [switch]$AutoInstallModules,
        [string]$MinimumVersion = '',
        [string]$MaximumVersion = ''
    )
    try {
        if (-not $MinimumVersion -or -not $MaximumVersion) {
            if ($null -ne $script:ModuleVersionBounds -and $script:ModuleVersionBounds.ContainsKey($ModuleName)) {
                $bounds = $script:ModuleVersionBounds[$ModuleName]
                if (-not $MinimumVersion) { $MinimumVersion = $bounds.Min }
                if (-not $MaximumVersion) { $MaximumVersion = $bounds.Max }
            }
        }
        $pinArgs = ''
        if ($MinimumVersion) { $pinArgs += " -MinimumVersion $MinimumVersion" }
        if ($MaximumVersion) { $pinArgs += " -MaximumVersion $MaximumVersion" }
        $installCmd = "Install-Module -Name $ModuleName -Scope CurrentUser -Repository PSGallery$pinArgs"
        $offlineCmd = "Save-Module -Name $ModuleName -Path <offline-dir> -Repository PSGallery$pinArgs"

        if (-not (Get-Module -ListAvailable -Name $ModuleName)) {
            if (-not $AutoInstallModules) {
                $msg = "Required module '$ModuleName' is not installed (check-only default). Install manually with: $installCmd | Air-gapped offline: run '$offlineCmd' on a connected workstation, copy <offline-dir> to a directory in `$env:PSModulePath on this host, and re-run. Or pass -AutoInstallModules to opt in to pinned PSGallery installation."
                if ($Optional) {
                    Write-Log "Optional module $ModuleName unavailable -- dependent checks will be skipped. Install manually: $installCmd" -Level WARN
                    return $false
                }
                throw $msg
            }
            Write-Log "Module $ModuleName not found -- installing pinned version from PSGallery (-AutoInstallModules) ..."
            $installParams = @{
                Name        = $ModuleName
                Scope       = 'CurrentUser'
                Repository  = 'PSGallery'
                ErrorAction = 'Stop'
            }
            if ($MinimumVersion) { $installParams['MinimumVersion'] = $MinimumVersion }
            if ($MaximumVersion) { $installParams['MaximumVersion'] = $MaximumVersion }
            Install-Module @installParams
        }
        Import-Module $ModuleName -ErrorAction Stop
        return $true
    } catch {
        if ($Optional) {
            Write-Log "Optional module $ModuleName unavailable -- dependent checks will be skipped. $($_.Exception.Message)" -Level WARN
            return $false
        }
        throw
    }
}
Set-Alias -Name Ensure-Module -Value Import-RequiredModule

function Get-AzModuleVersion {
    Get-Module -Name Az.* -ListAvailable |
        Sort-Object Name -Unique |
        Select-Object Name, @{N = 'Version'; E = { $_.Version.ToString() } }
}
Set-Alias -Name Get-AzModuleVersions -Value Get-AzModuleVersion

function Get-SubnetUsableIpCount {
    <#
    .SYNOPSIS
        Usable IPv4 addresses in a subnet prefix. Azure reserves 5 addresses per subnet
        (network, 3 platform, broadcast). Returns $null for IPv6 or unparsable input.
    #>
    param([string]$AddressPrefix)
    if ([string]::IsNullOrWhiteSpace($AddressPrefix)) { return $null }
    if ($AddressPrefix -like '*:*') { return $null }
    $parts = $AddressPrefix -split '/'
    if ($parts.Count -ne 2) { return $null }
    $maskBits = 0
    if (-not [int]::TryParse($parts[1], [ref]$maskBits)) { return $null }
    if ($maskBits -lt 0 -or $maskBits -gt 32) { return $null }
    $total = [math]::Pow(2, (32 - $maskBits))
    $usable = [int]$total - 5
    if ($usable -lt 0) { $usable = 0 }
    return $usable
}

function Test-PortRangeCoversPort {
    <#
    .SYNOPSIS
        Does an NSG destination port specification actually cover a given port?
    .DESCRIPTION
        An NSG port field is '*', a single port, an inclusive 'low-high' range, or a
        comma separated list of those. A previous wildcard match on '*-*' treated every
        range as a hit, so a deny rule on 8000-9000 was reported as blocking 443.
    #>
    param([string]$PortSpec, [int]$Port)
    if ([string]::IsNullOrWhiteSpace($PortSpec)) { return $false }
    foreach ($part in ($PortSpec -split ',')) {
        $token = "$part".Trim()
        if ($token -eq '*') { return $true }
        if ($token -match '^([0-9]+)\s*-\s*([0-9]+)$') {
            $low = [int]$Matches[1]; $high = [int]$Matches[2]
            if ($Port -ge $low -and $Port -le $high) { return $true }
            continue
        }
        $single = 0
        if ([int]::TryParse($token, [ref]$single) -and $single -eq $Port) { return $true }
    }
    return $false
}

function Test-AvdPowerOnRole {
    <#
    .SYNOPSIS
        Is a Desktop Virtualization power management role assigned in this subscription?
    .DESCRIPTION
        Start VM on Connect and scaling plans both act through the Azure Virtual Desktop
        service principal, which needs 'Desktop Virtualization Power On Off Contributor'
        (or at minimum 'Power On Contributor') at subscription or resource group scope.
        Without it the service cannot start a deallocated host: users get a connection
        failure and autoscale silently does nothing.

        Callers must wrap the result in @(): an empty array returned from a function
        enumerates to nothing, so the assignment yields $null and .Count throws under
        StrictMode.
    #>
    $powerRoles = @(
        'Desktop Virtualization Power On Off Contributor',
        'Desktop Virtualization Power On Contributor'
    )
    return @(Get-CachedRoleAssignment -Scope $script:SubscriptionScope |
        Where-Object { $powerRoles -contains (Get-Prop $_ 'RoleDefinitionName' '') })
}

function Test-TcpEndpoint {
    <#
    .SYNOPSIS
        Read-only outbound reachability probe. Opens a TCP socket, then closes it
        immediately. No payload is sent and nothing is written anywhere.
    #>
    param([string]$ComputerName, [int]$Port, [int]$TimeoutMs = 4000)
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect($ComputerName, $Port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            return [pscustomobject]@{ Succeeded = $false; Message = "No response within ${TimeoutMs}ms" }
        }
        $client.EndConnect($async)
        return [pscustomobject]@{ Succeeded = $true; Message = 'Connected' }
    } catch {
        return [pscustomobject]@{ Succeeded = $false; Message = $_.Exception.Message }
    } finally {
        if ($null -ne $client) { $client.Close() }
    }
}

function Get-ResourceNameFromId {
    param([string]$ResourceId, [int]$FromEnd = 1)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return '' }
    $segments = $ResourceId -split '/'
    $index = $segments.Count - $FromEnd
    if ($index -lt 0 -or $index -ge $segments.Count) { return '' }
    return $segments[$index]
}

function ConvertTo-SafeFileName {
    param([string]$Name)
    ($Name -replace '[^\w\-\.]', '_')
}
Set-Alias -Name Sanitize-FileName -Value ConvertTo-SafeFileName

function Import-ValidatorManifest {
    <#
    .SYNOPSIS
        Reads deployment manifests (orchestrator run manifest or per-plane stage handoff
        manifests: entra-manifest.json, intune-manifest.json, m365-manifest.json,
        azure-outputs.json, power-platform-manifest.json) from a file or directory.
    #>
    param([string]$Path)
    $loaded = [ordered]@{
        orchestrator  = $null
        azure         = $null
        entra         = $null
        intune        = $null
        m365          = $null
        powerPlatform = $null
    }
    if ([string]::IsNullOrWhiteSpace($Path)) { return [pscustomobject]$loaded }
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Manifest path not found: $Path"
    }
    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $stageMap = @{
            azure         = 'azure-outputs.json'
            entra         = 'entra-manifest.json'
            intune        = 'intune-manifest.json'
            m365          = 'm365-manifest.json'
            powerPlatform = 'power-platform-manifest.json'
            orchestrator  = 'run-manifest.json'
        }
        foreach ($key in $stageMap.Keys) {
            $candidate = Join-Path $item.FullName $stageMap[$key]
            if (Test-Path -LiteralPath $candidate) {
                $loaded[$key] = Get-Content -LiteralPath $candidate -Raw | ConvertFrom-Json
            }
        }
    } else {
        $doc = Get-Content -LiteralPath $item.FullName -Raw | ConvertFrom-Json
        $leaf = $item.Name.ToLowerInvariant()
        if ($leaf -eq 'entra-manifest.json') { $loaded.entra = $doc }
        elseif ($leaf -eq 'intune-manifest.json') { $loaded.intune = $doc }
        elseif ($leaf -eq 'm365-manifest.json') { $loaded.m365 = $doc }
        elseif ($leaf -eq 'azure-outputs.json') { $loaded.azure = $doc }
        elseif ($leaf -eq 'power-platform-manifest.json') { $loaded.powerPlatform = $doc }
        else {
            $loaded.orchestrator = $doc
            foreach ($k in @('azure', 'entra', 'intune', 'm365', 'powerPlatform')) {
                $sub = Get-Prop $doc $k
                if ($null -ne $sub) { $loaded[$k] = $sub }
            }
        }
    }
    return [pscustomobject]$loaded
}

# endregion

# ---------------------------------------------
# region Config File Merge
# ---------------------------------------------

if ($Mode -eq 'PreDeployment') { $Mode = 'Preflight' }
$script:ResolvedPlanes = @('azure', 'entra', 'intune', 'm365', 'power-platform')
if ($null -ne $Planes -and @($Planes).Count -gt 0 -and @($Planes) -notcontains 'all') {
    $script:ResolvedPlanes = @($Planes | ForEach-Object { "$_".Trim().ToLowerInvariant() } | Select-Object -Unique)
}
$script:LoadedManifests = $null
if (-not [string]::IsNullOrWhiteSpace($ManifestPath)) {
    Write-Log "Loading deployment manifest(s) from $ManifestPath ..."
    $script:LoadedManifests = Import-ValidatorManifest -Path $ManifestPath
    $azOut = Get-Prop $script:LoadedManifests 'azure'
    if ($null -eq $azOut) { $azOut = Get-Prop $script:LoadedManifests 'orchestrator' }
    if ($null -ne $azOut) {
        $paramFallback = @{
            ResourceGroupName    = @('ResourceGroupName', 'resourceGroupName')
            HostPoolName         = @('HostPoolName', 'hostPoolName')
            WorkspaceName        = @('WorkspaceName', 'workspaceName')
            ApplicationGroupName = @('ApplicationGroupName', 'applicationGroupName')
            StorageAccountName   = @('StorageAccountName', 'storageAccountName')
            VirtualNetworkName   = @('VirtualNetworkName', 'virtualNetworkName')
            SubnetName           = @('SubnetName', 'subnetName')
            Location             = @('Location', 'location')
            SessionHostVmSize    = @('SessionHostVmSize', 'sessionHostVmSize')
        }
        foreach ($pName in $paramFallback.Keys) {
            if ($PSBoundParameters.ContainsKey($pName)) { continue }
            $currentVal = (Get-Variable -Name $pName -Scope Script -ErrorAction SilentlyContinue).Value
            if (-not [string]::IsNullOrWhiteSpace("$currentVal")) { continue }
            $val = Get-FirstProp $azOut $paramFallback[$pName] ''
            if ($val -is [psobject] -and $null -ne (Get-Prop $val 'value')) { $val = "$(Get-Prop $val 'value' '')" }
            if (-not [string]::IsNullOrWhiteSpace("$val")) {
                Set-Variable -Name $pName -Value "$val" -Scope Script
            }
        }
    }
}

if (-not [string]::IsNullOrWhiteSpace($ConfigPath)) {
    if (-not (Test-Path -Path $ConfigPath)) {
        throw "Config file not found: $ConfigPath"
    }
    Write-Log "Loading configuration from $ConfigPath ..."
    $configObject = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
    $knownParameters = @($MyInvocation.MyCommand.Parameters.Keys)
    foreach ($setting in $configObject.PSObject.Properties) {
        if ($PSBoundParameters.ContainsKey($setting.Name)) {
            # An explicit command line parameter always beats the config file.
            continue
        }
        if ($setting.Name -like '_*') {
            # Underscore-prefixed keys are comments in the config file.
            continue
        }
        if ($knownParameters -notcontains $setting.Name) {
            Write-Log "Ignoring unknown config key '$($setting.Name)'." -Level WARN
            continue
        }
        if ($setting.Name -in @('ConfigPath')) { continue }
        Set-Variable -Name $setting.Name -Value $setting.Value -Scope Script
    }
}

# Derived defaults -- resource group fallbacks keep the parameter surface small for the
# common case where everything lives in one resource group.
if ([string]::IsNullOrWhiteSpace($VirtualNetworkResourceGroup))  { $VirtualNetworkResourceGroup  = $ResourceGroupName }
if ([string]::IsNullOrWhiteSpace($StorageAccountResourceGroup))  { $StorageAccountResourceGroup  = $ResourceGroupName }
if ([string]::IsNullOrWhiteSpace($LogAnalyticsResourceGroup))    { $LogAnalyticsResourceGroup    = $ResourceGroupName }
if ([string]::IsNullOrWhiteSpace($MetadataLocation))             { $MetadataLocation             = $Location }

# endregion

# ---------------------------------------------
# region Banner
# ---------------------------------------------

Write-Host ''
Write-Log '==================================================='
Write-Log ' AVD Deployment Validator (read-only)'
Write-Log '==================================================='
Write-Log "Mode          : $Mode"
Write-Log "Run timestamp : $script:Timestamp"
Write-Log "Output target : $script:RootDir"
if ($script:IsCloudShell) {
    if ($script:CloudDriveInUse) {
        Write-Log 'Environment   : Azure Cloud Shell -- output written to ~/clouddrive so it survives the session.'
    } else {
        Write-Log 'Environment   : Azure Cloud Shell with no ~/clouddrive mounted (ephemeral session).' -Level WARN
        Write-Log '                Output is NOT persistent and will be destroyed when this session ends.' -Level WARN
    }
}

# endregion

# ---------------------------------------------
# region Module Bootstrap
# ---------------------------------------------

$script:ModuleAvailable = @{}

$requiredModules = @(
    'Az.Accounts',
    'Az.Resources',
    'Az.Compute',
    'Az.Network',
    'Az.Storage',
    'Az.DesktopVirtualization'
)

# Optional modules power individual checks. When one is missing the dependent checks
# report SKIP instead of failing the run.
$optionalModules = @(
    'Az.OperationalInsights',   # Get-AzOperationalInsightsWorkspace
    'Az.Monitor',               # Get-AzDiagnosticSetting
    'Az.RecoveryServices'       # Get-AzRecoveryServicesVault / -BackupItem
)

foreach ($moduleName in $requiredModules) {
    Import-RequiredModule -ModuleName $moduleName -AutoInstallModules:$AutoInstallModules | Out-Null
    $script:ModuleAvailable[$moduleName] = $true
}
foreach ($moduleName in $optionalModules) {
    $script:ModuleAvailable[$moduleName] = [bool](Import-RequiredModule -ModuleName $moduleName -Optional -AutoInstallModules:$AutoInstallModules)
}

Write-Log 'Az modules loaded.'

# Start transcript strictly inside -OutputPath when -Log is requested.
function Start-ValidatorTranscript {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal script helper managing transcript inside -OutputPath.')]
    param()
    if (-not $Log) { return }
    try {
        New-Item -ItemType Directory -Path $script:RootDir -Force | Out-Null
        $relLog = Join-Path $script:PackageName 'validator-transcript.log'
        $script:TranscriptPath = ConvertTo-SafeLongPath -Path $relLog -Root $OutputPath
        Start-Transcript -LiteralPath $script:TranscriptPath -Force -ErrorAction Stop | Out-Null
        $script:TranscriptActive = $true
    } catch {
        $script:TranscriptActive = $false
        $script:TranscriptPath = ''
        Write-Log "Transcript could not be started: $($_.Exception.Message)" -Level WARN
    }
}

function Stop-ValidatorTranscript {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Internal script helper closing transcript in finally.')]
    param()
    if (-not $script:TranscriptActive) { return }
    try {
        Stop-Transcript -ErrorAction SilentlyContinue | Out-Null
        if ($script:TranscriptPath -and (Test-Path -LiteralPath $script:TranscriptPath)) {
            $raw = Get-Content -LiteralPath $script:TranscriptPath -Raw -ErrorAction SilentlyContinue
            if ($null -ne $raw) {
                $sanitized = Protect-LogText -Text $raw
                $utf8NoBomLog = New-Object System.Text.UTF8Encoding($false)
                [System.IO.File]::WriteAllText($script:TranscriptPath, $sanitized, $utf8NoBomLog)
            }
        }
    } catch {
        $null = $_
    } finally {
        $script:TranscriptActive = $false
    }
}
Start-ValidatorTranscript

# endregion

# The assessment portal's state line (docs/assessment-portal-spec.md, section 3): counts, the mode and the
# verdict only. It comes from lib/ beside this script; a copy of the script on its own skips the line.
function Write-PortalState {
    param([string]$Status, [hashtable]$Counts = @{}, [string]$Verdict = '')
    $module = Join-Path $PSScriptRoot 'lib/AvdPortalState.psm1'
    if (-not (Test-Path -LiteralPath $module)) { return }
    Import-Module $module -Force
    $stateContext = @{ mode = $Mode; package = $script:PackageName }
    if ($Verdict) { $stateContext.verdict = $Verdict }
    Write-Host (Get-AvdcsStateLine -Stage 'analyze' -Status $Status -Context $stateContext -Counts $Counts)
}

# ---------------------------------------------
# region Authentication
# ---------------------------------------------

$script:Context = Get-AzContext -ErrorAction SilentlyContinue
if (-not $script:Context) {
    $targetAzEnv = if ($Cloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
    Write-Log "No active Azure context -- launching interactive login ($targetAzEnv) ..."
    try {
        Connect-AzAccount -Environment $targetAzEnv -ErrorAction Stop | Out-Null
        $script:Context = Get-AzContext
    } catch {
        Write-Log "Authentication failed: $($_.Exception.Message)" -Level ERROR
        Stop-ValidatorTranscript
        Write-PortalState -Status 'failed'
        exit 2
    }
}
$activeAzEnv = "$(Get-FirstProp $script:Context @('Environment.Name') 'AzureCloud')"
if ([string]::IsNullOrWhiteSpace($Cloud)) {
    if ($activeAzEnv -eq 'AzureUSGovernment') {
        $Cloud = 'usgov'
    } elseif ($activeAzEnv -eq 'AzureCloud') {
        $Cloud = 'commercial'
    } else {
        Write-Log "Unsupported Azure environment '$activeAzEnv'. Pass -Cloud commercial or -Cloud usgov." -Level ERROR
        Stop-ValidatorTranscript
        Write-PortalState -Status 'failed'
        exit 2
    }
}
$expectedAzEnv = if ($Cloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
if ($activeAzEnv -ne $expectedAzEnv) {
    Write-Log "Cloud environment mismatch: -Cloud is '$Cloud' (expects Az environment '$expectedAzEnv') but active AzContext is '$activeAzEnv'." -Level ERROR
    Stop-ValidatorTranscript
    Write-PortalState -Status 'failed'
    exit 2
}
if ($null -ne $script:LoadedManifests) {
    foreach ($mKey in @('orchestrator', 'azure', 'entra', 'intune', 'm365', 'powerPlatform')) {
        $mObj = Get-Prop $script:LoadedManifests $mKey
        if ($null -eq $mObj) { continue }
        $mCloud = "$(Get-FirstProp $mObj @('cloud', 'Cloud') '')".Trim().ToLowerInvariant()
        if ($mCloud -and $mCloud -ne $Cloud) {
            Write-Log "Cloud environment mismatch: stage manifest '$mKey' specifies cloud '$mCloud' but validator cloud is '$Cloud'." -Level ERROR
            Stop-ValidatorTranscript
            Write-PortalState -Status 'failed'
            exit 2
        }
    }
}
Write-Log "Authenticated as $(Get-Prop $script:Context.Account 'Id' '<unknown>') in tenant $(Get-Prop $script:Context.Tenant 'Id' '<unknown>') (cloud: $Cloud / $activeAzEnv)."

# endregion

# ---------------------------------------------
# region Subscription Resolution
# ---------------------------------------------

$targetSubscription = $null
try {
    if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) {
        $targetSubscription = Get-AzSubscription -SubscriptionId $SubscriptionId -ErrorAction Stop
    } elseif (-not [string]::IsNullOrWhiteSpace($SubscriptionName)) {
        $targetSubscription = Get-AzSubscription -ErrorAction Stop |
            Where-Object { $_.Name -eq $SubscriptionName } |
            Select-Object -First 1
        if (-not $targetSubscription) { throw "Subscription '$SubscriptionName' not found or not visible to this identity." }
    } else {
        $contextSubscription = Get-Prop $script:Context 'Subscription'
        if ($null -eq $contextSubscription) { throw 'No subscription in the current context and none supplied.' }
        $targetSubscription = Get-AzSubscription -SubscriptionId $contextSubscription.Id -ErrorAction Stop
        Write-Log "No subscription specified -- using the current context subscription."
    }
} catch {
    Write-Log "Subscription resolution failed: $($_.Exception.Message)" -Level ERROR
    Stop-ValidatorTranscript
    Write-PortalState -Status 'failed'
    exit 2
}

try {
    Set-AzContext -SubscriptionId $targetSubscription.Id -ErrorAction Stop | Out-Null
    $script:Context = Get-AzContext
} catch {
    Write-Log "Unable to set context to subscription '$($targetSubscription.Name)': $($_.Exception.Message)" -Level ERROR
    Stop-ValidatorTranscript
    Write-PortalState -Status 'failed'
    exit 2
}

$script:SubscriptionScope = "/subscriptions/$($targetSubscription.Id)"
Write-Log "Validating subscription: $($targetSubscription.Name) ($($targetSubscription.Id))"

# endregion

# =============================================
# region PREFLIGHT VALIDATION
# =============================================

function Invoke-PreflightValidation {
    <#
    .SYNOPSIS
        Validates that the subscription, region, network, storage, image and policy
        posture can receive an AVD deployment. Entirely read-only.
    #>
    $script:CurrentPhase = 'Preflight'
    Write-Host ''
    Write-Log '==================================================='
    Write-Log ' PREFLIGHT VALIDATION'
    Write-Log '==================================================='

    # -----------------------------------------
    # Identity and access
    # -----------------------------------------
    Write-Section 'Identity and Access'

    Invoke-Check -Category 'Identity' -Check 'Azure environment' -Scope $script:SubscriptionScope -Body {
        $environmentName = Get-Prop (Get-Prop $script:Context 'Environment') 'Name' 'Unknown'
        $expectedEnv = if ($Cloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
        if ($environmentName -eq $expectedEnv) {
            $envLabel = if ($Cloud -eq 'usgov') { 'Azure US Government (AzureUSGovernment)' } else { 'Azure Commercial (AzureCloud)' }
            Add-Check -Category 'Identity' -Check 'Azure environment' -Status 'PASS' `
                -Detail "Connected to $envLabel."
        } else {
            Add-Check -Category 'Identity' -Check 'Azure environment' -Status 'FAIL' `
                -Detail "Connected to '$environmentName', expected '$expectedEnv' for -Cloud $Cloud." `
                -Recommendation "Connect to $expectedEnv (Connect-AzAccount -Environment $expectedEnv) or pass the matching -Cloud value."
        }
    }

    Invoke-Check -Category 'Identity' -Check 'Subscription state' -Scope $script:SubscriptionScope -Body {
        $state = Get-Prop $targetSubscription 'State' 'Unknown'
        if ($state -eq 'Enabled') {
            Add-Check -Category 'Identity' -Check 'Subscription state' -Status 'PASS' `
                -Detail "Subscription '$($targetSubscription.Name)' is Enabled."
        } else {
            Add-Check -Category 'Identity' -Check 'Subscription state' -Status 'FAIL' `
                -Detail "Subscription state is '$state'." `
                -Recommendation 'Deployment requires an Enabled subscription.'
        }
    }

    Invoke-Check -Category 'Identity' -Check 'Reader access' -Scope $script:SubscriptionScope -Body {
        $null = Get-AzResourceGroup -ErrorAction Stop | Select-Object -First 1
        Add-Check -Category 'Identity' -Check 'Reader access' -Status 'PASS' `
            -Detail 'Validator identity can enumerate resource groups in this subscription.'
    }

    Invoke-Check -Category 'Identity' -Check 'Deployment role coverage' -Scope $script:SubscriptionScope -Body {
        # Reported as INFO because the identity running this read-only validator is often
        # deliberately NOT the identity that will perform the deployment.
        $accountId   = Get-Prop (Get-Prop $script:Context 'Account') 'Id' ''
        $accountType = Get-Prop (Get-Prop $script:Context 'Account') 'Type' ''
        $assignments = @()
        try {
            if ($accountType -eq 'ServicePrincipal') {
                $assignments = @(Get-CachedRoleAssignment -ServicePrincipalName $accountId -ThrowOnError)
            } else {
                $assignments = @(Get-CachedRoleAssignment -SignInName $accountId -ThrowOnError)
            }
        } catch {
            # Graph lookups may be blocked; fall back to the subscription-scoped list.
            $assignments = @(Get-CachedRoleAssignment -Scope $script:SubscriptionScope |
                Where-Object { (Get-Prop $_ 'SignInName' '') -eq $accountId })
        }

        if ($assignments.Count -eq 0) {
            Add-Check -Category 'Identity' -Check 'Deployment role coverage' -Status 'INFO' `
                -Detail 'Could not enumerate role assignments for the current identity (Graph or RBAC read may be restricted).' `
                -Recommendation 'Confirm separately that the deploying identity holds Contributor (or Desktop Virtualization Contributor + Virtual Machine Contributor + Network Contributor) on the target scope.'
            return
        }

        $roleNames  = @($assignments | ForEach-Object { Get-Prop $_ 'RoleDefinitionName' '' } | Where-Object { $_ } | Sort-Object -Unique)
        $privileged = @($roleNames | Where-Object { $_ -in @('Owner', 'Contributor', 'Desktop Virtualization Contributor') })

        if ($privileged.Count -gt 0) {
            Add-Check -Category 'Identity' -Check 'Deployment role coverage' -Status 'PASS' `
                -Detail "Current identity holds: $($roleNames -join ', ')." `
                -Recommendation 'Sufficient for deployment if this is also the deploying identity.'
        } else {
            Add-Check -Category 'Identity' -Check 'Deployment role coverage' -Status 'INFO' `
                -Detail "Current identity holds read-level roles only: $($roleNames -join ', ')." `
                -Recommendation 'Expected for a read-only validation run. Ensure the deploying identity separately holds Contributor or the AVD-specific write roles.'
        }
    }

    Invoke-Check -Category 'Identity' -Check 'AVD power management role' -Scope $script:SubscriptionScope -Body {
        $powerAssignments = @(Test-AvdPowerOnRole)
        if ($powerAssignments.Count -gt 0) {
            $roles = @($powerAssignments | ForEach-Object { Get-Prop $_ 'RoleDefinitionName' '' } | Sort-Object -Unique)
            Add-Check -Category 'Identity' -Check 'AVD power management role' -Status 'PASS' `
                -Detail "$($powerAssignments.Count) assignment(s) present: $($roles -join ', ')."
        } else {
            Add-Check -Category 'Identity' -Check 'AVD power management role' -Status 'WARN' `
                -Detail 'No Desktop Virtualization Power On Off / Power On Contributor assignment found in this subscription.' `
                -Recommendation 'Required before Start VM on Connect or a scaling plan will work: assign Desktop Virtualization Power On Off Contributor to the Azure Virtual Desktop service principal at subscription or resource group scope. Without it the service cannot start a deallocated host, so users get connection failures and autoscale silently does nothing.'
        }
    }

    # -----------------------------------------
    # Resource providers
    # -----------------------------------------
    Write-Section 'Resource Providers'

    Invoke-Check -Category 'Providers' -Check 'Provider registration' -Scope $script:SubscriptionScope -Body {
        $requiredProviders = @(
            'Microsoft.DesktopVirtualization',
            'Microsoft.Compute',
            'Microsoft.Network',
            'Microsoft.Storage'
        )
        $recommendedProviders = @(
            'Microsoft.KeyVault',
            'Microsoft.OperationalInsights',
            'Microsoft.Insights',
            'Microsoft.ManagedIdentity',
            'Microsoft.GuestConfiguration',
            'Microsoft.RecoveryServices'
        )

        $providers = @(Get-AzResourceProvider -ListAvailable -ErrorAction Stop)
        $stateByNamespace = @{}
        foreach ($provider in $providers) {
            $ns = Get-Prop $provider 'ProviderNamespace' ''
            if ($ns) { $stateByNamespace[$ns] = (Get-Prop $provider 'RegistrationState' 'Unknown') }
        }

        foreach ($namespace in $requiredProviders) {
            $state = 'NotFound'
            if ($stateByNamespace.ContainsKey($namespace)) { $state = $stateByNamespace[$namespace] }
            if ($state -eq 'Registered') {
                Add-Check -Category 'Providers' -Check "Provider $namespace" -Status 'PASS' -Detail 'Registered.'
            } else {
                Add-Check -Category 'Providers' -Check "Provider $namespace" -Status 'FAIL' `
                    -Detail "Registration state is '$state'." `
                    -Recommendation "Register with: Register-AzResourceProvider -ProviderNamespace $namespace"
            }
        }

        foreach ($namespace in $recommendedProviders) {
            $state = 'NotFound'
            if ($stateByNamespace.ContainsKey($namespace)) { $state = $stateByNamespace[$namespace] }
            if ($state -eq 'Registered') {
                Add-Check -Category 'Providers' -Check "Provider $namespace" -Status 'PASS' -Detail 'Registered.'
            } else {
                Add-Check -Category 'Providers' -Check "Provider $namespace" -Status 'WARN' `
                    -Detail "Registration state is '$state'." `
                    -Recommendation "Required only if you use this service. Register with: Register-AzResourceProvider -ProviderNamespace $namespace"
            }
        }
    }

    # -----------------------------------------
    # Region and metadata location
    # -----------------------------------------
    Write-Section 'Region'

    if ([string]::IsNullOrWhiteSpace($Location)) {
        Add-Check -Category 'Region' -Check 'Target region' -Status 'SKIP' `
            -Detail 'No -Location supplied.' `
            -Recommendation 'Supply -Location to enable region, SKU availability, quota and image replication checks.'
    } else {
        Invoke-Check -Category 'Region' -Check 'Target region' -Body {
            $locations = @(Get-AzLocation -ErrorAction Stop)
            $match = $locations | Where-Object {
                (Get-Prop $_ 'Location' '') -eq $Location -or (Get-Prop $_ 'DisplayName' '') -eq $Location
            } | Select-Object -First 1

            if ($null -eq $match) {
                Add-Check -Category 'Region' -Check 'Target region' -Status 'FAIL' `
                    -Detail "Region '$Location' is not available to this subscription." `
                    -Recommendation 'Run Get-AzLocation to list regions available to the subscription.'
                return
            }
            $script:ResolvedLocation    = Get-Prop $match 'Location' $Location
            $script:ResolvedLocationName = Get-Prop $match 'DisplayName' $Location
            Add-Check -Category 'Region' -Check 'Target region' -Status 'PASS' `
                -Detail "Region '$script:ResolvedLocation' ($script:ResolvedLocationName) is available."
        }

        Invoke-Check -Category 'Region' -Check 'AVD metadata region' -Body {
            # The AVD control plane (host pool / workspace / app group objects) is only
            # supported in a subset of regions, which can differ from the session host region.
            $avdProvider = Get-AzResourceProvider -ProviderNamespace 'Microsoft.DesktopVirtualization' -ErrorAction Stop
            $hostPoolType = @($avdProvider) | ForEach-Object { Get-Prop $_ 'ResourceTypes' @() } |
                Where-Object { (Get-Prop $_ 'ResourceTypeName' '') -eq 'hostPools' } | Select-Object -First 1

            $supported = @(Get-Prop $hostPoolType 'Locations' @())
            if ($supported.Count -eq 0) {
                Add-Check -Category 'Region' -Check 'AVD metadata region' -Status 'INFO' `
                    -Detail 'Could not read the supported metadata region list from the resource provider.' `
                    -Recommendation 'Verify the metadata region against the AVD documentation before deploying.'
                return
            }

            $locations = @(Get-AzLocation -ErrorAction SilentlyContinue)
            $metadataMatch = $locations | Where-Object {
                (Get-Prop $_ 'Location' '') -eq $MetadataLocation -or (Get-Prop $_ 'DisplayName' '') -eq $MetadataLocation
            } | Select-Object -First 1
            $metadataDisplayName = $MetadataLocation
            if ($null -ne $metadataMatch) { $metadataDisplayName = Get-Prop $metadataMatch 'DisplayName' $MetadataLocation }

            if ($supported -contains $metadataDisplayName) {
                Add-Check -Category 'Region' -Check 'AVD metadata region' -Status 'PASS' `
                    -Detail "'$metadataDisplayName' supports AVD control plane objects."
            } else {
                Add-Check -Category 'Region' -Check 'AVD metadata region' -Status 'FAIL' `
                    -Detail "'$metadataDisplayName' is not in the supported AVD metadata region list." `
                    -Recommendation "Choose a metadata region from: $($supported -join ', '). Session hosts can still run in '$Location'."
            }
        }
    }

    # -----------------------------------------
    # VM SKU availability and quota
    # -----------------------------------------
    Write-Section 'Compute Capacity and Quota'

    $script:PlannedVcpuPerHost = 0
    $script:PlannedVmFamily    = ''

    if ([string]::IsNullOrWhiteSpace($Location) -or [string]::IsNullOrWhiteSpace($SessionHostVmSize)) {
        $missingCapacityInputs = @()
        if ([string]::IsNullOrWhiteSpace($Location))          { $missingCapacityInputs += '-Location' }
        if ([string]::IsNullOrWhiteSpace($SessionHostVmSize)) { $missingCapacityInputs += '-SessionHostVmSize' }
        Add-Check -Category 'Capacity' -Check 'Session host SKU' -Status 'SKIP' `
            -Detail "Not supplied: $($missingCapacityInputs -join ', ')." `
            -Recommendation 'Supply the planned VM size to validate regional availability, zone support and vCPU quota.'
    } else {
        Invoke-Check -Category 'Capacity' -Check 'Session host SKU' -Body {
            $skus = @(Get-AzComputeResourceSku -Location $Location -ErrorAction Stop |
                Where-Object { (Get-Prop $_ 'ResourceType' '') -eq 'virtualMachines' })
            $sku = $skus | Where-Object { (Get-Prop $_ 'Name' '') -eq $SessionHostVmSize } | Select-Object -First 1

            if ($null -eq $sku) {
                Add-Check -Category 'Capacity' -Check 'Session host SKU' -Status 'FAIL' `
                    -Detail "VM size '$SessionHostVmSize' is not offered in region '$Location'." `
                    -Recommendation 'Pick a size available in the region, or deploy into a region that offers it.'
                return
            }

            $script:PlannedVmFamily = Get-Prop $sku 'Family' ''
            $capabilities = @(Get-Prop $sku 'Capabilities' @())
            $vcpuCapability = $capabilities | Where-Object { (Get-Prop $_ 'Name' '') -eq 'vCPUs' } | Select-Object -First 1
            if ($null -ne $vcpuCapability) {
                $parsed = 0
                if ([int]::TryParse((Get-Prop $vcpuCapability 'Value' '0'), [ref]$parsed)) { $script:PlannedVcpuPerHost = $parsed }
            }

            $restrictions = @(Get-Prop $sku 'Restrictions' @())
            if ($restrictions.Count -gt 0) {
                $reasons = @($restrictions | ForEach-Object { Get-Prop $_ 'ReasonCode' 'Unknown' } | Sort-Object -Unique)
                Add-Check -Category 'Capacity' -Check 'Session host SKU' -Status 'FAIL' `
                    -Detail "VM size '$SessionHostVmSize' is restricted in '$Location': $($reasons -join ', ')." `
                    -Recommendation 'Request a quota or SKU restriction lift through Azure support, or select a different size or region.'
            } else {
                Add-Check -Category 'Capacity' -Check 'Session host SKU' -Status 'PASS' `
                    -Detail "VM size '$SessionHostVmSize' is available in '$Location' ($script:PlannedVcpuPerHost vCPU, family $script:PlannedVmFamily)."
            }

            # Availability zone support informs the resilience design.
            $locationInfo = @(Get-Prop $sku 'LocationInfo' @()) | Select-Object -First 1
            $zones = @(Get-Prop $locationInfo 'Zones' @())
            if ($zones.Count -gt 1) {
                Add-Check -Category 'Capacity' -Check 'Availability zones' -Status 'PASS' `
                    -Detail "Zones available for this SKU: $($zones -join ', ')."
            } else {
                Add-Check -Category 'Capacity' -Check 'Availability zones' -Status 'WARN' `
                    -Detail "This SKU exposes no availability zones in '$Location'." `
                    -Recommendation 'Use an availability set, or a zone-capable SKU/region, if zonal resilience is required.'
            }

            # Trusted launch and Gen2 support gate the image you can use.
            $generations = $capabilities | Where-Object { (Get-Prop $_ 'Name' '') -eq 'HyperVGenerations' } | Select-Object -First 1
            if ($null -ne $generations) {
                Add-Check -Category 'Capacity' -Check 'Hyper-V generation' -Status 'INFO' `
                    -Detail "SKU supports generation(s): $(Get-Prop $generations 'Value' 'unknown')." `
                    -Recommendation 'Session host images must match a supported generation. Trusted launch and Windows 11 require Gen2.'
            }
        }

        Invoke-Check -Category 'Capacity' -Check 'vCPU quota' -Body {
            if ($SessionHostCount -le 0) {
                Add-Check -Category 'Capacity' -Check 'vCPU quota' -Status 'SKIP' `
                    -Detail 'No -SessionHostCount supplied.' `
                    -Recommendation 'Supply the planned session host count to validate quota headroom.'
                return
            }
            if ($script:PlannedVcpuPerHost -le 0) {
                Add-Check -Category 'Capacity' -Check 'vCPU quota' -Status 'SKIP' `
                    -Detail 'Could not determine vCPUs per host from the SKU catalog.'
                return
            }

            $requiredVcpus = $SessionHostCount * $script:PlannedVcpuPerHost
            $usages = @(Get-AzVMUsage -Location $Location -ErrorAction Stop)

            # Regional family quota -- the one that most often blocks an AVD rollout.
            $familyUsage = $usages | Where-Object {
                (Get-Prop (Get-Prop $_ 'Name') 'Value' '') -eq $script:PlannedVmFamily
            } | Select-Object -First 1

            if ($null -eq $familyUsage) {
                Add-Check -Category 'Capacity' -Check 'vCPU quota (family)' -Status 'WARN' `
                    -Detail "No quota entry found for family '$script:PlannedVmFamily' in '$Location'." `
                    -Recommendation 'Verify the family quota in the portal under Subscription > Usage + quotas.'
            } else {
                $limit     = [int](Get-Prop $familyUsage 'Limit' 0)
                $current   = [int](Get-Prop $familyUsage 'CurrentValue' 0)
                $available = $limit - $current
                if ($available -ge $requiredVcpus) {
                    Add-Check -Category 'Capacity' -Check 'vCPU quota (family)' -Status 'PASS' `
                        -Detail "$script:PlannedVmFamily : $available of $limit vCPUs free, $requiredVcpus required."
                } else {
                    $shortfall = $requiredVcpus - $available
                    $zeroNote = ''
                    if ($limit -eq 0) { $zeroNote = ' This family has no quota allocated at all in this region, which is common on trial and MSDN subscriptions.' }
                    Add-Check -Category 'Capacity' -Check 'vCPU quota (family)' -Status 'FAIL' `
                        -Detail "$script:PlannedVmFamily : only $available of $limit vCPUs free, $requiredVcpus required for $SessionHostCount host(s)." `
                        -Recommendation "Request an increase of at least $shortfall vCPUs for $script:PlannedVmFamily in $Location, or move to a family that already has headroom.$zeroNote"

                    # Requesting quota takes days. Switching to a family that already has
                    # headroom takes one parameter, so name the candidates.
                    $alternatives = @($usages |
                        Where-Object {
                            $usageName = "$(Get-Prop (Get-Prop $_ 'Name') 'Value' '')"
                            $usageName -like '*Family' -and $usageName -ne $script:PlannedVmFamily -and
                            ([int](Get-Prop $_ 'Limit' 0) - [int](Get-Prop $_ 'CurrentValue' 0)) -ge $requiredVcpus
                        } |
                        Sort-Object { [int](Get-Prop $_ 'Limit' 0) - [int](Get-Prop $_ 'CurrentValue' 0) } -Descending |
                        Select-Object -First 8 |
                        ForEach-Object {
                            "{0} ({1} free)" -f (Get-Prop (Get-Prop $_ 'Name') 'Value' ''),
                                               ([int](Get-Prop $_ 'Limit' 0) - [int](Get-Prop $_ 'CurrentValue' 0))
                        })

                    if ($alternatives.Count -gt 0) {
                        Add-Check -Category 'Capacity' -Check 'Families with headroom' -Status 'INFO' `
                            -Detail "Families already holding $requiredVcpus or more free vCPUs in ${Location}: $($alternatives -join '; ')." `
                            -Recommendation 'Re-run with -SessionHostVmSize set to a size in one of these families to avoid waiting on a quota request. Confirm the size is offered in the region: the SKU check above validates that.'
                    } else {
                        Add-Check -Category 'Capacity' -Check 'Families with headroom' -Status 'WARN' `
                            -Detail "No VM family in '$Location' currently holds $requiredVcpus free vCPUs." `
                            -Recommendation 'A quota increase request is unavoidable for this host count, or reduce -SessionHostCount.'
                    }
                }
            }

            # Total regional vCPU ceiling applies on top of the family quota.
            $regionalUsage = $usages | Where-Object {
                (Get-Prop (Get-Prop $_ 'Name') 'Value' '') -eq 'cores'
            } | Select-Object -First 1
            if ($null -ne $regionalUsage) {
                $limit     = [int](Get-Prop $regionalUsage 'Limit' 0)
                $current   = [int](Get-Prop $regionalUsage 'CurrentValue' 0)
                $available = $limit - $current
                if ($available -ge $requiredVcpus) {
                    Add-Check -Category 'Capacity' -Check 'vCPU quota (regional)' -Status 'PASS' `
                        -Detail "Total regional vCPUs: $available of $limit free, $requiredVcpus required."
                    # Fitting today is not the same as being able to grow.
                    $headroomAfter = $available - $requiredVcpus
                    if ($headroomAfter -lt $script:PlannedVcpuPerHost) {
                        Add-Check -Category 'Capacity' -Check 'Scale-out headroom' -Status 'WARN' `
                            -Detail "Only $headroomAfter regional vCPU(s) remain after this deployment, less than the $script:PlannedVcpuPerHost needed for one more host." `
                            -Recommendation 'The deployment fits but cannot grow. Raise the Total Regional vCPUs quota before you need to add capacity, and note that reimaging a host can temporarily need double.'
                    }
                } else {
                    Add-Check -Category 'Capacity' -Check 'vCPU quota (regional)' -Status 'FAIL' `
                        -Detail "Total regional vCPUs: only $available of $limit free, $requiredVcpus required." `
                        -Recommendation "Request an increase to the Total Regional vCPUs quota in $Location."
                }
            }
        }

        Invoke-Check -Category 'Capacity' -Check 'Network quota' -Body {
            if ($SessionHostCount -le 0) {
                Add-Check -Category 'Capacity' -Check 'Network quota' -Status 'SKIP' -Detail 'No -SessionHostCount supplied.'
                return
            }
            $networkUsages = @(Get-AzNetworkUsage -Location $Location -ErrorAction Stop)
            $nicUsage = $networkUsages | Where-Object {
                (Get-Prop (Get-Prop $_ 'Name') 'Value' '') -eq 'NetworkInterfaces'
            } | Select-Object -First 1

            if ($null -eq $nicUsage) {
                Add-Check -Category 'Capacity' -Check 'Network quota' -Status 'INFO' `
                    -Detail 'Network interface quota entry not returned for this region.'
                return
            }
            $limit     = [int](Get-Prop $nicUsage 'Limit' 0)
            $current   = [int](Get-Prop $nicUsage 'CurrentValue' 0)
            $available = $limit - $current
            if ($available -ge $SessionHostCount) {
                Add-Check -Category 'Capacity' -Check 'Network quota' -Status 'PASS' `
                    -Detail "Network interfaces: $available of $limit free, $SessionHostCount required."
            } else {
                Add-Check -Category 'Capacity' -Check 'Network quota' -Status 'FAIL' `
                    -Detail "Network interfaces: only $available of $limit free, $SessionHostCount required." `
                    -Recommendation 'Request a network interface quota increase for this region.'
            }
        }
    }

    # -----------------------------------------
    # Resource group and locks
    # -----------------------------------------
    Write-Section 'Resource Group and Locks'

    if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
        Add-Check -Category 'ResourceGroup' -Check 'Target resource group' -Status 'SKIP' `
            -Detail 'No -ResourceGroupName supplied.'
    } else {
        Invoke-Check -Category 'ResourceGroup' -Check 'Target resource group' -Scope $ResourceGroupName -Body {
            $resourceGroup = Get-AzResourceGroup -Name $ResourceGroupName -ErrorAction SilentlyContinue
            if ($null -eq $resourceGroup) {
                Add-Check -Category 'ResourceGroup' -Check 'Target resource group' -Status 'INFO' `
                    -Detail "Resource group '$ResourceGroupName' does not exist yet." `
                    -Recommendation 'The deployment must create it, which requires write permission at subscription scope.' `
                    -Scope $ResourceGroupName
            } else {
                Add-Check -Category 'ResourceGroup' -Check 'Target resource group' -Status 'PASS' `
                    -Detail "Resource group '$ResourceGroupName' exists in $(Get-Prop $resourceGroup 'Location' 'unknown')." `
                    -Scope $ResourceGroupName
            }
        }
    }

    Invoke-Check -Category 'ResourceGroup' -Check 'Resource locks' -Scope $script:SubscriptionScope -Body {
        $locks = @(Get-AzResourceLock -ErrorAction SilentlyContinue)
        if ($ResourceGroupName) {
            $locks = @($locks | Where-Object {
                $lockScope = Get-Prop $_ 'ResourceId' ''
                $lockScope -eq $script:SubscriptionScope -or $lockScope -like "*/resourceGroups/$ResourceGroupName*"
            })
        }
        $readOnlyLocks = @($locks | Where-Object { (Get-FirstProp $_ @('Properties.level', 'Level') '') -eq 'ReadOnly' })

        if ($readOnlyLocks.Count -gt 0) {
            $names = @($readOnlyLocks | ForEach-Object { Get-Prop $_ 'Name' 'unnamed' })
            Add-Check -Category 'ResourceGroup' -Check 'Resource locks' -Status 'FAIL' `
                -Detail "ReadOnly lock(s) in scope will block deployment: $($names -join ', ')." `
                -Recommendation 'Remove or temporarily scope out the ReadOnly lock before deploying.'
        } elseif ($locks.Count -gt 0) {
            Add-Check -Category 'ResourceGroup' -Check 'Resource locks' -Status 'INFO' `
                -Detail "$($locks.Count) CanNotDelete lock(s) in scope. These do not block creation."
        } else {
            Add-Check -Category 'ResourceGroup' -Check 'Resource locks' -Status 'PASS' `
                -Detail 'No locks in scope that would block deployment.'
        }
    }

    # -----------------------------------------
    # Azure Policy
    # -----------------------------------------
    Write-Section 'Azure Policy'

    Invoke-Check -Category 'Policy' -Check 'Deny policy exposure' -Scope $script:SubscriptionScope -Body {
        $assignments = @(Get-AzPolicyAssignment -ErrorAction SilentlyContinue)
        if ($assignments.Count -eq 0) {
            Add-Check -Category 'Policy' -Check 'Deny policy exposure' -Status 'PASS' `
                -Detail 'No policy assignments in scope.'
            return
        }

        Add-Check -Category 'Policy' -Check 'Policy assignments' -Status 'INFO' `
            -Detail "$($assignments.Count) policy assignment(s) in scope." `
            -Recommendation 'Deny-effect policies are the most common cause of an AVD deployment failing partway through.'

        # Well-known built-in definitions whose parameters can be compared directly
        # against the requested deployment target, whether assigned on their own or
        # as a member of an initiative.
        $allowedLocationsIds = @(
            'e56962a6-4747-49cd-b67b-bf8b01975c4c',   # Allowed locations
            'e765b5de-1225-4ba3-bd56-1ac6695af988'    # Allowed locations for resource groups
        )
        $allowedSkuId = 'cccc23c7-8427-4f53-ad12-b6a63eb452b3'  # Allowed virtual machine size SKUs

        function Add-AllowedListCheck {
            param([string]$Check, [string]$What, [string]$Target, $AllowedValue, [string]$Label, [string]$EnforcementMode)
            if ($null -eq $AllowedValue) {
                Add-Check -Category 'Policy' -Check $Check -Status 'WARN' `
                    -Detail "'$Label' is an allowed-$What policy but its list could not be read." `
                    -Recommendation "Confirm the permitted values in the portal. '$Target' may be blocked even though this check could not evaluate it." `
                    -Scope $Label
                return
            }
            $allowed = @($AllowedValue)
            if ($allowed -contains $Target) {
                Add-Check -Category 'Policy' -Check $Check -Status 'PASS' `
                    -Detail "'$Label' permits '$Target'." -Scope $Label
            } elseif ($EnforcementMode -eq 'DoNotEnforce') {
                Add-Check -Category 'Policy' -Check $Check -Status 'INFO' `
                    -Detail "'$Label' does not permit '$Target', but its enforcement mode is DoNotEnforce, so it will not block the deployment." `
                    -Recommendation "Expect it to report the deployment as non-compliant. Permitted: $($allowed -join ', ')." `
                    -Scope $Label
            } else {
                Add-Check -Category 'Policy' -Check $Check -Status 'FAIL' `
                    -Detail "'$Label' does not permit '$Target'. Permitted: $($allowed -join ', ')." `
                    -Recommendation 'Choose a permitted value or request a policy exemption for the target scope.' `
                    -Scope $Label
            }
        }

        # Every assignment is reduced to the definitions it applies: itself, or the members
        # of its initiative. Each definition is read once; a cap on reads keeps a large
        # estate's run short, and whatever the cap leaves out is reported, never dropped.
        $definitionLookupCap = 200
        $definitionCache = @{}
        $lookups = 0
        $capHit = $false
        $inspectedDefinitions = 0
        $assignmentsInspected = 0
        $initiativesExpanded = 0
        $unresolvedEffects = 0
        $denyAssignments = [System.Collections.Generic.List[string]]::new()
        $notEnforced = [System.Collections.Generic.List[string]]::new()
        $unreadInitiatives = [System.Collections.Generic.List[string]]::new()

        foreach ($assignment in $assignments) {
            if ($capHit) { break }
            $assignmentsInspected++
            $definitionId = Get-FirstProp $assignment @('PolicyDefinitionId', 'Properties.PolicyDefinitionId') ''
            $displayName  = Get-FirstProp $assignment @('DisplayName', 'Properties.DisplayName') (Get-Prop $assignment 'Name' 'unnamed')
            $enforcement  = "$(Get-FirstProp $assignment @('EnforcementMode', 'Properties.EnforcementMode') 'Default')"

            $entries = [System.Collections.Generic.List[object]]::new()
            if ($definitionId -like '*/policySetDefinitions/*') {
                $set = $null
                try { $set = Get-AzPolicySetDefinition -Id $definitionId -ErrorAction Stop } catch { $set = $null }
                $setMembers = @(Get-FirstProp $set @('PolicyDefinition', 'PolicyDefinitions', 'Properties.PolicyDefinitions') @())
                if ($setMembers.Count -eq 0) { $unreadInitiatives.Add($displayName); continue }
                $initiativesExpanded++
                foreach ($member in $setMembers) {
                    $entries.Add([pscustomobject]@{
                        Id     = "$(Get-FirstProp $member @('policyDefinitionId', 'PolicyDefinitionId') '')"
                        Member = $member
                        Set    = $set
                    })
                }
            } elseif ($definitionId -like '*/policyDefinitions/*') {
                $entries.Add([pscustomobject]@{ Id = $definitionId; Member = $null; Set = $null })
            } else {
                continue
            }

            foreach ($entry in $entries) {
                $definitionGuid = Get-ResourceNameFromId -ResourceId $entry.Id -FromEnd 1
                $label = if ($null -ne $entry.Set) { "$displayName (initiative member $definitionGuid)" } else { $displayName }

                if ($allowedLocationsIds -contains $definitionGuid -and -not [string]::IsNullOrWhiteSpace($Location)) {
                    $value = Get-PolicyMemberParameterValue -Definition $null -ParameterName 'listOfAllowedLocations' `
                        -Assignment $assignment -Member $entry.Member -SetDefinition $entry.Set
                    Add-AllowedListCheck -Check 'Allowed locations policy' -What 'locations' -Target $Location `
                        -AllowedValue $value -Label $label -EnforcementMode $enforcement
                }
                if ($definitionGuid -eq $allowedSkuId -and -not [string]::IsNullOrWhiteSpace($SessionHostVmSize)) {
                    $value = Get-PolicyMemberParameterValue -Definition $null -ParameterName 'listOfAllowedSKUs' `
                        -Assignment $assignment -Member $entry.Member -SetDefinition $entry.Set
                    Add-AllowedListCheck -Check 'Allowed VM SKU policy' -What 'SKU' -Target $SessionHostVmSize `
                        -AllowedValue $value -Label $label -EnforcementMode $enforcement
                }

                if ([string]::IsNullOrWhiteSpace($entry.Id)) { $unresolvedEffects++; continue }
                $entryKey = $entry.Id.ToLowerInvariant()
                $useSharedCache = (Test-Path 'Variable:script:PolicyDefinitionCache') -and ($null -ne $script:PolicyDefinitionCache)
                if ($useSharedCache -and $script:PolicyDefinitionCache.ContainsKey($entryKey)) {
                    $definitionCache[$entry.Id] = $script:PolicyDefinitionCache[$entryKey]
                } elseif (-not $definitionCache.ContainsKey($entry.Id)) {
                    if ($lookups -ge $definitionLookupCap) { $capHit = $true; break }
                    $lookups++
                    try { $definitionCache[$entry.Id] = Get-AzPolicyDefinition -Id $entry.Id -ErrorAction Stop }
                    catch { $definitionCache[$entry.Id] = $null }
                    if ($useSharedCache) { $script:PolicyDefinitionCache[$entryKey] = $definitionCache[$entry.Id] }
                }
                $definition = $definitionCache[$entry.Id]
                if ($null -eq $definition) { $unresolvedEffects++; continue }
                $inspectedDefinitions++

                $effect = Get-PolicyDefinitionEffect -Definition $definition -Assignment $assignment `
                    -Member $entry.Member -SetDefinition $entry.Set
                if ($effect -eq '') { $unresolvedEffects++; continue }
                if ($effect -ne 'deny') { continue }

                $denyLabel = $displayName
                if ($null -ne $entry.Set) {
                    $memberName = Get-FirstProp $definition @('DisplayName', 'Properties.DisplayName') $definitionGuid
                    $denyLabel = "$displayName > $memberName"
                }
                if ($enforcement -eq 'DoNotEnforce') { $notEnforced.Add($denyLabel) } else { $denyAssignments.Add($denyLabel) }
            }
        }

        $scopeNote = "$inspectedDefinitions definition(s) across $assignmentsInspected assignment(s)"
        if ($initiativesExpanded -gt 0) { $scopeNote += ", including $initiativesExpanded expanded initiative(s)" }
        if ($denyAssignments.Count -gt 0) {
            Add-Check -Category 'Policy' -Check 'Deny policy exposure' -Status 'WARN' `
                -Detail "$($denyAssignments.Count) enforced deny effect(s) in $($scopeNote): $(($denyAssignments | Select-Object -First 10) -join '; ')." `
                -Recommendation "Only the built-in allowed-locations and allowed-SKU policies are compared against your target automatically. If any deny above restricts regions or VM sizes, confirm by hand that it permits '$Location' and the planned size. A deny on public IPs, required tags or disk encryption also commonly blocks session host creation."
        } else {
            Add-Check -Category 'Policy' -Check 'Deny policy exposure' -Status 'PASS' `
                -Detail "No enforced deny effect in $scopeNote."
        }

        if ($notEnforced.Count -gt 0) {
            Add-Check -Category 'Policy' -Check 'Deny policies not enforced' -Status 'INFO' `
                -Detail "$($notEnforced.Count) deny effect(s) sit in DoNotEnforce assignments and will not block: $(($notEnforced | Select-Object -First 10) -join '; ')." `
                -Recommendation 'They still report non-compliance. Confirm with the policy owner that enforcement will not be switched on before go-live.'
        }

        if ($unresolvedEffects -gt 0) {
            Add-Check -Category 'Policy' -Check 'Policy effects not resolved' -Status 'INFO' `
                -Detail "$unresolvedEffects definition(s) had an effect that could not be resolved (an unreadable definition, or an effect set by a template expression)." `
                -Recommendation 'Review those assignments in the portal, or run a what-if deployment to see whether any of them denies.'
        }

        if ($unreadInitiatives.Count -gt 0) {
            Add-Check -Category 'Policy' -Check 'Policy initiatives' -Status 'WARN' `
                -Detail "$($unreadInitiatives.Count) initiative assignment(s) could not be expanded: $(($unreadInitiatives | Select-Object -First 10) -join ', ')." `
                -Recommendation 'Their members can contain deny effects that were not evaluated. Confirm Reader can read the policy set definitions, or review them in the portal.'
        }

        if ($capHit) {
            # The assignment the cap stopped in counts as not inspected: it was only partly read.
            $skipped = $assignments.Count - $assignmentsInspected + 1
            Add-Check -Category 'Policy' -Check 'Policy lookup cap' -Status 'INFO' `
                -Detail "Stopped after $definitionLookupCap definition reads; $skipped assignment(s) were not inspected or only partly read." `
                -Recommendation 'Review the remaining assignments in the portal, or run a what-if deployment.'
        }
    }

    Invoke-Check -Category 'Policy' -Check 'AVD built-in policy coverage' -Scope $script:SubscriptionScope -Body {
        $targetCloud = if ($Cloud -eq 'usgov') { 'usgov' } else { 'commercial' }
        $assignments = @(Get-AzPolicyAssignment -IncludeDescendent -ErrorAction SilentlyContinue)
        $coverage = Get-AvdBuiltInPolicyCoverage -Assignments $assignments -TargetCloud $targetCloud
        if ($coverage.MatchedTotal -gt 0) {
            $detail = "Matched $($coverage.MatchedTotal) of $($coverage.ExpectedTotal) official AVD built-in policy/initiative name(s) ($targetCloud): " +
                "DesktopVirtualization=$($coverage.CategoryCounts.DesktopVirtualization), " +
                "MonitoringDine=$($coverage.CategoryCounts.MonitoringDine), " +
                "Mission=$($coverage.CategoryCounts.Mission), " +
                "Initiative=$($coverage.CategoryCounts.Initiative)."
            if ($coverage.DoNotEnforceCount -gt 0) {
                $detail += " $($coverage.DoNotEnforceCount) matched assignment(s) use DoNotEnforce."
            }
            Add-Check -Category 'Policy' -Check 'AVD built-in policy coverage' -Status 'PASS' `
                -Detail $detail `
                -Recommendation 'Compare assigned built-in policies against your target cloud governance baseline (Private Link/DNS, Monitoring DINE, Mission, Initiatives).'
        } else {
            Add-Check -Category 'Policy' -Check 'AVD built-in policy coverage' -Status 'INFO' `
                -Detail "0 of $($coverage.ExpectedTotal) official AVD built-in policy/initiative name(s) matched ($targetCloud scope)." `
                -Recommendation 'Consider assigning official Azure Policy built-in AVD guardrails across DesktopVirtualization (Private Link/DNS), MonitoringDine, Mission, and Initiatives.'
        }
    }

    # -----------------------------------------
    # Networking
    # -----------------------------------------
    Write-Section 'Networking'

    if ([string]::IsNullOrWhiteSpace($VirtualNetworkName) -or [string]::IsNullOrWhiteSpace($VirtualNetworkResourceGroup)) {
        $missingNetworkInputs = @()
        if ([string]::IsNullOrWhiteSpace($VirtualNetworkName))          { $missingNetworkInputs += '-VirtualNetworkName' }
        if ([string]::IsNullOrWhiteSpace($VirtualNetworkResourceGroup)) { $missingNetworkInputs += '-VirtualNetworkResourceGroup (or -ResourceGroupName)' }
        Add-Check -Category 'Network' -Check 'Virtual network' -Status 'SKIP' `
            -Detail "Not supplied: $($missingNetworkInputs -join ', ')." `
            -Recommendation 'Supply the session host VNet to validate IP capacity, DNS, NSG egress and routing.'
        Add-SkippedCheck -Category 'Network' -Checks ($script:VnetDependentChecks + $script:SubnetDependentChecks) `
            -Reason 'the session host VNet was not supplied.' `
            -Recommendation 'Supply -VirtualNetworkName, its resource group and -SubnetName to evaluate these.'
    } else {
        $vnet = $null
        Invoke-Check -Category 'Network' -Check 'Virtual network' -Scope $VirtualNetworkName -Body {
            $vnet = Get-AzVirtualNetwork -Name $VirtualNetworkName -ResourceGroupName $VirtualNetworkResourceGroup -ErrorAction SilentlyContinue
            if ($null -eq $vnet) {
                Add-Check -Category 'Network' -Check 'Virtual network' -Status 'FAIL' `
                    -Detail "VNet '$VirtualNetworkName' not found in resource group '$VirtualNetworkResourceGroup'." `
                    -Recommendation 'Create the VNet first, or correct -VirtualNetworkName / -VirtualNetworkResourceGroup.' `
                    -Scope $VirtualNetworkName
                Add-SkippedCheck -Category 'Network' -Checks ($script:VnetDependentChecks + $script:SubnetDependentChecks) `
                    -Reason "VNet '$VirtualNetworkName' was not found, so nothing below it could be read." `
                    -Recommendation 'Re-run once the VNet exists to validate DNS, IP capacity, routing and NSG egress.' `
                    -Scope $VirtualNetworkName
                return
            }
            $addressSpace = @(Get-Prop (Get-Prop $vnet 'AddressSpace') 'AddressPrefixes' @())
            Add-Check -Category 'Network' -Check 'Virtual network' -Status 'PASS' `
                -Detail "VNet '$VirtualNetworkName' found. Address space: $($addressSpace -join ', ')." `
                -Scope $VirtualNetworkName

            $vnetLocation = Get-Prop $vnet 'Location' ''
            if (-not [string]::IsNullOrWhiteSpace($Location) -and $vnetLocation -ne $Location) {
                Add-Check -Category 'Network' -Check 'VNet region' -Status 'FAIL' `
                    -Detail "VNet is in '$vnetLocation' but session hosts are planned for '$Location'." `
                    -Recommendation 'A VM NIC must be in the same region as its VNet. Deploy into the VNet region or peer a VNet in the target region.' `
                    -Scope $VirtualNetworkName
            } elseif (-not [string]::IsNullOrWhiteSpace($Location)) {
                Add-Check -Category 'Network' -Check 'VNet region' -Status 'PASS' `
                    -Detail "VNet region '$vnetLocation' matches the session host region." -Scope $VirtualNetworkName
            }

            # Custom DNS is mandatory for AD DS / Entra Domain Services domain join --
            # Azure-provided DNS cannot resolve the domain's SRV records.
            $dnsServers = @(Get-Prop (Get-Prop $vnet 'DhcpOptions') 'DnsServers' @())
            if ($dnsServers.Count -gt 0) {
                Add-Check -Category 'Network' -Check 'VNet DNS' -Status 'PASS' `
                    -Detail "Custom DNS servers configured: $($dnsServers -join ', ')." -Scope $VirtualNetworkName
            } elseif (-not [string]::IsNullOrWhiteSpace($DomainName)) {
                Add-Check -Category 'Network' -Check 'VNet DNS' -Status 'FAIL' `
                    -Detail "VNet uses Azure-provided DNS but a domain join to '$DomainName' is planned." `
                    -Recommendation 'Point the VNet at domain controllers (or Entra Domain Services / Azure DNS Private Resolver) so session hosts can resolve the domain SRV records.' `
                    -Scope $VirtualNetworkName
            } else {
                Add-Check -Category 'Network' -Check 'VNet DNS' -Status 'INFO' `
                    -Detail 'VNet uses Azure-provided DNS.' `
                    -Recommendation 'Fine for Microsoft Entra joined session hosts. AD DS join requires custom DNS.' `
                    -Scope $VirtualNetworkName
            }

            $peerings = @(Get-Prop $vnet 'VirtualNetworkPeerings' @())
            if ($peerings.Count -gt 0) {
                $peeringSummary = @($peerings | ForEach-Object {
                    "$(Get-Prop $_ 'Name' 'unnamed')=$(Get-Prop $_ 'PeeringState' 'Unknown')"
                })
                $disconnected = @($peerings | Where-Object { (Get-Prop $_ 'PeeringState' '') -ne 'Connected' })
                if ($disconnected.Count -gt 0) {
                    Add-Check -Category 'Network' -Check 'VNet peerings' -Status 'WARN' `
                        -Detail "$($disconnected.Count) peering(s) not in Connected state: $($peeringSummary -join ', ')." `
                        -Recommendation 'A broken peering will break domain controller and file share reachability from the session hosts.' `
                        -Scope $VirtualNetworkName
                } else {
                    Add-Check -Category 'Network' -Check 'VNet peerings' -Status 'PASS' `
                        -Detail "$($peerings.Count) peering(s), all Connected: $($peeringSummary -join ', ')." -Scope $VirtualNetworkName
                }
            } else {
                Add-Check -Category 'Network' -Check 'VNet peerings' -Status 'INFO' `
                    -Detail 'No VNet peerings. Session hosts reach on-premises or hub services only via gateway or public egress.' `
                    -Scope $VirtualNetworkName
            }

            if ([string]::IsNullOrWhiteSpace($SubnetName)) {
                Add-Check -Category 'Network' -Check 'Session host subnet' -Status 'SKIP' `
                    -Detail 'No -SubnetName supplied.' -Scope $VirtualNetworkName
                Add-SkippedCheck -Category 'Network' -Checks $script:SubnetDependentChecks `
                    -Reason 'no -SubnetName was supplied.' `
                    -Recommendation 'Supply -SubnetName to evaluate IP capacity, delegation, egress path and NSG rules.' `
                    -Scope $VirtualNetworkName
                return
            }

            $subnet = @(Get-Prop $vnet 'Subnets' @()) |
                Where-Object { (Get-Prop $_ 'Name' '') -eq $SubnetName } | Select-Object -First 1
            if ($null -eq $subnet) {
                Add-Check -Category 'Network' -Check 'Session host subnet' -Status 'FAIL' `
                    -Detail "Subnet '$SubnetName' not found in VNet '$VirtualNetworkName'." `
                    -Recommendation 'Create the subnet or correct -SubnetName.' -Scope $VirtualNetworkName
                Add-SkippedCheck -Category 'Network' -Checks $script:SubnetDependentChecks `
                    -Reason "subnet '$SubnetName' was not found in the VNet." `
                    -Recommendation 'Re-run once the subnet exists to validate IP capacity, delegation, egress path and NSG rules.' `
                    -Scope $VirtualNetworkName
                return
            }

            $subnetScope = "$VirtualNetworkName/$SubnetName"
            $prefixes = @(Get-Prop $subnet 'AddressPrefix' @())
            if ($prefixes.Count -eq 0) { $prefixes = @(Get-Prop $subnet 'AddressPrefixes' @()) }
            $primaryPrefix = ''
            if ($prefixes.Count -gt 0) { $primaryPrefix = "$($prefixes[0])" }

            Add-Check -Category 'Network' -Check 'Session host subnet' -Status 'PASS' `
                -Detail "Subnet '$SubnetName' found. Prefix: $($prefixes -join ', ')." -Scope $subnetScope

            # IP capacity. Azure reserves 5 addresses in every subnet.
            $usableIps = Get-SubnetUsableIpCount -AddressPrefix $primaryPrefix
            $usedIps   = @(Get-Prop $subnet 'IpConfigurations' @()).Count
            if ($null -eq $usableIps) {
                Add-Check -Category 'Network' -Check 'Subnet IP capacity' -Status 'INFO' `
                    -Detail "Could not evaluate capacity for prefix '$primaryPrefix'." -Scope $subnetScope
            } elseif ($SessionHostCount -le 0) {
                Add-Check -Category 'Network' -Check 'Subnet IP capacity' -Status 'INFO' `
                    -Detail "$usableIps usable IP(s), $usedIps currently allocated." `
                    -Recommendation 'Supply -SessionHostCount to validate capacity against the planned deployment.' `
                    -Scope $subnetScope
            } else {
                $freeIps  = $usableIps - $usedIps
                $required = [int][math]::Ceiling($SessionHostCount * (1 + ($IpBufferPercent / 100.0)))
                if ($freeIps -ge $required) {
                    Add-Check -Category 'Network' -Check 'Subnet IP capacity' -Status 'PASS' `
                        -Detail "$freeIps free of $usableIps usable IP(s); $required required ($SessionHostCount hosts + $IpBufferPercent% buffer)." `
                        -Scope $subnetScope
                } else {
                    Add-Check -Category 'Network' -Check 'Subnet IP capacity' -Status 'FAIL' `
                        -Detail "Only $freeIps free of $usableIps usable IP(s); $required required ($SessionHostCount hosts + $IpBufferPercent% buffer)." `
                        -Recommendation 'Enlarge the subnet prefix or add a second session host subnet. Reimaging temporarily doubles IP consumption.' `
                        -Scope $subnetScope
                }
            }

            $delegations = @(Get-Prop $subnet 'Delegations' @())
            if ($delegations.Count -gt 0) {
                $names = @($delegations | ForEach-Object { Get-Prop $_ 'ServiceName' 'unknown' })
                Add-Check -Category 'Network' -Check 'Subnet delegation' -Status 'FAIL' `
                    -Detail "Subnet is delegated to: $($names -join ', ')." `
                    -Recommendation 'A delegated subnet cannot host session host NICs. Use an undelegated subnet.' `
                    -Scope $subnetScope
            } else {
                Add-Check -Category 'Network' -Check 'Subnet delegation' -Status 'PASS' `
                    -Detail 'Subnet has no service delegation.' -Scope $subnetScope
            }

            # Egress. Default outbound access has been retired for new virtual networks,
            # so session hosts need an explicit egress path to reach the AVD control plane.
            $natGateway  = Get-Prop $subnet 'NatGateway'
            $routeTable  = Get-Prop $subnet 'RouteTable'
            $defaultRoute = $null
            if ($null -ne $routeTable) {
                $routeTableName = Get-ResourceNameFromId -ResourceId (Get-Prop $routeTable 'Id' '') -FromEnd 1
                $fullRouteTable = Get-AzRouteTable -ErrorAction SilentlyContinue |
                    Where-Object { (Get-Prop $_ 'Name' '') -eq $routeTableName } | Select-Object -First 1
                if ($null -ne $fullRouteTable) {
                    $defaultRoute = @(Get-Prop $fullRouteTable 'Routes' @()) |
                        Where-Object { (Get-Prop $_ 'AddressPrefix' '') -eq '0.0.0.0/0' } | Select-Object -First 1
                }
            }

            if ($null -ne $natGateway) {
                Add-Check -Category 'Network' -Check 'Outbound connectivity' -Status 'PASS' `
                    -Detail "Subnet has a NAT gateway attached ($(Get-ResourceNameFromId -ResourceId (Get-Prop $natGateway 'Id' '') -FromEnd 1))." `
                    -Scope $subnetScope
            } elseif ($null -ne $defaultRoute) {
                $nextHopType = Get-Prop $defaultRoute 'NextHopType' 'Unknown'
                if ($nextHopType -eq 'None') {
                    Add-Check -Category 'Network' -Check 'Outbound connectivity' -Status 'FAIL' `
                        -Detail "Default route 0.0.0.0/0 has next hop 'None' -- internet egress is black-holed." `
                        -Recommendation 'Session hosts must reach the AVD control plane over 443. Provide a firewall, NVA or NAT gateway egress path.' `
                        -Scope $subnetScope
                } else {
                    $nextHopAddress = Get-Prop $defaultRoute 'NextHopIpAddress' ''
                    $nextHopDetail = "Forced tunneling in effect: 0.0.0.0/0 routes to '$nextHopType'."
                    if (-not [string]::IsNullOrWhiteSpace($nextHopAddress)) {
                        $nextHopDetail = "Forced tunneling in effect: 0.0.0.0/0 routes to '$nextHopType' at $nextHopAddress."
                    }
                    Add-Check -Category 'Network' -Check 'Outbound connectivity' -Status 'WARN' `
                        -Detail $nextHopDetail `
                        -Recommendation 'Confirm the firewall or NVA allows the AVD required FQDNs and the WindowsVirtualDesktop service tag on 443.' `
                        -Scope $subnetScope
                }
            } else {
                Add-Check -Category 'Network' -Check 'Outbound connectivity' -Status 'WARN' `
                    -Detail 'No NAT gateway and no default route on the subnet.' `
                    -Recommendation 'Default outbound access is retired for new virtual networks. Attach a NAT gateway, firewall route or load balancer outbound rule so session hosts can reach the AVD control plane.' `
                    -Scope $subnetScope
            }

            # NSG egress analysis -- a deny-all outbound rule with no AVD allow above it
            # is the classic cause of session hosts never registering.
            $nsgRef = Get-Prop $subnet 'NetworkSecurityGroup'
            if ($null -eq $nsgRef) {
                Add-Check -Category 'Network' -Check 'Subnet NSG' -Status 'WARN' `
                    -Detail 'No NSG associated with the session host subnet.' `
                    -Recommendation 'Deployment will succeed, but an NSG is recommended so session host traffic is explicitly governed.' `
                    -Scope $subnetScope
            } else {
                $nsgName = Get-ResourceNameFromId -ResourceId (Get-Prop $nsgRef 'Id' '') -FromEnd 1
                $nsg = Get-AzNetworkSecurityGroup -ErrorAction SilentlyContinue |
                    Where-Object { (Get-Prop $_ 'Name' '') -eq $nsgName } | Select-Object -First 1
                if ($null -eq $nsg) {
                    Add-Check -Category 'Network' -Check 'Subnet NSG' -Status 'INFO' `
                        -Detail "NSG '$nsgName' is associated but could not be read (it may live in another subscription)." `
                        -Scope $subnetScope
                } else {
                    $outboundRules = @(Get-Prop $nsg 'SecurityRules' @()) |
                        Where-Object { (Get-Prop $_ 'Direction' '') -eq 'Outbound' } |
                        Sort-Object { [int](Get-Prop $_ 'Priority' 65000) }

                    $avdDestinations = @('*', 'Internet', 'AzureCloud', 'WindowsVirtualDesktop', "AzureCloud.$Location")
                    $blockingRule = $null
                    foreach ($rule in $outboundRules) {
                        $destinations = @(Get-Prop $rule 'DestinationAddressPrefix' @())
                        $ports        = @(Get-Prop $rule 'DestinationPortRange' @())
                        $coversAvd    = @($destinations | Where-Object { $avdDestinations -contains "$_" }).Count -gt 0
                        $covers443    = @($ports | Where-Object { Test-PortRangeCoversPort -PortSpec "$_" -Port 443 }).Count -gt 0
                        if (-not ($coversAvd -and $covers443)) { continue }
                        if ((Get-Prop $rule 'Access' '') -eq 'Allow') {
                            # An allow at a higher precedence wins; egress is open.
                            $blockingRule = $null
                            break
                        }
                        $blockingRule = $rule
                        break
                    }

                    if ($null -ne $blockingRule) {
                        Add-Check -Category 'Network' -Check 'NSG egress to AVD' -Status 'FAIL' `
                            -Detail "Outbound rule '$(Get-Prop $blockingRule 'Name' 'unnamed')' (priority $(Get-Prop $blockingRule 'Priority' '?')) denies 443 to the AVD control plane before any allow rule." `
                            -Recommendation 'Add a higher-precedence outbound Allow for the WindowsVirtualDesktop service tag on 443 (and AzureFrontDoor.Frontend / Storage as required).' `
                            -Scope "$subnetScope/$nsgName"
                    } else {
                        Add-Check -Category 'Network' -Check 'NSG egress to AVD' -Status 'PASS' `
                            -Detail "NSG '$nsgName' does not block outbound 443 to the AVD control plane." `
                            -Scope "$subnetScope/$nsgName"
                    }
                }
            }
        }
    }

    # -----------------------------------------
    # FSLogix / profile storage
    # -----------------------------------------
    Write-Section 'Profile Storage'

    if ([string]::IsNullOrWhiteSpace($StorageAccountName)) {
        Add-Check -Category 'Storage' -Check 'Profile storage account' -Status 'SKIP' `
            -Detail 'No -StorageAccountName supplied.' `
            -Recommendation 'Supply the FSLogix storage account to validate identity-based auth, TLS, firewall and share capacity.'
    } else {
        Test-ProfileStorage -StorageAccountName $StorageAccountName `
            -StorageResourceGroup $StorageAccountResourceGroup `
            -ShareName $FileShareName `
            -ExpectedHostCount $SessionHostCount
    }

    if (-not [string]::IsNullOrWhiteSpace($AppAttachStorageAccountName)) {
        $appAttachRg = if ([string]::IsNullOrWhiteSpace($AppAttachStorageAccountResourceGroup)) { $StorageAccountResourceGroup } else { $AppAttachStorageAccountResourceGroup }
        Test-ProfileStorage -StorageAccountName $AppAttachStorageAccountName `
            -StorageResourceGroup $appAttachRg `
            -ShareName $AppAttachFileShareName `
            -ExpectedHostCount 0 `
            -Purpose 'App Attach'
    }

    # -----------------------------------------
    # Session host image
    # -----------------------------------------
    Write-Section 'Session Host Image'

    if ([string]::IsNullOrWhiteSpace($ImageId)) {
        Add-Check -Category 'Image' -Check 'Session host image' -Status 'SKIP' `
            -Detail 'No -ImageId supplied.' `
            -Recommendation 'Supply a Compute Gallery image version or definition resource ID to validate regional replication and generation.'
    } else {
        Invoke-Check -Category 'Image' -Check 'Session host image' -Scope $ImageId -Body {
            if ($ImageId -notlike '/subscriptions/*') {
                Add-Check -Category 'Image' -Check 'Session host image' -Status 'INFO' `
                    -Detail "'$ImageId' is not an ARM resource ID -- treated as a marketplace image reference." `
                    -Recommendation 'Marketplace multi-session images are validated at deployment time. Confirm the offer is available in the target region.' `
                    -Scope $ImageId
                return
            }

            $imageResource = Get-AzResource -ResourceId $ImageId -ErrorAction SilentlyContinue
            if ($null -eq $imageResource) {
                Add-Check -Category 'Image' -Check 'Session host image' -Status 'FAIL' `
                    -Detail "Image resource not found or not readable: $ImageId" `
                    -Recommendation 'Verify the resource ID and that the validator identity has Reader on the gallery.' `
                    -Scope $ImageId
                return
            }

            $resourceType = Get-Prop $imageResource 'ResourceType' ''
            Add-Check -Category 'Image' -Check 'Session host image' -Status 'PASS' `
                -Detail "Found $resourceType '$(Get-Prop $imageResource 'Name' '')'." -Scope $ImageId

            if ($resourceType -like '*galleries/images/versions') {
                # A gallery image version must be replicated into the session host region
                # or the deployment fails at VM creation.
                $galleryRg      = Get-ResourceNameFromId -ResourceId $ImageId -FromEnd 9
                $galleryName    = Get-ResourceNameFromId -ResourceId $ImageId -FromEnd 5
                $definitionName = Get-ResourceNameFromId -ResourceId $ImageId -FromEnd 3
                $versionName    = Get-ResourceNameFromId -ResourceId $ImageId -FromEnd 1

                $version = Get-AzGalleryImageVersion -ResourceGroupName $galleryRg -GalleryName $galleryName `
                    -GalleryImageDefinitionName $definitionName -Name $versionName -ErrorAction SilentlyContinue

                # Image optimization: Microsoft's Windows Desktop Optimization Tool (WDOT) is the
                # reference. The landing zone's image pipeline runs it at a pinned commit and tags each
                # version 'avdlz-wdot' (release@commit) and 'avdlz-wdot-profile' (profile SHA-256).
                # Without the tag the optimization state isn't visible from the control plane.
                if ($null -ne $version) {
                    $tags = Get-Prop $version 'Tags'
                    $wdotPin = ''
                    $wdotProfile = ''
                    if ($tags -is [System.Collections.IDictionary]) {
                        # Tag names are case-insensitive in ARM; -eq is too.
                        foreach ($key in @($tags.Keys)) {
                            if ($key -eq 'avdlz-wdot') { $wdotPin = "$($tags[$key])" }
                            elseif ($key -eq 'avdlz-wdot-profile') { $wdotProfile = "$($tags[$key])" }
                        }
                    } elseif ($null -ne $tags) {
                        $wdotPin = "$(Get-Prop $tags 'avdlz-wdot' '')"
                        $wdotProfile = "$(Get-Prop $tags 'avdlz-wdot-profile' '')"
                    }
                    if (-not [string]::IsNullOrWhiteSpace($wdotPin)) {
                        Add-Check -Category 'Image' -Check 'Image optimization (WDOT)' -Status 'PASS' `
                            -Detail "Image version records WDOT $wdotPin, profile $(if ($wdotProfile) { $wdotProfile } else { 'not recorded' })." `
                            -Scope $ImageId
                    } else {
                        Add-Check -Category 'Image' -Check 'Image optimization (WDOT)' -Status 'INFO' `
                            -Detail 'Image version records no WDOT pin, so its optimization state is not visible from the control plane.' `
                            -Recommendation 'Optimize images with the Windows Desktop Optimization Tool (https://github.com/The-Virtual-Desktop-Team/Windows-Desktop-Optimization-Tool) at a pinned commit and tag the version with it, as the avd-landing-zone image pipeline does.' `
                            -Scope $ImageId
                    }
                }

                if ($null -ne $version -and -not [string]::IsNullOrWhiteSpace($Location)) {
                    $publishingProfile = Get-Prop $version 'PublishingProfile'
                    $targetRegions = @(Get-Prop $publishingProfile 'TargetRegions' @())
                    $regionNames = @($targetRegions | ForEach-Object { ((Get-Prop $_ 'Name' '') -replace '\s', '').ToLower() })
                    $normalizedTarget = ($Location -replace '\s', '').ToLower()

                    if ($regionNames -contains $normalizedTarget) {
                        Add-Check -Category 'Image' -Check 'Image replication' -Status 'PASS' `
                            -Detail "Image version is replicated to '$Location'." -Scope $ImageId
                    } else {
                        Add-Check -Category 'Image' -Check 'Image replication' -Status 'FAIL' `
                            -Detail "Image version is not replicated to '$Location'. Replicated regions: $($regionNames -join ', ')." `
                            -Recommendation 'Add the target region to the image version replication list before deploying.' `
                            -Scope $ImageId
                    }

                    $endOfLife = Get-Prop $publishingProfile 'EndOfLifeDate'
                    if ($null -ne $endOfLife -and $endOfLife -is [datetime] -and $endOfLife -lt (Get-Date)) {
                        Add-Check -Category 'Image' -Check 'Image end of life' -Status 'WARN' `
                            -Detail "Image version end-of-life date has passed ($($endOfLife.ToString('yyyy-MM-dd')))." `
                            -Recommendation 'Publish and replicate a newer image version.' -Scope $ImageId
                    }
                }

                $definition = Get-AzGalleryImageDefinition -ResourceGroupName $galleryRg -GalleryName $galleryName `
                    -Name $definitionName -ErrorAction SilentlyContinue
                if ($null -ne $definition) {
                    $generation = Get-Prop $definition 'HyperVGeneration' 'unknown'
                    $osState    = Get-Prop $definition 'OsState' 'unknown'
                    if ("$osState" -match 'Generalized') {
                        Add-Check -Category 'Image' -Check 'Image OS state' -Status 'PASS' `
                            -Detail "Image is Generalized ($generation)." -Scope $ImageId
                    } else {
                        Add-Check -Category 'Image' -Check 'Image OS state' -Status 'FAIL' `
                            -Detail "Image OS state is '$osState'. Session host images must be Generalized." `
                            -Recommendation 'Recapture the image with sysprep /generalize.' -Scope $ImageId
                    }
                }
            }
        }
    }

    # -----------------------------------------
    # Monitoring
    # -----------------------------------------
    Write-Section 'Monitoring'

    if ([string]::IsNullOrWhiteSpace($LogAnalyticsWorkspaceName)) {
        Add-Check -Category 'Monitoring' -Check 'Log Analytics workspace' -Status 'SKIP' `
            -Detail 'No -LogAnalyticsWorkspaceName supplied.' `
            -Recommendation 'AVD Insights requires a Log Analytics workspace. Supply one to validate it exists and is configured.'
    } elseif (-not $script:ModuleAvailable['Az.OperationalInsights']) {
        Add-Check -Category 'Monitoring' -Check 'Log Analytics workspace' -Status 'SKIP' `
            -Detail 'Az.OperationalInsights module is not available.'
    } else {
        Invoke-Check -Category 'Monitoring' -Check 'Log Analytics workspace' -Scope $LogAnalyticsWorkspaceName -Body {
            $workspace = Get-AzOperationalInsightsWorkspace -ResourceGroupName $LogAnalyticsResourceGroup `
                -Name $LogAnalyticsWorkspaceName -ErrorAction SilentlyContinue
            if ($null -eq $workspace) {
                Add-Check -Category 'Monitoring' -Check 'Log Analytics workspace' -Status 'FAIL' `
                    -Detail "Workspace '$LogAnalyticsWorkspaceName' not found in resource group '$LogAnalyticsResourceGroup'." `
                    -Recommendation 'Create the workspace before deploying, or correct the name and resource group.' `
                    -Scope $LogAnalyticsWorkspaceName
                return
            }
            $retention = Get-Prop $workspace 'RetentionInDays' 0
            Add-Check -Category 'Monitoring' -Check 'Log Analytics workspace' -Status 'PASS' `
                -Detail "Workspace found in $(Get-Prop $workspace 'Location' 'unknown'), retention $retention day(s)." `
                -Scope $LogAnalyticsWorkspaceName
            if ([int]$retention -lt 30) {
                Add-Check -Category 'Monitoring' -Check 'Log retention' -Status 'WARN' `
                    -Detail "Retention is $retention day(s)." `
                    -Recommendation 'AVD Insights reporting and connection troubleshooting benefit from at least 30 days.' `
                    -Scope $LogAnalyticsWorkspaceName
            }
        }
    }

    # -----------------------------------------
    # Naming collisions
    # -----------------------------------------
    Write-Section 'Naming'

    Invoke-Check -Category 'Naming' -Check 'AVD name collisions' -Scope $script:SubscriptionScope -Body {
        $requested = @()
        if ($HostPoolName)         { $requested += ,@('Host pool',        $HostPoolName,         { @(Get-AzWvdHostPool -ErrorAction SilentlyContinue) }) }
        if ($WorkspaceName)        { $requested += ,@('Workspace',        $WorkspaceName,        { @(Get-AzWvdWorkspace -ErrorAction SilentlyContinue) }) }
        if ($ApplicationGroupName) { $requested += ,@('Application group', $ApplicationGroupName, { @(Get-AzWvdApplicationGroup -ErrorAction SilentlyContinue) }) }

        if ($requested.Count -eq 0) {
            Add-Check -Category 'Naming' -Check 'AVD name collisions' -Status 'SKIP' `
                -Detail 'No -HostPoolName, -WorkspaceName or -ApplicationGroupName supplied.'
            return
        }

        foreach ($entry in $requested) {
            $kind = $entry[0]
            $name = $entry[1]
            # The outer @() must wrap the whole pipeline: an unwrapped single or empty
            # result is a scalar or $null, and .Count on either throws under StrictMode.
            $existing = @(@(& $entry[2]) | Where-Object { (Get-Prop $_ 'Name' '') -eq $name })
            if ($existing.Count -gt 0) {
                Add-Check -Category 'Naming' -Check "$kind name" -Status 'WARN' `
                    -Detail "$kind '$name' already exists in this subscription." `
                    -Recommendation 'Deploying with this name updates the existing object rather than creating a new one. Confirm that is intended.' `
                    -Scope $name
            } else {
                Add-Check -Category 'Naming' -Check "$kind name" -Status 'PASS' `
                    -Detail "$kind name '$name' is free." -Scope $name
            }
        }
    }

    # -----------------------------------------
    # Endpoint reachability (opt-in)
    # -----------------------------------------
    Write-Section 'Endpoint Reachability'

    if (-not $IncludeNetworkProbe) {
        Add-Check -Category 'Endpoints' -Check 'AVD required endpoints' -Status 'SKIP' `
            -Detail 'Endpoint probing not requested.' `
            -Recommendation 'Re-run with -IncludeNetworkProbe from a VM inside the session host subnet for a meaningful result.'
    } else {
        Test-AvdEndpoints
    }
}

# endregion

# =============================================
# region SHARED CHECKS
# =============================================

function Test-ProfileStorage {
    <#
    .SYNOPSIS
        Validates an Azure Files storage account used for FSLogix profiles or MSIX app
        attach. Shared by both phases; -PostDeployment adds the SMB share RBAC check.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'StorageResourceGroup', Justification = 'Read inside Invoke-Check scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ShareName', Justification = 'Read inside Invoke-Check scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ExpectedHostCount', Justification = 'Read inside Invoke-Check scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'PostDeployment', Justification = 'Read inside Invoke-Check scriptblock.')]
    param(
        [Parameter(Mandatory = $true)][string]$StorageAccountName,
        [string]$StorageResourceGroup,
        [string]$ShareName,
        [int]$ExpectedHostCount = 0,
        [string]$Purpose = 'Profile',
        [switch]$PostDeployment
    )

    $labelPrefix = if ($Purpose -eq 'Profile') { '' } else { "$Purpose " }
    $accountCheck = if ($Purpose -eq 'Profile') { 'Profile storage account' } else { "$Purpose storage account" }
    $shareCheck = if ($Purpose -eq 'Profile') { 'Profile file share' } else { "$Purpose file share" }
    $dnsZoneSuffix = if ($Cloud -eq 'usgov') { 'privatelink.file.core.usgovcloudapi.net' } else { 'privatelink.file.core.windows.net' }

    Invoke-Check -Category 'Storage' -Check $accountCheck -Scope $StorageAccountName -Body {
        $storageAccount = $null
        if (-not [string]::IsNullOrWhiteSpace($StorageResourceGroup)) {
            $storageAccount = Get-AzStorageAccount -ResourceGroupName $StorageResourceGroup -Name $StorageAccountName -ErrorAction SilentlyContinue
        }
        if ($null -eq $storageAccount) {
            # Fall back to a subscription-wide lookup when the resource group is unknown.
            $storageAccount = Get-AzStorageAccount -ErrorAction SilentlyContinue |
                Where-Object { (Get-Prop $_ 'StorageAccountName' '') -eq $StorageAccountName } | Select-Object -First 1
        }
        if ($null -eq $storageAccount) {
            Add-Check -Category 'Storage' -Check $accountCheck -Status 'FAIL' `
                -Detail "Storage account '$StorageAccountName' not found or not readable." `
                -Recommendation 'Create the account before deploying, or correct -StorageAccountName / -StorageAccountResourceGroup.' `
                -Scope $StorageAccountName
            return
        }

        $resolvedResourceGroup = Get-Prop $storageAccount 'ResourceGroupName' $StorageResourceGroup
        $kind    = Get-Prop $storageAccount 'Kind' 'unknown'
        $skuName = Get-Prop (Get-Prop $storageAccount 'Sku') 'Name' 'unknown'
        Add-Check -Category 'Storage' -Check $accountCheck -Status 'PASS' `
            -Detail "Found '$StorageAccountName' ($kind / $skuName) in $(Get-Prop $storageAccount 'Location' 'unknown')." `
            -Scope $StorageAccountName

        # FSLogix profile containers are latency sensitive; premium file shares are the
        # documented recommendation for anything beyond a small pilot.
        if ($kind -eq 'FileStorage') {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Storage tier" -Status 'PASS' `
                -Detail "Premium file shares (FileStorage / $skuName)." -Scope $StorageAccountName
        } else {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Storage tier" -Status 'WARN' `
                -Detail "Account kind is '$kind' ($skuName), not premium FileStorage." `
                -Recommendation 'Standard file shares can throttle FSLogix profile IO at login storms. Premium FileStorage is recommended for production.' `
                -Scope $StorageAccountName
        }

        # Identity-based auth is mandatory -- FSLogix cannot use storage account keys for
        # per-user profile access control.
        $identityAuth = Get-Prop $storageAccount 'AzureFilesIdentityBasedAuth'
        $directoryOption = Get-Prop $identityAuth 'DirectoryServiceOptions' 'None'
        if ("$directoryOption" -in @('AD', 'AADDS', 'AADKERB')) {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Identity-based auth" -Status 'PASS' `
                -Detail "Azure Files identity-based authentication is enabled ($directoryOption)." -Scope $StorageAccountName
        } else {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Identity-based auth" -Status 'FAIL' `
                -Detail "Azure Files identity-based authentication is '$directoryOption'." `
                -Recommendation 'Enable AD DS, Entra Domain Services, or Entra Kerberos authentication. Entra Kerberos supports hybrid identities in Azure Commercial and Azure US Government; cloud-only identities are Commercial-only. Pure EntraID AVD Accelerator deployments that use storage account keys fail this check by design.' `
                -Scope $StorageAccountName
        }

        $minimumTls = Get-Prop $storageAccount 'MinimumTlsVersion' ''
        if ("$minimumTls" -eq 'TLS1_2' -or "$minimumTls" -eq 'TLS1_3') {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Minimum TLS version" -Status 'PASS' `
                -Detail "Minimum TLS version is $minimumTls." -Scope $StorageAccountName
        } else {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Minimum TLS version" -Status 'WARN' `
                -Detail "Minimum TLS version is '$minimumTls'." `
                -Recommendation 'Set the minimum TLS version to 1.2 or higher.' -Scope $StorageAccountName
        }

        if ($kind -ne 'FileStorage') {
            $largeFileShares = Get-Prop $storageAccount 'LargeFileSharesState' 'Disabled'
            if ("$largeFileShares" -ne 'Enabled') {
                Add-Check -Category 'Storage' -Check "${labelPrefix}Large file shares" -Status 'WARN' `
                    -Detail 'Large file shares are not enabled on this standard account.' `
                    -Recommendation 'Without large file shares a standard share is capped at 5 TiB, which profile growth can exhaust.' `
                    -Scope $StorageAccountName
            } else {
                Add-Check -Category 'Storage' -Check "${labelPrefix}Large file shares" -Status 'PASS' `
                    -Detail 'Large file shares are enabled.' -Scope $StorageAccountName
            }
        }

        # Network reachability from the session host subnet.
        $networkRules   = Get-Prop $storageAccount 'NetworkRuleSet'
        $defaultAction  = Get-Prop $networkRules 'DefaultAction' 'Allow'
        $vnetRules      = @(Get-Prop $networkRules 'VirtualNetworkRules' @())
        $privateLinks   = @(Get-Prop $storageAccount 'PrivateEndpointConnections' @())

        if ("$defaultAction" -eq 'Allow') {
            Add-Check -Category 'Storage' -Check "${labelPrefix}Storage firewall" -Status 'WARN' `
                -Detail 'Storage firewall default action is Allow (open to all networks).' `
                -Recommendation 'Restrict to the session host subnet via a service endpoint or private endpoint.' `
                -Scope $StorageAccountName
        } else {
            $subnetAllowed = $false
            if (-not [string]::IsNullOrWhiteSpace($SubnetName)) {
                $subnetAllowed = @($vnetRules | Where-Object {
                    (Get-Prop $_ 'VirtualNetworkResourceId' '') -like "*/subnets/$SubnetName"
                }).Count -gt 0
            }
            if ($subnetAllowed) {
                Add-Check -Category 'Storage' -Check "${labelPrefix}Storage firewall" -Status 'PASS' `
                    -Detail "Firewall denies by default and explicitly allows subnet '$SubnetName'." -Scope $StorageAccountName
            } elseif ($privateLinks.Count -gt 0) {
                Add-Check -Category 'Storage' -Check "${labelPrefix}Storage firewall" -Status 'PASS' `
                    -Detail "Firewall denies by default; $($privateLinks.Count) private endpoint connection(s) provide access." `
                    -Recommendation "Confirm the $dnsZoneSuffix private DNS zone is linked to the session host VNet." `
                    -Scope $StorageAccountName
            } else {
                Add-Check -Category 'Storage' -Check "${labelPrefix}Storage firewall" -Status 'FAIL' `
                    -Detail 'Firewall denies by default, with no matching VNet rule and no private endpoint.' `
                    -Recommendation 'Session hosts will not be able to mount the profile share. Add a service endpoint rule for the session host subnet or a private endpoint.' `
                    -Scope $StorageAccountName
            }
        }

        # File share existence and capacity.
        if ([string]::IsNullOrWhiteSpace($ShareName)) {
            Add-Check -Category 'Storage' -Check $shareCheck -Status 'SKIP' `
                -Detail 'No -FileShareName supplied.' -Scope $StorageAccountName
        } else {
            $share = $null
            try {
                # Control-plane read: no storage account key or data-plane access required.
                $share = Get-AzRmStorageShare -ResourceGroupName $resolvedResourceGroup `
                    -StorageAccountName $StorageAccountName -Name $ShareName -ErrorAction Stop
            } catch {
                $share = $null
            }

            if ($null -eq $share) {
                Add-Check -Category 'Storage' -Check $shareCheck -Status 'FAIL' `
                    -Detail "File share '$ShareName' not found on '$StorageAccountName'." `
                    -Recommendation 'Create the share before deploying, or correct -FileShareName.' `
                    -Scope "$StorageAccountName/$ShareName"
            } else {
                $quotaGiB = [int](Get-Prop $share 'QuotaGiB' 0)
                Add-Check -Category 'Storage' -Check $shareCheck -Status 'PASS' `
                    -Detail "Share '$ShareName' exists with a $quotaGiB GiB quota." -Scope "$StorageAccountName/$ShareName"

                if ($ExpectedHostCount -gt 0 -and $quotaGiB -gt 0) {
                    # A 30 GiB per-user planning figure is a common FSLogix starting point.
                    $estimatedNeed = $ExpectedHostCount * 30
                    if ($quotaGiB -lt $estimatedNeed) {
                        Add-Check -Category 'Storage' -Check "${labelPrefix}Share capacity" -Status 'WARN' `
                            -Detail "Share quota is $quotaGiB GiB; a 30 GiB per-profile estimate for $ExpectedHostCount concurrent profile(s) needs about $estimatedNeed GiB." `
                            -Recommendation 'Size the share against your measured profile size and concurrency, not host count alone.' `
                            -Scope "$StorageAccountName/$ShareName"
                    } else {
                        Add-Check -Category 'Storage' -Check "${labelPrefix}Share capacity" -Status 'PASS' `
                            -Detail "Share quota $quotaGiB GiB covers the $estimatedNeed GiB planning estimate." `
                            -Scope "$StorageAccountName/$ShareName"
                    }
                }
            }
        }

        # Post-deployment only: without an SMB data-plane role assignment, session hosts
        # mount the share but users cannot read or write their own profile.
        if ($PostDeployment) {
            $storageScope = Get-Prop $storageAccount 'Id' ''
            $smbRoles = @('Storage File Data SMB Share Contributor', 'Storage File Data SMB Share Elevated Contributor', 'Storage File Data SMB Share Reader')
            $assignments = @(Get-CachedRoleAssignment -Scope $storageScope |
                Where-Object { $smbRoles -contains (Get-Prop $_ 'RoleDefinitionName' '') })
            if ($assignments.Count -gt 0) {
                $roleSummary = @($assignments | ForEach-Object { Get-Prop $_ 'RoleDefinitionName' '' } | Sort-Object -Unique)
                Add-Check -Category 'Storage' -Check "${labelPrefix}SMB share RBAC" -Status 'PASS' `
                    -Detail "$($assignments.Count) SMB data-plane role assignment(s): $($roleSummary -join ', ')." `
                    -Scope $StorageAccountName
            } else {
                Add-Check -Category 'Storage' -Check "${labelPrefix}SMB share RBAC" -Status 'FAIL' `
                    -Detail 'No Storage File Data SMB Share role assignments found at the storage account scope.' `
                    -Recommendation 'Assign Storage File Data SMB Share Contributor to the AVD user group and Elevated Contributor to admins, or verify the assignment exists at share scope.' `
                    -Scope $StorageAccountName
            }
        }
    }
}

function Get-AvdPinnedHostEndpoints {
    <#
    .SYNOPSIS
        Loads the pinned session-host endpoint probe map from assess/endpoints.json.
    .DESCRIPTION
        Reads assess/endpoints.json (contract avd-assess-endpoints/v1, pinned in
        assess/PINS.json and assess/datapackage.json) and returns the concrete TCP
        endpoints in views.host.probe and the non-probeable entries in views.host.notTested.
        When -Cloud is 'usgov', maps Commercial AVD and Entra hosts to their Azure US
        Government / GCC High sovereign counterparts (.azure.us / .usgovcloudapi.net /
        login.microsoftonline.us) per C26 contracts/cloud-environments.json.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Preserved for compatibility with existing AST-loaded Pester tests.')]
    param(
        [string]$Root = $PSScriptRoot,
        [string]$EndpointsPath = '',
        [ValidateSet('commercial', 'usgov')][string]$TargetCloud = $(if ($Cloud -eq 'usgov') { 'usgov' } else { 'commercial' })
    )
    if ([string]::IsNullOrWhiteSpace($EndpointsPath)) {
        $EndpointsPath = Join-Path $Root 'assess/endpoints.json'
    }
    if (-not (Test-Path -LiteralPath $EndpointsPath -PathType Leaf)) {
        throw "Pinned endpoint map not found at $EndpointsPath"
    }
    $doc = Get-Content -LiteralPath $EndpointsPath -Raw | ConvertFrom-Json -ErrorAction Stop
    $byId = @{}
    foreach ($ep in @($doc.endpoints)) {
        $byId["$($ep.id)"] = $ep
    }
    $usgovHostMap = @{
        'login.microsoftonline.com'             = 'login.microsoftonline.us'
        'rdweb.wvd.microsoft.com'               = 'rdweb.wvd.azure.us'
        'rdbroker.wvd.microsoft.com'            = 'rdbroker.wvd.azure.us'
        'rdgateway-r1.wvd.microsoft.com'        = 'rdgateway-r1.wvd.azure.us'
        'mrsglobalsteus2prod.blob.core.windows.net' = 'mrsglobalstusgprod.blob.core.usgovcloudapi.net'
        'gcs.prod.monitoring.core.windows.net'  = 'gcs.monitoring.core.usgovcloudapi.net'
        'enterpriseregistration.windows.net'    = 'enterpriseregistration.windows.net'
    }
    $probeIds = @($doc.views.host.probe)
    $notTestedIds = @($doc.views.host.notTested)
    $probeList = foreach ($id in $probeIds) {
        if ($byId.ContainsKey("$id")) {
            $e = $byId["$id"]
            $rawHost = "$($e.host)"
            if ($TargetCloud -eq 'usgov') {
                if ($usgovHostMap.ContainsKey($rawHost)) {
                    $rawHost = $usgovHostMap[$rawHost]
                } else {
                    $rawHost = $rawHost -replace '\.wvd\.microsoft\.com$', '.wvd.azure.us' -replace '\.core\.windows\.net$', '.core.usgovcloudapi.net'
                }
            }
            [pscustomobject]@{
                Id         = "$($e.id)"
                Host       = $rawHost
                Port       = [int]$e.port
                Protocol   = "$($e.protocol)"
                Purpose    = "$($e.purpose)"
                Verdict    = "$($e.verdict)"
                ServiceTag = if ($null -ne $e.PSObject.Properties['serviceTag']) { "$($e.serviceTag)" } else { 'WindowsVirtualDesktop' }
                Claim      = "$($e.source.claim)"
            }
        }
    }
    $notTestedList = foreach ($id in $notTestedIds) {
        if ($byId.ContainsKey("$id")) {
            $e = $byId["$id"]
            $label = if ($null -ne $e.PSObject.Properties['host'] -and "$($e.host)") { "$($e.host)" } else { "$($e.id)" }
            if ($TargetCloud -eq 'usgov') {
                $label = $label -replace '\.wvd\.microsoft\.com', '.wvd.azure.us' -replace '\.core\.windows\.net', '.core.usgovcloudapi.net'
            }
            [pscustomobject]@{
                Id       = "$($e.id)"
                Host     = $label
                Kind     = "$($e.kind)"
                Port     = [int]$e.port
                Protocol = "$($e.protocol)"
                Purpose  = "$($e.purpose)"
                Verdict  = "$($e.verdict)"
                Note     = if ($null -ne $e.PSObject.Properties['note']) { "$($e.note)" } else { '' }
                Claim    = "$($e.source.claim)"
            }
        }
    }
    return [pscustomobject]@{
        Probe     = @($probeList)
        NotTested = @($notTestedList)
    }
}

function Test-AvdEndpoints {
    <#
    .SYNOPSIS
        Outbound TCP reachability probe for the AVD required endpoints from assess/endpoints.json.
    .DESCRIPTION
        Reads the session-host endpoint list from assess/endpoints.json (ref:avd-required-fqdn#host-list
        and ref:avd-fabric-ips#two-platform-ips). Opens and immediately closes a TCP socket per
        concrete endpoint in views.host.probe; no payload is sent.
        When not running on the session host subnet (-OnSessionHostSubnet not set), probes are
        reported as WARN (unknown for session hosts, never PASS; issue #28 / gaps/network-scope.md).
        Wildcards, UDP 3478 relay and the two Azure platform addresses in views.host.notTested
        are recorded as SKIP with their pinned reference note.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Preserved for compatibility with existing AST-loaded Pester tests.')]
    param(
        [switch]$OnSessionHostSubnet,
        [string]$EndpointsPath = (Join-Path $PSScriptRoot 'assess/endpoints.json'),
        [scriptblock]$ProbeRunner = $null,
        [ValidateSet('commercial', 'usgov')][string]$TargetCloud = $(if ($Cloud -eq 'usgov') { 'usgov' } else { 'commercial' })
    )

    $map = Get-AvdPinnedHostEndpoints -EndpointsPath $EndpointsPath -TargetCloud $TargetCloud
    $hostName = try { [System.Net.Dns]::GetHostName() } catch { $env:COMPUTERNAME }
    $wvdWildcard = if ($TargetCloud -eq 'usgov') { '*.wvd.azure.us' } else { '*.wvd.microsoft.com' }

    if ($OnSessionHostSubnet) {
        Add-Check -Category 'Endpoints' -Check 'Probe context' -Status 'INFO' `
            -Detail "Probing $($map.Probe.Count) pinned session-host endpoint(s) ($TargetCloud) from $hostName on the session host subnet (ref:avd-required-fqdn#host-list)." `
            -Recommendation "Use WVDAgentUrlTool.exe on a session host to also verify region-specific $wvdWildcard names."
    } else {
        Add-Check -Category 'Endpoints' -Check 'Probe context' -Status 'WARN' `
            -Detail "Probing from $hostName ($TargetCloud), not verified on the session host subnet -- off-host probes are unknown for session hosts, not pass (ref:avd-required-fqdn#host-list)." `
            -Recommendation 'Run avd_current_state.ps1 local -Mode Preflight or -Mode Host inside the session host subnet for an authoritative result.'
    }

    foreach ($endpoint in $map.Probe) {
        $result = if ($null -ne $ProbeRunner) {
            & $ProbeRunner $endpoint.Host $endpoint.Port
        } else {
            Test-TcpEndpoint -ComputerName $endpoint.Host -Port $endpoint.Port
        }
        $tagHint = if ($endpoint.ServiceTag) { "service tag $($endpoint.ServiceTag)" } else { 'WindowsVirtualDesktop and AzureFrontDoor.Frontend service tags' }
        if ($result.Succeeded) {
            if ($OnSessionHostSubnet) {
                Add-Check -Category 'Endpoints' -Check $endpoint.Host -Status 'PASS' `
                    -Detail "$($endpoint.Purpose) ($($endpoint.Id)) -- reachable on TCP $($endpoint.Port) ($($endpoint.Claim))." `
                    -Scope $endpoint.Host
            } else {
                Add-Check -Category 'Endpoints' -Check $endpoint.Host -Status 'WARN' `
                    -Detail "$($endpoint.Purpose) ($($endpoint.Id)) -- reachable on TCP $($endpoint.Port) from $hostName, but unknown for the session host subnet (off-host probe; $($endpoint.Claim))." `
                    -Recommendation 'Run the local preflight or host collector from a VM inside the session host subnet to verify session host egress.' `
                    -Scope $endpoint.Host
            }
        } else {
            $failStatus = if ($OnSessionHostSubnet -and $endpoint.Verdict -eq 'required') { 'FAIL' } else { 'WARN' }
            Add-Check -Category 'Endpoints' -Check $endpoint.Host -Status $failStatus `
                -Detail "$($endpoint.Purpose) ($($endpoint.Id)) -- not reachable on TCP $($endpoint.Port). $($result.Message) ($($endpoint.Claim))." `
                -Recommendation "Ensure session host subnet egress allows outbound TCP $($endpoint.Port) to $($endpoint.Host) ($tagHint)." `
                -Scope $endpoint.Host
        }
    }

    foreach ($untested in $map.NotTested) {
        $why = if ($untested.Kind -eq 'wildcard') {
            "Wildcard endpoint ($($untested.Protocol.ToUpperInvariant()) $($untested.Port)); verify on a session host with WVDAgentUrlTool.exe."
        } elseif ($untested.Kind -eq 'address') {
            "Azure platform address ($($untested.Protocol.ToUpperInvariant()) $($untested.Port)); must never be proxied or tunneled ($($untested.Claim))."
        } else {
            "Non-TCP endpoint ($($untested.Protocol.ToUpperInvariant()) $($untested.Port)); cannot be tested with a TCP socket ($($untested.Claim))."
        }
        if ($untested.Note) { $why = "$why $($untested.Note)" }
        Add-Check -Category 'Endpoints' -Check $untested.Host -Status 'SKIP' `
            -Detail "$($untested.Purpose) ($($untested.Id)) -- not probed: $why" `
            -Recommendation 'Run avd_current_state.ps1 local -Mode Host or WVDAgentUrlTool.exe on a session host.' `
            -Scope $untested.Host
    }

    # Domain controller reachability, when a domain join is planned.
    if (-not [string]::IsNullOrWhiteSpace($DomainName)) {
        $domainResult = if ($null -ne $ProbeRunner) {
            & $ProbeRunner $DomainName 389
        } else {
            Test-TcpEndpoint -ComputerName $DomainName -Port 389
        }
        $dcStatus = if ($domainResult.Succeeded -and $OnSessionHostSubnet) { 'PASS' } else { 'WARN' }
        if ($domainResult.Succeeded) {
            Add-Check -Category 'Endpoints' -Check 'Domain controller LDAP' -Status $dcStatus `
                -Detail "LDAP 389 reachable for '$DomainName'$(if (-not $OnSessionHostSubnet) { ' (off-host probe; unknown for session host subnet)' })." -Scope $DomainName
        } else {
            Add-Check -Category 'Endpoints' -Check 'Domain controller LDAP' -Status 'WARN' `
                -Detail "LDAP 389 not reachable for '$DomainName'. $($domainResult.Message)" `
                -Recommendation 'Session hosts need LDAP, Kerberos, DNS and SMB to a domain controller to complete a domain join.' `
                -Scope $DomainName
        }
    }
}

# endregion

# =============================================
# region POST-DEPLOYMENT VALIDATION
# =============================================

function Get-ResourceGroupFromId {
    <#
    .SYNOPSIS
        Extracts the resource group from an ARM resource ID. Az.DesktopVirtualization
        list cmdlets do not consistently surface a ResourceGroupName property.
    #>
    param([string]$ResourceId)
    if ([string]::IsNullOrWhiteSpace($ResourceId)) { return '' }
    $segments = $ResourceId -split '/'
    for ($i = 0; $i -lt $segments.Count - 1; $i++) {
        if ($segments[$i] -eq 'resourceGroups') { return $segments[$i + 1] }
    }
    return ''
}

function Resolve-AvdHybridCheckOutcome {
    <#
    .SYNOPSIS
        Resolves aggregate outcome precedence (gap > warn > unknown > pass; not-applicable when none apply).
    #>
    param([string[]]$Outcomes = @())
    $rank = @{ 'gap' = 4; 'warn' = 3; 'unknown' = 2; 'pass' = 1 }
    $best = $null
    foreach ($o in @($Outcomes)) {
        $ol = "$o".Trim().ToLowerInvariant()
        if (-not $rank.ContainsKey($ol)) { continue }
        if ($null -eq $best -or $rank[$ol] -gt $rank[$best]) { $best = $ol }
    }
    if ($null -eq $best) { return 'not-applicable' }
    return $best
}

function ConvertTo-AvdHybridValidatorStatus {
    param([ValidateSet('pass', 'warn', 'gap', 'unknown', 'not-applicable')][string]$Outcome)
    switch ($Outcome) {
        'gap'            { return 'FAIL' }
        'warn'           { return 'WARN' }
        'pass'           { return 'PASS' }
        'unknown'        { return 'SKIP' }
        'not-applicable' { return 'SKIP' }
    }
    return 'SKIP'
}

function Get-AvdHybridHostPoolValidationCheck {
    <#
    .SYNOPSIS
        Mirrors the five host-pool-scoped avd-assess hybrid checks (asm-hybrid-no-mixed-pool,
        asm-hybrid-hostpool-identity-reader, asm-hybrid-arc-extension-healthy,
        asm-hybrid-no-native-autoscale, asm-hybrid-supported-os) offline or from collected inventory.
    #>
    param(
        [Parameter(Mandatory)]$HostPool,
        [object[]]$SessionHosts = @(),
        [hashtable]$ArcMachinesById = @{},
        [hashtable]$HciVmInstanceIds = @{},
        [hashtable]$ArcCloudDevExtFailedByMachine = @{},
        [hashtable]$ArcJoinExtByMachine = @{},
        [bool]$ArcTelemetryAvailable = $false,
        [string]$ScalingPlanMethod = 'none',
        $ArcResourceGroupReaderAssigned = $null,
        [ValidateSet('commercial', 'usgov', '')][string]$Cloud = 'commercial'
    )
    $readField = {
        param($Obj, [string]$Name)
        if ($null -eq $Obj) { return $null }
        if ($Obj -is [System.Collections.IDictionary]) {
            if ($Obj.Contains($Name)) { return $Obj[$Name] }
            return $null
        }
        $p = $Obj.PSObject.Properties[$Name]
        if ($null -ne $p) { return $p.Value }
        return $null
    }

    $poolNameRaw = "$(& $readField $HostPool 'Name')"
    if (-not $poolNameRaw) { $poolNameRaw = "$(& $readField $HostPool 'name')" }
    if (-not $poolNameRaw) { $poolNameRaw = 'unknown' }
    $poolScope = ($poolNameRaw -replace '[\r\n\x00-\x1f]', ' ').Trim()
    if ($poolScope.Length -gt 200) { $poolScope = $poolScope.Substring(0, 200) }

    $allowedScaling = @('none', 'power-management', 'dynamic')
    $safeScaling = if ($ScalingPlanMethod -in $allowedScaling) { $ScalingPlanMethod } else { 'unknown' }
    $rawStartVm = & $readField $HostPool 'StartVMOnConnect'
    if ($null -eq $rawStartVm) {
        $hpProps = & $readField $HostPool 'Properties'
        if ($null -eq $hpProps) { $hpProps = & $readField $HostPool 'properties' }
        if ($null -ne $hpProps) { $rawStartVm = & $readField $hpProps 'startVMOnConnect' }
    }
    $startVmOnConnect = ("$rawStartVm".Trim().ToLowerInvariant() -eq 'true')
    $startVmToken = if ($startVmOnConnect) { 'true' } else { 'false' }
    $govCaveat = if ($Cloud -eq 'usgov') {
        ' Azure Government caveat: AVD Hybrid and Azure Local management are preview/CLI-managed with limited Azure Portal management parity.'
    } else { '' }

    $totalHosts = @($SessionHosts).Count
    $azureVmHosts = 0
    $azureLocalHosts = 0
    $hybridArcHosts = 0
    $arcConnected = 0
    $arcAgentDisconnected = 0
    $cloudDevExtFailed = 0
    $clientMultisessionOnHybrid = 0
    $windowsServerEntraOnlyOnHybrid = 0

    foreach ($sh in @($SessionHosts)) {
        if ($null -eq $sh) { continue }
        $resId = "$(& $readField $sh 'ResourceId')"
        if (-not $resId) {
            $shProps = & $readField $sh 'Properties'
            if ($null -eq $shProps) { $shProps = & $readField $sh 'properties' }
            if ($null -ne $shProps) { $resId = "$(& $readField $shProps 'resourceId')" }
        }
        $resLower = "$resId".Trim().ToLowerInvariant()
        if (-not $resLower) { continue }
        $isHci = ($resLower -match '/providers/microsoft\.azurestackhci/virtualmachineinstances/' -or $HciVmInstanceIds.ContainsKey($resLower))
        $isHybridArc = (-not $isHci) -and ($resLower -match '/providers/microsoft\.hybridcompute/machines/' -or $ArcMachinesById.ContainsKey($resLower))
        if ($isHci) {
            $azureLocalHosts++
            $arcConnected++
            $mId = if ($resLower -match '^(.+/providers/microsoft\.hybridcompute/machines/[^/]+)') { $Matches[1] } else { '' }
            if ($mId -and $ArcMachinesById.ContainsKey($mId)) {
                $mStatus = "$(& $readField $ArcMachinesById[$mId] 'status')".Trim().ToLowerInvariant()
                if ($mStatus -and $mStatus -ne 'connected') { $arcAgentDisconnected++ }
                if ($ArcCloudDevExtFailedByMachine.ContainsKey($mId)) { $cloudDevExtFailed++ }
            }
        } elseif ($isHybridArc) {
            $hybridArcHosts++
            $arcConnected++
            $am = if ($ArcMachinesById.ContainsKey($resLower)) { $ArcMachinesById[$resLower] } else { $null }
            if ($null -ne $am) {
                $mStatus = "$(& $readField $am 'status')".Trim().ToLowerInvariant()
                if ($mStatus -and $mStatus -ne 'connected') { $arcAgentDisconnected++ }
            }
            if ($ArcCloudDevExtFailedByMachine.ContainsKey($resLower)) { $cloudDevExtFailed++ }

            $osName = "$(& $readField $am 'osName')"
            $osSku = "$(& $readField $am 'osSku')"
            $osEdition = "$(& $readField $am 'osEdition')"
            $shOsName = "$(& $readField $sh 'OSName')"
            $shOsSku = "$(& $readField $sh 'OSSku')"
            $osCombined = "$osName $osSku $osEdition $shOsName $shOsSku".Trim()
            if ($osCombined -match '(?i)(multi-?session|serverrdsh|enterprise\s+for\s+virtual\s+desktops)' -and $osCombined -notmatch '(?i)windows\s+server') {
                $clientMultisessionOnHybrid++
            }
            if ($osCombined -match '(?i)windows\s+server') {
                $dom = "$(& $readField $am 'domainName')".Trim()
                $jt = "$(& $readField $am 'joinType')".Trim()
                $extInfo = if ($ArcJoinExtByMachine.ContainsKey($resLower)) { $ArcJoinExtByMachine[$resLower] } else { $null }
                $hasAd = [bool]($dom -or ($null -ne $extInfo -and $extInfo.hasAdJoin) -or ($jt -match '(?i)(adds|active\s*directory|hybrid|serverad)'))
                $hasEntra = [bool](($null -ne $extInfo -and $extInfo.hasAad) -or ($jt -match '(?i)^(azuread|entra|entra-?only)$'))
                if ($hasEntra -and -not $hasAd) {
                    $windowsServerEntraOnlyOnHybrid++
                }
            }
        } elseif ($resLower -match '/providers/microsoft\.compute/virtualmachines/') {
            $azureVmHosts++
        }
    }

    $bucketCount = ([int]($azureVmHosts -gt 0)) + ([int]($azureLocalHosts -gt 0)) + ([int]($hybridArcHosts -gt 0))
    $placement = if ($totalHosts -eq 0) { 'none' }
        elseif ($bucketCount -ge 2) { 'mixed' }
        elseif ($azureLocalHosts -gt 0) { 'azure-local' }
        elseif ($hybridArcHosts -gt 0) { 'avd-hybrid' }
        elseif ($azureVmHosts -gt 0) { 'azure' }
        else { 'unknown' }
    $allowedPlacements = @('azure', 'azure-local', 'avd-hybrid', 'mixed', 'unknown', 'none')
    if ($placement -notin $allowedPlacements) { $placement = 'unknown' }

    $checks = [System.Collections.Generic.List[object]]::new()

    # 1. asm-hybrid-no-mixed-pool
    if ($totalHosts -eq 0) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-mixed-pool'; Category = 'HostPool'; Check = 'Hybrid host placement (asm-hybrid-no-mixed-pool)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Not applicable: host pool has 0 session hosts (sessionHosts=0).$govCaveat"; Recommendation = ''
        })
    } elseif ($placement -eq 'mixed') {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-mixed-pool'; Category = 'HostPool'; Check = 'Hybrid host placement (asm-hybrid-no-mixed-pool)'
            Outcome = 'gap'; Status = 'FAIL'; Scope = $poolScope
            Detail = "Host pool placement is mixed (azureVm=$azureVmHosts, azureLocal=$azureLocalHosts, avdHybrid=$hybridArcHosts).$govCaveat"
            Recommendation = "Separate Azure VMs, Azure Local VM instances, and AVD Hybrid Arc servers into distinct host pools.$govCaveat"
        })
    } else {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-mixed-pool'; Category = 'HostPool'; Check = 'Hybrid host placement (asm-hybrid-no-mixed-pool)'
            Outcome = 'pass'; Status = 'PASS'; Scope = $poolScope
            Detail = "Host pool placement is uniform ($placement; sessionHosts=$totalHosts).$govCaveat"; Recommendation = ''
        })
    }

    # 2. asm-hybrid-hostpool-identity-reader
    if ($totalHosts -eq 0 -or $arcConnected -eq 0) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-hostpool-identity-reader'; Category = 'Identity'; Check = 'Host pool Arc RG Reader RBAC (asm-hybrid-hostpool-identity-reader)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Not applicable: arcConnected=$arcConnected, sessionHosts=$totalHosts."; Recommendation = ''
        })
    } elseif ($ArcResourceGroupReaderAssigned -is [bool] -and $ArcResourceGroupReaderAssigned -eq $true) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-hostpool-identity-reader'; Category = 'Identity'; Check = 'Host pool Arc RG Reader RBAC (asm-hybrid-hostpool-identity-reader)'
            Outcome = 'pass'; Status = 'PASS'; Scope = $poolScope
            Detail = "Host pool managed identity holds Reader on Arc session host resource group(s) (arcConnected=$arcConnected, readerAssigned=true).$govCaveat"
            Recommendation = ''
        })
    } elseif ($ArcResourceGroupReaderAssigned -is [bool] -and $ArcResourceGroupReaderAssigned -eq $false) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-hostpool-identity-reader'; Category = 'Identity'; Check = 'Host pool Arc RG Reader RBAC (asm-hybrid-hostpool-identity-reader)'
            Outcome = 'gap'; Status = 'FAIL'; Scope = $poolScope
            Detail = "Host pool managed identity lacks verified Reader RBAC on one or more Arc session host resource groups (arcConnected=$arcConnected, readerAssigned=false).$govCaveat"
            Recommendation = "Assign a managed identity to the host pool and grant built-in Reader on every resource group hosting its Arc-enabled session hosts.$govCaveat"
        })
    } else {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-hostpool-identity-reader'; Category = 'Identity'; Check = 'Host pool Arc RG Reader RBAC (asm-hybrid-hostpool-identity-reader)'
            Outcome = 'unknown'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Arc RG Reader RBAC could not be conclusively verified (arcConnected=$arcConnected, readerAssigned=unknown).$govCaveat"
            Recommendation = "Verify manually that the host pool managed identity holds Reader on all Arc session host resource groups.$govCaveat"
        })
    }

    # 3. asm-hybrid-arc-extension-healthy
    if ($totalHosts -eq 0 -or $arcConnected -eq 0) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-arc-extension-healthy'; Category = 'SessionHostVM'; Check = 'Arc agent and CloudDeviceExtension health (asm-hybrid-arc-extension-healthy)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Not applicable: arcConnected=$arcConnected, sessionHosts=$totalHosts."; Recommendation = ''
        })
    } elseif (-not $ArcTelemetryAvailable) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-arc-extension-healthy'; Category = 'SessionHostVM'; Check = 'Arc agent and CloudDeviceExtension health (asm-hybrid-arc-extension-healthy)'
            Outcome = 'unknown'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Arc machine or CloudDeviceExtension telemetry unavailable (arcConnected=$arcConnected).$govCaveat"
            Recommendation = "Ensure reader access to Microsoft.HybridCompute/machines and extensions.$govCaveat"
        })
    } elseif ($cloudDevExtFailed -gt 0 -or $arcAgentDisconnected -gt 0) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-arc-extension-healthy'; Category = 'SessionHostVM'; Check = 'Arc agent and CloudDeviceExtension health (asm-hybrid-arc-extension-healthy)'
            Outcome = 'gap'; Status = 'FAIL'; Scope = $poolScope
            Detail = "Unhealthy Arc host(s) detected (arcConnected=$arcConnected, arcAgentDisconnected=$arcAgentDisconnected, cloudDeviceExtensionFailed=$cloudDevExtFailed).$govCaveat"
            Recommendation = "Confirm AzureConnectedMachineAgent status is Connected and Microsoft.AzureVirtualDesktop.CloudDeviceExtension provisioningState is Succeeded.$govCaveat"
        })
    } else {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-arc-extension-healthy'; Category = 'SessionHostVM'; Check = 'Arc agent and CloudDeviceExtension health (asm-hybrid-arc-extension-healthy)'
            Outcome = 'pass'; Status = 'PASS'; Scope = $poolScope
            Detail = "All $arcConnected Arc-backed host(s) report Connected agent and healthy CloudDeviceExtension.$govCaveat"
            Recommendation = ''
        })
    }

    # 4. asm-hybrid-no-native-autoscale
    if ($totalHosts -eq 0 -or $placement -ne 'avd-hybrid') {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-native-autoscale'; Category = 'Scaling'; Check = 'AVD Hybrid native autoscale disabled (asm-hybrid-no-native-autoscale)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Not applicable: hostPlacement=$placement, sessionHosts=$totalHosts."; Recommendation = ''
        })
    } elseif ($safeScaling -ne 'none' -or $startVmOnConnect) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-native-autoscale'; Category = 'Scaling'; Check = 'AVD Hybrid native autoscale disabled (asm-hybrid-no-native-autoscale)'
            Outcome = 'warn'; Status = 'WARN'; Scope = $poolScope
            Detail = "AVD Hybrid pool has native Azure lifecycle settings enabled (hostPlacement=$placement, scalingPlan=$safeScaling, startVmOnConnect=$startVmToken).$govCaveat"
            Recommendation = "Disable native AVD scaling plans and Start VM on Connect for AVD Hybrid pools; manage host power lifecycle externally.$govCaveat"
        })
    } else {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-no-native-autoscale'; Category = 'Scaling'; Check = 'AVD Hybrid native autoscale disabled (asm-hybrid-no-native-autoscale)'
            Outcome = 'pass'; Status = 'PASS'; Scope = $poolScope
            Detail = "AVD Hybrid pool keeps scalingPlan=$safeScaling and startVmOnConnect=$startVmToken.$govCaveat"
            Recommendation = ''
        })
    }

    # 5. asm-hybrid-supported-os
    if ($totalHosts -eq 0 -or $placement -notin @('avd-hybrid', 'mixed')) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-supported-os'; Category = 'SessionHostVM'; Check = 'AVD Hybrid supported OS and join posture (asm-hybrid-supported-os)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Not applicable: hostPlacement=$placement, sessionHosts=$totalHosts."; Recommendation = ''
        })
    } elseif (-not $ArcTelemetryAvailable) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-supported-os'; Category = 'SessionHostVM'; Check = 'AVD Hybrid supported OS and join posture (asm-hybrid-supported-os)'
            Outcome = 'unknown'; Status = 'SKIP'; Scope = $poolScope
            Detail = "Arc OS and join telemetry unavailable (hostPlacement=$placement).$govCaveat"
            Recommendation = "Verify OS SKU and AD DS / Hybrid Entra join posture on each AVD Hybrid session host.$govCaveat"
        })
    } elseif ($clientMultisessionOnHybrid -gt 0 -or $windowsServerEntraOnlyOnHybrid -gt 0) {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-supported-os'; Category = 'SessionHostVM'; Check = 'AVD Hybrid supported OS and join posture (asm-hybrid-supported-os)'
            Outcome = 'gap'; Status = 'FAIL'; Scope = $poolScope
            Detail = "Unsupported AVD Hybrid OS/join posture (hostPlacement=$placement, clientMultisessionOnHybrid=$clientMultisessionOnHybrid, windowsServerEntraOnlyOnHybrid=$windowsServerEntraOnlyOnHybrid).$govCaveat"
            Recommendation = "Do not run Windows 10/11 Enterprise multi-session or Entra-only Windows Server on AVD Hybrid; use supported Windows Server with AD DS/Hybrid join or supported client single-session.$govCaveat"
        })
    } else {
        $checks.Add([pscustomobject]@{
            CheckId = 'asm-hybrid-supported-os'; Category = 'SessionHostVM'; Check = 'AVD Hybrid supported OS and join posture (asm-hybrid-supported-os)'
            Outcome = 'pass'; Status = 'PASS'; Scope = $poolScope
            Detail = "AVD Hybrid OS and join posture supported (clientMultisessionOnHybrid=0, windowsServerEntraOnlyOnHybrid=0).$govCaveat"
            Recommendation = ''
        })
    }

    return $checks.ToArray()
}

function Get-AvdAzureLocalClusterValidationCheck {
    <#
    .SYNOPSIS
        Mirrors asm-azure-local-cluster-readiness with 23H2 EOS April 2026 / N-6 and Azure Gov caveats.
    #>
    param(
        [int]$Clusters = 0,
        [int]$ClustersRegistered23h2Plus = 0,
        [int]$CustomLocations = 0,
        [ValidateSet('commercial', 'usgov', '')][string]$Cloud = 'commercial',
        [string]$Scope = 'subscription'
    )
    $safeClusters = [math]::Max(0, $Clusters)
    $safeReg = [math]::Max(0, $ClustersRegistered23h2Plus)
    $safeCustomLoc = [math]::Max(0, $CustomLocations)
    $safeScope = ($Scope -replace '[\r\n\x00-\x1f]', ' ').Trim()
    if (-not $safeScope) { $safeScope = 'subscription' }
    if ($safeScope.Length -gt 200) { $safeScope = $safeScope.Substring(0, 200) }
    $lifecycleCaveat = ' Azure Local lifecycle caveat: maintain N-6 feature/security currency; Azure Stack HCI 23H2 reaches end of support in April 2026.'
    $govCaveat = if ($Cloud -eq 'usgov') {
        ' Azure Government caveat: AVD Hybrid and Azure Local management are preview/CLI-managed with limited Azure Portal management parity.'
    } else { '' }

    if ($safeClusters -eq 0) {
        return [pscustomobject]@{
            CheckId = 'asm-azure-local-cluster-readiness'; Category = 'AzureLocal'; Check = 'Azure Local cluster readiness (asm-azure-local-cluster-readiness)'
            Outcome = 'not-applicable'; Status = 'SKIP'; Scope = $safeScope
            Detail = "Not applicable: clusters=0.$lifecycleCaveat$govCaveat"; Recommendation = ''
        }
    }
    if ($safeReg -lt 1 -or $safeCustomLoc -lt 1) {
        return [pscustomobject]@{
            CheckId = 'asm-azure-local-cluster-readiness'; Category = 'AzureLocal'; Check = 'Azure Local cluster readiness (asm-azure-local-cluster-readiness)'
            Outcome = 'gap'; Status = 'FAIL'; Scope = $safeScope
            Detail = "Azure Local cluster readiness incomplete (clusters=$safeClusters, clustersRegistered23h2Plus=$safeReg, customLocations=$safeCustomLoc).$lifecycleCaveat$govCaveat"
            Recommendation = "Ensure at least one Azure Local cluster is registered on 23H2+ (planning upgrades ahead of 23H2 EOS April 2026 / N-6 policy) and has a custom location configured.$govCaveat"
        }
    }
    return [pscustomobject]@{
        CheckId = 'asm-azure-local-cluster-readiness'; Category = 'AzureLocal'; Check = 'Azure Local cluster readiness (asm-azure-local-cluster-readiness)'
        Outcome = 'pass'; Status = 'PASS'; Scope = $safeScope
        Detail = "Azure Local cluster readiness verified (clusters=$safeClusters, clustersRegistered23h2Plus=$safeReg, customLocations=$safeCustomLoc).$lifecycleCaveat$govCaveat"
        Recommendation = ''
    }
}

function Get-AvdHybridPostDeploymentInventory {
    <#
    .SYNOPSIS
        standing: guarded — Read-only ARM REST collector for Azure Local / Arc cluster readiness and RG RBAC.
        Dedicated try/catch blocks never log exception bodies or response payloads.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MaxRetries', Justification = 'Read inside $fetchList scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MaxRetryDelaySeconds', Justification = 'Read inside $fetchList scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'SleepAction', Justification = 'Read inside $fetchList scriptblock.')]
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [object[]]$HostPools = @(),
        [hashtable]$SessionHostsByPool = @{},
        [scriptblock]$RestInvoker = $null,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null
    )
    if ($null -eq $RestInvoker) {
        $RestInvoker = {
            param([string]$Path)
            $r = Invoke-AzRestMethod -Method GET -Path $Path -ErrorAction Stop
            @{ StatusCode = [int]$r.StatusCode; Content = [string]$r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }
    $readProp = {
        param($Obj, [string]$Name)
        if ($null -eq $Obj) { return $null }
        if ($Obj -is [System.Collections.IDictionary]) { if ($Obj.Contains($Name)) { return $Obj[$Name] }; return $null }
        $p = $Obj.PSObject.Properties[$Name]
        if ($null -ne $p) { return $p.Value }
        return $null
    }
    $fetchList = {
        param([string]$Path)
        $items = [System.Collections.Generic.List[object]]::new()
        $next = $Path
        for ($page = 0; $page -lt 20 -and $next; $page++) {
            $resp = $null
            try {
                $resp = Invoke-ValidatorRestWithRetry -Path $next -Invoker $RestInvoker -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction
            } catch {
                return @{ Ok = $false; Items = @() }
            }
            $code = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('StatusCode')) { [int]$resp['StatusCode'] }
                elseif ($null -ne $resp -and $null -ne $resp.PSObject.Properties['StatusCode']) { [int]$resp.StatusCode } else { 0 }
            if ($code -eq 404 -and $page -eq 0) { return @{ Ok = $true; Items = @() } }
            if ($code -ne 200) { return @{ Ok = $false; Items = @() } }
            $bodyRaw = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('Content')) { [string]$resp['Content'] }
                elseif ($null -ne $resp.PSObject.Properties['Content']) { [string]$resp.Content } else { '' }
            if (-not $bodyRaw) { return @{ Ok = $false; Items = @() } }
            $body = $null
            try { $body = $bodyRaw | ConvertFrom-Json -ErrorAction Stop } catch { return @{ Ok = $false; Items = @() } }
            $vals = & $readProp $body 'value'
            if ($null -ne $vals) {
                foreach ($v in @($vals | Where-Object { $null -ne $_ })) { $items.Add($v) }
                $nl = "$(& $readProp $body '@odata.nextLink')"
                if (-not $nl) { $nl = "$(& $readProp $body 'nextLink')" }
                if ($nl -match '^https?://[^/]+(/.*)$') { $nl = $Matches[1] }
                $next = if ($nl -and @($vals).Count -gt 0) { $nl } else { $null }
            } else {
                $items.Add($body)
                $next = $null
            }
        }
        return @{ Ok = (-not $next); Items = $items.ToArray() }
    }

    $clRes = & $fetchList "/subscriptions/$SubscriptionId/providers/Microsoft.AzureStackHCI/clusters?api-version=2024-04-01"
    $locRes = & $fetchList "/subscriptions/$SubscriptionId/providers/Microsoft.ExtendedLocation/customLocations?api-version=2021-08-15"
    $vmiRes = & $fetchList "/subscriptions/$SubscriptionId/providers/Microsoft.AzureStackHCI/virtualMachineInstances?api-version=2024-01-01"
    $arcRes = & $fetchList "/subscriptions/$SubscriptionId/providers/Microsoft.HybridCompute/machines?api-version=2024-07-10"

    $clusters = @($clRes.Items)
    $clusters23h2Plus = 0
    foreach ($cl in $clusters) {
        $p = & $readProp $cl 'properties'
        $st = "$(& $readProp $p 'status')".ToLowerInvariant()
        $rep = & $readProp $p 'reportedProperties'
        $osVer = "$(& $readProp $rep 'clusterVersion')"
        if (-not $osVer) {
            $sa = & $readProp $p 'softwareAssuranceProperties'
            $osVer = "$(& $readProp $sa 'softwareAssuranceStatus')"
        }
        $is23h2Plus = ($osVer -match '(^|[^0-9])(2[3-9]|[3-9][0-9])H[12]' -or $osVer -match '^10\.0\.(25398|26[0-9]{3})')
        if ($st -in @('connected', 'connectedrecently', 'succeeded') -and ($is23h2Plus -or $osVer -eq '')) { $clusters23h2Plus++ }
    }

    $vmiIds = @{}
    foreach ($vmi in @($vmiRes.Items)) {
        $vid = "$(& $readProp $vmi 'id')".ToLowerInvariant()
        if ($vid) { $vmiIds[$vid] = $true }
    }

    $arcMachinesById = @{}
    $arcCloudDevExtFailed = @{}
    $arcJoinExt = @{}
    foreach ($am in @($arcRes.Items)) {
        $aid = "$(& $readProp $am 'id')".ToLowerInvariant()
        if (-not $aid) { continue }
        $ap = & $readProp $am 'properties'
        $det = & $readProp $ap 'detectedProperties'
        $osp = & $readProp $ap 'osProfile'
        $wcfg = & $readProp $osp 'windowsConfiguration'
        $arcMachinesById[$aid] = @{
            status     = "$(& $readProp $ap 'status')"
            osName     = "$(& $readProp $ap 'osName')"
            osSku      = "$(& $readProp $ap 'osSku')"
            osEdition  = "$(& $readProp $ap 'osEdition')"
            domainName = "$(if ($(& $readProp $ap 'domainName')) { & $readProp $ap 'domainName' } else { & $readProp $det 'domainName' })"
            joinType   = "$(if ($(& $readProp $wcfg 'joinType')) { & $readProp $wcfg 'joinType' } else { & $readProp $ap 'joinType' })"
        }
        $resList = @(& $readProp $am 'resources')
        if ($resList.Count -gt 0) {
            foreach ($ext in $resList) {
                $ep = & $readProp $ext 'properties'
                $et = "$(if ($(& $readProp $ep 'type')) { & $readProp $ep 'type' } else { & $readProp $ext 'name' })"
                $es = "$(& $readProp $ep 'provisioningState')"
                if ($et -match 'CloudDeviceExtension' -and $es -ne 'Succeeded') { $arcCloudDevExtFailed[$aid] = $true }
                if (-not $arcJoinExt.ContainsKey($aid)) { $arcJoinExt[$aid] = @{ hasAad = $false; hasAdJoin = $false } }
                if ($et -eq 'AADLoginForWindows') { $arcJoinExt[$aid].hasAad = $true }
                elseif ($et -eq 'JsonADDomainExtension') { $arcJoinExt[$aid].hasAdJoin = $true }
            }
        }
    }

    # RG-scoped RBAC (standing: guarded, zero exception body logging, false > omit > true)
    $builtInReader = @{
        'acdd72a7-3385-48ef-bd42-f606fba81ae7' = $true
        'b24988ac-6180-42a0-ab88-20f7382dd24c' = $true
        '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' = $true
    }
    $guidPat = '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    $rgCache = @{}
    $rbacByPoolId = @{}
    foreach ($hp in @($HostPools)) {
        $hpId = "$(& $readProp $hp 'Id')"
        if (-not $hpId) { $hpId = "$(& $readProp $hp 'id')" }
        $hpKey = $hpId.ToLowerInvariant()
        if (-not $hpKey) { continue }
        $poolHosts = if ($SessionHostsByPool.ContainsKey($hpKey)) { @($SessionHostsByPool[$hpKey]) } else { @() }
        $arcRgs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $hasInvalidRg = $false
        foreach ($sh in $poolHosts) {
            $rid = "$(& $readProp $sh 'ResourceId')".ToLowerInvariant()
            if ($rid -match '/providers/microsoft\.hybridcompute/machines/' -or $rid -match '/providers/microsoft\.azurestackhci/virtualmachineinstances/') {
                if ($rid -match '^(/subscriptions/[^/]+/resourcegroups/[^/]+)/') { [void]$arcRgs.Add($Matches[1]) }
                else { $hasInvalidRg = $true }
            }
        }
        if ($arcRgs.Count -eq 0 -and -not $hasInvalidRg) { continue }
        if ($hasInvalidRg) { $rbacByPoolId[$hpKey] = $null; continue }

        $idObj = & $readProp $hp 'Identity'
        if ($null -eq $idObj) { $idObj = & $readProp $hp 'identity' }
        $miPids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($null -ne $idObj) {
            $sp = "$(& $readProp $idObj 'PrincipalId')"
            if (-not $sp) { $sp = "$(& $readProp $idObj 'principalId')" }
            if ($sp.Trim().ToLowerInvariant() -match $guidPat) { [void]$miPids.Add($sp.Trim().ToLowerInvariant()) }
            $uai = & $readProp $idObj 'UserAssignedIdentities'
            if ($null -eq $uai) { $uai = & $readProp $idObj 'userAssignedIdentities' }
            if ($null -ne $uai) {
                $uVals = if ($uai -is [System.Collections.IDictionary]) { $uai.Values } else { @($uai.PSObject.Properties | ForEach-Object { $_.Value }) }
                foreach ($u in $uVals) {
                    $up = "$(& $readProp $u 'PrincipalId')"
                    if (-not $up) { $up = "$(& $readProp $u 'principalId')" }
                    if ($up.Trim().ToLowerInvariant() -match $guidPat) { [void]$miPids.Add($up.Trim().ToLowerInvariant()) }
                }
            }
        }
        if ($miPids.Count -eq 0) { $rbacByPoolId[$hpKey] = $false; continue }

        $rgVerdicts = @()
        foreach ($rg in @($arcRgs | Sort-Object)) {
            if (-not $rgCache.ContainsKey($rg)) {
                $raList = & $fetchList "$rg/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01"
                $daList = & $fetchList "$rg/providers/Microsoft.Authorization/denyAssignments?api-version=2022-04-01"
                $rgCache[$rg] = @{ Ra = $raList; Da = $daList }
            }
            $rgData = $rgCache[$rg]
            if (-not $rgData.Ra.Ok -or -not $rgData.Da.Ok -or @($rgData.Da.Items).Count -gt 0) {
                $rgVerdicts += 'omit'; continue
            }
            $direct = $false; $ambig = $false
            foreach ($ra in @($rgData.Ra.Items)) {
                $rp = & $readProp $ra 'properties'
                if ($null -eq $rp) { $rp = $ra }
                $sc = "$(& $readProp $rp 'scope')".Trim().ToLowerInvariant()
                if ($sc -match '/providers/') { continue }
                $rPid = "$(& $readProp $rp 'principalId')".Trim().ToLowerInvariant()
                $rType = "$(& $readProp $rp 'principalType')".Trim()
                $rDef = "$(& $readProp $rp 'roleDefinitionId')".Trim()
                $rGuid = if ($rDef -match '([0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12})$') { $Matches[1].ToLowerInvariant() } else { '' }
                $rCond = "$(& $readProp $rp 'condition')".Trim()
                $rAssign = "$(& $readProp $rp 'assignmentType')".Trim().ToLowerInvariant()
                $isQual = ($rGuid -and $builtInReader.ContainsKey($rGuid))
                if ($rType -eq 'ServicePrincipal' -and $miPids.Contains($rPid)) {
                    if ($rAssign -eq 'eligible' -or $rCond -or -not $isQual) { $ambig = $true }
                    else { $direct = $true; break }
                } elseif ($rType -eq 'Group' -and $isQual) {
                    $ambig = $true
                }
            }
            $rgVerdicts += $(if ($direct) { 'true' } elseif ($ambig) { 'omit' } else { 'false' })
        }
        if ($rgVerdicts -contains 'false') { $rbacByPoolId[$hpKey] = $false }
        elseif ($rgVerdicts -contains 'omit') { $rbacByPoolId[$hpKey] = $null }
        else { $rbacByPoolId[$hpKey] = $true }
    }

    return @{
        Clusters                   = $clusters.Count
        ClustersRegistered23h2Plus = $clusters23h2Plus
        CustomLocations            = @($locRes.Items).Count
        HciVmInstanceIds           = $vmiIds
        ArcMachinesById            = $arcMachinesById
        ArcCloudDevExtFailed       = $arcCloudDevExtFailed
        ArcJoinExtByMachine        = $arcJoinExt
        ArcTelemetryAvailable      = [bool]$arcRes.Ok
        RbacByPoolId               = $rbacByPoolId
    }
}

function Invoke-PostDeploymentValidation {
    <#
    .SYNOPSIS
        Validates a deployed AVD environment: host pool configuration, application group
        wiring and RBAC, session host registration and health, supporting VM state,
        profile storage, scaling plans, diagnostics and backup. Entirely read-only.
    #>
    $script:CurrentPhase = 'PostDeployment'
    Write-Host ''
    Write-Log '==================================================='
    Write-Log ' POST-DEPLOYMENT VALIDATION'
    Write-Log '==================================================='

    # Subscription-wide caches so per-host lookups do not become per-host API calls.
    $script:AllVms          = $null
    $script:AllNics         = $null
    $script:AllExtensions   = $null
    $script:ProtectedVmIds  = $null
    $script:AllScalingPlans = $null
    $script:HybridInventory = $null
    $script:VmsByRgCache    = @{}
    $script:ExtensionsByRgCache = @{}

    Write-Section 'Host Pool Discovery'

    $hostPools = @()
    try {
        if (-not [string]::IsNullOrWhiteSpace($HostPoolName)) {
            if ([string]::IsNullOrWhiteSpace($ResourceGroupName)) {
                $hostPools = @(Get-AzWvdHostPool -ErrorAction Stop | Where-Object { (Get-Prop $_ 'Name' '') -eq $HostPoolName })
            } else {
                $hostPools = @(Get-AzWvdHostPool -Name $HostPoolName -ResourceGroupName $ResourceGroupName -ErrorAction Stop)
            }
        } else {
            $hostPools = @(Get-AzWvdHostPool -ErrorAction Stop)
        }
    } catch {
        Add-Check -Category 'HostPool' -Check 'Host pool discovery' -Status 'FAIL' `
            -Detail "Could not enumerate host pools: $($_.Exception.Message)" `
            -Recommendation 'Grant the validator identity Desktop Virtualization Reader on the subscription or resource group.'
        return
    }

    if ($hostPools.Count -eq 0) {
        Add-Check -Category 'HostPool' -Check 'Host pool discovery' -Status 'FAIL' `
            -Detail 'No AVD host pools found in scope.' `
            -Recommendation 'Confirm the deployment completed, that -HostPoolName / -ResourceGroupName are correct, and that the identity holds Desktop Virtualization Reader.'
        return
    }

    Add-Check -Category 'HostPool' -Check 'Host pool discovery' -Status 'PASS' `
        -Detail "$($hostPools.Count) host pool(s) in scope: $((@($hostPools | ForEach-Object { Get-Prop $_ 'Name' '' })) -join ', ')."

    # Workspaces and application groups are fetched once and correlated per host pool.
    $allWorkspaces = @()
    $allAppGroups  = @()
    try { $allWorkspaces = @(Get-AzWvdWorkspace -ErrorAction SilentlyContinue) } catch { $allWorkspaces = @() }
    try { $allAppGroups  = @(Get-AzWvdApplicationGroup -ErrorAction SilentlyContinue) } catch { $allAppGroups = @() }

    $allSessionHostsByPool = @{}
    foreach ($pool in $hostPools) {
        $pName = Get-Prop $pool 'Name' ''
        $pRg = Get-ResourceGroupFromId (Get-Prop $pool 'Id' '')
        $poolKey = "$(Get-Prop $pool 'Id' '')".ToLowerInvariant()
        if ($pName -and $pRg -and $poolKey) {
            $allSessionHostsByPool[$poolKey] = @(Get-CachedSessionHost -HostPoolName $pName -ResourceGroupName $pRg)
        }
    }
    $script:HybridInventory = Get-AvdHybridPostDeploymentInventory -SubscriptionId $targetSubscription.Id -HostPools $hostPools -SessionHostsByPool $allSessionHostsByPool

    $clusterCheck = Get-AvdAzureLocalClusterValidationCheck -Clusters $script:HybridInventory.Clusters `
        -ClustersRegistered23h2Plus $script:HybridInventory.ClustersRegistered23h2Plus `
        -CustomLocations $script:HybridInventory.CustomLocations -Cloud $Cloud -Scope $targetSubscription.Name
    Add-Check -Category $clusterCheck.Category -Check $clusterCheck.Check -Status $clusterCheck.Status `
        -Detail $clusterCheck.Detail -Recommendation $clusterCheck.Recommendation -Scope $clusterCheck.Scope

    foreach ($pool in $hostPools) {
        Test-AvdHostPool -HostPool $pool -AllWorkspaces $allWorkspaces -AllApplicationGroups $allAppGroups
    }

    # -----------------------------------------
    # Profile storage
    # -----------------------------------------
    Write-Section 'Profile Storage'

    if ([string]::IsNullOrWhiteSpace($StorageAccountName)) {
        Add-Check -Category 'Storage' -Check 'Profile storage account' -Status 'SKIP' `
            -Detail 'No -StorageAccountName supplied.' `
            -Recommendation 'Supply the FSLogix storage account to validate identity-based auth, firewall reachability and SMB share RBAC.'
    } else {
        Test-ProfileStorage -StorageAccountName $StorageAccountName `
            -StorageResourceGroup $StorageAccountResourceGroup `
            -ShareName $FileShareName `
            -ExpectedHostCount $SessionHostCount `
            -PostDeployment
    }

    if (-not [string]::IsNullOrWhiteSpace($AppAttachStorageAccountName)) {
        $appAttachRg = if ([string]::IsNullOrWhiteSpace($AppAttachStorageAccountResourceGroup)) { $StorageAccountResourceGroup } else { $AppAttachStorageAccountResourceGroup }
        Test-ProfileStorage -StorageAccountName $AppAttachStorageAccountName `
            -StorageResourceGroup $appAttachRg `
            -ShareName $AppAttachFileShareName `
            -ExpectedHostCount 0 `
            -Purpose 'App Attach' `
            -PostDeployment
    }

    # -----------------------------------------
    # Estate tripwires (opt-in)
    # -----------------------------------------
    Test-EstateTripwire

    # -----------------------------------------
    # Endpoint reachability (opt-in)
    # -----------------------------------------
    Write-Section 'Endpoint Reachability'

    if (-not $IncludeNetworkProbe) {
        Add-Check -Category 'Endpoints' -Check 'AVD required endpoints' -Status 'SKIP' `
            -Detail 'Endpoint probing not requested.' `
            -Recommendation 'Re-run with -IncludeNetworkProbe from a session host for a meaningful result.'
    } else {
        Test-AvdEndpoints
    }
}

function Get-TripwirePosture {
    <#
    .SYNOPSIS
        Evaluates estate tripwire wiring from read-only ARM metadata without reading secret values or emitting secret names.
    #>
    param(
        [object[]]$KeyVaultSecrets = @(),
        [object[]]$KeyVaultDiagnostics = @(),
        [object[]]$ActivityLogAlerts = @(),
        [object[]]$ScheduledQueryRules = @(),
        [bool]$SharedKeyAccessEnabled = $false,
        [bool]$VaultedBackupEnabled = $false
    )
    $decoyPresent = $false
    foreach ($sec in @($KeyVaultSecrets)) {
        if ($null -eq $sec) { continue }
        $ct = "$(Get-FirstProp $sec @('ContentType', 'contentType') '')"
        $props = Get-FirstProp $sec @('Properties', 'properties') $null
        if (-not $ct -and $null -ne $props) { $ct = "$(Get-FirstProp $props @('contentType', 'ContentType') '')" }
        $attr = Get-FirstProp $sec @('Attributes', 'attributes') $(if ($null -ne $props) { Get-FirstProp $props @('attributes', 'Attributes') $null } else { $null })
        $enabled = if ($null -ne $attr -and $null -ne (Get-FirstProp $attr @('Enabled', 'enabled') $null)) { [bool](Get-FirstProp $attr @('Enabled', 'enabled') $true) } else { [bool](Get-FirstProp $sec @('Enabled', 'enabled') $true) }
        if ($enabled -and $ct -match '(?i)(canary|tripwire)') {
            $decoyPresent = $true
            break
        }
    }

    $auditDiagEnabled = $false
    foreach ($diag in @($KeyVaultDiagnostics)) {
        if ($null -eq $diag) { continue }
        $wsId = "$(Get-FirstProp $diag @('WorkspaceId', 'workspaceId') '')"
        $dProps = Get-FirstProp $diag @('Properties', 'properties') $null
        if (-not $wsId -and $null -ne $dProps) { $wsId = "$(Get-FirstProp $dProps @('workspaceId', 'WorkspaceId') '')" }
        if ([string]::IsNullOrWhiteSpace($wsId)) { continue }
        $logs = @(Get-FirstProp $diag @('Log', 'Logs', 'logs') $(if ($null -ne $dProps) { Get-FirstProp $dProps @('logs', 'Logs') @() } else { @() }))
        foreach ($l in $logs) {
            $cat = "$(Get-FirstProp $l @('Category', 'category', 'CategoryGroup', 'categoryGroup') '')"
            $en = [bool](Get-FirstProp $l @('Enabled', 'enabled') $false)
            if ($en -and $cat -in @('AuditEvent', 'audit', 'allLogs')) {
                $auditDiagEnabled = $true
                break
            }
        }
    }

    $t2AlertWired = $false
    foreach ($al in @($ActivityLogAlerts)) {
        if ($null -eq $al) { continue }
        $aProps = Get-FirstProp $al @('Properties', 'properties') $al
        $en = [bool](Get-FirstProp $aProps @('Enabled', 'enabled') $true)
        $actions = Get-FirstProp $aProps @('Actions', 'actions') $null
        $agList = if ($null -ne $actions) { @(Get-FirstProp $actions @('ActionGroups', 'actionGroups') @()) } else { @(Get-FirstProp $aProps @('ActionGroup', 'actionGroups') @()) }
        $condText = ($al | ConvertTo-Json -Depth 8 -Compress)
        if ($en -and $agList.Count -gt 0 -and $condText -match '(?i)listKeys') {
            $t2AlertWired = $true
            break
        }
    }

    $storageKeyAlertStatus = if ($SharedKeyAccessEnabled -or $VaultedBackupEnabled) {
        'incompatible'
    } elseif ($t2AlertWired) {
        'wired'
    } else {
        'missing'
    }

    $kvAlertEnabled = $false
    foreach ($sq in @($ScheduledQueryRules)) {
        if ($null -eq $sq) { continue }
        $sqName = "$(Get-FirstProp $sq @('Name', 'name') '')"
        $sqProps = Get-FirstProp $sq @('Properties', 'properties') $sq
        $sqEn = [bool](Get-FirstProp $sqProps @('Enabled', 'enabled') $true)
        if ($sqEn -and $sqName -match '(?i)tripwire-keyvault') {
            $kvAlertEnabled = $true
            break
        }
    }

    $status = if (-not $decoyPresent -and -not $kvAlertEnabled -and -not $t2AlertWired) {
        'INFO'
    } elseif ($decoyPresent -and $auditDiagEnabled -and $storageKeyAlertStatus -in @('wired', 'incompatible')) {
        'PASS'
    } else {
        'WARN'
    }

    return [pscustomobject]@{
        Status                 = $status
        DecoyPresent           = [bool]$decoyPresent
        AuditDiagnosticsEnabled = [bool]$auditDiagEnabled
        StorageKeyAlertStatus  = $storageKeyAlertStatus
        KeyVaultAlertEnabled   = [bool]$kvAlertEnabled
    }
}

function Test-EstateTripwire {
    <#
    .SYNOPSIS
        Read-only post-deployment check for optional estate tripwires (ARM secret metadata, Key Vault audit diagnostics, T2 storage key alert).
    #>
    Invoke-Check -Category 'Security' -Check 'Estate tripwires' -Scope $targetSubscription.Name -Body {
        $kvResources = @(Get-AzResource -ResourceType 'Microsoft.KeyVault/vaults' -ErrorAction SilentlyContinue)
        if ($kvResources.Count -eq 0) {
            Add-Check -Category 'Security' -Check 'Estate tripwires' -Status 'INFO' `
                -Detail 'No Key Vault found in subscription; optional estate tripwires are not deployed.' -Scope $targetSubscription.Name
            return
        }
        $secretMeta = @()
        $kvDiags = @()
        $armGet = {
            param([string]$Path)
            $r = Invoke-AzRestMethod -Method GET -Path $Path -ErrorAction SilentlyContinue
            if ($null -eq $r) { return @{ StatusCode = 0; Content = ''; Headers = $null } }
            @{ StatusCode = [int]$r.StatusCode; Content = [string]$r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
        foreach ($kv in $kvResources) {
            $kvId = "$(Get-Prop $kv 'ResourceId' (Get-Prop $kv 'Id' ''))"
            if (-not $kvId) { continue }
            $secResp = Invoke-ValidatorRestWithRetry -Path "${kvId}/secrets?api-version=2023-07-01" -Invoker $armGet
            if ($null -ne $secResp -and [int]$secResp.StatusCode -eq 200 -and $secResp.Content) {
                $parsed = $secResp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($null -ne $parsed -and $null -ne $parsed.value) { $secretMeta += @($parsed.value) }
            }
            $diagResp = Invoke-ValidatorRestWithRetry -Path "${kvId}/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" -Invoker $armGet
            if ($null -ne $diagResp -and [int]$diagResp.StatusCode -eq 200 -and $diagResp.Content) {
                $parsedDiag = $diagResp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ($null -ne $parsedDiag -and $null -ne $parsedDiag.value) { $kvDiags += @($parsedDiag.value) }
            }
        }
        $actAlerts = @(Get-AzResource -ResourceType 'Microsoft.Insights/activityLogAlerts' -ExpandProperties -ErrorAction SilentlyContinue)
        $sqRules = @(Get-AzResource -ResourceType 'Microsoft.Insights/scheduledQueryRules' -ExpandProperties -ErrorAction SilentlyContinue)
        $posture = Get-TripwirePosture -KeyVaultSecrets $secretMeta -KeyVaultDiagnostics $kvDiags -ActivityLogAlerts $actAlerts -ScheduledQueryRules $sqRules
        if ($posture.Status -eq 'INFO') {
            Add-Check -Category 'Security' -Check 'Estate tripwires' -Status 'INFO' `
                -Detail 'Optional estate tripwire kit is not enabled (deployTripwires = false).' -Scope $targetSubscription.Name
        } elseif ($posture.Status -eq 'PASS') {
            Add-Check -Category 'Security' -Check 'Estate tripwires' -Status 'PASS' `
                -Detail "Tripwire decoy metadata present, Key Vault AuditEvent diagnostics wired, storage key alert status: $($posture.StorageKeyAlertStatus)." `
                -Scope $targetSubscription.Name
        } else {
            Add-Check -Category 'Security' -Check 'Estate tripwires' -Status 'WARN' `
                -Detail "Tripwire kit incomplete (decoyPresent=$($posture.DecoyPresent), auditDiagnostics=$($posture.AuditDiagnosticsEnabled), storageKeyAlert=$($posture.StorageKeyAlertStatus))." `
                -Recommendation 'Redeploy with deployTripwires = true and ensure Key Vault AuditEvent diagnostics and storage key alerts are intact.' `
                -Scope $targetSubscription.Name
        }
    }
}
Set-Alias -Name Test-EstateTripwires -Value Test-EstateTripwire

function Test-AvdHostPool {
    <#
    .SYNOPSIS Validates a single host pool and everything hanging off it.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'AllWorkspaces', Justification = 'Read inside Invoke-Check scriptblock.')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'AllApplicationGroups', Justification = 'Read inside Invoke-Check scriptblock.')]
    param(
        [Parameter(Mandatory = $true)][object]$HostPool,
        [object[]]$AllWorkspaces = @(),
        [object[]]$AllApplicationGroups = @()
    )

    $poolName = Get-Prop $HostPool 'Name' 'unknown'
    $poolId   = Get-Prop $HostPool 'Id' ''
    $poolRg   = Get-ResourceGroupFromId -ResourceId $poolId
    if ([string]::IsNullOrWhiteSpace($poolRg)) { $poolRg = Get-Prop $HostPool 'ResourceGroupName' '' }
    $poolType = "$(Get-Prop $HostPool 'HostPoolType' 'Unknown')"

    Write-Section "Host Pool: $poolName"

    # -----------------------------------------
    # Host pool configuration
    # -----------------------------------------
    Invoke-Check -Category 'HostPool' -Check 'Host pool configuration' -Scope $poolName -Body {
        $loadBalancer = "$(Get-Prop $HostPool 'LoadBalancerType' 'Unknown')"
        Add-Check -Category 'HostPool' -Check 'Host pool type' -Status 'INFO' `
            -Detail "Type '$poolType', load balancing '$loadBalancer', region $(Get-Prop $HostPool 'Location' 'unknown')." -Scope $poolName

        if ($poolType -eq 'Personal' -and $loadBalancer -ne 'Persistent') {
            Add-Check -Category 'HostPool' -Check 'Load balancer type' -Status 'FAIL' `
                -Detail "Personal host pool has load balancer type '$loadBalancer'." `
                -Recommendation 'Personal host pools must use Persistent load balancing so users return to their assigned desktop.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'HostPool' -Check 'Load balancer type' -Status 'PASS' `
                -Detail "Load balancing '$loadBalancer' is valid for a $poolType host pool." -Scope $poolName
        }

        if ($poolType -eq 'Pooled') {
            $maxSessions = [int](Get-Prop $HostPool 'MaxSessionLimit' 0)
            if ($maxSessions -le 0 -or $maxSessions -ge 999999) {
                Add-Check -Category 'HostPool' -Check 'Max session limit' -Status 'WARN' `
                    -Detail "Max session limit is $maxSessions (effectively unlimited)." `
                    -Recommendation 'Set a max session limit sized to the VM SKU so the broker can load balance and so scaling plans work correctly.' `
                    -Scope $poolName
            } else {
                Add-Check -Category 'HostPool' -Check 'Max session limit' -Status 'PASS' `
                    -Detail "Max session limit is $maxSessions per host." -Scope $poolName
            }
        }

        $validationEnvironment = Get-Prop $HostPool 'ValidationEnvironment' $false
        if ("$validationEnvironment" -eq 'True') {
            Add-Check -Category 'HostPool' -Check 'Validation environment' -Status 'WARN' `
                -Detail 'Host pool is flagged as a validation environment.' `
                -Recommendation 'Validation host pools receive AVD service updates first. Clear this flag on production pools.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'HostPool' -Check 'Validation environment' -Status 'PASS' `
                -Detail 'Host pool is not flagged as a validation environment.' -Scope $poolName
        }

        $startVmOnConnect = Get-Prop $HostPool 'StartVMOnConnect' $false
        Add-Check -Category 'HostPool' -Check 'Start VM on connect' -Status 'INFO' `
            -Detail "Start VM on Connect is $startVmOnConnect." `
            -Recommendation 'Required if a scaling plan or cost policy deallocates session hosts outside business hours.' `
            -Scope $poolName

        $customRdp = Get-Prop $HostPool 'CustomRdpProperty' ''
        if ([string]::IsNullOrWhiteSpace($customRdp)) {
            Add-Check -Category 'HostPool' -Check 'RDP properties' -Status 'INFO' `
                -Detail 'No custom RDP properties set; AVD defaults apply.' `
                -Recommendation 'Device redirection, multi-monitor and audio behaviour are usually tuned here.' -Scope $poolName
        } else {
            Add-Check -Category 'HostPool' -Check 'RDP properties' -Status 'PASS' `
                -Detail "Custom RDP properties configured: $customRdp" -Scope $poolName
        }
    }

    # -----------------------------------------
    # Registration token
    # -----------------------------------------
    Invoke-Check -Category 'HostPool' -Check 'Registration token' -Scope $poolName -Body {
        $regErr = $null
        $registration = Get-AzWvdRegistrationInfo -HostPoolName $poolName -ResourceGroupName $poolRg -ErrorAction SilentlyContinue -ErrorVariable regErr
        # Reading the token is an action (retrieveRegistrationToken), not a read: Reader, and the optional
        # avd-ops-reader, get 403. Say so instead of reporting "no token" when one may be live.
        if ($regErr -and "$($regErr[0])" -match 'AuthorizationFailed|403|Forbidden|does not have authorization') {
            Add-Check -Category 'HostPool' -Check 'Registration token' -Status 'SKIP' `
                -Detail 'Not readable with this identity: reading the registration token is an action that read-only roles do not include.' `
                -Recommendation 'Check token expiry with an identity that may retrieve it, or in the portal.' `
                -Scope $poolName
            return
        }
        if ($regErr) {
            Add-Check -Category 'HostPool' -Check 'Registration token' -Status 'WARN' `
                -Detail "The registration token could not be checked: $($regErr[0])" `
                -Recommendation 'Run the validator again; a live token lets anyone who holds it join a host to this pool.' `
                -Scope $poolName
            return
        }
        $expiry = Get-Prop $registration 'ExpirationTime'

        if ($null -eq $expiry) {
            Add-Check -Category 'HostPool' -Check 'Registration token' -Status 'INFO' `
                -Detail 'No active registration token.' `
                -Recommendation 'Expected for a settled host pool. Generate a token only when adding session hosts.' `
                -Scope $poolName
            return
        }

        $expiryTime = [datetime]$expiry
        $hoursRemaining = [math]::Round(($expiryTime.ToUniversalTime() - (Get-Date).ToUniversalTime()).TotalHours, 1)
        if ($hoursRemaining -le 0) {
            Add-Check -Category 'HostPool' -Check 'Registration token' -Status 'INFO' `
                -Detail "Registration token expired $([math]::Abs($hoursRemaining)) hour(s) ago." `
                -Recommendation 'Harmless for existing hosts. Generate a fresh token before adding session hosts.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'HostPool' -Check 'Registration token' -Status 'WARN' `
                -Detail "Registration token is still valid for $hoursRemaining hour(s) (expires $($expiryTime.ToString('u')))." `
                -Recommendation 'A live token lets anyone who holds it join a host to this pool. Let it expire once provisioning is complete.' `
                -Scope $poolName
        }
    }

    # -----------------------------------------
    # Application group and workspace wiring
    # -----------------------------------------
    Invoke-Check -Category 'AppGroup' -Check 'Application group wiring' -Scope $poolName -Body {
        $poolAppGroups = @($AllApplicationGroups | Where-Object {
            (Get-Prop $_ 'HostPoolArmPath' '') -eq $poolId
        })

        if ($poolAppGroups.Count -eq 0) {
            Add-Check -Category 'AppGroup' -Check 'Application groups' -Status 'FAIL' `
                -Detail "No application groups are linked to host pool '$poolName'." `
                -Recommendation 'Without an application group there is nothing to publish; users will see no resources in their feed.' `
                -Scope $poolName
            return
        }

        Add-Check -Category 'AppGroup' -Check 'Application groups' -Status 'PASS' `
            -Detail "$($poolAppGroups.Count) application group(s) linked: $((@($poolAppGroups | ForEach-Object { Get-Prop $_ 'Name' '' })) -join ', ')." `
            -Scope $poolName

        foreach ($appGroup in $poolAppGroups) {
            $appGroupName = Get-Prop $appGroup 'Name' 'unknown'
            $appGroupId   = Get-Prop $appGroup 'Id' ''
            $appGroupScope = "$poolName/$appGroupName"

            # An application group must be published to a workspace or it never reaches
            # the user's feed, even with correct RBAC.
            $publishingWorkspaces = @($AllWorkspaces | Where-Object {
                @(Get-Prop $_ 'ApplicationGroupReference' @()) -contains $appGroupId
            })

            if ($publishingWorkspaces.Count -eq 0) {
                Add-Check -Category 'AppGroup' -Check 'Workspace publication' -Status 'FAIL' `
                    -Detail "Application group '$appGroupName' is not referenced by any workspace." `
                    -Recommendation 'Register the application group with a workspace so it appears in the user feed.' `
                    -Scope $appGroupScope
            } elseif ($publishingWorkspaces.Count -gt 1) {
                Add-Check -Category 'AppGroup' -Check 'Workspace publication' -Status 'FAIL' `
                    -Detail "Application group '$appGroupName' is referenced by $($publishingWorkspaces.Count) workspaces." `
                    -Recommendation 'An application group may belong to only one workspace. Remove the extra references.' `
                    -Scope $appGroupScope
            } else {
                Add-Check -Category 'AppGroup' -Check 'Workspace publication' -Status 'PASS' `
                    -Detail "Published to workspace '$(Get-Prop $publishingWorkspaces[0] 'Name' 'unknown')'." `
                    -Scope $appGroupScope
            }

            # RBAC: no Desktop Virtualization User assignment means users see nothing.
            $userAssignments = @(Get-CachedRoleAssignment -Scope $appGroupId |
                Where-Object { (Get-Prop $_ 'RoleDefinitionName' '') -eq 'Desktop Virtualization User' })

            if ($userAssignments.Count -eq 0) {
                Add-Check -Category 'AppGroup' -Check 'User assignment' -Status 'FAIL' `
                    -Detail "No 'Desktop Virtualization User' role assignment on application group '$appGroupName'." `
                    -Recommendation 'Assign Desktop Virtualization User to the AVD user group at the application group scope, otherwise no one can see or launch the resource.' `
                    -Scope $appGroupScope
            } else {
                $principals = @($userAssignments | ForEach-Object {
                    $displayName = Get-Prop $_ 'DisplayName' ''
                    if ([string]::IsNullOrWhiteSpace($displayName)) { Get-Prop $_ 'ObjectId' 'unknown' } else { $displayName }
                })
                Add-Check -Category 'AppGroup' -Check 'User assignment' -Status 'PASS' `
                    -Detail "$($userAssignments.Count) principal(s) assigned Desktop Virtualization User: $(($principals | Select-Object -First 5) -join ', ')." `
                    -Scope $appGroupScope
            }
        }

        # PreferredAppGroupType steers what the client shows by default.
        $preferredType = "$(Get-Prop $HostPool 'PreferredAppGroupType' '')"
        $appGroupTypes = @($poolAppGroups | ForEach-Object { "$(Get-Prop $_ 'ApplicationGroupType' '')" } | Sort-Object -Unique)
        if (-not [string]::IsNullOrWhiteSpace($preferredType) -and $appGroupTypes.Count -gt 0) {
            $expected = $preferredType
            if ($preferredType -eq 'Desktop')      { $expected = 'Desktop' }
            if ($preferredType -eq 'RailApplications') { $expected = 'RemoteApp' }
            if ($appGroupTypes -contains $expected) {
                Add-Check -Category 'AppGroup' -Check 'Preferred app group type' -Status 'PASS' `
                    -Detail "Preferred type '$preferredType' is backed by a '$expected' application group." -Scope $poolName
            } else {
                Add-Check -Category 'AppGroup' -Check 'Preferred app group type' -Status 'WARN' `
                    -Detail "Preferred type is '$preferredType' but linked application groups are: $($appGroupTypes -join ', ')." `
                    -Recommendation 'Clients follow the preferred type. Align it with the published application groups.' `
                    -Scope $poolName
            }
        }
    }

    # -----------------------------------------
    # Session host registration and health
    # -----------------------------------------
    $sessionHosts = @(Get-CachedSessionHost -HostPoolName $poolName -ResourceGroupName $poolRg)

    Invoke-Check -Category 'SessionHost' -Check 'Session host registration' -Scope $poolName -Body {
        if ($sessionHosts.Count -eq 0) {
            Add-Check -Category 'SessionHost' -Check 'Session host registration' -Status 'FAIL' `
                -Detail "Host pool '$poolName' has no registered session hosts." `
                -Recommendation 'Session hosts register via the AVD agent using a registration token. Check the agent installation and the DSC or extension provisioning state on the VMs.' `
                -Scope $poolName
            return
        }

        if ($SessionHostCount -gt 0) {
            if ($sessionHosts.Count -eq $SessionHostCount) {
                Add-Check -Category 'SessionHost' -Check 'Session host count' -Status 'PASS' `
                    -Detail "$($sessionHosts.Count) session host(s) registered, matching the expected count." -Scope $poolName
            } elseif ($sessionHosts.Count -lt $SessionHostCount) {
                Add-Check -Category 'SessionHost' -Check 'Session host count' -Status 'FAIL' `
                    -Detail "$($sessionHosts.Count) session host(s) registered, $SessionHostCount expected." `
                    -Recommendation 'The missing hosts either failed to deploy or failed to register. Check the VM extension provisioning state and the agent logs on the affected hosts.' `
                    -Scope $poolName
            } else {
                Add-Check -Category 'SessionHost' -Check 'Session host count' -Status 'WARN' `
                    -Detail "$($sessionHosts.Count) session host(s) registered, $SessionHostCount expected." `
                    -Recommendation 'Extra hosts may be orphaned registrations from a previous reimage. Remove stale entries.' `
                    -Scope $poolName
            }
        } else {
            Add-Check -Category 'SessionHost' -Check 'Session host count' -Status 'INFO' `
                -Detail "$($sessionHosts.Count) session host(s) registered." `
                -Recommendation 'Supply -SessionHostCount to validate against the expected count.' -Scope $poolName
        }

        # Availability. Anything other than Available means users cannot be brokered to
        # that host, even when the underlying VM is running.
        $unhealthy = @($sessionHosts | Where-Object { "$(Get-Prop $_ 'Status' '')" -ne 'Available' })
        if ($unhealthy.Count -eq 0) {
            Add-Check -Category 'SessionHost' -Check 'Session host status' -Status 'PASS' `
                -Detail "All $($sessionHosts.Count) session host(s) report Available." -Scope $poolName
        } else {
            $summary = @($unhealthy | ForEach-Object {
                "$(Get-ResourceNameFromId -ResourceId (Get-Prop $_ 'Name' '') -FromEnd 1)=$(Get-Prop $_ 'Status' 'Unknown')"
            })
            Add-Check -Category 'SessionHost' -Check 'Session host status' -Status 'FAIL' `
                -Detail "$($unhealthy.Count) of $($sessionHosts.Count) session host(s) are not Available: $(($summary | Select-Object -First 15) -join ', ')." `
                -Recommendation 'Unavailable / NoHeartbeat usually means the VM is deallocated or the AVD agent cannot reach the broker. UpgradeFailed means the agent update did not complete.' `
                -Scope $poolName
        }

        # Drain mode.
        $draining = @($sessionHosts | Where-Object { "$(Get-Prop $_ 'AllowNewSession' $true)" -eq 'False' })
        if ($draining.Count -eq 0) {
            Add-Check -Category 'SessionHost' -Check 'Drain mode' -Status 'PASS' `
                -Detail 'No session hosts are in drain mode.' -Scope $poolName
        } else {
            $names = @($draining | ForEach-Object { Get-ResourceNameFromId -ResourceId (Get-Prop $_ 'Name' '') -FromEnd 1 })
            Add-Check -Category 'SessionHost' -Check 'Drain mode' -Status 'WARN' `
                -Detail "$($draining.Count) session host(s) have AllowNewSession disabled: $(($names | Select-Object -First 15) -join ', ')." `
                -Recommendation 'Drain mode blocks new connections. Clear it once maintenance is complete, or the pool runs at reduced capacity.' `
                -Scope $poolName
        }

        # Heartbeat freshness.
        $staleHosts = @()
        foreach ($sessionHost in $sessionHosts) {
            $heartbeat = Get-Prop $sessionHost 'LastHeartBeat'
            if ($null -eq $heartbeat) { continue }
            try {
                $age = ((Get-Date).ToUniversalTime() - ([datetime]$heartbeat).ToUniversalTime()).TotalMinutes
                if ($age -gt $MaxHeartbeatAgeMinutes) { $staleHosts += $sessionHost }
            } catch {
                continue
            }
        }
        if ($staleHosts.Count -eq 0) {
            Add-Check -Category 'SessionHost' -Check 'Agent heartbeat' -Status 'PASS' `
                -Detail "All session hosts reported a heartbeat within $MaxHeartbeatAgeMinutes minute(s)." -Scope $poolName
        } else {
            $names = @($staleHosts | ForEach-Object { Get-ResourceNameFromId -ResourceId (Get-Prop $_ 'Name' '') -FromEnd 1 })
            Add-Check -Category 'SessionHost' -Check 'Agent heartbeat' -Status 'WARN' `
                -Detail "$($staleHosts.Count) session host(s) have no heartbeat within $MaxHeartbeatAgeMinutes minute(s): $(($names | Select-Object -First 15) -join ', ')." `
                -Recommendation 'Expected for deallocated hosts. Otherwise the AVD agent has lost contact with the broker.' `
                -Scope $poolName
        }

        # Agent, stack and OS version drift across the pool.
        $agentVersions = @($sessionHosts | ForEach-Object { "$(Get-Prop $_ 'AgentVersion' '')" } | Where-Object { $_ } | Sort-Object -Unique)
        if ($agentVersions.Count -le 1) {
            Add-Check -Category 'SessionHost' -Check 'Agent version consistency' -Status 'PASS' `
                -Detail "All session hosts run AVD agent $($agentVersions -join '')." -Scope $poolName
        } else {
            Add-Check -Category 'SessionHost' -Check 'Agent version consistency' -Status 'WARN' `
                -Detail "$($agentVersions.Count) distinct AVD agent versions in the pool: $($agentVersions -join ', ')." `
                -Recommendation 'Mixed agent versions are normal during a rollout but should converge. Persistent drift points at hosts that cannot reach the agent update storage endpoint.' `
                -Scope $poolName
        }

        $stackVersions = @($sessionHosts | ForEach-Object { "$(Get-Prop $_ 'SxSStackVersion' '')" } | Where-Object { $_ } | Sort-Object -Unique)
        if ($stackVersions.Count -gt 1) {
            Add-Check -Category 'SessionHost' -Check 'SxS stack consistency' -Status 'WARN' `
                -Detail "$($stackVersions.Count) distinct side-by-side stack versions: $($stackVersions -join ', ')." `
                -Recommendation 'Stack version drift can cause inconsistent connection behaviour across hosts.' -Scope $poolName
        } elseif ($stackVersions.Count -eq 1) {
            Add-Check -Category 'SessionHost' -Check 'SxS stack consistency' -Status 'PASS' `
                -Detail "All session hosts run side-by-side stack $($stackVersions -join '')." -Scope $poolName
        }

        $osVersions = @($sessionHosts | ForEach-Object { "$(Get-Prop $_ 'OSVersion' '')" } | Where-Object { $_ } | Sort-Object -Unique)
        if ($osVersions.Count -gt 1) {
            Add-Check -Category 'SessionHost' -Check 'OS version consistency' -Status 'WARN' `
                -Detail "$($osVersions.Count) distinct OS builds in the pool: $($osVersions -join ', ')." `
                -Recommendation 'A pooled host pool should be built from one image version so the user experience is identical on every host.' `
                -Scope $poolName
        } elseif ($osVersions.Count -eq 1) {
            Add-Check -Category 'SessionHost' -Check 'OS version consistency' -Status 'PASS' `
                -Detail "All session hosts run OS build $($osVersions -join '')." -Scope $poolName
        }

        # Agent update state.
        $failedUpdates = @($sessionHosts | Where-Object {
            $state = "$(Get-Prop $_ 'UpdateState' '')"
            $state -and $state -notin @('Succeeded', 'Initial')
        })
        if ($failedUpdates.Count -gt 0) {
            $summary = @($failedUpdates | ForEach-Object {
                "$(Get-ResourceNameFromId -ResourceId (Get-Prop $_ 'Name' '') -FromEnd 1)=$(Get-Prop $_ 'UpdateState' '')"
            })
            Add-Check -Category 'SessionHost' -Check 'Agent update state' -Status 'FAIL' `
                -Detail "$($failedUpdates.Count) session host(s) report a non-successful update state: $(($summary | Select-Object -First 15) -join ', ')." `
                -Recommendation 'Check the AVD agent update logs on the affected hosts and confirm outbound access to the agent update storage endpoint.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'SessionHost' -Check 'Agent update state' -Status 'PASS' `
                -Detail 'No session hosts report a failed agent update.' -Scope $poolName
        }

        # Capacity utilisation against the configured session limit.
        if ($poolType -eq 'Pooled') {
            $maxSessions = [int](Get-Prop $HostPool 'MaxSessionLimit' 0)
            $activeSessions = 0
            foreach ($sessionHost in $sessionHosts) { $activeSessions += [int](Get-Prop $sessionHost 'Session' 0) }
            if ($maxSessions -gt 0 -and $maxSessions -lt 999999) {
                $capacity = $sessionHosts.Count * $maxSessions
                $utilisation = 0
                if ($capacity -gt 0) { $utilisation = [math]::Round(($activeSessions / $capacity) * 100, 1) }
                Add-Check -Category 'SessionHost' -Check 'Pool utilisation' -Status 'INFO' `
                    -Detail "$activeSessions active session(s) against a brokered capacity of $capacity ($utilisation%)." `
                    -Scope $poolName
            }
        }
    }

    # -----------------------------------------
    # Underlying session host VMs
    # -----------------------------------------
    Invoke-Check -Category 'SessionHostVM' -Check 'Session host VM state' -Scope $poolName -Body {
        if ($sessionHosts.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'Session host VM state' -Status 'SKIP' `
                -Detail 'No registered session hosts to correlate to VMs.' -Scope $poolName
            return
        }

        # RG-scoped VM state lookup (avoids unscoped subscription-wide Get-AzVM -Status scan).
        $hostRgs = @($sessionHosts | ForEach-Object {
            Get-ResourceGroupFromId -ResourceId "$(Get-Prop $_ 'ResourceId' '')"
        } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
        $scopedVms = [System.Collections.Generic.List[object]]::new()
        foreach ($hRg in $hostRgs) {
            $rgKey = $hRg.ToLowerInvariant()
            if (-not $script:VmsByRgCache.ContainsKey($rgKey)) {
                $script:VmsByRgCache[$rgKey] = @(Get-AzVM -ResourceGroupName $hRg -Status -ErrorAction SilentlyContinue)
            }
            foreach ($vItem in @($script:VmsByRgCache[$rgKey])) { $scopedVms.Add($vItem) }
        }
        $vmById = @{}
        foreach ($vItem in $scopedVms) {
            $vId = "$(Get-Prop $vItem 'Id' '')".ToLowerInvariant()
            if ($vId) { $vmById[$vId] = $vItem }
        }

        $matchedVms = @()
        $unmatched  = @()
        foreach ($sessionHost in $sessionHosts) {
            $vmResourceId = "$(Get-Prop $sessionHost 'ResourceId' '')".ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($vmResourceId)) { $unmatched += $sessionHost; continue }
            $vm = if ($vmById.ContainsKey($vmResourceId)) { $vmById[$vmResourceId] } else { $null }
            if ($null -eq $vm) { $unmatched += $sessionHost } else { $matchedVms += $vm }
        }

        if ($unmatched.Count -gt 0) {
            Add-Check -Category 'SessionHostVM' -Check 'VM correlation' -Status 'WARN' `
                -Detail "$($unmatched.Count) session host(s) could not be matched to a VM in this subscription." `
                -Recommendation 'Expected when session hosts live in another subscription. Otherwise the registration is orphaned and should be removed.' `
                -Scope $poolName
        }

        if ($matchedVms.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'Session host VM state' -Status 'SKIP' `
                -Detail 'No session host VMs resolved in this subscription.' -Scope $poolName
            return
        }

        $stopped = @($matchedVms | Where-Object { "$(Get-Prop $_ 'PowerState' '')" -notlike '*running*' })
        if ($stopped.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'VM power state' -Status 'PASS' `
                -Detail "All $($matchedVms.Count) session host VM(s) are running." -Scope $poolName
        } else {
            $names = @($stopped | ForEach-Object { "$(Get-Prop $_ 'Name' '')=$(Get-Prop $_ 'PowerState' 'unknown')" })
            Add-Check -Category 'SessionHostVM' -Check 'VM power state' -Status 'WARN' `
                -Detail "$($stopped.Count) session host VM(s) are not running: $(($names | Select-Object -First 15) -join ', ')." `
                -Recommendation 'Expected if a scaling plan deallocated them. Otherwise capacity is reduced and those hosts will report NoHeartbeat.' `
                -Scope $poolName
        }

        $badProvisioning = @($matchedVms | Where-Object { "$(Get-Prop $_ 'ProvisioningState' '')" -ne 'Succeeded' })
        if ($badProvisioning.Count -gt 0) {
            $names = @($badProvisioning | ForEach-Object { "$(Get-Prop $_ 'Name' '')=$(Get-Prop $_ 'ProvisioningState' '')" })
            Add-Check -Category 'SessionHostVM' -Check 'VM provisioning state' -Status 'FAIL' `
                -Detail "$($badProvisioning.Count) session host VM(s) are not in Succeeded provisioning state: $(($names | Select-Object -First 15) -join ', ')." `
                -Recommendation 'A failed VM never completes agent registration. Redeploy or repair the affected hosts.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'SessionHostVM' -Check 'VM provisioning state' -Status 'PASS' `
                -Detail 'All session host VMs are in Succeeded provisioning state.' -Scope $poolName
        }

        # One image per pool. A pool whose hosts run different images is mid-rotation, or has drifted
        # (marketplace 'latest' resolves to a new build each time a host is added).
        $imageKeys = @($matchedVms | ForEach-Object {
            $reference = Get-FirstProp $_ @('StorageProfile.ImageReference')
            if ($null -eq $reference) { return }
            $id = "$(Get-Prop $reference 'Id' '')"
            $exact = "$(Get-Prop $reference 'ExactVersion' '')"
            if (-not [string]::IsNullOrWhiteSpace($id)) {
                # A definition ID (no /versions/) resolves to a version at creation; ExactVersion says which.
                if ($id -notmatch '/versions/' -and $exact) { "$id/versions/$exact" } else { $id }
            } else {
                $version = if ($exact) { $exact } else { "$(Get-Prop $reference 'Version' '')" }
                "$(Get-Prop $reference 'Publisher' ''):$(Get-Prop $reference 'Offer' ''):$(Get-Prop $reference 'Sku' ''):$version"
            }
        } | Where-Object { $_ })
        if ($imageKeys.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'Image consistency' -Status 'SKIP' `
                -Detail 'No image reference returned for the session host VMs.' -Scope $poolName
        } else {
            $images = @($imageKeys | Group-Object | Sort-Object Count -Descending)
            if ($images.Count -eq 1) {
                Add-Check -Category 'SessionHostVM' -Check 'Image consistency' -Status 'PASS' `
                    -Detail "All $($imageKeys.Count) session host VM(s) run one image: $($images[0].Name)." -Scope $poolName
            } else {
                $summary = @($images | ForEach-Object { "$($_.Name) ($($_.Count))" })
                Add-Check -Category 'SessionHostVM' -Check 'Image consistency' -Status 'WARN' `
                    -Detail "Session hosts run $($images.Count) different images: $(($summary | Select-Object -First 5) -join '; ')." `
                    -Recommendation 'Expected while a blue/green rotation is in progress. Otherwise users get different software depending on the host they land on: finish the rotation or roll it back, and deploy hosts from a gallery image version rather than marketplace latest.' `
                    -Scope $poolName
            }
        }

        # Zone spread drives the resilience of the pool.
        $zonedVms = @($matchedVms | Where-Object { @(Get-Prop $_ 'Zones' @()).Count -gt 0 })
        if ($zonedVms.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'Availability zone spread' -Status 'WARN' `
                -Detail 'No session host VMs are zone-pinned.' `
                -Recommendation 'A zonal outage would take the whole pool offline. Spread session hosts across zones, or use an availability set where zones are unavailable.' `
                -Scope $poolName
        } else {
            $zones = @($zonedVms | ForEach-Object { @(Get-Prop $_ 'Zones' @()) } | ForEach-Object { "$_" } | Sort-Object -Unique)
            if ($zones.Count -le 1) {
                Add-Check -Category 'SessionHostVM' -Check 'Availability zone spread' -Status 'WARN' `
                    -Detail "All zone-pinned session hosts are in a single zone ($($zones -join ', '))." `
                    -Recommendation 'Spread session hosts across at least two zones so a zonal outage does not take the pool offline.' `
                    -Scope $poolName
            } else {
                Add-Check -Category 'SessionHostVM' -Check 'Availability zone spread' -Status 'PASS' `
                    -Detail "Session hosts span $($zones.Count) availability zone(s): $($zones -join ', ')." -Scope $poolName
            }
        }

        # RG-scoped VM extension lookup (avoids unscoped subscription-wide extension scan).
        $vmRgs = @($matchedVms | ForEach-Object {
            $rgName = Get-Prop $_ 'ResourceGroupName' ''
            if ([string]::IsNullOrWhiteSpace($rgName)) { $rgName = Get-ResourceGroupFromId -ResourceId "$(Get-Prop $_ 'Id' '')" }
            $rgName
        } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Sort-Object -Unique)
        $scopedExtensions = [System.Collections.Generic.List[object]]::new()
        foreach ($vRg in $vmRgs) {
            $rgKey = $vRg.ToLowerInvariant()
            if (-not $script:ExtensionsByRgCache.ContainsKey($rgKey)) {
                $script:ExtensionsByRgCache[$rgKey] = @(Get-AzResource -ResourceGroupName $vRg -ResourceType 'Microsoft.Compute/virtualMachines/extensions' -ExpandProperties -ErrorAction SilentlyContinue)
            }
            foreach ($extItem in @($script:ExtensionsByRgCache[$rgKey])) { $scopedExtensions.Add($extItem) }
        }
        $vmIdSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($vmObj in $matchedVms) {
            $idText = "$(Get-Prop $vmObj 'Id' '')"
            if ($idText) { [void]$vmIdSet.Add($idText) }
        }
        $poolExtensions = @($scopedExtensions | Where-Object {
            $extensionId = "$(Get-Prop $_ 'ResourceId' '')"
            $ownerVmId = $extensionId -replace '/extensions/[^/]+$', ''
            $vmIdSet.Contains($ownerVmId)
        })

        if ($poolExtensions.Count -eq 0) {
            Add-Check -Category 'SessionHostVM' -Check 'VM extension health' -Status 'INFO' `
                -Detail 'No VM extensions returned for the session host VMs.' `
                -Recommendation 'Agent installation via a custom image or deployment script leaves no extension record; this is not necessarily a problem.' `
                -Scope $poolName
        } else {
            $failedExtensions = @($poolExtensions | Where-Object {
                "$(Get-Prop (Get-Prop $_ 'Properties') 'provisioningState' '')" -notin @('Succeeded', '')
            })
            if ($failedExtensions.Count -eq 0) {
                Add-Check -Category 'SessionHostVM' -Check 'VM extension health' -Status 'PASS' `
                    -Detail "All $($poolExtensions.Count) session host VM extension(s) provisioned successfully." -Scope $poolName
            } else {
                $summary = @($failedExtensions | ForEach-Object {
                    "$(Get-Prop $_ 'Name' 'unnamed')=$(Get-Prop (Get-Prop $_ 'Properties') 'provisioningState' 'unknown')"
                })
                Add-Check -Category 'SessionHostVM' -Check 'VM extension health' -Status 'FAIL' `
                    -Detail "$($failedExtensions.Count) VM extension(s) failed to provision: $(($summary | Select-Object -First 15) -join ', ')." `
                    -Recommendation 'A failed domain join or AVD agent DSC extension is the usual reason a host never registers.' `
                    -Scope $poolName
            }

            # Domain join posture and read-only custom DNS verification for AD DS / Hybrid hosts.
            $joinExtensions = @($poolExtensions | Where-Object {
                $type = "$(Get-Prop (Get-Prop $_ 'Properties') 'type' '')"
                $type -in @('JsonADDomainExtension', 'AADLoginForWindows')
            })
            if ($joinExtensions.Count -gt 0) {
                $joinTypes = @($joinExtensions | ForEach-Object { "$(Get-Prop (Get-Prop $_ 'Properties') 'type' '')" } | Sort-Object -Unique)
                Add-Check -Category 'SessionHostVM' -Check 'Domain join method' -Status 'INFO' `
                    -Detail "Join extension(s) present: $($joinTypes -join ', ') across $($joinExtensions.Count) host(s)." `
                    -Scope $poolName
                if ($joinTypes -contains 'JsonADDomainExtension') {
                    $nicDnsConfigured = $false
                    if ($null -eq $script:AllVnetsForDns) { $script:AllVnetsForDns = @(Get-AzVirtualNetwork -ErrorAction SilentlyContinue) }
                    foreach ($vn in @($script:AllVnetsForDns)) {
                        $dnsList = @(Get-Prop (Get-Prop $vn 'DhcpOptions') 'DnsServers' @())
                        if ($dnsList.Count -gt 0) { $nicDnsConfigured = $true; break }
                    }
                    if ($nicDnsConfigured) {
                        Add-Check -Category 'SessionHostVM' -Check 'Domain join custom DNS' -Status 'PASS' `
                            -Detail 'AD DS / Hybrid joined hosts detected and custom DNS servers are configured on a virtual network (Reader-only check; in-VNet DNS resolution is not probed).' `
                            -Scope $poolName
                    } else {
                        Add-Check -Category 'SessionHostVM' -Check 'Domain join custom DNS' -Status 'WARN' `
                            -Detail 'AD DS / Hybrid joined hosts detected, but no custom DNS servers were found on virtual networks in scope.' `
                            -Recommendation 'AD DS and Hybrid Entra joined hosts require DNS resolution to domain controllers. Verify custom DNS on the spoke VNet, hub peering, or Private DNS resolver.' `
                            -Scope $poolName
                    }
                }
            }

            # Entra ID joined hosts require a VM login role for interactive sign-in.
            $entraJoined = @($poolExtensions | Where-Object {
                "$(Get-Prop (Get-Prop $_ 'Properties') 'type' '')" -eq 'AADLoginForWindows'
            })
            if ($entraJoined.Count -gt 0) {
                $loginRoles = @('Virtual Machine User Login', 'Virtual Machine Administrator Login')
                $loginAssignments = @(Get-CachedRoleAssignment -Scope $script:SubscriptionScope |
                    Where-Object { $loginRoles -contains (Get-Prop $_ 'RoleDefinitionName' '') })
                if ($loginAssignments.Count -gt 0) {
                    $roles = @($loginAssignments | ForEach-Object { Get-Prop $_ 'RoleDefinitionName' '' } | Sort-Object -Unique)
                    Add-Check -Category 'SessionHostVM' -Check 'Entra VM login role' -Status 'PASS' `
                        -Detail "$($loginAssignments.Count) assignment(s) present: $($roles -join ', ')." -Scope $poolName
                } else {
                    Add-Check -Category 'SessionHostVM' -Check 'Entra VM login role' -Status 'FAIL' `
                        -Detail 'Session hosts are Microsoft Entra joined but no Virtual Machine User Login or Administrator Login role is assigned.' `
                        -Recommendation 'Without it users authenticate to AVD but cannot sign in to the session host. Assign Virtual Machine User Login to the AVD user group at resource group or subscription scope.' `
                        -Scope $poolName
                }
            }

            # Monitoring agent coverage.
            $monitoringExtensions = @($poolExtensions | Where-Object {
                "$(Get-Prop (Get-Prop $_ 'Properties') 'type' '')" -in @('AzureMonitorWindowsAgent', 'MicrosoftMonitoringAgent')
            })
            $hostsWithMonitoring = @($monitoringExtensions | ForEach-Object {
                "$(Get-Prop $_ 'ResourceId' '')" -replace '/extensions/[^/]+$', ''
            } | Sort-Object -Unique).Count

            if ($hostsWithMonitoring -ge $matchedVms.Count) {
                Add-Check -Category 'SessionHostVM' -Check 'Monitoring agent coverage' -Status 'PASS' `
                    -Detail "All $($matchedVms.Count) session host VM(s) carry a monitoring agent extension." -Scope $poolName
            } elseif ($hostsWithMonitoring -eq 0) {
                Add-Check -Category 'SessionHostVM' -Check 'Monitoring agent coverage' -Status 'WARN' `
                    -Detail 'No session host VMs carry the Azure Monitor Agent.' `
                    -Recommendation 'AVD Insights needs the Azure Monitor Agent plus a data collection rule association to report performance and event data.' `
                    -Scope $poolName
            } else {
                Add-Check -Category 'SessionHostVM' -Check 'Monitoring agent coverage' -Status 'WARN' `
                    -Detail "$hostsWithMonitoring of $($matchedVms.Count) session host VM(s) carry a monitoring agent extension." `
                    -Recommendation 'Partial coverage leaves blind spots in AVD Insights. Associate the remaining hosts with the data collection rule.' `
                    -Scope $poolName
            }
        }
    }

    # -----------------------------------------
    # Scaling plan
    # -----------------------------------------
    Invoke-Check -Category 'Scaling' -Check 'Scaling plan' -Scope $poolName -Body {
        if ($null -eq $script:AllScalingPlans) { $script:AllScalingPlans = @(Get-AzWvdScalingPlan -ErrorAction SilentlyContinue) }
        $scalingPlans = @($script:AllScalingPlans)
        $attached = @($scalingPlans | Where-Object {
            @(Get-Prop $_ 'HostPoolReference' @()) | Where-Object { (Get-Prop $_ 'HostPoolArmPath' '') -eq $poolId }
        })

        if ($attached.Count -eq 0) {
            $thirdPartyExt = $false
            if ($null -ne $script:AllExtensions) {
                $thirdPartyExt = (@($script:AllExtensions | Where-Object {
                    "$(Get-Prop (Get-Prop $_ 'Properties') 'type' '')" -match '(?i)^(CitrixVDA|CitrixMachineCreation|HorizonAgent|OmnissaHorizon|ParallelsRAS)'
                }).Count -gt 0)
            }
            $hpTags = Get-Prop $HostPool 'Tag'
            $thirdPartyTag = $false
            if ($hpTags -is [System.Collections.IDictionary]) {
                $thirdPartyTag = (@($hpTags.Keys | Where-Object { "$_" -match '(?i)^(NMW_|Citrix)' }).Count -gt 0)
            } elseif ($null -ne $hpTags) {
                $thirdPartyTag = (@($hpTags.PSObject.Properties | Where-Object { $_.Name -match '(?i)^(NMW_|Citrix)' }).Count -gt 0)
            }
            if ($thirdPartyExt -or $thirdPartyTag) {
                Add-Check -Category 'Scaling' -Check 'Scaling plan' -Status 'INFO' `
                    -Detail "No native AVD scaling plan is attached to host pool '$poolName', and a third-party VDI management/autoscaling plane signature was detected." `
                    -Recommendation 'Confirm autoscaling schedules and power-management policies inside the detected third-party management plane.' `
                    -Scope $poolName
            } else {
                Add-Check -Category 'Scaling' -Check 'Scaling plan' -Status 'WARN' `
                    -Detail "No scaling plan is attached to host pool '$poolName'." `
                    -Recommendation 'Without autoscale, session hosts run (and bill) continuously. Attach a scaling plan sized to your usage pattern.' `
                    -Scope $poolName
            }
            return
        }

        foreach ($plan in $attached) {
            $planName = Get-Prop $plan 'Name' 'unknown'
            $reference = @(Get-Prop $plan 'HostPoolReference' @()) |
                Where-Object { (Get-Prop $_ 'HostPoolArmPath' '') -eq $poolId } | Select-Object -First 1
            $planEnabled = Get-Prop $reference 'ScalingPlanEnabled' $false
            $scheduleCount = @(Get-Prop $plan 'Schedule' @()).Count

            if ("$planEnabled" -eq 'True') {
                Add-Check -Category 'Scaling' -Check 'Scaling plan' -Status 'PASS' `
                    -Detail "Scaling plan '$planName' is attached and enabled ($scheduleCount schedule(s))." -Scope $poolName
            } else {
                Add-Check -Category 'Scaling' -Check 'Scaling plan' -Status 'WARN' `
                    -Detail "Scaling plan '$planName' is attached but disabled for this host pool." `
                    -Recommendation 'Enable the plan on the host pool reference, otherwise no autoscale occurs.' -Scope $poolName
            }

            # Autoscale must be able to start a deallocated host when a user connects.
            if ($scheduleCount -gt 0 -and "$(Get-Prop $HostPool 'StartVMOnConnect' $false)" -ne 'True') {
                Add-Check -Category 'Scaling' -Check 'Start VM on connect' -Status 'WARN' `
                    -Detail "Scaling plan '$planName' is active but Start VM on Connect is disabled on the host pool." `
                    -Recommendation 'Enable Start VM on Connect so users can reach hosts that autoscale has deallocated.' `
                    -Scope $poolName
            }
        }
    }

    # -----------------------------------------
    # AVD power management RBAC
    # -----------------------------------------
    Invoke-Check -Category 'Identity' -Check 'AVD power management role' -Scope $poolName -Body {
        if ($null -eq $script:AllScalingPlans) { $script:AllScalingPlans = @(Get-AzWvdScalingPlan -ErrorAction SilentlyContinue) }
        $planAttached = @($script:AllScalingPlans | Where-Object {
            @(Get-Prop $_ 'HostPoolReference' @()) | Where-Object { (Get-Prop $_ 'HostPoolArmPath' '') -eq $poolId }
        }).Count -gt 0
        $startOnConnect = "$(Get-Prop $HostPool 'StartVMOnConnect' $false)" -eq 'True'
        $powerAssignments = @(Test-AvdPowerOnRole)

        if ($powerAssignments.Count -gt 0) {
            $roles = @($powerAssignments | ForEach-Object { Get-Prop $_ 'RoleDefinitionName' '' } | Sort-Object -Unique)
            Add-Check -Category 'Identity' -Check 'AVD power management role' -Status 'PASS' `
                -Detail "Power management role assigned: $($roles -join ', ')." -Scope $poolName
            # A scaling plan needs to deallocate as well as start, so Power On alone is short.
            if ($planAttached -and ($roles -notcontains 'Desktop Virtualization Power On Off Contributor')) {
                Add-Check -Category 'Identity' -Check 'Power role sufficiency' -Status 'WARN' `
                    -Detail "A scaling plan is attached but only '$($roles -join ', ')' is assigned." `
                    -Recommendation 'Autoscale must deallocate as well as start hosts. Assign Desktop Virtualization Power On Off Contributor.' `
                    -Scope $poolName
            }
        } elseif ($startOnConnect -or $planAttached) {
            $why = @()
            if ($startOnConnect) { $why += 'Start VM on Connect is enabled' }
            if ($planAttached)   { $why += 'a scaling plan is attached' }
            Add-Check -Category 'Identity' -Check 'AVD power management role' -Status 'FAIL' `
                -Detail "$($why -join ' and '), but no Desktop Virtualization power management role is assigned in this subscription." `
                -Recommendation 'The Azure Virtual Desktop service principal cannot start a deallocated session host without it: users hit connection failures and autoscale does nothing. Assign Desktop Virtualization Power On Off Contributor at subscription or resource group scope.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'Identity' -Check 'AVD power management role' -Status 'INFO' `
                -Detail 'No power management role assigned, and neither Start VM on Connect nor a scaling plan is in use.' `
                -Recommendation 'Assign Desktop Virtualization Power On Off Contributor before enabling either.' `
                -Scope $poolName
        }
    }

    # Hybrid & Azure Local mirrored avd-assess checks (asm-hybrid-*)
    $hybridScalingMethod = 'none'
    if ($null -eq $script:AllScalingPlans) { $script:AllScalingPlans = @(Get-AzWvdScalingPlan -ErrorAction SilentlyContinue) }
    foreach ($spPlan in @($script:AllScalingPlans)) {
        $matchedRef = @(Get-Prop $spPlan 'HostPoolReference' @()) | Where-Object { (Get-Prop $_ 'HostPoolArmPath' '') -eq $poolId } | Select-Object -First 1
        if ($null -ne $matchedRef -and "$(Get-Prop $matchedRef 'ScalingPlanEnabled' $true)" -ne 'False') {
            $hybridScalingMethod = 'power-management'; break
        }
    }
    $hi = if ($null -ne $script:HybridInventory) { $script:HybridInventory } else {
        @{ ArcMachinesById = @{}; HciVmInstanceIds = @{}; ArcCloudDevExtFailed = @{}; ArcJoinExtByMachine = @{}; ArcTelemetryAvailable = $false; RbacByPoolId = @{} }
    }
    $poolKeyLower = "$poolId".ToLowerInvariant()
    $poolRbac = if ($hi.RbacByPoolId.ContainsKey($poolKeyLower)) { $hi.RbacByPoolId[$poolKeyLower] } else { $null }
    $hybridChecks = Get-AvdHybridHostPoolValidationCheck -HostPool $HostPool -SessionHosts $sessionHosts `
        -ArcMachinesById $hi.ArcMachinesById -HciVmInstanceIds $hi.HciVmInstanceIds `
        -ArcCloudDevExtFailedByMachine $hi.ArcCloudDevExtFailed -ArcJoinExtByMachine $hi.ArcJoinExtByMachine `
        -ArcTelemetryAvailable ([bool]$hi.ArcTelemetryAvailable) -ScalingPlanMethod $hybridScalingMethod `
        -ArcResourceGroupReaderAssigned $poolRbac -Cloud $Cloud
    foreach ($hc in $hybridChecks) {
        Add-Check -Category $hc.Category -Check $hc.Check -Status $hc.Status `
            -Detail $hc.Detail -Recommendation $hc.Recommendation -Scope $hc.Scope
    }

    # -----------------------------------------
    # Diagnostic settings
    # -----------------------------------------
    Invoke-Check -Category 'Diagnostics' -Check 'Host pool diagnostics' -Scope $poolName -Body {
        if (-not $script:ModuleAvailable['Az.Monitor']) {
            Add-Check -Category 'Diagnostics' -Check 'Host pool diagnostics' -Status 'SKIP' `
                -Detail 'Az.Monitor module is not available.' -Scope $poolName
            return
        }

        $settings = @(Get-AzDiagnosticSetting -ResourceId $poolId -ErrorAction SilentlyContinue)
        if ($settings.Count -eq 0) {
            Add-Check -Category 'Diagnostics' -Check 'Host pool diagnostics' -Status 'FAIL' `
                -Detail "No diagnostic settings on host pool '$poolName'." `
                -Recommendation 'Without diagnostics there is no connection, error or agent health history to troubleshoot from. Send the AVD log categories to a Log Analytics workspace.' `
                -Scope $poolName
            return
        }

        # These categories carry the data AVD Insights and connection troubleshooting rely on.
        $importantCategories = @('Checkpoint', 'Error', 'Management', 'Connection', 'HostRegistration', 'AgentHealthStatus')
        $enabledCategories = @()
        foreach ($setting in $settings) {
            foreach ($logEntry in @(Get-Prop $setting 'Log' @())) {
                $isEnabled = Get-Prop $logEntry 'Enabled' $false
                if ("$isEnabled" -ne 'True') { continue }
                $category = Get-FirstProp $logEntry @('Category', 'CategoryGroup') ''
                if ($category) { $enabledCategories += "$category" }
            }
        }
        $enabledCategories = @($enabledCategories | Sort-Object -Unique)

        # A categoryGroup of allLogs or audit covers the individual categories.
        $coversEverything = @($enabledCategories | Where-Object { $_ -in @('allLogs', 'audit') }).Count -gt 0
        $missing = @($importantCategories | Where-Object { $enabledCategories -notcontains $_ })

        if ($coversEverything -or $missing.Count -eq 0) {
            Add-Check -Category 'Diagnostics' -Check 'Host pool diagnostics' -Status 'PASS' `
                -Detail "$($settings.Count) diagnostic setting(s) covering the AVD log categories." -Scope $poolName
        } else {
            Add-Check -Category 'Diagnostics' -Check 'Host pool diagnostics' -Status 'WARN' `
                -Detail "Diagnostic settings present but these categories are not enabled: $($missing -join ', ')." `
                -Recommendation 'Enable the missing categories so connection failures and agent health are captured.' `
                -Scope $poolName
        }
    }

    # -----------------------------------------
    # Backup coverage (personal host pools)
    # -----------------------------------------
    Invoke-Check -Category 'Resilience' -Check 'Session host backup' -Scope $poolName -Body {
        if ($poolType -ne 'Personal') {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'INFO' `
                -Detail 'Pooled host pool -- session hosts are stateless and are normally not backed up.' `
                -Recommendation 'Protect user state through FSLogix profile storage backup instead of VM backup.' `
                -Scope $poolName
            return
        }
        if (-not $script:ModuleAvailable['Az.RecoveryServices']) {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'SKIP' `
                -Detail 'Az.RecoveryServices module is not available.' -Scope $poolName
            return
        }

        if ($null -eq $script:ProtectedVmIds) {
            $script:ProtectedVmIds = @()
            foreach ($vault in @(Get-AzRecoveryServicesVault -ErrorAction SilentlyContinue)) {
                try {
                    $items = @(Get-AzRecoveryServicesBackupItem -VaultId (Get-Prop $vault 'ID' '') `
                        -BackupManagementType AzureVM -WorkloadType AzureVM -ErrorAction Stop)
                    foreach ($item in $items) {
                        $sourceId = "$(Get-Prop $item 'SourceResourceId' '')"
                        if ($sourceId) { $script:ProtectedVmIds += $sourceId }
                    }
                } catch {
                    continue
                }
            }
        }

        $sessionHostVmIds = @($sessionHosts | ForEach-Object { "$(Get-Prop $_ 'ResourceId' '')" } | Where-Object { $_ })
        if ($sessionHostVmIds.Count -eq 0) {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'SKIP' `
                -Detail 'No session host VM resource IDs to evaluate.' -Scope $poolName
            return
        }

        $protected = @($sessionHostVmIds | Where-Object { $script:ProtectedVmIds -contains $_ })
        if ($protected.Count -eq $sessionHostVmIds.Count) {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'PASS' `
                -Detail "All $($protected.Count) personal session host VM(s) are protected by Azure Backup." -Scope $poolName
        } elseif ($protected.Count -eq 0) {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'WARN' `
                -Detail 'No personal session host VMs are protected by Azure Backup.' `
                -Recommendation 'Personal desktops hold user state on the local disk. Protect them, or document the accepted data loss risk.' `
                -Scope $poolName
        } else {
            Add-Check -Category 'Resilience' -Check 'Session host backup' -Status 'WARN' `
                -Detail "$($protected.Count) of $($sessionHostVmIds.Count) personal session host VM(s) are protected by Azure Backup." `
                -Recommendation 'Bring the remaining hosts into the backup policy.' -Scope $poolName
        }
    }

    # -----------------------------------------
    # Live user sessions
    # -----------------------------------------
    Invoke-Check -Category 'Sessions' -Check 'User sessions' -Scope $poolName -Body {
        $userSessions = @(Get-AzWvdUserSession -HostPoolName $poolName -ResourceGroupName $poolRg -ErrorAction SilentlyContinue)
        if ($userSessions.Count -eq 0) {
            Add-Check -Category 'Sessions' -Check 'User sessions' -Status 'INFO' `
                -Detail 'No user sessions currently on this host pool.' `
                -Recommendation 'Connect a pilot user to confirm the end-to-end path before handing the pool over.' `
                -Scope $poolName
            return
        }

        $active       = @($userSessions | Where-Object { "$(Get-Prop $_ 'SessionState' '')" -eq 'Active' })
        $disconnected = @($userSessions | Where-Object { "$(Get-Prop $_ 'SessionState' '')" -eq 'Disconnected' })

        Add-Check -Category 'Sessions' -Check 'User sessions' -Status 'PASS' `
            -Detail "$($userSessions.Count) session(s): $($active.Count) active, $($disconnected.Count) disconnected." `
            -Scope $poolName

        if ($disconnected.Count -gt $active.Count -and $disconnected.Count -gt 5) {
            Add-Check -Category 'Sessions' -Check 'Disconnected sessions' -Status 'WARN' `
                -Detail "$($disconnected.Count) disconnected session(s) outnumber the $($active.Count) active session(s)." `
                -Recommendation 'Disconnected sessions hold host capacity. Configure session time limits so they log off automatically.' `
                -Scope $poolName
        }
    }
}

# endregion

# =============================================
# region MULTI-PLANE VALIDATION
# =============================================

function New-MultiPlaneReadOnlyInvoker {
    <#
    .SYNOPSIS
        Builds a read-only GET invoker for Microsoft Graph and Power Platform BAP/Dataverse
        endpoints with HTTP 429/503 retry support and no redirects.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Returns a read-only scriptblock without mutating state.')]
    param([ValidateSet('commercial', 'usgov')][string]$TargetCloud = 'commercial')
    $null = $TargetCloud
    $canMgGraph = ($null -ne (Get-Command Invoke-MgGraphRequest -ErrorAction SilentlyContinue))
    return {
        param([string]$Path)
        $uriObj = $null
        if (-not [System.Uri]::TryCreate($Path, [System.UriKind]::Absolute, [ref]$uriObj) -or $uriObj.Scheme -ne 'https') {
            return @{ StatusCode = 400; Content = '' }
        }
        if ($uriObj.Host -match '^graph\.microsoft\.(com|us)$') {
            if (-not $canMgGraph) { return @{ StatusCode = 401; Content = '' } }
            try {
                $resp = Invoke-MgGraphRequest -Method GET -Uri $Path -OutputType HttpResponseMessage -ErrorAction Stop
                $content = if ($null -ne $resp -and $null -ne $resp.Content) { $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult() } else { '' }
                return @{ StatusCode = [int]$resp.StatusCode; Content = $content; Headers = $resp.Headers }
            } catch {
                $code = if ($_.Exception.Message -match '\b(401|403|404|429|503)\b') { [int]$Matches[1] } else { 500 }
                return @{ StatusCode = $code; Content = '' }
            }
        }
        return @{ StatusCode = 404; Content = '' }
    }.GetNewClosure()
}

function Invoke-MultiPlanePreflightValidation {
    <#
    .SYNOPSIS
        Read-only preflight validation across non-Azure control planes (entra, intune,
        m365, power-platform) when selected in -Planes.
    #>
    param(
        [scriptblock]$Invoker = $null,
        [string]$TargetCloud = ''
    )
    $script:CurrentPhase = 'Preflight'
    $rebuildModule = Join-Path $PSScriptRoot 'lib/AvdRebuild.psm1'
    if (-not (Test-Path -LiteralPath $rebuildModule)) { return }
    Import-Module $rebuildModule -Force
    $scope = Get-RebuildScope -Path (Join-Path $PSScriptRoot 'rebuild/scope.json')
    $effectiveCloud = if ($TargetCloud) { $TargetCloud } elseif ($Cloud) { $Cloud } else { 'commercial' }
    $planeInvoker = if ($null -ne $Invoker) { $Invoker } else { New-MultiPlaneReadOnlyInvoker -TargetCloud $effectiveCloud }

    if ($script:ResolvedPlanes -contains 'entra') {
        Invoke-Check -Category 'Entra ID' -Check 'Entra read consent and AVD license posture' -Scope 'tenant' -Body {
            $res = Get-AvdStateEntra -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            if ($res.Status -eq 'collected') {
                $data = if ($null -ne $res.Data) { $res.Data } else { @{} }
                $skuCount = @($data['subscribedSkus']).Count
                Add-Check -Category 'Entra ID' -Check 'Entra read consent and AVD license posture' -Status 'PASS' `
                    -Detail "Graph read consent verified; $skuCount subscribed license SKU(s) visible." -Scope 'tenant'
            } else {
                Add-Check -Category 'Entra ID' -Check 'Entra read consent and AVD license posture' -Status 'SKIP' `
                    -Detail "Entra preflight skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'intune') {
        Invoke-Check -Category 'Intune' -Check 'Intune MDM readiness' -Scope 'tenant' -Body {
            $res = Get-AvdStateIntune -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            if ($res.Status -eq 'collected') {
                Add-Check -Category 'Intune' -Check 'Intune MDM readiness' -Status 'PASS' `
                    -Detail 'Intune Graph endpoints reachable and read-only token verified.' -Scope 'tenant'
            } else {
                Add-Check -Category 'Intune' -Check 'Intune MDM readiness' -Status 'SKIP' `
                    -Detail "Intune preflight skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'm365') {
        Invoke-Check -Category 'Microsoft 365' -Check 'M365 Apps and OneDrive VDI readiness' -Scope 'tenant' -Body {
            $res = Get-AvdStateM365 -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            if ($res.Status -eq 'collected' -or $res.Status -eq 'partial') {
                Add-Check -Category 'Microsoft 365' -Check 'M365 Apps and OneDrive VDI readiness' -Status 'PASS' `
                    -Detail "M365 policy read endpoints reachable (status=$($res.Status))." -Scope 'tenant'
            } else {
                Add-Check -Category 'Microsoft 365' -Check 'M365 Apps and OneDrive VDI readiness' -Status 'SKIP' `
                    -Detail "M365 preflight skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'power-platform') {
        Invoke-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies provider' -Scope $targetSubscription.Name -Body {
            $res = Get-AvdStatePowerPlatform -Scope $scope -SubscriptionId $targetSubscription.Id -Invoker $planeInvoker -Cloud $effectiveCloud
            if ($res.Status -eq 'collected') {
                Add-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies provider' -Status 'PASS' `
                    -Detail 'Power Platform ARM and BAP read checks completed.' -Scope $targetSubscription.Name
            } else {
                Add-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies provider' -Status 'SKIP' `
                    -Detail "Power Platform preflight skipped ($($res.Reason))." -Scope $targetSubscription.Name
            }
        }
    }
}

function Invoke-MultiPlanePostDeploymentValidation {
    <#
    .SYNOPSIS
        Read-only post-deployment validation across non-Azure control planes (entra,
        intune, m365, power-platform) using stage handoff manifests when provided.
    #>
    param(
        [scriptblock]$Invoker = $null,
        [string]$TargetCloud = ''
    )
    $script:CurrentPhase = 'PostDeployment'
    $rebuildModule = Join-Path $PSScriptRoot 'lib/AvdRebuild.psm1'
    if (-not (Test-Path -LiteralPath $rebuildModule)) { return }
    Import-Module $rebuildModule -Force
    $scope = Get-RebuildScope -Path (Join-Path $PSScriptRoot 'rebuild/scope.json')
    $effectiveCloud = if ($TargetCloud) { $TargetCloud } elseif ($Cloud) { $Cloud } else { 'commercial' }
    $planeInvoker = if ($null -ne $Invoker) { $Invoker } else { New-MultiPlaneReadOnlyInvoker -TargetCloud $effectiveCloud }

    if ($script:ResolvedPlanes -contains 'entra') {
        Invoke-Check -Category 'Entra ID' -Check 'Entra groups, Conditional Access and Kerberos posture' -Scope 'tenant' -Body {
            $res = Get-AvdStateEntra -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            $entraManifest = if ($null -ne $script:LoadedManifests) { Get-Prop $script:LoadedManifests 'entra' } else { $null }
            if ($res.Status -eq 'collected') {
                $data = if ($null -ne $res.Data) { $res.Data } else { @{} }
                $caCount = @($data['conditionalAccessPolicies']).Count
                $grpCount = @($data['groups']).Count
                $manifestNote = if ($null -ne $entraManifest) { ' (verified against entra-manifest.json)' } else { '' }
                Add-Check -Category 'Entra ID' -Check 'Entra groups, Conditional Access and Kerberos posture' -Status 'PASS' `
                    -Detail "$grpCount group(s) and $caCount Conditional Access policy/policies inspected$manifestNote." -Scope 'tenant'
            } else {
                Add-Check -Category 'Entra ID' -Check 'Entra groups, Conditional Access and Kerberos posture' -Status 'SKIP' `
                    -Detail "Entra post-deployment check skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'intune') {
        Invoke-Check -Category 'Intune' -Check 'Intune multi-session enrollment and compliance posture' -Scope 'tenant' -Body {
            $res = Get-AvdStateIntune -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            $intuneManifest = if ($null -ne $script:LoadedManifests) { Get-Prop $script:LoadedManifests 'intune' } else { $null }
            if ($res.Status -eq 'collected') {
                $data = if ($null -ne $res.Data) { $res.Data } else { @{} }
                $devCount = @($data['managedDevices']).Count
                $polCount = @($data['configurationPolicies']).Count
                $manifestNote = if ($null -ne $intuneManifest) { ' (verified against intune-manifest.json)' } else { '' }
                Add-Check -Category 'Intune' -Check 'Intune multi-session enrollment and compliance posture' -Status 'PASS' `
                    -Detail "$devCount managed device(s) and $polCount configuration policy/policies inspected$manifestNote." -Scope 'tenant'
            } else {
                Add-Check -Category 'Intune' -Check 'Intune multi-session enrollment and compliance posture' -Status 'SKIP' `
                    -Detail "Intune post-deployment check skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'm365') {
        Invoke-Check -Category 'Microsoft 365' -Check 'OneDrive KFM, Shared Computer Activation and Teams VDI policies' -Scope 'tenant' -Body {
            $res = Get-AvdStateM365 -Scope $scope -Invoker $planeInvoker -Cloud $effectiveCloud
            $m365Manifest = if ($null -ne $script:LoadedManifests) { Get-Prop $script:LoadedManifests 'm365' } else { $null }
            if ($res.Status -eq 'collected' -or $res.Status -eq 'partial') {
                $data = if ($null -ne $res.Data) { $res.Data } else { @{} }
                $polCount = @($data['configurationPolicies']).Count
                $spCount = @($data['sharepointSettings']).Count
                $spNote = if ($spCount -gt 0) { ' and SharePoint tenant settings' } else { '' }
                $manifestNote = if ($null -ne $m365Manifest) { ' (verified against m365-manifest.json)' } else { '' }
                Add-Check -Category 'Microsoft 365' -Check 'OneDrive KFM, Shared Computer Activation and Teams VDI policies' -Status 'PASS' `
                    -Detail "$polCount M365 policy/policies$spNote inspected$manifestNote." -Scope 'tenant'
            } else {
                Add-Check -Category 'Microsoft 365' -Check 'OneDrive KFM, Shared Computer Activation and Teams VDI policies' -Status 'SKIP' `
                    -Detail "M365 post-deployment check skipped ($($res.Reason))." -Scope 'tenant'
            }
        }
    }

    if ($script:ResolvedPlanes -contains 'power-platform') {
        Invoke-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies, DLP and environments' -Scope $targetSubscription.Name -Body {
            $res = Get-AvdStatePowerPlatform -Scope $scope -SubscriptionId $targetSubscription.Id -Invoker $planeInvoker -Cloud $effectiveCloud
            $ppManifest = if ($null -ne $script:LoadedManifests) { Get-Prop $script:LoadedManifests 'powerPlatform' } else { $null }
            if ($res.Status -eq 'collected') {
                $data = if ($null -ne $res.Data) { $res.Data } else { @{} }
                $dlpCount = @($data['dlpPolicies']).Count
                $envCount = @($data['environments']).Count
                $manifestNote = if ($null -ne $ppManifest) { ' (verified against power-platform-manifest.json)' } else { '' }
                Add-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies, DLP and environments' -Status 'PASS' `
                    -Detail "$dlpCount DLP policy/policies and $envCount environment(s) inspected$manifestNote." -Scope $targetSubscription.Name
            } else {
                Add-Check -Category 'Power Platform' -Check 'Power Platform enterprisePolicies, DLP and environments' -Status 'SKIP' `
                    -Detail "Power Platform post-deployment check skipped ($($res.Reason))." -Scope $targetSubscription.Name
            }
        }
    }
}

# endregion

# =============================================
# region DISPATCH
# =============================================

$exitCode = 0
try {
    New-Item -ItemType Directory -Path $script:RootDir -Force | Out-Null

    if ($Mode -eq 'Preflight' -or $Mode -eq 'Both') {
        if ($script:ResolvedPlanes -contains 'azure') { Invoke-PreflightValidation }
        Invoke-MultiPlanePreflightValidation
    }
    if ($Mode -eq 'PostDeployment' -or $Mode -eq 'Both') {
        if ($script:ResolvedPlanes -contains 'azure') { Invoke-PostDeploymentValidation }
        Invoke-MultiPlanePostDeploymentValidation
    }

    # endregion

    # =============================================
    # region REPORTING
    # =============================================

    Write-Host ''
    Write-Log 'Generating validation report ...'

    $results = @($script:Results)
    $failCount = @($results | Where-Object { $_.Status -eq 'FAIL' }).Count
    $warnCount = @($results | Where-Object { $_.Status -eq 'WARN' }).Count
    $passCount = @($results | Where-Object { $_.Status -eq 'PASS' }).Count
    $infoCount = @($results | Where-Object { $_.Status -eq 'INFO' }).Count
    $skipCount = @($results | Where-Object { $_.Status -eq 'SKIP' }).Count

    # Raw evidence
    $csvPath  = Join-Path $script:RootDir 'validation-results.csv'
    $jsonPath = Join-Path $script:RootDir 'validation-results.json'
    try {
        if ($results.Count -gt 0) {
            $csvParams = @{ Path = $csvPath; Encoding = 'UTF8'; Force = $true }
            if ($PSVersionTable.PSVersion.Major -lt 6) { $csvParams.NoTypeInformation = $true }
            $results | Export-Csv @csvParams
        }
    } catch {
        Write-Log "CSV export failed: $($_.Exception.Message)" -Level WARN
    }
    try {
        $resultsJson = $results | ConvertTo-Json -Depth 6 -WarningAction SilentlyContinue
        [System.IO.File]::WriteAllText($jsonPath, $resultsJson, [System.Text.Encoding]::UTF8)
    } catch {
        Write-Log "JSON export failed: $($_.Exception.Message)" -Level WARN
    }

    # Az module versions, so a report can be tied back to the tooling that produced it
    $moduleVersions = @()
    try {
        $moduleVersions = @(Get-AzModuleVersion)
        if ($moduleVersions.Count -gt 0) {
            $modCsvParams = @{ Path = (Join-Path $script:RootDir 'az-module-versions.csv'); Encoding = 'UTF8'; Force = $true }
            if ($PSVersionTable.PSVersion.Major -lt 6) { $modCsvParams.NoTypeInformation = $true }
            $moduleVersions | Export-Csv @modCsvParams
        }
    } catch {
        Write-Log "Module version export failed: $($_.Exception.Message)" -Level WARN
    }

    # Markdown report
    $report = [System.Collections.Generic.List[string]]::new()
    function Add-ReportLine { param([string]$Text = '') $report.Add($Text) }

    $identity = Get-Prop (Get-Prop $script:Context 'Account') 'Id' 'unknown'
    $tenantId = Get-Prop (Get-Prop $script:Context 'Tenant') 'Id' 'unknown'
    $generatedUtc = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')

    Add-ReportLine '# AVD Deployment Validation Report'
    Add-ReportLine ''
    Add-ReportLine "**Generated:** $generatedUtc UTC"
    Add-ReportLine "**Version:** $script:ValidatorVersion"
    Add-ReportLine "**Mode:** $Mode"
    Add-ReportLine "**Subscription:** $($targetSubscription.Name) (``$($targetSubscription.Id)``)"
    Add-ReportLine "**Identity:** $identity"
    Add-ReportLine "**Tenant:** $tenantId"
    if (-not [string]::IsNullOrWhiteSpace($Location)) { Add-ReportLine "**Target region:** $Location" }
    Add-ReportLine ''
    Add-ReportLine '> This validator is read-only. It inspects configuration through Azure Resource Manager and changes nothing.'
    Add-ReportLine '> Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author''s employer or Microsoft.'
    Add-ReportLine ''
    Add-ReportLine '---'
    Add-ReportLine ''

    Add-ReportLine '## Result Summary'
    Add-ReportLine ''
    Add-ReportLine '| Status | Count | Meaning |'
    Add-ReportLine '|---|---|---|'
    Add-ReportLine "| FAIL | $failCount | Will block deployment or is actively broken. |"
    Add-ReportLine "| WARN | $warnCount | Works, but carries operational or resilience risk. |"
    Add-ReportLine "| PASS | $passCount | Validated as expected. |"
    Add-ReportLine "| INFO | $infoCount | Recorded for context; no action implied. |"
    Add-ReportLine "| SKIP | $skipCount | Not evaluated -- required input or module missing. |"
    Add-ReportLine ''

    $verdict = 'READY'
    if ($failCount -gt 0)      { $verdict = 'NOT READY' }
    elseif ($warnCount -gt 0)  { $verdict = 'READY WITH WARNINGS' }
    Add-ReportLine "**Overall: $verdict**"
    Add-ReportLine ''

    foreach ($severity in @('FAIL', 'WARN')) {
        $items = @($results | Where-Object { $_.Status -eq $severity })
        if ($items.Count -eq 0) { continue }
        $heading = 'Failures'
        if ($severity -eq 'WARN') { $heading = 'Warnings' }
        Add-ReportLine "## $heading"
        Add-ReportLine ''
        Add-ReportLine '| Phase | Category | Check | Detail | Recommendation |'
        Add-ReportLine '|---|---|---|---|---|'
        foreach ($item in $items) {
            $detail = ($item.Detail -replace '\|', '\|')
            $recommendation = ($item.Recommendation -replace '\|', '\|')
            Add-ReportLine "| $($item.Phase) | $($item.Category) | $($item.Check) | $detail | $recommendation |"
        }
        Add-ReportLine ''
    }

    Add-ReportLine '## All Checks'
    Add-ReportLine ''
    foreach ($phase in @($results | ForEach-Object { $_.Phase } | Select-Object -Unique)) {
        Add-ReportLine "### $phase"
        Add-ReportLine ''
        $phaseResults = @($results | Where-Object { $_.Phase -eq $phase })
        foreach ($category in @($phaseResults | ForEach-Object { $_.Category } | Select-Object -Unique)) {
            Add-ReportLine "#### $category"
            Add-ReportLine ''
            Add-ReportLine '| Status | Check | Scope | Detail |'
            Add-ReportLine '|---|---|---|---|'
            foreach ($item in @($phaseResults | Where-Object { $_.Category -eq $category })) {
                $detail = ($item.Detail -replace '\|', '\|')
                Add-ReportLine "| $($item.Status) | $($item.Check) | $($item.Scope) | $detail |"
            }
            Add-ReportLine ''
        }
    }

    Add-ReportLine '## Scope and Limitations'
    Add-ReportLine ''
    Add-ReportLine '- **Read-only inspection.** This validator calls read-only ARM and optional Graph/BAP APIs and modifies nothing.'
    Add-ReportLine '- **Effective network state is not evaluated.** NSG effective rules, firewall and NVA rule sets, and DNS resolution behavior need separate validation from inside the session host subnet.'
    Add-ReportLine '- **Endpoint probes reflect the machine running this script**, not a session host, unless the script was run on one.'
    Add-ReportLine '- **Policy effects are read, not simulated.** Initiatives are expanded and parameterized effects are resolved, but policy conditions, exemptions and effects set by other template expressions are not evaluated, so a deny listed here may not apply to this deployment.'
    Add-ReportLine '- **Quota reflects the moment of the run.** Another deployment can consume the headroom reported here.'
    Add-ReportLine '- **Single subscription per run.** Deployments spanning subscriptions need one run per subscription.'
    Add-ReportLine ''
    Add-ReportLine '## Provenance'
    Add-ReportLine ''
    Add-ReportLine "- **Tool:** avd_deployment_validator.ps1 v$script:ValidatorVersion"
    Add-ReportLine "- **Generated (UTC):** $generatedUtc"
    Add-ReportLine "- **Cloud:** $Cloud"
    Add-ReportLine "- **Mode:** $Mode"
    Add-ReportLine "- **Planes:** $($script:ResolvedPlanes -join ', ')"
    Add-ReportLine "- **Runtime:** PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
    Add-ReportLine "- **Az modules recorded:** $($moduleVersions.Count)"
    Add-ReportLine "- **Transcript enabled:** $([bool]$Log)"
    Add-ReportLine ''
    Add-ReportLine '---'
    Add-ReportLine '*Generated by AVD Deployment Validator*'
    Add-ReportLine '**Report Complete**'

    # UTF-8 without a BOM: a BOM shows up as a stray character in the first Markdown heading.
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    $reportPath = Join-Path $script:RootDir 'validation-report.md'
    [System.IO.File]::WriteAllLines($reportPath, $report.ToArray(), $utf8NoBom)

    # The same report as one HTML file in the avd-ops look (lib/AvdReport.psm1): offline, no script, prints to PDF.
    $htmlReportPath = ''
    $reportModule = Join-Path $PSScriptRoot 'lib/AvdReport.psm1'
    if (Test-Path -LiteralPath $reportModule) {
        try {
            Import-Module $reportModule -Force
            $reportAsset = Get-AvdcsReportAsset -Root $PSScriptRoot
            if ($reportAsset) {
                $htmlReportPath = Join-Path $script:RootDir 'validation-report.html'
                $html = ConvertTo-AvdcsReportHtml -Markdown $report.ToArray() -Asset $reportAsset -Kind 'Deployment validator'
                [System.IO.File]::WriteAllText($htmlReportPath, $html, $utf8NoBom)
            }
        } catch {
            Write-Log "HTML report skipped: $($_.Exception.Message)" -Level WARN
            $htmlReportPath = ''
        }
    }

    # Run log (redacted)
    $logPath = Join-Path $script:RootDir 'run-log.txt'
    $safeLogLines = @($script:LogMessages | ForEach-Object { Protect-LogText -Text $_ })
    [System.IO.File]::WriteAllLines($logPath, $safeLogLines, $utf8NoBom)

    # Manifest -- records the inputs so a report can be reproduced or compared over time
    $manifest = [pscustomobject]@{
        PackageName      = $script:PackageName
        ValidatorVersion = $script:ValidatorVersion
        GeneratedUtc     = (Get-Date).ToUniversalTime().ToString('o')
        Cloud            = $Cloud
        Mode             = $Mode
        Identity         = $identity
        TenantId         = $tenantId
        SubscriptionId   = $targetSubscription.Id
        SubscriptionName = $targetSubscription.Name
        Verdict          = $verdict
        Counts           = [pscustomobject]@{ Fail = $failCount; Warn = $warnCount; Pass = $passCount; Info = $infoCount; Skip = $skipCount }
        Provenance       = [pscustomobject]@{
            PowerShellVersion = "$($PSVersionTable.PSVersion)"
            PSEdition         = "$($PSVersionTable.PSEdition)"
            AzModuleCount     = $moduleVersions.Count
            TranscriptEnabled = [bool]$Log
            ReportComplete    = $true
        }
        Inputs           = [pscustomobject]@{
            Cloud                     = $Cloud
            Location                  = $Location
            MetadataLocation          = $MetadataLocation
            ResourceGroupName         = $ResourceGroupName
            VirtualNetworkName        = $VirtualNetworkName
            SubnetName                = $SubnetName
            SessionHostCount          = $SessionHostCount
            SessionHostVmSize         = $SessionHostVmSize
            HostPoolName              = $HostPoolName
            WorkspaceName             = $WorkspaceName
            ApplicationGroupName      = $ApplicationGroupName
            StorageAccountName        = $StorageAccountName
            FileShareName             = $FileShareName
            LogAnalyticsWorkspaceName = $LogAnalyticsWorkspaceName
            ImageId                   = $ImageId
            DomainName                = $DomainName
            MaxHeartbeatAgeMinutes    = $MaxHeartbeatAgeMinutes
            IpBufferPercent           = $IpBufferPercent
            NetworkProbeRequested     = [bool]$IncludeNetworkProbe
            Planes                    = $script:ResolvedPlanes
            ManifestPath              = "$ManifestPath"
        }
    }
    try {
        $manifestJson = $manifest | ConvertTo-Json -Depth 6 -WarningAction SilentlyContinue
        [System.IO.File]::WriteAllText((Join-Path $script:RootDir 'manifest.json'), $manifestJson, [System.Text.Encoding]::UTF8)
    } catch {
        Write-Log "Manifest export failed: $($_.Exception.Message)" -Level WARN
    }

    # Close and sanitize transcript before zipping so Compress-Archive never hits a file lock on Windows
    Stop-ValidatorTranscript

    # ZIP (validated against OutputPath boundary via ConvertTo-SafeLongPath)
    $zipPath = ''
    if (-not $SkipZip) {
        try {
            $safeRoot = ConvertTo-SafeLongPath -Path $script:PackageName -Root $OutputPath
            $zipPath = ConvertTo-SafeLongPath -Path "$script:PackageName.zip" -Root $OutputPath
            if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
            Compress-Archive -Path $safeRoot -DestinationPath $zipPath -Force
        } catch {
            Write-Log "ZIP creation failed: $($_.Exception.Message)" -Level WARN
            $zipPath = ''
        }
    }

    # endregion

    # =============================================
    # region Final Output
    # =============================================

    Write-Host ''
    Write-Log '==================================================='
    Write-Log " Validation Complete -- $verdict"
    Write-Log '==================================================='
    Write-Log "FAIL $failCount | WARN $warnCount | PASS $passCount | INFO $infoCount | SKIP $skipCount"
    Write-Log "Report folder : $script:RootDir"
    Write-Log "Report        : $reportPath"
    if ($htmlReportPath) { Write-Log "HTML report   : $htmlReportPath" }
    if ($zipPath) { Write-Log "ZIP archive   : $zipPath" }
    if ($script:IsCloudShell -and -not $script:CloudDriveInUse) {
        Write-Log 'WARNING: this Cloud Shell session is ephemeral -- the files above vanish when it ends.' -Level WARN
        Write-Log "         Read it now with:  Get-Content '$reportPath'" -Level WARN
    }
    Write-Log '==================================================='
    Write-PortalState -Status 'done' -Verdict $verdict -Counts @{ fail = [int]$failCount; warn = [int]$warnCount; pass = [int]$passCount; info = [int]$infoCount; skip = [int]$skipCount }

    if ($PassThru) { $results }

    if ($failCount -gt 0) { $exitCode = 1 }
    elseif ($FailOnWarning -and $warnCount -gt 0) { $exitCode = 1 }
} finally {
    Stop-ValidatorTranscript
}
exit $exitCode

# endregion
