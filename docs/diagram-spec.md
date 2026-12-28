# Spec: Offline AVD Estate Architecture Diagrams

Status: **Phase 2 implemented** (`feat/phase2-architecture-diagrams`). Offline multi-format diagram engine (`Export-AvdDiagram.ps1`, `lib/AvdDiagram.psm1`, `lib/AvdPseudonym.psm1`) and Word DrawingML `asvg:svgBlip` integration (`lib/AvdDocx.psm1`, `Export-AvdAsBuiltReport.ps1`). Zero live Azure calls, zero spend.

This is an **offline step** in `avd-current-state` that draws multi-view architecture diagrams of what is deployed from the rows the collector already saved. It writes **static SVG** (zero JavaScript), **editable Draw.io XML** (`.drawio`), **plain Mermaid** (`.mmd`), and a **7-state coverage report** (`diagram-report.json`). Standalone `Export-AvdDiagram.ps1` defaults to `-Mode Redacted` (safe-by-default for sharing); `Export-AvdAsBuiltReport.ps1` auto-generates private unredacted diagrams by default unless `-NoDiagram` is passed. The collector, the validator, and the facts snapshot (contract C11) never depend on the diagram engine. [Azure Resource Inventory](https://github.com/microsoft/ARI) (ARI, MIT) is prior art and a parity checklist only. It is never the inventory or the diagram engine (avd-second-brain v1 review, decision D18).

## 1. How we got here

### 1.1 The bake-off

On 2026-10-20 we ran four approaches offline on one fake estate. The estate had a hub VNet with a `GatewaySubnet`, a spoke with two session hosts, a private endpoint subnet, a hub-to-spoke peering, and broken peerings held by the hub and by the spoke. It also had a host pool with an app group and a workspace, and a subscription under two management groups. All names were pseudonyms and all prefixes were 10.x.

| | ARI diagram + post-processor | Our Mermaid writer | Graphviz through PSGraph | Diagrammer.Core |
|---|---|---|---|---|
| Ran offline | Yes, about 5 s | Yes, 0.7 s | Yes, 1.2 s | Exporter hung on Linux (bundled Windows `dot.exe`) |
| Breadth | All of ARI's diagram | VNets, subnets, peerings, hub, broken peerings, org tree, resource group counts | Same as ours | Not reached |
| Broken peering held by a spoke | Missed | Drawn | Drawn | |
| Private endpoint subnet | Read as "1 Network Interface" | "1 private endpoint" | Not written | |
| AVD overlay | A post-process of about 20 lines | Native | Native | |
| Two runs identical | Only after sorting and renumbering | Yes, by construction | SVG yes, DOT text no (hashtable order) | |
| Footprint | PowerShell 7; 98 MB of modules from the Gallery, or 7 pinned scripts (6,170 lines) | None; PowerShell 5.1-compatible | Graphviz binary and PSGraph (last commit 2019) | 91 MB with Windows binaries |

AzViz (reads the live Network Watcher topology API), Microsoft's azure-resource-visualizer skill (a model decides the edges), Network Watcher topology (portal only), AzureResourceMap (live .NET) and D2 (needs a binary) were dropped without a trial.

### 1.2 The decision

ARI won on breadth, but the owner chose **Mermaid with icons** and **our own inventory**: "mermaid + icons", and "we need our own inventory or a different one if there's a better one". The reasons are in the table. Our writer had no dependency, stayed PowerShell 5.1-compatible and produced stable output for free. It was AVD-native and right where ARI was wrong. Its gap was breadth, and the collector's Resource Graph rows (draft PR #15, `docs/rebuild-fidelity-spec.md`) close that gap without taking on ARI.

### 1.3 What we keep from ARI: the parity checklist

The diagram must show everything ARI's diagram shows (read from `Modules/Public/PublicFunctions/Diagram/` at `4cc602c`), plus what ARI gets wrong:

- Management group tree with subscriptions; per subscription, resource groups with a count of each resource type.
- VNets with address space (redacted, section 4), DDoS protection and whether custom DNS is set.
- **Hub coloring: ARI's rule is a VNet with a subnet named `GatewaySubnet`.** We use the same rule and also call a VNet with an `AzureFirewallSubnet` a hub.
- Peerings with state, gateway transit, forwarded traffic and VNet access. A peering to a VNet not in the rows is a **broken peering**, whichever side holds it. ARI misses the ones a spoke holds.
- Inside each subnet: VMs (size, OS, image), scale sets, load balancers, gateways, firewalls, private endpoints (as private endpoints, not NICs), application gateways, Bastion and AKS, found through NICs. Also delegations, and the NSG and route table on the subnet.
- On-premises side: local network gateways, VPN connections, ExpressRoute circuits with peering location, Virtual WAN hubs and VPN sites.
- **AVD, which ARI lacks:** session hosts shown as their host pool on their subnet, app groups and workspaces linked to it, and scaling plans.
- **Stable output, which ARI lacks:** the same rows give the same bytes.

ARI's Advisor cost page is not carried over, because it isn't topology.

## 2. Where it lives and how it is invoked

- Standalone CLI entry point `Export-AvdDiagram.ps1` backed by `lib/AvdDiagram.psm1` and shared `lib/AvdPseudonym.psm1` (imported `-Global` by `avd_current_state_facts.ps1` so C11 pseudonyms match byte-for-byte).
- Integrated by default into `Export-AvdAsBuiltReport.ps1` when `topology` is in `-Sections` (opt out with `-NoDiagram`, or override with `-DiagramSvgPath` and optional `-DiagramPngPath`).
- **Windows PowerShell 5.1 and PowerShell 7+.** Pure PowerShell + built-in .NET XML, cryptography, and `DeflateStream` only; zero external PowerShell modules, zero native binaries, zero JavaScript.
- **Offline only.** Reads a collector directory or `.zip` package (reusing `Expand-AvdAsBuiltArchive` safe extraction) and an optional estate key; makes zero Azure or network calls.
- **`-Mode Redacted` (default) vs `-Mode Unredacted`:** Standalone `Export-AvdDiagram.ps1` defaults to `-Mode Redacted` (using `-KeyPath` to match C11 `facts.json` or an ephemeral 32-byte CSPRNG key in memory when `-KeyPath` is omitted; pairing `-KeyPath`/`-NewKey` with `-Mode Unredacted` fails closed).
- Nothing reads `avd-second-brain` or `avd-swarm`. The landing zone and current-state pair stays self-contained.

## 3. What it reads

The full Resource Graph objects the collector saves under `rebuild/resources/` (draft PR #15), and nothing else. The diagram and the collector's datasets therefore come from one read and never disagree.

Files are `<subscription>/rebuild/resources/<type>.json`, one per Resource Graph type. The collector's `rebuild/scope.json` covers the rebuild types (VNets with subnets and peerings, NICs, VMs, private endpoints, NSGs, route tables, NAT gateways, public IPs, resource groups, the AVD objects) and, tagged `inventory:diagram`, the rest of the parity list: virtual network gateways, connections, local network gateways, ExpressRoute circuits, Virtual WAN and hubs, VPN sites, Azure Firewall, Bastion, load balancers, application gateways, VM scale sets and AKS (draft PR #15). The management group tree comes from `properties.managementGroupAncestorsChain` on the subscription rows. **That property is unconfirmed until the sandbox run**; if it's missing, the org page shows subscriptions without a tree and the report says so. DNS Private Resolver isn't in the scope yet. Whatever type the package lacks, the diagram draws what it has and lists the missing types in `diagram-report.json`, never failing silently.

## 4. Redaction

Runs on the canonical topology IR (`ConvertTo-AvdRedactedTopologyModel`) before anything is rendered in `-Mode Redacted`. Same HMAC as `avd_current_state_facts.ps1`: `<kind>-<8 hex>` over `"<kind>|<lowercased resource ID>"` with the estate key. `Get-AvdcsPseudonym` and `Resolve-AvdcsEstateKey` live in `lib/AvdPseudonym.psm1`, tested for byte-identical parity with C11 `facts.json`.

- **Kinds (37):** `est`, `mg`, `sub`, `rg`, `vnet`, `snet`, `nic`, `vm`, `vmss`, `pe`, `peer`, `gw`, `conn`, `lgw`, `er`, `vwan`, `vhub`, `fw`, `lb`, `agw`, `nsg`, `rt`, `pip`, `nat`, `bastion`, `dnsr`, `aks`, `hp`, `ag`, `ws`, `sh`, `sp`, `st`, `anf`, `kv`, `la`, `res`.
- **Kept as is (public Azure values):** region, VM size, SKU/enum allowlist, peering state and flags, host pool type, app group type, and Azure's reserved subnet names (`GatewaySubnet`, `AzureFirewallSubnet`, `AzureFirewallManagementSubnet`, `AzureBastionSubnet`, `RouteServerSubnet`, `AzureNetAppFiles`, `ApplicationGatewaySubnet`). Hub classification (`Get-AvdAsBuiltVnetRole` in `lib/AvdAsBuilt.psm1`) checks hub subnets plus hosted `virtualnetworkgateways` / `azurefirewalls`.
- **Address prefixes become their length** (`10.1.0.0/16` becomes `/16`), and custom DNS server IPs become `Custom DNS (N)`.
- **Dropped:** tags, DNS server addresses, NIC and public IP addresses, IPv4/IPv6 addresses, UPNs/emails, GUIDs, FQDNs, local workstation paths, and any property outside the explicit per-object field allowlist.
- **Fails closed.** `Test-AvdDiagramRedaction` scans every output (`.svg`, `.drawio`, `.mmd`, `diagram-report.json`, and optional `-Log`) over both raw text and XML-decoded concatenated text/attributes. In `Redacted` mode it rejects GUIDs, emails, UNC/workstation paths, non-allowlisted FQDNs, non-mask IPv4, IPv6, raw source names (across all 37 kinds, session hosts, tags, tenant IDs, and friendly names), and Layer-3 secret patterns (`Get-AsBuiltSecretFinding`). In `Unredacted` mode it runs Layer-3 secret scanning across raw and XML-decoded text/attributes and stamps `PRIVATE — UNREDACTED` in diagram headers.

## 5. Output

Up to three architectural views (`avd-logical`, `network-topology`, and conditional `estate-hierarchy` when multiple subscriptions or `managementGroupAncestorsChain` data exist) written via destination-adjacent staging with recoverable `.bak` rollback and stale-view pruning:

| File | What | Renders where |
|---|---|---|
| `<view>.svg` | Self-contained static SVG using `avd-ops` light design tokens (`Get-AvdcsDesignToken`) and 19 MIT-native inline geometric glyphs (`Test-AvdAsBuiltSvgBytes`-compliant, zero JS/CSS `<style>`) | `as-built.html`, `as-built.docx` (DrawingML `asvg:svgBlip` + pure-PS PNG fallback), browsers |
| `estate-diagrams.drawio` | Multi-tab uncompressed `<mxfile>` XML with Draw.io `img/lib/azure2/...` shape style references and `html=0` plain-text labels | Diagrams.net / Draw.io desktop & VS Code extension |
| `<view>.mmd` | Plain GitHub-compatible Mermaid `flowchart` with strict label/ID sanitization and `Get-AvdcsMermaidTheme().Init` | GitHub Markdown, `as-built.md`, Azure DevOps Wiki |
| `diagram-report.json` | Schema `avd-current-state-diagram-report/v1`: mode, `pseudonymKeySource`, views, overflow counts, 7-state dataset coverage, SHA-256 hashes, `readonly` notice | Tooling, audits, and CI verification |

Operator-supplied Microsoft Azure V24 icon zip ingestion (`-AzureIconsPath`) and JS-bundled Mermaid HTML (`estate.html`) are deferred out of Phase 2 so offline HTML keeps strict zero-JS CSP (`default-src 'none'`) and zero copyrighted Microsoft icons are committed.

## 6. Checks

- Every VNet, subnet, peering and AVD object in the rows appears in the graph. This is counted from the graph before writing, not read back from a render.
- Every peering to a VNet not in the rows is drawn as broken, whichever side holds it.
- Every subnet holding session hosts carries its host pool.
- Offline Pester tests on the fake estate, extended with a firewall, Bastion, an ExpressRoute circuit, a scale set and AKS, with golden `estate.mmd` and `estate.icons.mmd`. The redaction scan is tested with planted leaks (a GUID, an IP, a real-looking name) that must stop the run. The icon pack converter is tested on a two-icon fixture made of our own shapes, never on Microsoft's files.
- The rendered page is checked once per Mermaid pin bump in a headless browser. That is a manual step in a container, not in CI.

## 7. Publishing and contracts

- **C11 gets no `topology` section.** The diagram stays a local output, like every package. A contract change would touch three repos and isn't needed.
- The pinned Mermaid build (MIT) is fetched by version and SHA-256, or taken from `-MermaidPath`, and inlined into `estate.html`. It isn't committed to this repo. avd-ops vendors its own copy for its pages, the way it vendors its design system.

## 8. Upstream

Nothing goes to microsoft/ARI now. The spoke-held broken peering and the private endpoint label are worth reporting as issues one day, with the owner's yes.

## 9. Phases

| Phase | What | Azure | Cost |
|---|---|---|---|
| 0–2 | Spec, collector `inventory:diagram` scope, shared `AvdPseudonym.psm1`, `AvdDiagram.psm1` / `Export-AvdDiagram.ps1`, Word DrawingML `asvg:svgBlip` + PNG fallback, `Export-AvdAsBuiltReport.ps1` auto-diagrams, synthetic samples, offline Pester & PS 5.1 tests (**complete**) | None | $0 |
| 3 | Draw from a sandbox collector run. Needs a written cost estimate and the owner's `go batch <id> $<total>` first | Read only, through the collector | Estimate first |
| 4 | avd-ops page with a sample diagram (MIT-native glyphs / open icons) | None | $0 |

## 10. Open questions

- GitHub's Mermaid version and whether it accepts icon-shape syntax (decides whether `estate.icons.mmd` can ever be the GitHub copy).
- Layout at estate size: Mermaid's flowchart layout on 50 VNets is untested. The ELK layout is the fallback to try.
- Whether avd-ops should host Azure icons under Microsoft's documentation terms (the owner's call).

## References

- avd-second-brain KB, assessment page, "Diagrams from what is deployed".
- avd-second-brain `docs/v1-review.md`, D18.
- avd-assess `methods/collection.md`, steps 1, 3 and 7.
- This repo's draft `docs/rebuild-fidelity-spec.md` (PR #15).
- [Mermaid icon packs](https://mermaid.js.org/config/icons.html); [Azure architecture icons and terms](https://learn.microsoft.com/azure/architecture/icons/).
