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

  $script:intakeSchemaV1 = Join-Path $script:root 'contracts/intake.schema.json'
  $script:intakeSchemaV2 = Join-Path $script:root 'contracts/intake-v2.schema.json'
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
    schema                    = 'avd-interrogation-bundle/v2'
    status                    = 'aligned-with-blockers'
    ruleSetSha256             = 'sha256:1f1a9909cc3ae95660895de3b5c061c53fdce8be6ba96c1af76036a56941cb8f'
    designFingerprint         = 'sha256:' + ('a' * 64)
    hasSuppressedSmallCohorts = $false
    cohorts                   = @(
      @{ cohortId = 'hp-00000001'; stampId = 'sub-1a2b3c4d'; sampleBand = '100+'; outcome = 'allowed' }
    )
    decisions                 = @(
      @{ cohortId = 'hp-00000001'; field = 'est.isolationClass'; value = 'standard'; source = 'human'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.availabilityClass'; value = 'standard-business'; source = 'human'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.legacyAuthRequired'; value = 'none'; source = 'human'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.licenseSku'; value = 'm365-e5'; source = 'llm-proposed'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.infraPosture'; value = 'near-zero'; source = 'human'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'est.identityLane'; value = 'entra-only'; source = 'human'; confirmed = $true; citedRules = @() }
      @{ cohortId = 'hp-00000001'; field = 'hp.poolType'; value = 'personal'; source = 'gac-deduced'; confirmed = $true; citedRules = @('non-ms-app-pooled') }
    )
    conflicts                 = @()
    blockers                  = @()
    costGuardOutcome          = 'non-positive'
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
  It 'refuses bundles containing forbidden private keys, <10 sampleBands, or unconfirmed llm-proposed decisions' {
    $wh = @{ start = '07:00'; end = '19:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
    foreach ($badKey in @('evidenceSaltHex', 'approverRole', 'approvedOn', 'quoteSpan', 'exactUserCount')) {
      $bad = ConvertTo-Doc $script:cleanBundle
      $bad | Add-Member -NotePropertyName $badKey -NotePropertyValue 'redacted-test'
      { ConvertTo-AvdIntakeFromInterrogation -Bundle $bad -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*forbidden private key*'
    }
    foreach ($band in @('1-2', '3-9')) {
      $small = ConvertTo-Doc $script:cleanBundle
      $small.cohorts[0].sampleBand = $band
      { ConvertTo-AvdIntakeFromInterrogation -Bundle $small -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*disallowed sampleBand*'
    }
    $unconfLlm = ConvertTo-Doc $script:cleanBundle
    $unconfLlm.decisions[3].confirmed = $false
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $unconfLlm -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*requires confirmed=true*'
  }

  It 'refuses lossy v1 conversion when hasSuppressedSmallCohorts is true or cohortId is non-8-hex' {
    $wh = @{ start = '07:00'; end = '19:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'UTC' }
    $supBundle = ConvertTo-Doc $script:cleanBundle
    $supBundle.hasSuppressedSmallCohorts = $true
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $supBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh -TargetVersion 'v1' } | Should -Throw '*hasSuppressedSmallCohorts*'

    $alnumBundle = ConvertTo-Doc $script:cleanBundle
    $alnumBundle.cohorts[0].cohortId = 'hp-ab12'
    $alnumBundle.decisions[0].cohortId = 'hp-ab12'
    $alnumBundle.decisions += (ConvertTo-Doc @{ cohortId = 'hp-ab12'; field = 'hp.availabilityClass'; value = 'standard-business'; source = 'human'; confirmed = $true; citedRules = @() })
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $alnumBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh -TargetVersion 'v1' } | Should -Throw '*incompatible with avd-intake/v1*'

    # Default v2 conversion preserves 4..12 alnum scopeId cleanly without silently dropping decisions.
    $v2Alnum = ConvertTo-AvdIntakeFromInterrogation -Bundle $alnumBundle -Estate 'est-ab12' -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh
    $v2Alnum.schema | Should -Be 'avd-intake/v2'
    @($v2Alnum.scopeDeclarations.scopeId) | Should -Contain 'est-ab12'
    @($v2Alnum.scopeDeclarations.scopeId) | Should -Contain 'hp-ab12'
    Test-Json -Json ($v2Alnum | ConvertTo-Json -Depth 20) -SchemaFile $script:intakeSchemaV2 -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'completes full Mode A round-trip C11 -> C19 v2 -> C21 schema-valid and supports explicit 8-hex v1 with -AllowLossyV1' {
    $wh = @{ start = '07:00'; end = '19:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'America/Chicago' }
    $intakeV2 = ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' `
      -ResidencyRequired $false -PreferredRegions @('centralus') -ExistingHub 'none' -WorkingHours $wh -UseCases @('knowledge-worker')
    $intakeV2Json = $intakeV2 | ConvertTo-Json -Depth 20
    $intakeV2.schema | Should -Be 'avd-intake/v2'
    $intakeV2.interrogation.designFingerprint | Should -Be ('sha256:' + ('a' * 64))
    @($intakeV2.scopeDeclarations.scopeId) | Should -Contain 'est-0a1b2c3d'
    @($intakeV2.scopeDeclarations.scopeId) | Should -Not -Contain 'hp-00000001'
    Test-Json -Json $intakeV2Json -SchemaFile $script:intakeSchemaV2 -ErrorVariable intakeErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$intakeErrs"

    $report = Get-AvdAssessment -Method $script:method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) `
      -Register $script:register -Snapshot $script:snapshot -SnapshotSha256 ('12' * 32) `
      -Intake ($intakeV2Json | ConvertFrom-Json) -IntakeSha256 ('ef' * 32) `
      -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.4.0' -GeneratedUtc '2026-12-23T06:00:00Z'
    $reportJson = $report | ConvertTo-Json -Depth 20
    $report.assessmentScopeDigest | Should -Match '^sha256:[0-9a-f]{64}$'
    $report.interrogation.costGuardOutcome | Should -Be 'non-positive'
    Test-Json -Json $reportJson -SchemaFile $script:assessSchema -ErrorVariable assessErrs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$assessErrs"

    { ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' `
      -ResidencyRequired $false -PreferredRegions @('centralus') -ExistingHub 'none' -WorkingHours $wh -TargetVersion 'v1' } | Should -Throw '*AllowLossyV1*'

    $intakeV1 = ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-23' `
      -ResidencyRequired $false -PreferredRegions @('centralus') -ExistingHub 'none' -WorkingHours $wh -TargetVersion 'v1' -AllowLossyV1
    $intakeV1.schema | Should -Be 'avd-intake/v1'
    Test-Json -Json ($intakeV1 | ConvertTo-Json -Depth 20) -SchemaFile $script:intakeSchemaV1 -ErrorVariable v1Errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$v1Errs"
  }

  It 'maps est.*/sub.*/hp.* to estate/stampId/cohortId in scopeDeclarations and never relabels v1 trackFingerprint' {
    $wh = @{ start = '08:00'; end = '17:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'UTC' }
    $scopedBundle = ConvertTo-Doc @{
      schema                    = 'avd-interrogation-bundle/v2'
      status                    = 'aligned'
      ruleSetSha256             = 'sha256:' + ('1' * 64)
      designFingerprint         = 'sha256:' + ('b' * 64)
      hasSuppressedSmallCohorts = $false
      cohorts                   = @(
        @{ cohortId = 'hp-00000001'; stampId = 'sub-1a2b3c4d'; sampleBand = '100+'; outcome = 'allowed' }
      )
      decisions                 = @(
        @{ cohortId = 'hp-00000001'; field = 'est.isolationClass'; value = 'cleanroom'; source = 'human'; confirmed = $true; citedRules = @() }
        @{ cohortId = 'hp-00000001'; field = 'sub.infraPosture'; value = 'near-zero'; source = 'human'; confirmed = $true; citedRules = @() }
        @{ cohortId = 'hp-00000001'; field = 'hp.availabilityClass'; value = 'standard-business'; source = 'human'; confirmed = $true; citedRules = @() }
      )
      conflicts                 = @()
      blockers                  = @()
      costGuardOutcome          = 'non-positive'
    }
    $scopedIntake = ConvertTo-AvdIntakeFromInterrogation -Bundle $scopedBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' `
      -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh
    $byScope = @{}
    foreach ($sd in $scopedIntake.scopeDeclarations) { $byScope[$sd.scopeId] = $sd }
    $byScope['est-0a1b2c3d'].isolationClass | Should -Be 'cleanroom'
    $byScope['sub-1a2b3c4d'].infraPosture | Should -Be 'near-zero'
    $byScope['hp-00000001'].availabilityClass | Should -Be 'standard-business'

    $v1Bundle = ConvertTo-Doc @{
      schema                     = 'avd-interrogation-bundle/v1'
      status                     = 'aligned'
      ruleSetSha256              = 'sha256:' + ('1' * 64)
      trackFingerprint           = 'sha256:' + ('c' * 64)
      suppressedSmallCohortCount = 0
      cohorts                    = @(
        @{ cohortId = 'hp-00000001'; stampId = 'sub-1a2b3c4d'; sampleBand = '100+'; outcome = 'allowed' }
      )
      decisions                  = @(
        @{ cohortId = 'hp-00000001'; field = 'est.isolationClass'; value = 'standard'; provenance = 'confirmed'; citedRules = @() }
      )
      conflicts                  = @()
      blockers                   = @()
      costGuardOutcome           = 'non-positive'
    }
    $v2FromV1 = ConvertTo-AvdIntakeFromInterrogation -Bundle $v1Bundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' `
      -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh
    $v2FromV1.Contains('interrogation') | Should -BeFalse
    Test-Json -Json ($v2FromV1 | ConvertTo-Json -Depth 20) -SchemaFile $script:intakeSchemaV2 -ErrorVariable v2Errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$v2Errs"
  }

  It 'rejects trailing-newline (\n) inputs in ValidatePattern, bundle safety, and regex checks' {
    $wh = @{ start = '08:00'; end = '17:00'; days = @('Mon', 'Tue', 'Wed', 'Thu', 'Fri'); timeZone = 'UTC' }
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate "est-0a1b2c3d`n" -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $script:cleanBundle -Estate 'est-0a1b2c3d' -AnsweredOn "2026-12-24`n" -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw

    $nlCohortBundle = ConvertTo-Doc $script:cleanBundle
    $nlCohortBundle.cohorts[0].cohortId = "hp-0a1b2c3d`n"
    { ConvertTo-AvdIntakeFromInterrogation -Bundle $nlCohortBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh } | Should -Throw '*invalid pseudonym*'

    $nlFpBundle = ConvertTo-Doc $script:cleanBundle
    $nlFpBundle.designFingerprint = ('sha256:' + ('a' * 64) + "`n")
    $resNlFp = ConvertTo-AvdIntakeFromInterrogation -Bundle $nlFpBundle -Estate 'est-0a1b2c3d' -AnsweredOn '2026-12-24' -ResidencyRequired $false -ExistingHub 'none' -WorkingHours $wh
    $resNlFp.Contains('interrogation') | Should -BeFalse
  }
}
