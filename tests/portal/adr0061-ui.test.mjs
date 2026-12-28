// Offline unit tests for ADR 0061 design-scope UI and ADR 0067 presence-only governance UI
// across site/portal/ and site/status/.
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const require = createRequire(import.meta.url);
const core = require('../../site/portal/assess-core.js');
const status = require('../../site/status/status.js');

const DIGEST_A = 'sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';
const DIGEST_B = 'sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

test('parseAssessment preserves ADR 0061 digest, interrogation, 4-state N/A reason, inputProvenance, and counts.notApplicable', () => {
  const doc = {
    schema: 'avd-assessment/v2',
    estate: 'est-a1b2c3d4',
    generatedUtc: '2026-12-27T12:00:05Z',
    method: { version: 8 },
    provisional: true,
    assessmentScopeDigest: DIGEST_A,
    designTrack: { preset: 'mixed', presetLabel: 'mixed' },
    interrogation: {
      ruleSetSha256: DIGEST_B,
      designFingerprint: DIGEST_A,
      status: 'unsupported-environment',
      costGuardOutcome: 'within-ceiling'
    },
    designScopes: [
      { scopeId: 'hp-11aa22bb', scopeKind: 'hp', isolationClass: 'standard' },
      {
        scopeId: 'est-a1b2c3d4',
        scopeKind: 'est',
        presetLabel: 'mixed',
        isolationClass: 'standard',
        earE5: { score: 0.5, coverage: 0.6, active: 2, applicable: 3, notApplicable: 4, insufficient: true, provisional: true, standing: 'prior' }
      },
      {
        scopeId: 'sub-11aa22bb',
        scopeKind: 'sub',
        presetLabel: 'e5-standard',
        isolationClass: 'standard',
        fixedOverheadRatio: { ratio: 0.25, idleMonthlyUsd: 120, standing: 'prior' }
      },
      {
        scopeId: 'sub-33cc44dd',
        scopeKind: 'sub',
        presetLabel: 'e5-cleanroom',
        isolationClass: 'cleanroom'
      }
    ],
    constraintResults: [
      { ruleId: 'cst-cleanroom-no-shared-boundary', scopeId: 'sub-33cc44dd', class: 'hard', outcome: 'blocked', waivable: false, resolutions: ['remove-peering'] }
    ],
    results: [
      { check: 'asm-check-pass', plane: 'azure', outcome: 'pass', facts: ['c11.a'], inputProvenance: 'observed' },
      { check: 'asm-check-waived', plane: 'm365', outcome: 'not-applicable', reason: 'waived', facts: ['c11.b'], inputProvenance: 'declared-confirmed' },
      { check: 'asm-check-attested', plane: 'power-platform', outcome: 'not-applicable', reason: 'not-applicable-declared', facts: ['c11.c'], inputProvenance: 'declared-confirmed' },
      { check: 'asm-check-sub', plane: 'intune', outcome: 'not-applicable', reason: 'substituted-third-party', facts: ['c11.d'], inputProvenance: 'declared-prior' },
      { check: 'asm-check-alt', plane: 'azure', outcome: 'not-applicable', reason: 'satisfied-by-alternate', facts: ['c11.e'], inputProvenance: 'mixed' },
      { check: 'asm-check-struct', plane: 'azure', outcome: 'not-applicable', reason: 'not-applicable-structural', facts: ['c11.f'], inputProvenance: 'observed' }
    ]
  };

  const { assessment, error } = core.parseAssessment(JSON.stringify(doc));
  assert.equal(error, '');
  assert.equal(assessment.assessmentScopeDigest, DIGEST_A);
  assert.equal(assessment.interrogation.status, 'unsupported-environment');
  assert.equal(assessment.interrogation.costGuardOutcome, 'within-ceiling');
  assert.equal(assessment.counts.pass, 1);
  assert.equal(assessment.counts.notApplicable, 5);
  assert.equal(assessment.results[1].reason, 'waived');
  assert.equal(assessment.results[1].inputProvenance, 'declared-confirmed');

  // Round-trip through portal state export/import
  const exported = core.exportPortalState({
    step: 'review',
    settings: {},
    answers: {},
    notes: {},
    intakeBuilt: false,
    review: { assessment, sha256: 'a'.repeat(64), rows: core.startReview(assessment, null), notes: {}, built: false, file: 'a.json', prior: '' }
  });
  const imported = core.importPortalState(exported.json);
  assert.equal(imported.error, '');
  assert.equal(imported.state.review.assessment.assessmentScopeDigest, DIGEST_A);
  assert.equal(imported.state.review.assessment.counts.notApplicable, 5);
  assert.equal(imported.state.review.assessment.results[1].reason, 'waived');

  // Verify schema file declares the new properties
  const schema = JSON.parse(read('site/portal/portal-state.schema.json'));
  const aProps = schema.$defs.assessmentSummary.properties;
  assert.ok(aProps.assessmentScopeDigest);
  assert.ok(aProps.interrogation);
  assert.ok(aProps.counts.properties.notApplicable);
  assert.ok(aProps.results.items.properties.reason);
  assert.ok(aProps.results.items.properties.inputProvenance);

  // Malformed digest/interrogation rejected
  const badDigest = core.parseAssessment(JSON.stringify({ ...doc, assessmentScopeDigest: 'not-a-sha' }));
  assert.equal(badDigest.assessment, null);
  assert.match(badDigest.error, /assessmentScopeDigest/);
  const badInterrog = core.parseAssessment(JSON.stringify({ ...doc, interrogation: 'bad' }));
  assert.equal(badInterrog.assessment, null);
  assert.match(badInterrog.error, /interrogation/);

  // summarizeDesignAnalysis ordering, mixed detection, insufficient flag, and 4-state breakdown
  const summary = core.summarizeDesignAnalysis(assessment);
  assert.equal(summary.hasData, true);
  assert.equal(summary.isMixed, true);
  assert.equal(summary.provisional, true);
  assert.deepEqual(summary.presetDistribution, { 'e5-standard': 1, 'e5-cleanroom': 1 });
  assert.deepEqual(summary.scopes.map((s) => s.scopeKind), ['est', 'sub', 'sub', 'hp']);
  assert.equal(summary.scopes[0].earE5.insufficient, true);
  assert.deepEqual(summary.naBreakdown, { total: 5, waived: 1, attested: 1, substituted: 2, structural: 1, other: 0 });
});

test('shouldHideFindingRow keeps waived and attested N/A visible when Hide passing is checked', () => {
  assert.equal(core.shouldHideFindingRow({ outcome: 'pass', disposition: '' }, { reason: undefined }, true), true);
  assert.equal(core.shouldHideFindingRow({ outcome: 'pass', disposition: 'fix' }, { reason: undefined }, true), false);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'waived' }, true), false);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'not-applicable-declared' }, true), false);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'substituted-third-party' }, true), true);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'satisfied-by-alternate' }, true), true);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'not-applicable-structural' }, true), true);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, null, true), true);
  assert.equal(core.shouldHideFindingRow({ outcome: 'not-applicable', disposition: '' }, { reason: 'not-applicable-structural' }, false), false);
});

test('status dashboard PRESETS.mixed surfaces ADR 0061/0067 panels while keeping FOR and EAR_E5 out of hero KPIs', () => {
  const mixed = status.PRESETS.mixed;
  assert.ok(mixed);
  const kpiText = JSON.stringify(mixed.kpis);
  assert.doesNotMatch(kpiText, /EAR_E5|\bFOR\b|fixedOverheadRatio|earE5|idleMonthlyUsd/i, 'DAM §1.2: priors stay out of hero KPIs');

  assert.equal(mixed.designAnalysis.hasData, true);
  assert.equal(mixed.designAnalysis.isMixed, true);
  assert.equal(mixed.designAnalysis.provisional, true);
  assert.deepEqual(mixed.designAnalysis.scopes.map((s) => s.scopeKind), ['est', 'sub', 'sub', 'hp', 'hp', 'hp']);
  assert.equal(mixed.designAnalysis.constraintResults.length, 3);
  assert.deepEqual(mixed.designAnalysis.naBreakdown, { total: 4, waived: 1, attested: 1, substituted: 1, structural: 1, other: 0 });

  assert.equal(mixed.governanceAndIsolation.hasData, true);
  assert.equal(mixed.governanceAndIsolation.governance.requiredTagKeysChecked, 4);
  assert.equal(mixed.governanceAndIsolation.governance.tagCompliancePercent, 88.9);
  assert.equal(mixed.governanceAndIsolation.isolationEdges.length, 2);
  assert.deepEqual(mixed.governanceAndIsolation.subscribedSkus, [
    { sku: 'SPE_E5', count: 120 },
    { sku: 'WIN_ENT_E5', count: 40 }
  ]);
  assert.equal(mixed.pools.some((p) => /Mixed VM SKUs/.test(p.posture)), true);
  assert.equal(mixed.pools.some((p) => /Uniform VM SKUs/.test(p.posture)), true);
  assert.equal(mixed.findings.some((f) => f.sev === 'WAIVED'), true);
  assert.equal(mixed.findings.some((f) => f.sev === 'ATTESTED'), true);

  // Existing SANDBOX_*_FIXTURE must remain unchanged and free of governance/isolation noise
  const sandbox = status.PRESETS.sandbox;
  assert.equal(sandbox.governanceAndIsolation.hasData, false);
  assert.equal(sandbox.designAnalysis.hasData, false);
  assert.doesNotMatch(JSON.stringify(sandbox.pools), /VM SKUs/);

  // Status HTML includes Mixed Estate preset radio and collapsed prior-metrics rule in JS
  const statusHtml = read('site/status/index.html');
  assert.match(statusHtml, /value="mixed"/);
  assert.match(statusHtml, /id="design-section"/);
  assert.match(statusHtml, /id="governance-section"/);
  const portalHtml = read('site/portal/index.html');
  assert.match(portalHtml, /id="review-design"/);
  assert.match(portalHtml, /id="review-interrogate-hint"/);
});
