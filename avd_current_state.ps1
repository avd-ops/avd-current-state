# Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.

<#
.SYNOPSIS
    Unified front door for avd-current-state (docs/local-collector-spec.md section 4).
.DESCRIPTION
    Dispatches to the right routine based on explicit arguments or local read-only signals:
    - collect  -> avd_current_state_collector.ps1
    - validate -> avd_deployment_validator.ps1
    - facts    -> avd_current_state_facts.ps1
    - assess   -> avd_current_state_facts.ps1 -Assess
    - asbuilt  -> Export-AvdAsBuiltReport.ps1
    - local    -> lib/AvdLocal.psm1 Invoke-AvdLocalCollector (-Mode Preflight|Host|Session|Device)
    With no routine passed, inspects only local signals without making network calls, elevating,
    or signing in, and prints what it found and what routine it suggests.
.PARAMETER Routine
    Routine to dispatch (collect, validate, facts, assess, asbuilt, local). Omit for read-only
    local discovery and suggested routine output.
.PARAMETER Mode
    Local collector mode (Preflight, Host, Session, Device) when -Routine local is selected.
    Defaults to Device.
.PARAMETER OutputPath
    Optional output directory passed through to Invoke-AvdLocalCollector.
.PARAMETER Hours
    Lookback window in hours for local event log collection. Defaults to 24.
.PARAMETER AllUsers
    Include all users when running local session or profile checks.
.PARAMETER RequestedBy
    Optional operator label recorded in local collector metadata.
.PARAMETER Bundle
    Package local collector output as a portable bundle.
.PARAMETER ListSources
    List available local collector data sources and exit without collecting.
.PARAMETER Add
    Additional optional local collector source names to enable.
.PARAMETER WhoamiGroups
    Pre-supplied group list for offline testing or preflight evaluation.
.PARAMETER ReaderData
    Pre-supplied hashtable of mock reader data for offline testing.
.PARAMETER Invoke
    When set with -Routine collect, validate, facts, assess, or asbuilt, executes the resolved
    script directly instead of returning its path hashtable. Ignored for zero-arg discovery and
    -Routine local.
.PARAMETER RoutineArgs
    Optional hashtable of named parameters splatted to the resolved routine script when -Invoke is
    set. For -Routine assess, -Assess is added automatically unless already supplied.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('', 'collect', 'validate', 'facts', 'assess', 'asbuilt', 'local')]
    [string]$Routine = '',

    [ValidateSet('Preflight', 'Host', 'Session', 'Device')]
    [string]$Mode = 'Device',

    [string]$OutputPath = '',
    [int]$Hours = 24,
    [switch]$AllUsers,
    [string]$RequestedBy = '',
    [switch]$Bundle,
    [switch]$ListSources,
    [string[]]$Add = @(),
    [string[]]$WhoamiGroups = @(),
    [hashtable]$ReaderData = @{},
    [switch]$Invoke,
    [hashtable]$RoutineArgs = @{}
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'lib/AvdLocal.psm1') -Force

if ("$Routine" -eq '') {
    return @{
        SuggestedRoutines = @('collect', 'validate', 'facts', 'assess', 'asbuilt', 'local')
        DefaultLocalMode  = $Mode
        Commands          = [ordered]@{
            collect  = './avd_current_state.ps1 -Routine collect -Invoke -RoutineArgs @{ OutputPath = "." }'
            validate = './avd_current_state.ps1 -Routine validate -Invoke -RoutineArgs @{ OutputPath = "." }'
            facts    = './avd_current_state.ps1 -Routine facts -Invoke -RoutineArgs @{ PackagePath = "." }'
            assess   = './avd_current_state.ps1 -Routine assess -Invoke -RoutineArgs @{ PackagePath = "." }'
            asbuilt  = './avd_current_state.ps1 -Routine asbuilt -Invoke -RoutineArgs @{ PackagePath = "."; OutputPath = "./as-built" }'
            local    = './avd_current_state.ps1 -Routine local -Mode Device -ListSources'
        }
        Note              = 'Pass a routine explicitly (collect, validate, facts, assess, asbuilt, or local -Mode Preflight|Host|Session|Device). Add -Invoke (with optional -RoutineArgs) to execute directly.'
    }
}

if ($Routine -eq 'local') {
    return Invoke-AvdLocalCollector -Mode $Mode -OutputPath $OutputPath -Hours $Hours `
        -AllUsers:$AllUsers -RequestedBy $RequestedBy -Bundle:$Bundle -ListSources:$ListSources `
        -Add $Add -WhoamiGroups $WhoamiGroups -ReaderData $ReaderData
}

$scriptMap = @{
    'collect'  = 'avd_current_state_collector.ps1'
    'validate' = 'avd_deployment_validator.ps1'
    'facts'    = 'avd_current_state_facts.ps1'
    'assess'   = 'avd_current_state_facts.ps1'
    'asbuilt'  = 'Export-AvdAsBuiltReport.ps1'
}
$targetScript = Join-Path $PSScriptRoot $scriptMap[$Routine]
if (-not (Test-Path -LiteralPath $targetScript -PathType Leaf)) {
    throw "Routine script not found: $targetScript"
}
if ($Invoke) {
    $passArgs = @{}
    foreach ($key in $RoutineArgs.Keys) {
        $passArgs[$key] = $RoutineArgs[$key]
    }
    if ($Routine -eq 'assess' -and (-not $passArgs.ContainsKey('Assess'))) {
        $passArgs['Assess'] = $true
    }
    return & $targetScript @passArgs
}
return @{
    Routine = $Routine
    Script  = $targetScript
    Hint    = "Pass -Invoke (with optional -RoutineArgs @{ ... }) to run $Routine directly."
}
