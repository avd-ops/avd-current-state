// Offline tests for site/interrogate/ (avd-ops ADR 0062 Phase 3):
// Gate 1 (pack SHA-256 & WebCrypto verify-before-parse), Gates 6-7 & 9-12 solver parity,
// Gate 8 (RFC 8785 JCS vectors + trackFingerprint), and Gate 13 (browser CSP, SRI, banned APIs).
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const require = createRequire(import.meta.url);
const { PACK_ASSESS_COMMIT, PACK_BYTES, PACK_SHA256 } = require('../../site/interrogate/interrogation-pack-pin.js');
const { PACK_RAW_JSON } = require('../../site/interrogate/interrogation-pack-data.js');
const { CATALOG_SHA256, CATALOG_BYTES, CATALOG_PRICED_AT_UTC, SNAPSHOT_WARN_DAYS } = require('../../site/interrogate/pricing-catalog-pin.js');
const { CATALOG_RAW_JSON } = require('../../site/interrogate/pricing-catalog-data.js');
const ig = require('../../site/interrogate/interrogate-core.js');
const wp = require('../../site/interrogate/workload-plan-core.js');
const ui = require('../../site/interrogate/interrogate-ui.js');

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

test('Gate 1: vendored pack & catalog match external SHA-256, lock/pin parity, LF-only bytes, and WebCrypto/fallback verify-before-parse', async () => {
  const packBytes = readBytes('site/interrogate/interrogation-pack.json');
  const contractPackBytes = readBytes('contracts/interrogation-pack.json');
  assert.ok(packBytes.equals(contractPackBytes), 'site/interrogate/interrogation-pack.json must be byte-identical to contracts/interrogation-pack.json');
  const shaFile = read('site/interrogate/interrogation-pack.sha256').trim().split(/\s+/)[0];
  const contractShaBytes = readBytes('contracts/interrogation-pack.sha256');
  assert.ok(readBytes('site/interrogate/interrogation-pack.sha256').equals(contractShaBytes), 'interrogation-pack.sha256 must match contracts/');
  assert.equal(packBytes.length, PACK_BYTES);
  assert.equal(shaFile, PACK_SHA256);
  assert.ok(Buffer.from(PACK_RAW_JSON, 'utf8').equals(packBytes), 'interrogation-pack-data.js PACK_RAW_JSON must be byte-identical to interrogation-pack.json');

  const contractsPins = JSON.parse(read('contracts/PINS.json'));
  assert.equal(PACK_SHA256, contractsPins.files['interrogation-pack.json'], 'PACK_SHA256 must match contracts/PINS.json');
  assert.equal(PACK_ASSESS_COMMIT, contractsPins.commit, 'PACK_ASSESS_COMMIT must match contracts/PINS.json commit');
  assert.equal(contractsPins.release, 'v5.12.0');
  assert.equal(PACK_ASSESS_COMMIT, '8d7ff694aa35e78b3f877d75eb81787ad004546e');
  assert.equal(PACK_SHA256, '5dc919379468b951d1ce6d9a113bd4711baf5298b066451cb9e2a4d4d7d45388');

  // Gate 1 pricing catalog byte-identical parity across snapshot, lock, pin, and data payload.
  const catBytes = readBytes('site/interrogate/pricing-catalog.snapshot.json');
  const catLock = JSON.parse(read('site/interrogate/pricing-catalog.lock.json'));
  const wpFixtures = JSON.parse(read('tests/portal/fixtures/workload-conformance-transcripts.json'));
  assert.equal(catBytes.length, CATALOG_BYTES, 'CATALOG_BYTES must match pricing-catalog.snapshot.json length');
  assert.equal(catLock.bytes, CATALOG_BYTES, 'pricing-catalog.lock.json bytes must match CATALOG_BYTES');
  assert.equal(catLock.rawLfSha256, `sha256:${CATALOG_SHA256}`, 'pricing-catalog.lock.json rawLfSha256 must match CATALOG_SHA256');
  assert.equal(catLock.pricedAtUtc, CATALOG_PRICED_AT_UTC, 'pricing-catalog.lock.json pricedAtUtc must match CATALOG_PRICED_AT_UTC');
  assert.equal(SNAPSHOT_WARN_DAYS, 30);
  assert.equal(wpFixtures.catalogSha256, `sha256:${CATALOG_SHA256}`, 'workload-conformance-transcripts.json catalogSha256 must match CATALOG_SHA256');
  assert.equal(wpFixtures.catalogPricedAtUtc, CATALOG_PRICED_AT_UTC);
  assert.ok(Buffer.from(CATALOG_RAW_JSON, 'utf8').equals(catBytes), 'pricing-catalog-data.js CATALOG_RAW_JSON must be byte-identical to pricing-catalog.snapshot.json');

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

  const pack = await ig.verifyAndParsePack(new Uint8Array(packBytes), PACK_SHA256, { expectedBytes: PACK_BYTES, strictLf: true });
  assert.equal(pack.schema, 'avd-interrogation-pack/v1');
  assert.ok(pack.questions.length >= 21);

  const catalog = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: SNAPSHOT_WARN_DAYS,
    nowUtc: CATALOG_PRICED_AT_UTC,
    strictLf: true
  });
  assert.equal(catalog.schema, 'avd-pricing-catalog/v1');
  assert.equal(catalog._stalePriceSnapshot, false);

  // Pure-JS SHA-256 fallback matches WebCrypto digest when crypto.subtle is absent.
  assert.equal(ig.sha256BytesHexSync(new Uint8Array(packBytes)), PACK_SHA256);
  assert.equal(ig.sha256BytesHexSync(new Uint8Array(catBytes)), CATALOG_SHA256);
  assert.equal(ig.sha256BytesHexSync(new TextEncoder().encode('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');

  // Malformed non-JSON tampered payload, BOM, and CRLF must throw PackIntegrityError / CatalogIntegrityError BEFORE JSON.parse.
  const tampered = new TextEncoder().encode('{not valid json');
  await assert.rejects(() => ig.verifyAndParsePack(tampered, PACK_SHA256), (err) => {
    assert.equal(err.name, 'PackIntegrityError');
    return true;
  });
  await assert.rejects(() => ig.verifyAndParseCatalog(tampered, CATALOG_SHA256), (err) => {
    assert.equal(err.name, 'CatalogIntegrityError');
    return true;
  });
  const bomPack = Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), packBytes]);
  await assert.rejects(() => ig.verifyAndParsePack(new Uint8Array(bomPack), PACK_SHA256), (err) => err.name === 'PackIntegrityError');
  const bomCat = Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), catBytes]);
  await assert.rejects(() => ig.verifyAndParseCatalog(new Uint8Array(bomCat), CATALOG_SHA256), (err) => err.name === 'CatalogIntegrityError');
  const crlfPack = Buffer.from(read('site/interrogate/interrogation-pack.json').replace(/\n/g, '\r\n'), 'utf8');
  await assert.rejects(() => ig.verifyAndParsePack(new Uint8Array(crlfPack), PACK_SHA256, { strictLf: true }), (err) => err.name === 'PackIntegrityError');
  const crlfCat = Buffer.from(read('site/interrogate/pricing-catalog.snapshot.json').replace(/\n/g, '\r\n'), 'utf8');
  await assert.rejects(() => ig.verifyAndParseCatalog(new Uint8Array(crlfCat), CATALOG_SHA256, { strictLf: true }), (err) => err.name === 'CatalogIntegrityError');

  // Freshness clock boundaries: 30d passes, 31d sets stalePriceSnapshot + 'unknown' pricing guard (or throws under strictStale), -1d throws StaleCatalogError.
  const day30 = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: 30,
    nowUtc: '2027-01-27T00:00:00Z'
  });
  assert.equal(day30._stalePriceSnapshot, false);
  assert.equal(day30._pricingStatus, 'priced');

  const day31Exploratory = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: 30,
    nowUtc: '2027-01-28T00:00:01Z',
    strictStale: false
  });
  assert.equal(day31Exploratory._stalePriceSnapshot, true);
  assert.equal(day31Exploratory._pricingStatus, 'unknown');
  const stalePlan = wp.buildWorkloadPlan(wpFixtures.cases[0].intake, day31Exploratory, {
    exportMode: 'public-redacted',
    saltBytes: wpFixtures.cases[0].saltHex
  });
  assert.equal(stalePlan.stalePriceSnapshot, true);
  assert.equal(stalePlan.estateSummary.pricedCompleteTotalUsd, null);
  assert.equal(stalePlan.estateSummary.hasUnknownMeters, true);
  assert.ok(stalePlan.tcoDisclosure.unknownMeters.includes('stale_price_snapshot'));
  for (const cohort of stalePlan.cohorts) {
    assert.equal(cohort.recommendation.primaryCandidateId, null);
    for (const cand of cohort.candidates) {
      assert.equal(cand.status, 'partial-quote-required');
      assert.equal(cand.recurringMonthlyTco, null);
    }
  }
  assert.match(wp.renderWorkloadPlanMarkdown(stalePlan), /stale_price_snapshot/);

  await assert.rejects(() => ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: 30,
    nowUtc: '2027-01-28T00:00:01Z',
    strictStale: true
  }), (err) => err.name === 'StaleCatalogError');

  await assert.rejects(() => ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: 30,
    nowUtc: '2026-12-27T00:00:00Z'
  }), (err) => err.name === 'StaleCatalogError');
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

test('Gate 8: RFC 8785 JCS canonicalization vectors, NFC collision rejection, and designFingerprint / assessmentScopeDigest golden vectors', async () => {
  const vecs = JSON.parse(read('tests/portal/fixtures/interrogation-jcs-vectors.json'));
  for (const ev of vecs.edgeVectors) {
    if (ev.name === 'no-unicode-nfc-nfd') {
      assert.throws(() => ig.jcsDumps(ev.input), (err) => err.name === 'BoundedJsonError', 'default jcsDumps must reject NFC key collision');
      assert.equal(ig.jcsDumps(ev.input, { nfc: false }), ev.expectedJcs, `${ev.name} raw RFC 8785`);
    } else {
      assert.equal(ig.jcsDumps(ev.input), ev.expectedJcs, ev.name);
      assert.equal(ig.jcsDumps(ev.input, { nfc: false }), ev.expectedJcs, `${ev.name} raw RFC 8785`);
    }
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
  const uiSrc = read('site/interrogate/interrogate-ui.js');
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

  // Classic offline bundle: zero type="module", zero modulepreload, zero crossorigin, exact 9 SRI-pinned assets.
  assert.doesNotMatch(html, /<script\b[^>]*type="module"/i, 'index.html must not use type="module"');
  assert.doesNotMatch(html, /<link\b[^>]*rel="modulepreload"/i, 'index.html must not use rel="modulepreload"');
  assert.doesNotMatch(html, /\bcrossorigin\b/i, 'index.html must not set crossorigin (breaks file:// offline zip SRI in Chromium/Edge)');

  // Every script and local stylesheet must carry an exact sha384 SRI integrity hash.
  const refs = [...html.matchAll(/<(?:script|link)\b[^>]+(?:src|href)="([^"]+)"[^>]*>/g)];
  let sriCount = 0;
  let deferScriptCount = 0;
  for (const m of refs) {
    const tag = m[0];
    const target = m[1];
    if (!target.endsWith('.js') && !target.endsWith('.mjs') && !(target.endsWith('.css') && !target.startsWith('../assets/'))) continue;
    const integrity = (tag.match(/integrity="(sha384-[A-Za-z0-9+/=]+)"/) || [])[1];
    assert.ok(integrity, `Missing sha384 SRI on ${target}`);
    assert.doesNotMatch(tag, /crossorigin/i, `Unexpected crossorigin attribute on ${target}`);
    const resolved = join(root, 'site/interrogate', target);
    assert.ok(existsSync(resolved), `Missing asset ${resolved}`);
    const actual = 'sha384-' + createHash('sha384').update(readFileSync(resolved)).digest('base64');
    assert.equal(integrity, actual, `SRI mismatch for ${target}`);
    sriCount += 1;
    if (tag.startsWith('<script') && !target.startsWith('../assets/')) {
      assert.match(tag, /\bdefer\b/, `Expected defer on local script ${target}`);
      deferScriptCount += 1;
    }
  }
  assert.equal(sriCount, 9, 'Expected 9 SRI-pinned assets (../assets/portal-theme.js, interrogate.css, and 7 defer .js scripts)');
  assert.equal(deferScriptCount, 7, 'Expected 7 <script defer> local .js scripts');

  const definedTokens = new Set([...read('site/assets/avd-ops.css').matchAll(/(--[\w-]+):/g)].map((m) => m[1]));

  // Strict DOM, storage, eval, network, and style bans across all site/interrogate assets.
  const interrogateFiles = [
    'site/interrogate/index.html',
    'site/interrogate/interrogate.css',
    'site/interrogate/interrogation-pack-pin.js',
    'site/interrogate/interrogation-pack-data.js',
    'site/interrogate/pricing-catalog-pin.js',
    'site/interrogate/pricing-catalog-data.js',
    'site/interrogate/interrogate-core.js',
    'site/interrogate/workload-plan-core.js',
    'site/interrogate/interrogate-ui.js'
  ];
  for (const f of interrogateFiles) {
    const src = read(f);
    assert.doesNotMatch(src, /[^\x00-\x7e]/, `${f}: ASCII only`);
    assert.doesNotMatch(src, /\b(colour|organis|behaviour|licence|analys(e|ing)\b|catalogue|centre)\w*/i, `${f}: American English`);
    assert.doesNotMatch(src, /innerHTML|outerHTML|insertAdjacentHTML|document\.write|localStorage|sessionStorage|\beval\s*\(|new Function|\bfetch\s*\(|XMLHttpRequest/, `${f}: banned API`);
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
    if (f.endsWith('.js')) {
      assert.match(src.split('\n')[0], /Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft\./, f);
    }
  }
});

test('Wave 1: pack metadata helpers allowlist changeImpact, validate guidance triad, and surface disables[]', () => {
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

test('Wave 2: workload-conformance-transcripts.json parity, roundingVectors, nfcJcsVectors, suppression, overrides egress, Markdown/CSV guards, and Draft202012 schema', async () => {
  const catBytes = readBytes('site/interrogate/pricing-catalog.snapshot.json');
  const catalog = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: SNAPSHOT_WARN_DAYS,
    nowUtc: CATALOG_PRICED_AT_UTC,
    strictLf: true
  });
  const doc = JSON.parse(read('tests/portal/fixtures/workload-conformance-transcripts.json'));

  // 1. roundingVectors (normalizing -0 to 0)
  const normZero = (v) => (Object.is(v, -0) ? 0 : v);
  for (const rv of doc.roundingVectors) {
    const fn = rv.op === 'roundUnitHour' ? wp.roundUnitHour : wp.roundUsd;
    const actual = normZero(fn(rv.input));
    assert.equal(actual, normZero(rv.expected), `roundingVector ${rv.op}(${rv.input})`);
  }

  // 2. nfcJcsVectors (equivalence, planFingerprint visible projection, and NFC collision rejections)
  for (const eqv of doc.nfcJcsVectors.equivalenceVectors) {
    assert.equal(ig.jcsDumps(eqv.inputNfd), eqv.expectedJcs, `${eqv.name} NFD`);
    assert.equal(ig.jcsDumps(eqv.inputNfc), eqv.expectedJcs, `${eqv.name} NFC`);
    assert.equal(await ig.sha256JcsHex(eqv.inputNfd), eqv.expectedSha256, `${eqv.name} sha256 NFD`);
    assert.equal(await ig.sha256JcsHex(eqv.inputNfc), eqv.expectedSha256, `${eqv.name} sha256 NFC`);
  }
  const fpVec = doc.nfcJcsVectors.planFingerprintNfcAndVisibleProjectionVector;
  assert.equal(
    wp.computePlanFingerprint(fpVec.withHiddenSuppressedCohortAndNfd),
    fpVec.expectedFingerprint,
    'hidden suppressed cohort + NFD must match expectedFingerprint'
  );
  assert.equal(
    wp.computePlanFingerprint(fpVec.visibleOnlyWithNfc),
    fpVec.expectedFingerprint,
    'visible NFC projection must match expectedFingerprint'
  );
  for (const col of doc.nfcJcsVectors.rejectedNfcKeyCollisions) {
    assert.throws(() => ig.parseBoundedJson(col.rawJson), (err) => err.name === 'BoundedJsonError', `parseBoundedJson must reject ${col.name}`);
  }

  // 3. All 7 workload conformance cases (w1a..w4b)
  assert.equal(doc.cases.length, 7, 'Expected 7 workload conformance cases');
  const emittedPlans = [];
  for (const c of doc.cases) {
    const actual = wp.buildWorkloadPlan(c.intake, catalog, {
      overrides: c.overrides || null,
      exportMode: c.exportMode || 'public-redacted',
      saltBytes: c.saltHex
    });
    const exp = c.expectedWorkloadPlan;
    assert.equal(actual.planFingerprint, c.expectedFingerprint, `${c.id}: planFingerprint mismatch`);
    assert.equal(actual.planFingerprint, exp.planFingerprint, `${c.id}: expectedWorkloadPlan.planFingerprint mismatch`);
    assert.equal(wp.jcsDumps(actual), wp.jcsDumps(exp), `${c.id}: full JCS parity mismatch`);

    for (let i = 0; i < exp.cohorts.length; i++) {
      for (let j = 0; j < exp.cohorts[i].candidates.length; j++) {
        const ac = actual.cohorts[i].candidates[j];
        const ec = exp.cohorts[i].candidates[j];
        if (typeof ec.recurringMonthlyTco === 'number') {
          assert.ok(Math.abs(ac.recurringMonthlyTco - ec.recurringMonthlyTco) <= 0.01, `${c.id} candidate ${ec.candidateId} TCO parity`);
        }
      }
    }

    const a = c.assertions || {};
    if (a.forPreset) assert.equal(actual.tcoDisclosure.includedForPreset, a.forPreset, c.id);
    if (a.computeMeterName) assert.equal(actual.cohorts[0].candidates[0].costModels.computeMeterName, a.computeMeterName, c.id);
    if (a.expectRiTrapDetected) {
      const avdCand = actual.cohorts[0].candidates.find((cand) => Object.values(cand.costModels?.models || {}).some((m) => m.riTrapDetected === true));
      assert.ok(avdCand, `${c.id}: expected riTrapDetected`);
    }
    if (a.spStatus === 'unavailable') {
      const avdCand = actual.cohorts[0].candidates.find((cand) => cand.target === 'avd-pooled');
      assert.equal(avdCand.costModels.models.sp1y.status, 'unavailable', `${c.id}: US Gov sp1y must fail closed to unavailable`);
    }
    if (a.win365Status === 'partial-quote-required') {
      const w365 = actual.cohorts[0].candidates.find((cand) => cand.target === 'win365-enterprise');
      assert.equal(w365.status, 'partial-quote-required', `${c.id}: US Gov Win365 must fail closed`);
    }
    if (a.hasSuppressedSmallCohorts !== undefined) {
      assert.equal(actual.hasSuppressedSmallCohorts, a.hasSuppressedSmallCohorts, c.id);
      assert.equal(actual.cohorts.length, a.visibleCohortCount, c.id);
    }
    if (a.customOverridesApplied) {
      assert.equal(actual.customOverridesApplied, true, c.id);
      assert.equal(actual.exportable, false, c.id);
      assert.equal(actual.pricingBasis, 'local-override', c.id);
      if (a.dollarsStripped) {
        assert.equal(actual.estateSummary, undefined, `${c.id}: estateSummary must be stripped`);
        assert.equal(actual.cohorts[0].candidates[0].costModels, undefined, `${c.id}: costModels must be stripped`);
        assert.equal(actual.cohorts[0].candidates[0].costBreakdown, undefined, `${c.id}: costBreakdown must be stripped`);
        assert.equal(actual.cohorts[0].candidates[0].recurringMonthlyTco, undefined, `${c.id}: recurringMonthlyTco must be stripped`);
      } else {
        assert.ok(actual.estateSummary !== undefined, `${c.id}: local-attach retains estateSummary`);
        assert.throws(() => wp.enforceExportPolicy(actual, 'public-redacted'), (err) => err.name === 'OverrideEgressError');
        assert.throws(() => wp.renderWorkloadPlanMarkdown(actual), (err) => err.name === 'OverrideEgressError');
        assert.throws(() => wp.renderWorkloadPlanCsv(actual), (err) => err.name === 'OverrideEgressError');
      }
    }

    // Raw-HTML-free Markdown & neutralized CSV assertions on every emitted plan
    const md = wp.renderWorkloadPlanMarkdown(actual, { allowLocalAttach: actual.exportMode === 'local-attach' });
    assert.doesNotMatch(md, /<[a-z!/]/i, `${c.id}: Markdown must contain zero raw HTML tags`);
    assert.doesNotMatch(md, /!\[[^\]]*\]\(/, `${c.id}: Markdown must contain zero images`);
    const csv = wp.renderWorkloadPlanCsv(actual, { allowLocalAttach: actual.exportMode === 'local-attach' });
    assert.ok(csv.includes('CohortId,PersonaId,'), c.id);

    emittedPlans.push({ id: c.id, plan: actual });
  }

  // Escaping and CSV formula neutralization unit guards
  const evilPlan = JSON.parse(JSON.stringify(emittedPlans[0].plan));
  evilPlan.cohorts[0].cohortId = '=cmd|bad<script>alert(1)</script>[x](https://evil.example)';
  const evilMd = wp.renderWorkloadPlanMarkdown(evilPlan);
  assert.doesNotMatch(evilMd, /<script>/i);
  assert.match(evilMd, /&lt;script&gt;alert\(1\)&lt;\/script&gt;/);
  assert.equal(wp.neutralizeCsvCell('=1+1'), '"\'=1+1"');
  assert.equal(wp.neutralizeCsvCell(' +SUM(A1)'), '"\' +SUM(A1)"');
  assert.equal(wp.neutralizeCsvCell('\t@cmd'), '"\'\t@cmd"');
  assert.equal(wp.neutralizeCsvCell('-2+3'), '"\'-2+3"');
  assert.equal(wp.neutralizeCsvCell('|calc'), '"\'|calc"');

  // 4. Draft202012Validator validation of all emitted workload-plan-core.js outputs against contracts/workload-plan.schema.json
  const pyBin = process.platform === 'win32' ? 'py' : 'python3';
  const pyArgs = process.platform === 'win32' ? ['-3', '-c'] : ['-c'];
  const pyScript = [
    'import json, sys, jsonschema',
    'schema = json.loads(open(sys.argv[1], encoding="utf-8").read())',
    'plans = json.loads(sys.stdin.read())',
    'v = jsonschema.Draft202012Validator(schema)',
    '[v.validate(item["plan"]) for item in plans]',
    'print(f"validated {len(plans)} emitted plans")'
  ].join('\n');
  const proc = spawnSync(pyBin, [...pyArgs, pyScript, join(root, 'contracts/workload-plan.schema.json')], {
    input: JSON.stringify(emittedPlans),
    encoding: 'utf8'
  });
  assert.equal(proc.status, 0, `Draft202012Validator failed: ${proc.stderr || proc.stdout}`);
  assert.match(proc.stdout, /validated 7 emitted plans/);
});

test('Wave 2: interrogate-ui.js enforces textContent-only DOM updates and pagehide/pageshow volatile state scrubbing', () => {
  const uiSrc = read('site/interrogate/interrogate-ui.js');
  assert.match(uiSrc, /\.textContent\s*=/);
  assert.doesNotMatch(uiSrc, /innerHTML|outerHTML|insertAdjacentHTML|document\.write/);
  assert.match(uiSrc, /addEventListener\(\s*'pagehide'\s*,\s*wipeVolatileState\s*\)/);
  assert.match(uiSrc, /addEventListener\(\s*'pageshow'/);

  // Execute interrogate-ui.js in a minimal DOM sandbox and fire pagehide + pageshow(persisted:true)
  const makeNode = (id) => ({
    id,
    value: 'dirty',
    textContent: 'dirty',
    disabled: false,
    className: '',
    firstChild: null,
    children: [],
    classList: {
      hidden: false,
      add(cls) { if (cls === 'hidden') this.hidden = true; },
      remove(cls) { if (cls === 'hidden') this.hidden = false; }
    },
    appendChild(child) { this.children.push(child); this.firstChild = this.children[0] || null; },
    removeChild(child) {
      const idx = this.children.indexOf(child);
      if (idx >= 0) this.children.splice(idx, 1);
      this.firstChild = this.children[0] || null;
    },
    addEventListener() {},
    querySelectorAll() { return []; }
  });

  const nodes = new Map();
  for (const id of [
    'c11-file', 'overrides-file', 'preload-summary', 'conflict-host', 'question-host', 'summary-host',
    'workload-plan-preview', 'c11-error', 'overrides-status', 'export-status', 'preflight-status',
    'workspace', 'download-bundle', 'download-intake', 'download-md',
    'download-workload-plan', 'download-workload-md', 'download-workload-csv', 'pack-status'
  ]) {
    nodes.set(id, makeNode(id));
  }
  nodes.get('preload-summary').appendChild(makeNode('child'));

  const listeners = {};
  const ctx = vm.createContext({
    TextEncoder,
    TextDecoder,
    Uint8Array,
    Set,
    Map,
    Date,
    Math,
    JSON,
    Object,
    Array,
    Number,
    String,
    Boolean,
    Error,
    setTimeout,
    URL: { createObjectURL: () => 'blob:x', revokeObjectURL: () => {} },
    InterrogationPackPin: require('../../site/interrogate/interrogation-pack-pin.js'),
    InterrogationPackData: require('../../site/interrogate/interrogation-pack-data.js'),
    PricingCatalogPin: require('../../site/interrogate/pricing-catalog-pin.js'),
    PricingCatalogData: require('../../site/interrogate/pricing-catalog-data.js'),
    InterrogateCore: ig,
    WorkloadPlanCore: wp,
    document: {
      getElementById: (id) => nodes.get(id) || null,
      createElement: (tag) => makeNode(tag),
      body: makeNode('body')
    },
    window: {
      addEventListener(type, fn) {
        listeners[type] = listeners[type] || [];
        listeners[type].push(fn);
      }
    }
  });
  ctx.globalThis = ctx;
  vm.runInContext(uiSrc, ctx);

  assert.ok(listeners.pagehide && listeners.pagehide.length >= 1, 'pagehide listener must be registered');
  assert.ok(listeners.pageshow && listeners.pageshow.length >= 1, 'pageshow listener must be registered');

  // Dirty fields before triggering pagehide
  nodes.get('c11-file').value = 'C:\\fake\\facts.json';
  nodes.get('overrides-file').value = 'C:\\fake\\overrides.json';
  nodes.get('workload-plan-preview').textContent = 'sensitive preview';
  nodes.get('workspace').classList.hidden = false;
  nodes.get('download-workload-plan').disabled = false;

  listeners.pagehide[0]();
  assert.equal(nodes.get('c11-file').value, '');
  assert.equal(nodes.get('overrides-file').value, '');
  assert.equal(nodes.get('workload-plan-preview').textContent, '');
  assert.equal(nodes.get('preload-summary').children.length, 0);
  assert.equal(nodes.get('workspace').classList.hidden, true);
  assert.equal(nodes.get('download-workload-plan').disabled, true);

  // Re-dirty and verify pageshow({ persisted: true }) also scrubs
  nodes.get('overrides-file').value = 'dirty-again';
  nodes.get('workload-plan-preview').textContent = 'dirty-preview';
  listeners.pageshow[0]({ persisted: true });
  assert.equal(nodes.get('overrides-file').value, '');
  assert.equal(nodes.get('workload-plan-preview').textContent, '');
});

test('PR #230 review regressions: full override redaction, k >= 10 floor, override pricing, stale fail-closed, osFamily, and UI invalidation', async () => {
  const catBytes = readBytes('site/interrogate/pricing-catalog.snapshot.json');
  const wpFixtures = JSON.parse(read('tests/portal/fixtures/workload-conformance-transcripts.json'));
  const catalog = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: SNAPSHOT_WARN_DAYS,
    nowUtc: CATALOG_PRICED_AT_UTC,
    strictLf: true
  });

  // 1. Full override dollar redaction: w4a has zero leaked dollar keys or prose amounts.
  const w4a = wpFixtures.cases.find((c) => c.id === 'w4a-custom-overrides-public-redacted');
  const w4aPlan = wp.buildWorkloadPlan(w4a.intake, catalog, {
    overrides: w4a.overrides,
    exportMode: 'public-redacted',
    saltBytes: w4a.saltHex
  });
  assert.equal(wp.hasExactOverrideDollars(w4aPlan), false);
  const forbiddenOverrideKeys = new Set([
    'costPerGoodUserHour',
    'costPerModeledUserHour',
    'deltaMonthlyUsd',
    'breakEvenPerUnitUsd',
    'monthlyCostUsd',
    'floorDeltaUsd',
    'effectiveHourlyUsd',
    'commitmentHourlyUsd',
    'partialMinActiveCommitmentMonthlyUsd',
    'quoteRequiredAlternatives'
  ]);
  const walkKeys = (node) => {
    if (Array.isArray(node)) { node.forEach(walkKeys); return; }
    if (node && typeof node === 'object') {
      for (const [k, v] of Object.entries(node)) {
        assert.equal(forbiddenOverrideKeys.has(k), false, `w4a leaked dollar key "${k}"`);
        if (k === 'runnerUpSimplicityCallouts') assert.deepEqual(v, []);
        walkKeys(v);
      }
    }
  };
  walkKeys(w4aPlan);
  for (const probe of [
    { costPerGoodUserHour: 0.03 },
    { costPerModeledUserHour: 0.04 },
    { deltaMonthlyUsd: 12.0 },
    { breakEvenPerUnitUsd: 33.0 },
    { monthlyCostUsd: 18.1 },
    { floorDeltaUsd: 4.5 },
    { effectiveHourlyUsd: 0.25 },
    { commitmentHourlyUsd: 0.18 },
    { partialMinActiveCommitmentMonthlyUsd: 90.0 },
    { callout: 'Costs +$12.00/mo more' },
    { guidance: 'Wins if <= $33.00/user/mo' }
  ]) {
    assert.equal(wp.hasExactOverrideDollars(probe), true, `expected detection for ${JSON.stringify(probe)}`);
  }

  // 2. k >= 10 privacy floor strictly enforced.
  assert.throws(() => wp.applyKAnonymityAndComplementarySuppression([{ userCount: 5 }], 9), RangeError);
  assert.throws(() => wp.applyKAnonymityAndComplementarySuppression([{ userCount: 5 }], 1), RangeError);
  assert.throws(() => wp.buildWorkloadPlan(wpFixtures.cases[0].intake, catalog, { kAnonymity: 1 }), RangeError);
  assert.throws(() => wp.buildWorkloadPlan(wpFixtures.cases[0].intake, catalog, { kAnonymity: 9 }), RangeError);

  // 3. Valid overrides actually change computed TCOs; invalid overrides rejected.
  const baseIntake = wpFixtures.cases[0].intake;
  const baseline = wp.buildWorkloadPlan(baseIntake, catalog, {
    exportMode: 'local-attach',
    saltBytes: wpFixtures.cases[0].saltHex
  });
  const customOverrides = {
    schema: 'avd-pricing-overrides/v1',
    exportable: false,
    vmRates: {
      'commercial:centralus:Standard_D4as_v6': {
        ahbHourly: { value: 0.05, billingUnit: 'perHour', priceSemantics: 'hourly' }
      }
    },
    windows365Monthly: {
      'commercial:enterprise:4vcpu_16gb_128gb': { value: 25, billingUnit: 'perMonth', priceSemantics: 'monthly' }
    },
    hybridAndLocal: {
      avdHybridUserFeeMonthly: { value: 8, billingUnit: 'perMonth', priceSemantics: 'monthly' }
    },
    physicalPcBaseline: {
      deviceCostUsd: 1200,
      refreshMonths: 36,
      supportMonthlyUsd: 15
    }
  };
  const parsedOv = wp.parsePricingOverrides(JSON.stringify(customOverrides));
  const overridden = wp.buildWorkloadPlan(baseIntake, catalog, {
    overrides: parsedOv,
    exportMode: 'local-attach',
    saltBytes: wpFixtures.cases[0].saltHex
  });
  const baseD4 = baseline.cohorts[0].candidates.find((c) => c.candidateId === 'avd-pooled:Standard_D4as_v6');
  const ovD4 = overridden.cohorts[0].candidates.find((c) => c.candidateId === 'avd-pooled:Standard_D4as_v6');
  assert.ok(baseD4 && ovD4 && ovD4.recurringMonthlyTco < baseD4.recurringMonthlyTco, 'vmRates override must lower D4as_v6 TCO');
  const ovW365 = overridden.cohorts[0].candidates.find((c) => c.target === 'win365-enterprise');
  assert.equal(ovW365.recurringMonthlyTco, 25 * 40);
  const ovHybrid = overridden.cohorts[0].candidates.find((c) => c.target === 'avd-hybrid');
  assert.equal(ovHybrid.status, 'priced');
  assert.equal(ovHybrid.recurringMonthlyTco, 8 * 40);
  const ovPc = overridden.cohorts[0].candidates.find((c) => c.target === 'retain-physical-pc');
  assert.equal(ovPc.status, 'priced');
  assert.ok(ovPc.recurringMonthlyTco > 0);
  assert.throws(() => wp.parsePricingOverrides(JSON.stringify({ schema: 'avd-pricing-overrides/v1', exportable: true })), wp.PricingError);
  assert.throws(() => wp.parsePricingOverrides(JSON.stringify({ schema: 'avd-pricing-overrides/v1', exportable: false, badKey: 1 })), wp.PricingError);
  assert.throws(() => wp.parsePricingOverrides(JSON.stringify({
    schema: 'avd-pricing-overrides/v1',
    exportable: false,
    vmRates: { 'commercial:centralus:Standard_D4as_v6': { ahbHourly: { value: -1, billingUnit: 'perHour', priceSemantics: 'hourly' } } }
  })), wp.PricingError);

  // Validate overridden local-attach plan and stale plan against Draft202012Validator.
  const day31 = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: 30,
    nowUtc: '2027-01-28T00:00:01Z',
    strictStale: false
  });
  const stalePlan = wp.buildWorkloadPlan(baseIntake, day31, {
    exportMode: 'public-redacted',
    saltBytes: wpFixtures.cases[0].saltHex
  });
  const pyExe = process.platform === 'win32' ? 'py' : 'python3';
  const pyArgs = process.platform === 'win32' ? ['-3', '-c'] : ['-c'];
  const valProc = spawnSync(
    pyExe,
    [
      ...pyArgs,
      'import json, sys, jsonschema; s=json.load(open(sys.argv[1], encoding="utf-8")); v=jsonschema.Draft202012Validator(s); [v.validate(p) for p in json.loads(sys.stdin.read())]; print("OK")',
      join(root, 'contracts/workload-plan.schema.json')
    ],
    { input: JSON.stringify([w4aPlan, overridden, stalePlan]), encoding: 'utf8' }
  );
  assert.equal(valProc.status, 0, `Draft202012Validator failed: ${valProc.stderr || valProc.stdout}`);

  // 4. Canonical osFamily normalization ('windows-server' / 'windows-client').
  assert.equal(wp.normalizeOsFamily('windows-server'), 'server');
  assert.equal(wp.normalizeOsFamily('windows-client'), 'client');
  const srvRes = wp.stage1EliminateTargets({ osFamily: 'windows-server', identityLane: 'entra-id' }, { cloudEnv: 'commercial' });
  assert.equal(srvRes.feasible.some((t) => wp.WIN365_TARGETS.has(t)), false);
  assert.equal(srvRes.feasible.includes('avd-hybrid'), false);
  assert.ok(srvRes.eliminated.some((e) => e.ruleId === 'win365-single-session-only'));
  assert.ok(srvRes.eliminated.some((e) => e.ruleId === 'avd-hybrid-no-entra-only-server'));
  const cliMultiRes = wp.stage1EliminateTargets({ osFamily: 'windows-client', multiSessionRequired: true }, { cloudEnv: 'commercial' });
  assert.equal(cliMultiRes.feasible.includes('avd-hybrid'), false);
  assert.ok(cliMultiRes.eliminated.some((e) => e.ruleId === 'avd-hybrid-no-client-multisession'));

  // 5. UI invalidates stale workload plan & downloads when overrides are replaced or cleared.
  const uiSrc = read('site/interrogate/interrogate-ui.js');
  const eventMap = new Map();
  const makeUiNode = (id) => ({
    id,
    value: '',
    textContent: '',
    disabled: false,
    checked: false,
    className: '',
    firstChild: null,
    children: [],
    classList: {
      hidden: false,
      add(cls) { if (cls === 'hidden') this.hidden = true; },
      remove(cls) { if (cls === 'hidden') this.hidden = false; }
    },
    appendChild(child) { this.children.push(child); this.firstChild = this.children[0] || null; },
    removeChild(child) {
      const idx = this.children.indexOf(child);
      if (idx >= 0) this.children.splice(idx, 1);
      this.firstChild = this.children[0] || null;
    },
    addEventListener(type, fn) {
      const key = `${id}:${type}`;
      eventMap.set(key, fn);
    },
    querySelectorAll() { return []; }
  });
  const uiNodes = new Map();
  for (const id of [
    'c11-file', 'overrides-file', 'clear-overrides', 'build-bundle', 'preload-summary',
    'conflict-host', 'question-host', 'summary-host', 'workload-plan-preview',
    'c11-error', 'overrides-status', 'export-status', 'preflight-status',
    'workspace', 'download-bundle', 'download-intake', 'download-md',
    'download-workload-plan', 'download-workload-md', 'download-workload-csv', 'pack-status'
  ]) {
    uiNodes.set(id, makeUiNode(id));
  }
  const uiCtx = vm.createContext({
    TextEncoder, TextDecoder, Uint8Array, Set, Map, Date, Math, JSON, Object, Array, Number, String, Boolean, Error,
    setTimeout,
    URL: { createObjectURL: () => 'blob:x', revokeObjectURL: () => {} },
    InterrogationPackPin: require('../../site/interrogate/interrogation-pack-pin.js'),
    InterrogationPackData: require('../../site/interrogate/interrogation-pack-data.js'),
    PricingCatalogPin: require('../../site/interrogate/pricing-catalog-pin.js'),
    PricingCatalogData: require('../../site/interrogate/pricing-catalog-data.js'),
    InterrogateCore: ig,
    WorkloadPlanCore: wp,
    document: {
      getElementById: (id) => uiNodes.get(id) || null,
      createElement: (tag) => makeUiNode(tag),
      body: makeUiNode('body')
    },
    window: { addEventListener() {} }
  });
  uiCtx.globalThis = uiCtx;
  vm.runInContext(uiSrc, uiCtx);
  await new Promise((r) => setTimeout(r, 25));

  // Build initial plan
  await eventMap.get('build-bundle:click')();
  assert.ok(uiNodes.get('workload-plan-preview').textContent.length > 0);
  assert.equal(uiNodes.get('download-workload-plan').disabled, false);

  // Loading replacement overrides invalidates previous workload plan and disables workload downloads.
  const ovBytes = new TextEncoder().encode(JSON.stringify(customOverrides));
  await eventMap.get('overrides-file:change')({
    target: { files: [{ arrayBuffer: async () => ovBytes.buffer.slice(ovBytes.byteOffset, ovBytes.byteOffset + ovBytes.byteLength) }] }
  });
  assert.equal(uiNodes.get('workload-plan-preview').textContent, '');
  assert.equal(uiNodes.get('download-workload-plan').disabled, true);
  assert.equal(uiNodes.get('download-workload-md').disabled, true);
  assert.equal(uiNodes.get('download-workload-csv').disabled, true);
  assert.match(uiNodes.get('overrides-status').textContent, /Previous workload plan invalidated/);

  // Rebuild, then clear overrides -> invalidates again.
  await eventMap.get('build-bundle:click')();
  assert.equal(uiNodes.get('download-workload-plan').disabled, false);
  eventMap.get('clear-overrides:click')();
  assert.equal(uiNodes.get('workload-plan-preview').textContent, '');
  assert.equal(uiNodes.get('download-workload-plan').disabled, true);
  assert.equal(uiNodes.get('download-workload-md').disabled, true);
  assert.equal(uiNodes.get('download-workload-csv').disabled, true);
});

test('PR #230 follow-up regressions: meter-key unit/semantics, Stage 3 UX-gate exclusion, post-override tcoDisclosure, recursive dollar scrub, and preflight region guard', async () => {
  // 1. Key-specific billingUnit/priceSemantics enforcement on avd-pricing-overrides/v1
  const badOverrides = [
    {
      schema: 'avd-pricing-overrides/v1',
      exportable: false,
      vmRates: { 'commercial:centralus:Standard_D4as_v6': { ahbHourly: { value: 1, billingUnit: 'perMonth', priceSemantics: 'monthly' } } }
    },
    {
      schema: 'avd-pricing-overrides/v1',
      exportable: false,
      vmRates: { 'commercial:centralus:Standard_D4as_v6': { ri1yTotal: { value: 500, billingUnit: 'perHour', priceSemantics: 'hourly' } } }
    },
    {
      schema: 'avd-pricing-overrides/v1',
      exportable: false,
      windows365Monthly: { 'commercial:enterprise:4vcpu_16gb_128gb': { value: 30, billingUnit: 'perHour', priceSemantics: 'hourly' } }
    },
    {
      schema: 'avd-pricing-overrides/v1',
      exportable: false,
      hybridAndLocal: { arcWsPaygHourly: { value: 1, billingUnit: 'perMonth', priceSemantics: 'monthly' } }
    },
    {
      schema: 'avd-pricing-overrides/v1',
      exportable: false,
      licensingDeltaMonthly: { 'knowledge-worker': { value: 12, billingUnit: 'perHour', priceSemantics: 'hourly' } }
    }
  ];
  for (const ov of badOverrides) {
    assert.throws(() => wp.parsePricingOverrides(JSON.stringify(ov)), wp.PricingError);
  }
  const goodOv = wp.parsePricingOverrides(JSON.stringify({
    schema: 'avd-pricing-overrides/v1',
    exportable: false,
    vmRates: {
      'commercial:centralus:Standard_D4as_v6': {
        ahbHourly: { value: 0.05, billingUnit: 'perHour', priceSemantics: 'hourly' },
        ri1yTotal: { value: 400, billingUnit: 'perTermUpfront', priceSemantics: 'upfront-total' }
      }
    },
    windows365Monthly: { 'commercial:enterprise:4vcpu_16gb_128gb': { value: 25, billingUnit: 'perMonth', priceSemantics: 'monthly' } },
    hybridAndLocal: {
      arcWsPaygHourly: { value: 0.1, billingUnit: 'perHour', priceSemantics: 'hourly' },
      avdHybridUserFeeMonthly: { value: 8, billingUnit: 'perMonth', priceSemantics: 'monthly' }
    },
    licensingDeltaMonthly: { default: { value: 6, billingUnit: 'perMonth', priceSemantics: 'monthly' } },
    physicalPcBaseline: { deviceCostUsd: 1200, refreshMonths: 36, supportMonthlyUsd: 15 }
  }));
  assert.equal(goodOv.schema, 'avd-pricing-overrides/v1');

  // 2. Stage 3 excludes UX-blocked candidates from Pareto frontier & primary selection
  const blockedCand = {
    candidateId: 'avd-pooled:Standard_D4as_v5',
    target: 'avd-pooled',
    status: 'priced',
    opsOverheadTier: 'azure-iaas-managed',
    uxIsolationFitRank: 1,
    sovereignFitRank: 1,
    sizing: { sku: 'Standard_D4as_v5', densityBasis: 'prior' },
    recurringMonthlyTco: 100,
    uxGate: {
      uxGateBlocked: true,
      uxBlockReasons: ['memory-tight'],
      remediationActions: ['Increase RAM headroom'],
      downsizeStatus: 'deferred-pending-ux-fix'
    }
  };
  const unblockedCand = {
    candidateId: 'avd-pooled:Standard_D8as_v5',
    target: 'avd-pooled',
    status: 'priced',
    opsOverheadTier: 'azure-iaas-managed',
    uxIsolationFitRank: 1,
    sovereignFitRank: 1,
    sizing: { sku: 'Standard_D8as_v5', densityBasis: 'prior' },
    recurringMonthlyTco: 180,
    uxGate: {
      uxGateBlocked: false,
      uxBlockReasons: [],
      remediationActions: [],
      downsizeStatus: 'allowed'
    }
  };
  const rec = wp.selectStage3ParetoAndRecommendation([blockedCand, unblockedCand], { userCount: 20 });
  assert.equal(rec.primaryCandidateId, 'avd-pooled:Standard_D8as_v5');
  assert.equal(rec.primaryStatus, 'priced');
  assert.equal(blockedCand.isParetoOptimal, false);
  assert.equal(unblockedCand.isParetoOptimal, true);
  assert.ok(rec.runnerUpCandidateIds.includes('avd-pooled:Standard_D4as_v5'));

  const recAllBlocked = wp.selectStage3ParetoAndRecommendation([JSON.parse(JSON.stringify(blockedCand))], { userCount: 20 });
  assert.equal(recAllBlocked.primaryCandidateId, null);
  assert.equal(recAllBlocked.primaryStatus, 'quote-required-only');
  assert.equal(recAllBlocked.rationale, 'deferred-pending-ux-fix');
  assert.deepEqual(recAllBlocked.runnerUpCandidateIds, ['avd-pooled:Standard_D4as_v5']);
  assert.deepEqual(recAllBlocked.quoteRequiredAlternatives, []);

  // 3. tcoDisclosure flags derive from post-override cohorts (not pre-override visibleInputs)
  const catBytes = readBytes('site/interrogate/pricing-catalog.snapshot.json');
  const catalog = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: SNAPSHOT_WARN_DAYS,
    nowUtc: CATALOG_PRICED_AT_UTC,
    strictLf: true
  });
  const wpFixtures = JSON.parse(read('tests/portal/fixtures/workload-conformance-transcripts.json'));
  const baseIntake = JSON.parse(JSON.stringify(wpFixtures.cases[0].intake));
  baseIntake.cohorts[0].physicalPcBaseline = null;
  baseIntake.cohorts[0].licensingDeltaPerUserMonthly = 0;
  const ovPlan = wp.buildWorkloadPlan(baseIntake, catalog, {
    overrides: goodOv,
    exportMode: 'public-redacted',
    saltBytes: wpFixtures.cases[0].saltHex
  });
  assert.equal(ovPlan.tcoDisclosure.includedPhysicalPcBaseline, true);
  assert.equal(ovPlan.tcoDisclosure.includedLicensingLayer, true);

  // 4. Recursive $-prose scrubbing across arbitrary string fields
  const leaky = {
    schema: 'avd-workload-plan/v1',
    exportMode: 'local-attach',
    exportable: false,
    customOverridesApplied: true,
    pricingBasis: 'local-override',
    pricingCatalogSha256: `sha256:${CATALOG_SHA256}`,
    pricedAtUtc: CATALOG_PRICED_AT_UTC,
    stalePriceSnapshot: false,
    hasSuppressedSmallCohorts: false,
    cloudEnvironment: 'commercial',
    region: 'centralus',
    inputConfidence: 'observed',
    tcoDisclosure: ovPlan.tcoDisclosure,
    cohorts: [{
      cohortId: 'ab12cd34',
      personaId: 'knowledge-worker',
      inputConfidence: 'observed',
      regionalCapacityStatus: 'available',
      eliminatedTargets: [{ target: 'win365-enterprise', stage: 'entitlement', ruleId: 'r1', citationId: 'c1', reason: 'Quoted $42.50/user/mo exceeds target' }],
      candidates: [],
      recommendation: { primaryCandidateId: null, primaryStatus: 'quote-required-only', rationale: 'Custom quote $9,999.00/mo withheld', runnerUpCandidateIds: [], runnerUpSimplicityCallouts: [] },
      handoff: { type: 'retain-local', recordRef: 'retain/ab12cd34.json', reason: 'quote-required-only' }
    }]
  };
  assert.equal(wp.hasExactOverrideDollars(leaky), true);
  const scrubbed = wp.stripOverrideDollars(leaky);
  assert.equal(wp.hasExactOverrideDollars(scrubbed), false);
  assert.ok(!scrubbed.cohorts[0].eliminatedTargets[0].reason.includes('$42.50'));
  assert.ok(scrubbed.cohorts[0].eliminatedTargets[0].reason.includes('[omitted-override-amount]'));
  assert.ok(!scrubbed.cohorts[0].recommendation.rationale.includes('$9,999.00'));

  // 5. getTargetRegionSpec rejects cloud prefix disagreeing with Step 0 preflight
  assert.deepEqual(ui.getTargetRegionSpec('commercial:eastus2', { cloud: 'commercial' }), {
    cloudKey: 'commercial',
    region: 'eastus2',
    cloudEnvironment: 'commercial'
  });
  assert.deepEqual(ui.getTargetRegionSpec('usgov:usgovvirginia', { cloud: 'usgov' }), {
    cloudKey: 'usgov',
    region: 'usgovvirginia',
    cloudEnvironment: 'gcch'
  });
  assert.throws(
    () => ui.getTargetRegionSpec('usgov:usgovvirginia', { cloud: 'commercial' }),
    /does not match Step 0 preflight cloud/
  );
  assert.throws(
    () => ui.getTargetRegionSpec('commercial:eastus2', { cloud: 'usgov' }),
    /does not match Step 0 preflight cloud/
  );
});

test('PR #547 engine parity regressions: EXACT_DOLLAR_KEYS, case-folded ps*, ANF hourly x730, nz_leaked, partial commitment uplift, AHUB fail-closed, v1/v2 storage, and residual disclosures', async () => {
  const catBytes = readBytes('site/interrogate/pricing-catalog.snapshot.json');
  const catalog = await ig.verifyAndParseCatalog(new Uint8Array(catBytes), CATALOG_SHA256, {
    expectedBytes: CATALOG_BYTES,
    expectedPricedAtUtc: CATALOG_PRICED_AT_UTC,
    snapshotWarnDays: SNAPSHOT_WARN_DAYS,
    nowUtc: CATALOG_PRICED_AT_UTC,
    strictLf: true
  });
  const central = wp.getRegionData(catalog, 'commercial', 'centralus');

  // 1. EXACT_DOLLAR_KEYS includes breakEvenUtilizationPct and forStandingAllocatedInfo
  for (const key of ['breakEvenUtilizationPct', 'forStandingAllocatedInfo']) {
    const probe = { schema: 'avd-workload-plan/v1', exportable: false, customOverridesApplied: true, [key]: 42.5 };
    assert.equal(wp.hasExactOverrideDollars(probe), true, `hasExactOverrideDollars must flag ${key}`);
    const stripped = wp.stripOverrideDollars(probe);
    assert.equal(Object.prototype.hasOwnProperty.call(stripped, key), false, `stripOverrideDollars must strip ${key}`);
  }

  // 2. Case-folded ps* reserved key rejection in parseBoundedJson
  for (const badKey of ['psComputerName', 'pScustom', 'PSVersionTable']) {
    assert.throws(
      () => ig.parseBoundedJson(JSON.stringify({ [badKey]: 'x' })),
      (err) => err.name === 'BoundedJsonError',
      `parseBoundedJson must reject ${badKey}`
    );
  }

  // 3. ANF hourly x 730 ($604.00/mo for 4 TiB centralus ANF Standard) + Layer C floor delta dedup
  const anfTier = wp.selectStorageTier(0, 0, 0, central.profileStorage, { preferFederalAnfFloor: true });
  const anfEval = anfTier.evaluatedTiers.find((t) => t.tier === 'anf:standard');
  assert.equal(anfEval.monthlyCostUsd, 604.0);
  assert.equal(anfEval.hoursPerMonthBasis, 730);
  const for0 = wp.computeForStandingLandingZone('ent_full_q4_e5_anf', central, { allocatedAnfGiB: 0 });
  const for1024 = wp.computeForStandingLandingZone('ent_full_q4_e5_anf', central, { allocatedAnfGiB: 1024 });
  const for4096 = wp.computeForStandingLandingZone('ent_full_q4_e5_anf', central, { allocatedAnfGiB: 4096 });
  assert.equal(for0.components.anfPoolFloor, 604.0);
  assert.equal(for1024.components.anfPoolFloor, 453.0);
  assert.equal(for4096.components.anfPoolFloor, 0.0);

  // 4. nz_leaked ($95.00/mo, sentinelIncluded: false, publicIpStatic, fixedMiscBase: 1.70), no hardcoded Defender fallback, NAT publicIpStatic
  const nzLeaked = wp.computeForStandingLandingZone('nz_leaked', central);
  assert.equal(nzLeaked.status, 'priced');
  assert.equal(nzLeaked.monthlyUsd, 95.0);
  assert.equal(nzLeaked.sentinelIncluded, false);
  assert.equal(nzLeaked.fixedMiscMonthlyUsd, 1.7);
  assert.equal(nzLeaked.components.fixedMiscBase, 1.7);
  assert.ok(nzLeaked.components.publicIpStatic > 0);
  const regionMissingMdatp = JSON.parse(JSON.stringify(central));
  delete regionMissingMdatp.networkAndStanding.defenderForServersP2MdatpHourly;
  const entMissingDef = wp.computeForStandingLandingZone('ent_std_q4_e5', regionMissingMdatp);
  assert.equal(entMissingDef.status, 'unavailable');
  assert.ok(entMissingDef.missingMeters.includes('defenderForServersP2MdatpHourly'));
  const entNat = wp.computeForStandingLandingZone('ent_std_q3_floor', central, { defaultRouting: 'nat' });
  assert.equal(entNat.status, 'priced');
  assert.ok(entNat.components.publicIpStatic > 0);

  // 5. Non-AHUB partialMinActiveCommitment Windows OS uplift + rate-inversion guard
  const synthVm = {
    ahbHourly: { value: 0.1, billingUnit: 'perHour', priceSemantics: 'hourly' },
    windowsPaygHourly: { value: 0.15, billingUnit: 'perHour', priceSemantics: 'hourly' },
    sp1yHourly: { value: 0.06, billingUnit: 'perHour', priceSemantics: 'hourly' },
    sp3yHourly: { value: 0.04, billingUnit: 'perHour', priceSemantics: 'hourly' },
    ri1yTotal: { value: 438.0, billingUnit: 'perTermUpfront', priceSemantics: 'upfront-total' },
    ri3yTotal: { value: 876.0, billingUnit: 'perTermUpfront', priceSemantics: 'upfront-total' }
  };
  const nonAhub = wp.computeFiveModels(synthVm, 2, 1000, { ahubEligibleAttested: false, minActiveHosts: 1 });
  // floorHours=730, floorActiveHours=730, delta=0.05 -> partialBase=730*0.06+730*0.05=80.30; burst=270*0.15=40.50 -> 120.80
  assert.equal(nonAhub.models.sp1y.partialMinActiveCommitmentMonthlyUsd, 120.8);
  const invertedVm = {
    ...synthVm,
    windowsPaygHourly: { value: 0.08, billingUnit: 'perHour', priceSemantics: 'hourly' }
  };
  const inverted = wp.computeFiveModels(invertedVm, 2, 1000, { ahubEligibleAttested: false, minActiveHosts: 1 });
  assert.equal(inverted.models.sp1y.status, 'unavailable');
  assert.equal(inverted.models.sp1y.reason, 'rate-inversion');

  // 6. extractInterrogationRateSnapshot centralus windowsPaygHourly + eastus fail-closed vs explicit ahubEligibleAttested: true
  const defaultSnap = wp.extractInterrogationRateSnapshot(catalog);
  assert.equal(defaultSnap.vmRateMeterName, 'windowsPaygHourly');
  assert.equal(defaultSnap.d8adsV5HourlyUsd, 0.834);
  assert.equal(defaultSnap.d4adsV5ProxyHourlyUsd, 0.417);
  const eastusSnap = wp.extractInterrogationRateSnapshot(catalog, 'commercial:eastus');
  assert.equal(eastusSnap.vmRateMeterName, 'windowsPaygHourly');
  assert.equal(eastusSnap.d8adsV5HourlyUsd, null);
  assert.equal(eastusSnap.d4adsV5ProxyHourlyUsd, null);
  const ahubSnap = wp.extractInterrogationRateSnapshot(catalog, null, { ahubEligibleAttested: true });
  assert.equal(ahubSnap.vmRateMeterName, 'ahbHourly');
  assert.equal(ahubSnap.d8adsV5HourlyUsd, 0.466);
  assert.equal(ahubSnap.d4adsV5ProxyHourlyUsd, 0.233);

  // 7. stormArrivalFactor, Files v1 multi-share floor, Files v2 peak billing / smbMetadataCaching / sharding
  assert.throws(() => wp.sizeProfileStorage({ userCount: 10, peakConcurrentUsers: 10, profileP95GiB: 10, steadyIopsP95: 4, stormIopsP95: 100, stormArrivalFactor: 0 }), RangeError);
  const arr = wp.sizeProfileStorage({ userCount: 10, peakConcurrentUsers: 10, profileP95GiB: 10, steadyIopsP95: 4, stormIopsP95: 100, stormArrivalFactor: 0.5 });
  assert.equal(arr.peakStormIops, 500);
  const fakePs = {
    filesPremiumV1Lrs: { minGiB: 100, maxPoolGiB: 102400, packIops: 80000, maxShareIops: 100000, gibMonthUsd: { value: 0.16 } },
    filesProvisionedV2SsdLrs: {
      minGiB: 32, maxPoolGiB: 102400, freeIopsBase: 3000, freeIopsPerGiB: 0, freeThroughputBaseMibps: 100, freeThroughputPerGiBMibps: 0,
      gibHourUsd: { value: 0.0001 }, iopsHourUsd: { value: 0.00001 }, throughputMibpsHourUsd: { value: 0.0001 }
    }
  };
  const v1Multi = wp.selectStorageTier(50, 160000, 1000, fakePs);
  const v1Eval = v1Multi.evaluatedTiers.find((t) => t.tier === 'filesPremiumV1');
  assert.equal(v1Eval.sharesRequired, 2);
  assert.equal(v1Eval.billableGiB, 200);
  const v2NoCache = wp.selectStorageTier(100, 20000, 500, fakePs, { smbMetadataCaching: false, allowSharding: false });
  assert.equal(v2NoCache.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd').status, 'iops-ceiling-exceeded');
  const v2NoCacheShard = wp.selectStorageTier(100, 20000, 500, fakePs, { smbMetadataCaching: false, allowSharding: true });
  const ssdShard = v2NoCacheShard.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd');
  assert.equal(ssdShard.feasible, true);
  assert.equal(ssdShard.sharesRequired, 2);
  assert.equal(ssdShard.maxIops, 24000);
  const v2Cached = wp.selectStorageTier(100, 20000, 500, fakePs, { smbMetadataCaching: true, allowSharding: false });
  const ssdCached = v2Cached.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd');
  assert.equal(ssdCached.feasible, true);
  assert.equal(ssdCached.maxIops, 35000);
  // 5x guardrail elevates billableGiB from 100 -> 1000 (floorGiB=900, floorDelta=65.70) and bills peak IOPS (20000 - 3000 = 17000):
  // cap: 1000*0.0001*730=73.00; iops: 17000*0.00001*730=124.10; tp prior=max(60, 20000*16/1024)=312.5 -> billable 212.5*0.0001*730=15.5125 -> total 212.61
  assert.equal(ssdCached.billableGiB, 1000);
  assert.equal(ssdCached.floorDeltaUsd, 65.7);
  assert.equal(ssdCached.monthlyCostUsd, 212.61);

  // 7b. Provisioned v2 5x guardrail boundaries, SSD throughput ceiling, and HDD/SSD minimum provisionable floors
  assert.equal(wp.filesV2GuardrailMinGib('ssd', 15160, 100), 32);
  assert.equal(wp.filesV2GuardrailMinGib('ssd', 15161, 100), 33);
  assert.equal(wp.filesV2GuardrailMinGib('ssd', 3000, 520), 32);
  assert.equal(wp.filesV2GuardrailMinGib('ssd', 3000, 521), 41);
  assert.equal(wp.filesV2GuardrailMinGib('hdd', 5035, 60), 32);
  assert.equal(wp.filesV2GuardrailMinGib('hdd', 5036, 60), 36);
  assert.equal(wp.filesV2GuardrailMinGib('hdd', 500, 305), 32);
  assert.equal(wp.filesV2GuardrailMinGib('hdd', 500, 306), 51);
  assert.equal(wp.filesV2GuardrailMinGib('hdd', 12288, 60), 7286);

  const ssdEdgeCached = wp.selectStorageTier(32, 15161, 100, central.profileStorage, { smbMetadataCaching: true });
  const ssdEdgeCachedTier = ssdEdgeCached.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd');
  assert.equal(ssdEdgeCachedTier.sharesRequired, 1);
  assert.equal(ssdEdgeCachedTier.billableGiB, 33);
  const ssdEdgeUncached = wp.selectStorageTier(32, 15161, 100, central.profileStorage, { smbMetadataCaching: false });
  const ssdEdgeUncachedTier = ssdEdgeUncached.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd');
  assert.equal(ssdEdgeUncachedTier.sharesRequired, 2);
  assert.equal(ssdEdgeUncachedTier.billableGiB, 64);

  const ssdTpCeil = wp.selectStorageTier(100, 5000, 100, central.profileStorage, { throughputMibps: 10341, allowSharding: false });
  assert.equal(ssdTpCeil.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd').status, 'throughput-ceiling-exceeded');

  // Verify HDD zero free baseline + 500 IOPS / 60 MiB/s floor vs SSD flat 3000 / 100 floor on real centralus catalog
  const floorCheck = wp.selectStorageTier(32, 100, 50, central.profileStorage, { throughputMibps: 10 });
  const ssdFloor = floorCheck.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Ssd');
  const hddFloor = floorCheck.evaluatedTiers.find((t) => t.tier === 'filesProvisionedV2Hdd');
  assert.equal(ssdFloor.billableGiB, 32);
  assert.equal(hddFloor.billableGiB, 32);
  assert.equal(ssdFloor.monthlyCostUsd, 3.95);
  assert.equal(hddFloor.monthlyCostUsd, 29.52);

  // 8. sessionHostConfigEnabled multi-session AVD candidates emit partial-quote-required + dynamic excluded/unknown meters
  const wpFixtures = JSON.parse(read('tests/portal/fixtures/workload-conformance-transcripts.json'));
  const shcIntake = JSON.parse(JSON.stringify(wpFixtures.cases[0].intake));
  shcIntake.cohorts = [{ ...shcIntake.cohorts[0], sessionHostConfigEnabled: true }];
  const shcPlan = wp.buildWorkloadPlan(shcIntake, catalog, { exportMode: 'public-redacted', saltBytes: wpFixtures.cases[0].saltHex });
  const pooledCand = shcPlan.cohorts[0].candidates.find((c) => c.target === 'avd-pooled');
  assert.equal(pooledCand.status, 'partial-quote-required');
  assert.equal(pooledCand.statusReason, 'automated-host-pool-unmodeled-residual-meters');
  assert.ok(shcPlan.tcoDisclosure.excludedMeters.includes('backup:not-modeled'));
  assert.ok(shcPlan.tcoDisclosure.excludedMeters.includes('automatedHostPool:helperVm'));
  assert.ok(shcPlan.tcoDisclosure.excludedMeters.includes('automatedHostPool:managedHsm'));
  assert.ok(shcPlan.tcoDisclosure.excludedMeters.includes('automatedHostPool:keepOneOrphanHosts'));
  assert.ok(shcPlan.tcoDisclosure.unknownMeters.length > 0);
});
