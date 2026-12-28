# avd_portal_publish.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Publishes a copy of the assessment portal into your own subscription (optional), or removes it.

You don't need this to run an assessment: the portal on GitHub Pages works for everyone. Publish a copy when you want it in your own subscription, for a fork, or pinned to a release (docs/assessment-portal-spec.md, phase 4; the same pattern as the landing zone's decision 0017). 1. Checks the subscription's allowed-locations policies against the host's region before it creates anything. 2. Creates the resource group (-ResourceGroupName, tagged purpose=avd-assessment-portal) holding one of: -Hosting StaticWebApp (default) Azure Static Web Apps, Free plan ($0), in one of centralus, eastus2, westus2, westeurope, eastasia. Uploaded with the Static Web Apps CLI (npx, pinned version). -Hosting Storage A storage account's static website in -Location (cents a month). No npm, no deployment token, no app consent; account keys are off and you upload with your own sign-in. Anyone with the URL can open it. 3. Uploads site/portal and site/assets with a portal-config.js naming the repo and the tag or commit every command clones and checks out (-RepoUrl, -Ref; default: this checkout's origin and commit). 4. Prints the portal's URL. -RequireSignIn (StaticWebApp only) locks every page to users you invite to the 'operator' role (up to 25 on the Free plan) and invites you. The Free plan's sign-in accepts any Microsoft account, so signing in alone is never enough. Single-tenant sign-in, IP restrictions and private endpoints need the Standard plan (about $9 a month): your choice in the Azure portal, never this script's. The Static Web Apps deployment token never leaves this process: it goes to the CLI in an environment variable, is cleared, and is reset after the upload so the token this shell saw is dead. -Remove deletes the resource group, and only one this script made (the purpose tag). The page holds no secrets and pasted output never leaves the browser. Writes to Azure: the resource group, the site or storage account, and (Storage) a Storage Blob Data Contributor assignment for you on that account. Runs in Azure Cloud Shell (PowerShell) at the repo root, with Az.Accounts, and Az.Storage for -Hosting Storage. Uses ARM REST through Invoke-AzRestMethod. Read-only community tool, provided as is without warranty (MIT License, see LICENSE); not affiliated with the author's employer or Microsoft.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-Location` | string | no |  | Target Azure region for the resource group and, with -Hosting Storage, the storage account. |
| `-Hosting` | string | no | `'StaticWebApp'` | Hosting target: StaticWebApp (default, Free plan) or Storage (static website). |
| `-StaticWebAppLocation` | string | no | `''` | Optional Static Web Apps region (centralus, eastus2, westus2, westeurope, or eastasia). |
| `-ResourceGroupName` | string | no | `'rg-avd-assessment-portal'` | Resource group name to create or remove (default: rg-avd-assessment-portal). |
| `-RequireSignIn` | switch | no |  | StaticWebApp only: restricts access to users invited to the operator role and invites the signed-in caller. |
| `-RepoUrl` | string | no |  | Git repository URL embedded in portal-config.js for generated commands. Defaults to this checkout's origin. |
| `-Ref` | string | no |  | Git tag or commit SHA embedded in portal-config.js for generated commands. Defaults to this checkout's commit. |
| `-Subscription` | string | no |  | Optional subscription name or ID. Defaults to the current Az context subscription. |
| `-OutZip` | string | no |  | Optional path to write a sanitized offline/self-host ZIP archive with default portal-config.js and matching SRI. |
| `-Remove` | switch | no |  | Removes the resource group created by this script (verified by the purpose=avd-assessment-portal tag). |

## Examples

```powershell
./avd_portal_publish.ps1 -Location eastus2
```
```powershell
./avd_portal_publish.ps1 -Location northcentralus -Hosting Storage
```
```powershell
./avd_portal_publish.ps1 -Location eastus2 -RequireSignIn -RepoUrl https://github.com/contoso/avd-current-state -Ref v1.2.0
```
```powershell
./avd_portal_publish.ps1 -Remove
```
