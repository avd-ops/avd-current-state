#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Comprehensive offline PR 1 tests for Export-AvdAsBuiltReport.ps1 and lib/AvdAsBuilt.psm1.

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:entry = Join-Path $script:root 'Export-AvdAsBuiltReport.ps1'
  Import-Module (Join-Path $script:root 'lib/AvdAsBuilt.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdDocx.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdReport.psm1') -Force
  if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
  }

  function Write-JsonUtf8 {
    param([string]$Path, $Data)
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { [void][System.IO.Directory]::CreateDirectory($parent) }
    $json = $Data | ConvertTo-Json -Depth 12
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
  }

  function New-SyntheticPackage {
    param([string]$BaseDir, [switch]$IncludeSecret, [string]$HostPoolName = 'hp-contoso-pooled')
    $pkg = Join-Path $BaseDir 'avd-current-state-20261227T120000'
    $sub = Join-Path $pkg 'contoso-avd-sub'
    $res = Join-Path $sub 'rebuild/resources'
    $rest = Join-Path $sub 'rebuild/rest'

    Write-JsonUtf8 -Path (Join-Path $pkg 'manifest.json') -Data @{
      PackageName     = 'avd-current-state-20261227T120000'
      GeneratedUtc    = '2026-12-27T12:00:00Z'
      Cloud           = 'commercial'
      PlanesCollected = @{
        azure            = @{ status = 'collected' }
        entra            = @{ status = 'collected' }
        intune           = @{ status = 'collected' }
        m365             = @{ status = 'partial' }
        'power-platform' = @{ status = 'collected' }
      }
      RebuildScope = @{
        Withheld = @(@{ path = 'secret-example.json'; reason = 'collector-side withheld' })
        Reads    = @(@{ name = 'budgets'; status = 'ok' }, @{ name = 'run-commands'; status = 'skipped' })
      }
      Warnings = @('Synthetic test warning')
      Files    = @(@{ RelativePath = 'summary.md'; SizeKB = 1.2 })
    }

    Write-JsonUtf8 -Path (Join-Path $pkg 'rebuild/blueprint.json') -Data @{
      schema            = 'avd-current-state-rebuild-blueprint/v1'
      landingZoneCommit = '0000000000000000000000000000000000000000'
    }

    $rdp = 'audiocapturemode:i:1;enablerdsaadauth:i:1;redirectclipboard:i:0;use multimon:i:1;'
    $hpObj = @{
      id         = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.DesktopVirtualization/hostPools/' + $HostPoolName
      name       = $HostPoolName
      location   = 'eastus'
      properties = @{
        hostPoolType          = 'Pooled'
        loadBalancerType      = 'BreadthFirst'
        maxSessionLimit       = 12
        validationEnvironment = $false
        startVMOnConnect      = $true
        publicNetworkAccess   = 'Disabled'
        customRdpProperty     = $rdp
        registrationInfo      = @{ token = 'super-secret-reg-token-SHOULD-BE-DROPPED-123456' }
      }
    }
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.desktopvirtualization-hostpools.json') -Data @($hpObj)
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.desktopvirtualization-workspaces.json') -Data @(@{ name = 'ws-contoso'; location = 'eastus'; properties = @{ friendlyName = 'Contoso Workspace'; publicNetworkAccess = 'Enabled'; applicationGroupReferences = @('ag1') } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.desktopvirtualization-applicationgroups.json') -Data @(@{ name = 'ag-desktop'; properties = @{ applicationGroupType = 'Desktop'; hostPoolArmPath = $hpObj.id; friendlyName = 'Desktop' } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.desktopvirtualization-scalingplans.json') -Data @()
    Write-JsonUtf8 -Path (Join-Path $sub 'avd-session-hosts.json') -Data @(
      @{ HostPoolName = $HostPoolName; Name = "$HostPoolName/sh-0"; Status = 'Available'; AllowNewSession = $true; AgentVersion = '1.0.9999.0'; AssignedUser = ''; LastHeartBeat = '2026-12-27T11:55:00Z' }
    )
    Write-JsonUtf8 -Path (Join-Path $rest 'applications.json') -Data @{ status = 'ok'; items = @(@{ name = 'calc'; properties = @{ friendlyName = 'Calculator'; filePath = 'C:\Windows\System32\calc.exe'; showInPortal = $true } }) }

    # Compute, disks, extension settings (must be stripped), Image Template metadata vs payload
    $vmCustom = if ($IncludeSecret) { 'Password=SuperSecretPassword123!' } else { 'ignored-cloud-init' }
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.compute-virtualmachines.json') -Data @(
      @{ id = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.Compute/virtualMachines/sh-0'; name = 'sh-0'; location = 'eastus'; zones = @('1'); properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' }; extended = @{ instanceView = @{ powerState = @{ code = 'PowerState/stopped' } } }; securityProfile = @{ securityType = 'TrustedLaunch' }; licenseType = 'Windows_Client'; osProfile = @{ customData = $vmCustom } } },
      @{ id = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-avd/providers/Microsoft.Compute/virtualMachines/sh-1'; name = 'sh-1'; location = 'eastus'; zones = @('2'); properties = @{ hardwareProfile = @{ vmSize = 'Standard_D4s_v5' }; extended = @{ instanceView = @{ powerState = @{ code = 'PowerState/deallocated' } } } } }
    )
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.compute-disks.json') -Data @(@{ name = 'disk-orphan'; sku = @{ name = 'Premium_LRS' }; managedBy = ''; properties = @{ diskState = 'Unattached'; diskSizeGB = 128; diskIOPSReadWrite = 500; diskMBpsReadWrite = 100 } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.compute-virtualmachines-extensions.json') -Data @(@{ name = 'JsonADDomainExtension'; properties = @{ publisher = 'Microsoft.Compute'; type = 'JsonADDomainExtension'; provisioningState = 'Succeeded'; settings = @{ domain = 'EXCLUDED_EXT_SETTING_TOKEN_XYZ' } } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.virtualmachineimages-imagetemplates.json') -Data @(@{ name = 'imgtpl-avd'; location = 'eastus'; properties = @{ provisioningState = 'Succeeded'; lastRunStatus = @{ runState = 'Succeeded' }; customize = @(@{ type = 'PowerShell'; inline = @('EXCLUDED_CUSTOMIZE_PAYLOAD') }) } })

    # Storage, ANF, backup
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.storage-storageaccounts.json') -Data @(@{ name = 'stcontosoavd'; sku = @{ name = 'Premium_ZRS' }; properties = @{ minimumTlsVersion = 'TLS1_2'; allowSharedKeyAccess = $false; publicNetworkAccess = 'Disabled'; azureFilesIdentityBasedAuthentication = @{ directoryServiceOptions = 'AADKERB' } } })
    Write-JsonUtf8 -Path (Join-Path $rest 'file-services.json') -Data @{ status = 'ok'; items = @(@{ name = 'default'; properties = @{ protocolSettings = @{ smb = @{ versions = 'SMB3.1.1'; channelEncryption = 'AES-256-GCM'; kerberosTicketEncryption = 'AES-256' } } } }) }
    Write-JsonUtf8 -Path (Join-Path $rest 'file-shares.json') -Data @{ status = 'ok'; items = @(@{ name = 'profiles'; properties = @{ shareQuota = 500; accessTier = 'Premium'; enabledProtocols = 'SMB' } }) }
    Write-JsonUtf8 -Path (Join-Path $rest 'blob-containers.json') -Data @{ status = 'ok'; items = @(@{ name = 'artifacts'; properties = @{ publicAccess = 'None'; hasImmutabilityPolicy = $false } }) }
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.netapp-netappaccounts-capacitypools.json') -Data @(@{ name = 'anf-pool-1'; location = 'eastus'; properties = @{ serviceLevel = 'Premium'; size = 4398046511104 } })

    # Networking & Security
    $vnetAId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-hub'
    $vnetBId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-net/providers/Microsoft.Network/virtualNetworks/vnet-spoke'
    $vnetRemoteId = '/subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/rg-ext/providers/Microsoft.Network/virtualNetworks/vnet-remote'
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.network-virtualnetworks.json') -Data @(
      @{ id = $vnetAId; name = 'vnet-hub'; properties = @{ addressSpace = @{ addressPrefixes = @('10.0.0.0/16') }; enableDdosProtection = $true; subnets = @(@{ name = 'GatewaySubnet'; properties = @{ addressPrefix = '10.0.0.0/27' } }); virtualNetworkPeerings = @(@{ name = 'to-spoke'; properties = @{ remoteVirtualNetwork = @{ id = $vnetBId }; peeringState = 'Connected'; allowForwardedTraffic = $true; useRemoteGateways = $false } }, @{ name = 'to-ext'; properties = @{ remoteVirtualNetwork = @{ id = $vnetRemoteId }; peeringState = 'Connected' } }) } },
      @{ id = $vnetBId; name = 'vnet-spoke'; properties = @{ addressSpace = @{ addressPrefixes = @('10.1.0.0/16') }; subnets = @(@{ name = 'snet-avd'; properties = @{ addressPrefix = '10.1.1.0/24'; defaultOutboundAccess = $false } }); virtualNetworkPeerings = @() } }
    )
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.network-ddosprotectionplans.json') -Data @(@{ name = 'ddos-main'; location = 'eastus'; properties = @{ provisioningState = 'Succeeded' } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.network-natgateways.json') -Data @(@{ name = 'nat-avd'; sku = @{ name = 'Standard' }; properties = @{ publicIpAddresses = @(@{ id = 'pip1' }); subnets = @(@{ id = 'snet1' }) } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.network-publicipaddresses.json') -Data @(@{ name = 'pip-idle'; sku = @{ name = 'Standard' }; properties = @{ publicIPAllocationMethod = 'Static' } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.security-pricings.json') -Data @(@{ name = 'VirtualMachines'; properties = @{ pricingTier = 'Standard'; subPlan = 'P2' } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.authorization-policyassignments.json') -Data @(@{ name = 'pol-1'; properties = @{ displayName = 'Require TLS'; enforcementMode = 'Default'; parameters = @{ minTls = @{ value = '1.2' }; apiSecret = @{ value = 'SHOULD_OMIT_PARAM' } } } })

    # Monitoring, SIEM runtime, storage diag reads, budgets
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.operationalinsights-workspaces.json') -Data @(
      @{ name = 'law-uncapped'; properties = @{ sku = @{ name = 'PerGB2018' }; retentionInDays = 30; workspaceCapping = @{ dailyQuotaGb = -1 } } },
      @{ name = 'law-unknown'; properties = @{ sku = @{ name = 'PerGB2018' }; retentionInDays = 30 } }
    )
    Write-JsonUtf8 -Path (Join-Path $rest 'siem-runtime.json') -Data @{
      observedUtc                  = '2026-12-27T11:59:00Z'
      uncappedWorkspaces           = 1
      quotaQueryStatus             = 'ok'
      quotaSaturatedEvents         = 0
      billingAccountReadAccess     = $true
      billingAccountHeadroomStatus = 'ok'
      projectedMonthlyGb           = 2.1
      sentinelEnabled              = $false
      defenderPortalLinked         = $true
      sentinelDataLakeAttached     = $false
    }
    foreach ($d in 'diagnostic-settings', 'storage-diagnostic-settings', 'storage-blob-diagnostic-settings', 'storage-account-diagnostic-settings') {
      Write-JsonUtf8 -Path (Join-Path $rest "$d.json") -Data @{ status = 'ok'; items = @(@{ name = "diag-$d"; properties = @{ workspaceId = '/subscriptions/0/providers/law-uncapped' } }) }
    }
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.insights-actiongroups.json') -Data @(@{ name = 'ag-ops'; properties = @{ groupShortName = 'ops'; enabled = $true; webhookReceivers = @(@{ serviceUri = 'https://hooks.example.invalid/EXCLUDED_WEBHOOK' }) } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.logic-workflows.json') -Data @(@{ name = 'la-housekeep'; location = 'eastus'; properties = @{ state = 'Enabled'; definition = @{ triggers = @{ EXCLUDED_TRIGGER = 'yes' } } } })
    Write-JsonUtf8 -Path (Join-Path $rest 'budgets.json') -Data @{ status = 'ok'; items = @(@{ name = 'bud-monthly'; withActionGroup = $true; properties = @{ amount = 500; timeGrain = 'Monthly' } }) }

    # Additional control planes (<root>/<plane>/)
    Write-JsonUtf8 -Path (Join-Path $pkg 'entra/conditionalAccessPolicies.json') -Data @(@{ displayName = 'CA-AVD-MFA'; state = 'enabled' })
    Write-JsonUtf8 -Path (Join-Path $pkg 'intune/configurationPolicies.json') -Data @(@{ name = 'FSLogix-Settings'; status = 'assigned' })
    Write-JsonUtf8 -Path (Join-Path $pkg 'intune/configurationPolicySettings.json') -Data @(@{ id = 'EXCLUDED_INTUNE_SETTINGS_PAYLOAD' })
    Write-JsonUtf8 -Path (Join-Path $pkg 'm365/teamsVdiPolicies.json') -Data @(@{ displayName = 'Global'; status = 'enabled' })
    Write-JsonUtf8 -Path (Join-Path $pkg 'power-platform/workflows.json') -Data @(@{ name = 'flow-meta-1'; state = 'Started'; properties = @{ definition = @{ secret = 'EXCLUDED_FLOW_DEF_PAYLOAD' } } })

    return $pkg
  }
}

Describe 'Parameter canonicalization and helpers' {
  It 'canonicalizes and deduplicates -Format and -Sections with All overriding explicit values' {
    Resolve-AvdAsBuiltFormats -Format @('Docx', 'html', 'docx') | Should -Be @('Docx', 'Html')
    Resolve-AvdAsBuiltFormats -Format @('Html', 'All') | Should -Be @('Html', 'Markdown', 'Docx')
    { Resolve-AvdAsBuiltFormats -Format @() } | Should -Throw

    Resolve-AvdAsBuiltSections -Sections @('topology', 'avd', 'avd') | Should -Be @('avd', 'topology')
    Resolve-AvdAsBuiltSections -Sections @('avd', 'all') | Should -HaveCount 10
    { Resolve-AvdAsBuiltSections -Sections @() } | Should -Throw
  }

  It 'decodes customRdpProperty strings accurately' {
    $rdp = Expand-AvdRdpProperties -PropertyString 'enablerdsaadauth:i:1;redirectclipboard:i:0;customkey:s:val;'
    $rdp.Count | Should -Be 3
    ($rdp | Where-Object Key -eq 'enablerdsaadauth').Value | Should -Be '1'
    ($rdp | Where-Object Key -eq 'enablerdsaadauth').Description | Should -Match 'Entra ID SSO'
    ($rdp | Where-Object Key -eq 'redirectclipboard').Value | Should -Be '0'
  }

  It 'detects extended secret patterns without returning secret values' {
    (Get-AsBuiltSecretFinding -Text 'https://x.blob.core.windows.net/c/f?sig%3Dabcdef0123456789') | Should -Contain 'encoded signed URL'
    (Get-AsBuiltSecretFinding -Text 'DefaultEndpointsProtocol=https;AccountName=foo;') | Should -Contain 'storage conn string'
    (Get-AsBuiltSecretFinding -Text 'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9_abcdef') | Should -Contain 'bearer/basic header'
    (Get-AsBuiltSecretFinding -Text '-----BEGIN RSA PRIVATE KEY-----') | Should -Contain 'PEM private key'
    (Get-AsBuiltSecretFinding -Text 'connectionString=AccountName=a') | Should -Contain 'inline conn string'
  }
}

Describe 'End-to-end offline As-Built generation (PR 1)' {
  It 'renders all 12 blueprint sections across HTML, Markdown, and DOCX with allowlist & cost telemetry enforced' {
    $pkg = New-SyntheticPackage -BaseDir (Join-Path $TestDrive 'e2e')
    $out = Join-Path $TestDrive 'e2e-out'
    $svg = Join-Path $TestDrive 'clean.svg'
    [System.IO.File]::WriteAllText($svg, '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50"><title>Net</title><rect x="5" y="5" width="40" height="20" fill="#0b7a6e"/><text x="10" y="18" font-size="10" fill="#ffffff">Hub</text></svg>', (New-Object System.Text.UTF8Encoding($false)))

    $assess = Join-Path $TestDrive 'assess.json'
    Write-JsonUtf8 -Path $assess -Data @{ schema = 'avd-assessment/v1'; results = @(@{ check = 'asm-test'; outcome = 'warn'; pillar = 'cost' }) }
    $valPath = Join-Path $TestDrive 'validation-results.json'
    Write-JsonUtf8 -Path $valPath -Data @{ checks = @(@{ Name = 'DNS check'; Status = 'PASS'; Detail = 'ok' }) }
    $localDir = Join-Path $TestDrive 'local'
    Write-JsonUtf8 -Path (Join-Path $localDir 'local-facts.json') -Data @{
      identity = @{ computerName = 'sh-0' }
      mode     = 'Host'
      facts    = @{
        'c11.hostPool.sessionHosts.localAgentVersion'   = '1.0.9999.0'
        'c11.hostPool.sessionHosts.localFslogixEnabled' = $true
        'c11.hostPool.sessionHosts.localTeamsOptimized' = $true
        'c11.hostPool.sessionHosts.localPendingReboot'  = $false
      }
    }

    $res = & $script:entry `
      -PackagePath $pkg `
      -OutputPath $out `
      -Format All `
      -DetailLevel Detailed `
      -CompanyName "Contoso <script>alert('x')</script>" `
      -EnvironmentName 'Lab' `
      -Author 'QA' `
      -AssessmentPath $assess `
      -ValidationPath $valPath `
      -LocalPath $localDir `
      -DiagramSvgPath $svg `
      -Log `
      -Deterministic

    $res.Files | Should -Contain 'as-built.html'
    $res.Files | Should -Contain 'as-built.md'
    $res.Files | Should -Contain 'as-built.docx'
    $res.Files | Should -Contain 'as-built.log'

    $html = [System.IO.File]::ReadAllText((Join-Path $out 'as-built.html'), (New-Object System.Text.UTF8Encoding($false)))
    $md = [System.IO.File]::ReadAllText((Join-Path $out 'as-built.md'), (New-Object System.Text.UTF8Encoding($false)))
    $log = [System.IO.File]::ReadAllText((Join-Path $out 'as-built.log'), (New-Object System.Text.UTF8Encoding($false)))

    # Strict zero-JS CSP meta tag & XSS escaping
    $html | Should -Not -Match '<script'
    $html | Should -Match ([regex]::Escape("content=""default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'; form-action 'none'"""))
    $html | Should -Match '&lt;script&gt;alert\(&#39;x&#39;\)&lt;/script&gt;'
    $html | Should -Match 'PRIVATE / UNREDACTED'
    $html | Should -Match 'See, then act'
    $html | Should -Match 'Read-only community tool'
    $html | Should -Not -Match 'Deploy quietly'
    $html | Should -Not -Match 'Not for production'
    $md | Should -Match 'Read-only community tool'
    $md | Should -Not -Match 'Not for production'
    $html | Should -Match 'data:image/svg\+xml;base64,'
    $html | Should -Match 'Report Complete'

    # Verified telemetry, billing labels, peering qualification, metadata-vs-payload allowlist
    foreach ($text in @($html, $md)) {
      $text | Should -Match 'Stopped \(allocated\): compute charges generally continue'
      $text | Should -Match 'Deallocated: VM compute allocation released; associated charges may remain'
      $text | Should -Match 'Unattached disk: review retention and ownership'
      $text | Should -Match 'Unassociated: review utilization and applicable charges'
      $text | Should -Match 'Uncapped \(governance setting; not a spend ceiling\)'
      $text | Should -Match 'MissingReciprocal'
      $text | Should -Match 'RemoteNotCollected'
      $text | Should -Match 'storage-diagnostic-settings'
      $text | Should -Match 'imgtpl-avd'
      $text | Should -Match 'flow-meta-1'
      $text | Should -Match 'collector-side withheld'
      $text | Should -Match '1\.0\.9999\.0'
      # Prohibited payloads must NEVER appear
      $text | Should -Not -Match 'super-secret-reg-token'
      $text | Should -Not -Match 'EXCLUDED_EXT_SETTING_TOKEN_XYZ'
      $text | Should -Not -Match 'EXCLUDED_CUSTOMIZE_PAYLOAD'
      $text | Should -Not -Match 'EXCLUDED_WEBHOOK'
      $text | Should -Not -Match 'EXCLUDED_TRIGGER'
      $text | Should -Not -Match 'EXCLUDED_INTUNE_SETTINGS_PAYLOAD'
      $text | Should -Not -Match 'EXCLUDED_FLOW_DEF_PAYLOAD'
      $text | Should -Not -Match 'SHOULD_OMIT_PARAM'
    }
    $md | Should -Match '```mermaid'
    $md | Should -Match '%%\{init:'
    $log | Should -Match '\[START\]'
    $log | Should -Match '\[MODEL_OK\]'
    $log | Should -Match '\[PUBLISH_BEGIN\]'

    # Deterministic re-run produces identical bytes for MD, HTML, and DOCX
    $out2 = Join-Path $TestDrive 'e2e-out-2'
    $null = & $script:entry -PackagePath $pkg -OutputPath $out2 -Format All -DetailLevel Detailed -CompanyName "Contoso <script>alert('x')</script>" -EnvironmentName 'Lab' -Author 'QA' -AssessmentPath $assess -ValidationPath $valPath -LocalPath $localDir -DiagramSvgPath $svg -Deterministic
    [System.IO.File]::ReadAllText((Join-Path $out 'as-built.md')) | Should -Be ([System.IO.File]::ReadAllText((Join-Path $out2 'as-built.md')))
    [System.IO.File]::ReadAllText((Join-Path $out 'as-built.html')) | Should -Be ([System.IO.File]::ReadAllText((Join-Path $out2 'as-built.html')))
    [System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $out 'as-built.docx'))) |
      Should -Be ([System.BitConverter]::ToString([System.IO.File]::ReadAllBytes((Join-Path $out2 'as-built.docx'))))

    # Re-running with default <pkg>/as-built output excludes generated dir on subsequent run
    $null = & $script:entry -PackagePath $pkg -Format Markdown -Sections executive,avd
    Test-Path (Join-Path $pkg 'as-built/as-built.md') | Should -BeTrue
    $null = & $script:entry -PackagePath $pkg -Format Markdown -Sections avd
    $filteredMd = [System.IO.File]::ReadAllText((Join-Path $pkg 'as-built/as-built.md'))
    $filteredMd | Should -Match '## 2\. AVD Control Plane'
    $filteredMd | Should -Match '## 11\. Warnings, Scope & Provenance'
  }

  It 'reconciles truncated row counts (Total == Rendered + Truncated) and emits source pointer' {
    $pkgRoot = Join-Path $TestDrive 'trunc-pkg'
    $sub = Join-Path $pkgRoot 'sub-a'
    $res = Join-Path $sub 'rebuild/resources'
    $hps = @(1..15 | ForEach-Object { @{ name = ('hp-{0:D2}' -f $_); location = 'eastus'; properties = @{ hostPoolType = 'Pooled' } } })
    Write-JsonUtf8 -Path (Join-Path $res 'microsoft.desktopvirtualization-hostpools.json') -Data $hps

    $doc = New-AvdAsBuiltDocument -PackageRoot $pkgRoot -DetailLevel Standard -MaxRows 10 -Sections @('avd')
    $hpTbl = @($doc.sections[0].blocks | Where-Object { $_.title -eq 'Host Pools' })[0]
    $hpTbl.totalRows | Should -Be 15
    $hpTbl.renderedRows | Should -Be 10
    $hpTbl.truncatedRows | Should -Be 5
    ($hpTbl.renderedRows + $hpTbl.truncatedRows) | Should -Be $hpTbl.totalRows
    $hpTbl.truncationNote | Should -Match 'Showing 10 of 15 rows'
  }

  It 'handles single-wrapper-root ZIP and flat ZIP packages identically' {
    $pkg = New-SyntheticPackage -BaseDir (Join-Path $TestDrive 'zip-src')
    $wrapZip = Join-Path $TestDrive 'wrap.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($pkg, $wrapZip, [System.IO.Compression.CompressionLevel]::Optimal, $true)
    $flatZip = Join-Path $TestDrive 'flat.zip'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($pkg, $flatZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $null = & $script:entry -PackagePath $wrapZip -OutputPath (Join-Path $TestDrive 'out-wrap') -Format Markdown -Deterministic
    $null = & $script:entry -PackagePath $flatZip -OutputPath (Join-Path $TestDrive 'out-flat') -Format Markdown -Deterministic
    [System.IO.File]::ReadAllText((Join-Path $TestDrive 'out-wrap/as-built.md')) |
      Should -Be ([System.IO.File]::ReadAllText((Join-Path $TestDrive 'out-flat/as-built.md')))
  }

  It 'fails closed on injected secrets while preserving previously published outputs' {
    $cleanPkg = New-SyntheticPackage -BaseDir (Join-Path $TestDrive 'rb-clean')
    $out = Join-Path $TestDrive 'rb-out'
    $null = & $script:entry -PackagePath $cleanPkg -OutputPath $out -Format Markdown,Html -Deterministic
    $origMd = [System.IO.File]::ReadAllText((Join-Path $out 'as-built.md'))

    { & $script:entry -PackagePath $cleanPkg -OutputPath $out -Format Markdown,Html -CompanyName 'Password=VerySecretPass123!' } |
      Should -Throw '*secret scan*'
    [System.IO.File]::ReadAllText((Join-Path $out 'as-built.md')) | Should -Be $origMd
  }
}

Describe 'Security negative tests (ZIP, SVG, Markdown/Mermaid)' {
  It 'rejects Zip-Slip traversal, POSIX symlinks, ADS colon, reserved Windows names, duplicate entries, and streaming bomb caps' {
    function New-MaliciousZip {
      param([string]$ZipPath, [string]$EntryName, [int]$ExtAttr = 0, [int]$PayloadBytes = 10, [string]$SecondEntry = '')
      if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
      $fs = [System.IO.File]::Create($ZipPath)
      try {
        $z = New-Object System.IO.Compression.ZipArchive ($fs, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
          $e = $z.CreateEntry($EntryName)
          if ($ExtAttr -ne 0) { $e.ExternalAttributes = $ExtAttr }
          $s = $e.Open()
          $buf = New-Object byte[] $PayloadBytes
          $s.Write($buf, 0, $buf.Length)
          $s.Dispose()
          if ($SecondEntry) {
            $e2 = $z.CreateEntry($SecondEntry)
            $s2 = $e2.Open()
            $s2.Write($buf, 0, 1)
            $s2.Dispose()
          }
        } finally { $z.Dispose() }
      } finally { $fs.Dispose() }
    }

    $d = Join-Path $TestDrive 'ex'
    [void][System.IO.Directory]::CreateDirectory($d)

    $zSlip = Join-Path $TestDrive 'slip.zip'
    New-MaliciousZip -ZipPath $zSlip -EntryName '../evil.txt'
    { Expand-AvdAsBuiltArchive -ZipPath $zSlip -DestinationDir $d } | Should -Throw '*traversal*'

    $zSym = Join-Path $TestDrive 'sym.zip'
    New-MaliciousZip -ZipPath $zSym -EntryName 'link.txt' -ExtAttr (0xA1FF -shl 16)
    { Expand-AvdAsBuiltArchive -ZipPath $zSym -DestinationDir $d } | Should -Throw '*symlink*'

    $zAds = Join-Path $TestDrive 'ads.zip'
    New-MaliciousZip -ZipPath $zAds -EntryName 'file.txt:stream'
    { Expand-AvdAsBuiltArchive -ZipPath $zAds -DestinationDir $d } | Should -Throw '*colon*'

    $zRes = Join-Path $TestDrive 'res.zip'
    New-MaliciousZip -ZipPath $zRes -EntryName 'sub/NUL.json'
    { Expand-AvdAsBuiltArchive -ZipPath $zRes -DestinationDir $d } | Should -Throw '*reserved Windows device name*'

    $zDup = Join-Path $TestDrive 'dup.zip'
    New-MaliciousZip -ZipPath $zDup -EntryName 'a/File.json' -SecondEntry 'a/file.json'
    { Expand-AvdAsBuiltArchive -ZipPath $zDup -DestinationDir $d } | Should -Throw '*duplicate*'

    $zBomb = Join-Path $TestDrive 'bomb.zip'
    New-MaliciousZip -ZipPath $zBomb -EntryName 'big.bin' -PayloadBytes 2048
    { Expand-AvdAsBuiltArchive -ZipPath $zBomb -DestinationDir $d -MaxSingleEntryBytes 512 } | Should -Throw '*single-entry inflated byte limit*'
  }

  It 'enforces strict SVG allowlist (namespace, elements, attrs, PIs, url(), raw secret, depth)' {
    $cases = @(
      @{ Name = 'no-ns'; Content = '<svg viewBox="0 0 10 10"><rect width="5" height="5"/></svg>' }
      @{ Name = 'script'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>' }
      @{ Name = 'style'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><style>text{fill:red}</style></svg>' }
      @{ Name = 'pi'; Content = '<?xml-stylesheet type="text/xsl" href="x.xsl"?><svg xmlns="http://www.w3.org/2000/svg"/>' }
      @{ Name = 'foreign'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><foreignObject/></svg>' }
      @{ Name = 'use'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><use/></svg>' }
      @{ Name = 'image'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><image/></svg>' }
      @{ Name = 'onload'; Content = '<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>' }
      @{ Name = 'ext-url'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><rect fill="url(https://example.invalid/x)"/></svg>' }
      @{ Name = 'secret'; Content = '<svg xmlns="http://www.w3.org/2000/svg"><title>Password=SuperSecret123!</title></svg>' }
      @{ Name = 'deep'; Content = '<svg xmlns="http://www.w3.org/2000/svg">' + ('<g>' * 40) + ('</g>' * 40) + '</svg>' }
    )
    foreach ($c in $cases) {
      $sp = Join-Path $TestDrive "bad-$($c.Name).svg"
      [System.IO.File]::WriteAllText($sp, $c.Content, (New-Object System.Text.UTF8Encoding($false)))
      { Test-AvdAsBuiltSvg -Path $sp } | Should -Throw -Because $c.Name
    }
    $okSvg = Join-Path $TestDrive 'ok.svg'
    [System.IO.File]::WriteAllText($okSvg, '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><defs><clipPath id="c1"><rect x="0" y="0" width="50" height="50"/></clipPath></defs><rect x="0" y="0" width="50" height="50" fill="#0b7a6e" clip-path="url(#c1)"/></svg>', (New-Object System.Text.UTF8Encoding($false)))
    (Test-AvdAsBuiltSvg -Path $okSvg).DataUri | Should -Match '^data:image/svg\+xml;base64,'
  }

  It 'neutralizes dynamic non-table Markdown and Mermaid injection' {
    $pkg = New-SyntheticPackage -BaseDir (Join-Path $TestDrive 'inj') -HostPoolName "hp`n## Forged``%%{init:evil}%%"
    $doc = New-AvdAsBuiltDocument -PackageRoot $pkg -Sections @('avd', 'topology') -Deterministic
    $md = ConvertTo-AvdAsBuiltMarkdown -Document $doc
    $md | Should -Not -Match '(?m)^## Forged'
    $md | Should -Match '\| Document Version \| 1\.0 \|'
    $mermaidBlock = [regex]::Match($md, '```mermaid(.*?)```', [System.Text.RegularExpressions.RegexOptions]::Singleline).Groups[1].Value
    $mermaidBlock | Should -Not -Match 'init:evil'
  }

  It 'resolves Get-AvdcsDisclaimer when imported standalone in a fresh PowerShell session' {
    $modPath = Join-Path $script:root 'lib/AvdAsBuilt.psm1'
    $exe = (Get-Process -Id $PID).Path
    $out = & $exe -NoProfile -Command "Import-Module '$modPath' -Force; (Get-AvdcsDisclaimer).SummaryLong"
    $LASTEXITCODE | Should -Be 0
    ($out -join "`n").Trim() | Should -Be 'Read-only community tool. Use at your own risk. No warranty.'
  }
}
