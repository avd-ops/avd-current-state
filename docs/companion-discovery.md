# Operator-Run Companion Discovery

> Personal project, not for production, as is, not affiliated with the author's employer, Liquidware, ServiceNow or Microsoft.

`avd-current-state` collects Azure, Entra ID, Intune, Microsoft 365, and Power Platform posture strictly through read-only APIs (`Reader`-level Azure permissions and optional read-only Microsoft Graph scopes). Several parts of a brownfield virtual desktop estate sit outside those control-plane APIs — most commonly on-premises Active Directory Domain Services (AD DS), DNS zones, Group Policy Objects (GPOs), and the internal control planes of non-Azure VDI brokers.

This page points operators to built-in platform tools and external references they can run **locally and independently** under each tool's own license.

## Scope Boundary

| Layer | Collected by `avd-current-state`? | Notes |
|---|---|---|
| Azure control plane (AVD, VMs, VNets, storage, Key Vault, Log Analytics, Advisor) | Yes (`Reader` + Resource Graph) | Read-only, MIT-licensed; see [`rebuild/scope.json`](../rebuild/scope.json) |
| Entra ID, Intune, Microsoft 365, Power Platform | Optional (read-only Graph / APIs) | Degrades cleanly when unconsented |
| Azure-side third-party VDI overlays | Classification only | [`signatures/vendors.json`](../signatures/vendors.json) reads public ARM resource types, Marketplace plans, extension publisher/type, and vendor-global tag key prefixes — zero vendor API calls |
| On-premises AD DS, DNS, GPO, DHCP | No | Run native Windows tools inside the domain network |
| Third-party VDI broker internals | No | Use each vendor's own read-only export tooling |

## On-Premises AD DS, DNS, and Group Policy (Built-In Windows Tools)

For `adds` and `hybrid-entra` estates, collect directory and DNS evidence inside the domain boundary using built-in Windows Server / RSAT tools (no third-party scripts required):

- **Group Policy reports:** Use `Get-GPOReport` to export XML/HTML policy baselines locally — [Get-GPOReport (Microsoft Learn)](https://learn.microsoft.com/powershell/module/grouppolicy/get-gporeport?view=windowsserver2025-ps) and [Applying Group Policy troubleshooting guidance](https://learn.microsoft.com/troubleshoot/windows-server/group-policy/applying-group-policy-troubleshooting-guidance#common-issues-and-solutions).
- **DNS resolution from inside the VNet/domain:** Use `Resolve-DnsName` from a domain-joined host to verify SRV records, private endpoints, and Azure Files FQDNs (an Azure `Reader` token cannot confirm in-VNet DNS resolution) — [Resolve-DnsName (Microsoft Learn)](https://learn.microsoft.com/powershell/module/dnsclient/resolve-dnsname?view=windowsserver2025-ps).
- **AD DS health and replication:** Use `dcdiag /v` and `repadmin /replsummary` when validating domain controller health before cutovers or brownfield migrations — [AD DS Troubleshooting](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/ad-ds-troubleshooting) and [Active Directory replication troubleshooting guidance](https://learn.microsoft.com/troubleshoot/windows-server/active-directory/troubleshoot-adreplication-guidance#troubleshooting-checklist).

## Community Documentation and Posture Scripts (License Boundary)

External open-source and community documentation scripts can complement `avd-current-state` when you need deep on-premises AD, GPO, Citrix, or Omnissa documentation. Treat them strictly as **external operator-run references**:

- **Zero code reuse in MIT repositories:** Scripts licensed under copyleft terms (such as **GPL-2.0**, for example multi-cloud posture scanners like [ScoutSuite](https://github.com/nccgroup/ScoutSuite) noted in [`drift-spec.md`](drift-spec.md)) or repositories with **no explicit license** are reference-only. Never copy, paste, or adapt code from GPL-2.0 or unlicensed scripts into this MIT repository.
- **Run separately on operator-owned hosts:** Review each external script's source, required permissions, and license before running it in your environment.

## Non-Azure and Overlay VDI Brokers

`avd-current-state` treats third-party VDI and endpoint tools strictly as neutral interoperability targets. Observable Azure-side footprints are classified read-only by [`signatures/vendors.json`](../signatures/vendors.json) (Citrix DaaS, Nerdio Manager, Omnissa Horizon, Parallels RAS, Microsoft Linux Broker, Login Enterprise, and Liquidware ProfileUnity / Stratusphere / CommandCTRL) with zero vendor API calls and zero proprietary binaries bundled.

When deeper broker-internal configuration is required (delivery groups, machine catalogs, image recipes, or policy assignments inside a vendor control plane), use that vendor's own documented, read-only export tooling under your vendor support agreement and keep the exported output outside this repository.

## Handling Companion Exports Safely

- Store raw companion exports in a **local, private** folder or private repository — never commit them to a public repo, issue, or pull request.
- Before sharing any derived summary or architecture note, remove tenant IDs, subscription IDs, domains, internal IP addresses, usernames, and hostnames.
- Do not copy `JsonADDomainExtension` settings or credential fields into shared evidence packages.
