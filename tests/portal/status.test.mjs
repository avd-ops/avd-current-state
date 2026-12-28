// Offline tests for site/status/status.js and site/status/status-bundle.schema.json (M2, H11, H13, L1).
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const status = createRequire(import.meta.url)('../../site/status/status.js');

test('H13: status-bundle.schema.json is Draft 2020-12 with additionalProperties: false and validates fixtures', () => {
  const schema = JSON.parse(read('site/status/status-bundle.schema.json'));
  assert.equal(schema.$schema, 'https://json-schema.org/draft/2020-12/schema');
  assert.equal(schema.additionalProperties, false);
  assert.equal(schema.properties.schema.const, 'avd-status-bundle/v1');

  const valid = read('tests/portal/fixtures/status-bundle-valid.json');
  const store = { c11: null, c21: null, c25: null };
  const dash = status.ingestJsonText(valid, 'status-bundle-valid.json', store);
  assert.equal(dash.env, 'estate: est-7f8a9b0c (status-bundle-valid.json)');
  assert.equal(dash.pools[0].hosts, '0 / 0 available');
  assert.equal(dash.pools[0].sessions, '0 active');
  assert.equal(dash.pillars[0].pct, 'N/A', 'pil.score === null renders N/A, never 85%');
  assert.equal(dash.pillars[0].widthClass, 'w-0');
  assert.equal(dash.planes.find((p) => p.repo === 'avd-m365').status, 'N/A', 'not-applicable only does not count as fail/warn');
  assert.equal(dash.bench[0].status, 'Not loaded', 'missing C25 slice renders Not loaded');

  const invalidText = read('tests/portal/fixtures/status-bundle-invalid-unknown-key.json');
  assert.throws(() => status.ingestJsonText(invalidText, 'bad.json', { c11: null, c21: null, c25: null }), /unsupported property/i);
});

test('L1: preserves 0 counts, renders Not loaded for missing slices, derives Meter Audit without hardcoded GUARDED, and isolates from SANDBOX_*_FIXTURE', () => {
  const zeroC11 = {
    schema: 'avd-current-state-facts/v1',
    estate: 'est-11112222',
    generatedUtc: '2026-12-27T00:00:00Z',
    subscriptions: [{
      id: 'sub-11112222',
      hostPools: [{
        id: 'hp-11112222',
        type: 'Pooled',
        loadBalancer: 'DepthFirst',
        maxSessionLimit: 10,
        sessionHosts: { total: 2, status: { Available: 0 }, sessions: 0, zones: 0, edrMissing: 0 }
      }]
    }],
    entra: { dynamicHostGroups: 0, caPoliciesTargetingAvd: {} },
    intune: { multiSessionCatalogProfiles: 0, assignmentFiltersCount: 0 },
    powerPlatform: { dedicatedEnvironments: 0, dlpPoliciesCoveringAvdEnv: 0, avdDay2SolutionsDeployed: 0 }
  };
  const dashOnlyC11 = status.ingestJsonObject(zeroC11, 'c11-only.json', { c11: null, c21: null, c25: null });
  assert.equal(dashOnlyC11.kpis[0].val, 'Not loaded', 'missing C21 renders Not loaded');
  assert.equal(dashOnlyC11.kpis[1].val, '0 / 2', '0 available hosts must stay 0');
  assert.equal(dashOnlyC11.kpis[3].badge, 'UNKNOWN', 'missing scalingPlan renders UNKNOWN');
  assert.equal(dashOnlyC11.kpis[3].val, 'Not assessed');
  assert.notEqual(dashOnlyC11.kpis[3].badge, 'GUARDED');
  assert.equal(dashOnlyC11.planes[1].rows[0][1], '0', '0 CA policies must not fall back to || 3');
  assert.equal(dashOnlyC11.planes[1].rows[2][1], '0', '0 dynamic groups must not fall back to || 2');
  assert.equal(dashOnlyC11.planes[2].rows[0][1], '0', '0 catalog profiles must not fall back to || 5');
  assert.equal(dashOnlyC11.planes[4].rows[0][1], '0', '0 environments must not fall back to || 1');

  const c21Gap = {
    schema: 'avd-assessment/v2',
    estate: 'est-11112222',
    generatedUtc: '2026-12-27T00:00:05Z',
    results: [
      { check: 'asm-test-gap', plane: 'entra', outcome: 'gap', facts: ['c11.entra.caAvdRequiresMfa'] },
      { check: 'asm-test-na', plane: 'intune', outcome: 'not-applicable', facts: [] }
    ],
    pillars: [{ pillar: 'security', checks: 1, assessed: 1, score: 0, coverage: 1 }]
  };
  const dashOnlyC21 = status.ingestJsonObject(c21Gap, 'c21-only.json', { c11: null, c21: null, c25: null });
  assert.equal(dashOnlyC21.kpis[1].val, 'Not loaded', 'missing C11 must not fall back to SANDBOX_C11_FIXTURE');
  assert.equal(dashOnlyC21.kpis[0].val, '0%', '1 gap of 1 assessed = 0%');
  assert.equal(dashOnlyC21.kpis[0].badge, 'FAIL');
  assert.equal(dashOnlyC21.findings[0].sev, 'GAP');
  assert.equal(dashOnlyC21.findings[0].check, 'avd-entra / asm-test-gap');
});

test('status.js fails closed on unknown schema, > 2 MB files, depth > 32, and prototype keys', () => {
  assert.throws(() => status.ingestJsonObject({ schema: 'unknown/v9' }, 'u.json', { c11: null, c21: null, c25: null }), /Unsupported schema/);

  const big = JSON.stringify({ schema: 'avd-status-bundle/v1', pad: 'x'.repeat(2100000) });
  assert.throws(() => status.ingestJsonText(big, 'big.json', { c11: null, c21: null, c25: null }), /2 MB limit/);

  let deep = 'leaf';
  for (let i = 0; i < 36; i++) deep = { next: deep };
  assert.throws(() => status.ingestJsonText(JSON.stringify({ schema: 'avd-status-bundle/v1', facts: deep }), 'deep.json', { c11: null, c21: null, c25: null }), /depth/);

  assert.throws(() => status.ingestJsonText('{"schema":"avd-status-bundle/v1","__proto__":{"x":1}}', 'proto.json', { c11: null, c21: null, c25: null }), /prototype/i);
});

test('H11: status/index.html #tab-buddy links directly to https://avd-ops.app/workbench/ and keeps ../portal/', () => {
  const html = read('site/status/index.html');
  const buddySec = (html.match(/<section[^>]*id="tab-buddy"[\s\S]*?<\/section>/) || [])[0] || '';
  assert.match(buddySec, /https:\/\/avd-ops\.app\/workbench\//);
  assert.doesNotMatch(buddySec, /\/assistant\//);
  assert.match(html, /href="\.\.\/portal\/"/);
});

test('Wave 2: buildDashboardFromContracts surfaces hostPlacement badges and c11.azureLocal estate counts cleanly', () => {
  const hybridC11 = {
    schema: 'avd-current-state-facts/v1',
    estate: 'est-12345678',
    generatedUtc: '2026-12-28T00:00:00Z',
    azureLocal: {
      clusters: 2,
      clustersRegistered23h2Plus: 2,
      customLocations: 2,
      vmInstances: 6,
      connectedMachineAgentConnected: 8
    },
    subscriptions: [{
      id: 'sub-12345678',
      hostPools: [
        { id: 'hp-11111111', hostPlacement: 'avd-hybrid', type: 'Pooled', loadBalancer: 'BreadthFirst', maxSessionLimit: 10, sessionHosts: { total: 2, status: { Available: 2 }, sessions: 1 } },
        { id: 'hp-22222222', hostPlacement: 'azure-local', type: 'Pooled', loadBalancer: 'DepthFirst', maxSessionLimit: 8, sessionHosts: { total: 3, status: { Available: 3 }, sessions: 4 } },
        { id: 'hp-33333333', hostPlacement: 'mixed', type: 'Pooled', loadBalancer: 'BreadthFirst', maxSessionLimit: 8, sessionHosts: { total: 4, status: { Available: 4 }, sessions: 2 } },
        { id: 'hp-44444444', hostPlacement: '<script>evil</script>', type: 'Pooled', loadBalancer: 'BreadthFirst', maxSessionLimit: 8, sessionHosts: { total: 1, status: { Available: 1 }, sessions: 0 } }
      ]
    }]
  };

  const dash = status.ingestJsonObject(hybridC11, 'hybrid-c11.json', { c11: null, c21: null, c25: null });
  assert.equal(dash.pools[0].hostPlacement, 'avd-hybrid');
  assert.equal(dash.pools[0].placementBadgeClass, 'neutral');
  assert.equal(dash.pools[1].hostPlacement, 'azure-local');
  assert.equal(dash.pools[1].placementBadgeClass, 'neutral');
  assert.equal(dash.pools[2].hostPlacement, 'mixed');
  assert.equal(dash.pools[2].placementBadgeClass, 'fail');
  assert.equal(dash.pools[3].hostPlacement, null, 'invalid hostPlacement must be rejected by allowlist');
  assert.deepEqual(dash.azureLocal, {
    clusters: 2,
    clustersRegistered23h2Plus: 2,
    customLocations: 2,
    vmInstances: 6,
    connectedMachineAgentConnected: 8
  });
  assert.equal(dash.governanceAndIsolation.hasData, true);
  assert.deepEqual(dash.governanceAndIsolation.azureLocal, dash.azureLocal);
  assert.ok(dash.planes[0].rows.some((r) => r[0] === 'Azure Local' && r[1] === '2 cluster(s), 6 VMI(s)'));
});
