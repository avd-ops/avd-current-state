#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline H4.1 fixture matrix for two-axis design-track evaluation in lib/AvdAssess.psm1
# (avd-assess v5.0.0 methods/design-tracks.md, gap:design-tracks, avd-ops ADR 0058 / T4).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

  function Read-TestJson { param([string]$Path) Get-Content -LiteralPath (Join-Path $script:root $Path) -Raw | ConvertFrom-Json }
  function ConvertTo-Doc { param($Data) $Data | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
  function Get-Row { param($Report, [string]$Id) @($Report.results | Where-Object { $_.check -eq $Id })[0] }

  $script:method = Read-TestJson 'assess/method.json'
  $script:register = Read-TestJson 'contracts/fact-register.json'
  $script:baseIntake = Read-TestJson 'tests/portal/fixtures/intake.json'
  $script:schema = Join-Path $script:root 'contracts/assessment.schema.json'

  function New-Intake {
    param([hashtable]$Overrides = @{})
    $doc = ConvertTo-Doc $script:baseIntake
    foreach ($k in $Overrides.Keys) {
      if ($null -ne $doc.PSObject.Properties[$k]) { $doc.$k = $Overrides[$k] }
      else { $doc | Add-Member -NotePropertyName $k -NotePropertyValue $Overrides[$k] }
    }
    return (ConvertTo-Doc $doc)
  }

  function New-Snapshot {
    param(
      [string]$PoolType = 'Pooled',
      [int]$HostCount = 4,
      [int]$EdrMissing = 0,
      [string]$DefenderVm = 'Free',
      [bool]$PrivateEndpoint = $false,
      [hashtable]$Network = $null,
      [hashtable]$LogAnalytics = $null,
      [hashtable]$M365 = $null,
      [hashtable]$Entra = $null
    )
    $net = if ($null -ne $Network) { $Network } else {
      @{ virtualNetworks = 1; subnets = 2; subnetsWithNsg = 2; privateEndpoints = @{} }
    }
    $la = if ($null -ne $LogAnalytics) { $LogAnalytics } else {
      @{ total = 1; dailyQuotaGb = 0.05; uncappedWorkspaces = 0; sentinelEnabled = $false; defenderPortalLinked = $false; sentinelDataLakeAttached = $false }
    }
    $sub = @{
      id              = 'sub-1a2b3c4d'
      regions         = @('centralus')
      defenderPlans   = @{ VirtualMachines = $DefenderVm }
      hostPools       = @(
        @{
          id           = 'hp-00000001'
          region       = 'centralus'
          type         = $PoolType
          sessionHosts = @{ total = $HostCount; edrMissing = $EdrMissing; notTrustedLaunch = 0 }
        }
      )
      storageAccounts = @(
        @{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $PrivateEndpoint }
      )
      network         = $net
      logAnalytics    = $la
    }
    $snap = @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-22T12:00:00Z'
      subscriptions = @($sub)
    }
    if ($null -ne $M365) { $snap.m365 = $M365 }
    if ($null -ne $Entra) { $snap.entra = $Entra }
    return (ConvertTo-Doc $snap)
  }

  function New-TrackReport {
    param(
      [Parameter(Mandatory = $true)]$Snapshot,
      $Intake = $null,
      $E5ControlState = $null,
      $StandingCost = $null
    )
    $intakeSha = if ($null -ne $Intake) { 'ef' * 32 } else { $null }
    Get-AvdAssessment `
      -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $Snapshot -SnapshotSha256 ('12' * 32) `
      -Intake $Intake -IntakeSha256 $intakeSha `
      -E5ControlState $E5ControlState -StandingCost $StandingCost `
      -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.4.0' `
      -GeneratedUtc '2026-12-22T12:05:00Z'
  }

  function Assert-ValidC21 {
    param($Report)
    $json = $Report | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
    $json | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    $json | Should -Not -Match '@|\\\\|/subscriptions/'
    return $json
  }
}

Describe 'H4.1 Two-axis design-track evaluator (T4 / ADR 0058)' {
  It '1. Compliant Q1 (floor / m365-e3, near-zero) has zero false penalties and exempts standing enterprise checks' {
    $snap = New-Snapshot -DefenderVm 'Free' -PrivateEndpoint $false
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q1-pure-near-zero'
    $rep.designTrack.licenseTier | Should -Be 'floor'
    $rep.designTrack.infraPosture | Should -Be 'near-zero'
    $rep.designTrack.fixedOverheadRatio.ratio | Should -Be 0.0
    $rep.designTrack.fixedOverheadRatio.idleMonthlyUsd | Should -Be 0.0
    $rep.designTrack.fixedOverheadRatio.standing | Should -Be 'prior'
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0

    $defRow = Get-Row $rep 'asm-defender-servers'
    $defRow.outcome | Should -Be 'not-applicable'
    $defRow.reason | Should -Be 'not-applicable-track'
    $peRow = Get-Row $rep 'asm-files-private-endpoint'
    $peRow.outcome | Should -Be 'not-applicable'
    $peRow.reason | Should -Be 'not-applicable-track'

    $json = Assert-ValidC21 $rep
    $json | Should -Match '"trapsTriggered"\s*:\s*\[\s*\]'
  }

  It '2. Compliant Q1 Frontline (m365-f3, near-zero, no desktop apps) exempts Shared Computer Activation' {
    $snap = New-Snapshot -M365 @{ m365AppsSharedComputerActivation = $false }
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-f3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q1-pure-near-zero'
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    $scaRow = Get-Row $rep 'asm-m365-shared-computer-activation'
    $scaRow.outcome | Should -Be 'not-applicable'
    $scaRow.reason | Should -Be 'not-applicable-track'
    Assert-ValidC21 $rep | Out-Null
  }

  It '3. Compliant Q2 (e5 / m365-e5, near-zero, 6/6 applicable E5 controls active) scores EAR_E5 1.0 with zero traps' {
    $snap = New-Snapshot -DefenderVm 'Free' -PrivateEndpoint $false
    $intake = New-Intake @{ licenseTier = 'e5'; licenseSku = 'm365-e5'; infraPosture = 'near-zero' }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $true
      'mde-p2-vdi'                  = $true
      'mdca-mde-integration'        = $true
      'purview-dlp-dspm-ai'         = $true
      'security-copilot-governance' = $true
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -E5ControlState $e5

    $rep.designTrack.quadrant | Should -Be 'q2-e5-near-zero'
    $rep.designTrack.earE5.score | Should -Be 1.0
    $rep.designTrack.earE5.active | Should -Be 6
    $rep.designTrack.earE5.applicable | Should -Be 6
    $rep.designTrack.earE5.notApplicable | Should -Be 1
    $rep.designTrack.earE5.standing | Should -Be 'prior'
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    (Get-Row $rep 'asm-defender-servers').reason | Should -Be 'not-applicable-track'
    (Get-Row $rep 'asm-files-private-endpoint').reason | Should -Be 'not-applicable-track'
    Assert-ValidC21 $rep | Out-Null
  }

  It '4. Compliant Q2 with 3P substitutes excludes siem and edr from EAR_E5 denominator' {
    $snap = New-Snapshot -DefenderVm 'Free' -PrivateEndpoint $false
    $intake = New-Intake @{
      licenseTier           = 'e5'
      licenseSku            = 'm365-e5'
      infraPosture          = 'near-zero'
      thirdPartySubstitutes = @('siem', 'edr')
    }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $true
      'mdca-mde-integration'        = $true
      'purview-dlp-dspm-ai'         = $true
      'security-copilot-governance' = $false
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -E5ControlState $e5

    $rep.designTrack.earE5.applicable | Should -Be 5
    $rep.designTrack.earE5.active | Should -Be 4
    $rep.designTrack.earE5.notApplicable | Should -Be 2
    $rep.designTrack.earE5.score | Should -Be 0.8
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    Assert-ValidC21 $rep | Out-Null
  }

  It '5. Compliant Q2 with C11-only signals avoids false shelfware penalties on unobserved E5 controls' {
    $snap = New-Snapshot -HostCount 4 -EdrMissing 0
    $intake = New-Intake @{ licenseTier = 'e5'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q2-e5-near-zero'
    $rep.designTrack.earE5.applicable | Should -Be 1
    $rep.designTrack.earE5.active | Should -Be 1
    $rep.designTrack.earE5.score | Should -Be 1.0
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    Assert-ValidC21 $rep | Out-Null
  }

  It '6. Compliant Q4 (e5, enterprise, 7/7 E5 active, Private Endpoint + Standard Defender) passes cleanly' {
    $snap = New-Snapshot -DefenderVm 'Standard' -PrivateEndpoint $true `
      -LogAnalytics @{ total = 1; dailyQuotaGb = 5.0; uncappedWorkspaces = 0; sentinelEnabled = $true; defenderPortalLinked = $true; sentinelDataLakeAttached = $false }
    $intake = New-Intake @{ licenseTier = 'e5'; licenseSku = 'm365-e5'; infraPosture = 'enterprise' }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $true
      'mde-p2-vdi'                  = $true
      'mdca-mde-integration'        = $true
      'purview-dlp-dspm-ai'         = $true
      'security-copilot-governance' = $true
      'sentinel-e5-data-grant'      = $true
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -E5ControlState $e5

    $rep.designTrack.quadrant | Should -Be 'q4-full-enterprise-e5'
    $rep.designTrack.earE5.score | Should -Be 1.0
    $rep.designTrack.earE5.applicable | Should -Be 7
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    (Get-Row $rep 'asm-defender-servers').outcome | Should -Be 'pass'
    (Get-Row $rep 'asm-files-private-endpoint').outcome | Should -Be 'pass'
    Assert-ValidC21 $rep | Out-Null
  }

  It '7. Compliant Q4 Frontier (e7, enterprise, 9/10 active, GSA client only on Personal pool)' {
    $snap = New-Snapshot -PoolType 'Personal' -DefenderVm 'Standard' -PrivateEndpoint $true `
      -LogAnalytics @{ total = 1; dailyQuotaGb = 5.0; uncappedWorkspaces = 0; sentinelEnabled = $true; defenderPortalLinked = $true; sentinelDataLakeAttached = $false }
    $intake = New-Intake @{
      licenseTier  = 'e7'
      licenseSku   = 'm365-e7'
      infraPosture = 'enterprise'
      hostAgents   = @('sse-ztna-client', 'defender-endpoint')
    }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $true
      'mde-p2-vdi'                  = $true
      'mdca-mde-integration'        = $true
      'purview-dlp-dspm-ai'         = $true
      'security-copilot-governance' = $true
      'sentinel-e5-data-grant'      = $true
      'm365-copilot-sam'            = $true
      'entra-suite-id-governance'   = $true
      'agent-365-governance'        = $false
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -E5ControlState $e5

    $rep.designTrack.quadrant | Should -Be 'q4-full-enterprise-e5'
    $rep.designTrack.licenseTier | Should -Be 'e7'
    $rep.designTrack.earE5.applicable | Should -Be 10
    $rep.designTrack.earE5.active | Should -Be 9
    $rep.designTrack.earE5.score | Should -Be 0.9
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    Assert-ValidC21 $rep | Out-Null
  }

  It '8. Q3 Cost-Risk Inversion (floor, enterprise, complianceProfile=standard) triggers q3-cost-risk-inversion trap' {
    $snap = New-Snapshot -DefenderVm 'Standard' -PrivateEndpoint $true
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'enterprise'; complianceProfile = 'standard' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q3-cost-risk-inversion'
    @($rep.designTrack.trapsTriggered) | Should -Contain 'q3-cost-risk-inversion'
    $json = Assert-ValidC21 $rep
    $json | Should -Match '"trapsTriggered"\s*:\s*\[\s*"q3-cost-risk-inversion"\s*\]'
  }

  It '9. Q3 Regulatory Override (floor, enterprise, complianceProfile=itar-cui) clears q3-cost-risk-inversion trap' {
    $snap = New-Snapshot -DefenderVm 'Standard' -PrivateEndpoint $true
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'enterprise'; complianceProfile = 'itar-cui' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q3-cost-risk-inversion'
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    Assert-ValidC21 $rep | Out-Null
  }

  It '10. Near-Zero standing-meter leak flags both near-zero-uncapped-la and near-zero-standing-meter-leak' {
    $snap = New-Snapshot -DefenderVm 'Standard' -PrivateEndpoint $true `
      -LogAnalytics @{ total = 1; dailyQuotaGb = -1; uncappedWorkspaces = 1; sentinelEnabled = $false }
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -StandingCost @{ standingMonthlyUsd = 120; activeMonthlyUsd = 880 }

    $rep.designTrack.fixedOverheadRatio.ratio | Should -Be 0.12
    @($rep.designTrack.trapsTriggered) | Should -Contain 'near-zero-uncapped-la'
    @($rep.designTrack.trapsTriggered) | Should -Contain 'near-zero-standing-meter-leak'
    Assert-ValidC21 $rep | Out-Null
  }

  It '11. Near-Zero idle floor breach (idleRecoveryMonthlyUsd > $10) flags near-zero-standing-meter-leak' {
    $snap = New-Snapshot -DefenderVm 'Free' -PrivateEndpoint $false
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -StandingCost @{
      idleSiemMonthlyUsd     = 0.5
      idlePagingMonthlyUsd   = 1.0
      idleRecoveryMonthlyUsd = 15.0
    }

    $rep.designTrack.fixedOverheadRatio.idleMonthlyUsd | Should -Be 16.5
    @($rep.designTrack.trapsTriggered) | Should -Contain 'near-zero-standing-meter-leak'
    Assert-ValidC21 $rep | Out-Null
  }

  It '12. E5 Shelfware (e5, enterprise, 2/7 active) scores 0.286 and flags e5-shelfware' {
    $snap = New-Snapshot -DefenderVm 'Standard' -PrivateEndpoint $true `
      -LogAnalytics @{ total = 1; dailyQuotaGb = 2.0; uncappedWorkspaces = 0; sentinelEnabled = $true }
    $intake = New-Intake @{ licenseTier = 'e5'; licenseSku = 'm365-e5'; infraPosture = 'enterprise' }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $false
      'mde-p2-vdi'                  = $false
      'mdca-mde-integration'        = $false
      'purview-dlp-dspm-ai'         = $false
      'security-copilot-governance' = $false
      'sentinel-e5-data-grant'      = $true
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake -E5ControlState $e5

    $rep.designTrack.earE5.score | Should -Be 0.286
    @($rep.designTrack.trapsTriggered) | Should -Contain 'e5-shelfware'
    Assert-ValidC21 $rep | Out-Null
  }

  It '13a. Trap f1-ineligible fires when m365-f1 is declared on pooled multi-session without RDS CAL/per-user-access' {
    $snap = New-Snapshot -PoolType 'Pooled'
    $intake = New-Intake @{ licenseSku = 'm365-f1'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.licenseTier | Should -Be 'floor'
    @($rep.designTrack.trapsTriggered) | Should -Contain 'f1-ineligible'
    Assert-ValidC21 $rep | Out-Null
  }

  It '13b. Trap f3-desktop-apps fires when m365-f3 has m365AppsSharedComputerActivation enabled' {
    $snap = New-Snapshot -M365 @{ m365AppsSharedComputerActivation = $true }
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-f3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    @($rep.designTrack.trapsTriggered) | Should -Contain 'f3-desktop-apps'
    (Get-Row $rep 'asm-m365-shared-computer-activation').reason | Should -Not -Be 'not-applicable-track'
    Assert-ValidC21 $rep | Out-Null
  }

  It '13c. Trap e5-sentinel-grant-misuse fires for uncapped LA without Sentinel and for sentinelDataLakeAttached' {
    $snapUncapped = New-Snapshot -LogAnalytics @{ total = 1; dailyQuotaGb = -1; uncappedWorkspaces = 1; sentinelEnabled = $false }
    $intake = New-Intake @{ licenseTier = 'e5'; licenseSku = 'm365-e5'; infraPosture = 'enterprise' }
    $rep1 = New-TrackReport -Snapshot $snapUncapped -Intake $intake
    @($rep1.designTrack.trapsTriggered) | Should -Contain 'e5-sentinel-grant-misuse'
    Assert-ValidC21 $rep1 | Out-Null

    $snapLake = New-Snapshot -LogAnalytics @{ total = 1; dailyQuotaGb = 0.05; uncappedWorkspaces = 0; sentinelEnabled = $true; sentinelDataLakeAttached = $true }
    $rep2 = New-TrackReport -Snapshot $snapLake -Intake $intake
    @($rep2.designTrack.trapsTriggered) | Should -Contain 'e5-sentinel-grant-misuse'
    Assert-ValidC21 $rep2 | Out-Null
  }

  It '13d. Trap e7-gsa-multisession fires when sse-ztna-client is assigned on pooled multi-session e7 estate' {
    $snap = New-Snapshot -PoolType 'Pooled'
    $intake = New-Intake @{
      licenseTier  = 'e7'
      licenseSku   = 'm365-e7'
      infraPosture = 'enterprise'
      hostAgents   = @('sse-ztna-client')
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    @($rep.designTrack.trapsTriggered) | Should -Contain 'e7-gsa-multisession'
    Assert-ValidC21 $rep | Out-Null
  }

  It '14a. Fail-open: legacy intake without design-track fields omits designTrack completely' {
    $snap = New-Snapshot
    $rep = New-TrackReport -Snapshot $snap -Intake $script:baseIntake
    $rep.Contains('designTrack') | Should -BeFalse
    Assert-ValidC21 $rep | Out-Null
  }

  It '14b. Fail-open: partial intake (licenseTier=e5, no infraPosture) classifies as unclassified/undecided' {
    $snap = New-Snapshot
    $intake = New-Intake @{ licenseTier = 'e5' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'unclassified'
    $rep.designTrack.licenseTier | Should -Be 'e5'
    $rep.designTrack.infraPosture | Should -Be 'undecided'
    Assert-ValidC21 $rep | Out-Null
  }
}
