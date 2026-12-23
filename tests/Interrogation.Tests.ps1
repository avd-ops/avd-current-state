#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline Mode A tests for lib/AvdInterrogation.psm1 (avd-ops ADR 0062 Phase 3):
# bootstrap preflight, immutable C11 observed-slot preload, observed-vs-declared diffs,
# bundle safety refusal (<10 / private keys), and full C11 -> C19 -> C21 round-trip.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdInterrogation.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

  function Read-TestJson { param([string]$Path) Get-Content -LiteralPath (Join-Path $script:root $Path) -Raw | ConvertFrom-Json }
  function ConvertTo-Doc { param($Data) $Data | ConvertTo-Json -Depth 20 | ConvertFrom-Json }

  $script:intakeSchema = Join-Path $script:root 'contracts/intake.schema.json'
  $script:assessSchema = Join-Path $script:root 'contracts/assessment.schema.json'
  $script:method = Read-TestJson 'assess/method.json'
  $script:register = Read-TestJson 'contracts/fact-register.json'

  $script:snapshot = ConvertTo-Doc @{
    schema         = 'avd-current-state-facts/v1'
    estate         = 'est-0a1b2c3d'
    generatedUtc   = '2026-12-23T06:00:00Z'
    cloud          = 'commercial'
    isolationEdges = @(@{ from = 'sub-1a2b3c4d'; to = 'sub-5e6f7a8b'; kind = 'peering' })
    entra          = @{ subscribedSkus = @{ SPE_E5 = 50; SPE_E3 = 100 } }
    m365           = @{ m365AppsSharedComputerActivation = $true }
    subscriptions  = @(
      @{
        id              = 'sub-1a2b3c4d'
        regions         = @('centralus')
        logAnalytics    = @{ sentinelEnabled = $false; sentinelDataLakeAttached = $true; uncappedWorkspaces = 1 }
        storageAccounts = @(
          @{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $true }
        )
        hostPools       = @(
          @{
            id              = 'hp-00000001'
            region          = 'centralus'
            type            = 'Pooled'
            hostPlacement   = 'azure-local'
            maxSessionLimit = 20
            sessionHosts    = @{ total = 6; gpuHosts = 2; notTrustedLaunch = 0 }
          }
        )
      }
    )
  }

  $script:cleanBundle = ConvertTo-Doc @{
    schema                     = 'avd-interrogation-bundle/v1'
    status                     = 'aligned-with-blockers'
    ruleSetSha256              = 'sha256:1f1a9909cc3ae95660895de3b5c061c53fdce8be6ba96c1af76036a56941cb8f'
    trackFingerprint           = 'sha256:' + ('a' * 64)
    suppressedSmallCohortCount = 1
    cohorts                    = @(
      @{ cohortId = 'hp-00000001'; stampId = 'sub-1a2b3c4d'; sampleBand = '100+'; outcome = 'allowed' }
    )
    decisions                  = @(
      @{ cohortId = 'hp-00000001'; field = 'hp.isolationClass'; value = 'standard'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.availabilityClass'; value = 'standard-business'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.legacyAuthRequired'; value = 'none'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.licenseSku'; value = 'm365-e5'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.infraPosture'; value = 'near-zero'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.identityLane'; value = 'entra-only'; provenance = 'confirmed'; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.poolType'; value = 'personal'; provenance = 'confirmed'; citedRules = @() }
    )
    conflicts                  = @()
    blockers                   = @()
    costGuardOutcome           = 'unknown'
  }
}

Describe 'Test-AvdInterrogationPreflight' {
  It 'allows commercial standard online with LLM eligible' {
    $r = Test-AvdInterrogationPreflight -Cloud 'commercial' -IsolationClass 'standard'
    $r.allowed | Should -BeTrue
    $r.exitStatus | Should -Be 'ready'
    $r.llmAllowed | Should -BeTrue
  }

  It 'disables LLM for usgov, cleanroom, and offline modes' {
    (Test-AvdInterrogationPreflight -Cloud 'usgov' -IsolationClass 'sovereign-usgov').llmAllowed | Should -BeFalse
    (Test-AvdInterrogationPreflight -Cloud 'commercial' -IsolationClass 'cleanroom').llmAllowed | Should -BeFalse
    (Test-AvdInterrogationPreflight -Cloud 'commercial' -IsolationClass 'standard' -Offline).llmAllowed | Should -BeFalse
  }

  It 'fails closed on sovereign-enclave, secret, air-gapped, and empty inputs' {
    foreach ($c in @('secret', 'topsecret', 'air-gapped', '')) {
      $r = Test-AvdInterrogationPreflight -Cloud $c -IsolationClass 'standard'
      $r.allowed | Should -BeFalse
      $r.exitStatus | Should -Be 'unsupported-environment'
      $r.llmAllowed | Should -BeFalse
    }
    $enc = Test-AvdInterrogationPreflight -Cloud 'commercial' -IsolationClass 'sovereign-enclave'
    $enc.allowed | Should -BeFalse
    $enc.exitStatus | Should -Be 'unsupported-environment'
  }
}

Describe 'Get-AvdInterrogationPreload' {
  It 'maps est-*, sub-*, and hp-* facts into immutable observed-c11 slots' {
    $p = Get-AvdInterrogationPreload -Snapshot $script:snapshot
    $p.estateSlots['est.cloud'].observed.value | Should -Be 'commercial'
    $p.estateSlots['est.cloud'].observed.immutable | Should -BeTrue
    $p.estateSlots['est.cloud'].declared | Should -BeNullOrEmpty
    $p.estateSlots['est.licenseTier'].observed.value | Should -Be 'e5'
    $p.estateSlots['est.desktopOfficeDeployed'].observed.value | Should -BeTrue
    @($p.estateSlots['est.isolationEdges'].observed.value).Count | Should -Be 1

    $subSlots = $p.subscriptions['sub-1a2b3c4d']
    $subSlots['sub.sentinelEnabled'].observed.value | Should -BeFalse
    $subSlots['sub.sentinelDataLakeAttached'].observed.value | Should -BeTrue
    $subSlots['sub.sentinelGrantMisuseDetected'].observed.value | Should -BeTrue
    $subSlots['sub.mediaTier'].observed.value | Should -Be 'ssd'

    $hpSlots = $p.hostPools['hp-00000001']
    $hpSlots['hp.poolType'].observed.value | Should -Be 'pooled'
    $hpSlots['hp.hostPlacement'].observed.value | Should -Be 'azure-local'
    $hpSlots['hp.maxSessionLimit'].observed.value | Should -Be 20
    $hpSlots['hp.gpuVendor'].observed.value | Should -Be 'nvidia'
    $hpSlots['hp.estimatedHosts'].observed.value | Should -Be 6
  }
}

Describe 'Compare-AvdInterrogationIntent' {
  It 'surfaces observed-vs-declared conflicts without mutating observed-c11' {
    $p = Get-AvdInterrogationPreload -Snapshot $script:snapshot
    $diff = Compare-AvdInterrogationIntent -Preload $p -Bundle $script:cleanBundle
    $diff.conflictCount | Should -BeGreaterOrEqual 1
    $poolConflict = @($diff.observedVsDeclaredDiffs | Where-Object { $_.scopeId -eq 'hp-00000001' -and $_.field -eq 'hp.poolType' })[0]
    $poolConflict.status | Should -Be 'conflict'
    $poolConflict.observedValue | Should -Be 'pooled'
    $poolConflict.declaredValue | Should -Be 'personal'
    $p.hostPools['hp-00000001']['hp.poolType'].observed.value | Should -Be 'pooled'
  }
}

Describe 'ConvertTo-AvdIntakeFromInterrogation' {
  It 'refuses bundles containing forbidden private keys or <10 sampleBands' {
    $wh = @{ start = '07:00'; end = '19:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
    foreach ($badKey in @('evidenceSaltHex', 'quoteSpan', 'exactUserCount')) {
      $bad = ConvertTo-Doc $script:cleanBundle
      $bad | Add-Member -NotePropertyName $badKey -NotePropertyValue 'redacted-test'
      { ConvertTo-AvdIntakeFromInterrogation -Bundle $bad -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*forbidden private key*'
    }
    foreach ($band in @('1-2', '3-9')) {
      $small = ConvertTo-Doc $script:cleanBundle
      $small.cohorts[0].sampleBand = $band
      { ConvertTo-AvdIntakeFromInterrogation -Bundle $small -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*disallowed sampleBand*'
    }
  }

  It 'completes full Mode A round-trip C11 -> C19 -> C21 schema-valid' {
    $wh = @{ start = '07:00'; end = '19:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
    $intake = ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' `
      -ResidencyRequired $false -PreferredRegions @('centralus') -ExistingHub 'none' -WorkingHours $wh
    $intakeJson = $intake | ConvertTo-Json -Depth 20
    Test-Json -Json $intakeJson -SchemaFile $script:intakeSchema -ErrorVariable intakeErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$intakeErrs"

    $report = Get-AvdAssessment -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $script:snapshot -SnapshotSha256 ('12' * 32) `
      -Intake ($intakeJson | ConvertFrom-Json) -IntakeSha256 ('ef' * 32) `
      -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.4.0' -GeneratedUtc '2026-12-23T06:00:00Z'
    $reportJson = $report | ConvertTo-Json -Depth 20
    Test-Json -Json $reportJson -SchemaFile $script:assessSchema -ErrorVariable assessErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$assessErrs"
  }
}
