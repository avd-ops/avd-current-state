#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline H4.1 + ADR 0061 fixture matrix for lib/AvdAssess.psm1 against vendored avd-assess v5.1.0
# (assess/method.json, assess/map.json designConstraints, contracts/assessment.schema.json).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

  function Read-TestJson { param([string]$Path) Get-Content -LiteralPath (Join-Path $script:root $Path) -Raw | ConvertFrom-Json }
  function ConvertTo-Doc { param($Data) $Data | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
  function Get-Row { param($Report, [string]$Id) @($Report.results | Where-Object { $_.check -eq $Id })[0] }

  $script:method = Read-TestJson 'assess/method.json'
  $script:map = Read-TestJson 'assess/map.json'
  $script:constraints = $script:map.designConstraints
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
        @{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $PrivateEndpoint; sharedKeyAccess = $false }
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
      $StandingCost = $null,
      $DesignConstraints = $script:constraints
    )
    $intakeSha = if ($null -ne $Intake) { 'ef' * 32 } else { $null }
    Get-AvdAssessment `
      -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $Snapshot -SnapshotSha256 ('12' * 32) `
      -Intake $Intake -IntakeSha256 $intakeSha `
      -DesignConstraints $DesignConstraints `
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

Describe 'H4.1 Two-axis design-track evaluator (T4 / ADR 0058 + ADR 0061)' {
  It '1. Compliant Q1 (floor / m365-e3, near-zero) marks corroborated alternate controls as satisfied-by-alternate' {
    $snap = New-Snapshot -DefenderVm 'Free' -PrivateEndpoint $false
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-e3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.quadrant | Should -Be 'q1-pure-near-zero'
    $rep.designTrack.fixedOverheadRatio.ratio | Should -Be 0.0
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0

    (Get-Row $rep 'asm-defender-servers').reason | Should -Be 'satisfied-by-alternate'
    (Get-Row $rep 'asm-files-private-endpoint').reason | Should -Be 'satisfied-by-alternate'

    $json = Assert-ValidC21 $rep
    $json | Should -Match '"trapsTriggered"\s*:\s*\[\s*\]'
  }

  It '2. Compliant Q1 Frontline (m365-f3, near-zero, no desktop apps) marks SCA as not-applicable-structural' {
    $snap = New-Snapshot -M365 @{ m365AppsSharedComputerActivation = $false }
    $intake = New-Intake @{ licenseTier = 'floor'; licenseSku = 'm365-f3'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $scaRow = Get-Row $rep 'asm-m365-shared-computer-activation'
    $scaRow.outcome | Should -Be 'not-applicable'
    $scaRow.reason | Should -Be 'not-applicable-structural'
    Assert-ValidC21 $rep | Out-Null
  }

  It '3. Compliant Q2 (e5 / m365-e5, near-zero, 6/6 applicable E5 controls active) scores EAR_E5 1.0' {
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
    $rep.designTrack.earE5.applicable | Should -Be 6
    $rep.designTrack.earE5.notApplicable | Should -Be 1
    $rep.provisional | Should -BeFalse
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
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
    Assert-ValidC21 $rep | Out-Null
  }

  It '5. Anti-gaming EAR_E5: unobserved controls lower score and coverage and mark provisional' {
    $snap = New-Snapshot -HostCount 4 -EdrMissing 0
    $intake = New-Intake @{ licenseTier = 'e5'; infraPosture = 'near-zero' }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $rep.designTrack.earE5.applicable | Should -Be 6
    $rep.designTrack.earE5.active | Should -Be 1
    $rep.designTrack.earE5.score | Should -Be 0.167
    @($rep.designTrack.trapsTriggered) | Should -Not -Contain 'e5-shelfware'
    $estScope = @($rep.designScopes | Where-Object { $_.scopeKind -eq 'est' })[0]
    $estScope.earE5.coverage | Should -Be 0.0
    $estScope.earE5.provisional | Should -BeTrue
    $rep.provisional | Should -BeTrue
    Assert-ValidC21 $rep | Out-Null
  }

  It '6. Compliant Q4 (e5, enterprise, 7/7 active) passes cleanly' {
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
    $rep.provisional | Should -BeFalse
    @($rep.designTrack.trapsTriggered).Count | Should -Be 0
    Assert-ValidC21 $rep | Out-Null
  }

  It '7. E5 Shelfware (e5, enterprise, 2/7 observed & active) flags e5-shelfware when coverage >= 70%' {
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

  It '8. Fail-open: legacy intake without design-track fields omits designTrack, designScopes, assessmentScopeDigest, and constraintResults' {
    $snap = New-Snapshot
    $rep = New-TrackReport -Snapshot $snap -Intake $script:baseIntake
    $rep.Contains('designTrack') | Should -BeFalse
    $rep.Contains('designScopes') | Should -BeFalse
    $rep.Contains('constraintResults') | Should -BeFalse
    $rep.Contains('assessmentScopeDigest') | Should -BeFalse
    $rep.Contains('trackFingerprint') | Should -BeFalse
    Assert-ValidC21 $rep | Out-Null
  }
}

Describe 'ADR 0061 generic constraints.yaml engine, scopes, 4-state N/A, waivers, and assessmentScopeDigest' {
  It 'matches avd-assess check_constraints.py fixtures across all 12 vendored rules in map.json' {
    @($script:constraints.rules).Count | Should -Be 12
    foreach ($rule in @($script:constraints.rules)) {
      $pos = @(Invoke-AvdConstraintTable -ConstraintRules @($rule) -Facts $rule.positiveFixture -ScopeId 'hp-00000001')
      $pos[0].outcome | Should -Be $rule.defaultOutcome -Because "$($rule.id) positiveFixture"

      $neg = @(Invoke-AvdConstraintTable -ConstraintRules @($rule) -Facts $rule.negativeFixture -ScopeId 'hp-00000001')
      $neg[0].outcome | Should -Be 'allowed' -Because "$($rule.id) negativeFixture"

      $empty = @(Invoke-AvdConstraintTable -ConstraintRules @($rule) -Facts @{} -ScopeId 'hp-00000001')
      $empty[0].outcome | Should -Be 'unresolved' -Because "$($rule.id) empty facts"
    }
  }

  It 'evaluates mixed heterogeneous tenant with isolationEdges cleanroom breach and GPU 25-user cap' {
    $snap = ConvertTo-Doc @{
      schema         = 'avd-current-state-facts/v1'
      estate         = 'est-0a1b2c3d'
      generatedUtc   = '2026-12-22T12:00:00Z'
      subscriptions  = @(
        @{
          id              = 'sub-11111111'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Free' }
          hostPools       = @(
            @{ id = 'hp-11111111'; region = 'centralus'; type = 'Pooled'; maxSessionLimit = 30; sessionHosts = @{ total = 2; gpuHosts = 2 } }
          )
          storageAccounts = @(@{ id = 'st-11111111'; kind = 'FileStorage'; sku = 'Premium_ZRS'; sharedKeyAccess = $false })
          network         = @{ virtualNetworks = 1; subnets = 1; subnetsWithNsg = 1 }
        }
        @{
          id              = 'sub-22222222'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Standard' }
          hostPools       = @(
            @{ id = 'hp-22222222'; region = 'centralus'; type = 'Pooled'; maxSessionLimit = 10; sessionHosts = @{ total = 2 } }
          )
          storageAccounts = @(@{ id = 'st-22222222'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $true })
          network         = @{ virtualNetworks = 1; subnets = 1; subnetsWithNsg = 1 }
        }
      )
      isolationEdges = @(
        @{ scopeId = 'hp-22222222'; sharedWithScopeId = 'hp-11111111'; surface = 'storage' }
      )
    }
    $intake = New-Intake @{
      licenseTier       = 'floor'
      licenseSku        = 'm365-e3'
      infraPosture      = 'near-zero'
      scopeDeclarations = @(
        @{ scopeId = 'sub-22222222'; infraPosture = 'enterprise'; isolationClass = 'cleanroom' }
      )
    }
    $rep = New-TrackReport -Snapshot $snap -Intake $intake

    $estScope = @($rep.designScopes | Where-Object { $_.scopeId -eq 'est-0a1b2c3d' })[0]
    $estScope.presetLabel | Should -Be 'mixed'

    $gpuRule = @($rep.constraintResults | Where-Object { $_.ruleId -eq 'gpu-grid-25-user-cap' -and $_.scopeId -eq 'hp-11111111' })[0]
    $gpuRule.outcome | Should -Be 'blocked'
    $gpuRule.class | Should -Be 'ineligible'

    $edgeRule = @($rep.constraintResults | Where-Object { $_.ruleId -eq 'cleanroom-shared-edge' -and $_.scopeId -eq 'hp-22222222' })[0]
    $edgeRule.outcome | Should -Be 'blocked'
    $edgeRule.class | Should -Be 'infeasible'

    $q3Rule = @($rep.constraintResults | Where-Object { $_.ruleId -eq 'q3-cost-risk-inversion' -and $_.scopeId -eq 'sub-22222222' })[0]
    $q3Rule.outcome | Should -Be 'conditional'
    $q3Rule.class | Should -Be 'tension'
    $q3Rule.waivable | Should -BeTrue

    Assert-ValidC21 $rep | Out-Null
  }

  It 'distinguishes uncorroborated not-applicable-declared from satisfied-by-alternate and enforces waiver expiry' {
    $bareSnap = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-22T12:00:00Z'
      subscriptions = @(
        @{
          id              = 'sub-1a2b3c4d'
          regions         = @('centralus')
          hostPools       = @(@{ id = 'hp-00000001'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_LRS' })
          network         = @{ virtualNetworks = 1; subnets = 1; subnetsWithNsg = 0 }
        }
      )
    }
    $intakeDeclared = New-Intake @{ licenseTier = 'floor'; infraPosture = 'near-zero' }
    $repDeclared = New-TrackReport -Snapshot $bareSnap -Intake $intakeDeclared
    (Get-Row $repDeclared 'asm-files-private-endpoint').reason | Should -Be 'not-applicable-declared'
    (Get-Row $repDeclared 'asm-defender-servers').reason | Should -Be 'not-applicable-declared'

    $intakeActiveWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '2026-12-01'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $repActive = New-TrackReport -Snapshot $bareSnap -Intake $intakeActiveWaiver
    (Get-Row $repActive 'asm-files-zone-redundant').outcome | Should -Be 'not-applicable'
    (Get-Row $repActive 'asm-files-zone-redundant').reason | Should -Be 'waived'

    $intakeExpiredWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '2026-10-01'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $repExpired = New-TrackReport -Snapshot $bareSnap -Intake $intakeExpiredWaiver
    (Get-Row $repExpired 'asm-files-zone-redundant').outcome | Should -Be 'gap'
    Assert-ValidC21 $repActive | Out-Null
    Assert-ValidC21 $repExpired | Out-Null
  }

  It 'computes deterministic RFC 8785 assessmentScopeDigest and changes when scope posture or waivers change' {
    $snap = New-Snapshot
    $i1 = New-Intake @{ licenseTier = 'floor'; infraPosture = 'near-zero' }
    $i2 = New-Intake @{ licenseTier = 'floor'; infraPosture = 'enterprise' }

    $r1a = New-TrackReport -Snapshot $snap -Intake $i1
    $r1b = New-TrackReport -Snapshot $snap -Intake $i1
    $r2 = New-TrackReport -Snapshot $snap -Intake $i2

    $r1a.assessmentScopeDigest | Should -Match '^sha256:[0-9a-f]{64}$'
    $r1a.Contains('trackFingerprint') | Should -BeFalse
    $r1a.assessmentScopeDigest | Should -Be $r1b.assessmentScopeDigest
    $r1a.assessmentScopeDigest | Should -Not -Be $r2.assessmentScopeDigest
    Assert-ValidC21 $r1a | Out-Null
  }
}

Describe 'T6 Cross-Repo Integration: RFC 8785 JCS, fail-closed waivers, EAR_E5 precedence/dedup, inputProvenance, and unmatched scopeId' {
  It 'matches shared RFC 8785 JCS golden vectors and assessmentScopeDigest vector byte for byte' {
    $vecDoc = Get-Content -LiteralPath (Join-Path $script:root 'tests/portal/fixtures/interrogation-jcs-vectors.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($ev in $vecDoc.edgeVectors) {
      (ConvertTo-AvdJcsJson $ev.input) | Should -BeExactly $ev.expectedJcs -Because $ev.name
    }
    (ConvertTo-AvdJcsJson ([double]-0.0)) | Should -BeExactly '0'
    { ConvertTo-AvdJcsJson ([long]9007199254740992) } | Should -Throw
    { ConvertTo-AvdJcsJson ([double]::NaN) } | Should -Throw
    foreach ($s in @($vecDoc.rejectedEdgeValues.unsafeIntegralFloats)) {
      { ConvertTo-AvdJcsJson ([double]$s) } | Should -Throw
    }
    foreach ($hex in @($vecDoc.rejectedEdgeValues.loneSurrogateCodePoints)) {
      $lone = [string][char]([Convert]::ToInt32("$hex", 16))
      { ConvertTo-AvdJcsJson $lone } | Should -Throw
    }
    $pair = [char]::ConvertFromUtf32(0x1F600)
    (ConvertTo-AvdJcsJson $pair) | Should -BeExactly "`"$pair`""

    $avdAssessMod = Get-Module AvdAssess
    $sv = $vecDoc.assessmentScopeDigestVector
    $scopesSorted = @(& $avdAssessMod { param($items) Get-AvdJcsSortedItem -Items $items } @($sv.scopes))
    $waiversSorted = @(& $avdAssessMod { param($items) Get-AvdJcsSortedItem -Items $items } @($sv.waivers))
    $jcs = ConvertTo-AvdJcsJson ([ordered]@{ scopes = $scopesSorted; waivers = $waiversSorted })
    $jcs | Should -BeExactly $sv.expectedJcs
    (& $avdAssessMod { param($t) Get-AssessStringSha256 -Text $t } $jcs) | Should -BeExactly $sv.expectedSha256
  }

  It 'fails closed on waivers missing approverRole or approvedOn without changing assessmentScopeDigest' {
    $bareSnap = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-22T12:00:00Z'
      subscriptions = @(
        @{
          id              = 'sub-1a2b3c4d'
          regions         = @('centralus')
          hostPools       = @(@{ id = 'hp-00000001'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_LRS' })
          network         = @{ virtualNetworks = 1; subnets = 1; subnetsWithNsg = 0 }
        }
      )
    }
    $baseIntake = New-Intake @{ licenseTier = 'floor'; infraPosture = 'enterprise' }
    $missingRoleIntake = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        expiryDays   = 30
        approvedOn   = '2026-12-01'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $missingDateIntake = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $repBase = New-TrackReport -Snapshot $bareSnap -Intake $baseIntake
    $repNoRole = New-TrackReport -Snapshot $bareSnap -Intake $missingRoleIntake
    $repNoDate = New-TrackReport -Snapshot $bareSnap -Intake $missingDateIntake

    (Get-Row $repNoRole 'asm-files-zone-redundant').outcome | Should -Be 'gap'
    (Get-Row $repNoDate 'asm-files-zone-redundant').outcome | Should -Be 'gap'
    $repNoRole.assessmentScopeDigest | Should -Be $repBase.assessmentScopeDigest
    $repNoDate.assessmentScopeDigest | Should -Be $repBase.assessmentScopeDigest
    Assert-ValidC21 $repNoRole | Out-Null

    # R2.3: Future-dated waiver, 9999-12-31 + 30d overflow, and 1e20 expiryDays fail closed without crashing.
    $futureWaiverIntake = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '2026-12-30'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $overflowDateIntake = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '9999-12-31'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    $hugeExpiryIntake = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = [double]1e20
        approvedOn   = '2026-12-01'
        evidenceHash = 'sha256:' + ('a' * 64)
      })
    }
    foreach ($badW in @($futureWaiverIntake, $overflowDateIntake, $hugeExpiryIntake)) {
      $repBadW = New-TrackReport -Snapshot $bareSnap -Intake $badW
      (Get-Row $repBadW 'asm-files-zone-redundant').outcome | Should -Be 'gap'
      $repBadW.assessmentScopeDigest | Should -Be $repBase.assessmentScopeDigest
    }

    # Gate 2: Trailing-newline (\n) regex bypass must fail closed in Test-AssessSingleWaiverActive and Get-AvdAssessment.
    $nlHashWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '2026-12-01'
        evidenceHash = ('sha256:' + ('a' * 64) + "`n")
      })
    }
    $nlScopeWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = "sub-1a2b3c4d`n"
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = '2026-12-01'
        evidenceHash = ('sha256:' + ('a' * 64))
      })
    }
    $nlDateWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(@{
        checkId      = 'asm-files-zone-redundant'
        scopeId      = 'sub-1a2b3c4d'
        reasonCode   = 'accepted-risk'
        approverRole = 'risk-owner'
        expiryDays   = 30
        approvedOn   = "2026-12-01`n"
        evidenceHash = ('sha256:' + ('a' * 64))
      })
    }
    foreach ($nlW in @($nlHashWaiver, $nlScopeWaiver, $nlDateWaiver)) {
      $repNlW = New-TrackReport -Snapshot $bareSnap -Intake $nlW -WarningAction SilentlyContinue
      (Get-Row $repNlW 'asm-files-zone-redundant').outcome | Should -Be 'gap'
      $repNlW.assessmentScopeDigest | Should -Be $repBase.assessmentScopeDigest
    }
    $nlSnap = ConvertTo-Doc $bareSnap
    $nlSnap.estate = "est-0a1b2c3d`n"
    { New-TrackReport -Snapshot $nlSnap } | Should -Throw '*no estate pseudonym*'
  }

  It 'enforces EAR_E5 scopeDeclarations precedence, sub-* coverage rule, HashSet deduplication, and substituted-third-party' {
    $multiSnap = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-22T12:00:00Z'
      subscriptions = @(
        @{
          id              = 'sub-11111111'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Free' }
          hostPools       = @(@{ id = 'hp-11111111'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-11111111'; kind = 'FileStorage'; sku = 'Premium_ZRS' })
        }
        @{
          id              = 'sub-22222222'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Free' }
          hostPools       = @(@{ id = 'hp-22222222'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-22222222'; kind = 'FileStorage'; sku = 'Premium_ZRS' })
        }
      )
    }
    $e5 = @{
      'entra-p2-risk-ca'            = $true
      'entra-p2-pim'                = $true
      'mdca-mde-integration'        = $true
      'purview-dlp-dspm-ai'         = $true
      'security-copilot-governance' = $true
    }
    # 1. Single sub-* controlSubstitute does NOT exempt estate-wide EAR_E5, and est-* scopeDeclarations overrides top-level thirdPartySubstitutes.
    $intakePrecedence = New-Intake @{
      licenseTier           = 'e5'
      licenseSku            = 'm365-e5'
      infraPosture          = 'enterprise'
      thirdPartySubstitutes = @('dlp')
      scopeDeclarations     = @(
        @{ scopeId = 'est-0a1b2c3d'; thirdPartySubstitutes = @('edr') }
      )
      controlSubstitutes    = @(
        @{ checkId = 'asm-sentinel-workspace'; scopeId = 'sub-11111111'; substituteClass = 'third-party-siem'; corroboratedBy = 'diagnostic-export' }
        @{ checkId = 'asm-defender-servers'; scopeId = 'est-0a1b2c3d'; substituteClass = 'third-party-edr'; corroboratedBy = 'diagnostic-export' }
      )
    }
    $rep1 = New-TrackReport -Snapshot $multiSnap -Intake $intakePrecedence -E5ControlState $e5
    # Only mde-p2-vdi is exempted (deduplicated despite both thirdPartySubstitutes=edr and controlSubstitutes=asm-defender-servers);
    # dlp is NOT exempted because est-0a1b2c3d scopeDeclaration overrode top-level; sentinel-e5-data-grant is NOT exempted by single sub-11111111.
    $rep1.designTrack.earE5.notApplicable | Should -Be 1
    $rep1.designTrack.earE5.applicable | Should -Be 6
    (Get-Row $rep1 'asm-defender-servers').outcome | Should -Be 'not-applicable'
    (Get-Row $rep1 'asm-defender-servers').reason | Should -Be 'substituted-third-party'
    (Get-Row $rep1 'asm-defender-servers').inputProvenance | Should -Be 'declared-confirmed'

    # 2. Covering BOTH sub-11111111 and sub-22222222 for sentinel exempts sentinel-e5-data-grant once even with both workspace+grant checkIds.
    $intakeAllSubs = New-Intake @{
      licenseTier        = 'e5'
      licenseSku         = 'm365-e5'
      infraPosture       = 'enterprise'
      controlSubstitutes = @(
        @{ checkId = 'asm-sentinel-workspace'; scopeId = 'sub-11111111'; substituteClass = 'third-party-siem'; corroboratedBy = 'diagnostic-export' }
        @{ checkId = 'asm-sentinel-grant'; scopeId = 'sub-22222222'; substituteClass = 'third-party-siem'; corroboratedBy = 'event-hub' }
      )
    }
    $rep2 = New-TrackReport -Snapshot $multiSnap -Intake $intakeAllSubs -E5ControlState $e5
    $rep2.designTrack.earE5.notApplicable | Should -Be 1
    $rep2.designTrack.earE5.applicable | Should -Be 6

    # 3. attested-only or missing corroboratedBy controlSubstitutes does NOT trigger check-level substituted-third-party OR exempt EAR_E5.
    $intakeAttestedOnly = New-Intake @{
      licenseTier        = 'e5'
      infraPosture       = 'enterprise'
      controlSubstitutes = @(
        @{ checkId = 'asm-defender-servers'; scopeId = 'est-0a1b2c3d'; substituteClass = 'third-party-edr'; corroboratedBy = 'attested-only' }
        @{ checkId = 'asm-sentinel-workspace'; scopeId = 'est-0a1b2c3d'; substituteClass = 'third-party-siem' }
      )
    }
    $rep3 = New-TrackReport -Snapshot $multiSnap -Intake $intakeAttestedOnly -E5ControlState $e5
    (Get-Row $rep3 'asm-defender-servers').outcome | Should -Be 'gap'
    $rep3.designTrack.earE5.notApplicable | Should -Be 0
    $rep3.designTrack.earE5.applicable | Should -Be 7
  }

  It 'emits C21.interrogation decoupled from designTrack, populates inputProvenance, and warns on unmatched scopeIds' {
    $snap = New-Snapshot
    $intakeInterrogationOnly = New-Intake @{
      m365PlaneScope = 'not-used'
      interrogation = @{
        ruleSetSha256     = 'sha256:' + ('1' * 64)
        designFingerprint = 'sha256:' + ('2' * 64)
        status            = 'aligned'
        costGuardOutcome  = 'non-positive'
      }
    }
    $repOnly = New-TrackReport -Snapshot $snap -Intake $intakeInterrogationOnly
    $repOnly.Contains('designTrack') | Should -BeFalse
    $repOnly.interrogation.status | Should -Be 'aligned'
    $repOnly.interrogation.designFingerprint | Should -Be ('sha256:' + ('2' * 64))
    (Get-Row $repOnly 'asm-files-zone-redundant').inputProvenance | Should -Be 'observed'
    (Get-Row $repOnly 'asm-m365-shared-computer-activation').inputProvenance | Should -Be 'declared-confirmed'
    $repMixed = New-TrackReport -Snapshot $snap -Intake (New-Intake @{ complianceProfile = 'itar-cui' })
    (Get-Row $repMixed 'asm-gov-fips-tls-baseline').inputProvenance | Should -Be 'mixed'
    Assert-ValidC21 $repOnly | Out-Null
    Assert-ValidC21 $repMixed | Out-Null

    $intakeBadScope = New-Intake @{
      licenseTier       = 'floor'
      infraPosture      = 'near-zero'
      scopeDeclarations = @(@{ scopeId = 'hp-ab12'; isolationClass = 'cleanroom' })
      controlSubstitutes = @(@{ checkId = 'asm-defender-servers'; scopeId = 'sub-deadbeef'; substituteClass = 'third-party-edr'; corroboratedBy = 'attested-only' })
      waivers           = @(@{ checkId = 'asm-files-zone-redundant'; scopeId = 'hp-9999'; reasonCode = 'accepted-risk'; approverRole = 'risk-owner'; expiryDays = 30; approvedOn = '2026-12-01'; evidenceHash = 'sha256:' + ('c' * 64) })
    }
    $warnings = @()
    $repWarn = New-TrackReport -Snapshot $snap -Intake $intakeBadScope -WarningVariable warnings 3>$null
    $warnings.Count | Should -Be 3
    ($warnings -join ' ') | Should -Match 'hp-ab12'
    ($warnings -join ' ') | Should -Match 'sub-deadbeef'
    ($warnings -join ' ') | Should -Match 'hp-9999'
    @($repWarn.designScopes.scopeId) | Should -Not -Contain 'hp-ab12'
    @($repWarn.designScopes.scopeId) | Should -Not -Contain 'sub-deadbeef'
    Assert-ValidC21 $repWarn | Out-Null
  }

  It 'does not short-circuit estate-wide for single-sub controlSubstitutes or waivers on a multi-subscription snapshot' {
    $twoSubSnap = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-22T12:00:00Z'
      subscriptions = @(
        @{
          id              = 'sub-11111111'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Free' }
          hostPools       = @(@{ id = 'hp-11111111'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-11111111'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $false })
        }
        @{
          id              = 'sub-22222222'
          regions         = @('centralus')
          defenderPlans   = @{ VirtualMachines = 'Free' }
          hostPools       = @(@{ id = 'hp-22222222'; region = 'centralus'; type = 'Pooled'; sessionHosts = @{ total = 2 } })
          storageAccounts = @(@{ id = 'st-22222222'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $false })
        }
      )
    }

    # 1. Single-sub controlSubstitutes on asm-defender-servers leaves sub-22222222 as gap.
    $intakeSingleSub = New-Intake @{
      licenseTier        = 'e5'
      infraPosture       = 'enterprise'
      controlSubstitutes = @(
        @{ checkId = 'asm-defender-servers'; scopeId = 'sub-11111111'; substituteClass = 'third-party-edr'; corroboratedBy = 'diagnostic-export' }
      )
    }
    $repSingleSub = New-TrackReport -Snapshot $twoSubSnap -Intake $intakeSingleSub
    $defRow = Get-Row $repSingleSub 'asm-defender-servers'
    $defRow.outcome | Should -Be 'gap'
    $defRow.inputProvenance | Should -Be 'mixed'
    (@($defRow.subjects | Where-Object { $_.id -eq 'sub-11111111' })[0]).outcome | Should -Be 'not-applicable'
    (@($defRow.subjects | Where-Object { $_.id -eq 'sub-22222222' })[0]).outcome | Should -Be 'gap'
    Assert-ValidC21 $repSingleSub | Out-Null

    # 2. Single-sub waiver on asm-files-private-endpoint marks st-11111111 N/A while st-22222222 stays gap.
    $intakeSingleWaiver = New-Intake @{
      licenseTier  = 'floor'
      infraPosture = 'enterprise'
      waivers      = @(
        @{
          checkId      = 'asm-files-private-endpoint'
          scopeId      = 'sub-11111111'
          reasonCode   = 'accepted-risk'
          approverRole = 'risk-owner'
          expiryDays   = 90
          approvedOn   = '2026-12-01'
          evidenceHash = 'sha256:' + ('d' * 64)
        }
      )
    }
    $repSingleWaiver = New-TrackReport -Snapshot $twoSubSnap -Intake $intakeSingleWaiver
    $peRow = Get-Row $repSingleWaiver 'asm-files-private-endpoint'
    $peRow.outcome | Should -Be 'gap'
    $peRow.inputProvenance | Should -Be 'mixed'
    (@($peRow.subjects | Where-Object { $_.id -eq 'st-11111111' })[0]).outcome | Should -Be 'not-applicable'
    (@($peRow.subjects | Where-Object { $_.id -eq 'st-22222222' })[0]).outcome | Should -Be 'gap'
    Assert-ValidC21 $repSingleWaiver | Out-Null
  }
}
