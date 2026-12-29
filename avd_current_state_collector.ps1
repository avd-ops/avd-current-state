<#
.SYNOPSIS
    AVD Current State Collector -- inventories Azure Commercial environments from an
    Azure Virtual Desktop perspective and produces a portable evidence package.

.DESCRIPTION
    Discovers all enabled Azure subscriptions (or a filtered subset), validates read
    access, and collects AVD workload resources plus supporting platform infrastructure.
    Outputs per-subscription CSV/JSON evidence, a stakeholder-ready summary, a manifest,
    and a final ZIP archive.

    This is a current-state inventory tool. It is NOT a production-readiness certification,
    compliance attestation, or target-state gap analysis.

.PARAMETER SubscriptionNames
    Optional. One or more subscription display names to limit scope. When omitted the
    collector inventories every enabled subscription visible to the authenticated identity.

.PARAMETER OutputPath
    Optional. Parent directory for the evidence package. Defaults to the current directory.

.PARAMETER Planes
    Optional. Control planes to collect (all, azure, entra, intune, m365, power-platform).
    Defaults to @('all').

.PARAMETER Cloud
    Optional. Target Azure cloud (commercial or usgov). Auto-detected from the active Az
    context when omitted.

.PARAMETER Mode
    Optional. Collection depth: Full (complete evidence package and rebuild artifacts) or
    Summary (lightweight inventory summary). Defaults to Full.

.PARAMETER Light
    Optional. Shorthand switch equivalent to -Mode Summary.

.PARAMETER Stamp
    Optional. Package date stamp (yyyy-MM-dd) used for summary output naming and status lines.
    Defaults to today's date.

.PARAMETER IncludeIds
    Optional. Include Azure resource IDs in summary inventory exports.

.PARAMETER Log
    Optional. Start a PowerShell transcript (collection-transcript.log) inside the
    evidence package output folder (never the script directory) and stop it in finally.

.PARAMETER AsBuilt
    Optional. In Full mode, runs Export-AvdAsBuiltReport.ps1 after manifest.json and the ZIP
    archive are written to produce offline As-Built documentation (HTML, Markdown, and DOCX).
    Outputs to '<RootDir>-as-built' beside the ZIP archive (or '<RootDir>/as-built' if no ZIP
    was created) so files are never duplicated inside the archive. Ignored with a warning in
    Summary/-Light mode. Exits non-zero on report generation failure while leaving the
    collected package and ZIP intact.

.PARAMETER AutoInstallModules
    Optional. When set, permits pinned module installation from PSGallery (Az.Accounts and
    Az.Resources, without -Force, -AllowClobber, or -SkipPublisherCheck) if a required module
    is missing. Defaults to check-only mode, which fails fast with copy-paste install commands
    and air-gapped offline guidance.

.EXAMPLE
    .\avd_current_state_collector.ps1

.EXAMPLE
    .\avd_current_state_collector.ps1 -SubscriptionNames "Sub-A","Sub-B"

.EXAMPLE
    .\avd_current_state_collector.ps1 -OutputPath "C:\Evidence"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string[]]$SubscriptionNames,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = (Get-Location).Path,

    [Parameter(Mandatory = $false)]
    [ValidateSet('all', 'azure', 'entra', 'intune', 'm365', 'power-platform')]
    [string[]]$Planes = @('all'),

    [Parameter(Mandatory = $false)]
    [ValidateSet('commercial', 'usgov')]
    [string]$Cloud,

    [Parameter(Mandatory = $false)]
    [ValidateSet('Full', 'Summary')]
    [string]$Mode = 'Full',

    [Parameter(Mandatory = $false)]
    [switch]$Light,

    [Parameter(Mandatory = $false)]
    [string]$Stamp = '',

    [Parameter(Mandatory = $false)]
    [switch]$IncludeIds,

    [Parameter(Mandatory = $false)]
    [switch]$Log,

    [Parameter(Mandatory = $false)]
    [switch]$AsBuilt,

    [Parameter(Mandatory = $false)]
    [switch]$AutoInstallModules
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Light) { $Mode = 'Summary' }
$script:IsSummaryMode = ($Mode -eq 'Summary')
if ([string]::IsNullOrWhiteSpace($Stamp)) { $Stamp = Get-Date -Format 'yyyy-MM-dd' }

# ---------------------------------------------
# region Cloud Shell Detection
# ---------------------------------------------
$script:IsCloudShell = $false
if ($env:AZUREPS_HOST_ENVIRONMENT -like 'cloud-shell*' -or $env:ACC_CLOUD -eq 'true') {
    $script:IsCloudShell = $true
    # Default output to ~/clouddrive for session persistence unless caller overrode it
    $callerOverrodeOutput = $PSBoundParameters.ContainsKey('OutputPath')
    if (-not $callerOverrodeOutput) {
        $cloudDrive = Join-Path $HOME 'clouddrive'
        if (Test-Path $cloudDrive) {
            $OutputPath = $cloudDrive
        }
    }
}
# endregion

# ---------------------------------------------
# region Constants
# ---------------------------------------------
$script:CollectorVersion = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'VERSION') -Raw).Trim()
$script:Timestamp        = Get-Date -Format 'yyyyMMddTHHmmss'
$script:RunStartUtc     = (Get-Date).ToUniversalTime()
$script:TranscriptStarted = $false
$script:PackageName     = "avd-current-state-$script:Timestamp"
$script:RootDir         = Join-Path $OutputPath $script:PackageName
$script:LogMessages     = [System.Collections.Generic.List[string]]::new()
$script:Warnings        = [System.Collections.Generic.List[string]]::new()
$script:SubscriptionResults = [System.Collections.Generic.List[psobject]]::new()
# endregion

# ---------------------------------------------
# region Helper Functions
# ---------------------------------------------

function Write-AvdLog {
    param([string]$Message, [ValidateSet('INFO','WARN','ERROR')][string]$Level = 'INFO')
    $entry = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    $script:LogMessages.Add($entry)
    if ($Level -eq 'WARN')  { $script:Warnings.Add($Message); Write-Warning $Message }
    elseif ($Level -eq 'ERROR') { Write-Host $entry -ForegroundColor Red }
    else { Write-Host $entry }
}

function Export-AvdCsvSafe {
    param([string]$Path, [object[]]$Data, [string]$DatasetName)
    try {
        if ($null -eq $Data -or $Data.Count -eq 0) {
            Write-AvdLog "No data for $DatasetName -- skipping CSV export." -Level INFO
            return 0
        }
        $csvParams = @{ Path = $Path; Encoding = 'UTF8'; Force = $true }
        if ($PSVersionTable.PSVersion.Major -lt 6) { $csvParams.NoTypeInformation = $true }
        $Data | Export-Csv @csvParams
        return $Data.Count
    } catch {
        Write-AvdLog "CSV export failed for ${DatasetName}: $($_.Exception.Message)" -Level WARN
        return 0
    }
}

function Export-AvdJsonSafe {
    param([string]$Path, [object]$Data, [string]$DatasetName)
    try {
        if ($null -eq $Data) {
            Write-AvdLog "No data for $DatasetName -- skipping JSON export." -Level INFO
            return
        }
        $safePath = ConvertTo-SafeLongPath -Path $Path
        $json = $Data | ConvertTo-Json -Depth 10 -WarningAction SilentlyContinue
        [System.IO.File]::WriteAllText($safePath, $json, [System.Text.Encoding]::UTF8)
    } catch {
        Write-AvdLog "JSON export failed for ${DatasetName}: $($_.Exception.Message)" -Level WARN
    }
}

function Export-Dataset {
    <#
    .SYNOPSIS Exports a dataset as both CSV and JSON under the given subscription folder.
    #>
    param(
        [string]$SubDir,
        [string]$Name,
        [object[]]$Data
    )
    $count = 0
    $csvPath  = Join-Path $SubDir "$Name.csv"
    $jsonPath = Join-Path $SubDir "$Name.json"
    $count = Export-AvdCsvSafe -Path $csvPath -Data $Data -DatasetName $Name
    Export-AvdJsonSafe -Path $jsonPath -Data $Data -DatasetName $Name
    return $count
}

function Test-SubscriptionAccess {
    <#
    .SYNOPSIS Lightweight read-access validation against a subscription.
    #>
    param([string]$SubscriptionId)
    $null = $SubscriptionId
    try {
        $null = Get-AzResourceGroup -ErrorAction Stop | Select-Object -First 1
        return $true
    } catch {
        return $false
    }
}

function Test-IsCanaryResource {
    <#
    .SYNOPSIS Returns true when a resource carries avd-security-canary=true (metadata-only; never probe data plane).
    #>
    param([object]$Resource)
    if ($null -eq $Resource) { return $false }
    $tagsProp = $Resource.PSObject.Properties['Tags']
    if ($null -eq $tagsProp -or $null -eq $tagsProp.Value) { return $false }
    $raw = $tagsProp.Value
    if ($raw -is [System.Collections.IDictionary]) {
        foreach ($k in $raw.Keys) {
            if ("$k" -eq 'avd-security-canary' -and "$($raw[$k])".ToLowerInvariant() -eq 'true') { return $true }
        }
        return $false
    }
    return ("$raw" -match '"avd-security-canary"\s*:\s*"true"')
}

function Invoke-AvdSafeCollect {
    <#
    .SYNOPSIS Wraps a script block in error handling so one dataset failure doesn't kill the run.
    #>
    param(
        [string]$DatasetName,
        [scriptblock]$Collector
    )
    try {
        Write-AvdLog "  Collecting $DatasetName ..."
        $result = & $Collector
        if ($null -eq $result) { $result = @() }
        if ($result -isnot [System.Array]) { $result = @($result) }
        Write-AvdLog "  $DatasetName -- $($result.Count) item(s)."
        return $result
    } catch {
        Write-AvdLog "  $DatasetName collection failed: $($_.Exception.Message)" -Level WARN
        return @()
    }
}

function Assert-AvdModule {
    <#
    .SYNOPSIS
        Verifies a required PowerShell module is available. Defaults to check-only mode with
        pinned copy-paste Install-Module and offline Save-Module guidance; installs only when
        -AutoInstall is explicitly passed (never uses -Force, -AllowClobber, or -SkipPublisherCheck).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ModuleName,
        [switch]$AutoInstall,
        [hashtable]$VersionBounds = @{
            'Az.Accounts'  = @{ MinimumVersion = '3.0.0'; MaximumVersion = '5.999.999' }
            'Az.Resources' = @{ MinimumVersion = '6.0.0'; MaximumVersion = '8.999.999' }
        },
        [scriptblock]$FindModule = { param($Name) Get-Module -ListAvailable -Name $Name },
        [scriptblock]$InstallAction = $null,
        [scriptblock]$ImportAction = { param($Name) Import-Module $Name -ErrorAction Stop }
    )
    $bounds = if ($VersionBounds.ContainsKey($ModuleName)) {
        $VersionBounds[$ModuleName]
    } else {
        throw "No pinned version bounds configured for module '$ModuleName'."
    }
    $minVer = "$($bounds.MinimumVersion)"
    $maxVer = "$($bounds.MaximumVersion)"
    $installCmd = "Install-Module -Name $ModuleName -Scope CurrentUser -Repository PSGallery -MinimumVersion $minVer -MaximumVersion $maxVer"
    $saveCmd = "Save-Module -Name $ModuleName -Path <offline-share> -Repository PSGallery -MinimumVersion $minVer -MaximumVersion $maxVer"

    if (-not (& $FindModule $ModuleName)) {
        if (-not $AutoInstall) {
            throw "Required module '$ModuleName' is not installed (check-only mode). Run: $installCmd (or re-run with -AutoInstallModules). Air-gapped/offline: run '$saveCmd' on a connected workstation, verify its Authenticode signature, copy it into a folder on `$env:PSModulePath, and re-run."
        }
        Write-AvdLog "Module $ModuleName not found -- installing pinned version ($minVer..$maxVer) from PSGallery (-AutoInstallModules) ..."
        if ($null -ne $InstallAction) {
            & $InstallAction $ModuleName $minVer $maxVer
        } else {
            Install-Module -Name $ModuleName -Scope CurrentUser -Repository PSGallery -MinimumVersion $minVer -MaximumVersion $maxVer -ErrorAction Stop
        }
    }
    & $ImportAction $ModuleName
}

function Get-AvdRetryAfterValue {
    param($Response)
    if ($null -eq $Response) { return $null }
    $hdrs = if ($Response -is [System.Collections.IDictionary] -and $Response.Contains('Headers')) {
        $Response['Headers']
    } elseif ($null -ne $Response.PSObject.Properties['Headers']) {
        $Response.Headers
    } else { $null }
    if ($null -eq $hdrs) { return $null }
    $retryRaw = $null
    if ($hdrs -is [System.Collections.IDictionary]) {
        foreach ($hk in $hdrs.Keys) {
            if ("$hk" -ieq 'Retry-After') { $retryRaw = $hdrs[$hk]; break }
        }
    } elseif ($hdrs -is [System.Net.Http.Headers.HttpHeaders]) {
        $vals = $null
        if ($hdrs.TryGetValues('Retry-After', [ref]$vals)) { $retryRaw = @($vals) | Select-Object -First 1 }
    } elseif ($null -ne $hdrs.PSObject.Methods['Get']) {
        $retryRaw = $hdrs.Get('Retry-After')
    } elseif ($null -ne $hdrs.PSObject) {
        foreach ($hp in $hdrs.PSObject.Properties) {
            if ($hp.Name -ieq 'Retry-After') { $retryRaw = $hp.Value; break }
        }
    }
    if ($retryRaw -is [System.Collections.IEnumerable] -and $retryRaw -isnot [string]) {
        $retryRaw = @($retryRaw) | Select-Object -First 1
    }
    return $retryRaw
}

function Get-AvdRetryDelay {
    <#
    .SYNOPSIS
        Computes a bounded retry delay (seconds) honoring Retry-After (integer seconds or
        HTTP-date) with capped exponential backoff fallback.
    #>
    param(
        $Response = $null,
        $RetryAfterValue = $null,
        [int]$Attempt = 0,
        [int]$BaseDelaySeconds = 1,
        [int]$MaxDelaySeconds = 30
    )
    $cap = [math]::Max(1, $MaxDelaySeconds)
    $base = [math]::Max(1, $BaseDelaySeconds)
    $raw = if ($null -ne $RetryAfterValue) { $RetryAfterValue } else { Get-AvdRetryAfterValue -Response $Response }
    $delay = [math]::Min($cap, [int]($base * [math]::Pow(2, [math]::Max(0, $Attempt))))
    $retryText = if ($null -ne $raw) { "$raw".Trim() } else { '' }
    if ($retryText) {
        $parsedSec = 0
        $parsedDt = [datetimeoffset]::MinValue
        if ([int]::TryParse($retryText, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSec) -and $parsedSec -gt 0) {
            $delay = [math]::Min($cap, $parsedSec)
        } elseif ([datetimeoffset]::TryParse($retryText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedDt)) {
            $delta = [int][math]::Ceiling(($parsedDt - [datetimeoffset]::UtcNow).TotalSeconds)
            if ($delta -gt 0) { $delay = [math]::Min($cap, $delta) }
        }
    }
    return $delay
}

function Get-AvdHttpErrorInfo {
    param([Parameter(Mandatory)]$ErrorRecord)
    $code = 0
    $headers = @{}
    $ex = $ErrorRecord.Exception
    $resp = if ($null -ne $ex -and $null -ne $ex.PSObject.Properties['Response']) { $ex.Response } else { $null }
    if ($null -ne $resp) {
        if ($null -ne $resp.PSObject.Properties['StatusCode'] -and $null -ne $resp.StatusCode) {
            try { $code = [int]$resp.StatusCode } catch { $code = 0 }
        }
        $raVal = Get-AvdRetryAfterValue -Response @{ Headers = if ($null -ne $resp.PSObject.Properties['Headers']) { $resp.Headers } else { $null } }
        if ($null -ne $raVal -and -not [string]::IsNullOrWhiteSpace("$raVal")) {
            $headers['Retry-After'] = "$raVal".Trim()
        }
    }
    if ($code -eq 0 -and $null -ne $ex) {
        if ($null -ne $ex.PSObject.Properties['ResponseStatusCode'] -and $null -ne $ex.ResponseStatusCode) {
            try { $code = [int]$ex.ResponseStatusCode } catch { $code = 0 }
        } elseif ($null -ne $ex.PSObject.Properties['StatusCode'] -and $null -ne $ex.StatusCode) {
            try { $code = [int]$ex.StatusCode } catch { $code = 0 }
        }
    }
    $errMsg = if ($null -ne $ex) { [string]$ex.Message } else { "$ErrorRecord" }
    $detailsMsg = if ($null -ne $ErrorRecord.ErrorDetails -and $null -ne $ErrorRecord.ErrorDetails.PSObject.Properties['Message']) { [string]$ErrorRecord.ErrorDetails.Message } else { '' }
    $combined = "$errMsg $detailsMsg".Trim()
    if ($code -eq 0) {
        if ($combined -match 'HTTP/\S+\s+(\d{3})') { $code = [int]$Matches[1] }
        elseif ($combined -match '\b(301|302|303|307|308|400|401|403|404|429|5\d\d)\b') { $code = [int]$Matches[1] }
        else { $code = 500 }
    }
    return @{ StatusCode = $code; Headers = $headers; Content = $combined }
}

function Invoke-AvdHttpWithRetry {
    <#
    .SYNOPSIS
        Executes a read-only HTTP/REST operation with bounded exponential backoff on HTTP 429/503,
        honoring Retry-After (integer seconds and HTTP-date), and fast-failing on 401/403/404.
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$Operation,
        [int]$MaxRetries = 3,
        [int]$BaseDelaySeconds = 1,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null
    )
    $cap = [math]::Max(1, $MaxRetryDelaySeconds)
    $base = [math]::Max(1, $BaseDelaySeconds)
    $resp = $null
    for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
        $resp = & $Operation
        $code = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('StatusCode')) {
            [int]$resp['StatusCode']
        } elseif ($null -ne $resp -and $null -ne $resp.PSObject.Properties['StatusCode']) {
            [int]$resp.StatusCode
        } else { 0 }
        if ($code -in @(401, 403, 404)) {
            return $resp
        }
        if ($code -in @(429, 503) -and $attempt -lt $MaxRetries) {
            $delay = Get-AvdRetryDelay -Response $resp -Attempt $attempt -BaseDelaySeconds $base -MaxDelaySeconds $cap
            if ($null -ne $SleepAction) { & $SleepAction $delay } else { Start-Sleep -Seconds $delay }
            continue
        }
        return $resp
    }
    return $resp
}

function Test-AvdPowerPlatformEndpoint {
    <#
    .SYNOPSIS
        Validates a Power Platform BAP or Dataverse GET endpoint against https:// scheme,
        cloud-scoped host-suffix allowlist from contracts/cloud-environments.json, and pinned
        metadata paths BEFORE any token acquisition or HTTP request.
    #>
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$Cloud,
        [string]$CloudEnvironmentsPath = (Join-Path $PSScriptRoot 'contracts/cloud-environments.json')
    )
    if ([string]::IsNullOrWhiteSpace($Uri) -or $Uri -match '[\x00-\x1F\x7F]') {
        throw 'Power Platform endpoint URI is empty or contains control characters.'
    }
    $parsed = $null
    if (-not [System.Uri]::TryCreate($Uri.Trim(), [System.UriKind]::Absolute, [ref]$parsed)) {
        throw 'Power Platform endpoint URI is not a valid absolute URI.'
    }
    if ($parsed.Scheme -ine 'https') {
        throw "Power Platform endpoint rejected: scheme must be https:// (got '$($parsed.Scheme)')."
    }
    if (-not [string]::IsNullOrEmpty($parsed.UserInfo)) {
        throw 'Power Platform endpoint rejected: embedded userinfo is not permitted.'
    }
    if (-not $parsed.IsDefaultPort) {
        throw "Power Platform endpoint rejected: non-default port '$($parsed.Port)' is not permitted."
    }
    if (-not (Test-Path -LiteralPath $CloudEnvironmentsPath -PathType Leaf)) {
        throw "Cloud environments contract not found: $CloudEnvironmentsPath"
    }
    $ceDoc = Get-Content -LiteralPath $CloudEnvironmentsPath -Raw | ConvertFrom-Json
    $cloudEntry = if ($null -ne $ceDoc.PSObject.Properties['clouds'] -and $null -ne $ceDoc.clouds.PSObject.Properties[$Cloud]) {
        $ceDoc.clouds.$Cloud
    } elseif ($null -ne $ceDoc.PSObject.Properties['environments']) {
        @($ceDoc.environments | Where-Object { $_.id -eq $Cloud }) | Select-Object -First 1
    } else { $null }
    if ($null -eq $cloudEntry -or $null -eq $cloudEntry.PSObject.Properties['powerPlatform']) {
        throw "Cloud '$Cloud' powerPlatform contract entry not found in $CloudEnvironmentsPath."
    }
    $pp = $cloudEntry.powerPlatform
    $bapUri = $null
    if (-not [System.Uri]::TryCreate("$($pp.bapEndpoint)", [System.UriKind]::Absolute, [ref]$bapUri) -or $bapUri.Scheme -ine 'https') {
        throw "Invalid bapEndpoint configured for cloud '$Cloud'."
    }
    $bapHost = $bapUri.Host.ToLowerInvariant().TrimEnd('.')
    $targetHost = $parsed.Host.ToLowerInvariant().TrimEnd('.')
    $targetPath = $parsed.AbsolutePath.TrimEnd('/')

    $bapAllowedPaths = @(
        '/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments',
        '/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies'
    )
    $dataverseAllowedPaths = @(
        '/api/data/v9.2/solutions',
        '/api/data/v9.2/workflows'
    )

    if ($targetHost -eq $bapHost) {
        if (-not @($bapAllowedPaths | Where-Object { $_ -ieq $targetPath }).Count) {
            throw "Power Platform BAP endpoint rejected: unpinned metadata path '$targetPath'."
        }
        return [pscustomobject]@{
            Valid       = $true
            Kind        = 'bap'
            Host        = $targetHost
            ResourceUrl = "https://$bapHost"
            Uri         = $parsed.AbsoluteUri
        }
    }

    $validHostLabel = ($targetHost -match '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$')
    if ($validHostLabel) {
        foreach ($suffixRaw in @($pp.dataverseSuffixes)) {
            $suffix = "$suffixRaw".Trim().TrimStart('.').ToLowerInvariant()
            if (-not $suffix) { continue }
            if ($targetHost.EndsWith(".$suffix", [System.StringComparison]::OrdinalIgnoreCase) -and $targetHost.Length -gt ($suffix.Length + 1)) {
                if (-not @($dataverseAllowedPaths | Where-Object { $_ -ieq $targetPath }).Count) {
                    throw "Power Platform Dataverse endpoint rejected: unpinned metadata path '$targetPath'."
                }
                return [pscustomobject]@{
                    Valid       = $true
                    Kind        = 'dataverse'
                    Host        = $targetHost
                    ResourceUrl = "https://$targetHost"
                    Uri         = $parsed.AbsoluteUri
                }
            }
        }
    }

    throw "Power Platform endpoint rejected: host '$targetHost' is not allowlisted for cloud '$Cloud'."
}

function Invoke-AvdPowerPlatformRestGet {
    <#
    .SYNOPSIS
        Hardened read-only GET for Power Platform BAP/Dataverse metadata endpoints: validates
        scheme/host/path against contracts/cloud-environments.json before calling Get-AzAccessToken,
        supports Az 14.0.0+ PSSecureAccessToken with ZeroFreeBSTR cleanup in finally, blocks
        redirects (-MaximumRedirection 0), retries 429/503, and never logs bearer tokens.
    #>
    param(
        [Parameter(Mandatory)][string]$Uri,
        [Parameter(Mandatory)][ValidateSet('commercial', 'usgov')][string]$Cloud,
        [string]$CloudEnvironmentsPath = (Join-Path $PSScriptRoot 'contracts/cloud-environments.json'),
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 30,
        [scriptblock]$SleepAction = $null
    )
    $validated = Test-AvdPowerPlatformEndpoint -Uri $Uri -Cloud $Cloud -CloudEnvironmentsPath $CloudEnvironmentsPath

    if (-not (Get-Command Get-AzAccessToken -ErrorAction SilentlyContinue)) {
        return (Invoke-AvdHttpWithRetry -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction -Operation {
            $r = Invoke-AzRestMethod -Method GET -Uri $validated.Uri
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        })
    }

    $tokObj = Get-AzAccessToken -ResourceUrl $validated.ResourceUrl -ErrorAction Stop
    $tokenValue = if ($null -ne $tokObj -and $null -ne $tokObj.PSObject.Properties['Token']) { $tokObj.Token } else { $null }
    if ($null -eq $tokenValue) {
        throw 'Power Platform access token response did not include a token.'
    }

    $bstr = [IntPtr]::Zero
    $plainToken = $null
    $reqHeaders = $null
    try {
        if ($tokenValue -is [System.Security.SecureString]) {
            $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($tokenValue)
            $plainToken = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        } else {
            $plainToken = [string]$tokenValue
        }
        if ([string]::IsNullOrWhiteSpace($plainToken)) {
            throw 'Power Platform access token is empty.'
        }
        $reqHeaders = @{
            Authorization = "Bearer $plainToken"
            Accept        = 'application/json'
        }
        return (Invoke-AvdHttpWithRetry -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction -Operation {
            try {
                $resp = Invoke-RestMethod -Method GET -Uri $validated.Uri -Headers $reqHeaders -MaximumRedirection 0 -ErrorAction Stop
                return @{ StatusCode = 200; Content = ($resp | ConvertTo-Json -Depth 12 -Compress); Headers = @{} }
            } catch {
                $info = Get-AvdHttpErrorInfo -ErrorRecord $_
                $safeContent = if ($plainToken) { "$($info.Content)".Replace($plainToken, '[redacted]') } else { "$($info.Content)" }
                if ($info.StatusCode -in @(301, 302, 303, 307, 308)) {
                    return @{ StatusCode = $info.StatusCode; Content = 'Redirect blocked for Power Platform request.'; Headers = @{} }
                }
                return @{ StatusCode = $info.StatusCode; Content = $safeContent; Headers = $info.Headers }
            }
        })
    } finally {
        $reqHeaders = $null
        $plainToken = $null
        if ($bstr -ne [IntPtr]::Zero) {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
}

function Get-AzModuleVersion {
    $modules = Get-Module -Name Az.* -ListAvailable |
        Sort-Object Name -Unique |
        Select-Object Name, Version, @{N='VersionString';E={$_.Version.ToString()}}
    return $modules
}

function ConvertTo-SafeFolderName {
    param([string]$Name)
    $Name -replace '[^\w\-\.\s]', '_' -replace '\s+', '_'
}

function Get-AvdBuiltInPolicyAllowlist {
    <#
    .SYNOPSIS
        Returns a case-insensitive map of the 40 official Microsoft Azure Policy AVD
        built-in definitions and initiatives (33 unique DisplayNames; zero GUIDs).
    #>
    $names = @(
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
    $map = @{}
    foreach ($n in $names) { $map[$n] = $n }
    return $map
}

function Resolve-AvdBuiltInPolicyDefinitionName {
    <#
    .SYNOPSIS
        Resolves an assignment's official Microsoft AVD built-in DisplayName (never GUIDs
        or customer assignment names) via bounded/cached lookup, failing open when cmdlets
        or permissions are absent.
    #>
    param(
        [Parameter(Mandatory = $true)][object]$Assignment,
        [hashtable]$DefinitionCache = @{},
        [hashtable]$LookupState = $null,
        [int]$LookupCap = 200,
        [hashtable]$Allowlist = $null
    )
    if ($null -eq $Allowlist) { $Allowlist = Get-AvdBuiltInPolicyAllowlist }

    $preResolved = "$(Get-PropValue $Assignment @('BuiltInDefinitionName', 'Properties.BuiltInDefinitionName') '')".Trim()
    $assignPolicyType = "$(Get-PropValue $Assignment @('PolicyType', 'Properties.PolicyType') '')".Trim()
    if (-not [string]::IsNullOrWhiteSpace($preResolved)) {
        if ($assignPolicyType -and $assignPolicyType -ine 'BuiltIn') { return '' }
        if ($Allowlist.ContainsKey($preResolved)) { return $Allowlist[$preResolved] }
        return ''
    }

    if ($assignPolicyType -and $assignPolicyType -ine 'BuiltIn') { return '' }

    $definitionId = "$(Get-PropValue $Assignment @('PolicyDefinitionId', 'Properties.PolicyDefinitionId') '')".Trim()
    if ([string]::IsNullOrWhiteSpace($definitionId)) { return '' }
    $isSet = $definitionId -match '(?i)^/providers/Microsoft\.Authorization/policySetDefinitions/'
    $isDef = $definitionId -match '(?i)^/providers/Microsoft\.Authorization/policyDefinitions/'
    if (-not $isSet -and -not $isDef) {
        if ($assignPolicyType -ine 'BuiltIn') { return '' }
        if ($definitionId -like '*/policySetDefinitions/*') { $isSet = $true }
        elseif ($definitionId -like '*/policyDefinitions/*') { $isDef = $true }
        else { return '' }
    }

    $cacheKey = $definitionId.ToLowerInvariant()
    if (-not $DefinitionCache.ContainsKey($cacheKey)) {
        $used = if ($null -ne $LookupState -and $LookupState.ContainsKey('Count')) { [int]$LookupState['Count'] } else { 0 }
        if ($used -ge $LookupCap) { return '' }
        if ($null -ne $LookupState) { $LookupState['Count'] = $used + 1 }

        $resolvedObj = $null
        try {
            if ($isSet -and (Get-Command Get-AzPolicySetDefinition -ErrorAction SilentlyContinue)) {
                $resolvedObj = Get-AzPolicySetDefinition -Id $definitionId -ErrorAction Stop
            } elseif ($isDef -and (Get-Command Get-AzPolicyDefinition -ErrorAction SilentlyContinue)) {
                $resolvedObj = Get-AzPolicyDefinition -Id $definitionId -ErrorAction Stop
            }
        } catch {
            $resolvedObj = $null
        }
        $DefinitionCache[$cacheKey] = $resolvedObj
    }

    $def = $DefinitionCache[$cacheKey]
    if ($null -eq $def) { return '' }
    $policyType = "$(Get-PropValue $def @('PolicyType', 'Properties.PolicyType') '')".Trim()
    if ($policyType -ine 'BuiltIn') { return '' }
    $defDisplayName = "$(Get-PropValue $def @('DisplayName', 'Properties.DisplayName') '')".Trim()
    if (-not [string]::IsNullOrWhiteSpace($defDisplayName) -and $Allowlist.ContainsKey($defDisplayName)) {
        return $Allowlist[$defDisplayName]
    }
    return ''
}

function Get-PropValue {
    <#
    .SYNOPSIS
        StrictMode-safe property read that tolerates Az output shape changes.
    .DESCRIPTION
        Az.Resources v8 flattened Get-AzPolicyAssignment output, moving Properties.X
        up to X. Under Set-StrictMode -Version Latest a missing property throws rather
        than returning null, so a bare $_.Properties.DisplayName kills the whole dataset
        via Invoke-AvdSafeCollect. Paths are tried in order and the first that resolves wins,
        so one expression works across Az versions.
    #>
    param([object]$InputObject, [string[]]$Paths, $Default = $null)
    foreach ($path in $Paths) {
        $current = $InputObject
        $resolved = $true
        foreach ($segment in ($path -split '\.')) {
            if ($null -eq $current) { $resolved = $false; break }
            $prop = $current.PSObject.Properties[$segment]
            if ($null -eq $prop -or $null -eq $prop.Value) { $resolved = $false; break }
            $current = $prop.Value
        }
        if ($resolved) { return $current }
    }
    return $Default
}


function Write-RebuildFile {
    <#
    .SYNOPSIS
        Writes one rebuild/ file after the never-collect scrubber, and refuses to write it if the
        final scan still finds a secret shape (docs/rebuild-fidelity-spec.md, section 5.2).
    #>
    param([string]$Path, [object]$Data, [string]$Label)
    $safe = ConvertTo-RebuildSafeObject -InputObject $Data
    if ($safe.Removed -gt 0) { Write-AvdLog "  ${Label}: $($safe.Removed) secret value(s) left out." }
    $json = ConvertTo-Json -InputObject $safe.Object -Depth 64 -WarningAction SilentlyContinue
    $findings = @(Get-RebuildSecretFinding -Text $json)
    if ($findings.Count -gt 0) {
        $script:RebuildWithheld.Add([pscustomobject]@{ File = $Label; Findings = ($findings -join ', ') })
        Write-AvdLog "  ${Label}: not written, the final scan found $($findings -join ', ')." -Level ERROR
        return $null
    }
    $parentDir = ConvertTo-SafeLongPath -Path (Split-Path -Parent $Path)
    if ($parentDir) { [void][System.IO.Directory]::CreateDirectory($parentDir) }
    $safePath = ConvertTo-SafeLongPath -Path $Path
    [System.IO.File]::WriteAllText($safePath, $json, [System.Text.Encoding]::UTF8)
    return $safe.Object
}

function Read-RebuildEvidence {
    <#
    .SYNOPSIS
        Reads every Resource Graph type and REST read in rebuild/scope.json for one subscription,
        writes them under <subscription>/rebuild/, and returns the scrubbed rows keyed by type
        ('*' holds the plain resource list for the arm-resources dataset).
    #>
    param([string]$SubscriptionId, [string]$SubDir)

function Invoke-AvdArcRbacRestPaged {
    <#
    .SYNOPSIS
        standing: guarded — Dedicated try/catch REST reader for RG-scoped RBAC checks.
        Never uses Invoke-AvdSafeCollect, never logs exception messages or HTTP bodies, and emits static error codes only.
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][scriptblock]$RestInvoker,
        [int]$MaxPages = 20,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 5,
        [scriptblock]$SleepAction = $null
    )
    $cap = [math]::Max(1, $MaxRetryDelaySeconds)
    $items = [System.Collections.Generic.List[object]]::new()
    $next = $Path
    $truncated = $false
    for ($page = 0; $page -lt $MaxPages -and $next; $page++) {
        $resp = $null
        $code = 0
        for ($attempt = 0; $attempt -le $MaxRetries; $attempt++) {
            try {
                $resp = & $RestInvoker $next
            } catch {
                return @{ Status = 'error'; Code = 'RBAC_READ_FAILED'; Items = @(); Complete = $false }
            }
            $code = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('StatusCode')) {
                [int]$resp['StatusCode']
            } elseif ($null -ne $resp -and $null -ne $resp.PSObject.Properties['StatusCode']) {
                [int]$resp.StatusCode
            } else { 0 }
            if ($code -in @(429, 503) -and $attempt -lt $MaxRetries) {
                $retryRaw = $null
                $hdrs = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('Headers')) {
                    $resp['Headers']
                } elseif ($null -ne $resp.PSObject.Properties['Headers']) {
                    $resp.Headers
                } else { $null }
                if ($null -ne $hdrs) {
                    if ($hdrs -is [System.Collections.IDictionary]) {
                        foreach ($hk in $hdrs.Keys) {
                            if ("$hk" -ieq 'Retry-After') { $retryRaw = $hdrs[$hk]; break }
                        }
                    } elseif ($hdrs -is [System.Net.Http.Headers.HttpHeaders]) {
                        $vals = $null
                        if ($hdrs.TryGetValues('Retry-After', [ref]$vals)) { $retryRaw = @($vals) | Select-Object -First 1 }
                    } elseif ($null -ne $hdrs.PSObject) {
                        foreach ($hp in $hdrs.PSObject.Properties) {
                            if ($hp.Name -ieq 'Retry-After') { $retryRaw = $hp.Value; break }
                        }
                    }
                }
                if ($retryRaw -is [System.Collections.IEnumerable] -and $retryRaw -isnot [string]) {
                    $retryRaw = @($retryRaw) | Select-Object -First 1
                }
                $delay = [math]::Min($cap, [int][math]::Pow(2, $attempt))
                $retryText = if ($null -ne $retryRaw) { "$retryRaw".Trim() } else { '' }
                if ($retryText) {
                    $parsedSec = 0
                    $parsedDt = [datetimeoffset]::MinValue
                    if ([int]::TryParse($retryText, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedSec) -and $parsedSec -gt 0) {
                        $delay = [math]::Min($cap, $parsedSec)
                    } elseif ([datetimeoffset]::TryParse($retryText, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsedDt)) {
                        $delta = [int][math]::Ceiling(($parsedDt - [datetimeoffset]::UtcNow).TotalSeconds)
                        if ($delta -gt 0) { $delay = [math]::Min($cap, $delta) }
                    }
                }
                if ($null -ne $SleepAction) { & $SleepAction $delay } else { Start-Sleep -Seconds $delay }
                continue
            }
            break
        }
        if ($code -eq 429 -or $code -eq 503) {
            return @{ Status = 'throttled'; Code = 'RBAC_THROTTLED'; Items = @(); Complete = $false }
        }
        if ($code -in @(401, 403)) {
            return @{ Status = 'forbidden'; Code = 'RBAC_READ_FORBIDDEN'; Items = @(); Complete = $false }
        }
        if ($code -eq 404 -and $page -eq 0) {
            return @{ Status = 'none'; Code = 'RBAC_NOT_FOUND'; Items = @(); Complete = $true }
        }
        if ($code -ne 200) {
            return @{ Status = 'error'; Code = 'RBAC_HTTP_ERROR'; Items = @(); Complete = $false }
        }
        $content = if ($resp -is [System.Collections.IDictionary] -and $resp.Contains('Content')) {
            [string]$resp['Content']
        } elseif ($null -ne $resp.PSObject.Properties['Content']) {
            [string]$resp.Content
        } else { '' }
        if ([string]::IsNullOrWhiteSpace($content)) {
            return @{ Status = 'error'; Code = 'RBAC_PARSE_ERROR'; Items = @(); Complete = $false }
        }
        $body = $null
        try {
            $body = $content | ConvertFrom-Json -ErrorAction Stop
        } catch {
            return @{ Status = 'error'; Code = 'RBAC_PARSE_ERROR'; Items = @(); Complete = $false }
        }
        if ($null -eq $body) {
            return @{ Status = 'error'; Code = 'RBAC_PARSE_ERROR'; Items = @(); Complete = $false }
        }
        $valProp = $body.PSObject.Properties['value']
        if ($null -ne $valProp) {
            $pageItems = @($valProp.Value | Where-Object { $null -ne $_ })
            foreach ($item in $pageItems) { $items.Add($item) }
            $nlProp = $body.PSObject.Properties['@odata.nextLink']
            if ($null -eq $nlProp -or [string]::IsNullOrWhiteSpace("$($nlProp.Value)")) {
                $nlProp = $body.PSObject.Properties['nextLink']
            }
            $nextRaw = if ($null -ne $nlProp -and $null -ne $nlProp.Value) { "$($nlProp.Value)".Trim() } else { '' }
            if ($nextRaw -match '^https?://[^/]+(/.*)$') { $nextRaw = $Matches[1] }
            if ($pageItems.Count -eq 0) {
                if ($nextRaw) { $truncated = $true }
                $next = $null
            } else {
                $next = if ($nextRaw) { $nextRaw } else { $null }
            }
        } else {
            $items.Add($body)
            $next = $null
        }
    }
    if ($next) { $truncated = $true }
    if ($truncated) {
        return @{ Status = 'truncated'; Code = 'RBAC_PAGINATION_TRUNCATED'; Items = @(); Complete = $false }
    }
    return @{ Status = 'ok'; Code = 'RBAC_OK'; Items = $items.ToArray(); Complete = $true }
}

function Get-AvdArcHostPoolRbacSummary {
    <#
    .SYNOPSIS
        standing: guarded — Evaluates RG-scoped Reader RBAC for host pool managed identities on Arc-backed session hosts.
        Never uses Invoke-AvdSafeCollect, never passes raw RBAC rows to Export-Dataset, never logs exception messages or raw IDs.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Rows,
        [Parameter(Mandatory)][scriptblock]$RestInvoker,
        [string]$SubscriptionId = '',
        [int]$MaxResourceGroups = 50,
        [int]$MaxPages = 20,
        [int]$MaxRetries = 3,
        [int]$MaxRetryDelaySeconds = 5,
        [scriptblock]$SleepAction = $null,
        [scriptblock]$LogAction = $null
    )
    $null = $SubscriptionId
    $logFn = if ($null -ne $LogAction) { $LogAction } else { { param($Message, $Level) Write-AvdLog $Message -Level $Level } }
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

    $builtInReaderGuids = @{
        'acdd72a7-3385-48ef-bd42-f606fba81ae7' = $true  # Reader
        'b24988ac-6180-42a0-ab88-20f7382dd24c' = $true  # Contributor
        '8e3af657-a8ff-443c-a75c-2fe8c4bcb635' = $true  # Owner
    }
    $guidPattern = '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'

    $arcRgsByPool = @{}
    $hpOriginalIdByLower = @{}
    $poolInvalidScope = @{}

    $hpRows = if ($Rows.ContainsKey('microsoft.desktopvirtualization/hostpools')) {
        @($Rows['microsoft.desktopvirtualization/hostpools'] | Where-Object { $null -ne $_ })
    } else { @() }
    $hpByLowerId = @{}
    foreach ($hp in $hpRows) {
        $rawId = "$(& $readField $hp 'id')".Trim()
        if ($rawId) {
            $low = $rawId.ToLowerInvariant()
            $hpByLowerId[$low] = $hp
            $hpOriginalIdByLower[$low] = $rawId
        }
    }

    $shRows = if ($Rows.ContainsKey('microsoft.desktopvirtualization/hostpools/sessionhosts')) {
        @($Rows['microsoft.desktopvirtualization/hostpools/sessionhosts'] | Where-Object { $null -ne $_ })
    } else { @() }
    foreach ($sh in $shRows) {
        $shId = "$(& $readField $sh 'id')".Trim()
        if (-not $shId) { continue }
        $hpIdFromSh = $shId -replace '/sessionhosts/[^/]+$', ''
        $hpLower = $hpIdFromSh.ToLowerInvariant()
        if (-not $hpOriginalIdByLower.ContainsKey($hpLower)) {
            $hpOriginalIdByLower[$hpLower] = $hpIdFromSh
        }
        $shProps = & $readField $sh 'properties'
        $resId = "$(if ($null -ne $shProps) { & $readField $shProps 'resourceId' } else { & $readField $sh 'ResourceId' })".Trim().ToLowerInvariant()
        if (-not $resId) { continue }
        $isArcBacked = ($resId -match '/providers/microsoft\.hybridcompute/machines/' -or $resId -match '/providers/microsoft\.azurestackhci/virtualmachineinstances/')
        if (-not $isArcBacked) { continue }
        if (-not $arcRgsByPool.ContainsKey($hpLower)) {
            $arcRgsByPool[$hpLower] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        }
        if ($resId -match '^(/subscriptions/[^/]+/resourcegroups/[^/]+)/') {
            [void]$arcRgsByPool[$hpLower].Add($Matches[1])
        } else {
            $poolInvalidScope[$hpLower] = $true
        }
    }

    $records = [System.Collections.Generic.List[object]]::new()
    $insufficientScope = $false
    $rgCache = @{}
    $roleDefCache = @{}
    $queriedRgCount = 0

    $evalCustomRole = {
        param([string]$RoleDefId)
        $rdLower = $RoleDefId.Trim().ToLowerInvariant()
        if (-not $rdLower) { return @{ Outcome = 'omit'; Code = 'RBAC_CUSTOM_UNRESOLVED'; Insufficient = $false } }
        if ($roleDefCache.ContainsKey($rdLower)) { return $roleDefCache[$rdLower] }
        $rdPath = if ($rdLower -match '^/') { "${RoleDefId}?api-version=2022-04-01" } else { "/providers/Microsoft.Authorization/roleDefinitions/${RoleDefId}?api-version=2022-04-01" }
        $rdRes = Invoke-AvdArcRbacRestPaged -Path $rdPath -RestInvoker $RestInvoker -MaxPages 1 -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction
        if ($rdRes.Status -ne 'ok' -or @($rdRes.Items).Count -eq 0) {
            $ins = ($rdRes.Status -in @('forbidden', 'error', 'throttled'))
            $res = @{ Outcome = 'omit'; Code = $(if ($rdRes.Code -eq 'RBAC_READ_FORBIDDEN') { 'RBAC_READ_FORBIDDEN' } else { 'RBAC_CUSTOM_UNRESOLVED' }); Insufficient = $ins }
            $roleDefCache[$rdLower] = $res
            return $res
        }
        $rdObj = $rdRes.Items[0]
        $rdProps = & $readField $rdObj 'properties'
        if ($null -eq $rdProps) { $rdProps = $rdObj }
        $perms = @(& $readField $rdProps 'permissions' | Where-Object { $null -ne $_ })
        if ($perms.Count -eq 0) {
            $res = @{ Outcome = 'omit'; Code = 'RBAC_CUSTOM_UNRESOLVED'; Insufficient = $false }
            $roleDefCache[$rdLower] = $res
            return $res
        }
        $grantsRead = $false
        $hasNotActions = $false
        foreach ($perm in $perms) {
            $notAct = @(& $readField $perm 'notActions' | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
            $notData = @(& $readField $perm 'notDataActions' | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
            if ($notAct.Count -gt 0 -or $notData.Count -gt 0) { $hasNotActions = $true }
            $acts = @(& $readField $perm 'actions' | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
            foreach ($a in $acts) {
                $al = "$a".Trim().ToLowerInvariant()
                if ($al -in @('*', '*/read', 'microsoft.hybridcompute/*', 'microsoft.hybridcompute/machines/*', 'microsoft.hybridcompute/machines/read')) {
                    $grantsRead = $true
                }
            }
        }
        $out = if ($hasNotActions) {
            @{ Outcome = 'omit'; Code = 'RBAC_CUSTOM_NOT_ACTIONS'; Insufficient = $false }
        } elseif ($grantsRead) {
            @{ Outcome = 'qualifies'; Code = 'RBAC_OK'; Insufficient = $false }
        } else {
            @{ Outcome = 'nonqualifying'; Code = 'RBAC_OK'; Insufficient = $false }
        }
        $roleDefCache[$rdLower] = $out
        return $out
    }

    foreach ($hpLower in @($arcRgsByPool.Keys | Sort-Object)) {
        $hpOriginalId = $hpOriginalIdByLower[$hpLower]
        if ($poolInvalidScope.ContainsKey($hpLower)) {
            $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'omit'; errorCode = 'RBAC_INVALID_RG_ID'; assigned = $null })
            continue
        }

        $hpObj = if ($hpByLowerId.ContainsKey($hpLower)) { $hpByLowerId[$hpLower] } else { $null }
        $identityObj = if ($null -ne $hpObj) { & $readField $hpObj 'identity' } else { $null }
        if ($null -eq $identityObj) {
            $hpRestRes = Invoke-AvdArcRbacRestPaged -Path "${hpOriginalId}?api-version=2024-04-03" -RestInvoker $RestInvoker -MaxPages 1 -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction
            if ($hpRestRes.Status -eq 'ok' -and @($hpRestRes.Items).Count -gt 0) {
                $identityObj = & $readField $hpRestRes.Items[0] 'identity'
            } elseif ($hpRestRes.Status -ne 'ok' -and $hpRestRes.Status -ne 'none') {
                if ($hpRestRes.Status -in @('forbidden', 'error', 'throttled', 'truncated')) { $insufficientScope = $true }
                & $logFn "  Arc RG RBAC check incomplete (code: RBAC_HOSTPOOL_READ_FAILED); omitting arcResourceGroupReaderAssigned." 'WARN'
                $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'omit'; errorCode = 'RBAC_HOSTPOOL_READ_FAILED'; assigned = $null })
                continue
            }
        }

        $miPids = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        if ($null -ne $identityObj) {
            $sysPid = "$(& $readField $identityObj 'principalId')".Trim().ToLowerInvariant()
            if ($sysPid -match $guidPattern) { [void]$miPids.Add($sysPid) }
            $uaiObj = & $readField $identityObj 'userAssignedIdentities'
            if ($null -ne $uaiObj) {
                $uaiEntries = if ($uaiObj -is [System.Collections.IDictionary]) { $uaiObj.Values } else { @($uaiObj.PSObject.Properties | ForEach-Object { $_.Value }) }
                foreach ($u in $uaiEntries) {
                    $upid = "$(& $readField $u 'principalId')".Trim().ToLowerInvariant()
                    if ($upid -match $guidPattern) { [void]$miPids.Add($upid) }
                }
            }
        }

        if ($miPids.Count -eq 0) {
            $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'no-identity'; errorCode = 'RBAC_NO_IDENTITY'; assigned = $false })
            continue
        }

        $rgVerdicts = [System.Collections.Generic.List[object]]::new()
        foreach ($rgId in @($arcRgsByPool[$hpLower] | Sort-Object)) {
            if (-not $rgCache.ContainsKey($rgId)) {
                if ($queriedRgCount -ge $MaxResourceGroups) {
                    $rgCache[$rgId] = @{ RoleStatus = 'capped'; RoleCode = 'RBAC_RG_CAP_EXCEEDED'; RoleItems = @(); DenyStatus = 'capped'; DenyCode = 'RBAC_RG_CAP_EXCEEDED'; DenyItems = @() }
                } else {
                    $queriedRgCount++
                    $raRes = Invoke-AvdArcRbacRestPaged -Path "$rgId/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01" -RestInvoker $RestInvoker -MaxPages $MaxPages -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction
                    $daRes = Invoke-AvdArcRbacRestPaged -Path "$rgId/providers/Microsoft.Authorization/denyAssignments?api-version=2022-04-01" -RestInvoker $RestInvoker -MaxPages $MaxPages -MaxRetries $MaxRetries -MaxRetryDelaySeconds $MaxRetryDelaySeconds -SleepAction $SleepAction
                    $denyStatus = if ($daRes.Status -eq 'none') { 'ok' } else { $daRes.Status }
                    $denyCode = if ($daRes.Status -eq 'none') { 'RBAC_OK' } elseif ($daRes.Code -eq 'RBAC_READ_FORBIDDEN') { 'RBAC_DENY_READ_FORBIDDEN' } else { $daRes.Code }
                    $rgCache[$rgId] = @{
                        RoleStatus = $raRes.Status
                        RoleCode   = $raRes.Code
                        RoleItems  = @($raRes.Items)
                        DenyStatus = $denyStatus
                        DenyCode   = $denyCode
                        DenyItems  = @($daRes.Items)
                    }
                }
            }
            $rgData = $rgCache[$rgId]
            if ($rgData.RoleStatus -ne 'ok') {
                if ($rgData.RoleStatus -ne 'capped') { $insufficientScope = $true }
                $rgVerdicts.Add(@{ Verdict = 'omit'; Code = $rgData.RoleCode })
                continue
            }
            if ($rgData.DenyStatus -ne 'ok') {
                if ($rgData.DenyStatus -ne 'capped') { $insufficientScope = $true }
                $rgVerdicts.Add(@{ Verdict = 'omit'; Code = $rgData.DenyCode })
                continue
            }
            if (@($rgData.DenyItems).Count -gt 0) {
                $rgVerdicts.Add(@{ Verdict = 'omit'; Code = 'RBAC_DENY_ASSIGNMENT_PRESENT' })
                continue
            }

            $directReader = $false
            $omitCode = ''
            foreach ($ra in @($rgData.RoleItems)) {
                $raProps = & $readField $ra 'properties'
                if ($null -eq $raProps) { $raProps = $ra }
                $raScope = "$(& $readField $raProps 'scope')".Trim().ToLowerInvariant()
                if ($raScope -match '/providers/') { continue }
                $raPid = "$(& $readField $raProps 'principalId')".Trim().ToLowerInvariant()
                $raPType = "$(& $readField $raProps 'principalType')".Trim()
                $raRoleDefId = "$(& $readField $raProps 'roleDefinitionId')".Trim()
                $raRoleGuid = if ($raRoleDefId -match '([0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12})$') { $Matches[1].ToLowerInvariant() } else { '' }
                $raCond = "$(& $readField $raProps 'condition')".Trim()
                $raAssignType = "$(& $readField $raProps 'assignmentType')".Trim().ToLowerInvariant()
                if (-not $raAssignType) { $raAssignType = "$(& $readField $raProps 'status')".Trim().ToLowerInvariant() }
                $isBuiltInQualifying = ($raRoleGuid -and $builtInReaderGuids.ContainsKey($raRoleGuid))

                if ($raPType -eq 'ServicePrincipal' -and $miPids.Contains($raPid)) {
                    if ($raAssignType -eq 'eligible') {
                        if (-not $omitCode) { $omitCode = 'RBAC_PIM_ELIGIBLE_ONLY' }
                        continue
                    }
                    if ($raCond) {
                        if (-not $omitCode) { $omitCode = 'RBAC_ABAC_CONDITION' }
                        continue
                    }
                    if ($isBuiltInQualifying) {
                        $directReader = $true
                        break
                    }
                    $customEval = & $evalCustomRole $raRoleDefId
                    if ($customEval.Insufficient) { $insufficientScope = $true }
                    if ($customEval.Outcome -eq 'qualifies') {
                        $directReader = $true
                        break
                    } elseif ($customEval.Outcome -eq 'omit') {
                        if (-not $omitCode) { $omitCode = $customEval.Code }
                    }
                } elseif ($raPType -eq 'Group') {
                    if ($isBuiltInQualifying) {
                        if (-not $omitCode) { $omitCode = 'RBAC_GROUP_ASSIGNMENT' }
                    } elseif ($raRoleDefId) {
                        $customEval = & $evalCustomRole $raRoleDefId
                        if ($customEval.Insufficient) { $insufficientScope = $true }
                        if ($customEval.Outcome -in @('qualifies', 'omit')) {
                            if (-not $omitCode) { $omitCode = 'RBAC_GROUP_ASSIGNMENT' }
                        }
                    }
                }
            }
            if ($directReader) {
                $rgVerdicts.Add(@{ Verdict = 'true'; Code = 'RBAC_OK' })
            } elseif ($omitCode) {
                $rgVerdicts.Add(@{ Verdict = 'omit'; Code = $omitCode })
            } else {
                $rgVerdicts.Add(@{ Verdict = 'false'; Code = 'RBAC_MISSING_READER' })
            }
        }

        # Multi-RG aggregation precedence: false > omit > true
        $hasFalse = @($rgVerdicts | Where-Object { $_.Verdict -eq 'false' }).Count -gt 0
        $omitList = @($rgVerdicts | Where-Object { $_.Verdict -eq 'omit' })
        if ($hasFalse) {
            $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'ok'; errorCode = 'RBAC_MISSING_READER'; assigned = $false })
        } elseif ($omitList.Count -gt 0) {
            $firstCode = $omitList[0].Code
            & $logFn "  Arc RG RBAC check incomplete (code: $firstCode); omitting arcResourceGroupReaderAssigned." 'WARN'
            $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'omit'; errorCode = $firstCode; assigned = $null })
        } else {
            $records.Add([ordered]@{ parentId = $hpOriginalId; status = 'ok'; errorCode = 'RBAC_OK'; assigned = $true })
        }
    }

    return @{
        Records           = $records.ToArray()
        InsufficientScope = [bool]$insufficientScope
    }
}

    $graph = {
        param($body)
        $payloadJson = ($body | ConvertTo-Json -Depth 5 -Compress)
        Invoke-AvdHttpWithRetry -MaxRetries 0 -Operation {
            $r = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Payload $payloadJson
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }
    $rest = {
        param($path)
        $reqPath = $path
        Invoke-AvdHttpWithRetry -MaxRetries 0 -Operation {
            $r = Invoke-AzRestMethod -Method GET -Path $reqPath
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }
    $restDirect = {
        param($path)
        $reqPath = $path
        Invoke-AvdHttpWithRetry -MaxRetries 3 -Operation {
            $r = Invoke-AzRestMethod -Method GET -Path $reqPath
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }
    $rebuildDir = Join-Path $SubDir 'rebuild'
    $rows = @{}
    $script:RebuildRest = @{}

    Write-AvdLog "  Reading the resource list through Resource Graph ..."
    try {
        $rows['*'] = @(Invoke-RebuildGraphQuery -Query 'resources | project id, name, type, location, tags | order by id asc' -SubscriptionId $SubscriptionId -Invoker $graph)
        Write-AvdLog "  Resource list -- $($rows['*'].Count) item(s)."
    } catch {
        $rows['*'] = @()
        Write-AvdLog "  Resource list read failed: $($_.Exception.Message)" -Level WARN
    }

    $log = { param($Message, $Level) Write-AvdLog $Message -Level $Level }
    $evidence = Get-RebuildEvidence -Scope $script:RebuildScope -SubscriptionId $SubscriptionId -GraphInvoker $graph -RestInvoker $rest -Log $log
    foreach ($t in @($script:RebuildScope.resourceGraph)) {
        $written = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'resources' (Get-RebuildFileName -Type $t.type))) -Data @($evidence.Rows[$t.type]) -Label $t.type
        $rows[$t.type] = @(if ($null -ne $written) { $written } else { @() })
    }
    foreach ($name in @($evidence.Rest.Keys)) {
        $written = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'rest' "$name.json")) -Data @($evidence.Rest[$name]) -Label $name
        $script:RebuildRest[$name] = @(if ($null -ne $written) { $written } else { @() })
    }
    foreach ($r in $evidence.Reads) {
        $script:RebuildReads.Add([pscustomobject]@{ Subscription = $SubscriptionId; Read = $r.Read; Source = $r.Source; Items = $r.Items; Status = $r.Status; Error = $r.Error })
    }
    $wsRows = if ($rows.ContainsKey('microsoft.operationalinsights/workspaces')) { @($rows['microsoft.operationalinsights/workspaces']) } else { @() }
    $solRows = if ($rows.ContainsKey('microsoft.operationsmanagement/solutions')) { @($rows['microsoft.operationsmanagement/solutions']) } else { @() }
    $siemCloud = 'commercial'
    $cloudVar = Get-Variable -Name Cloud -ErrorAction SilentlyContinue
    if ($null -ne $cloudVar -and "$($cloudVar.Value)" -in @('commercial', 'usgov')) { $siemCloud = "$($cloudVar.Value)" }
    $kqlInvoker = $null
    if (@($wsRows).Count -gt 0 -and (Get-Command Get-AzAccessToken -ErrorAction SilentlyContinue)) {
        $laAudience = Resolve-AvdScopeUri -UriPattern 'https://{logAnalyticsHost}' -Cloud $siemCloud
        $kqlToken = $null
        $kqlBstr = [IntPtr]::Zero
        try {
            $tokObj = Get-AzAccessToken -ResourceUrl $laAudience -ErrorAction Stop
            if ($tokObj.Token -is [System.Security.SecureString]) {
                $kqlBstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($tokObj.Token)
                $kqlToken = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($kqlBstr)
            } elseif ($tokObj.Token) {
                $kqlToken = "$($tokObj.Token)"
            }
        } catch {
            Write-AvdLog "  Log Analytics token unavailable for _LogOperation query: $($_.Exception.Message)" -Level WARN
        } finally {
            if ($kqlBstr -ne [IntPtr]::Zero) {
                [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($kqlBstr)
            }
        }
        if ($kqlToken) {
            $kqlInvoker = {
                param($laBase, $custId, $kqlQuery)
                $hdr = @{ Authorization = "Bearer $kqlToken"; 'Content-Type' = 'application/json' }
                $payload = (@{ query = $kqlQuery } | ConvertTo-Json -Compress)
                $null = $laBase
                $null = $custId
                Invoke-AvdHttpWithRetry -MaxRetries 3 -Operation {
                    try {
                        $r = Invoke-RestMethod -Method POST -Uri "$laBase/v1/workspaces/$custId/query" -Headers $hdr -Body $payload -ErrorAction Stop
                        return @{ StatusCode = 200; Content = ($r | ConvertTo-Json -Depth 12 -Compress); Headers = @{} }
                    } catch {
                        $info = Get-AvdHttpErrorInfo -ErrorRecord $_
                        $safeContent = "$($info.Content)".Replace($kqlToken, '[redacted]')
                        return @{ StatusCode = $info.StatusCode; Content = $safeContent; Headers = $info.Headers }
                    }
                }
            }
        }
    }
    $billingPost = {
        param($acctName, $body)
        $billingPayload = ($body | ConvertTo-Json -Depth 10 -Compress)
        $null = $acctName
        Invoke-AvdHttpWithRetry -MaxRetries 3 -Operation {
            $r = Invoke-AzRestMethod -Method POST -Path "/providers/Microsoft.Billing/billingAccounts/$acctName/providers/Microsoft.CostManagement/query?api-version=2023-11-01" -Payload $billingPayload
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }
    if (@($wsRows).Count -gt 0 -or @($solRows).Count -gt 0) {
        $siemRuntime = Get-AvdSiemRuntimeTelemetry -SubscriptionId $SubscriptionId -WorkspaceRows $wsRows -RestEvidence $evidence.Rest `
            -Solutions $solRows -Cloud $siemCloud -KqlInvoker $kqlInvoker -RestInvoker $rest -BillingPostInvoker $billingPost -Log $log
        $writtenSiem = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'rest' 'siem-runtime.json')) -Data $siemRuntime -Label 'siem-runtime'
        $script:RebuildRest['siem-runtime'] = @(if ($null -ne $writtenSiem) { $writtenSiem } else { @() })
    }

    # -- DART 4582026: Tenant-root (/) role assignments (read-only GET; degrades cleanly on 401/403) --
    $tenantRootRaRecord = [ordered]@{ status = 'unauthorized'; items = @() }
    try {
        $trResp = & $restDirect '/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&%24filter=atScope()'
        $trCode = if ($null -ne $trResp -and $trResp.ContainsKey('StatusCode')) { [int]$trResp.StatusCode } else { 0 }
        if ($trCode -eq 200 -and $trResp.Content) {
            $trBody = $trResp.Content | ConvertFrom-Json -ErrorAction Stop
            $trItems = @()
            foreach ($ra in @(Get-PropValue $trBody 'value' @())) {
                $props = Get-PropValue $ra 'properties' $null
                if ($null -eq $props) { continue }
                $raScope = "$(Get-PropValue $props 'scope' '')".Trim()
                if ($raScope -ne '/') { continue }
                $raPrincipalType = "$(Get-PropValue $props 'principalType' '')"
                $raRoleDefId = "$(Get-PropValue $props 'roleDefinitionId' '')"
                $raRole = if ($raRoleDefId -match '(?i)00482a5a-887f-4fb3-b363-3b7fe8e74483$') { 'Key Vault Administrator' }
                    elseif ($raRoleDefId -match '(?i)4633458b-17de-408a-b874-0445c86b69e6$') { 'Key Vault Secrets User' }
                    else { 'other' }
                $trItems += [ordered]@{
                    scope         = $raScope
                    principalType = $raPrincipalType
                    role          = $raRole
                }
            }
            $tenantRootRaRecord = [ordered]@{ status = 'ok'; items = @($trItems) }
        } else {
            Write-AvdLog "  Tenant-root role assignments read returned HTTP $trCode; omitting tenantRootServicePrincipalRoles (will report unknown)." -Level WARN
        }
    } catch {
        Write-AvdLog "  Tenant-root role assignments read unavailable: $($_.Exception.Message); omitting tenantRootServicePrincipalRoles." -Level WARN
    }
    $writtenTr = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'rest' 'tenant-root-role-assignments.json')) -Data $tenantRootRaRecord -Label 'tenant-root-role-assignments'
    $script:RebuildRest['tenant-root-role-assignments'] = if ($null -ne $writtenTr) { $writtenTr } else { $tenantRootRaRecord }

    $arcRbacSummary = Get-AvdArcHostPoolRbacSummary -Rows $rows -RestInvoker $rest -SubscriptionId $SubscriptionId
    if ($arcRbacSummary.InsufficientScope) {
        $script:AzureRbacInsufficientScope = $true
    }
    if (@($arcRbacSummary.Records).Count -gt 0) {
        $writtenArcRbac = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'rest' 'arc-rbac.json')) -Data @($arcRbacSummary.Records) -Label 'arc-rbac'
        $script:RebuildRest['arc-rbac'] = @(if ($null -ne $writtenArcRbac) { $writtenArcRbac } else { @() })
    }

    $capHpRows = @(if ($rows.ContainsKey('microsoft.desktopvirtualization/hostpools')) {
        @($rows['microsoft.desktopvirtualization/hostpools'] | Where-Object { $null -ne $_ })
    })
    if ($capHpRows.Count -gt 0 -and (Get-Command Get-AvdRegionalCapacityStatus -ErrorAction SilentlyContinue)) {
        $capShRows = @(if ($rows.ContainsKey('microsoft.desktopvirtualization/hostpools/sessionhosts')) {
            @($rows['microsoft.desktopvirtualization/hostpools/sessionhosts'] | Where-Object { $null -ne $_ })
        })
        $capVmRows = @(if ($rows.ContainsKey('microsoft.compute/virtualmachines')) {
            @($rows['microsoft.compute/virtualmachines'] | Where-Object { $null -ne $_ })
        })
        $vmSizeById = @{}
        foreach ($vm in $capVmRows) {
            $vmId = "$(Get-PropValue $vm @('id') '')".Trim().ToLowerInvariant()
            $vmSize = "$(Get-PropValue $vm @('properties.hardwareProfile.vmSize') '')".Trim()
            if ($vmId -and $vmSize) { $vmSizeById[$vmId] = $vmSize }
        }
        $shSizesByHpId = @{}
        foreach ($sh in $capShRows) {
            $shId = "$(Get-PropValue $sh @('id') '')".Trim().ToLowerInvariant()
            $hpId = $shId -replace '/sessionhosts/[^/]+$', ''
            $resId = "$(Get-PropValue $sh @('properties.resourceId') '')".Trim().ToLowerInvariant()
            if ($hpId -and $resId -and $vmSizeById.ContainsKey($resId)) {
                if (-not $shSizesByHpId.ContainsKey($hpId)) {
                    $shSizesByHpId[$hpId] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                }
                [void]$shSizesByHpId[$hpId].Add($vmSizeById[$resId])
            }
        }
        $capCloud = 'commercial'
        $capCloudVar = Get-Variable -Name Cloud -ErrorAction SilentlyContinue
        if ($null -ne $capCloudVar -and "$($capCloudVar.Value)" -in @('commercial', 'usgov')) { $capCloud = "$($capCloudVar.Value)" }

        $seenCapKeys = @{}
        $capRecords = [System.Collections.Generic.List[object]]::new()
        foreach ($hp in $capHpRows) {
            $hpId = "$(Get-PropValue $hp @('id') '')".Trim().ToLowerInvariant()
            $hpRegion = "$(Get-PropValue $hp @('location') '')".Trim().ToLowerInvariant() -replace '\s+', ''
            if (-not $hpRegion) { continue }
            $poolSizes = if ($hpId -and $shSizesByHpId.ContainsKey($hpId)) {
                @($shSizesByHpId[$hpId] | Sort-Object -Unique)
            } else { @() }
            $capKey = "$hpRegion|" + ($poolSizes -join ',')
            if ($seenCapKeys.ContainsKey($capKey)) { continue }
            $seenCapKeys[$capKey] = $true
            $capDetail = Get-AvdRegionalCapacityStatus -SubscriptionId $SubscriptionId -Region $hpRegion -VmSizes $poolSizes -Cloud $capCloud -RestInvoker $rest -AsDetail -Log $log
            if ($null -ne $capDetail) {
                $capRecords.Add([pscustomobject][ordered]@{
                    region                 = $capDetail.region
                    vmSizes                = @($capDetail.vmSizes)
                    regionalCapacityStatus = $capDetail.regionalCapacityStatus
                })
            }
        }
        if ($capRecords.Count -gt 0) {
            $writtenCap = Write-RebuildFile -Path (Join-Path $rebuildDir (Join-Path 'rest' 'compute-capacity.json')) -Data @($capRecords.ToArray()) -Label 'compute-capacity'
            $script:RebuildRest['compute-capacity'] = if ($null -ne $writtenCap) { @($writtenCap) } else { @() }
        }
    }
    return $rows
}

function Write-RebuildMap {
    <#
    .SYNOPSIS
        Maps one subscription's evidence onto the landing zone's parameters (lib/AvdRebuildMap.psm1)
        and writes <subscription>/rebuild/rebuild-map.json. Private: it holds names, prefixes and IDs.
    #>
    param([string]$SubscriptionId, [string]$SubDir, [hashtable]$Rows, [object[]]$RoleAssignments)
    try {
        # Get-LzRebuildMap returns its list with the unary comma; @() around it would wrap the list in a
        # second array, an empty map list included (first real run, 2026-10-21).
        $maps = Get-LzRebuildMap -Rows $Rows -Rest $script:RebuildRest -RoleAssignments $RoleAssignments -ParameterList $script:LzParameters
    } catch {
        Write-AvdLog "  Rebuild map failed: $($_.Exception.Message)" -Level WARN
        return
    }
    if (@($maps).Count -eq 0) { return }
    $null = Write-RebuildFile -Path (Join-Path $SubDir (Join-Path 'rebuild' 'rebuild-map.json')) -Data $maps -Label 'rebuild-map'
    foreach ($m in $maps) {
        $script:RebuildCoverage.Add([pscustomobject]@{ Subscription = $SubscriptionId; HostPool = ($m.hostPool -split '/')[-1]; Coverage = $m.coverage })
        Write-AvdLog "  Rebuild map for $(($m.hostPool -split '/')[-1]): $(@($m.coverage.Keys | Where-Object { $m.coverage[$_] } | ForEach-Object { "$($m.coverage[$_]) $_" }) -join ', ')."
    }
}

# endregion

# ---------------------------------------------
# region Module Bootstrap
# ---------------------------------------------

Write-AvdLog '==================================================='
try {
if ($Log) {
    $transcriptDir = if ($script:IsSummaryMode) { $OutputPath } else { $script:RootDir }
    New-Item -ItemType Directory -Path $transcriptDir -Force | Out-Null
    $transcriptName = if ($script:IsSummaryMode) { "collection-transcript-$Stamp.log" } else { 'collection-transcript.log' }
    $transcriptPath = Join-Path $transcriptDir $transcriptName
    Start-Transcript -Path $transcriptPath -Force | Out-Null
    $script:TranscriptStarted = $true
}

Write-AvdLog ' AVD Current State Collector'
Write-AvdLog '==================================================='
Write-AvdLog "Run timestamp : $script:Timestamp"
Write-AvdLog "Mode          : $Mode"
if ($AsBuilt -and $script:IsSummaryMode) {
    Write-AvdLog "Ignoring -AsBuilt in Summary/-Light mode; -AsBuilt requires a Full evidence package." -Level WARN
}
Write-AvdLog "Output target : $(if ($script:IsSummaryMode) { $OutputPath } else { $script:RootDir })"
if ($script:IsCloudShell) {
    Write-AvdLog "Environment   : Azure Cloud Shell detected -- output defaults to ~/clouddrive for persistence."
}

$script:UseAzCli = $false
if ($script:IsSummaryMode) {
    $azAccountsAvail = Get-Module -ListAvailable -Name 'Az.Accounts'
    if ($azAccountsAvail) {
        Import-Module 'Az.Accounts' -ErrorAction Stop
    } elseif (Get-Command 'az' -ErrorAction SilentlyContinue) {
        $script:UseAzCli = $true
    } else {
        Assert-AvdModule -ModuleName 'Az.Accounts' -AutoInstall:$AutoInstallModules
    }
} else {
    # Resource Graph and REST go through Invoke-AzRestMethod (Az.Accounts). Az.Resources keeps the
    # policy and role assignment datasets and the access check.
    foreach ($mod in @('Az.Accounts', 'Az.Resources')) {
        Assert-AvdModule -ModuleName $mod -AutoInstall:$AutoInstallModules
    }
}

Write-AvdLog "Azure client ready (mode: $Mode)."

# Rebuild-fidelity reads (docs/rebuild-fidelity-spec.md): pure helpers and the scope of what is read.
Import-Module (Join-Path $PSScriptRoot 'lib/AvdRebuild.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib/AvdPortalState.psm1') -Force
if ($script:IsSummaryMode) {
    Import-Module (Join-Path $PSScriptRoot 'lib/AvdSummary.psm1') -Force
} else {
    Import-Module (Join-Path $PSScriptRoot 'lib/AvdRebuildMap.psm1') -Force
    $script:RebuildScope    = Get-RebuildScope -Path (Join-Path $PSScriptRoot 'rebuild/scope.json')
    $script:RebuildReads    = [System.Collections.Generic.List[psobject]]::new()
    $script:RebuildWithheld = [System.Collections.Generic.List[psobject]]::new()
    $script:RebuildCoverage = [System.Collections.Generic.List[psobject]]::new()
    $script:RebuildRest     = @{}
    $script:LzParameters    = Get-Content -Raw -Path (Join-Path $PSScriptRoot 'rebuild/lz-parameters.json') | ConvertFrom-Json
    $script:SelectedPlanes  = Resolve-AvdPlanes -Planes $Planes
    $script:PlanesCollected = [ordered]@{}
    $script:AzureRbacInsufficientScope = $false
    Write-AvdLog "Planes target : $($script:SelectedPlanes -join ', ')"
    Write-AvdLog "Rebuild scope : $(@($script:RebuildScope.resourceGraph).Count) Resource Graph types, $(@($script:RebuildScope.rest).Count) REST reads (landing zone $($script:RebuildScope.landingZoneCommit.Substring(0, 7)))."
}

# endregion

# ---------------------------------------------
# region Authentication
# ---------------------------------------------

$context = $null
if (-not $script:UseAzCli) {
    $context = Get-AzContext -ErrorAction SilentlyContinue
    if (-not $context -and $script:IsSummaryMode -and (Get-Command 'az' -ErrorAction SilentlyContinue)) {
        $azCheck = & az account show --output json 2>$null
        if ($LASTEXITCODE -eq 0 -and $azCheck) {
            $script:UseAzCli = $true
        }
    }
}

if ($script:UseAzCli) {
    $azAccountRaw = & az account show --output json 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $azAccountRaw) {
        throw 'No active Azure CLI session. Run az login or Connect-AzAccount.'
    }
    $azAcct = $azAccountRaw | ConvertFrom-Json
    $context = [pscustomobject]@{
        Account     = [pscustomobject]@{ Id = "$(Get-PropValue $azAcct @('user.name') 'az-cli')" }
        Tenant      = [pscustomobject]@{ Id = "$(Get-PropValue $azAcct @('tenantId') '')" }
        Environment = [pscustomobject]@{ Name = "$(Get-PropValue $azAcct @('environmentName') 'AzureCloud')" }
    }
} else {
    if (-not $context) {
        $targetAzEnv = if ($Cloud -eq 'usgov') { 'AzureUSGovernment' } else { 'AzureCloud' }
        Write-AvdLog "No active Azure context -- launching interactive login ($targetAzEnv) ..."
        try {
            Connect-AzAccount -Environment $targetAzEnv -ErrorAction Stop | Out-Null
            $context = Get-AzContext
        } catch {
            Write-AvdLog "Authentication failed: $($_.Exception.Message)" -Level ERROR
            throw "Unable to authenticate to $targetAzEnv. Exiting."
        }
    }
}

$activeAzEnv = "$(Get-PropValue $context @('Environment.Name') 'AzureCloud')"
if ([string]::IsNullOrWhiteSpace($Cloud)) {
    if ($activeAzEnv -eq 'AzureUSGovernment') {
        $Cloud = 'usgov'
    } elseif ($activeAzEnv -eq 'AzureCloud') {
        $Cloud = 'commercial'
    } else {
        throw "Unsupported Azure environment '$activeAzEnv'. Pass -Cloud commercial or -Cloud usgov."
    }
}
$cloudConfig = Resolve-AvdCloudEnvironment -Cloud $Cloud
$expectedAzEnv = "$(Get-RebuildValue $cloudConfig 'azPowerShellEnvironment' 'AzureCloud')"
if ($activeAzEnv -ne $expectedAzEnv) {
    throw "Cloud environment mismatch: -Cloud is '$Cloud' (expects Az environment '$expectedAzEnv') but active AzContext is '$activeAzEnv'."
}
if (-not $script:IsSummaryMode -and ($script:SelectedPlanes | Where-Object { $_ -in @('entra', 'intune', 'm365') })) {
    if (Get-Command Get-MgContext -ErrorAction SilentlyContinue) {
        $mgCtx = Get-MgContext -ErrorAction SilentlyContinue
        if ($null -ne $mgCtx -and $null -ne $mgCtx.PSObject.Properties['Environment'] -and -not [string]::IsNullOrWhiteSpace("$($mgCtx.Environment)")) {
            $expectedMgEnv = "$(Get-RebuildValue $cloudConfig 'mgGraphEnvironment' 'Global')"
            if ("$($mgCtx.Environment)" -ne $expectedMgEnv) {
                throw "Cloud environment mismatch: -Cloud is '$Cloud' (expects MgGraph environment '$expectedMgEnv') but active MgContext is '$($mgCtx.Environment)'."
            }
        }
    }
}
Write-AvdLog "Authenticated to cloud: $Cloud / $activeAzEnv."

# endregion

# ---------------------------------------------
# region Subscription Discovery
# ---------------------------------------------

Write-AvdLog 'Discovering subscriptions ...'
if ($script:UseAzCli) {
    $azSubsRaw = & az account list --output json 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $azSubsRaw) {
        throw 'Failed to list subscriptions via Azure CLI.'
    }
    $allSubs = @($azSubsRaw | ConvertFrom-Json |
        Where-Object { $_.state -eq 'Enabled' } |
        ForEach-Object { [pscustomobject]@{ Id = $_.id; Name = $_.name; State = $_.state } } |
        Sort-Object Name)
} else {
    # @() because one typed subscription object has no .Count under Set-StrictMode (first real run, 2026-10-21).
    $allSubs = @(Get-AzSubscription -ErrorAction Stop |
        Where-Object { $_.State -eq 'Enabled' } |
        Sort-Object Name)
}

if ($allSubs.Count -eq 0) {
    Write-AvdLog 'No enabled subscriptions visible to this identity.' -Level ERROR
    throw 'No enabled subscriptions found.'
}

Write-AvdLog "Found $($allSubs.Count) enabled subscription(s)."

if ($SubscriptionNames -and $SubscriptionNames.Count -gt 0) {
    $filtered = @($allSubs | Where-Object { $SubscriptionNames -contains $_.Name })
    $missing  = $SubscriptionNames | Where-Object { $_ -notin $allSubs.Name }
    if ($missing) {
        foreach ($m in $missing) {
            Write-AvdLog "Requested subscription '$m' not found or not enabled." -Level WARN
        }
    }
    if ($filtered.Count -eq 0) {
        Write-AvdLog 'None of the requested subscriptions are accessible.' -Level ERROR
        throw 'No matching subscriptions. Exiting.'
    }
    $targetSubs = $filtered
    Write-AvdLog "Filtered to $($targetSubs.Count) subscription(s) by name."
} else {
    $targetSubs = $allSubs
    Write-AvdLog "Targeting all $($targetSubs.Count) enabled subscription(s)."
}

# endregion

if ($script:IsSummaryMode) {
    $armBase = "$(Get-RebuildValue $cloudConfig 'armEndpoint' 'https://management.azure.com')".TrimEnd('/')
    if ($script:UseAzCli) {
        $summaryGraph = {
            param($body)
            $payload = $body | ConvertTo-Json -Depth 5 -Compress
            $tmpFile = [System.IO.Path]::GetTempFileName()
            try {
                [System.IO.File]::WriteAllText($tmpFile, $payload, (New-Object System.Text.UTF8Encoding($false)))
                $out = & az rest --method post --url "$armBase/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01" --body "@$tmpFile" --headers 'Content-Type=application/json' --output json 2>&1
                $code = if ($LASTEXITCODE -eq 0) { 200 } else { 500 }
                return @{ StatusCode = $code; Content = ($out | Out-String) }
            } finally {
                if (Test-Path $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
            }
        }
        $summaryRest = {
            param($path)
            $url = if ("$path" -match '^https?://') { "$path" } else { "$armBase$path" }
            $out = & az rest --method get --url $url --output json 2>&1
            $code = if ($LASTEXITCODE -eq 0) { 200 } else { 500 }
            return @{ StatusCode = $code; Content = ($out | Out-String) }
        }
    } else {
        $summaryGraph = {
            param($body)
            $r = Invoke-AzRestMethod -Method POST -Path '/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -Payload ($body | ConvertTo-Json -Depth 5 -Compress)
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
        $summaryRest = {
            param($path)
            $r = Invoke-AzRestMethod -Method GET -Path $path
            @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
        }
    }

    $summaryLog = { param($Message, $Level) Write-AvdLog $Message -Level $Level }
    $subSummaries = [System.Collections.Generic.List[psobject]]::new()
    $skippedSummarySubs = [System.Collections.Generic.List[psobject]]::new()

    foreach ($sub in $targetSubs) {
        $subName = $sub.Name
        $subId   = $sub.Id
        Write-AvdLog "Summarizing subscription: $subName"
        if (-not $script:UseAzCli) {
            try {
                Set-AzContext -SubscriptionId $subId -ErrorAction Stop | Out-Null
            } catch {
                Write-AvdLog "Cannot set context for '$subName': $($_.Exception.Message)" -Level WARN
                $skippedSummarySubs.Add([pscustomobject]@{
                    SubscriptionName = $subName; SubscriptionId = $subId
                    Status = 'ContextFailed'; Reason = $_.Exception.Message
                })
                continue
            }
        }
        $res = Invoke-AvdSummarySubscription -SubscriptionId $subId -SubscriptionName $subName `
            -GraphInvoker $summaryGraph -RestInvoker $summaryRest -Log $summaryLog -IncludeIds:$IncludeIds
        $subSummaries.Add($res)
    }

    $inventory = New-AvdSummaryInventory `
        -SubscriptionSummaries $subSummaries.ToArray() `
        -SkippedSubscriptions $skippedSummarySubs.ToArray() `
        -Stamp $Stamp `
        -TenantId "$($context.Tenant.Id)" `
        -Warnings $script:Warnings.ToArray() `
        -IncludeIds:$IncludeIds

    $written = Write-AvdSummaryInventory -Inventory $inventory -OutputPath $OutputPath -IncludeIds:$IncludeIds

    Write-AvdLog '==================================================='
    Write-AvdLog ' Summary Collection Complete'
    Write-AvdLog '==================================================='
    Write-AvdLog "Summary         : $($written.Summary)"
    Write-AvdLog "Markdown        : $($written.MdPath)"
    Write-AvdLog "JSON            : $($written.JsonPath)"
    Write-AvdLog '==================================================='

    $stateStatus = if ($inventory.totals.subscriptionsCollected -eq 0) { 'failed' } elseif ($inventory.totals.subscriptionsSkipped -gt 0) { 'partial' } else { 'done' }
    $stateCounts = @{
        subscriptions = [int]$inventory.totals.subscriptionsCollected
        skipped       = [int]$inventory.totals.subscriptionsSkipped
        datasets      = 7
        rows          = [int]$inventory.totals.armResources
        hostPools     = [int]$inventory.totals.hostPools
        sessionHosts  = [int]$inventory.totals.sessionHosts
        warnings      = [int]@($inventory.warnings).Count
    }
    Write-Host (Get-AvdcsStateLine -Stage 'collect' -Status $stateStatus -Context @{ package = $Stamp } -Counts $stateCounts)
    return
}

# ---------------------------------------------
# region Create Output Structure
# ---------------------------------------------

New-Item -ItemType Directory -Path $script:RootDir -Force | Out-Null

# Record module versions
$moduleVersions = Get-AzModuleVersion
$mvPath = Join-Path $script:RootDir 'az-module-versions'
$null = Export-AvdCsvSafe  -Path "$mvPath.csv"  -Data $moduleVersions -DatasetName 'AzModuleVersions'
Export-AvdJsonSafe -Path "$mvPath.json" -Data $moduleVersions -DatasetName 'AzModuleVersions'
Write-AvdLog "Recorded Az module versions."

# endregion

# ---------------------------------------------
# region Per-Subscription Collection
# ---------------------------------------------

$grandTotals = @{}
$script:AcceleratorDetected = $false
$script:AcceleratorHasCustomScript = $false
$script:FederalAvdDetected = $false
$script:FederalAvdComponents = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

if ($script:SelectedPlanes -contains 'azure') {
foreach ($sub in $targetSubs) {
    $subName = $sub.Name
    $subId   = $sub.Id
    Write-AvdLog "-----------------------------------------------"
    Write-AvdLog "Subscription: $subName ($subId)"

    # Switch context
    try {
        Set-AzContext -SubscriptionId $subId -ErrorAction Stop | Out-Null
    } catch {
        Write-AvdLog "Cannot set context for '$subName': $($_.Exception.Message)" -Level WARN
        $script:SubscriptionResults.Add([pscustomobject]@{
            SubscriptionName = $subName; SubscriptionId = $subId
            Status = 'ContextFailed'; Reason = $_.Exception.Message
        })
        continue
    }

    # Access validation
    if (-not (Test-SubscriptionAccess -SubscriptionId $subId)) {
        Write-AvdLog "Read access validation failed for '$subName' -- skipping." -Level WARN
        $script:SubscriptionResults.Add([pscustomobject]@{
            SubscriptionName = $subName; SubscriptionId = $subId
            Status = 'AccessDenied'; Reason = 'Lightweight read validation failed.'
        })
        continue
    }

    Write-AvdLog "  Access validated."
    $folderName = ConvertTo-SafeFolderName -Name $subName
    $subDir = Join-Path $script:RootDir $folderName
    New-Item -ItemType Directory -Path $subDir -Force | Out-Null

    # Store counts for this subscription
    $subCounts = @{}

    # -- Resource Graph and REST reads (docs/rebuild-fidelity-spec.md) --
    # One read per resource type in rebuild/scope.json. The full objects go to rebuild/, and the
    # datasets below are built from the same rows, so the two never disagree.
    $rows = Read-RebuildEvidence -SubscriptionId $subId -SubDir $subDir

    # -- Core Resources --
    $resourceGroups = Invoke-AvdSafeCollect 'ResourceGroups' { Get-RebuildDataset -Name 'resource-groups' -Rows $rows }
    $subCounts['ResourceGroups'] = (Export-Dataset -SubDir $subDir -Name 'resource-groups' -Data $resourceGroups)

    $armResources = Invoke-AvdSafeCollect 'ARMResources' { Get-RebuildDataset -Name 'arm-resources' -Rows $rows }
    $subCounts['ARMResources'] = (Export-Dataset -SubDir $subDir -Name 'arm-resources' -Data $armResources)

    # -- Networking --
    $vnets = Invoke-AvdSafeCollect 'VirtualNetworks' { Get-RebuildDataset -Name 'virtual-networks' -Rows $rows }
    $subCounts['VirtualNetworks'] = (Export-Dataset -SubDir $subDir -Name 'virtual-networks' -Data $vnets)

    $subnets = Invoke-AvdSafeCollect 'Subnets' { Get-RebuildDataset -Name 'subnets' -Rows $rows }
    $subCounts['Subnets'] = (Export-Dataset -SubDir $subDir -Name 'subnets' -Data $subnets)

    $nsgs = Invoke-AvdSafeCollect 'NSGs' { Get-RebuildDataset -Name 'nsgs' -Rows $rows }
    $subCounts['NSGs'] = (Export-Dataset -SubDir $subDir -Name 'nsgs' -Data $nsgs)

    $nsgRules = Invoke-AvdSafeCollect 'NSGRules' { Get-RebuildDataset -Name 'nsg-rules' -Rows $rows }
    $subCounts['NSGRules'] = (Export-Dataset -SubDir $subDir -Name 'nsg-rules' -Data $nsgRules)

    $routeTables = Invoke-AvdSafeCollect 'RouteTables' { Get-RebuildDataset -Name 'route-tables' -Rows $rows }
    $subCounts['RouteTables'] = (Export-Dataset -SubDir $subDir -Name 'route-tables' -Data $routeTables)

    $publicIPs = Invoke-AvdSafeCollect 'PublicIPs' { Get-RebuildDataset -Name 'public-ips' -Rows $rows }
    $subCounts['PublicIPs'] = (Export-Dataset -SubDir $subDir -Name 'public-ips' -Data $publicIPs)

    # -- Compute --
    $vms = Invoke-AvdSafeCollect 'VirtualMachines' { Get-RebuildDataset -Name 'virtual-machines' -Rows $rows }
    $subCounts['VirtualMachines'] = (Export-Dataset -SubDir $subDir -Name 'virtual-machines' -Data $vms)

    $vmExtensions = Invoke-AvdSafeCollect 'VMExtensions' { Get-RebuildDataset -Name 'vm-extensions' -Rows $rows }
    $subCounts['VMExtensions'] = (Export-Dataset -SubDir $subDir -Name 'vm-extensions' -Data $vmExtensions)

    # -- Storage --
    $storageAccounts = Invoke-AvdSafeCollect 'StorageAccounts' { Get-RebuildDataset -Name 'storage-accounts' -Rows $rows }
    $canaryStorageCount = @($storageAccounts | Where-Object { Test-IsCanaryResource $_ }).Count
    if ($canaryStorageCount -gt 0) {
        Write-AvdLog "  Skipping data-plane probes for $canaryStorageCount canary-tagged storage account(s) (avd-security-canary=true)."
    }
    $subCounts['StorageAccounts'] = (Export-Dataset -SubDir $subDir -Name 'storage-accounts' -Data $storageAccounts)

    # -- Key Vault --
    $keyVaults = Invoke-AvdSafeCollect 'KeyVaults' { Get-RebuildDataset -Name 'key-vaults' -Rows $rows }
    $canaryKvCount = @($keyVaults | Where-Object { Test-IsCanaryResource $_ }).Count
    if ($canaryKvCount -gt 0) {
        Write-AvdLog "  Recording $canaryKvCount canary-tagged Key Vault(s) metadata-only (avd-security-canary=true; zero data-plane reads)."
    }
    $subCounts['KeyVaults'] = (Export-Dataset -SubDir $subDir -Name 'key-vaults' -Data $keyVaults)

    # -- Log Analytics --
    $logAnalytics = Invoke-AvdSafeCollect 'LogAnalyticsWorkspaces' { Get-RebuildDataset -Name 'log-analytics-workspaces' -Rows $rows }
    $subCounts['LogAnalyticsWorkspaces'] = (Export-Dataset -SubDir $subDir -Name 'log-analytics-workspaces' -Data $logAnalytics)

    # -- Recovery Services --
    $recVaults = Invoke-AvdSafeCollect 'RecoveryServicesVaults' { Get-RebuildDataset -Name 'recovery-services-vaults' -Rows $rows }
    $subCounts['RecoveryServicesVaults'] = (Export-Dataset -SubDir $subDir -Name 'recovery-services-vaults' -Data $recVaults)

    # -- Private Endpoints --
    $privateEndpoints = Invoke-AvdSafeCollect 'PrivateEndpoints' { Get-RebuildDataset -Name 'private-endpoints' -Rows $rows }
    $subCounts['PrivateEndpoints'] = (Export-Dataset -SubDir $subDir -Name 'private-endpoints' -Data $privateEndpoints)

    # Policy and role assignments stay on cmdlets: Get-AzPolicyAssignment -IncludeDescendent
    # includes assignments inherited from management groups and scoped to descendent resource
    # groups/resources, and Get-AzRoleAssignment adds display names from Graph.
    # Their full Resource Graph rows are saved under rebuild/ as well.

    # -- Policy Assignments --
    $policyAssignments = Invoke-AvdSafeCollect 'PolicyAssignments' {
        $policyDefCache = @{}
        $policyLookupState = @{ Count = 0 }
        $policyAllowlist = Get-AvdBuiltInPolicyAllowlist
        Get-AzPolicyAssignment -IncludeDescendent -ErrorAction SilentlyContinue |
            Select-Object @{N='DisplayName';E={ Get-PropValue $_ @('DisplayName','Properties.DisplayName') '' }},
                @{N='PolicyDefinitionId';E={ Get-PropValue $_ @('PolicyDefinitionId','Properties.PolicyDefinitionId') '' }},
                @{N='BuiltInDefinitionName';E={ Resolve-AvdBuiltInPolicyDefinitionName -Assignment $_ -DefinitionCache $policyDefCache -LookupState $policyLookupState -Allowlist $policyAllowlist }},
                @{N='Scope';E={ Get-PropValue $_ @('Scope','Properties.Scope') '' }},
                @{N='EnforcementMode';E={ Get-PropValue $_ @('EnforcementMode','Properties.EnforcementMode') '' }},
                @{N='AssignmentName';E={ $_.Name }},
                @{N='ResourceId';E={ Get-PropValue $_ @('Id','ResourceId') '' }}
    }
    $subCounts['PolicyAssignments'] = (Export-Dataset -SubDir $subDir -Name 'policy-assignments' -Data $policyAssignments)

    # -- Role Assignments --
    $roleAssignments = Invoke-AvdSafeCollect 'RoleAssignments' {
        Get-AzRoleAssignment -ErrorAction SilentlyContinue |
            Select-Object DisplayName, SignInName, RoleDefinitionName, Scope, ObjectType, ObjectId
    }
    $subCounts['RoleAssignments'] = (Export-Dataset -SubDir $subDir -Name 'role-assignments' -Data $roleAssignments)

    # -- Rebuild map: the landing zone parameters this estate maps to (docs/rebuild-fidelity-spec.md) --
    Write-RebuildMap -SubscriptionId $subId -SubDir $subDir -Rows $rows -RoleAssignments @($roleAssignments)

    # -- AVD Host Pools --
    $hostPools = Invoke-AvdSafeCollect 'AVDHostPools' { Get-RebuildDataset -Name 'avd-host-pools' -Rows $rows }
    $canaryHostPoolCount = @($hostPools | Where-Object { Test-IsCanaryResource $_ }).Count
    if ($canaryHostPoolCount -gt 0) {
        Write-AvdLog "  Recording $canaryHostPoolCount canary-tagged AVD Host Pool(s) metadata-only (avd-security-canary=true; zero session/data-plane probes)."
    }
    $subCounts['AVDHostPools'] = (Export-Dataset -SubDir $subDir -Name 'avd-host-pools' -Data $hostPools)

    # -- AVD Workspaces --
    $avdWorkspaces = Invoke-AvdSafeCollect 'AVDWorkspaces' { Get-RebuildDataset -Name 'avd-workspaces' -Rows $rows }
    $subCounts['AVDWorkspaces'] = (Export-Dataset -SubDir $subDir -Name 'avd-workspaces' -Data $avdWorkspaces)

    # -- AVD Application Groups --
    $appGroups = Invoke-AvdSafeCollect 'AVDApplicationGroups' { Get-RebuildDataset -Name 'avd-application-groups' -Rows $rows }
    $subCounts['AVDApplicationGroups'] = (Export-Dataset -SubDir $subDir -Name 'avd-application-groups' -Data $appGroups)

    # -- AVD Session Hosts --
    $sessionHosts = Invoke-AvdSafeCollect 'AVDSessionHosts' { Get-RebuildDataset -Name 'avd-session-hosts' -Rows $rows }
    $subCounts['AVDSessionHosts'] = (Export-Dataset -SubDir $subDir -Name 'avd-session-hosts' -Data $sessionHosts)

    # -- Accelerator v2 / FederalAVD component counts (from rebuild Resource Graph rows) --
    $accelTypeCounts = [ordered]@{
        'FunctionApps'   = 'microsoft.web/sites'
        'NetAppVolumes'  = 'microsoft.netapp/netappaccounts/capacitypools/volumes'
        'TemplateSpecs'  = 'microsoft.resources/templatespecs'
        'VmApplications' = 'microsoft.compute/galleries/applications'
        'Workbooks'      = 'microsoft.insights/workbooks'
    }
    foreach ($label in $accelTypeCounts.Keys) {
        $typeKey = $accelTypeCounts[$label]
        $typeRows = @(if ($rows.ContainsKey($typeKey)) { $rows[$typeKey] })
        $subCounts[$label] = $typeRows.Count
    }

    # -- Record subscription outcome --
    $rgRows = @(if ($rows.ContainsKey('microsoft.resources/subscriptions/resourcegroups')) { $rows['microsoft.resources/subscriptions/resourcegroups'] })
    $hasServiceObjectsRg = @($rgRows | Where-Object { "$(Get-PropValue $_ 'name' '')" -like '*-service-objects' }).Count -gt 0
    $hasPoolComputeRg = @($rgRows | Where-Object { "$(Get-PropValue $_ 'name' '')" -like '*-pool-compute' }).Count -gt 0
    $hasAccelTag = @($rgRows | Where-Object {
        $rgTags = Get-PropValue $_ 'tags' $null
        $null -ne $rgTags -and (
            "$(Get-PropValue $rgTags 'ServiceWorkload' '')" -eq 'AVD' -or
            -not [string]::IsNullOrWhiteSpace("$(Get-PropValue $rgTags 'FSLogixPath' '')")
        )
    }).Count -gt 0
    if ($hasAccelTag -or ($hasServiceObjectsRg -and $hasPoolComputeRg)) {
        $script:AcceleratorDetected = $true
        $extRows = @(if ($rows.ContainsKey('microsoft.compute/virtualmachines/extensions')) { $rows['microsoft.compute/virtualmachines/extensions'] })
        if (@($extRows | Where-Object { "$(Get-PropValue $_ 'properties.type' '')" -eq 'CustomScriptExtension' }).Count -gt 0) {
            $script:AcceleratorHasCustomScript = $true
        }
    }
    $fedPattern = 'shr|sessionhostreplacer|storagequotamanager|fslogixprofilemanagement|imagevalidation|federalavd'
    $webSiteRows = @(if ($rows.ContainsKey('microsoft.web/sites')) { $rows['microsoft.web/sites'] })
    $templateSpecRows = @(if ($rows.ContainsKey('microsoft.resources/templatespecs')) { $rows['microsoft.resources/templatespecs'] })
    $anfVolRows = @(if ($rows.ContainsKey('microsoft.netapp/netappaccounts/capacitypools/volumes')) { $rows['microsoft.netapp/netappaccounts/capacitypools/volumes'] })
    if (@($webSiteRows | Where-Object { "$(Get-PropValue $_ 'name' '')" -match $fedPattern }).Count -gt 0) {
        $script:FederalAvdDetected = $true
        [void]$script:FederalAvdComponents.Add('Function Apps')
    }
    if (@($templateSpecRows | Where-Object { "$(Get-PropValue $_ 'name' '')" -match $fedPattern }).Count -gt 0) {
        $script:FederalAvdDetected = $true
        [void]$script:FederalAvdComponents.Add('Template Specs')
    }
    if ($anfVolRows.Count -gt 0 -and @($hostPools).Count -gt 0) {
        $script:FederalAvdDetected = $true
        [void]$script:FederalAvdComponents.Add('Azure NetApp Files volumes')
    }
    $script:SubscriptionResults.Add([pscustomobject]@{
        SubscriptionName = $subName
        SubscriptionId   = $subId
        Status           = 'Collected'
        Reason           = ''
    })

    foreach ($k in $subCounts.Keys) {
        if ($grandTotals.ContainsKey($k)) { $grandTotals[$k] += $subCounts[$k] }
        else { $grandTotals[$k] = $subCounts[$k] }
    }

    Write-AvdLog "Subscription '$subName' collection complete."
}
}

$collectedSubs = @($script:SubscriptionResults | Where-Object { $_.Status -eq 'Collected' })
$skippedSubs   = @($script:SubscriptionResults | Where-Object { $_.Status -ne 'Collected' })

if ($script:SelectedPlanes -notcontains 'azure') {
    $script:PlanesCollected['azure'] = [ordered]@{ status = 'skipped'; reason = 'not-selected' }
} elseif ($collectedSubs.Count -gt 0 -and $skippedSubs.Count -eq 0 -and -not $script:AzureRbacInsufficientScope) {
    $script:PlanesCollected['azure'] = [ordered]@{ status = 'collected' }
} elseif ($collectedSubs.Count -gt 0) {
    $script:PlanesCollected['azure'] = [ordered]@{ status = 'partial'; reason = 'insufficient-scope' }
} elseif ($script:AzureRbacInsufficientScope) {
    $script:PlanesCollected['azure'] = [ordered]@{ status = 'skipped'; reason = 'insufficient-scope' }
} else {
    $script:PlanesCollected['azure'] = [ordered]@{ status = 'unconsented'; reason = 'insufficient-scope' }
}

$graphBase = Resolve-AvdScopeUri -UriPattern 'https://{graphHost}' -Cloud $Cloud
$useMgGraphForPlanes = $false
if ((Get-Command Invoke-MgGraphRequest -ErrorAction SilentlyContinue) -and (Get-Command Get-MgContext -ErrorAction SilentlyContinue)) {
    $activeMgCtx = Get-MgContext -ErrorAction SilentlyContinue
    if ($null -ne $activeMgCtx) {
        $useMgGraphForPlanes = $true
    }
}

$planeRestInvoker = {
    param($uri)
    if ($useMgGraphForPlanes -and ([string]$uri).StartsWith("$graphBase/", [System.StringComparison]::OrdinalIgnoreCase)) {
        return (Invoke-AvdHttpWithRetry -MaxRetries 0 -Operation {
            try {
                $raw = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType Json -ErrorAction Stop
                return @{ StatusCode = 200; Content = [string]$raw; Headers = @{} }
            } catch {
                $info = Get-AvdHttpErrorInfo -ErrorRecord $_
                return @{ StatusCode = $info.StatusCode; Content = $info.Content; Headers = $info.Headers }
            }
        })
    }
    return (Invoke-AvdHttpWithRetry -MaxRetries 0 -Operation {
        $r = Invoke-AzRestMethod -Method GET -Uri $uri
        @{ StatusCode = $r.StatusCode; Content = $r.Content; Headers = if ($null -ne $r.PSObject.Properties['Headers']) { $r.Headers } else { $null } }
    })
}

$powerPlatformRestInvoker = {
    param($uri)
    Invoke-AvdPowerPlatformRestGet -Uri $uri -Cloud $Cloud -MaxRetries 0
}

$planeFiles = [ordered]@{}
if ($script:SelectedPlanes -contains 'azure') {
    $azureFiles = @(Get-ChildItem -Path $script:RootDir -Recurse -File -Filter '*.json' |
        Where-Object { $_.FullName -match '[\\/]rebuild[\\/]' } |
        ForEach-Object { $_.FullName.Replace($script:RootDir + [IO.Path]::DirectorySeparatorChar, '').Replace('\', '/') } |
        Sort-Object)
    $planeFiles['azure'] = $azureFiles
}

$teamsVdiInvoker = $null
if (Get-Command Get-CsTeamsVdiPolicy -ErrorAction SilentlyContinue) {
    $teamsVdiInvoker = { param($cmd) & $cmd }
}

if (-not $script:IsSummaryMode -and $useMgGraphForPlanes -and @($script:SelectedPlanes | Where-Object { $_ -in @('entra', 'intune', 'm365') }).Count -gt 0) {
    $null = Assert-AvdReadOnlyMgContext -Context $activeMgCtx
}

foreach ($plane in @('entra', 'intune', 'm365', 'power-platform')) {
    if ($script:SelectedPlanes -notcontains $plane) {
        $script:PlanesCollected[$plane] = [ordered]@{ status = 'skipped'; reason = 'not-selected' }
        continue
    }
    Write-AvdLog "Collecting plane: $plane ..."
    $res = switch ($plane) {
        'entra'          { Get-AvdStateEntra -Invoker $planeRestInvoker -Cloud $Cloud }
        'intune'         { Get-AvdStateIntune -Invoker $planeRestInvoker -Cloud $Cloud }
        'm365'           { Get-AvdStateM365 -Invoker $planeRestInvoker -TeamsInvoker $teamsVdiInvoker -Cloud $Cloud }
        'power-platform' { Get-AvdStatePowerPlatform -Invoker $powerPlatformRestInvoker -Cloud $Cloud }
    }
    $planeState = [ordered]@{ status = $res.Status }
    if ($res.ContainsKey('Reason') -and $res.Reason) { $planeState['reason'] = $res.Reason }
    $script:PlanesCollected[$plane] = $planeState
    if ($res.Data -and $res.Data.Keys.Count -gt 0) {
        $planeDir = Join-Path $script:RootDir $plane
        $writtenPlaneFiles = [System.Collections.Generic.List[string]]::new()
        foreach ($dsKey in $res.Data.Keys) {
            $written = Write-RebuildFile -Path (Join-Path $planeDir "$dsKey.json") -Data @($res.Data[$dsKey]) -Label "$plane/$dsKey"
            if ($null -ne $written) {
                $writtenPlaneFiles.Add("$plane/$dsKey.json")
            }
        }
        $planeFiles[$plane] = @($writtenPlaneFiles.ToArray())
    }
}

$blueprint = New-AvdRebuildBlueprint -Cloud $Cloud -LandingZoneCommit $script:RebuildScope.landingZoneCommit `
    -PlanesCollected $script:PlanesCollected -PlaneFiles $planeFiles -Withheld @($script:RebuildWithheld.ToArray())
$null = Write-RebuildFile -Path (Join-Path $script:RootDir (Join-Path 'rebuild' 'blueprint.json')) -Data $blueprint -Label 'rebuild/blueprint'

# endregion

# ---------------------------------------------
# region Summary Generation
# ---------------------------------------------

Write-AvdLog 'Generating summary ...'

$summaryLines = [System.Collections.Generic.List[string]]::new()
function Add-Line { param([string]$L='') $summaryLines.Add($L) }

Add-Line "# AVD Current State -- Collection Summary"
Add-Line ""
Add-Line "**Generated:** $((Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss')) UTC"
Add-Line "**Identity:** $($context.Account.Id)"
Add-Line "**Tenant:** $($context.Tenant.Id)"
Add-Line "**Subscriptions collected:** $($collectedSubs.Count) of $($targetSubs.Count) targeted"
Add-Line ""
Add-Line "---"
Add-Line ""

# Executive Summary
Add-Line "## Executive Summary"
Add-Line ""
Add-Line ("This evidence package captures a point-in-time inventory of the Azure environment " +
          "as seen through an Azure Virtual Desktop (AVD) lens. It documents host pools, " +
          "workspaces, application groups, session hosts, and the supporting platform infrastructure " +
          "(networking, storage, identity, monitoring, security) across $($collectedSubs.Count) subscription(s).")
Add-Line ""
Add-Line ("**Important:** This is a current-state inventory. It is not a production-readiness " +
          "certification, a compliance attestation, or a full target-state gap analysis.")
Add-Line ""

# AVD Workload Summary
Add-Line "## AVD Workload Overview"
Add-Line ""
$hpCount  = if ($grandTotals.ContainsKey('AVDHostPools'))         { $grandTotals['AVDHostPools'] }         else { 0 }
$wsCount  = if ($grandTotals.ContainsKey('AVDWorkspaces'))        { $grandTotals['AVDWorkspaces'] }        else { 0 }
$agCount  = if ($grandTotals.ContainsKey('AVDApplicationGroups')) { $grandTotals['AVDApplicationGroups'] } else { 0 }
$shCount  = if ($grandTotals.ContainsKey('AVDSessionHosts'))      { $grandTotals['AVDSessionHosts'] }      else { 0 }

Add-Line "| Component | Count |"
Add-Line "|---|---|"
Add-Line "| Host Pools | $hpCount |"
Add-Line "| Workspaces | $wsCount |"
Add-Line "| Application Groups | $agCount |"
Add-Line "| Session Hosts | $shCount |"
Add-Line ""

if ($hpCount -eq 0) {
    Add-Line "> **Note:** No AVD host pools were discovered. The environment may not yet have AVD deployed, or the collector identity may lack `Desktop Virtualization Reader` permissions."
    Add-Line ""
}

# Rebuild-fidelity reads
Add-Line "## Rebuild Evidence"
Add-Line ""
$readsFailed = @($script:RebuildReads | Where-Object { $_.Status -ne 'ok' })
Add-Line ("Full Azure objects for what a landing zone rebuild needs are under each subscription's ``rebuild/`` folder " +
          "(scope: ``rebuild/scope.json``, landing zone $($script:RebuildScope.landingZoneCommit.Substring(0, 7))). " +
          "Secrets are never collected: a rebuild recreates them.")
Add-Line ""
Add-Line "| Reads | Failed | Files withheld by the secret scan |"
Add-Line "|---|---|---|"
Add-Line "| $($script:RebuildReads.Count) | $($readsFailed.Count) | $($script:RebuildWithheld.Count) |"
Add-Line ""
foreach ($f in $readsFailed) { Add-Line "- $($f.Read): $($f.Status)" }
if ($readsFailed.Count -gt 0) { Add-Line "" }
if ($script:RebuildCoverage.Count -gt 0) {
    $statuses = @(Get-LzStatusList)
    Add-Line "Landing zone parameters per host pool ($(@($script:LzParameters.parameters).Count) in all; ``rebuild/rebuild-map.json`` has each value and its evidence):"
    Add-Line ""
    Add-Line ("| Host pool | " + ($statuses -join ' | ') + " |")
    Add-Line ("|---|" + (($statuses | ForEach-Object { '---' }) -join '|') + "|")
    foreach ($c in $script:RebuildCoverage) { Add-Line ("| $($c.HostPool) | " + (($statuses | ForEach-Object { $c.Coverage[$_] }) -join ' | ') + " |") }
    Add-Line ""
}

# Per-subscription detail
Add-Line "## Subscription Detail"
Add-Line ""
foreach ($sr in $script:SubscriptionResults) {
    if ($sr.Status -eq 'Collected') {
        Add-Line "### $($sr.SubscriptionName)"
        Add-Line "- **Subscription ID:** $($sr.SubscriptionId)"
        Add-Line "- **Status:** Collected"
        Add-Line ""
    } else {
        Add-Line "### $($sr.SubscriptionName) *(skipped)*"
        Add-Line "- **Subscription ID:** $($sr.SubscriptionId)"
        Add-Line "- **Status:** $($sr.Status) -- $($sr.Reason)"
        Add-Line ""
    }
}

# Platform inventory totals
Add-Line "## Supporting Platform Inventory"
Add-Line ""
Add-Line "| Dataset | Total Across Subscriptions |"
Add-Line "|---|---|"

$datasetOrder = @(
    'ResourceGroups', 'ARMResources', 'VirtualNetworks', 'Subnets', 'NSGs', 'NSGRules',
    'RouteTables', 'PublicIPs', 'VirtualMachines', 'VMExtensions', 'StorageAccounts',
    'KeyVaults', 'LogAnalyticsWorkspaces', 'RecoveryServicesVaults', 'PrivateEndpoints',
    'PolicyAssignments', 'RoleAssignments', 'FunctionApps', 'NetAppVolumes',
    'TemplateSpecs', 'VmApplications', 'Workbooks'
)

foreach ($ds in $datasetOrder) {
    $ct = if ($grandTotals.ContainsKey($ds)) { $grandTotals[$ds] } else { 0 }
    Add-Line "| $ds | $ct |"
}
Add-Line ""

# Architecture observations
Add-Line "## Architecture & Platform Observations"
Add-Line ""
$vnetCount = if ($grandTotals.ContainsKey('VirtualNetworks')) { $grandTotals['VirtualNetworks'] } else { 0 }
$peCount   = if ($grandTotals.ContainsKey('PrivateEndpoints')) { $grandTotals['PrivateEndpoints'] } else { 0 }
$vmCount   = if ($grandTotals.ContainsKey('VirtualMachines')) { $grandTotals['VirtualMachines'] } else { 0 }
$saCount   = if ($grandTotals.ContainsKey('StorageAccounts')) { $grandTotals['StorageAccounts'] } else { 0 }
$kvCount   = if ($grandTotals.ContainsKey('KeyVaults')) { $grandTotals['KeyVaults'] } else { 0 }
$laCount   = if ($grandTotals.ContainsKey('LogAnalyticsWorkspaces')) { $grandTotals['LogAnalyticsWorkspaces'] } else { 0 }
$rtCount   = if ($grandTotals.ContainsKey('RouteTables')) { $grandTotals['RouteTables'] } else { 0 }

Add-Line "- **Networking:** $vnetCount virtual network(s) discovered across all subscriptions providing the backbone for AVD session host connectivity."
if ($peCount -gt 0) {
    Add-Line "- **Private Endpoints:** $peCount private endpoint(s) detected, indicating use of private connectivity for platform services."
}
if ($rtCount -gt 0) {
    Add-Line "- **Routing:** $rtCount route table(s) present, which may affect AVD session host traffic patterns (e.g., forced tunneling, NVA routing)."
}
Add-Line "- **Compute:** $vmCount virtual machine(s) total, including any session hosts, image-authoring VMs, and supporting infrastructure."
Add-Line "- **Storage:** $saCount storage account(s), which may include FSLogix profile containers, MSIX app attach shares, or diagnostic storage."
if ($kvCount -gt 0) {
    Add-Line "- **Key Vault:** $kvCount Key Vault(s) available for certificate, secret, and key management supporting AVD or related services."
}
if ($laCount -gt 0) {
    Add-Line "- **Monitoring:** $laCount Log Analytics workspace(s) providing potential AVD diagnostics and monitoring integration."
}
if ($script:AcceleratorDetected) {
    $cseNote = if ($script:AcceleratorHasCustomScript) { ' CustomScriptExtension is present on session host VMs; its protectedSettings for FSLogix configuration are not readable via ARM.' } else { '' }
    Add-Line "- **AVD Accelerator layout:** Multi-resource-group AVD Landing Zone Accelerator markers detected (``ServiceWorkload=AVD`` / ``FSLogixPath`` tags or ``*-service-objects`` and ``*-pool-compute`` groups).$cseNote"
}
if ($script:FederalAvdDetected) {
    $fedList = (@($script:FederalAvdComponents) | Sort-Object) -join ', '
    Add-Line "- **AVD Accelerator v2 / FederalAVD components:** Detected alongside AVD workloads ($fedList)."
}
Add-Line ""

# Warnings
Add-Line "## Warnings"
Add-Line ""
if ($script:Warnings.Count -gt 0) {
    foreach ($w in $script:Warnings) {
        Add-Line "- $w"
    }
} else {
    Add-Line "No warnings recorded."
}
Add-Line ""

# Stakeholder takeaways
Add-Line "## Stakeholder Takeaways"
Add-Line ""
Add-Line "1. This package provides a factual snapshot of the Azure environment as discovered by the collector identity at the time of execution."
Add-Line "2. All AVD-specific resources (host pools, workspaces, application groups, session hosts) and supporting platform components (networking, storage, identity, monitoring) are inventoried."
Add-Line "3. Review the per-subscription CSV and JSON files for detailed resource-level evidence."
Add-Line "4. Any subscriptions that were skipped due to access issues are noted above -- expand permissions and re-run if coverage is incomplete."
Add-Line "5. Pair this inventory with a design workshop or assessment to translate current state into actionable recommendations."
Add-Line ""

Add-Line "## Scope & Limitations"
Add-Line ""
Add-Line "- This collector reads control-plane APIs only across the selected planes ($($script:SelectedPlanes -join ', ')), strips secrets before writing, and produces a rebuild blueprint in rebuild/blueprint.json. It does not inspect OS-level configuration, Group Policy, or FSLogix registry settings outside ARM-exposed Run Command parameters."
Add-Line "- Session host details depend on the AVD control plane; powered-off or unregistered hosts may show limited metadata."
Add-Line "- The collector does not modify any resources. It is read-only."
Add-Line "- Network and security datasets reflect ARM-level configuration. Effective NSG rules, NVA inspection, and DNS resolution behavior require separate validation."
Add-Line ""
Add-Line ""
$script:RunEndUtc = (Get-Date).ToUniversalTime()
$elapsedSeconds = [math]::Max(0, ($script:RunEndUtc - $script:RunStartUtc).TotalSeconds)
$execHost = if ($script:IsCloudShell) { 'CloudShell' } else { 'Local' }
$runtimeEdition = if ($PSVersionTable.ContainsKey('PSEdition')) { "$($PSVersionTable.PSEdition)" } else { 'Desktop' }
$azSummary = (@($moduleVersions | Where-Object { $_ } | ForEach-Object { "$($_.Name) $($_.VersionString)" }) -join '; ')
if ([string]::IsNullOrWhiteSpace($azSummary)) { $azSummary = 'none detected' }
$reportModule = Join-Path $PSScriptRoot 'lib/AvdReport.psm1'
$reportModuleLoaded = $false
if (Test-Path -LiteralPath $reportModule) {
    try {
        Import-Module $reportModule -Force
        $reportModuleLoaded = $true
    } catch {
        Write-AvdLog "Report module load skipped: $($_.Exception.Message)"
    }
}
if ($reportModuleLoaded -and (Get-Command Format-AvdcsProvenanceMarkdown -ErrorAction SilentlyContinue)) {
    $provLines = Format-AvdcsProvenanceMarkdown `
        -ScriptName 'avd_current_state_collector.ps1' `
        -ScriptVersion $script:CollectorVersion `
        -StartUtc $script:RunStartUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'") `
        -EndUtc $script:RunEndUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'") `
        -ElapsedSeconds $elapsedSeconds `
        -PowerShellVersion "$($PSVersionTable.PSVersion)" `
        -PowerShellEdition $runtimeEdition `
        -ExecutionHost $execHost `
        -Cloud $Cloud `
        -Planes $script:SelectedPlanes `
        -AzModuleSummary $azSummary `
        -WarningCount $script:Warnings.Count `
        -Redacted $false
    foreach ($pl in $provLines) { Add-Line $pl }
} else {
    Add-Line "## Report Provenance"
    Add-Line ""
    Add-Line "| Field | Value |"
    Add-Line "|---|---|"
    Add-Line "| Script | ``avd_current_state_collector.ps1`` |"
    Add-Line "| Version | ``$script:CollectorVersion`` |"
    Add-Line "| Started (UTC) | $($script:RunStartUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) |"
    Add-Line "| Completed (UTC) | $($script:RunEndUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) |"
    Add-Line "| Execution Host | $execHost |"
    Add-Line "| Warnings | $($script:Warnings.Count) |"
    Add-Line ""
    Add-Line "---"
    Add-Line ""
    Add-Line "**Report Complete**"
}

$summaryPath = Join-Path $script:RootDir 'summary.md'
[System.IO.File]::WriteAllLines($summaryPath, $summaryLines.ToArray(), (New-Object System.Text.UTF8Encoding($false)))
Write-AvdLog "Summary written to summary.md."

# The same summary as one HTML file in the avd-ops look (lib/AvdReport.psm1): offline, no script, prints to PDF.
# Logged as INFO, not WARN: summary.md is already written, and its warning list must match the count.
$summaryHtmlPath = ''
if ($reportModuleLoaded) {
    try {
        $reportAsset = Get-AvdcsReportAsset -Root $PSScriptRoot
        if ($reportAsset) {
            $summaryHtmlPath = Join-Path $script:RootDir 'summary.html'
            $html = ConvertTo-AvdcsReportHtml -Markdown $summaryLines.ToArray() -Asset $reportAsset -Kind 'Collector'
            [System.IO.File]::WriteAllText($summaryHtmlPath, $html, (New-Object System.Text.UTF8Encoding($false)))
            Write-AvdLog "Summary written to summary.html."
        }
    } catch {
        Write-AvdLog "HTML summary skipped (summary.md has everything): $($_.Exception.Message)"
        $summaryHtmlPath = ''
    }
}

# endregion

# ---------------------------------------------
# region Manifest
# ---------------------------------------------

$manifestFiles = Get-ChildItem -Path $script:RootDir -Recurse -File |
    Select-Object @{N='RelativePath';E={ $_.FullName.Replace($script:RootDir + [IO.Path]::DirectorySeparatorChar, '') }},
        @{N='SizeKB';E={ [math]::Round($_.Length / 1KB, 2) }},
        LastWriteTimeUtc

$manifest = [pscustomobject]@{
    PackageName      = $script:PackageName
    CollectorVersion = $script:CollectorVersion
    GeneratedUtc     = (Get-Date).ToUniversalTime().ToString('o')
    Cloud            = $Cloud
    Identity         = $context.Account.Id
    TenantId         = $context.Tenant.Id
    PlanesCollected  = $script:PlanesCollected
    SubscriptionsTargeted  = $targetSubs.Count
    SubscriptionsCollected = $collectedSubs.Count
    SubscriptionsSkipped   = $skippedSubs.Count
    SubscriptionDetails    = $script:SubscriptionResults
    GrandTotals      = $grandTotals
    RebuildScope     = [pscustomobject]@{ LandingZoneCommit = $script:RebuildScope.landingZoneCommit; Reads = $script:RebuildReads; Withheld = $script:RebuildWithheld; Coverage = $script:RebuildCoverage }
    Warnings         = $script:Warnings
    Files            = $manifestFiles
}

$manifestPath = Join-Path $script:RootDir 'manifest.json'
Export-AvdJsonSafe -Path $manifestPath -Data $manifest -DatasetName 'Manifest'
Write-AvdLog "Manifest written."

# endregion

# ---------------------------------------------
# region ZIP Package
# ---------------------------------------------

$zipPath = Join-Path $OutputPath "$script:PackageName.zip"
Write-AvdLog "Creating ZIP archive: $zipPath"
if ($script:TranscriptStarted) {
    try { Stop-Transcript | Out-Null } catch { Write-Verbose "Stop-Transcript before ZIP skipped: $($_.Exception.Message)" }
    $script:TranscriptStarted = $false
}
try {
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $safeRoot = if ($script:RootDir.StartsWith('\\?\', [System.StringComparison]::Ordinal)) { $script:RootDir } else { "\\?\$($script:RootDir -replace '/', '\')" }
        $safeZip  = ConvertTo-SafeLongPath -Path $zipPath
        $rootName = Split-Path -Leaf $script:RootDir
        $archive  = [System.IO.Compression.ZipFile]::Open($safeZip, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $stack = New-Object System.Collections.Generic.Stack[string]
            $stack.Push($safeRoot)
            while ($stack.Count -gt 0) {
                $cur = $stack.Pop()
                foreach ($d in [System.IO.Directory]::GetDirectories($cur)) { $stack.Push($d) }
                foreach ($f in [System.IO.Directory]::GetFiles($cur)) {
                    $rel = $f.Substring($safeRoot.Length).TrimStart('\', '/') -replace '\\', '/'
                    $entryName = "$rootName/$rel"
                    $entry = $archive.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
                    $inStream = [System.IO.File]::OpenRead($f)
                    $outStream = $entry.Open()
                    try { $inStream.CopyTo($outStream) } finally { $outStream.Dispose(); $inStream.Dispose() }
                }
            }
        } finally {
            $archive.Dispose()
        }
    } else {
        Compress-Archive -Path $script:RootDir -DestinationPath $zipPath -Force
    }
    Write-AvdLog "Evidence package archived successfully."
} catch {
    Write-AvdLog "ZIP creation failed: $($_.Exception.Message)" -Level WARN
}

# endregion

# ---------------------------------------------
# region As-Built Documentation (opt-in)
# ---------------------------------------------

$asBuiltOutDir = ''
if ($AsBuilt -and -not $script:IsSummaryMode) {
    $asBuiltScript = Join-Path $PSScriptRoot 'Export-AvdAsBuiltReport.ps1'
    if (-not (Test-Path -LiteralPath $asBuiltScript -PathType Leaf)) {
        Write-AvdLog "As-Built generator not found ($asBuiltScript). Collected package and ZIP remain intact." -Level ERROR
        throw "As-Built generation failed: missing $asBuiltScript. Collected package and ZIP remain intact."
    }
    $asBuiltOutDir = if ($zipPath -and (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
        "$($script:RootDir)-as-built"
    } else {
        Join-Path $script:RootDir 'as-built'
    }
    Write-AvdLog "Generating As-Built documentation: $asBuiltOutDir"
    try {
        $global:LASTEXITCODE = 0
        & $asBuiltScript -PackagePath $script:RootDir -OutputPath $asBuiltOutDir | Out-Null
        $asBuiltExit = Get-Variable -Name LASTEXITCODE -ValueOnly -ErrorAction SilentlyContinue
        if ($null -ne $asBuiltExit -and $asBuiltExit -ne 0) {
            throw "Export-AvdAsBuiltReport.ps1 exited with code $asBuiltExit."
        }
        Write-AvdLog "As-Built documentation written to $asBuiltOutDir."
    } catch {
        Write-AvdLog "As-Built generation failed: $($_.Exception.Message). Collected package and ZIP remain intact." -Level ERROR
        throw
    }
}

# endregion

# ---------------------------------------------
# region Final Output
# ---------------------------------------------

Write-AvdLog '==================================================='
Write-AvdLog ' Collection Complete'
Write-AvdLog '==================================================='
Write-AvdLog "Evidence folder : $script:RootDir"
Write-AvdLog "ZIP archive     : $zipPath"
Write-AvdLog "Summary         : $summaryPath"
if ($summaryHtmlPath) { Write-AvdLog "HTML summary    : $summaryHtmlPath" }
if ($asBuiltOutDir) { Write-AvdLog "As-Built report : $asBuiltOutDir" }
Write-AvdLog "Subscriptions   : $($collectedSubs.Count) collected, $($skippedSubs.Count) skipped"
Write-AvdLog "Warnings        : $($script:Warnings.Count)"
Write-AvdLog '==================================================='

# The assessment portal's state line (docs/assessment-portal-spec.md, section 3): counts and the package
# folder's name only, never a name or an ID.
$stateStatus = if ($script:SelectedPlanes -notcontains 'azure') {
    $selectedStatuses = @($script:SelectedPlanes | ForEach-Object { if ($script:PlanesCollected.Contains($_)) { "$($script:PlanesCollected[$_].status)" } })
    if ($selectedStatuses.Count -gt 0 -and @($selectedStatuses | Where-Object { $_ -eq 'collected' }).Count -eq $selectedStatuses.Count) { 'done' }
    elseif (@($selectedStatuses | Where-Object { $_ -in @('collected', 'partial') }).Count -gt 0) { 'partial' }
    else { 'failed' }
} elseif (@($collectedSubs | Where-Object { $_ }).Count -eq 0) { 'failed' } elseif (@($skippedSubs | Where-Object { $_ }).Count) { 'partial' } else { 'done' }
$stateCoverage = @{}
foreach ($c in $script:RebuildCoverage) {
    foreach ($k in @($c.Coverage.Keys)) {
        if (-not $c.Coverage[$k]) { continue }
        $prev = 0
        if ($stateCoverage.ContainsKey($k)) { $prev = $stateCoverage[$k] }
        $stateCoverage[$k] = $prev + [int]$c.Coverage[$k]
    }
}
$stateCounts = @{
    subscriptions = [int]@($collectedSubs | Where-Object { $_ }).Count
    skipped       = [int]@($skippedSubs | Where-Object { $_ }).Count
    datasets      = [int]@($grandTotals.Keys | Where-Object { $grandTotals[$_] -gt 0 }).Count
    rows          = [int](($grandTotals.Values | Measure-Object -Sum).Sum)
    hostPools     = [int]$hpCount
    sessionHosts  = [int]$shCount
    warnings      = [int]$script:Warnings.Count
}
Write-Host (Get-AvdcsStateLine -Stage 'collect' -Status $stateStatus -Context @{ package = $script:PackageName } -Counts $stateCounts -Coverage $stateCoverage)

# endregion
} finally {
    if ($script:TranscriptStarted) {
        try { Stop-Transcript | Out-Null } catch { Write-Verbose "Stop-Transcript cleanup skipped: $($_.Exception.Message)" }
    }
}
