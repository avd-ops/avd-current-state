# Export-AvdDiagram.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Generates offline AVD architecture diagrams (static SVG, editable Draw.io XML, Mermaid, and JSON report) from an existing avd-current-state collector package.

Reads a local collector output directory or .zip archive (zero live Azure or Microsoft Graph calls, zero external modules, zero JavaScript) and emits multi-view architecture diagrams: avd-logical, network-topology, and conditional estate-hierarchy. Defaults to -Mode Redacted (safe-by-default), projecting names onto deterministic HMAC-SHA256 pseudonyms matching C11 facts.json when -KeyPath is provided (or an ephemeral CSPRNG key when omitted) and enforcing a fail-closed redaction leak scanner over every output file and optional structured log. Use -Mode Unredacted explicitly for private unredacted diagrams. Read-only community tool. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-PackagePath` | string | yes |  | Path to an existing avd-current-state collector output directory or .zip archive. |
| `-OutputPath` | string | no | `''` | Destination directory for generated diagram artifacts (and optional diagram.log). Defaults to '<PackagePath>\diagrams' for a directory package, or '<zip-dir>\<zip-name>-diagrams' for a .zip package. Never writes inside the script directory. |
| `-Mode` | string | no | `'Redacted'` | Redaction mode: Redacted (default, safe for external/AI review) or Unredacted (private). |
| `-KeyPath` | string | no | `''` | Path to an existing 32-byte+ base64 estate pseudonymization key (matching avd_current_state_facts.ps1) or a new key path when combined with -NewKey. Only valid with -Mode Redacted. |
| `-NewKey` | switch | no |  | Creates a new 32-byte CSPRNG estate key at -KeyPath with owner-only permissions. Refuses to overwrite an existing key file. Only valid with -Mode Redacted and -KeyPath. |
| `-Views` | string[] | no | `@('All')` | One or more diagram views to emit: All (default), avd-logical, network-topology, or estate-hierarchy. 'All' emits avd-logical, network-topology, and estate-hierarchy when multiple subscriptions or management group ancestor chains are present. |
| `-Format` | string[] | no | `@('All')` | One or more output formats to emit: All (default), Svg, Drawio, Mermaid, or Json. Canonicalized and deduplicated; 'All' overrides explicit entries. diagram-report.json is emitted only when Json is included. |
| `-Deterministic` | switch | no |  | Pins fixed UTC timestamps across SVG footers, Draw.io metadata, diagram-report.json, and optional diagram.log for byte-reproducible builds and tests. |
| `-Log` | switch | no |  | Writes a bounded, structured UTF-8 no-BOM event log (diagram.log, max 5 MiB) inside staging, scans it for secrets and (in Redacted mode) raw-name/PII leaks before publication, and publishes it with the diagram bundle. |

## Examples

```powershell
.\Export-AvdDiagram.ps1 -PackagePath .\avd-current-state-20261227T120000.zip
```
```powershell
.\Export-AvdDiagram.ps1 -PackagePath .\pkg -OutputPath .\out -KeyPath .\estate.key -Views All -Format Svg,Drawio,Json -Deterministic
```
