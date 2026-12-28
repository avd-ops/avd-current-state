#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline unit & security tests for hardened Power Platform BAP/Dataverse auth in avd_current_state_collector.ps1.

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  $script:collectorPath = Join-Path $script:root 'avd_current_state_collector.ps1'
  $script:cloudEnvPath = Join-Path $script:root 'contracts/cloud-environments.json'
  $tokens = $null
  $errors = $null
  $script:collectorAst = [System.Management.Automation.Language.Parser]::ParseFile($script:collectorPath, [ref]$tokens, [ref]$errors)
  if (@($errors).Count -gt 0) {
    throw "Collector failed to parse: $($errors | Out-String)"
  }
  foreach ($fnName in @('Get-AvdRetryAfterValue', 'Get-AvdRetryDelay', 'Get-AvdHttpErrorInfo', 'Invoke-AvdHttpWithRetry', 'Test-AvdPowerPlatformEndpoint', 'Invoke-AvdPowerPlatformRestGet')) {
    $fnAst = $script:collectorAst.Find({
      param($n)
      $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
    }, $true)
    if ($null -eq $fnAst) { throw "Function $fnName not found in collector." }
    . ([scriptblock]::Create($fnAst.Extent.Text))
  }
}

Describe 'Power Platform BAP/Dataverse endpoint allowlist (SSRF & cross-cloud guard)' {
  It 'accepts allowlisted commercial BAP and Dataverse metadata endpoints' {
    $bap = Test-AvdPowerPlatformEndpoint -Uri 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' -Cloud 'commercial' -CloudEnvironmentsPath $script:cloudEnvPath
    $bap.Valid | Should -BeTrue
    $bap.Kind | Should -Be 'bap'
    $bap.ResourceUrl | Should -Be 'https://api.bap.microsoft.com'

    $dlp = Test-AvdPowerPlatformEndpoint -Uri 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/apiPolicies?api-version=2016-11-01' -Cloud 'commercial' -CloudEnvironmentsPath $script:cloudEnvPath
    $dlp.Valid | Should -BeTrue
    $dlp.Kind | Should -Be 'bap'

    $dv = Test-AvdPowerPlatformEndpoint -Uri 'https://contoso.api.crm.dynamics.com/api/data/v9.2/solutions' -Cloud 'commercial' -CloudEnvironmentsPath $script:cloudEnvPath
    $dv.Valid | Should -BeTrue
    $dv.Kind | Should -Be 'dataverse'
    $dv.ResourceUrl | Should -Be 'https://contoso.api.crm.dynamics.com'

    $dv4 = Test-AvdPowerPlatformEndpoint -Uri 'https://contoso.api.crm4.dynamics.com/api/data/v9.2/workflows' -Cloud 'commercial' -CloudEnvironmentsPath $script:cloudEnvPath
    $dv4.Valid | Should -BeTrue
    $dv4.Kind | Should -Be 'dataverse'
  }

  It 'accepts allowlisted usgov BAP and Dataverse metadata endpoints' {
    $bap = Test-AvdPowerPlatformEndpoint -Uri 'https://high.api.bap.microsoft.us/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' -Cloud 'usgov' -CloudEnvironmentsPath $script:cloudEnvPath
    $bap.Valid | Should -BeTrue
    $bap.ResourceUrl | Should -Be 'https://high.api.bap.microsoft.us'

    $dv = Test-AvdPowerPlatformEndpoint -Uri 'https://contoso.api.crm.microsoftdynamics.us/api/data/v9.2/solutions' -Cloud 'usgov' -CloudEnvironmentsPath $script:cloudEnvPath
    $dv.Valid | Should -BeTrue
    $dv.ResourceUrl | Should -Be 'https://contoso.api.crm.microsoftdynamics.us'
  }

  It 'blocks cross-cloud mismatch before token acquisition or HTTP request' {
    $script:tokenCalled = $false
    $script:httpCalled = $false
    Mock Get-AzAccessToken { $script:tokenCalled = $true; return [pscustomobject]@{ Token = (ConvertTo-SecureString 'fake-token' -AsPlainText -Force) } }
    Mock Invoke-RestMethod { $script:httpCalled = $true; return @{ value = @() } }

    $crossCloudCases = @(
      @{ Cloud = 'commercial'; Uri = 'https://high.api.bap.microsoft.us/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' }
      @{ Cloud = 'commercial'; Uri = 'https://contoso.api.crm.microsoftdynamics.us/api/data/v9.2/solutions' }
      @{ Cloud = 'usgov';      Uri = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' }
      @{ Cloud = 'usgov';      Uri = 'https://contoso.api.crm.dynamics.com/api/data/v9.2/solutions' }
    )
    foreach ($case in $crossCloudCases) {
      { Invoke-AvdPowerPlatformRestGet -Uri $case.Uri -Cloud $case.Cloud -CloudEnvironmentsPath $script:cloudEnvPath } | Should -Throw '*not allowlisted*' -Because "$($case.Cloud) -> $($case.Uri)"
    }
    $script:tokenCalled | Should -BeFalse
    $script:httpCalled | Should -BeFalse
  }

  It 'blocks non-HTTPS, userinfo, non-default ports, suffix spoofing, bare suffixes, and unpinned paths' {
    $badUris = @(
      @{ Uri = 'http://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01'; Pattern = '*https*' }
      @{ Uri = 'https://user:pass@api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01'; Pattern = '*userinfo*' }
      @{ Uri = 'https://api.bap.microsoft.com:8443/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01'; Pattern = '*port*' }
      @{ Uri = 'https://evil-crm.dynamics.com/api/data/v9.2/solutions'; Pattern = '*not allowlisted*' }
      @{ Uri = 'https://api.bap.microsoft.com.evil.example/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01'; Pattern = '*not allowlisted*' }
      @{ Uri = 'https://crm.dynamics.com/api/data/v9.2/solutions'; Pattern = '*not allowlisted*' }
      @{ Uri = 'https://contoso.api.crm.dynamics.com/api/data/v9.2/systemusers'; Pattern = '*unpinned*' }
      @{ Uri = 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/deleteEnvironment'; Pattern = '*unpinned*' }
      @{ Uri = "https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments`r`nX-Injected: 1"; Pattern = '*control*' }
    )
    foreach ($b in $badUris) {
      { Test-AvdPowerPlatformEndpoint -Uri $b.Uri -Cloud 'commercial' -CloudEnvironmentsPath $script:cloudEnvPath } | Should -Throw $b.Pattern -Because $b.Uri
    }
  }
}

Describe 'Power Platform auth hardening (redirects, SecureString, ZeroFreeBSTR, zero token leak)' {
  It 'handles Az 14+ SecureString tokens, passes -MaximumRedirection 0 without -Authentication Bearer, and blocks 302 redirects' {
    $canaryToken = 'canary-bearer-secret-value-0001'
    $script:seenMaxRedir = $null
    $script:seenAuthParam = $false
    $script:seenMethod = $null
    $script:calls = 0

    Mock Get-AzAccessToken {
      param($ResourceUrl)
      $ResourceUrl | Should -Be 'https://api.bap.microsoft.com'
      [pscustomobject]@{ Token = (ConvertTo-SecureString $canaryToken -AsPlainText -Force) }
    }
    Mock Invoke-RestMethod {
      param($Method, $Uri, $Headers, $MaximumRedirection, $Authentication)
      $script:calls++
      $script:seenMethod = $Method
      $script:seenMaxRedir = $MaximumRedirection
      $script:seenAuthParam = $PSBoundParameters.ContainsKey('Authentication')
      $Headers['Authorization'] | Should -Be "Bearer $canaryToken"
      throw [System.InvalidOperationException]::new("HTTP 302 redirect echoing $canaryToken")
    }

    $res = Invoke-AvdPowerPlatformRestGet `
      -Uri 'https://api.bap.microsoft.com/providers/Microsoft.BusinessAppPlatform/scopes/admin/environments?api-version=2023-06-01' `
      -Cloud 'commercial' `
      -CloudEnvironmentsPath $script:cloudEnvPath `
      -MaxRetries 3 `
      -SleepAction { param($s) throw "Should not retry redirect (sleep $s)" }

    $script:calls | Should -Be 1
    $script:seenMethod | Should -Be 'GET'
    $script:seenMaxRedir | Should -Be 0
    $script:seenAuthParam | Should -BeFalse
    $res.StatusCode | Should -Be 302
    $res.Content | Should -Match 'Redirect blocked'
    $res.Content | Should -Not -Match $canaryToken
  }

  It 'redacts any accidentally echoed bearer token in error responses' {
    $canaryToken = 'canary-echo-secret-value-0002'
    Mock Get-AzAccessToken {
      [pscustomobject]@{ Token = (ConvertTo-SecureString $canaryToken -AsPlainText -Force) }
    }
    Mock Invoke-RestMethod {
      throw [System.InvalidOperationException]::new("HTTP 403 denied token=$canaryToken")
    }

    $res = Invoke-AvdPowerPlatformRestGet `
      -Uri 'https://contoso.api.crm.dynamics.com/api/data/v9.2/solutions' `
      -Cloud 'commercial' `
      -CloudEnvironmentsPath $script:cloudEnvPath

    $res.StatusCode | Should -Be 403
    $res.Content | Should -Match '\[redacted\]'
    $res.Content | Should -Not -Match $canaryToken
  }

  It 'asserts AST calls Test-AvdPowerPlatformEndpoint before Get-AzAccessToken, uses -MaximumRedirection 0, omits -Authentication Bearer, and calls ZeroFreeBSTR in finally' {
    $fnAst = $script:collectorAst.Find({
      param($n)
      $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-AvdPowerPlatformRestGet'
    }, $true)
    $fnText = $fnAst.Extent.Text
    $validateIdx = $fnText.IndexOf('Test-AvdPowerPlatformEndpoint')
    $tokenIdx = $fnText.IndexOf('Get-AzAccessToken -ResourceUrl')
    $validateIdx | Should -BeGreaterThan -1
    $tokenIdx | Should -BeGreaterThan $validateIdx
    $fnText | Should -Match '-MaximumRedirection\s+0'
    $fnText | Should -Not -Match '-Authentication\s+Bearer'
    $fnText | Should -Match 'finally\s*\{[\s\S]*ZeroFreeBSTR'
  }
}
