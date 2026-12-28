# Export-AvdNetworkingOutputs.ps1

<!-- Generated from script comment-based help. Edit the source script help and regenerate. -->

Exports C31 (avd-networking-outputs/v1) from an avd-current-state collector package or Resource Graph rows.

Reads rebuild/resources/*.json from a collector package (or -Rows directly for offline tests) and emits a redacted C31 avd-networking-outputs/v1 document for Azure Firewall, 3rd-party NVA, VPN, and ExpressRoute hubs.

## Parameters

| Parameter | Type | Required | Default | What it does |
|---|---|---|---|---|
| `-PackagePath` | string | yes |  | Path to an existing collector package directory containing rebuild/resources/*.json. |
| `-Rows` | object[] | yes |  | In-memory Resource Graph resource row array for offline evaluation. |
| `-HubVnetResourceId` | string | no | `''` | Optional hub VNet resource ID used to scope networking output extraction. |
| `-Cloud` | string | no | `'commercial'` | Target Azure cloud: commercial (default) or usgov. |
| `-Environment` | string | no | `'prod'` | Environment label: dev, test, or prod (default). |
| `-DeploymentProfile` | string | no | `'enterprise'` | Deployment profile label: lab or enterprise (default). Accepts `-Profile` as a backwards-compatible alias. |
| `-OutputPath` | string | no | `''` | Optional output path where the redacted C31 JSON document is written. |
