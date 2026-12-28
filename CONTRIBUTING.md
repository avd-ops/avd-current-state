# Contributing

Contributions and forks are welcome and encouraged. This repository is a read-only community tool for inspecting Azure Virtual Desktop (AVD) and Windows 365 estates.

## Read-only guarantee

Every script here reads configuration and never changes an Azure or Microsoft Entra estate. Do not add `New-*`, `Set-*`, `Update-*`, `Add-*`, `Remove-*`, `Restart-*`, `Start-*`, or `Stop-*` calls targeting live cloud resources, and never request write scopes (`.ReadWrite.*`, `.Write.*`, `.Manage.*`, or `Directory.AccessAsUser.All`).

## Before you open a pull request

1. **Work on a branch.** Open a pull request against `main`; do not push directly to `main`. The maintainer reviews and merges pull requests.
2. **Keep it public-safe.** Never commit secrets, API keys, tokens, tenant/subscription/object/client IDs, domains, IP addresses, emails, or employer, customer, or private-project names. Use placeholders (`contoso.com`, `<tenant-id>`, `10.x`).
3. **Keep changes small and focused.** Match the surrounding style and use American English.
4. **Update notices and versions cleanly.**
   - Static notice blocks are synced from `site/assets/disclaimer.json` (`profiles.readonly`) via `node scripts/sync-disclaimer.mjs`. Never edit vendored files locked by `*.lock.json` or `PINS.json`.
   - Toolkit version lives in the root `VERSION` file.
5. **Run the checks locally:**

```powershell
# PowerShell tests and analyzer
pwsh -NoProfile -Command "Invoke-Pester -Path ./tests -CI"
foreach ($p in './avd_current_state_facts.ps1', './avd_current_state_drift.ps1', './avd_ops_reader.ps1', './avd_portal_publish.ps1', './Export-AvdAsBuiltReport.ps1', './Export-AvdDiagram.ps1', './lib') {
  pwsh -NoProfile -Command "Invoke-ScriptAnalyzer -Path '$p' -Settings ./PSScriptAnalyzerSettings.psd1 -EnableExit"
}

# Portal engine and page tests
node --test "tests/portal/*.test.mjs"
```

6. **Document lessons learned.** Link a knowledge-base entry (`KB: <link>`) in the PR body, or include `No KB entry: <reason>`.

## Security vulnerabilities

Please do not open a public issue for security issues. Follow [SECURITY.md](SECURITY.md) instead.

## License

By contributing, you agree that your contributions are licensed under the repository's [MIT License](LICENSE).
