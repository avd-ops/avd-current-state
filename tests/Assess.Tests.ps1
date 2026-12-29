#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for lib/AvdAssess.psm1, the avd-assess method runner (avd-assess phase 4): the pinned
# copies under assess/ and contracts/, the evaluator's four outcomes, the scoring and the C21 report.
# The fixture snapshots are C11 shaped and, like ARM, omit what wasn't collected.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  Import-Module (Join-Path $script:root 'lib/AvdAssess.psm1') -Force

  function Read-TestJson { param([string] $Path) Get-Content -LiteralPath (Join-Path $script:root $Path) -Raw | ConvertFrom-Json }
  function ConvertTo-Doc { param($Data) $Data | ConvertTo-Json -Depth 20 | ConvertFrom-Json }

  $script:method = Read-TestJson 'assess/method.json'
  $script:register = Read-TestJson 'contracts/fact-register.json'
  $script:intake = Read-TestJson 'tests/portal/fixtures/intake.json'
  $script:schema = Join-Path $script:root 'contracts/assessment.schema.json'

  # One estate, two subscriptions: every pinned check gets pass, warn and unknown subjects.
  $script:snapshot = ConvertTo-Doc @{
    schema = 'avd-current-state-facts/v1'; estate = 'est-0a1b2c3d'; generatedUtc = '2026-10-21T09:00:00Z'
    subscriptions = @(
      @{ id = 'sub-1a2b3c4d'; regions = @('eastus2'); defenderPlans = @{ VirtualMachines = 'Standard'; StorageAccounts = 'Free' }
        hostPools = @(
          @{ id = 'hp-00000001'; region = 'eastus2'; type = 'Personal'; startVmOnConnect = $false; appGroups = @('Desktop')
            redirection = @{ drives = 'off'; usb = 'off' }; sessionHosts = @{ total = 4; notTrustedLaunch = 0 } }
          @{ id = 'hp-00000002'; region = 'eastus2'; type = 'Pooled'; startVmOnConnect = $true; preferredAppGroupType = 'Desktop'
            redirection = @{ drives = 'on'; usb = 'off' }; sessionHosts = @{ total = 1; notTrustedLaunch = 1 } }
          @{ id = 'hp-00000003'; region = 'eastus2'; type = 'Pooled'; sessionHosts = @{ total = 3 } })
        storageAccounts = @(
          @{ id = 'st-00000001'; kind = 'FileStorage'; sku = 'Premium_ZRS'; privateEndpoint = $true; smbChannelEncryption = 'gcm' }
          @{ id = 'st-00000002'; kind = 'FileStorage'; sku = 'Premium_LRS' }
          @{ id = 'st-00000003'; kind = 'StorageV2'; sku = 'Standard_LRS'; privateEndpoint = $false })
        network = @{ virtualNetworks = 2; customDnsVirtualNetworks = 1; defaultRoutes = 1; privateEndpoints = 1 } }
      @{ id = 'sub-5e6f7a8b'; regions = @('centralus'); hostPools = @(); storageAccounts = @() })
  }

  function Get-Row { param($Report, [string] $Id) @($Report.results | Where-Object { $_.check -eq $Id })[0] }
  function New-TestReport {
    param($Snapshot = $script:snapshot, $Intake = $script:intake, $Method = $script:method)
    $sha = if ($null -ne $Intake) { 'ef' * 32 } else { $null }
    Get-AvdAssessment -Method $Method -MethodCommit ('ab' * 20) -MethodSha256 ('cd' * 32) -Register $script:register -Snapshot $Snapshot -SnapshotSha256 ('12' * 32) `
      -Intake $Intake -IntakeSha256 $sha -ProducerName 'avd_current_state_facts.ps1' -ProducerVersion '1.4.0' -GeneratedUtc '2026-10-21T10:00:00Z'
  }
}

Describe 'Pinned copies' {
  It 'assess/ matches avd-assess byte for byte at the pinned commit' {
    $pins = Read-TestJson 'assess/PINS.json'
    $pins.commit | Should -Match '^[0-9a-f]{40}$'
    $pins.source | Should -Be 'https://github.com/avd-ops/avd-assess'
    @($pins.files.PSObject.Properties).Count | Should -Be 5
    foreach ($f in $pins.files.PSObject.Properties) {
      (Get-FileHash (Join-Path $script:root "assess/$($f.Name)") -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $f.Value -Because $f.Name
    }
  }

  It 'pins assess/ and contracts/ to the same avd-assess commit' {
    (Read-TestJson 'assess/PINS.json').commit | Should -Be (Read-TestJson 'contracts/PINS.json').commit
  }

  It 'pins assess/ and contracts/ to the same avd-assess release and manifest' {
    $a = Read-TestJson 'assess/PINS.json'; $c = Read-TestJson 'contracts/PINS.json'
    $a.release | Should -Match '^v\d+\.\d+\.\d+$'
    $a.manifest | Should -Match '^[0-9a-f]{64}$'
    $c.release | Should -Be $a.release
    $c.manifest | Should -Be $a.manifest
  }

  It 'every pinned copy checks out against the release manifest (the vendored bundle verifier)' {
    # docs/distribution-spec.md in avd-assess, sections 8 and 9: the manifest's own hash is the pin and
    # it pins every file. Bundle paths are found by base name, which the release keeps unique.
    $a = Read-TestJson 'assess/PINS.json'
    $manifest = Read-TestJson 'assess/datapackage.json'
    $manifest.version | Should -Be $a.release.TrimStart('v')
    $manifest.avdAssess.tag | Should -Be $a.release
    $manifest.avdAssess.commit | Should -Be $a.commit
    $map = @{}
    foreach ($dir in 'assess', 'contracts') {
      foreach ($f in (Read-TestJson "$dir/PINS.json").files.PSObject.Properties) {
        $paths = @($manifest.resources | Where-Object { ($_.path -split '/')[-1] -ceq $f.Name } | ForEach-Object path)
        $paths | Should -HaveCount 1 -Because "$dir/$($f.Name) must be one file in the release"
        $map[$paths[0]] = "$dir/$($f.Name)"
      }
    }
    Import-Module (Join-Path $script:root 'assess/AvdAssessBundle.psm1') -Force
    $checks = @(Get-AvdAssessBundleCheck -Path $script:root -ManifestPath (Join-Path $script:root 'assess/datapackage.json') -ManifestSha256 $a.manifest -PathMap $map)
    $checks | Should -Not -BeNullOrEmpty
    @($checks | Where-Object status -eq 'FAIL' | ForEach-Object { "$($_.id): $($_.detail)" }) | Should -BeNullOrEmpty
    @($checks | Where-Object id -eq 'manifest-pin' | Where-Object status -eq 'PASS') | Should -HaveCount 1
    @($checks | Where-Object id -eq 'resource-hash' | Where-Object status -eq 'PASS').detail | Should -Match "^$($map.Count) files match"
  }

  It 'the method cites the register it is pinned with' {
    $script:method.schema | Should -Be 'avd-assess-method/v1'
    $script:method.factRegister | Should -Be $script:register.version
  }

  It 'the method validates against its C20 schema' {
    Test-Json -Json (Get-Content (Join-Path $script:root 'assess/method.json') -Raw) -SchemaFile (Join-Path $script:root 'contracts/assess-method.schema.json') `
      -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'every fact a check cites is in the register' {
    $ids = @($script:register.facts.id)
    foreach ($c in $script:method.checks) { foreach ($f in $c.facts) { $ids | Should -Contain $f -Because $c.id } }
  }

  It 'site/interrogate pack and sha256 match contracts/ and interrogation-pack-pin.js PACK_SHA256' {
    $cPack = [System.IO.File]::ReadAllBytes((Join-Path $script:root 'contracts/interrogation-pack.json'))
    $sPack = [System.IO.File]::ReadAllBytes((Join-Path $script:root 'site/interrogate/interrogation-pack.json'))
    [System.Linq.Enumerable]::SequenceEqual($cPack, $sPack) | Should -BeTrue
    $cSha = [System.IO.File]::ReadAllBytes((Join-Path $script:root 'contracts/interrogation-pack.sha256'))
    $sSha = [System.IO.File]::ReadAllBytes((Join-Path $script:root 'site/interrogate/interrogation-pack.sha256'))
    [System.Linq.Enumerable]::SequenceEqual($cSha, $sSha) | Should -BeTrue
    $cPins = Read-TestJson 'contracts/PINS.json'
    $pinJs = Get-Content -LiteralPath (Join-Path $script:root 'site/interrogate/interrogation-pack-pin.js') -Raw -Encoding UTF8
    $pinJs | Should -Match ("PACK_SHA256\s*=\s*'" + [regex]::Escape($cPins.files.'interrogation-pack.json') + "'")
    $pinJs | Should -Match ("PACK_ASSESS_COMMIT\s*=\s*'" + [regex]::Escape($cPins.commit) + "'")
  }
}

Describe 'Invoke-AvdAssessCheck' {
  BeforeAll {
    # A fixture method: one check per outcome, the gap one with onFail left to its default.
    $script:fourChecks = ConvertTo-Doc @(
      @{ id = 'asm-test-pass'; facts = @('c11.hostPool.type'); rule = @{ each = '/subscriptions/*/hostPools/*'; where = @{ type = @{ eq = 'Personal' } }; expect = @{ 'sessionHosts/total' = @{ min = 2 } }; onFail = 'warn' } }
      @{ id = 'asm-test-warn'; facts = @('c11.hostPool.startVmOnConnect'); rule = @{ each = '/subscriptions/*/hostPools/*'; where = @{ type = @{ eq = 'Personal' } }; expect = @{ startVmOnConnect = @{ eq = $true } }; onFail = 'warn' } }
      @{ id = 'asm-test-gap'; facts = @('c11.storage.sku'); rule = @{ each = '/subscriptions/*/storageAccounts/*'; where = @{ kind = @{ eq = 'FileStorage' } }; expect = @{ sku = @{ in = @('Premium_ZRS') } } } }
      @{ id = 'asm-test-unknown'; facts = @('c11.storage.smbChannelEncryption'); rule = @{ each = '/subscriptions/*/storageAccounts/*'; where = @{ kind = @{ eq = 'StorageV2' } }; expect = @{ smbChannelEncryption = @{ eq = 'gcm' } } } })
  }

  It 'gives <outcome> for <id>' -ForEach @(
    @{ id = 'asm-test-pass'; outcome = 'pass' }
    @{ id = 'asm-test-warn'; outcome = 'warn' }
    @{ id = 'asm-test-gap'; outcome = 'gap' }
    @{ id = 'asm-test-unknown'; outcome = 'unknown' }) {
    $check = @($script:fourChecks | Where-Object id -eq $id)[0]
    (Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register).outcome | Should -Be $outcome
  }

  It 'leaves out subjects the where tests exclude, and keeps the worst outcome' {
    $row = Invoke-AvdAssessCheck -Check $script:fourChecks[2] -Snapshot $script:snapshot -Register $script:register
    @($row.subjects.id) | Should -Be @('st-00000001', 'st-00000002')
    @($row.subjects.outcome) | Should -Be @('pass', 'gap')
  }

  It 'makes a subject missing a property unknown, never a failure' {
    $row = Invoke-AvdAssessCheck -Check $script:fourChecks[3] -Snapshot $script:snapshot -Register $script:register
    @($row.subjects.outcome) | Should -Be @('unknown')
  }

  It 'makes a subject unknown when a where property is missing' {
    $check = ConvertTo-Doc @{ id = 'asm-test-where'; facts = @('c11.storage.kind'); rule = @{ each = '/subscriptions/*/storageAccounts/*'; where = @{ filesIdentity = @{ eq = 'AADKERB' } }; expect = @{ sku = @{ eq = 'Premium_ZRS' } } } }
    @((Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register).subjects.outcome) | Should -Be @('unknown', 'unknown', 'unknown')
  }

  It 'is unknown with no subjects' {
    $empty = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; hostPools = @() }) }
    $row = Invoke-AvdAssessCheck -Check $script:fourChecks[0] -Snapshot $empty -Register $script:register
    $row.outcome | Should -Be 'unknown'
    @($row.subjects).Count | Should -Be 0
  }

  It 'tests booleans as booleans, numbers as numbers and strings ignoring case' {
    $doc = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; hostPools = @(
            @{ id = 'hp-00000001'; type = 'personal'; startVmOnConnect = 'true'; sessionHosts = @{ total = 2.0 } }) }) }
    (Invoke-AvdAssessCheck -Check $script:fourChecks[0] -Snapshot $doc -Register $script:register).outcome | Should -Be 'pass'
    (Invoke-AvdAssessCheck -Check $script:fourChecks[1] -Snapshot $doc -Register $script:register).outcome | Should -Be 'warn' -Because "the string 'true' isn't the boolean true"
  }

  It 'makes min and max on a non-number unknown' {
    $doc = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; hostPools = @(@{ id = 'hp-00000001'; type = 'Personal'; sessionHosts = @{ total = 'many' } }) }) }
    (Invoke-AvdAssessCheck -Check $script:fourChecks[0] -Snapshot $doc -Register $script:register).outcome | Should -Be 'unknown'
  }

  It 'supports ne and max' {
    $check = ConvertTo-Doc @{ id = 'asm-test-ops'; facts = @('c11.hostPool.type'); rule = @{ each = '/subscriptions/*/hostPools/*'; where = @{ type = @{ ne = 'Personal' } }; expect = @{ 'sessionHosts/total' = @{ max = 2 } } } }
    @((Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register).subjects.outcome) | Should -Be @('pass', 'gap')
  }

  It 'lists only the facts the snapshot had' {
    $snap = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; storageAccounts = @(@{ id = 'st-00000001'; kind = 'FileStorage' }) }) }
    $check = @($script:method.checks | Where-Object id -eq 'asm-files-private-endpoint')[0]
    $row = Invoke-AvdAssessCheck -Check $check -Snapshot $snap -Register $script:register
    @($row.facts) | Should -Be @('c11.storage.kind')
    $row.outcome | Should -Be 'unknown'
  }

  It 'runs a check that cites only intake facts over the intake, as the estate' {
    $check = ConvertTo-Doc @{ id = 'asm-test-intake'; facts = @('intake.existingHub'); rule = @{ each = '/workingHours'; expect = @{ start = @{ eq = '07:00' } } } }
    $row = Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Intake $script:intake -Register $script:register
    $row.outcome | Should -Be 'pass'
    @($row.subjects.id) | Should -Be @('est-0a1b2c3d')
    (Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register).outcome | Should -Be 'unknown' -Because 'no intake was answered'
  }

  It 'treats a list as a list: one item or none is not a scalar, and none is still a value' {
    $doc = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; hostPools = @(
            @{ id = 'hp-00000001'; appGroups = @('Desktop') }, @{ id = 'hp-00000002'; appGroups = @() }) }) }
    $check = ConvertTo-Doc @{ id = 'asm-test-list'; facts = @('c11.hostPool.appGroups'); rule = @{ each = '/subscriptions/*/hostPools/*'; expect = @{ appGroups = @{ eq = 'Desktop' } } } }
    $row = Invoke-AvdAssessCheck -Check $check -Snapshot $doc -Register $script:register
    @($row.subjects.outcome) | Should -Be @('unknown', 'unknown')
    @($row.facts) | Should -Be @('c11.hostPool.appGroups')
  }

  It 'excludes a subject a where test rules out, whatever the order of the tests' {
    foreach ($order in @(@('filesIdentity', 'kind'), @('kind', 'filesIdentity'))) {
      $where = [ordered]@{}
      foreach ($k in $order) { $where[$k] = if ($k -eq 'kind') { @{ eq = 'FileStorage' } } else { @{ eq = 'AADKERB' } } }
      $check = ConvertTo-Doc @{ id = 'asm-test-order'; facts = @('c11.storage.kind'); rule = @{ each = '/subscriptions/*/storageAccounts/*'; where = $where; expect = @{ sku = @{ eq = 'Premium_ZRS' } } } }
      @((Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register).subjects.id) | Should -Be @('st-00000001', 'st-00000002') -Because ($order -join ', ')
    }
  }

  It 'refuses a rule test the method format does not have' {
    $check = ConvertTo-Doc @{ id = 'asm-test-badmin'; facts = @('c11.hostPool.type'); rule = @{ each = '/subscriptions/*/hostPools/*'; expect = @{ 'sessionHosts/total' = @{ min = '2' } } } }
    { Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register } | Should -Throw '*asm-test-badmin*min needs a number*'
  }

  It 'refuses an onFail the method format does not have' {
    $check = ConvertTo-Doc @{ id = 'asm-test-bad'; facts = @('c11.hostPool.type'); rule = @{ each = '/subscriptions/*/hostPools/*'; expect = @{ type = @{ eq = 'Pooled' } }; onFail = 'fail' } }
    { Invoke-AvdAssessCheck -Check $check -Snapshot $script:snapshot -Register $script:register } | Should -Throw '*gap or warn*'
  }
}

Describe 'The pinned method over the fixture estate' {
  BeforeAll { $script:report = New-TestReport }

  It 'gives <id> <outcome>' -ForEach @(
    @{ id = 'asm-personal-start-vm-on-connect'; outcome = 'warn' }
    @{ id = 'asm-pooled-host-redundancy'; outcome = 'gap' }
    @{ id = 'asm-files-private-endpoint'; outcome = 'unknown' }
    @{ id = 'asm-files-zone-redundant'; outcome = 'gap' }
    @{ id = 'asm-hosts-trusted-launch'; outcome = 'gap' }
    @{ id = 'asm-drive-usb-redirection-off'; outcome = 'warn' }
    @{ id = 'asm-defender-servers'; outcome = 'unknown' }
    @{ id = 'asm-files-smb-gcm'; outcome = 'unknown' }) {
    (Get-Row $script:report $id).outcome | Should -Be $outcome
  }

  It 'has exactly one row per method check' {
    @($script:report.results.check) | Should -Be @($script:method.checks.id)
  }

  It 'keeps subjects that passed beside the ones that did not' {
    @((Get-Row $script:report 'asm-files-zone-redundant').subjects.outcome) | Should -Be @('pass', 'gap')
    @((Get-Row $script:report 'asm-defender-servers').subjects.outcome) | Should -Be @('pass', 'unknown')
  }

  It 'validates against the C21 schema' {
    $json = $script:report | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'validates against the C21 schema with no intake' {
    $json = (New-TestReport -Intake $null) | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'holds no names, IDs or free text' {
    $json = $script:report | ConvertTo-Json -Depth 12
    $json | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-'
    $json | Should -Not -Match '@|\\\\|/subscriptions/'
  }
}

Describe 'Get-AvdAssessScore' {
  It 'scores a pillar as passing weight over assessed weight, a warn counting half' {
    $rows = @(
      @{ check = 'asm-files-private-endpoint'; outcome = 'pass' }      # security, medium (2)
      @{ check = 'asm-hosts-trusted-launch'; outcome = 'warn' }        # security, medium (2)
      @{ check = 'asm-drive-usb-redirection-off'; outcome = 'gap' }    # security, medium (2)
      @{ check = 'asm-defender-servers'; outcome = 'unknown' }         # security, medium
      @{ check = 'asm-files-smb-gcm'; outcome = 'unknown' })           # security, medium
    $security = @(Get-AvdAssessScore -Method $script:method -Result $rows | Where-Object { $_.pillar -eq 'security' })[0]
    $security.checks | Should -Be 28
    $security.assessed | Should -Be 3
    $security.score | Should -Be 0.5
    $security.coverage | Should -Be 0.107
  }

  It 'scores null with nothing assessed, and lists pillars in name order' {
    $scores = @(Get-AvdAssessScore -Method $script:method -Result @())
    @($scores.pillar) | Should -Be @('cost', 'operations', 'performance', 'reliability', 'security')
    foreach ($s in $scores) { $s.score | Should -BeNullOrEmpty; $s.coverage | Should -Be 0 }
  }

  It 'excludes not-applicable checks from pillar and plane coverage denominators' {
    $intakeOptOut = ConvertTo-Doc @{ schema = 'avd-intake/v1'; estate = 'est-0a1b2c3d'; answeredOn = '2026-10-21'; m365PlaneScope = 'not-used'; powerPlatformPlaneScope = 'not-used' }
    $rep = New-TestReport -Intake $intakeOptOut
    @($rep.results | Where-Object { $_.plane -eq 'm365' } | ForEach-Object outcome) | Should -Be @('not-applicable', 'not-applicable', 'not-applicable')
    @($rep.results | Where-Object { $_.plane -eq 'power-platform' } | ForEach-Object outcome) | Should -Be @('not-applicable', 'not-applicable', 'not-applicable')
    $rep.planes.'m365'.notApplicable | Should -Be 3
    $rep.planes.'power-platform'.notApplicable | Should -Be 3
  }
}

Describe 'Get-AvdAssessDecision' {
  It 'gives every method decision one row' {
    @((Get-AvdAssessDecision -Method $script:method -Snapshot $script:snapshot -Intake $script:intake -Register $script:register).decision) | Should -Be @($script:method.readiness.decision)
  }

  It 'is <status> for <decision> with the intake answered' -ForEach @(
    @{ decision = 'region'; status = 'supported' }
    @{ decision = 'hostPool.type'; status = 'supported' }
    @{ decision = 'hostPool.power'; status = 'supported' }
    @{ decision = 'hostPool.vmSize'; status = 'needs-measurement' }) {
    $rows = @(Get-AvdAssessDecision -Method $script:method -Snapshot $script:snapshot -Intake $script:intake -Register $script:register)
    @($rows | Where-Object { $_.decision -eq $decision })[0].status | Should -Be $status
  }

  It 'needs intake for a decision that takes it when none was answered' {
    $rows = @(Get-AvdAssessDecision -Method $script:method -Snapshot $script:snapshot -Register $script:register)
    @($rows | Where-Object { $_.decision -eq 'region' })[0].status | Should -Be 'needs-intake'
    @($rows | Where-Object { $_.decision -eq 'hostPool.type' })[0].status | Should -Be 'supported'
  }

  It 'is missing-facts for per-pool decisions when no host pool exists, and supported for region' {
    $green = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @() }) }
    $rows = @(Get-AvdAssessDecision -Method $script:method -Snapshot $green -Intake $script:intake -Register $script:register)
    @($rows | Where-Object { $_.decision -eq 'hostPool.type' })[0].status | Should -Be 'missing-facts'
    @($rows | Where-Object { $_.decision -eq 'region' })[0].status | Should -Be 'supported'
  }

  It 'is missing-facts when the snapshot has none of what a decision reads' {
    $bare = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d' }) }
    $rows = @(Get-AvdAssessDecision -Method $script:method -Snapshot $bare -Register $script:register)
    @($rows | Where-Object { $_.decision -eq 'hostPool.type' })[0].status | Should -Be 'missing-facts'
  }
}

Describe 'Get-AvdAssessment refuses' {
  It 'a subject without a pseudonym' {
    $leaky = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; generatedUtc = '2026-10-21T09:00:00Z'; subscriptions = @(@{ id = 'sub-1a2b3c4d'; hostPools = @(@{ id = 'hp-contoso-finance'; type = 'Personal' }) }) }
    { New-TestReport -Snapshot $leaky } | Should -Throw '*no pseudonym*'
  }

  It 'a pseudonym in capitals, which C21 does not allow' {
    $loud = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; generatedUtc = '2026-10-21T09:00:00Z'; subscriptions = @(@{ id = 'SUB-1A2B3C4D'; hostPools = @() }) }
    { New-TestReport -Snapshot $loud } | Should -Throw '*no pseudonym*'
  }

  It 'a snapshot without its generatedUtc' {
    $undated = ConvertTo-Doc @{ estate = 'est-0a1b2c3d'; subscriptions = @(@{ id = 'sub-1a2b3c4d' }) }
    { New-TestReport -Snapshot $undated } | Should -Throw '*generatedUtc*'
  }

  It 'a readiness the method format does not have' {
    $other = ConvertTo-Doc $script:method
    $other.readiness[0].readiness = 'decidible'
    { New-TestReport -Method $other } | Should -Throw "*decidible*"
  }

  It 'a method pinned to another register version' {
    $other = ConvertTo-Doc $script:method
    $other.factRegister = 99
    { New-TestReport -Method $other } | Should -Throw '*register*'
  }

  It 'an intake for another estate' {
    $intake = ConvertTo-Doc $script:intake
    $intake.estate = 'est-99999999'
    { New-TestReport -Intake $intake } | Should -Throw '*another estate*'
  }
}

Describe 'Compare-AvdAssessment (H1.3 / H1.4 C21 parity)' {
  BeforeAll {
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:compareCli = Join-Path $script:root 'Compare-AvdAssessment.ps1'
  }

  It 'reports parity when two clean runs share method, pillar scores, plane coverage, and check outcomes across distinct estates' {
    $ref = ConvertTo-Doc (New-TestReport)
    $candSnap = ConvertTo-Doc $script:snapshot
    $candSnap.estate = 'est-99887766'
    $candSnap.generatedUtc = '2026-10-22T09:00:00Z'
    $candIntake = ConvertTo-Doc $script:intake
    $candIntake.estate = 'est-99887766'
    $cand = ConvertTo-Doc (New-TestReport -Snapshot $candSnap -Intake $candIntake)

    $diff = Compare-AvdAssessment -Reference $ref -Candidate $cand
    $diff.parity | Should -BeTrue
    $diff.methodMatch | Should -BeTrue
    @($diff.pillarDiffs).Count | Should -Be 0
    @($diff.planeDiffs).Count | Should -Be 0
    @($diff.checkDiffs).Count | Should -Be 0
    @($diff.divergentCheckIds).Count | Should -Be 0
  }

  It 'pinpoints divergent pillar scores, plane coverage, and exact divergent check IDs' {
    $ref = ConvertTo-Doc (New-TestReport)
    $candSnap = ConvertTo-Doc $script:snapshot
    # Flip asm-files-zrs from gap -> pass by upgrading the second FileStorage account to Premium_ZRS
    $candSnap.subscriptions[0].storageAccounts[1].sku = 'Premium_ZRS'
    $cand = ConvertTo-Doc (New-TestReport -Snapshot $candSnap)

    $diff = Compare-AvdAssessment -Reference $ref -Candidate $cand
    $diff.parity | Should -BeFalse
    @($diff.pillarDiffs).Count | Should -BeGreaterThan 0
    @($diff.planeDiffs | Where-Object { $_.plane -eq 'azure' }).Count | Should -Be 1
    @($diff.divergentCheckIds).Count | Should -BeGreaterThan 0
    $diff.divergentCheckIds | Should -Contain 'asm-files-zone-redundant'

    $refFile = Join-Path $TestDrive 'ref-assess.json'
    $candFile = Join-Path $TestDrive 'cand-assess.json'
    $ref | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $refFile -Encoding utf8
    $cand | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $candFile -Encoding utf8

    $outParity = & $script:pwsh -NoProfile -NonInteractive -Command "& '$($script:compareCli)' -ReferencePath '$refFile' -CandidatePath '$refFile'; exit `$LASTEXITCODE" 2>&1
    $LASTEXITCODE | Should -Be 0 -Because ($outParity | Out-String)
    ($outParity | Out-String) | Should -Match 'RESULT PASS parity'

    $outDiff = & $script:pwsh -NoProfile -NonInteractive -Command "& '$($script:compareCli)' -ReferencePath '$refFile' -CandidatePath '$candFile'; exit `$LASTEXITCODE" 2>&1
    $LASTEXITCODE | Should -Be 1 -Because ($outDiff | Out-String)
    ($outDiff | Out-String) | Should -Match 'RESULT FAIL divergent_checks=.*asm-files-zone-redundant'
  }

  It 'flags method metadata mismatches even when check outcomes are identical' {
    $ref = ConvertTo-Doc (New-TestReport)
    $cand = ConvertTo-Doc (New-TestReport)
    $cand.method.version = 999
    $diff = Compare-AvdAssessment -Reference $ref -Candidate $cand
    $diff.parity | Should -BeFalse
    $diff.methodMatch | Should -BeFalse
    $diff.methodDiffs[0].field | Should -Be 'version'
  }
}

Describe 'Wave 2 hybrid and Azure Local C20 checks' {
  BeforeAll {
    $script:hybridPassSnapshot = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-28T00:00:00Z'
      azureLocal    = @{ clusters = 1; clustersRegistered23h2Plus = 1; customLocations = 1; vmInstances = 2; connectedMachineAgentConnected = 2 }
      subscriptions = @(
        @{
          id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @(
            @{
              id                             = 'hp-00000010'
              region                         = 'eastus2'
              hostPlacement                  = 'avd-hybrid'
              arcResourceGroupReaderAssigned = $true
              type                           = 'Pooled'
              loadBalancer                   = 'BreadthFirst'
              maxSessionLimit                = 10
              startVmOnConnect               = $false
              scalingPlan                    = @{ method = 'none' }
              sessionHosts                   = @{
                total                           = 2
                azureLocalHosts                 = 0
                arcConnected                    = 2
                arcAgentDisconnected            = 0
                cloudDeviceExtensionFailed      = 0
                clientMultisessionOnHybrid      = 0
                windowsServerEntraOnlyOnHybrid  = 0
              }
            }
          )
          storageAccounts = @(); network = @{}
        }
      )
    }

    $script:hybridFailSnapshot = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-28T00:00:00Z'
      azureLocal    = @{ clusters = 1; clustersRegistered23h2Plus = 0; customLocations = 0; vmInstances = 1; connectedMachineAgentConnected = 1 }
      subscriptions = @(
        @{
          id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @(
            @{
              id                             = 'hp-00000011'
              region                         = 'eastus2'
              hostPlacement                  = 'mixed'
              arcResourceGroupReaderAssigned = $false
              type                           = 'Pooled'
              loadBalancer                   = 'BreadthFirst'
              maxSessionLimit                = 10
              startVmOnConnect               = $true
              scalingPlan                    = @{ method = 'power-management' }
              sessionHosts                   = @{
                total                           = 3
                azureLocalHosts                 = 1
                arcConnected                    = 2
                arcAgentDisconnected            = 1
                cloudDeviceExtensionFailed      = 1
                clientMultisessionOnHybrid      = 1
                windowsServerEntraOnlyOnHybrid  = 1
              }
            },
            @{
              id               = 'hp-00000012'
              region           = 'eastus2'
              hostPlacement    = 'avd-hybrid'
              type             = 'Pooled'
              loadBalancer     = 'BreadthFirst'
              maxSessionLimit  = 10
              startVmOnConnect = $true
              scalingPlan      = @{ method = 'power-management' }
              sessionHosts     = @{
                total                           = 1
                azureLocalHosts                 = 0
                arcConnected                    = 1
                arcAgentDisconnected            = 0
                cloudDeviceExtensionFailed      = 0
                clientMultisessionOnHybrid      = 0
                windowsServerEntraOnlyOnHybrid  = 0
              }
            }
          )
          storageAccounts = @(); network = @{}
        }
      )
    }

    $script:hybridUnknownSnapshot = ConvertTo-Doc @{
      schema        = 'avd-current-state-facts/v1'
      estate        = 'est-0a1b2c3d'
      generatedUtc  = '2026-12-28T00:00:00Z'
      subscriptions = @(
        @{
          id = 'sub-1a2b3c4d'; regions = @('eastus2'); hostPools = @(
            @{
              id           = 'hp-00000013'
              region       = 'eastus2'
              type         = 'Pooled'
              loadBalancer = 'BreadthFirst'
              sessionHosts = @{ total = 1; arcConnected = 1 }
            }
          )
          storageAccounts = @(); network = @{}
        }
      )
    }
  }

  It 'evaluates all 6 hybrid and Azure Local checks to pass on a compliant snapshot and validates C21 schema' {
    $rep = New-TestReport -Snapshot $script:hybridPassSnapshot -Intake $null
    foreach ($id in @(
      'asm-hybrid-no-mixed-pool',
      'asm-hybrid-hostpool-identity-reader',
      'asm-hybrid-arc-extension-healthy',
      'asm-hybrid-no-native-autoscale',
      'asm-hybrid-supported-os',
      'asm-azure-local-cluster-readiness'
    )) {
      (Get-Row $rep $id).outcome | Should -Be 'pass' -Because $id
    }
    $json = $rep | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'evaluates all 6 hybrid and Azure Local checks to gap/warn on non-compliant snapshots and validates C21 schema' {
    $rep = New-TestReport -Snapshot $script:hybridFailSnapshot -Intake $null
    (Get-Row $rep 'asm-hybrid-no-mixed-pool').outcome | Should -Be 'gap'
    (Get-Row $rep 'asm-hybrid-hostpool-identity-reader').outcome | Should -Be 'gap'
    (Get-Row $rep 'asm-hybrid-arc-extension-healthy').outcome | Should -Be 'gap'
    (Get-Row $rep 'asm-hybrid-no-native-autoscale').outcome | Should -Be 'warn'
    (Get-Row $rep 'asm-hybrid-supported-os').outcome | Should -Be 'gap'
    (Get-Row $rep 'asm-azure-local-cluster-readiness').outcome | Should -Be 'gap'
    $json = $rep | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }

  It 'evaluates omitted arcResourceGroupReaderAssigned and absent hybrid facts to unknown, never false gap' {
    $rep = New-TestReport -Snapshot $script:hybridUnknownSnapshot -Intake $null
    foreach ($id in @(
      'asm-hybrid-no-mixed-pool',
      'asm-hybrid-hostpool-identity-reader',
      'asm-hybrid-arc-extension-healthy',
      'asm-hybrid-no-native-autoscale',
      'asm-hybrid-supported-os',
      'asm-azure-local-cluster-readiness'
    )) {
      (Get-Row $rep $id).outcome | Should -Be 'unknown' -Because $id
    }
    $json = $rep | ConvertTo-Json -Depth 12
    Test-Json -Json $json -SchemaFile $script:schema -ErrorVariable errs -ErrorAction SilentlyContinue | Should -BeTrue -Because "$errs"
  }
}
