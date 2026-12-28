#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Unit tests for expanded Find-Leak patterns in avd_current_state_facts.ps1 (aligned with avd-ops scan_issue_leaks.py).

BeforeAll {
  $script:root = Split-Path $PSScriptRoot -Parent
  $script:factsPath = Join-Path $script:root 'avd_current_state_facts.ps1'

  $tokens = $null
  $errors = $null
  $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:factsPath, [ref]$tokens, [ref]$errors)
  $fnAst = $ast.Find({
    param($n)
    $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Find-Leak'
  }, $true)
  if ($null -eq $fnAst) { throw 'Could not locate Find-Leak in avd_current_state_facts.ps1' }
  . ([scriptblock]::Create($fnAst.Extent.Text))
}

Describe 'avd_current_state_facts.ps1 Find-Leak secret and identifier coverage' {
  It 'flags real IPv6 addresses while allowing loopback and RFC 3849 documentation prefixes' {
    $hits = @(Find-Leak -Node @{ addr = '2603:1030:20e:3::23c' })
    $hits | Should -Contain 'ipv6-address at $.addr'

    $ula = @(Find-Leak -Node @{ addr = 'fd00:1234:5678::1' })
    $ula | Should -Contain 'ipv6-address at $.addr'

    @(Find-Leak -Node @{ a = '::1'; b = '::'; c = '2001:db8::1'; t = '12:34:56' }) | Should -BeNullOrEmpty
  }

  It 'flags Windows and POSIX local workstation paths while allowing safe placeholders' {
    @(Find-Leak -Node @{ p = 'C:\Users\jdoe\Documents\report.json' }) | Should -Contain 'local-user-path at $.p'
    @(Find-Leak -Node @{ p = '/Users/jdoe/work/output.json' }) | Should -Contain 'local-user-path at $.p'
    @(Find-Leak -Node @{ p = '/home/jsmith/avd/report.md' }) | Should -Contain 'local-user-path at $.p'

    @(Find-Leak -Node @{ p = 'C:\Users\runner\work'; q = '/home/ubuntu/repo'; r = 'C:\Users\<user>\dir' }) | Should -BeNullOrEmpty
  }

  It 'flags JWT tokens without echoing the token value' {
    $fakeJwt = 'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature123456'
    $hits = @(Find-Leak -Node @{ tok = $fakeJwt })
    $hits | Should -Contain 'jwt-token at $.tok'
    ($hits -join ' ') | Should -Not -Match 'eyJhbGci'
  }

  It 'flags SAS sig=, SharedAccessSignature, AccountKey=, and storage connection strings' {
    $sasUrl = 'https://contoso.blob.core.windows.net/c/f?sv=2023-11-03&sig=AbCdEfGhIjKlMnOpQrStUv'
    @(Find-Leak -Node @{ u = $sasUrl }) | Should -Contain 'sas-signature at $.u'

    $sasHdr = 'SharedAccessSignature=sr=https%3A%2F%2Fexample&sig=1234567890abcdef'
    @(Find-Leak -Node @{ h = $sasHdr }) | Should -Contain 'shared-access-signature at $.h'

    $acctKey = 'AccountKey=AbCdEfGhIjKlMnOpQrStUvWxYz0123456789+/=='
    @(Find-Leak -Node @{ k = $acctKey }) | Should -Contain 'azure-key at $.k'

    $connStr = 'DefaultEndpointsProtocol=https;AccountName=mystorageacct;AccountKey=AbCdEfGhIjKlMnOpQrStUvWxYz==;EndpointSuffix=core.windows.net'
    $connHits = @(Find-Leak -Node @{ cs = $connStr })
    $connHits | Should -Contain 'storage-connection-string at $.cs'
    $connHits | Should -Contain 'azure-key at $.cs'

    @(Find-Leak -Node @{ safe = 'AccountKey=<account-key>' }) | Should -BeNullOrEmpty
  }

  It 'flags PEM private key headers, client_secret assignments, and Bearer tokens' {
    $pem = '-----BEGIN RSA PRIVATE KEY-----'
    @(Find-Leak -Node @{ pem = $pem }) | Should -Contain 'pem-private-key at $.pem'

    $cs = 'client_secret = "s3cr3tValueThatLooksReal99"'
    @(Find-Leak -Node @{ cs = $cs }) | Should -Contain 'assigned-secret at $.cs'

    $bearer = 'Bearer AbCdEfGhIjKlMnOpQrStUvWxYz0123456789'
    @(Find-Leak -Node @{ auth = $bearer }) | Should -Contain 'bearer-token at $.auth'

    @(Find-Leak -Node @{ ok1 = 'client_secret = "<secret>"'; ok2 = 'Bearer <token>' }) | Should -BeNullOrEmpty
  }

  It 'flags non-placeholder .onmicrosoft.com / .onmicrosoft.us domains and email/UPN formats' {
    @(Find-Leak -Node @{ d = 'acmeprod.onmicrosoft.com' }) | Should -Contain 'onmicrosoft-domain at $.d'
    @(Find-Leak -Node @{ d = 'agencymission.onmicrosoft.us' }) | Should -Contain 'onmicrosoft-domain at $.d'
    @(Find-Leak -Node @{ e = 'alice@acmeprod.onmicrosoft.com' }) | Should -Contain 'email at $.e'
    @(Find-Leak -Node @{ e = 'operator@contoso.com' }) | Should -Contain 'email at $.e'

    @(Find-Leak -Node @{ safe = 'contoso.onmicrosoft.com' }) | Should -BeNullOrEmpty
  }

  It 'preserves existing GUID, UNC path, and non-documentation IPv4 detection (exempting version paths)' {
    @(Find-Leak -Node @{ id = '3f2504e0-4f89-41d3-9a0c-0305e82c3301' }) | Should -Contain 'guid at $.id'
    @(Find-Leak -Node @{ unc = '\\filesrv01\profiles' }) | Should -Contain 'unc-path at $.unc'
    @(Find-Leak -Node @{ ip = '10.20.30.40' }) | Should -Contain 'ip-address at $.ip'
    @(Find-Leak -Node @{ agentVersion = '10.20.30.40' }) | Should -BeNullOrEmpty
  }
}
