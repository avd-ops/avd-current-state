#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline tests for multi-page ARG $skipToken (>1,000 VMs), HTTP 429/503 retry/backoff, and bounded
# Summary/Light mode (Phase 3.1 of docs/documentation-readiness-plan.md).

BeforeAll {
  $script:root = Split-Path -Parent $PSScriptRoot
  $script:pwsh = (Get-Process -Id $PID).Path
  Import-Module (Join-Path $script:root 'lib/AvdRebuild.psm1') -Force
  Import-Module (Join-Path $script:root 'lib/AvdSummary.psm1') -Force
}

Describe 'Large-subscription pagination and throttle resilience (Phase 3.1)' {
  It 'pages >1,000 VMs via ARG $skipToken across multiple pages in Invoke-RebuildGraphQuery' {
    $seenTokens = [System.Collections.Generic.List[string]]::new()
    $pageOne = @(for ($i = 0; $i -lt 1000; $i++) {
      @{ name = "vm-$i"; resourceGroup = 'rg-contoso-avd'; vmSize = 'Standard_D4s_v5'; powerState = 'PowerState/running' }
    })
    $pageTwo = @(for ($i = 1000; $i -lt 1250; $i++) {
      @{ name = "vm-$i"; resourceGroup = 'rg-contoso-avd'; vmSize = 'Standard_D4s_v5'; powerState = 'PowerState/deallocated' }
    })

    $invoker = {
      param($body)
      $tok = if ($body.options.ContainsKey('$skipToken')) { "$($body.options['$skipToken'])" } else { '' }
      $seenTokens.Add($tok)
      if (-not $tok) {
        return @{
          StatusCode = 200
          Content    = (@{ totalRecords = 1250; count = 1000; '$skipToken' = 'next-page-token'; data = $pageOne } | ConvertTo-Json -Depth 6 -Compress)
        }
      }
      return @{
        StatusCode = 200
        Content    = (@{ totalRecords = 1250; count = 250; data = $pageTwo } | ConvertTo-Json -Depth 6 -Compress)
      }
    }

    $rows = @(Invoke-RebuildGraphQuery -Query 'resources | where type =~ "microsoft.compute/virtualmachines"' -SubscriptionId '00000000-0000-0000-0000-000000000001' -Invoker $invoker)
    $rows.Count | Should -Be 1250
    @($seenTokens) | Should -Be @('', 'next-page-token')
  }

  It 'keeps Summary mode output bounded with zero rebuild/ dump on a 1,250-VM multi-page estate' {
    $pageOne = @(for ($i = 0; $i -lt 1000; $i++) {
      @{ name = "vm-$i"; resourceGroup = 'rg-contoso-avd'; vmSize = 'Standard_D4s_v5'; powerState = 'PowerState/running' }
    })
    $pageTwo = @(for ($i = 1000; $i -lt 1250; $i++) {
      @{ name = "vm-$i"; resourceGroup = 'rg-contoso-avd'; vmSize = 'Standard_D4s_v5'; powerState = 'PowerState/deallocated' }
    })

    $graphInvoker = {
      param($body)
      $q = "$($body.query)"
      $tok = if ($body.options.ContainsKey('$skipToken')) { "$($body.options['$skipToken'])" } else { '' }
      if ($q -match 'summarize count') {
        $data = @(@{ type = 'microsoft.compute/virtualmachines'; count = 1250 })
        return @{ StatusCode = 200; Content = (@{ data = $data } | ConvertTo-Json -Depth 6 -Compress) }
      }
      if ($q -match 'microsoft\.compute/virtualmachines') {
        if (-not $tok) {
          return @{ StatusCode = 200; Content = (@{ '$skipToken' = 'vm-next'; data = $pageOne } | ConvertTo-Json -Depth 6 -Compress) }
        }
        return @{ StatusCode = 200; Content = (@{ data = $pageTwo } | ConvertTo-Json -Depth 6 -Compress) }
      }
      return @{ StatusCode = 200; Content = '{"data":[]}' }
    }
    $restInvoker = {
      param($path)
      return @{ StatusCode = 200; Content = '{"value":[]}' }
    }

    $subRes = Invoke-AvdSummarySubscription -SubscriptionId '00000000-0000-0000-0000-000000000001' -SubscriptionName 'sub-contoso-avd' `
      -GraphInvoker $graphInvoker -RestInvoker $restInvoker
    $inv = New-AvdSummaryInventory -SubscriptionSummaries @($subRes) -Stamp '2026-12-21-bulk'
    $inv.totals.virtualMachines | Should -Be 1250

    $outDir = Join-Path $TestDrive 'summary-bulk'
    $written = Write-AvdSummaryInventory -Inventory $inv -OutputPath $outDir
    (Get-Item -LiteralPath $written.JsonPath).Length | Should -BeLessThan 524288
    (Get-Item -LiteralPath $written.MdPath).Length | Should -BeLessThan 524288
    (Test-Path -LiteralPath (Join-Path $outDir 'rebuild')) | Should -BeFalse
  }

  It 'retries ARG HTTP 429 honoring Retry-After and capped exponential backoff, and throws when exhausted' {
    $delays = [System.Collections.Generic.List[int]]::new()
    $sleep = { param($sec) $delays.Add([int]$sec) }
    $state = @{ Calls = 0 }
    $invoker = {
      param($body)
      $state.Calls++
      if ($state.Calls -eq 1) {
        return @{ StatusCode = 429; Content = 'throttled'; Headers = @{ 'Retry-After' = '5' } }
      }
      if ($state.Calls -eq 2) {
        return @{ StatusCode = 429; Content = 'throttled-no-header' }
      }
      return @{ StatusCode = 200; Content = '{"data":[{"name":"pool-1"}]}' }
    }

    $rows = @(Invoke-RebuildGraphQuery -Query 'resources' -SubscriptionId '00000000-0000-0000-0000-000000000001' -Invoker $invoker -SleepAction $sleep)
    $rows.Count | Should -Be 1
    $state.Calls | Should -Be 3
    @($delays) | Should -Be @(5, 2)

    $always429 = { param($body) @{ StatusCode = 429; Content = 'still-throttled' } }
    $exhaustedDelays = [System.Collections.Generic.List[int]]::new()
    {
      Invoke-RebuildGraphQuery -Query 'resources' -SubscriptionId '00000000-0000-0000-0000-000000000001' `
        -Invoker $always429 -MaxRetries 2 -SleepAction { param($s) $exhaustedDelays.Add([int]$s) }
    } | Should -Throw '*HTTP 429*'
    @($exhaustedDelays) | Should -Be @(1, 2)
  }

  It 'retries ARM REST HTTP 429 and 503 across nextLink pages and fails cleanly when exhausted' {
    $delays = [System.Collections.Generic.List[int]]::new()
    $sleep = { param($sec) $delays.Add([int]$sec) }
    $state = @{ First = 0; Second = 0 }
    $invoker = {
      param($path)
      if ($path -notmatch 'page=2') {
        $state.First++
        if ($state.First -eq 1) {
          return @{ StatusCode = 429; Content = 'rate-limited'; Headers = @{ 'Retry-After' = '4' } }
        }
        return @{
          StatusCode = 200
          Content    = '{"value":[{"id":"a"}],"nextLink":"https://management.azure.com/subscriptions/00000000-0000-0000-0000-000000000001/resourcegroups?page=2"}'
        }
      }
      $state.Second++
      if ($state.Second -eq 1) {
        return @{ StatusCode = 503; Content = 'transient-unavailable' }
      }
      return @{ StatusCode = 200; Content = '{"value":[{"id":"b"}]}' }
    }

    $res = Invoke-RebuildRestRead -Path '/subscriptions/00000000-0000-0000-0000-000000000001/resourcegroups' -Invoker $invoker -SleepAction $sleep
    $res.Status | Should -Be 'ok'
    $res.Complete | Should -BeTrue
    @($res.Items).Count | Should -Be 2
    @($delays) | Should -Be @(4, 1)

    $always429 = { param($path) @{ StatusCode = 429; Content = 'busy' } }
    $exhausted = Invoke-RebuildRestRead -Path '/subscriptions/00000000-0000-0000-0000-000000000001/resourcegroups' `
      -Invoker $always429 -MaxRetries 2 -SleepAction { param($s) $null = $s }
    $exhausted.Status | Should -Be 'failed'
    $exhausted.Complete | Should -BeFalse
    $exhausted.Error | Should -Match 'HTTP 429'
  }

  It 'clamps Retry-After headers and falls back to capped exponential backoff in Get-RebuildRetryDelaySeconds' {
    Get-RebuildRetryDelaySeconds -Response @{ Headers = @{ 'Retry-After' = '120' } } -Attempt 0 -MaxDelaySeconds 30 | Should -Be 30
    Get-RebuildRetryDelaySeconds -Response @{ Headers = @{ 'retry-after' = '7' } } -Attempt 0 -MaxDelaySeconds 30 | Should -Be 7
    Get-RebuildRetryDelaySeconds -Response @{ StatusCode = 429 } -Attempt 0 -MaxDelaySeconds 30 | Should -Be 1
    Get-RebuildRetryDelaySeconds -Response @{ StatusCode = 429 } -Attempt 3 -MaxDelaySeconds 30 | Should -Be 8
    Get-RebuildRetryDelaySeconds -Response @{ StatusCode = 429 } -Attempt 6 -MaxDelaySeconds 30 | Should -Be 30
  }

  It 'runs -Light (-Mode Summary) end-to-end without writing a rebuild/ directory' {
    $out = Join-Path $TestDrive 'collector-light'
    $null = New-Item -ItemType Directory -Path $out -Force
    $saved = @{ PSModulePath = $env:PSModulePath; FAKEAZ_SUBSCRIPTIONS = $env:FAKEAZ_SUBSCRIPTIONS }
    try {
      $fakes = Join-Path $script:root 'tests/fakes'
      $env:PSModulePath = $fakes
      $env:FAKEAZ_SUBSCRIPTIONS = '1'
      $collector = Join-Path $script:root 'avd_current_state_collector.ps1'
      $command = "`$env:PSModulePath = '$fakes'; & '$collector' -Light -OutputPath '$out'; exit `$LASTEXITCODE"
      $log = & $script:pwsh -NoProfile -NonInteractive -Command $command 2>&1
      $code = $LASTEXITCODE
    } finally {
      $env:PSModulePath = $saved.PSModulePath
      $env:FAKEAZ_SUBSCRIPTIONS = $saved.FAKEAZ_SUBSCRIPTIONS
    }
    $text = ($log | Out-String)
    $code | Should -Be 0 -Because $text
    @(Get-ChildItem -Path $out -Recurse -Directory -Filter 'rebuild').Count | Should -Be 0
    @(Get-ChildItem -Path $out -Recurse -Filter '*.json').Count | Should -BeGreaterThan 0
  }
}

Describe 'Collector 5-path HTTP retry, Retry-After, and fast-fail helpers' {
  BeforeAll {
    $script:collectorPath = Join-Path $script:root 'avd_current_state_collector.ps1'
    $tokens = $null
    $errors = $null
    $script:collectorAst = [System.Management.Automation.Language.Parser]::ParseFile($script:collectorPath, [ref]$tokens, [ref]$errors)
    if (@($errors).Count -gt 0) {
      throw "Collector failed to parse: $($errors | Out-String)"
    }
    foreach ($fnName in @('Get-AvdRetryAfterValue', 'Get-AvdRetryDelay', 'Get-AvdHttpErrorInfo', 'Invoke-AvdHttpWithRetry')) {
      $fnAst = $script:collectorAst.Find({
        param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fnName
      }, $true)
      if ($null -eq $fnAst) { throw "Function $fnName not found in collector." }
      . ([scriptblock]::Create($fnAst.Extent.Text))
    }
  }

  It 'parses integer Retry-After seconds and clamps to MaxDelaySeconds' {
    Get-AvdRetryDelay -Response @{ Headers = @{ 'Retry-After' = '7' } } -Attempt 0 -MaxDelaySeconds 30 | Should -Be 7
    Get-AvdRetryDelay -Response @{ Headers = @{ 'retry-after' = '120' } } -Attempt 0 -MaxDelaySeconds 15 | Should -Be 15
    Get-AvdRetryDelay -Response @{ Headers = @{ 'Retry-After' = @('4', '9') } } -Attempt 0 -MaxDelaySeconds 30 | Should -Be 4
  }

  It 'parses HTTP-date Retry-After headers and falls back to exponential backoff for past dates' {
    $futureDate = [datetimeoffset]::UtcNow.AddSeconds(12).ToString('R')
    $delayFuture = Get-AvdRetryDelay -Response @{ Headers = @{ 'Retry-After' = $futureDate } } -Attempt 0 -MaxDelaySeconds 30
    $delayFuture | Should -BeGreaterOrEqual 1
    $delayFuture | Should -BeLessOrEqual 13

    $futureCapped = [datetimeoffset]::UtcNow.AddSeconds(90).ToString('R')
    Get-AvdRetryDelay -Response @{ Headers = @{ 'Retry-After' = $futureCapped } } -Attempt 0 -MaxDelaySeconds 10 | Should -Be 10

    $pastDate = [datetimeoffset]::UtcNow.AddSeconds(-30).ToString('R')
    Get-AvdRetryDelay -Response @{ Headers = @{ 'Retry-After' = $pastDate } } -Attempt 2 -MaxDelaySeconds 30 | Should -Be 4
  }

  It 'caps exponential backoff and recovers on HTTP 429 and 503' {
    $delays = [System.Collections.Generic.List[int]]::new()
    $state = @{ Calls = 0 }
    $resp = Invoke-AvdHttpWithRetry -MaxRetries 4 -BaseDelaySeconds 1 -MaxRetryDelaySeconds 5 `
      -SleepAction { param($s) $delays.Add([int]$s) } `
      -Operation {
        $state.Calls++
        if ($state.Calls -eq 1) { return @{ StatusCode = 429; Content = 'busy'; Headers = @{} } }
        if ($state.Calls -eq 2) { return @{ StatusCode = 503; Content = 'unavailable'; Headers = @{} } }
        if ($state.Calls -eq 3) { return @{ StatusCode = 429; Content = 'busy'; Headers = @{} } }
        if ($state.Calls -eq 4) { return @{ StatusCode = 503; Content = 'unavailable'; Headers = @{} } }
        return @{ StatusCode = 200; Content = '{"ok":true}'; Headers = @{} }
      }
    $resp.StatusCode | Should -Be 200
    $state.Calls | Should -Be 5
    @($delays) | Should -Be @(1, 2, 4, 5)
  }

  It 'fast-fails without sleeping or retrying on non-retryable HTTP 401, 403, and 404' {
    foreach ($code in @(401, 403, 404)) {
      $script:attemptCount = 0
      $script:sleepCount = 0
      $resp = Invoke-AvdHttpWithRetry -MaxRetries 3 -MaxRetryDelaySeconds 5 `
        -SleepAction { param($s) $null = $s; $script:sleepCount++ } `
        -Operation {
          $script:attemptCount++
          return @{ StatusCode = $code; Content = "HTTP $code"; Headers = @{ 'Retry-After' = '5' } }
        }
      $resp.StatusCode | Should -Be $code
      $script:attemptCount | Should -Be 1 -Because "HTTP $code must fast-fail"
      $script:sleepCount | Should -Be 0 -Because "HTTP $code must not sleep"
    }
  }

  It 'routes all 5 collector HTTP paths (ARG, ARM REST, KQL, Cost Management, planeRestInvoker) through Invoke-AvdHttpWithRetry' {
    $collectorText = Get-Content -LiteralPath $script:collectorPath -Raw
    $collectorText | Should -Match '\$graph\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry[\s\S]*?Microsoft\.ResourceGraph/resources'
    $collectorText | Should -Match '\$rest\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry[\s\S]*?Invoke-AzRestMethod -Method GET -Path \$reqPath'
    $collectorText | Should -Match '\$restDirect\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry -MaxRetries 3'
    $collectorText | Should -Match '\$kqlInvoker\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry -MaxRetries 3[\s\S]*?/v1/workspaces/\$custId/query'
    $collectorText | Should -Match '\$billingPost\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry -MaxRetries 3[\s\S]*?Microsoft\.CostManagement/query'
    $collectorText | Should -Match '\$planeRestInvoker\s*=\s*\{[\s\S]*?Invoke-AvdHttpWithRetry[\s\S]*?Invoke-MgGraphRequest'
    $collectorText | Should -Match '\$powerPlatformRestInvoker\s*=\s*\{[\s\S]*?Invoke-AvdPowerPlatformRestGet'
  }
}
