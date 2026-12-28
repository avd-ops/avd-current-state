// Offline tests for site/interrogate/ (avd-ops ADR 0062 Phase 3):
// Gate 1 (pack SHA-256 & WebCrypto verify-before-parse), Gates 6-7 & 9-12 solver parity,
// Gate 8 (RFC 8785 JCS vectors + trackFingerprint), and Gate 13 (browser CSP, SRI, banned APIs).
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { PACK_ASSESS_COMMIT, PACK_BYTES, PACK_SHA256 } from '../../site/interrogate/interrogation-pack-pin.mjs';
import * as ig from '../../site/interrogate/interrogate-core.mjs';
import * as ui from '../../site/interrogate/interrogate-ui.mjs';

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

test('Gate 1: vendored pack matches external SHA-256, contracts/PINS.json, LF-only bytes, and WebCrypto rejects tampered bytes before JSON.parse', async () => {
  const packBytes = readBytes('site/interrogate/interrogation-pack.json');
  const contractPackBytes = readBytes('contracts/interrogation-pack.json');
  assert.ok(packBytes.equals(contractPackBytes), 'site/interrogate/interrogation-pack.json must be byte-identical to contracts/interrogation-pack.json');
  const shaFile = read('site/interrogate/interrogation-pack.sha256').trim().split(/\s+/)[0];
  const contractShaBytes = readBytes('contracts/interrogation-pack.sha256');
  assert.ok(readBytes('site/interrogate/interrogation-pack.sha256').equals(contractShaBytes), 'interrogation-pack.sha256 must match contracts/');
  assert.equal(packBytes.length, PACK_BYTES);
  assert.equal(shaFile, PACK_SHA256);

  const contractsPins = JSON.parse(read('contracts/PINS.json'));
  assert.equal(PACK_SHA256, contractsPins.files['interrogation-pack.json'], 'PACK_SHA256 must match contracts/PINS.json');
  assert.equal(PACK_ASSESS_COMMIT, contractsPins.commit, 'PACK_ASSESS_COMMIT must match contracts/PINS.json commit');

  for (const [dir, pred] of [
    ['site/interrogate', () => true],
    ['contracts', (name) => name.endsWith('.json') || name.endsWith('.sha256')],
    ['assess', () => true],
    ['tests/portal/fixtures', () => true]
  ]) {
    for (const name of readdirSync(join(root, dir))) {
      if (!pred(name)) continue;
      const raw = readBytes(join(dir, name));
      assert.equal(raw.includes(0x0d), false, `${dir}/${name} must use LF (zero \\r bytes)`);
    }
  }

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

test('Gate 8: RFC 8785 JCS canonicalization vectors and designFingerprint / assessmentScopeDigest golden vectors', async () => {
  const vecs = JSON.parse(read('tests/portal/fixtures/interrogation-jcs-vectors.json'));
  for (const ev of vecs.edgeVectors) {
    assert.equal(ig.jcsDumps(ev.input), ev.expectedJcs, ev.name);
  }
  assert.throws(() => ig.jcsDumps(Number(vecs.rejectedEdgeValues.unsafeInt)), RangeError);
  assert.throws(() => ig.jcsDumps(Number(vecs.rejectedEdgeValues.unsafeNegativeInt)), RangeError);
  for (const s of (vecs.rejectedEdgeValues.unsafeIntegralFloats || [])) {
    assert.throws(() => ig.jcsDumps(Number(s)), RangeError, `unsafeIntegralFloat ${s}`);
  }
  for (const hex of (vecs.rejectedEdgeValues.loneSurrogateCodePoints || [])) {
    assert.throws(() => ig.jcsDumps(String.fromCharCode(parseInt(hex, 16))), RangeError, `lone surrogate ${hex}`);
  }
  assert.equal(ig.jcsDumps(String.fromCharCode(0xd83d, 0xde00)), `"${String.fromCharCode(0xd83d, 0xde00)}"`);
  assert.throws(() => ig.jcsDumps(Number.NaN), RangeError);
  assert.throws(() => ig.jcsDumps(Number.POSITIVE_INFINITY), RangeError);
  assert.throws(() => ig.jcsDumps(Number.NEGATIVE_INFINITY), RangeError);

  const dfVec = vecs.designFingerprintVector;
  const dfPayload = {
    activeWaivers: [...dfVec.activeWaivers].sort((a, b) => (ig.jcsDumps(a) < ig.jcsDumps(b) ? -1 : ig.jcsDumps(a) > ig.jcsDumps(b) ? 1 : 0)),
    resolvedScopeVectors: [...dfVec.resolvedScopeVectors].sort((a, b) => (ig.jcsDumps(a) < ig.jcsDumps(b) ? -1 : ig.jcsDumps(a) > ig.jcsDumps(b) ? 1 : 0))
  };
  assert.equal(ig.jcsDumps(dfPayload), dfVec.expectedJcs);
  assert.equal(await ig.computeDesignFingerprint(dfVec.resolvedScopeVectors, dfVec.activeWaivers), dfVec.expectedSha256);

  const asVec = vecs.assessmentScopeDigestVector;
  const asPayload = {
    scopes: [...asVec.scopes].sort((a, b) => (ig.jcsDumps(a) < ig.jcsDumps(b) ? -1 : ig.jcsDumps(a) > ig.jcsDumps(b) ? 1 : 0)),
    waivers: [...asVec.waivers].sort((a, b) => (ig.jcsDumps(a) < ig.jcsDumps(b) ? -1 : ig.jcsDumps(a) > ig.jcsDumps(b) ? 1 : 0))
  };
  assert.equal(ig.jcsDumps(asPayload), asVec.expectedJcs);
  assert.equal(await ig.sha256JcsHex(asPayload), asVec.expectedSha256);
});

test('Gate 9 & 12: K3 distinct epistemic ops, wave-00 boundaries, redaction linter, LLM validation, v2 bundle/intake, suppression, and v1 refusal', async () => {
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

  // Single remaining visible cohort alongside a <10 suppressed cohort triggers complementary cell suppression.
  const singleCompBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [
      { cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: 50, outcome: 'allowed' },
      { cohortId: 'hp-00000002', stampId: 'sub-1a2b3c4d', exactUserCount: 4, outcome: 'allowed' }
    ],
    decisions: [
      { cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] },
      { cohortId: 'hp-00000002', field: 'est.isolationClass', value: 'cleanroom', source: 'human', confirmed: true, citedRules: [] }
    ],
    costGuardOutcome: 'non-positive'
  });
  assert.equal(singleCompBundle.schema, 'avd-interrogation-bundle/v2');
  assert.equal(singleCompBundle.hasSuppressedSmallCohorts, true);
  assert.equal(singleCompBundle.cohorts.length, 0);
  assert.equal(singleCompBundle.decisions.length, 0);

  // Two visible cohorts + one <10 cohort exports the 2 visible cohorts and filters out the <10 cohort's decisions.
  const multiBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [
      { cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: 50, outcome: 'allowed' },
      { cohortId: 'hp-00000002', stampId: 'sub-1a2b3c4d', exactUserCount: 20, outcome: 'allowed' },
      { cohortId: 'hp-00000003', stampId: 'sub-1a2b3c4d', exactUserCount: 4, outcome: 'allowed' }
    ],
    decisions: [
      { cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] },
      { cohortId: 'hp-00000002', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] },
      { cohortId: 'hp-00000003', field: 'est.isolationClass', value: 'cleanroom', source: 'human', confirmed: true, citedRules: [] }
    ],
    costGuardOutcome: 'non-positive'
  });
  assert.equal(multiBundle.hasSuppressedSmallCohorts, true);
  assert.equal(multiBundle.cohorts.length, 2);
  assert.equal(multiBundle.decisions.length, 2);

  const wh = { start: '07:00', end: '19:00', days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'], timeZone: 'UTC' };
  const intakeV2 = ig.buildIntakeFromBundle(multiBundle, {
    estate: 'est-0a1b2c3d',
    answeredOn: '2026-12-23',
    residencyRequired: false,
    existingHub: 'none',
    workingHours: wh,
    useCases: []
  });
  assert.equal(intakeV2.schema, 'avd-intake/v2');
  assert.equal(intakeV2.isolationClass, 'standard');
  assert.equal(Object.prototype.hasOwnProperty.call(intakeV2, 'useCases'), false);
  assert.equal(intakeV2.hasSuppressedSmallCohorts, true);

  // Refuses v1 downgrade when hasSuppressedSmallCohorts is true or cohortId is non-8-hex.
  assert.throws(() => ig.buildIntakeFromBundle(multiBundle, {
    version: 'v1', allowLossyV1: true, estate: 'est-0a1b2c3d', answeredOn: '2026-12-23', workingHours: wh
  }), /hasSuppressedSmallCohorts/);
  const alnumBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [{ cohortId: 'hp-ab12', stampId: 'sub-ab12', exactUserCount: 30, outcome: 'allowed' }],
    decisions: [{ cohortId: 'hp-ab12', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] }],
    costGuardOutcome: 'non-positive'
  });
  assert.throws(() => ig.buildIntakeFromBundle(alnumBundle, {
    version: 'v1', allowLossyV1: true, estate: 'est-0a1b2c3d', answeredOn: '2026-12-23', workingHours: wh
  }), /incompatible with avd-intake\/v1/);

  // R2.3: Waiver future approval, invalid evaluationDate calendar, and 9999-12-31 overflow fail closed.
  const baseWaiver = {
    checkId: 'asm-files-zone-redundant',
    scopeId: 'sub-1a2b3c4d',
    reasonCode: 'accepted-risk',
    approverRole: 'risk-owner',
    expiryDays: 30,
    approvedOn: '2026-12-10',
    evidenceHash: 'sha256:' + ('a'.repeat(64))
  };
  assert.equal(ig.isWaiverActive(baseWaiver, '2026-12-24'), true);
  assert.equal(ig.isWaiverActive({ ...baseWaiver, approvedOn: '2026-12-30' }, '2026-12-24'), false, 'future approvedOn must fail closed');
  assert.equal(ig.isWaiverActive(baseWaiver, '2026-02-30'), false, 'invalid calendar evaluationDate must fail closed');
  assert.equal(ig.isWaiverActive({ ...baseWaiver, approvedOn: '9999-12-31', expiryDays: 30 }, '9999-12-31'), false, 'year > 9999 overflow must fail closed');

  // R2.4: Provenance forgery guard rejects observed-c11 and unauthorized gac-deduced.
  const slotMap = {};
  assert.throws(() => ig.setDeclaredSlot(slotMap, 'poolType', 'pooled', ig.PROV_OBSERVED, [], ig.SOURCE_OBSERVED, true), /observed-c11/);
  assert.throws(() => ig.setDeclaredSlot(slotMap, 'poolType', 'pooled', ig.PROV_CONFIRMED, [], ig.SOURCE_GAC, true), /gac-deduced/);
  const packDoc = JSON.parse(read('site/interrogate/interrogation-pack.json'));
  await assert.rejects(() => ig.runInterrogationSession({
    pack: packDoc,
    packSha256: PACK_SHA256,
    preflight: { allowed: true, exitStatus: 'ready', cloud: 'commercial', isolationClass: 'standard' },
    confirmedProposals: [{ var: 'poolType', value: 'pooled', selected: true, provenance: 'confirmed', source: 'observed-c11' }],
    nowIso: '2026-12-24'
  }), /source/);

  // R3.5: Empty cohorts never bypass visibleIds filtering, NaN user counts suppress fail-closed, v1 validates child cohortIds.
  const emptyCohortsBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [],
    decisions: [{ cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] }],
    conflicts: [{ cohortId: 'hp-00000001', ruleIds: ['r1'], mus: ['a=1'], mcs: ['a=1'], chosenReplacement: {} }],
    blockers: [{ cohortId: 'hp-00000001', field: 'hp.poolType', epistemicState: 'unknown', citedRules: [] }],
    costGuardOutcome: 'non-positive'
  });
  assert.equal(emptyCohortsBundle.decisions.length, 0);
  assert.equal(emptyCohortsBundle.conflicts.length, 0);
  assert.equal(emptyCohortsBundle.blockers.length, 0);
  assert.equal(ig.sampleBandOrSuppress(Number.NaN), null);
  assert.equal(ig.sampleBandOrSuppress(Number.POSITIVE_INFINITY), null);
  const nanCohortBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [{ cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: Number.NaN, outcome: 'allowed' }],
    decisions: [{ cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] }],
    costGuardOutcome: 'non-positive'
  });
  assert.equal(nanCohortBundle.hasSuppressedSmallCohorts, true);
  assert.equal(nanCohortBundle.cohorts.length, 0);

  // R3.6 & R4: Prefix-to-scopeId mapping in buildIntakeFromBundle and v1 trackFingerprint non-relabeling.
  const scopedBundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [{ cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: 30, outcome: 'allowed' }],
    decisions: [
      { cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'cleanroom', source: 'human', confirmed: true, citedRules: [] },
      { cohortId: 'hp-00000001', field: 'sub.infraPosture', value: 'near-zero', source: 'human', confirmed: true, citedRules: [] },
      { cohortId: 'hp-00000001', field: 'hp.availabilityClass', value: 'standard-business', source: 'human', confirmed: true, citedRules: [] }
    ],
    costGuardOutcome: 'non-positive'
  });
  const scopedIntake = ig.buildIntakeFromBundle(scopedBundle, {
    estate: 'est-0a1b2c3d', answeredOn: '2026-12-24', residencyRequired: false, existingHub: 'none', workingHours: wh
  });
  const byScope = Object.fromEntries((scopedIntake.scopeDeclarations || []).map((sd) => [sd.scopeId, sd]));
  assert.equal(byScope['est-0a1b2c3d']?.isolationClass, 'cleanroom');
  assert.equal(byScope['sub-1a2b3c4d']?.infraPosture, 'near-zero');
  assert.equal(byScope['hp-00000001']?.availabilityClass, 'standard-business');

  const v1Bundle = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [{ cohortId: 'hp-00000001', stampId: 'sub-1a2b3c4d', exactUserCount: 30, outcome: 'allowed' }],
    decisions: [{ cohortId: 'hp-00000001', field: 'est.isolationClass', value: 'standard', source: 'human', confirmed: true, citedRules: [] }],
    costGuardOutcome: 'non-positive',
    version: 'v1'
  });
  const v2FromV1 = ig.buildIntakeFromBundle(v1Bundle, {
    version: 'v2', estate: 'est-0a1b2c3d', answeredOn: '2026-12-24', workingHours: wh
  });
  assert.equal(Object.prototype.hasOwnProperty.call(v2FromV1, 'interrogation'), false, 'v1 trackFingerprint must not be relabeled as designFingerprint');

  // R4: Visible-projection designFingerprint excludes hidden <10 cohort waivers.
  const fpAllVisible = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [
      { cohortId: 'hp-00000001', stampId: 'sub-11111111', exactUserCount: 30, outcome: 'allowed' },
      { cohortId: 'hp-00000002', stampId: 'sub-22222222', exactUserCount: 30, outcome: 'allowed' }
    ],
    decisions: [],
    activeWaivers: [{ ...baseWaiver, scopeId: 'hp-00000001' }],
    costGuardOutcome: 'non-positive'
  });
  const fpHiddenWaiver = await ig.buildInterrogationBundle({
    status: 'aligned',
    ruleSetSha256: PACK_SHA256,
    cohorts: [
      { cohortId: 'hp-00000001', stampId: 'sub-11111111', exactUserCount: 30, outcome: 'allowed' },
      { cohortId: 'hp-00000002', stampId: 'sub-22222222', exactUserCount: 30, outcome: 'allowed' },
      { cohortId: 'hp-00000003', stampId: 'sub-33333333', exactUserCount: 4, outcome: 'allowed' }
    ],
    decisions: [],
    activeWaivers: [
      { ...baseWaiver, scopeId: 'hp-00000001' },
      { ...baseWaiver, scopeId: 'hp-00000003' },
      { ...baseWaiver, scopeId: 'sub-33333333' }
    ],
    costGuardOutcome: 'non-positive'
  });
  assert.equal(fpAllVisible.designFingerprint, fpHiddenWaiver.designFingerprint, 'hidden cohort/stamp waivers must not perturb designFingerprint');
});

test('Gate 14: Python-to-JS golden conformance transcripts (T1-T6) match byte for byte under RFC 8785 JCS', async () => {
  const pack = JSON.parse(read('site/interrogate/interrogation-pack.json'));
  const doc = JSON.parse(read('tests/portal/fixtures/interrogation-conformance-transcripts.json'));
  assert.equal(doc.packSha256, `sha256:${PACK_SHA256}`, 'conformance fixture packSha256 must match pinned PACK_SHA256');
  assert.equal(doc.generatorScript, 'tools/interrogate.py', 'conformance fixture generatorScript provenance required');
  if (doc.generatorCommit) {
    assert.equal(doc.generatorCommit, PACK_ASSESS_COMMIT, 'conformance fixture generatorCommit must match PACK_ASSESS_COMMIT');
  }
  const byId = Object.fromEntries(doc.transcripts.map((t) => [t.id, t]));

  const mkPreflight = (pf) => ig.evaluatePreflight({ cloud: pf.cloud, isolationClass: pf.isolation, offline: pf.offline });

  // T1: Clean SAT with C11 preload
  const t1 = byId['t1-clean-sat-c11-preload'];
  const t1In = t1.input;
  const t1Out = await ig.runInterrogationSession({
    pack,
    packSha256: PACK_SHA256,
    preflight: mkPreflight(t1In.preflight),
    estateId: t1In.estateId,
    cohortId: t1In.cohortId,
    stampId: t1In.stampId,
    cohortUsers: t1In.cohortUsers,
    personaIds: t1In.personaIds,
    c11Snapshot: t1In.c11Snapshot,
    answers: t1In.answers,
    nowIso: t1In.nowIso
  });
  assert.equal(ig.jcsDumps(t1Out.bundle), ig.jcsDumps(t1.expectedBundle), 'T1 bundle');
  const t1Intake = ig.buildIntakeFromBundle(t1Out.bundle, {
    estate: t1In.estateId,
    answeredOn: t1In.nowIso,
    version: 'v2',
    useCases: t1In.personaIds,
    cloud: t1In.preflight.cloud
  });
  assert.equal(ig.jcsDumps(t1Intake), ig.jcsDumps(t1.expectedIntake), 'T1 intake');

  // T2: UNSAT conflict -> MUS, priority MCS, replacement repairs, and session bundle
  const t2 = byId['t2-unsat-conflict-f3-office'];
  const t2Doms = ig.buildDomainsFromPack(pack);
  const t2Rules = ig.compilePackLocalConstraints(pack, false);
  const t2C = t2.solverInput.cOrdered;
  const t2Assign = Object.fromEntries(t2C);
  assert.equal(ig.existsCompletion(t2Doms, t2Rules, {}, t2Assign).status, t2.expectedSolver.satStatus);
  assert.deepEqual(ig.quickXplain(t2Doms, t2Rules, {}, t2C).mus, t2.expectedSolver.mus);
  const t2Fd = ig.fastDiag(t2Doms, t2Rules, {}, t2C);
  assert.deepEqual(t2Fd.mcs, t2.expectedSolver.mcs);
  const mcsKeys = new Set(t2Fd.mcs.map(([k]) => k));
  const t2Rem = Object.fromEntries(t2C.filter(([k]) => !mcsKeys.has(k)));
  const t2Rep = ig.proposeReplacementRepairs(t2Doms, t2Rules, {}, t2Rem, t2Fd.mcs.map(([k]) => k));
  assert.equal(t2Rep.status, t2.expectedSolver.repairStatus);
  assert.deepEqual(t2Rep.repairs, t2.expectedSolver.repairs);

  const t2Sin = t2.sessionInput;
  const t2Sout = await ig.runInterrogationSession({
    pack,
    packSha256: PACK_SHA256,
    preflight: mkPreflight(t2Sin.preflight),
    estateId: t2Sin.estateId,
    cohortId: t2Sin.cohortId,
    stampId: t2Sin.stampId,
    cohortUsers: t2Sin.cohortUsers,
    confirmedProposals: t2Sin.confirmedProposals,
    answers: t2Sin.answers,
    nowIso: t2Sin.nowIso
  });
  assert.equal(ig.jcsDumps(t2Sout.bundle), ig.jcsDumps(t2.expectedBundle), 'T2 session bundle');

  // T3: K3 unknown & undecided epistemic blockers
  const t3 = byId['t3-k3-epistemic-blockers'];
  const t3In = t3.input;
  const t3Out = await ig.runInterrogationSession({
    pack,
    packSha256: PACK_SHA256,
    preflight: mkPreflight(t3In.preflight),
    estateId: t3In.estateId,
    cohortId: t3In.cohortId,
    stampId: t3In.stampId,
    cohortUsers: t3In.cohortUsers,
    answers: t3In.answers,
    nowIso: t3In.nowIso
  });
  assert.equal(ig.jcsDumps(t3Out.bundle), ig.jcsDumps(t3.expectedBundle), 'T3 bundle');

  // T4: Small-cohort <10 suppression, complementary single-cell suppression, v1 refusal, and multi-cohort
  const t4 = byId['t4-small-cohort-suppression-and-v1-refusal'];
  const t4In = t4.input;
  const t4Out = await ig.runInterrogationSession({
    pack,
    packSha256: PACK_SHA256,
    preflight: mkPreflight(t4In.preflight),
    estateId: t4In.estateId,
    cohortId: t4In.cohortId,
    stampId: t4In.stampId,
    cohortUsers: t4In.cohortUsers,
    answers: t4In.answers,
    subsetSplits: t4In.subsetSplits,
    nowIso: t4In.nowIso
  });
  assert.equal(ig.jcsDumps(t4Out.bundle), ig.jcsDumps(t4.expectedBundle), 'T4 bundle');
  const t4Int = ig.buildIntakeFromBundle(t4Out.bundle, {
    estate: t4In.estateId,
    answeredOn: t4In.nowIso,
    version: 'v2',
    cloud: t4In.preflight.cloud
  });
  assert.equal(ig.jcsDumps(t4Int), ig.jcsDumps(t4.expectedIntake), 'T4 intake');
  assert.throws(() => ig.buildIntakeFromBundle(t4Out.bundle, {
    estate: t4In.estateId, answeredOn: t4In.nowIso, version: 'v1', allowLossyV1: true
  }), /hasSuppressedSmallCohorts/);

  const t4Mc = t4.multiCohortInput;
  const t4McOut = await ig.buildInterrogationBundle({
    status: t4Mc.status,
    ruleSetSha256: PACK_SHA256,
    cohorts: t4Mc.cohorts,
    decisions: t4Mc.decisions,
    conflicts: [],
    blockers: [],
    costGuardOutcome: t4Mc.costGuardOutcome
  });
  assert.equal(ig.jcsDumps(t4McOut), ig.jcsDumps(t4.expectedMultiCohortBundle), 'T4 multi-cohort bundle');

  // T5: Three-valued cost guard parity
  const t5 = byId['t5-cost-guard-three-valued'];
  for (const c of t5.cases) {
    const cg = ig.evaluateCostGuard(pack.retailRateSnapshot, ...c.args);
    assert.deepEqual([cg.outcome, cg.deltaCompMo, cg.deltaStorMo], c.expected, `T5 ${c.name}`);
  }

  // T6: Visible-waiver projection and est.*/sub.*/hp.* scope routing parity
  const t6 = byId['t6-visible-waiver-projection-and-scope-routing'];
  const t6In = t6.input;
  const t6ActiveWaivers = ig.filterActiveWaivers(t6In.waivers, t6In.evaluationDate);
  const t6Bundle = await ig.buildInterrogationBundle({
    status: t6In.status,
    ruleSetSha256: PACK_SHA256,
    cohorts: t6In.cohorts,
    decisions: t6In.decisions,
    conflicts: [],
    blockers: [],
    costGuardOutcome: t6In.costGuardOutcome,
    activeWaivers: t6ActiveWaivers
  });
  assert.equal(ig.jcsDumps(t6Bundle), ig.jcsDumps(t6.expectedBundle), 'T6 bundle');
  const t6Intake = ig.buildIntakeFromBundle(t6Bundle, {
    estate: t6In.estateId,
    answeredOn: t6In.evaluationDate,
    version: 'v2',
    cloud: 'commercial'
  });
  assert.equal(ig.jcsDumps(t6Intake), ig.jcsDumps(t6.expectedIntake), 'T6 intake');

  // Mode A breakProbe split skips hp-00000002 and preloaded hp-00000003 without colliding.
  const splitCollisionOut = await ig.runInterrogationSession({
    pack,
    packSha256: PACK_SHA256,
    preflight: mkPreflight(t4In.preflight),
    estateId: t4In.estateId,
    cohortId: 'hp-00000002',
    stampId: t4In.stampId,
    cohortUsers: 200,
    c11Snapshot: {
      estate: t4In.estateId,
      cloud: 'commercial',
      subscriptions: [{
        id: t4In.stampId,
        hostPools: [
          { id: 'hp-00000002', type: 'pooled', hostPlacement: 'azure', maxSessionLimit: 10, sessionHosts: { gpuHosts: 0, total: 4 } },
          { id: 'hp-00000003', type: 'pooled', hostPlacement: 'azure', maxSessionLimit: 10, sessionHosts: { gpuHosts: 0, total: 2 } }
        ]
      }]
    },
    answers: t4In.answers,
    subsetSplits: { 'q-app-multisession-compat': 25 },
    nowIso: '2026-12-24'
  });
  assert.deepEqual(
    splitCollisionOut.bundle.cohorts.map((c) => c.cohortId),
    ['hp-00000002', 'hp-00000004'],
    'Mode A breakProbe split must skip existing cohortId hp-00000002 and preloaded hp-00000003'
  );

  // Live Python tools/interrogate.py cross-check when sibling avd-assess repo is present locally.
  const pyTool = join(root, '..', 'avd-assess', 'tools', 'interrogate.py');
  if (existsSync(pyTool)) {
    const pyBin = process.platform === 'win32' ? 'py' : 'python3';
    const pyArgs = process.platform === 'win32' ? ['-3', '-c'] : ['-c'];
    const pyScript = [
      'import json, sys',
      'sys.path.insert(0, sys.argv[1])',
      'import interrogate',
      'pack = json.loads(open(sys.argv[2], encoding="utf-8").read())',
      'tx = json.loads(open(sys.argv[3], encoding="utf-8").read())',
      't1 = [t for t in tx["transcripts"] if t["id"] == "t1-clean-sat-c11-preload"][0]["input"]',
      'pf = interrogate.evaluate_preflight(cloud=t1["preflight"]["cloud"], isolation_class=t1["preflight"]["isolation"], offline=t1["preflight"]["offline"])',
      'out = interrogate.run_interrogation_session(pack=pack, pack_sha256=sys.argv[4], preflight=pf, estate_id=t1["estateId"], cohort_id=t1["cohortId"], stamp_id=t1["stampId"], cohort_users=t1["cohortUsers"], persona_ids=t1["personaIds"], c11_snapshot=t1["c11Snapshot"], answers=t1["answers"], now_iso=t1["nowIso"])',
      'print(interrogate.jcs_dumps(out["bundle"]))'
    ].join('; ');
    const proc = spawnSync(
      pyBin,
      [...pyArgs, pyScript, join(root, '..', 'avd-assess', 'tools'), join(root, 'site/interrogate/interrogation-pack.json'), join(root, 'tests/portal/fixtures/interrogation-conformance-transcripts.json'), PACK_SHA256],
      { encoding: 'utf8' }
    );
    assert.equal(proc.status, 0, `Live Python tools/interrogate.py failed: ${proc.stderr || proc.stdout}`);
    assert.equal(ig.jcsDumps(t1Out.bundle), proc.stdout.trim(), 'Live Python tools/interrogate.py T1 parity');
  }
});

test('Gate 15: Mode B UI exports real helpers covering blocked aggregates, scopePrefixForVar, non-colliding splits, priors reset, and storage IDs', async () => {
  const uiSrc = read('site/interrogate/interrogate-ui.mjs');
  const html = read('site/interrogate/index.html');
  assert.match(uiSrc, /compilePackLocalConstraints\s*\(/);
  assert.match(uiSrc, /runDeterministicSolveStep\s*\(/);
  assert.match(uiSrc, /evaluateCostGuard\s*\(/);
  assert.match(uiSrc, /evaluateAggregateRule\s*\(/);
  assert.match(uiSrc, /version:\s*'v2'/);
  assert.doesNotMatch(uiSrc, /costGuardOutcome:\s*'unknown'/);
  assert.match(html, /id="use-cases-host"/);
  assert.match(html, /id="storage-tier"/);
  assert.match(html, /id="conflict-host"/);

  const pack = JSON.parse(read('site/interrogate/interrogation-pack.json'));
  const baseDomains = ig.buildDomainsFromPack(pack);
  const hardConstraints = ig.compilePackLocalConstraints(pack, false);
  const varScope = {};
  for (const q of pack.questions || []) for (const v of q.binds || []) varScope[String(v)] = String(q.scope || 'hp');

  // 1. Non-colliding exception cohort ID skips hp-00000002 when preloaded.
  const nextId = ui.nextExceptionCohortId(
    [{ cohortId: 'hp-00000001' }],
    { hostPools: { 'hp-00000001': {}, 'hp-00000002': {} } }
  );
  assert.equal(nextId, 'hp-00000003');

  // 2. syncCohortPersonaPriors removes obsolete priors while preserving observed and confirmed slots.
  const assign = {
    poolType: { observed: { value: 'pooled', source: 'c11', immutable: true }, declared: null },
    isolationClass: { observed: null, declared: { value: 'standard', provenance: 'confirmed', source: 'human', confirmed: true, citedRules: [] } },
    gpuVendor: { observed: null, declared: { value: 'nvidia', provenance: 'prior', source: 'prior', confirmed: false, citedRules: [] } }
  };
  ui.syncCohortPersonaPriors(['developer'], assign, baseDomains);
  assert.equal(assign.poolType.observed.value, 'pooled');
  assert.equal(assign.isolationClass.declared.value, 'standard');
  assert.equal(assign.gpuVendor.declared.value, 'none');

  ui.syncCohortPersonaPriors([], assign, baseDomains);
  assert.equal(Object.prototype.hasOwnProperty.call(assign, 'gpuVendor'), false, 'unchecked persona must clear stale prior');

  // 3. Blocked aggregate outcome propagates through collectCohortOutputs and resolveBundleStatus.
  const blockedPack = {
    questions: [{ id: 'q1', binds: ['isolationClass'], scope: 'est', loadBearing: true }],
    localRules: [],
    aggregateRules: [{
      id: 'test-agg-block',
      jointAggregator: { groupBy: 'stampId', field: 'estimatedUsers', fn: 'sum', op: 'lte', threshold: 10 },
      defaultOutcome: 'blocked'
    }]
  };
  const cohortA = {
    cohortId: 'hp-00000001',
    stampId: 'sub-99887766',
    exactUserCount: 25,
    assignments: {
      isolationClass: { observed: null, declared: { value: null, provenance: 'unknown', source: null, confirmed: false, citedRules: [] } },
      hostPlacement: { observed: null, declared: { value: null, provenance: 'undecided', source: null, confirmed: false, citedRules: [] } }
    },
    outcome: 'allowed'
  };
  const aggRes = ui.collectCohortOutputs({
    pack: blockedPack,
    cohorts: [cohortA],
    hardConstraints: [{ ruleId: 'z-rule', varsUsed: ['isolationClass'] }, { ruleId: 'a-rule', varsUsed: ['isolationClass'] }],
    varScope: { isolationClass: 'hp', hostPlacement: 'hp' },
    storageByStamp: {}
  });
  assert.equal(aggRes.aggregateBlocked, true);
  assert.equal(ui.resolveBundleStatus({ aggregateBlocked: aggRes.aggregateBlocked, blockers: aggRes.blockers }), 'blocked');
  assert.equal(aggRes.blockers[0].field, 'est.isolationClass', 'VAR_SCOPE_PREFIX must override varScope');
  assert.deepEqual(aggRes.blockers[0].citedRules, ['a-rule', 'z-rule'], 'citedRules must be deterministically sorted');

  // 4. Storage ID never derives st-<stamp> from sub-<stamp> and resetSessionStateForPreload aligns sessionNowIso.
  const stMap = ui.buildStorageByStamp({
    subscriptions: [{ id: 'sub-99887766', storageAccounts: [{ id: 'st-abcdef01' }] }]
  });
  assert.deepEqual(stMap, { 'sub-99887766': 'st-abcdef01' });
  const fakeState = { cohorts: [cohortA], aggregateBlocked: true, sessionNowIso: '1999-01-01', bundle: {}, intake: {} };
  ui.resetSessionStateForPreload(fakeState);
  assert.equal(fakeState.cohorts.length, 0);
  assert.equal(fakeState.aggregateBlocked, false);
  assert.match(fakeState.sessionNowIso, /^\d{4}-\d{2}-\d{2}$/);
  assert.notEqual(fakeState.sessionNowIso, '1999-01-01');
  assert.ok(hardConstraints.length > 0 && varScope.poolType === 'hp');
});

test('Gate 13: browser CSP, _headers frame-ancestors, exact SRI sha384 hashes, banned APIs, ASCII, and American English', () => {
  const html = read('site/interrogate/index.html');
  const headers = read('site/_headers');
  assert.match(html, /http-equiv="Content-Security-Policy"/);
  assert.match(html, /default-src 'none'/);
  assert.match(html, /script-src 'self'/);
  assert.match(html, /style-src 'self'/);
  assert.match(html, /object-src 'none'/);
  assert.doesNotMatch(html, /'unsafe-inline'/, 'index.html CSP must not allow unsafe-inline');
  assert.match(headers, /frame-ancestors 'none'/);
  assert.match(headers, /\/interrogate\/\*/);
  assert.match(headers, /\/assess\/interrogate\/\*/);
  assert.doesNotMatch(headers, /'unsafe-inline'/, '_headers must not allow unsafe-inline');

  const switcher = (html.match(/<nav class="switcher"[^>]*>([\s\S]*?)<\/nav>/) || [])[1] || '';
  assert.equal(
    switcher,
    '<a href="https://avd-ops.dev/">Docs</a><a href="https://avd-ops.app/workbench/">Workbench</a><a href="https://avd-ops.app/deploy/">Deploy</a><a href="https://avd-ops.app/assess/">Assess</a><a href="https://avd-ops.app/benchmark/">Benchmark</a><a href="https://avd-ops.dev/blog/index.html">Blog</a><a href="https://avd-ops.app/status/">Status</a>',
    'switcher links must include Workbench after Docs and canonical Assess/Status URLs'
  );

  // Every script, modulepreload, and local stylesheet must carry an exact sha384 SRI integrity hash.
  const refs = [...html.matchAll(/<(?:script|link)\b[^>]+(?:src|href)="([^"]+)"[^>]*>/g)];
  let sriCount = 0;
  for (const m of refs) {
    const tag = m[0];
    const target = m[1];
    if (!target.endsWith('.js') && !target.endsWith('.mjs') && !(target.endsWith('.css') && !target.startsWith('../assets/'))) continue;
    const integrity = (tag.match(/integrity="(sha384-[A-Za-z0-9+/=]+)"/) || [])[1];
    assert.ok(integrity, `Missing sha384 SRI on ${target}`);
    const resolved = join(root, 'site/interrogate', target);
    assert.ok(existsSync(resolved), `Missing asset ${resolved}`);
    const actual = 'sha384-' + createHash('sha384').update(readFileSync(resolved)).digest('base64');
    assert.equal(integrity, actual, `SRI mismatch for ${target}`);
    sriCount += 1;
  }
  assert.equal(sriCount, 5, 'Expected 5 SRI-pinned assets (4 scripts/modulepreloads + interrogate.css)');

  const definedTokens = new Set([...read('site/assets/avd-ops.css').matchAll(/(--[\w-]+):/g)].map((m) => m[1]));

  // Strict DOM, storage, eval, and style bans.
  for (const f of ['site/interrogate/index.html', 'site/interrogate/interrogate.css', 'site/interrogate/interrogation-pack-pin.mjs', 'site/interrogate/interrogate-core.mjs', 'site/interrogate/interrogate-ui.mjs']) {
    const src = read(f);
    assert.doesNotMatch(src, /[^\x00-\x7e]/, `${f}: ASCII only`);
    assert.doesNotMatch(src, /\b(colour|organis|behaviour|licence|analys(e|ing)\b|catalogue|centre)\w*/i, `${f}: American English`);
    assert.doesNotMatch(src, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|localStorage|sessionStorage|\beval\s*\(|new Function/, `${f}: banned API`);
    if (f.endsWith('.html')) {
      assert.doesNotMatch(src, /<style\b/i, `${f}: no inline <style> tags`);
      assert.doesNotMatch(src, /style="/, `${f}: no inline style attributes`);
    }
    if (f.endsWith('.css')) {
      assert.equal(readBytes(f).includes(0x0d), false, `${f}: LF only (zero \\r bytes)`);
      assert.doesNotMatch(src, /#[0-9a-fA-F]{3,6}\b|:root|@font-face/, `${f}: use avd-ops tokens only`);
      for (const [, tok] of src.matchAll(/var\((--[\w-]+)/g)) {
        assert.ok(definedTokens.has(tok), `${f}: ${tok} is not an avd-ops token`);
      }
    }
    if (f.endsWith('.mjs')) {
      assert.match(src.split('\n')[0], /Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft\./, f);
    }
  }
  assert.doesNotMatch(read('site/interrogate/interrogate-core.mjs'), /\bfetch\s*\(/, 'interrogate-core.mjs must never call fetch');
});

test('Wave 1: pack metadata helpers allowlist changeImpact, validate guidance triad, and surface disables[]', async () => {
  const ui = await import('../../site/interrogate/interrogate-ui.mjs');
  const pack = JSON.parse(read('site/interrogate/interrogation-pack.json'));

  assert.equal(ui.normalizeChangeImpact({ level: 'immutable', note: 'Cannot change in place.' }).label, 'One-way door (immutable)');
  assert.equal(ui.normalizeChangeImpact({ level: 'disruptive', note: 'Needs migration.' }).label, 'Disruptive to change');
  assert.equal(ui.normalizeChangeImpact({ level: 'mutable', note: 'Editable anytime.' }).label, 'Mutable');
  assert.equal(ui.normalizeChangeImpact({ level: '"><script>alert(1)</script>', note: 'bad' }), null);
  assert.equal(ui.normalizeChangeImpact({ level: 'immutable', note: '   ' }), null);

  assert.deepEqual(
    ui.normalizeGuidance({ minimum: 'a', microsoft: 'b', recommended: 'c', whyDiffers: 'd' }),
    { minimum: 'a', microsoft: 'b', recommended: 'c', whyDiffers: 'd' }
  );
  assert.equal(ui.normalizeGuidance({ minimum: 'a', microsoft: '', recommended: 'c', whyDiffers: 'd' }), null);

  assert.deepEqual(
    ui.normalizeOptionDisables({ postureImpact: 'reduced', disables: ['private-endpoints-disabled', ' '] }),
    { postureImpact: 'reduced', disables: ['private-endpoints-disabled'] }
  );
  assert.deepEqual(ui.normalizeOptionDisables({ postureImpact: 'bogus', disables: 'nope' }), { postureImpact: null, disables: [] });

  assert.equal(pack.packVersion, '1.1.0');
  const topoQ = pack.questions.find((q) => q.id === 'q-subscription-topology');
  assert.ok(topoQ, 'q-subscription-topology must exist in pinned pack');
  assert.ok(ui.normalizeGuidance(topoQ.guidance), 'q-subscription-topology must carry guidance triad');
  assert.equal(ui.normalizeChangeImpact(topoQ.changeImpact).level, 'disruptive');
  for (const q of pack.questions) {
    if (q.loadBearing === true) {
      assert.ok(ui.normalizeGuidance(q.guidance), `${q.id} missing guidance`);
      assert.ok(ui.normalizeChangeImpact(q.changeImpact), `${q.id} missing changeImpact`);
    }
    for (const opt of q.options) {
      const norm = ui.normalizeOptionDisables(opt);
      if (norm.postureImpact === 'reduced') {
        assert.ok(norm.disables.length >= 1, `${q.id}/${opt.id} missing disables[]`);
      }
    }
  }
});
