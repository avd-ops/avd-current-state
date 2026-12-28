# avd_ops_reader.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

avd-ops-reader -- the optional read-only identity for unattended avd-current-state runs: set it up, check it, remove it (docs/reader-identity.md).

Optional. The collector, validator and facts script never need it: with no reader they use your own sign-in, as always. The reader is for runs with nobody signed in, such as a weekly collection from GitHub Actions in your private repo, and it reads with Reader instead of your own rights. - App-only, single tenant, no secret and no certificate. GitHub Actions signs in as it through a federated credential bound to one private repo and one environment, by GitHub's immutable subject (numeric owner and repo IDs), so a deleted or renamed repo's name can't be reused to get a token. - An app management policy blocks passwords and symmetric keys on the app, so not even an owner or an app administrator can add one later. No policy can block a certificate; -Mode Test fails on any. - Roles: Reader on the subscriptions or resource groups you name; opt-in Log Analytics Reader on one workspace, Cost Management Reader, and Storage Blob Data Contributor on one container for the run's output. No directory (Graph) permission; that is a separate decision. - One reader for the family: each private repo that runs reads gets its own federated credential on the same app (Entra allows 20). Writes never use it. Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author's employer or Microsoft. MODES ------------------------------------------------------------------ Initialize Creates or updates the reader. Run by a person: an Application Developer (or anyone, when users may register apps) for the app, plus Owner, User Access Administrator or a condition-limited Role Based Access Control Administrator on each scope. The policy step needs an Application Administrator; when you aren't one it prints the command for one. Never needs Global Administrator. Test Checks the reader (the default). Signed in as a person: everything. Signed in as the reader itself (in the workflow): only its role assignments, which is all it can read. Remove Deletes the reader's role assignments, the policy, the service principal and the app, and prints what it removed. Runs in Azure Cloud Shell (PowerShell, or Bash through pwsh) and in PowerShell 7 on Windows, macOS and Linux, with Az.Accounts. Uses ARM and Graph REST through Invoke-AzRestMethod, so the one Az sign-in covers both.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-Mode` | string | no | `'Test'` | Operation mode: Initialize, Test (default), or Remove. |
| `-Repo` | string[] | no | `@()` | Private repositories (owner/name) whose workflows may sign in as the reader. |
| `-Environment` | string | no | `'avd-reader'` | GitHub Environment name the workflow runs in (default: avd-reader). |
| `-RepoId` | string | no |  | GitHub numeric repository ID when a private repo cannot be queried without sign-in (single -Repo only). |
| `-OwnerId` | string | no |  | GitHub numeric owner ID paired with -RepoId (single -Repo only). |
| `-Subscription` | string[] | no | `@()` | Subscription names or IDs for Reader scope. With -ResourceGroup, the single subscription containing those groups. |
| `-ResourceGroup` | string[] | no | `@()` | Resource group names for Reader scope instead of the full subscription (requires exactly one -Subscription). |
| `-LogAnalyticsWorkspace` | string[] | no | `@()` | Optional Log Analytics workspace resource IDs for Log Analytics Reader. |
| `-Cost` | switch | no |  | Opt-in switch to grant Cost Management Reader on the target subscriptions. |
| `-DesktopVirtualizationReader` | switch | no |  | Opt-in switch to grant Desktop Virtualization Reader on the target subscriptions or resource groups. |
| `-EmitMcpConfig` | string | no |  | Optional path to write a read-only, zero-secret .mcp.json configuration for local operator MCP investigation. |
| `-IncludeAzCliMcp` | switch | no |  | When used with -EmitMcpConfig, also include Azure/azure-api-mcp (--readonly) alongside microsoft/mcp. |
| `-OutputContainer` | string | no |  | Optional blob container resource ID for run output (Storage Blob Data Contributor scoped to that container only). |
| `-AppName` | string | no | `'avd-ops-reader'` | Entra ID application display name (default: avd-ops-reader). |
| `-ClientId` | string | no | `$env:AVD_READER_CLIENT_ID` | Reader application client ID. Defaults to $env:AVD_READER_CLIENT_ID; used to look up the app deterministically. |

## Examples

```powershell
./avd_ops_reader.ps1 -Mode Initialize -Repo contoso/avd-runs -Subscription 'AVD Production'
```
```powershell
pwsh -NoLogo -Command './avd_ops_reader.ps1 -Mode Test'
```
