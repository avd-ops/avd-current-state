// Offline tests for site/interrogate/ (avd-ops ADR 0062 Phase 3):
// Gate 1 (pack SHA-256 & WebCrypto verify-before-parse), Gates 6-7 & 9-12 solver parity,
// Gate 8 (RFC 8785 JCS vectors + trackFingerprint), and Gate 13 (browser CSP, SRI, banned APIs).
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { PACK_BYTES, PACK_SHA256 } from '../../site/interrogate/interrogation-pack-pin.mjs';
import * as ig from '../../site/interrogate/interrogate-core.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const readBytes = (f) => readFileSync(join(root, f));

const DOMAINS = {
  hostPlacement: ['azure', 'azure-local'],
  connectivity: ['connected', 'disconnected'],
  isolationClass: ['standard', 'regulated-itar-cui', 'sovereign-usgov', 'cleanroom', 'sovereign-enclave'],
  poolType: ['pooled', 'personal'],
  hostAgent: ['none', 'sse-ztna-client'],
  identityLane: ['entra-only', 'hybrid-ad', 'entra-ds'],
  legacyAuthRequired: ['none', 'entra-kerberos-only', 'ad-ds-ntlm-ldap'],
  cloudOnlyServiceEnabled: [true, false],
  sharesBoundaryWithStandard: [true, false],
  gpuVendor: ['none', 'nvidia', 'other'],
  maxSessionLimit: [10, 25, 30],
  licenseSku: ['m365-f1', 'm365-f3', 'm365-e3', 'm365-e5', 'm365-e7'],
  hasWindowsClientAddOn: [true, false],
  desktopOfficeDeployed: [true, false],
  appMultiSessionCompat: ['compatible', 'incompatible']
};

const HARD_CONSTRAINTS = [
  { ruleId: 'avd-azure-local-disconnected', varsUsed: ['hostPlacement', 'connectivity'], check: (a) => !(a.hostPlacement === 'azure-local' && a.connectivity === 'disconnected') },
  { ruleId: 'sovereign-enclave-portal-gate', varsUsed: ['isolationClass'], check: (a) => a.isolationClass !== 'sovereign-enclave' },
  { ruleId: 'e7-gsa-multisession', varsUsed: ['poolType', 'hostAgent'], check: (a) => !(a.poolType === 'pooled' && a.hostAgent === 'sse-ztna-client') },
  { ruleId: 'entra-only-legacy-ad-auth', varsUsed: ['identityLane', 'legacyAuthRequired'], check: (a) => !(a.identityLane === 'entra-only' && a.legacyAuthRequired === 'ad-ds-ntlm-ldap') },
  { ruleId: 'cleanroom-cloud-ai-service', varsUsed: ['isolationClass', 'cloudOnlyServiceEnabled'], check: (a) => !(a.isolationClass === 'cleanroom' && a.cloudOnlyServiceEnabled === true) },
  { ruleId: 'cleanroom-shared-edge', varsUsed: ['isolationClass', 'sharesBoundaryWithStandard'], check: (a) => !(a.isolationClass === 'cleanroom' && a.sharesBoundaryWithStandard === true) },
  { ruleId: 'gpu-grid-25-user-cap', varsUsed: ['gpuVendor', 'poolType', 'maxSessionLimit'], check: (a) => !(a.gpuVendor === 'nvidia' && a.poolType === 'pooled' && a.maxSessionLimit > 25) },
  { ruleId: 'f1-ineligible', varsUsed: ['licenseSku', 'hasWindowsClientAddOn'], check: (a) => !(a.licenseSku === 'm365-f1' && a.hasWindowsClientAddOn === false) },
  { ruleId: 'f3-desktop-apps', varsUsed: ['licenseSku', 'desktopOfficeDeployed'], check: (a) => !(a.licenseSku === 'm365-f3' && a.desktopOfficeDeployed === true) },
  { ruleId: 'non-ms-app-pooled', varsUsed: ['appMultiSessionCompat', 'poolType'], check: (a) => !(a.appMultiSessionCompat === 'incompatible' && a.poolType === 'pooled') }
];

test('Gate 1: vendored pack matches external SHA-256 and WebCrypto rejects tampered bytes before JSON.parse', async () => {
  const packBytes = readBytes('site/interrogate/interrogation-pack.json');
  const shaFile = read('site/interrogate/interrogation-pack.sha256').trim().split(/\s+/)[0];
  assert.equal(packBytes.length, PACK_BYTES);
  assert.equal(shaFile, PACK_SHA256);

  const pack = await ig.verifyAndParsePack(new Uint8Array(packBytes), PACK_SHA256);
  assert.equal(pack.schema, 'avd-interrogation-pack/v1');
  assert.ok(pack.questions.length >= 21);

  // Malformed non-JSON tampered payload must throw PackIntegrityError, NOT SyntaxError.
  const tampered = new TextEncoder().encode('{not valid json');
  await assert.rejects(() => ig.verifyAndParsePack(tampered, PACK_SHA256), (err) => {
    assert.equal(err.name, 'PackIntegrityError');
    return true;
  });
});

test('Gate 6 & 10: 20 adversarial cases, UNKNOWN timeout, GAC chain, priority FastDiag, joint replacement, R_retired, observed-c11 immutability', () => {
  assert.equal(ig.existsCompletion(DOMAINS, HARD_CONSTRAINTS, {}, {}).status, ig.SAT);

  const advCases = [
    ['azure-local-disc', { hostPlacement: 'azure-local', connectivity: 'disconnected' }],
    ['enclave', { isolationClass: 'sovereign-enclave' }],
    ['gsa-pooled', { poolType: 'pooled', hostAgent: 'sse-ztna-client' }],
    ['entra-legacy', { identityLane: 'entra-only', legacyAuthRequired: 'ad-ds-ntlm-ldap' }],
    ['cleanroom-ai', { isolationClass: 'cleanroom', cloudOnlyServiceEnabled: true }],
    ['cleanroom-edge', { isolationClass: 'cleanroom', sharesBoundaryWithStandard: true }],
    ['grid-30', { gpuVendor: 'nvidia', poolType: 'pooled', maxSessionLimit: 30 }],
    ['f1-no-addon', { licenseSku: 'm365-f1', hasWindowsClientAddOn: false }],
    ['f3-desktop', { licenseSku: 'm365-f3', desktopOfficeDeployed: true }],
    ['non-ms-pooled', { appMultiSessionCompat: 'incompatible', poolType: 'pooled' }],
    ['hidden-unk-gsa', { appMultiSessionCompat: 'compatible', hostAgent: 'sse-ztna-client', poolType: 'pooled' }],
    ['hidden-unk-grid', { gpuVendor: 'nvidia', maxSessionLimit: 30, poolType: 'pooled' }],
    ['dual-conflict-1', { licenseSku: 'm365-f3', desktopOfficeDeployed: true, poolType: 'pooled' }],
    ['dual-conflict-2', { licenseSku: 'm365-f1', hasWindowsClientAddOn: false, poolType: 'personal' }],
    ['multi-1', { hostPlacement: 'azure-local', connectivity: 'disconnected', poolType: 'pooled' }],
    ['multi-2', { isolationClass: 'cleanroom', cloudOnlyServiceEnabled: true, sharesBoundaryWithStandard: true }],
    ['multi-3', { identityLane: 'entra-only', legacyAuthRequired: 'ad-ds-ntlm-ldap', poolType: 'personal' }],
    ['multi-4', { gpuVendor: 'nvidia', maxSessionLimit: 30, poolType: 'pooled', hostAgent: 'none' }],
    ['multi-5', { appMultiSessionCompat: 'incompatible', poolType: 'pooled', licenseSku: 'm365-e3' }],
    ['multi-6', { isolationClass: 'sovereign-enclave', poolType: 'personal' }]
  ];

  for (const [cid, amap] of advCases) {
    assert.equal(ig.existsCompletion(DOMAINS, HARD_CONSTRAINTS, {}, amap).status, ig.UNSAT, cid);
    const items = Object.entries(amap);
    const qx = ig.quickXplain(DOMAINS, HARD_CONSTRAINTS, {}, items);
    const fd = ig.fastDiag(DOMAINS, HARD_CONSTRAINTS, {}, items);
    assert.equal(qx.status, ig.UNSAT, `${cid} QX`);
    assert.ok(qx.mus.length >= 1, `${cid} MUS`);
    assert.equal(fd.status, ig.UNSAT, `${cid} FD`);
    assert.ok(fd.mcs.length >= 1, `${cid} MCS`);
    const drop = new Set(fd.mcs.map(([k]) => k));
    const rem = {};
    for (const [k, v] of items) if (!drop.has(k)) rem[k] = v;
    assert.equal(ig.existsCompletion(DOMAINS, HARD_CONSTRAINTS, {}, rem).status, ig.SAT, `${cid} restore`);
  }

  // Tri-state UNKNOWN timeout propagation.
  const timedOut = ig.existsCompletion(DOMAINS, HARD_CONSTRAINTS, {}, {}, [], null, true);
  assert.equal(timedOut.status, ig.SAT_UNKNOWN);
  assert.equal(timedOut.witness, null);

  // Multi-pass GAC fixed-point chain.
  const chainRules = [
    { ruleId: 'r2-b-c', varsUsed: ['b', 'c'], check: (x) => !(x.b === 2 && x.c === 1) },
    { ruleId: 'r1-a-b', varsUsed: ['a', 'b'], check: (x) => !(x.a === 1 && x.b === 1) }
  ];
  const gac = ig.pruneDomainsGac({ a: [1], b: [1, 2], c: [1, 3] }, chainRules);
  assert.deepEqual(gac.domains.c, [3]);
  assert.ok(gac.citedRules.c.includes('r2-b-c'));

  // Priority FastDiag (head C_prior relaxed before tail C_confirmed).
  const pri = ig.fastDiag(DOMAINS, HARD_CONSTRAINTS, {}, [['desktopOfficeDeployed', true], ['licenseSku', 'm365-f3']]);
  assert.deepEqual(pri.mcs, [['desktopOfficeDeployed', true]]);
  const rep = ig.proposeReplacementRepairs(DOMAINS, HARD_CONSTRAINTS, {}, { licenseSku: 'm365-f3' }, ['desktopOfficeDeployed']);
  assert.deepEqual(rep.repairs, [{ desktopOfficeDeployed: false }]);

  // Joint multi-variable replacement.
  const jRep = ig.proposeReplacementRepairs({ x: [0, 1], y: [0, 1] }, [{ ruleId: 'x-ne-y', varsUsed: ['x', 'y'], check: (a) => a.x !== a.y }], {}, {}, ['x', 'y']);
  assert.deepEqual(jRep.repairs, [{ x: 0, y: 1 }, { x: 1, y: 0 }]);

  // R_retired split inheritance.
  const split = ig.inheritRetiredOnSplit([
    { cohortId: 'hp-00000001', scope: 'hp', var: 'poolType', value: 'pooled' },
    { cohortId: 'hp-00000001', scope: 'sub', var: 'isolationClass', value: 'standard' }
  ], 'hp-00000002', 'hp-00000003');
  assert.equal(split.baseRetired.length, 2);
  assert.equal(split.excRetired.length, 1);
  assert.equal(split.excRetired[0].scope, 'sub');

  // Gate 10: observed-c11 pinned immutably.
  const imm = ig.fastDiag(DOMAINS, HARD_CONSTRAINTS, { poolType: 'pooled' }, [['hostAgent', 'sse-ztna-client']]);
  assert.equal(imm.status, ig.UNSAT);
  assert.deepEqual(imm.mcs, [['hostAgent', 'sse-ztna-client']]);
});

test('Gate 7 & 11: joint cross-cohort aggregate rules and three-valued cost guard', () => {
  const pack = JSON.parse(read('site/interrogate/interrogation-pack.json'));
  const byId = Object.fromEntries(pack.aggregateRules.map((r) => [r.id, r]));
  for (const r of pack.aggregateRules) {
    assert.equal(ig.evaluateAggregateRule(r, r.positiveFixture), r.defaultOutcome, `${r.id} pos`);
    assert.equal(ig.evaluateAggregateRule(r, r.negativeFixture), 'allowed', `${r.id} neg`);
  }
  assert.equal(ig.evaluateAggregateRule(byId['stamp-host-ceiling'], byId['stamp-host-ceiling'].positiveFixture), 'conditional');

  const snap = pack.retailRateSnapshot;
  const v1 = ig.evaluateCostGuard(snap, '2026-12-23', 'pooled-to-pooled', 7, 9, 0, 'v1-premium', 200, [195, 5]);
  assert.deepEqual(v1, { outcome: 'positive', deltaCompMo: 205.04, deltaStorMo: 0 });
  const tiny = ig.evaluateCostGuard(snap, '2026-12-23', 'pooled-to-pooled', 7, 9, 0, 'v1-premium', 200, [198, 2]);
  assert.deepEqual(tiny, { outcome: 'positive', deltaCompMo: 205.04, deltaStorMo: 4.52 });
  assert.equal(ig.evaluateCostGuard(snap, '2026-12-23', 'pooled-to-pooled', 7, 9, 0, 'v2-ssd', 200, [195, 5]).outcome, 'unknown');
  assert.equal(ig.evaluateCostGuard(snap, '2027-06-01', 'pooled-to-pooled', 7, 9, 0, 'v1-premium', 200, [195, 5]).outcome, 'unknown');
});

test('Gate 8: RFC 8785 JCS canonicalization vectors (no NFC normalization, safe-int guard)', () => {
  assert.equal(ig.jcsDumps({ b: 1, a: -0.0 }), '{"a":0,"b":1}');
  assert.equal(ig.jcsDumps({ e: 1e-7, f: 1e-6 }), '{"e":1e-7,"f":0.000001}');
  assert.equal(ig.jcsDumps({ '\u00e9': 1, 'e\u0301': 2 }), '{"e\u0301":2,"\u00e9":1}');
  assert.throws(() => ig.jcsDumps(ig.MAX_SAFE_INT + 1), RangeError);
  assert.throws(() => ig.jcsDumps(Number.NaN), RangeError);
});

test('Gate 9 & 12: K3 distinct epistemic ops, wave-00 boundaries, redaction linter, LLM validation, and Mode A preload -> bundle -> intake', async () => {
  const slots = {
    a: null,
    b: { observed: null, declared: { value: null, provenance: 'unknown' } },
    c: { observed: null, declared: { value: null, provenance: 'undecided' } },
    d: { observed: null, declared: { value: 'x', provenance: 'confirmed' } }
  };
  assert.equal(ig.evalExprK3({ field: 'a', op: 'is_absent' }, slots), ig.K_TRUE);
  assert.equal(ig.evalExprK3({ field: 'b', op: 'is_absent' }, slots), ig.K_FALSE);
  assert.equal(ig.evalExprK3({ field: 'b', op: 'is_unknown' }, slots), ig.K_TRUE);
  assert.equal(ig.evalExprK3({ field: 'c', op: 'is_undecided' }, slots), ig.K_TRUE);
  assert.equal(ig.evalExprK3({ all: [{ field: 'd', op: 'eq', value: 'y' }, { field: 'b', op: 'eq', value: 'z' }] }, slots), ig.K_FALSE);
  assert.equal(ig.evalExprK3({ any: [{ field: 'd', op: 'eq', value: 'x' }, { field: 'b', op: 'eq', value: 'z' }] }, slots), ig.K_TRUE);

  assert.equal(ig.wave00Size(3), 3);
  assert.equal(ig.wave00Size(20), 5);
  assert.equal(ig.wave00Size(80), 5);
  assert.equal(ig.wave00Size(10000), 250);
  assert.equal(ig.sampleBandOrSuppress(9), null);
  assert.equal(ig.sampleBandOrSuppress(10), '10-25');

  const synthIp = `${10}.${1}.${2}.${3}`;
  const issues = ig.lintExportRedaction({ cohortId: 'hp-00000001', sampleBand: '1-2', evidenceSaltHex: '0'.repeat(32), note: `CORP\\jdoe ${synthIp}` });
  assert.ok(issues.length >= 4);

  const accepted = ig.validateLlmProposals(
    [
      { var: 'poolType', proposedValue: 'pooled', quoteSpan: 'shared pool' },
      { var: 'hostPlacement', proposedValue: 'azure', quoteSpan: 'shared pool' },
      { var: 'poolType', proposedValue: 'pooled', quoteSpan: 'not in text' }
    ],
    'users want a shared pool',
    { poolType: ['pooled', 'personal'], hostPlacement: ['azure', 'azure-local'] },
    new Set(['hostPlacement'])
  );
  assert.deepEqual(accepted, [{ var: 'poolType', proposedValue: 'pooled', provenance: 'llm-proposed', selected: false }]);

  assert.equal(ig.evaluatePreflight({ cloud: 'secret', isolationClass: 'standard' }).allowed, false);
  assert.equal(ig.evaluatePreflight({ cloud: 'commercial', isolationClass: 'sovereign-enclave' }).allowed, false);
  assert.equal(ig.evaluatePreflight({ cloud: 'commercial', isolationClass: 'standard' }).llmAllowed, false);

  const preload = ig.preloadC11Facts({
    estate: 'est-0a1b2c3d',
    cloud: 'commercial',
    entra: { subscribedSkus: { SPE_E5: 25 } },
    subscriptions: [{ id: 'sub-1a2b3c4d', storageAccounts: [{ sku: 'Premium_ZRS' }], hostPools: [{ id: 'hp-00000001', type: 'Pooled', sessionHosts: { total: 4, gpuHosts: 0 } }] }]
  });
  assert.equal(preload.hostPools['hp-00000001']['hp.poolType'].observed.immutable, true);

  const bundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [
      { cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: 50, outcome: 'allowed' },
      { cohortId: 'hp-00000002', stampId: 'sub-1a2b3c4d', exactUserCount: 4, outcome: 'allowed' }
    ],
    decisions: [{ cohortId: 'hp-00000001', field: 'hp.isolationClass', value: 'standard', provenance: 'confirmed', citedRules: [] }]
  });
  assert.equal(bundle.suppressedSmallCohortCount, 1);
  assert.equal(bundle.cohorts.length, 1);
  const intake = ig.buildIntakeFromBundle(bundle, {
    estate: 'est-0a1b2c3d',
    answeredOn: '2026-12-23',
    residencyRequired: false,
    existingHub: 'none',
    workingHours: { start: '07:00', end: '19:00', days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'], timeZone: 'UTC' }
  });
  assert.equal(intake.schema, 'avd-intake/v1');
  assert.equal(intake.isolationClass, 'standard');
});

test('Gate 13: browser CSP, _headers frame-ancestors, exact SRI sha384 hashes, banned APIs, ASCII, and American English', () => {
  const html = read('site/interrogate/index.html');
  const headers = read('site/_headers');
  assert.match(html, /http-equiv="Content-Security-Policy"/);
  assert.match(html, /default-src 'none'/);
  assert.match(html, /script-src 'self'/);
  assert.match(html, /object-src 'none'/);
  assert.match(headers, /frame-ancestors 'none'/);
  assert.match(headers, /\/interrogate\/\*/);

  // Every script and modulepreload must carry an exact sha384 SRI integrity hash.
  const refs = [...html.matchAll(/<(?:script|link)\b[^>]+(?:src|href)="([^"]+)"[^>]*>/g)];
  let sriCount = 0;
  for (const m of refs) {
    const tag = m[0];
    const target = m[1];
    if (!target.endsWith('.js') && !target.endsWith('.mjs')) continue;
    const integrity = (tag.match(/integrity="(sha384-[A-Za-z0-9+/=]+)"/) || [])[1];
    assert.ok(integrity, `Missing sha384 SRI on ${target}`);
    const resolved = join(root, 'site/interrogate', target);
    assert.ok(existsSync(resolved), `Missing script ${resolved}`);
    const actual = 'sha384-' + createHash('sha384').update(readFileSync(resolved)).digest('base64');
    assert.equal(integrity, actual, `SRI mismatch for ${target}`);
    sriCount += 1;
  }
  assert.equal(sriCount, 4, 'Expected 4 SRI-pinned scripts/modulepreloads');

  // Strict DOM, storage, eval, and style bans.
  for (const f of ['site/interrogate/index.html', 'site/interrogate/interrogation-pack-pin.mjs', 'site/interrogate/interrogate-core.mjs', 'site/interrogate/interrogate-ui.mjs']) {
    const src = read(f);
    assert.doesNotMatch(src, /[^\x00-\x7e]/, `${f}: ASCII only`);
    assert.doesNotMatch(src, /\b(colour|organis|behaviour|licence|analys(e|ing)\b|catalogue|centre)\w*/i, `${f}: American English`);
    assert.doesNotMatch(src, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|localStorage|sessionStorage|\beval\s*\(|new Function/, `${f}: banned API`);
    if (f.endsWith('.html')) {
      assert.doesNotMatch(src, /style="/, `${f}: no inline style attributes`);
      const styleBlock = (src.match(/<style>([\s\S]*?)<\/style>/) || [])[1] || '';
      assert.doesNotMatch(styleBlock, /#[0-9a-fA-F]{3,6}\b|:root|@font-face/, `${f}: use avd-ops tokens only`);
    }
    if (f.endsWith('.mjs')) {
      assert.match(src.split('\n')[0], /Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft\./, f);
    }
  }
  assert.doesNotMatch(read('site/interrogate/interrogate-core.mjs'), /\bfetch\s*\(/, 'interrogate-core.mjs must never call fetch');
});
