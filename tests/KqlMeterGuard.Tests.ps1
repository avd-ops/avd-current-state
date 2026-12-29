#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Guard against collector KQL queries targeting metered Basic/Auxiliary Log Analytics tables or unbounded wildcards.

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  Import-Module (Join-Path $script:root 'lib/AvdInsightsDiagnostics.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdBenchmark.psm1') -Force

  # Known Basic/Auxiliary-only or high-cost metered Log Analytics tables banned from collector KQL.
  $script:bannedMeteredTables = @(
    'ContainerLogV2', 'ContainerLog', 'AKSAudit', 'AKSAuditAdmin', 'KubePodInventory',
    'StorageFileLogs', 'StorageBlobLogs', 'StorageQueueLogs', 'StorageTableLogs',
    'AppTraces', 'AppRequests', 'AppExceptions', 'AppDependencies', 'AppPerformanceCounters',
    'NetworkAccessTraffic', 'NTANetAnalytics', 'ASimNetworkSessionLogs', 'ASimWebSessionLogs',
    'DnsEvents', 'CommonSecurityLog', 'Syslog', 'SecurityEvent', 'WindowsEvent', 'AzureDiagnostics',
    'DeviceProcessEvents', 'DeviceNetworkEvents', 'DeviceFileEvents', 'EmailEvents', 'CloudAppEvents',
    'AADNonInteractiveUserSignInLogs', 'AADManagedIdentitySignInLogs', 'ADFSSignInLogs',
    'AZFWApplicationRule', 'AZFWNetworkRule', 'AZFWThreatIntel', 'Usage'
  )

  # Approved free operational or Analytics-plan AVD tables.
  $script:allowedTables = @(
    '_LogOperation',
    'WVDConnections',
    'WVDCheckpoints',
    'WVDErrors',
    'WVDConnectionNetworkData',
    'WVDConnectionGraphicsDataPreview',
    'WVDAgentHealthStatus',
    'Perf'
  )

  function Find-MeteredKqlViolation {
    param([Parameter(Mandatory)][string]$Query)
    $violations = [System.Collections.Generic.List[string]]::new()
    if ($Query -match '(?i)\bunion\s+(isfuzzy\s*=\s*(true|false)\s+)?\*') {
      $violations.Add('wildcard union *')
    }
    if ($Query -match '(?i)(^|\|\s*)search\s+\*') {
      $violations.Add('wildcard search *')
    }
    foreach ($tbl in $script:bannedMeteredTables) {
      # Match table identifier at query start, after 'let x =', after '(', or after newline/semicolon.
      if ($Query -match "(?im)(?:^|[=;\(\s])$([regex]::Escape($tbl))\s*(?:\||$)") {
        $violations.Add("banned metered table '$tbl'")
      }
    }
    return @($violations)
  }
}

Describe 'Metered KQL guard (Basic/Auxiliary table protection)' {
  It 'keeps the collector _LogOperation quota query in lib/AvdRebuild.psm1 bounded and free-table-only' {
    $rebuildText = Get-Content -LiteralPath (Join-Path $script:root 'lib/AvdRebuild.psm1') -Raw
    $match = [regex]::Match($rebuildText, '\$quotaQuery\s*=\s*"([^"]+)"')
    $match.Success | Should -BeTrue
    $quotaQuery = $match.Groups[1].Value
    $quotaQuery | Should -Match '^_LogOperation\b'
    $quotaQuery | Should -Match 'ago\(24h\)'
    (Find-MeteredKqlViolation -Query $quotaQuery) | Should -BeNullOrEmpty
  }

  It 'keeps avd_current_state_collector.ps1 free of hardcoded metered Basic/Auxiliary KQL queries' {
    $collectorText = Get-Content -LiteralPath (Join-Path $script:root 'avd_current_state_collector.ps1') -Raw
    $kqlLines = @($collectorText -split "`r?`n" | Where-Object { $_ -match '\|\s*(where|summarize|project|extend|join)\b' -and $_ -notmatch '^\s*#' -and $_ -notmatch 'resources\s*\|' })
    foreach ($line in $kqlLines) {
      (Find-MeteredKqlViolation -Query $line) | Should -BeNullOrEmpty -Because $line
    }
  }

  It 'keeps Get-AvdInsightsDiagnosticQuerySet queries strictly on approved Analytics-plan tables' {
    $qSet = Get-AvdInsightsDiagnosticQuerySet -LookbackDays 7 -IncludePerf
    foreach ($key in $qSet.Keys) {
      $q = "$($qSet[$key])"
      (Find-MeteredKqlViolation -Query $q) | Should -BeNullOrEmpty -Because $key
    }
  }

  It 'keeps Get-AvdInsightsKqlQuery queries strictly on approved Analytics-plan tables' {
    $qSet = Get-AvdInsightsKqlQuery -WindowDays 7
    foreach ($key in $qSet.Keys) {
      $q = "$($qSet[$key])"
      (Find-MeteredKqlViolation -Query $q) | Should -BeNullOrEmpty -Because $key
      $key | Should -BeIn $script:allowedTables
    }
  }

  It 'keeps Get-AvdInsightsUsageQuerySet queries strictly on approved Analytics-plan tables with bounded ago() and take caps' {
    $poolId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/hp-01'
    $qSet = Get-AvdInsightsUsageQuerySet -LookbackDays 21 -MaxRows 2500 -HostPoolResourceId $poolId
    $qSet.Keys.Count | Should -Be 6
    foreach ($key in $qSet.Keys) {
      $key | Should -BeIn $script:allowedTables
      $q = "$($qSet[$key])"
      (Find-MeteredKqlViolation -Query $q) | Should -BeNullOrEmpty -Because $key
      $q | Should -Match 'ago\(21d\)'
      $q | Should -Match '\|\s*take\s+2500\b'
      $q | Should -Not -Match 'declare\s+query_parameters'
      $q | Should -Not -Match '\$batch'
    }
    $qSet['WVDConnections'] | Should -Match "base64_decode_tostring\('"
    $qSet['WVDConnections'] | Should -Not -Match 'hp-01'
    { Get-AvdInsightsUsageQuerySet -LookbackDays 21 -MaxRows 2500 -HostPoolResourceId "' | union *" } | Should -Throw
  }

  It 'catches planted Basic/Auxiliary tables and wildcard queries in self-test' {
    (Find-MeteredKqlViolation -Query 'ContainerLogV2 | where TimeGenerated > ago(1h)') | Should -Contain "banned metered table 'ContainerLogV2'"
    (Find-MeteredKqlViolation -Query 'StorageFileLogs | summarize count()') | Should -Contain "banned metered table 'StorageFileLogs'"
    (Find-MeteredKqlViolation -Query 'SecurityEvent | where EventID == 4625') | Should -Contain "banned metered table 'SecurityEvent'"
    (Find-MeteredKqlViolation -Query 'ASimNetworkSessionLogs | take 10') | Should -Contain "banned metered table 'ASimNetworkSessionLogs'"
    (Find-MeteredKqlViolation -Query 'union * | take 5') | Should -Contain 'wildcard union *'
    (Find-MeteredKqlViolation -Query 'search *') | Should -Contain 'wildcard search *'
  }
}
