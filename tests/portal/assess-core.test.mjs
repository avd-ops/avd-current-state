// The assessment portal's engine (site/portal/assess-core.js, docs/assessment-portal-spec.md): state lines,
// the Cloud Shell blocks, intake.json (C19) and the private notes. The state line fixtures are the exact
// lines lib/AvdPortalState.psm1 builds (tests/PortalState.Tests.ps1 checks that side).
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const core = createRequire(import.meta.url)('../../site/portal/assess-core.js');

const answers = {
  estate: 'est-0a1b2c3d', answeredOn: '2026-10-20', residencyRequired: true, residencyRegions: 'eastus2, centralus',
  preferredRegions: 'eastus2 centralus', existingHub: 'azure-hub', identityConstraints: 'entra-only',
  start: '07:00', end: '19:00', days: ['Fri', 'Mon', 'Tue', 'Wed', 'Thu'], timeZone: 'America/Chicago'
};

test('reads the collect and facts lines from a pasted run', () => {
  const s = core.latestStates(read('tests/portal/fixtures/collect-run.txt'));
  assert.equal(s.collect.status, 'partial');
  assert.equal(s.collect.counts.hostPools, 3);
  assert.equal(s.facts.context.estate, 'est-0a1b2c3d');
  const sum = core.summarizeCollect(s.collect, s.facts);
  assert.equal(sum.result, 'ok');
  assert.equal(sum.estate, 'est-0a1b2c3d');
  assert.match(sum.headline, /1 subscription skipped/);
  assert.deepEqual(sum.rows.find((r) => r[0] === 'Rebuild map'), ['Rebuild map', '40 found, 3 secret, 2 unknown']);
});

test('a line the terminal wrapped still parses; a broken or unknown one is skipped', () => {
  const line = read('tests/portal/fixtures/analyze-run.txt').split('\n').find((l) => l.startsWith('<<<'));
  const wrapped = line.slice(0, 60) + '\n' + line.slice(60);
  assert.equal(core.parseStateLines(wrapped).length, 1);
  assert.equal(core.parseStateLines('<<<AVDCS-STATE {"v":1,"stage":"collect" AVDCS-STATE>>>').length, 0);
  assert.equal(core.parseStateLines('<<<AVDCS-STATE {"v":2,"stage":"collect","status":"done"} AVDCS-STATE>>>').length, 0);
  assert.equal(core.parseStateLines('<<<AVDLZ-STATE {"v":1,"stage":"collect","status":"done"} AVDLZ-STATE>>>').length, 0, 'never reads the landing zone portal\'s tag');
});

test('summarizes a validator run', () => {
  const s = core.latestStates(read('tests/portal/fixtures/analyze-run.txt'));
  const sum = core.summarizeAnalyze(s.analyze);
  assert.equal(sum.result, 'ok');
  assert.equal(sum.headline, 'READY WITH WARNINGS: 0 fail, 3 warn, 21 pass.');
  assert.equal(core.summarizeAnalyze({ stage: 'analyze', status: 'failed', context: {}, counts: {} }).result, 'poor');
  assert.equal(core.summarizeAnalyze(undefined).result, 'poor');
});

test('no estate without a finished facts run', () => {
  const s = core.latestStates(read('tests/portal/fixtures/collect-run.txt'));
  const sum = core.summarizeCollect(s.collect, undefined);
  assert.equal(sum.estate, '');
  assert.match(sum.headline, /no pseudonym yet/);
});

test('every block stands alone in Cloud Shell and only reads', () => {
  const settings = { subscriptions: 'Contoso Prod\nFabrikam Dev', validationSubscription: '', resourceGroup: 'rg-avd' };
  for (const cmd of [core.collectCommand(settings), core.analyzeCommand(settings), core.intakeCommand(core.buildIntake(answers).intake)]) {
    assert.match(cmd, /git clone --quiet https:\/\/github\.com\/avd-ops\/avd-current-state\.git/);
    assert.match(cmd, /^Set-Location \$repo$/m);
    assert.doesNotMatch(cmd, /\b(New|Set|Update|Remove|Start|Stop|Restart)-Az/, 'no command that writes to Azure');
  }
  const collect = core.collectCommand(settings);
  assert.match(collect, /-SubscriptionNames 'Contoso Prod','Fabrikam Dev' -OutputPath \$out/);
  assert.match(collect, /avd_current_state_facts\.ps1 -PackagePath \$out -KeyPath \$key -NewKey:\(-not \(Test-Path \$key\)\)/);
  assert.match(core.collectCommand({}), /avd_current_state_collector\.ps1 -OutputPath \$out/);
  assert.match(core.collectCommand({ planes: ['azure', 'entra'] }), /avd_current_state_collector\.ps1 -Planes 'azure','entra' -OutputPath \$out/);
  assert.match(core.collectCommand({ cloud: 'usgov' }), /Connect-AzAccount -Environment AzureUSGovernment -UseDeviceAuthentication/);
  assert.match(core.collectCommand({ cloud: 'usgov' }), /avd_current_state_collector\.ps1 -Cloud 'usgov' -OutputPath \$out/);
  assert.match(core.analyzeCommand(settings), /-Mode PostDeployment -SubscriptionName 'Contoso Prod' -ResourceGroupName 'rg-avd' -OutputPath \$out/);
  assert.match(core.analyzeCommand({ ...settings, planes: ['azure', 'intune'] }), /-Planes 'azure','intune' -OutputPath \$out/);
  assert.match(core.analyzeCommand({ ...settings, cloud: 'usgov' }), /-Cloud 'usgov' -OutputPath \$out/);
  assert.throws(() => core.collectCommand({ subscriptions: "O'Brien Dev" }), /forbidden character/);
  assert.throws(() => core.collectCommand({ subscriptions: 'a\u0007b' }), /control character/);
});

test('the answers become the C19 example, byte for byte', () => {
  const { intake, errors } = core.buildIntake(answers);
  assert.deepEqual(errors, []);
  assert.deepEqual(intake, JSON.parse(read('tests/portal/fixtures/intake.json')));
  const scoped = core.buildIntake({ ...answers, m365PlaneScope: 'out-of-scope', powerPlatformPlaneScope: 'in-scope', cloud: 'usgov', complianceProfile: 'cmmc-l2' });
  assert.equal(scoped.intake.m365PlaneScope, 'out-of-scope');
  assert.equal(scoped.intake.powerPlatformPlaneScope, 'in-scope');
  assert.equal(scoped.intake.cloud, 'usgov');
  assert.equal(scoped.intake.complianceProfile, 'cmmc-l2');
});

test('intake refuses what the contract refuses', () => {
  const bad = core.buildIntake({ ...answers, estate: 'Contoso', residencyRegions: '', preferredRegions: 'East US 2, a, b, c', start: '7am', days: [], timeZone: 'Central Time' });
  assert.equal(bad.intake, null);
  for (const f of ['estate', 'residencyRegions', 'preferredRegions', 'start', 'days', 'timeZone']) assert.ok(bad.errors.some((e) => e.field === f), f);
  const none = core.buildIntake({ ...answers, residencyRequired: false, residencyRegions: 'eastus2' });
  assert.deepEqual(none.intake.residency, { required: false, regions: [] });
});

test('the intake block carries the JSON in a here-string it cannot break out of', () => {
  const cmd = core.intakeCommand(core.buildIntake(answers).intake);
  const body = cmd.split("\n$text = @'\n")[1].split("\n'@\n")[0];
  assert.deepEqual(JSON.parse(body), JSON.parse(read('tests/portal/fixtures/intake.json')));
  assert.doesNotMatch(cmd, /Connect-AzAccount/, 'writing a local file needs no sign-in');
  // JSON escapes a line break, so no value can start a line with '@ and end the here-string early.
  const hostile = core.intakeCommand({ schema: "x\n'@\nRemove-Item ~ -Recurse" });
  assert.equal(hostile.split('\n').filter((l) => l.startsWith("'@")).length, 1);
  assert.throws(() => core.intakeCommand({ schema: 'caf\u00e9' }), /cannot carry/);
});

test('the notes hold the narrative and say they are private', () => {
  const md = core.notesMarkdown(answers, { users: 'Finance runs month-end close on the last three days.' }, '2026-10-20');
  assert.match(md, /^# Discovery notes \(est-0a1b2c3d\)/);
  assert.match(md, /> Private\./);
  assert.match(md, /## Users and use cases\n\nFinance runs month-end close/);
  assert.match(md, /Residency required: eastus2, centralus\./);
  assert.match(md, /07:00 to 19:00, Mon Tue Wed Thu Fri, America\/Chicago/);
});

// ---- Review (C23) ----

const prior = { schema: 'avd-assessment-review/v1', estate: 'est-0a1b2c3d', reviewedOn: '2026-10-20', assessment: { sha256: 'a'.repeat(64), generatedUtc: '2026-10-20T10:00:00Z' },
  decisions: [{ check: 'asm-personal-start-vm-on-connect', outcome: 'warn', disposition: 'accept', reason: 'cost', reviewBy: '2027-01-31' },
    { check: 'asm-host-pool-diagnostics', outcome: 'warn', disposition: 'defer', reason: 'later-phase' }] };

test('reads a C21 report and hashes its bytes', async () => {
  const text = read('tests/portal/fixtures/assessment.json');
  const { assessment, error } = core.parseAssessment(text);
  assert.equal(error, '');
  assert.equal(assessment.estate, 'est-0a1b2c3d');
  assert.deepEqual(assessment.counts, { gap: 0, warn: 1, unknown: 0, pass: 1 });
  assert.equal(await core.sha256Hex(readFileSync(root + 'tests/portal/fixtures/assessment.json')), '5eacd525c2021d5aa501bbbc6adb75e77c476f31a0deed95bd313898f8b8399a');
  assert.equal(await core.sha256Hex(text), '5eacd525c2021d5aa501bbbc6adb75e77c476f31a0deed95bd313898f8b8399a');
  assert.match(core.parseAssessment('{"schema":"avd-intake/v1"}').error, /isn't an avd-assessment\/v1/);
  assert.match(core.parseAssessment('not json').error, /isn't JSON/);
  assert.match(core.parseAssessment(JSON.stringify({ ...JSON.parse(text), results: [{ check: 'Contoso check', outcome: 'warn' }] })).error, /check ID/);
});

test('check IDs read as titles', () => {
  assert.equal(core.checkTitle('asm-personal-start-vm-on-connect'), 'Personal start VM on connect');
  assert.equal(core.checkTitle('asm-image-wdot'), 'Image wdot');
});

test('starts worst first and carries forward only unchanged outcomes', () => {
  const { assessment } = core.parseAssessment(read('tests/portal/fixtures/assessment-wide.json'));
  const rows = core.startReview(assessment, prior);
  assert.deepEqual(rows.map((r) => r.outcome), ['gap', 'warn', 'warn', 'unknown', 'pass']);
  const svm = rows.find((r) => r.check === 'asm-personal-start-vm-on-connect');
  assert.deepEqual(svm, { check: 'asm-personal-start-vm-on-connect', outcome: 'warn', disposition: 'accept', reason: 'cost', carriedForward: true, reviewBy: '2027-01-31' });
  assert.equal(rows.find((r) => r.check === 'asm-host-pool-diagnostics').disposition, '', 'its outcome changed from warn to gap, so it is decided again');
  assert.ok(core.startReview(assessment, { ...prior, estate: 'est-ffffffff' }).every((r) => !r.disposition), 'another estate\'s review is ignored');
});

test('the decisions become review.json and the fixture, byte for byte', () => {
  const { assessment } = core.parseAssessment(read('tests/portal/fixtures/assessment.json'));
  const rows = core.startReview(assessment, null);
  rows[0].disposition = 'fix'; rows[0].reason = 'fix-planned'; rows[0].reviewBy = '2027-01-01';
  rows[1].disposition = 'accept'; rows[1].reason = 'not-applicable';
  const { review, errors } = core.buildReview(assessment, '5eacd525c2021d5aa501bbbc6adb75e77c476f31a0deed95bd313898f8b8399a', rows, '2026-10-21');
  assert.deepEqual(errors, []);
  assert.equal(review.decisions[0].reviewBy, undefined, 'a fix has no review-by date');
  assert.equal(JSON.stringify(review, null, 2) + '\n', read('tests/portal/fixtures/review.json'));
  const cmd = core.reviewCommand(review);
  assert.match(cmd, /\$file = Join-Path \$out 'review\.json'/);
  assert.deepEqual(JSON.parse(cmd.split("\n$text = @'\n")[1].split("\n'@\n")[0]), review);
});

test('review refuses a reason that does not fit, and an empty review', () => {
  const { assessment } = core.parseAssessment(read('tests/portal/fixtures/assessment.json'));
  const rows = core.startReview(assessment, null);
  rows[0].disposition = 'fix'; rows[0].reason = 'cost';
  assert.match(core.buildReview(assessment, 'b'.repeat(64), rows, '2026-10-21').errors.join(), /pick a reason for fix/);
  assert.match(core.buildReview(assessment, 'b'.repeat(64), core.startReview(assessment, null), '2026-10-21').errors.join(), /at least one/);
  rows[0].reason = 'fix-planned';
  assert.match(core.buildReview(assessment, '', rows, '2026-10-21').errors.join(), /hash/);
});

test('finding notes join the private notes file, never the review', () => {
  const md = core.notesMarkdown(answers, {}, '2026-10-21', { 'asm-image-wdot': 'Image team rebuilds monthly.', 'asm-session-host-backup': '  ' });
  assert.match(md, /## Findings\n\n### Image wdot \(asm-image-wdot\)\n\nImage team rebuilds monthly\./);
  assert.doesNotMatch(md, /asm-session-host-backup/);
});

// ---- Run in (avd-ops docs/design-system.md, "Run in") ----
test('run in: the engine carries platforms.json, and it lists every script a block runs', () => {
  const file = JSON.parse(read('platforms.json'));
  assert.equal(file.version, 1);
  assert.deepEqual(core.PLATFORMS, file.scripts, 'site/portal/assess-core.js PLATFORMS matches platforms.json');
  for (const [s, e] of Object.entries(file.scripts)) {
    for (const k of ['cloudshell-pwsh', 'cloudshell-bash', 'windows', 'macos']) assert.match(e[k], /^(tested|untested|no)$/, `${s} ${k}`);
    if (Object.values(e).includes('tested')) assert.ok(e.evidence, `${s}: tested needs evidence`);
  }
  for (const c of [core.collectCommand({ subscriptions: 'Sub A' }), core.analyzeCommand({}), core.readerCommand()]) for (const s of core.scriptsIn(c)) assert.ok(file.scripts[s], `${s} is missing from platforms.json`);
});

test('run in: PowerShell runs every block as it is; Bash writes it word for word to a file and runs pwsh', () => {
  const blocks = [core.collectCommand({ subscriptions: 'Sub A' }), core.analyzeCommand({}), core.intakeCommand({ schema: 'avd-intake/v1' })];
  for (const c of blocks) {
    assert.equal(core.forRunIn(c, null), c);
    assert.equal(core.forRunIn(c, { where: 'macos', shell: 'pwsh' }), c);
    assert.equal(core.forRunIn(c, { where: 'windows', shell: 'bash' }), c, 'Windows runs PowerShell 7');
    const b = core.forRunIn(c, { where: 'cloudshell', shell: 'bash' }).split('\n');
    assert.deepEqual(b.slice(0, 2), ['f="$(mktemp -d)/step.ps1"', "cat > \"$f\" <<'AVD_PS'"]);
    assert.deepEqual(b.slice(-2), ['AVD_PS', 'pwsh -NoLogo -File "$f"']);
    assert.equal(b.slice(2, -2).join('\n'), c, 'the quoted heredoc carries the block unchanged');
  }
  assert.throws(() => core.forRunIn('x\nAVD_PS\ny', { shell: 'bash' }), /cannot carry/);
});

test('run in: untested is marked, and Cloud Shell needs nothing installed', () => {
  const c = core.collectCommand({});
  assert.equal(core.support(c, { where: 'macos' }).status, 'untested');
  assert.ok(core.support(c, { where: 'windows' }).requires.length > 0);
  assert.deepEqual(core.support(c, null).requires, []);
  assert.equal(core.support(core.intakeCommand({ schema: 'avd-intake/v1' }), null).status, 'tested', 'a block with no script is proven where it was written');
  assert.equal(core.support(core.intakeCommand({ schema: 'avd-intake/v1' }), { shell: 'bash' }).status, 'untested');
});

// ---- Plan (plan.json, C24; avd-assess methods/remediation.md) ----
const catalog = createRequire(import.meta.url)('../../site/portal/assess-catalog.js');

test('the catalog is the pinned method: titles, planes, pillars, severities, claims and hints', () => {
  const method = JSON.parse(read('assess/method.json'));
  const pins = JSON.parse(read('assess/PINS.json'));
  assert.equal(catalog.method, method.version);
  assert.equal(catalog.assessCommit, pins.commit);
  assert.equal(catalog.landingZoneCommit, method.landingZoneCommit || '');
  const want = {};
  for (const c of method.checks) want[c.id] = Object.assign({ title: c.title, plane: c.plane, pillar: c.pillar, severity: c.severity, claims: c.claims }, c.remediation ? { remediation: c.remediation } : {});
  assert.deepEqual(catalog.checks, want, 'site/portal/assess-catalog.js matches assess/method.json');
  const params = new Set(JSON.parse(read('rebuild/lz-parameters.json')).parameters.map((p) => p.name));
  const fivePlaneAzureParams = new Set(['enableEntraSso', 'rdpMultimediaRedirection', 'enablePrivateEndpoints', 'fslogixStorageAuth', 'enableSubscriptionGuardrails', 'cloud', 'enableFips140', 'complianceProfile']);
  for (const [id, c] of Object.entries(catalog.checks)) {
    if (c.remediation && c.remediation.kind === 'lz-parameter' && (c.remediation.plane || c.plane) === 'azure') {
      assert.ok(params.has(c.remediation.name) || fivePlaneAzureParams.has(c.remediation.name), `${id}: ${c.remediation.name} is not a landing zone parameter`);
    }
  }
});

function methodReview() {
  const { assessment } = core.parseAssessment(read('tests/portal/fixtures/assessment-method.json'));
  const rows = core.startReview(assessment, null);
  const set = (check, disposition, reason) => Object.assign(rows.find((r) => r.check === check), { disposition, reason });
  set('asm-files-zone-redundant', 'fix', 'fix-planned');
  set('asm-files-smb-gcm', 'accept', 'cost');
  set('asm-hosts-trusted-launch', 'defer', 'later-phase');
  const sha = 'a'.repeat(64);
  const { review } = core.buildReview(assessment, sha, rows, '2026-10-22');
  return { assessment, sha, review };
}

test('the review becomes plan.json and the fixture, byte for byte, in rule order', async () => {
  const { assessment, sha, review } = methodReview();
  assert.equal(core.reviewText(review), read('tests/portal/fixtures/review-method.json'));
  const reviewSha = await core.sha256Hex(core.reviewText(review));
  const { plan, skipped, errors } = core.buildPlan(assessment, sha, review, reviewSha, catalog, '2026-10-22');
  assert.deepEqual(errors, []);
  assert.deepEqual(plan.items.map((i) => [i.order, i.check, i.source]), [
    [1, 'asm-files-private-endpoint', 'unreviewed'],
    [2, 'asm-files-zone-redundant', 'review-fix'],
    [3, 'asm-pooled-host-redundancy', 'unreviewed'],
    [4, 'asm-personal-start-vm-on-connect', 'unreviewed'],
    [5, 'asm-defender-servers', 'unreviewed']
  ]);
  assert.deepEqual(plan.items[4].change, { kind: 'manual', plane: 'azure', code: 'collect-evidence' }, 'an unknown outcome plans evidence, never a change');
  assert.deepEqual(plan.items[1].change, { kind: 'lz-parameter', plane: 'azure', name: 'profileStorageSku', to: 'Premium_ZRS' });
  assert.deepEqual(skipped.map((s) => [s.check, s.why]), [['asm-files-smb-gcm', 'accept'], ['asm-hosts-trusted-launch', 'defer']]);
  assert.equal(JSON.stringify(plan, null, 2) + '\n', read('tests/portal/fixtures/plan.json'));
  const cmd = core.planCommand(plan);
  assert.match(cmd, /\$file = Join-Path \$out 'plan\.json'/);
  assert.deepEqual(JSON.parse(cmd.split("\n$text = @'\n")[1].split("\n'@\n")[0]), plan);
});

test('with no review, every non-pass check is planned, unreviewed; a decision on another outcome does not count', () => {
  const { assessment, sha, review } = methodReview();
  const none = core.buildPlan(assessment, sha, null, '', catalog, '2026-10-22').plan;
  assert.equal(none.items.length, 7);
  assert.ok(none.items.every((i) => i.source === 'unreviewed'));
  assert.equal(none.basis.review, undefined);
  assert.deepEqual(none.items.find((i) => i.check === 'asm-hosts-trusted-launch').change, { kind: 'manual', plane: 'azure', code: 'rebuild-hosts' });
  const stale = JSON.parse(JSON.stringify(review));
  stale.decisions.find((d) => d.check === 'asm-files-smb-gcm').outcome = 'gap';
  const p = core.buildPlan(assessment, sha, stale, 'b'.repeat(64), catalog, '2026-10-22').plan;
  assert.equal(p.items.find((i) => i.check === 'asm-files-smb-gcm').source, 'unreviewed', 'the outcome changed, so the accept no longer holds');
});

test('a check the pinned method lacks is left out with its reason, and plan.md says so', () => {
  const wide = core.parseAssessment(read('tests/portal/fixtures/assessment-wide.json')).assessment;
  const assessment = { ...wide, methodVersion: catalog.method };
  const { plan, skipped } = core.buildPlan(assessment, 'c'.repeat(64), null, '', catalog, '2026-10-22');
  assert.deepEqual(plan.items.map((i) => i.check), ['asm-personal-start-vm-on-connect']);
  assert.deepEqual(skipped.map((s) => s.why), ['not-in-method', 'not-in-method', 'not-in-method']);
  const md = core.planMarkdown(plan, skipped, catalog);
  assert.match(md, /^# Remediation plan \(est-0a1b2c3d\)/);
  assert.match(md, /## 1\. Personal host pools use Start VM on Connect/);
  assert.match(md, /Landing zone parameter startVmOnConnect = true/);
  assert.match(md, /## Not in the plan\n\n- .*\(`asm-host-pool-diagnostics`, gap\): not in the pinned method/);
  assert.doesNotMatch(md, /[^\x00-\x7e]/, 'ASCII');
});

test('plan refuses a missing report, hash, date or review hash', () => {
  const { assessment, review } = methodReview();
  assert.match(core.buildPlan(null, '', null, '', catalog, '2026-10-22').errors.join(), /Load assessment\.json/);
  assert.match(core.buildPlan(assessment, 'a'.repeat(64), null, '', catalog, 'today').errors.join(), /date/);
  assert.match(core.buildPlan(assessment, 'a'.repeat(64), review, '', catalog, '2026-10-22').errors.join(), /review's hash/);
  assert.match(core.buildPlan(assessment, 'a'.repeat(64), null, '', null, '2026-10-22').errors.join(), /pinned method/);
  assert.match(core.buildPlan(assessment, 'b'.repeat(64), review, 'c'.repeat(64), catalog, '2026-10-22').errors.join(), /another report/, 'a review pins its report by hash');
  assert.match(core.buildPlan({ ...assessment, methodVersion: 1 }, 'a'.repeat(64), null, '', catalog, '2026-10-22').errors.join(), /method version 1/);
});

test('the block writes exactly the bytes the download has, whatever the platform', () => {
  const cmd = core.reviewCommand({ schema: 'avd-assessment-review/v1' });
  assert.match(cmd, /\[System\.IO\.File\]::WriteAllText\(\$file, \(\$text -replace "`r`n", "`n"\) \+ "`n", \[System\.Text\.UTF8Encoding\]::new\(\$false\)\)/);
  assert.doesNotMatch(cmd, /Set-Content/);
});

test('reader: the page only offers the reader check, which reads; setup and removal stay in the docs', () => {
  const c = core.readerCommand();
  assert.match(c, /\.\/avd_ops_reader\.ps1 -Mode Test$/m);
  assert.doesNotMatch(c, /Initialize|Remove/);
});

test('ADR 0055 F1: assess-core rejects ASCII and typographic single quotes; vendored engine still doubles them', () => {
  assert.equal(engineBlocks.psQuote('O\u2019Brien'), "'O\u2019\u2019Brien'");
  assert.throws(() => core.psQuote('O\u2019Brien'), /forbidden character/);
  assert.throws(() => core.collectCommand({ subscriptions: "x\u2019; Remove-Item ~ -Recurse; \u2019" }), /forbidden character/);
});

// ---- Where the commands come from (portal-config.js) and Report a problem (the engine's redact.js) ----
const engineBlocks = createRequire(import.meta.url)('../../site/assets/engine/blocks.js');
const redact = createRequire(import.meta.url)('../../site/assets/engine/redact.js');

test('a published copy pins its repo and commit SHA; non-allowlisted repos or mutable refs keep the default', () => {
  try {
    assert.deepEqual(core.setSource({}, engineBlocks), { repoUrl: '', ref: '', ignored: [] });
    const plain = core.collectCommand({});
    assert.match(plain, /git -C \$repo pull --ff-only --quiet } else { git clone --quiet https:\/\/github\.com\/avd-ops\/avd-current-state\.git \$repo }/);
    assert.equal(core.repoWebUrl(), 'https://github.com/avd-ops/avd-current-state');

    const pinSha = '0123456789abcdef0123456789abcdef01234567';
    assert.deepEqual(core.setSource({ repoUrl: 'https://github.com/avd-ops/avd-current-state/', ref: pinSha }, engineBlocks), { repoUrl: 'https://github.com/avd-ops/avd-current-state', ref: pinSha, ignored: [] });
    const pinned = core.collectCommand({}).split('\n');
    assert.equal(pinned[0], "$repo = Join-Path $HOME 'avd-current-state-pinned'", 'its own clone: the default one keeps following main');
    assert.equal(pinned[1], "if (Test-Path (Join-Path $repo '.git')) { git -C $repo remote set-url origin 'https://github.com/avd-ops/avd-current-state'; git -C $repo fetch --quiet --tags origin } else { git clone --quiet 'https://github.com/avd-ops/avd-current-state' $repo }");
    assert.equal(pinned[2], `git -C $repo checkout --quiet --detach '${pinSha}'; if ($LASTEXITCODE) { throw 'This copy of the portal runs ${pinSha} from https://github.com/avd-ops/avd-current-state, and the clone could not check it out.' }`);
    assert.equal(pinned[3], 'Set-Location $repo');
    assert.equal(core.repoWebUrl(), 'https://github.com/avd-ops/avd-current-state');

    assert.deepEqual(core.setSource({ repoUrl: 'https://github.com/avd-ops/avd-current-state.git' }, engineBlocks).ignored, []);
    assert.match(core.collectCommand({}), /remote set-url origin 'https:\/\/github\.com\/avd-ops\/avd-current-state\.git'; git -C \$repo pull --ff-only --quiet/, 'no ref: follow the default branch');
    assert.equal(core.repoWebUrl(), 'https://github.com/avd-ops/avd-current-state');

    for (const bad of [
      { repoUrl: 'https://evil.example/a/b' },
      { repoUrl: 'https://github.com/contoso/avd-current-state' },
      { repoUrl: "https://github.com/a/b'; rm -rf ~" },
      { repoUrl: 'https://github.com/a/../b' }
    ]) {
      assert.deepEqual(core.setSource(bad, engineBlocks).ignored, ['repoUrl'], JSON.stringify(bad));
      assert.equal(core.collectCommand({}), plain);
    }
    for (const badRef of ['v1.2.0', 'main', '0123456', '0123456789ABCDEF0123456789ABCDEF01234567', "main'; x"]) {
      assert.deepEqual(core.setSource({ repoUrl: 'https://github.com/avd-ops/avd-current-state', ref: badRef }, engineBlocks).ignored, ['ref'], badRef);
    }
    assert.deepEqual(core.setSource({ ref: pinSha }, engineBlocks).ignored, ['ref'], 'a ref needs its repo');
    assert.deepEqual(core.setSource({ repoUrl: 'https://github.com/avd-ops/avd-current-state' }, null).ignored, ['repoUrl'], 'no checker, no value');
  } finally { core.setSource({}, engineBlocks); }
});

test('a report\'s title and body share their placeholders, and a long title is never cut inside one', () => {
  const r = core.buildReport({ stage: 'Analyze', headline: 'Validated Beta Sub', output: 'Alpha Sub then Beta Sub', settings: { subscriptions: 'Alpha Sub\nBeta Sub' } }, redact);
  const inTitle = r.title.match(/<subscription-\d+>/)[0];
  assert.match(r.body, new RegExp(`then ${inTitle}`), 'the same value, the same number');
  const long = core.buildReport({ stage: 'Analyze', headline: `${'x'.repeat(98)} Alpha Sub`, settings: { subscriptions: 'Alpha Sub' } }, redact);
  assert.ok(long.title.length <= 120);
  assert.doesNotMatch(long.title, /<[a-z]*-?\d*$/, 'no half placeholder at the end');
});

test('a report redacts what this repo\'s scripts print, the settings and the operator\'s terms', () => {
  const g = (c) => [c.repeat(8), c.repeat(4), c.repeat(4), c.repeat(4), c.repeat(12)].join('-');
  const output = [
    `[INFO] Authenticated as ${['ops.admin', 'fabrikam.com'].join('@')} in tenant ${g('a')}.`,
    `[INFO] Validating subscription: Fabrikam Production (${g('b')})`,
    `  [FAIL] HostPool-StartVM          /subscriptions/${g('b')}/resourceGroups/rg-fab-avd/providers/Microsoft.DesktopVirtualization/hostpools/hp-fab-01 has Start VM on Connect off`,
    '  [WARN] Profiles-Storage          stfabprofiles01.file.core.windows.net is Standard_LRS on FAB-SRV-07',
    `  [INFO] Workspace                 ${'/home/fabuser/clouddrive'}`,
    '<<<AVDCS-STATE {"schema":"avdcs-state/v1","stage":"analyze","status":"done"} AVDCS-STATE>>>'
  ].join('\n');
  const r = core.buildReport({ description: 'Start VM on Connect shows as failed for Fabrikam', stage: 'Analyze', headline: 'Not ready: 1 fail, 1 warn, 0 pass.', output,
    settings: { subscriptions: 'Fabrikam Production\nFabrikam Dev', resourceGroup: 'rg-fab-avd' }, extraTerms: ['Fabrikam', 'FAB-SRV-07'], runIn: { where: 'cloudshell', shell: 'pwsh' } }, redact);
  for (const v of ['fabrikam.com', 'ops.admin', g('a'), g('b'), 'Fabrikam', 'rg-fab-avd', 'hp-fab-01', 'stfabprofiles01', 'FAB-SRV-07', 'fabuser']) assert.ok(!r.body.includes(v) && !r.title.includes(v), v);
  assert.match(r.body, /Validating subscription: <subscription-1> \(<id-2>\)/);
  assert.match(r.body, /\/resourceGroups\/<group-1>\/providers\/Microsoft\.DesktopVirtualization\/hostpools\/<resource-1> has Start VM/);
  assert.match(r.body, /<storage-1>\.file\.core\.windows\.net is Standard_LRS on <custom-\d>/);
  assert.match(r.body, /^- Stage: Analyze$/m);
  assert.match(r.body, /^- Run in: Cloud Shell, PowerShell$/m);
  assert.match(r.body, /^```text\n\[INFO\]/m, 'the output sits in a fence');
  assert.match(r.body, /AVDCS-STATE \{"schema":"avdcs-state\/v1","stage":"analyze","status":"done"\} AVDCS-STATE>>>/, 'the state line stays readable');
  assert.match(r.body, /<!-- avdcs-portal-report v1 -->/);
  assert.equal(r.title, 'Assessment portal: Not ready: 1 fail, 1 warn, 0 pass.');
  for (const label of ['subscription name', 'resource group', 'resource name', 'storage account']) assert.match(core.reportSummary(r.redaction, redact), new RegExp(`\\d x ${label}\\b`), label);
  const bare = core.buildReport({ stage: 'Review' }, redact);
  assert.equal(bare.title, 'Assessment portal: problem at the Review stage');
  assert.match(bare.body, /_No description given\._/);
  assert.doesNotMatch(bare.body, /Cloud Shell output/, 'no output, no section');
  const again = redact.redact(`${r.body}\nand Fabrikam Dev too`, core.reportOptions({ subscriptions: 'Fabrikam Production\nFabrikam Dev' }, ['Fabrikam'])).text;
  assert.doesNotMatch(again, /Fabrikam/, 'an edited report is redacted again with the same options');
});

test('supply chain & security review: SECURITY.md, docs/threat-model.md, .github/dependabot.yml, sbom.spdx.json, secrets.yml, and 40-char SHA action pins', () => {
  assert.match(read('SECURITY.md'), /# Security policy/);
  assert.match(read('docs/threat-model.md'), /# Threat model: avd-current-state/);
  assert.match(read('.github/dependabot.yml'), /package-ecosystem:\s*"github-actions"/);
  const sbom = JSON.parse(read('sbom.spdx.json'));
  assert.equal(sbom.spdxVersion, 'SPDX-2.3');
  assert.ok(Array.isArray(sbom.packages) && sbom.packages.length > 1);
  assert.match(read('.github/workflows/secrets.yml'), /zricethezav\/gitleaks/);
  const wfDir = join(root, '.github/workflows');
  for (const f of readdirSync(wfDir).filter((n) => n.endsWith('.yml') || n.endsWith('.yaml'))) {
    const text = read(`.github/workflows/${f}`);
    for (const m of text.matchAll(/^\s*-?\s*uses:\s*([^\s#]+)/gm)) {
      assert.match(m[1], /@[0-9a-f]{40}$/, `${f} uses unpinned action reference: ${m[1]}`);
    }
  }
});

test('parses avd-linecheck intake and raw exports, strips free text, and rolls up banded sentiment and userNetworks', () => {
  const intakeExport = JSON.stringify({
    schema: 'avd-assess-user-network/v1',
    allowsClientEndpoints: 'yes',
    outboundUdpAllowed: 'unknown',
    proxyInPath: 'possible',
    targetRegion: 'eastus2',
    targetRegionMedianMs: 28,
    jitterMs: 6,
    candidateRegionsRttMs: { eastus2: 28, centralus: 45 },
    sentiment: { rating: 2, symptoms: ['slow-typing', 'disconnects', 'not-a-symptom'], comment: 'free text must be ignored' }
  });
  const rawExport = JSON.stringify({
    schemaVersion: 1,
    verdict: { status: 'ok' },
    required: [{ id: 'rdweb', status: 'reach' }, { id: ' broker', status: 'reach' }],
    webrtc: { stunStatus: 'block', turnStatus: 'block' },
    connection: { proxyHint: { status: 'likely' } },
    targetRegion: { id: 'eastus2', median: 40 },
    consistency: { jitter: 10 },
    regions: [{ id: 'eastus2', median: 40 }, { id: 'centralus', median: 55 }],
    sentiment: { rating: 1, symptoms: ['sign-in', 'teams-audio-video'], comment: 'never read' }
  });
  const p1 = core.parseLinecheckExport(intakeExport, 'office');
  const p2 = core.parseLinecheckExport(rawExport, 'office');
  assert.equal(p1.error, '');
  assert.equal(p2.error, '');
  assert.equal(p1.entries[0].sentiment.comment, undefined, 'free text never enters normalized entry');
  assert.deepEqual(p1.entries[0].sentiment.symptoms, ['slow-typing', 'disconnects']);

  const rollup = core.summarizeLinecheckExports([...p1.entries, ...p2.entries]);
  assert.deepEqual(rollup.userSentiment, {
    sampleBand: '1-2',
    ratingMedian: 1.5,
    lowRatingShare: 1,
    symptoms: ['slow-typing', 'teams-audio-video', 'disconnects', 'sign-in']
  });
  assert.deepEqual(rollup.reportedSymptoms, ['sign-in-fails', 'disconnects', 'slow-session']);
  assert.equal(rollup.userNetworks.length, 1);
  assert.equal(rollup.userNetworks[0].kind, 'office');
  assert.equal(rollup.userNetworks[0].sampleBand, '1-2');
  assert.equal(rollup.userNetworks[0].outboundUdpAllowed, 'no');
  assert.equal(rollup.userNetworks[0].proxyInPath, 'possible');
  assert.equal(rollup.userNetworks[0].targetRegionRttMs, 34);

  const built = core.buildIntake({
    ...answers,
    reportedSymptoms: rollup.reportedSymptoms,
    userNetworks: rollup.userNetworks,
    userSentiment: rollup.userSentiment
  });
  assert.deepEqual(built.errors, []);
  assert.deepEqual(built.intake.reportedSymptoms, ['sign-in-fails', 'disconnects', 'slow-session']);
  assert.deepEqual(built.intake.userSentiment, rollup.userSentiment);
  assert.equal(built.intake.userNetworks[0].kind, 'office');

  assert.match(core.parseLinecheckExport('{"schema":"other"}').error, /isn't an avd-linecheck export/);
  assert.equal(core.buildIntake({ ...answers, reportedSymptoms: ['none', 'slow-session'] }).intake, null);
  assert.equal(core.buildIntake({ ...answers, userSentiment: { sampleBand: '99', ratingMedian: 3 } }).intake, null);
});

test('correlates user sentiment against assessment findings to surface blind spots and corroborated issues', () => {
  const lowSent = {
    userSentiment: { sampleBand: '10-25', ratingMedian: 2, lowRatingShare: 0.6, symptoms: ['slow-typing', 'disconnects'] },
    reportedSymptoms: ['disconnects', 'slow-session']
  };
  const highSent = {
    userSentiment: { sampleBand: '10-25', ratingMedian: 4.5, lowRatingShare: 0 }
  };
  const allPass = { counts: { gap: 0, warn: 0, unknown: 0, pass: 12 } };
  const hasWarn = { counts: { gap: 1, warn: 2, unknown: 0, pass: 9 } };

  const blindSpot = core.correlateSentimentWithAssessment(lowSent, allPass);
  assert.equal(blindSpot.status, 'blind-spot');
  assert.equal(blindSpot.outcome, 'gap');
  assert.match(blindSpot.label, /Blind spot/);

  const corroborated = core.correlateSentimentWithAssessment(lowSent, hasWarn);
  assert.equal(corroborated.status, 'corroborated');
  assert.equal(corroborated.outcome, 'warn');

  const unfelt = core.correlateSentimentWithAssessment(highSent, hasWarn);
  assert.equal(unfelt.status, 'unfelt-risk');

  const healthy = core.correlateSentimentWithAssessment(highSent, allPass);
  assert.equal(healthy.status, 'healthy');
});

test('builds as-is architecture diagram model, Mermaid, Draw.io XML, SVG, and planMarkdown diagram', () => {
  const { assessment, sha, review } = methodReview();
  const sampleAnswers = {
    existingHub: 'azure-hub',
    identityConstraints: 'entra-only',
    preferredRegions: 'eastus2, centralus'
  };

  const model = core.buildAsIsDiagramModel(assessment, sampleAnswers);
  assert.equal(model.estate, 'est-0a1b2c3d');
  assert.equal(model.intakeContext.existingHub, 'azure-hub');
  assert.equal(model.intakeContext.identityConstraints, 'entra-only');
  assert.deepEqual(model.intakeContext.regions, ['eastus2', 'centralus']);
  assert.equal(model.planes.length, 5);
  assert.equal(model.zones.length, 4);
  const storageZone = model.zones.find((z) => z.id === 'storage');
  assert.equal(storageZone.worst, 'gap');

  const mmd = core.buildAsIsMermaid(assessment, sampleAnswers);
  assert.match(mmd, /^flowchart LR/);
  assert.match(mmd, /Discovery & Context \(est-0a1b2c3d\)/);
  assert.match(mmd, /ZN_storage\["FSLogix Profile Storage \[GAP\]/);

  const drawio = core.buildAsIsDrawio(assessment, sampleAnswers);
  assert.match(drawio, /^<mxfile host="avd-ops\.dev"/);
  assert.match(drawio, /As-Is Assessment Architecture \(est-0a1b2c3d\)/);
  assert.match(drawio, /<mxCell id="zn_2"/);

  const svg = core.buildAsIsSvg(assessment, sampleAnswers);
  assert.match(svg, /^<svg viewBox="0 0 920 330"/);
  assert.match(svg, /As-Is Estate: est-0a1b2c3d/);
  assert.match(svg, /FSLogix Profile Storage \[GAP\]/);

  const { plan, skipped } = core.buildPlan(assessment, sha, review, 'b'.repeat(64), catalog, '2026-10-22');
  const md = core.planMarkdown(plan, skipped, catalog);
  assert.match(md, /## Remediation architecture diagram/);
  assert.match(md, /```mermaid\nflowchart LR\n  EST\["Estate est-0a1b2c3d \(5 planned\)"\]/);
});

test('supports optional C19 design-track intake fields and passes through C21 designTrack summary', () => {
  const valid = core.buildIntake({
    ...answers,
    licenseTier: 'e5',
    licenseSku: 'm365-e5',
    infraPosture: 'near-zero',
    thirdPartySubstitutes: ['siem', 'edr']
  });
  assert.deepEqual(valid.errors, []);
  assert.equal(valid.intake.licenseTier, 'e5');
  assert.equal(valid.intake.licenseSku, 'm365-e5');
  assert.equal(valid.intake.infraPosture, 'near-zero');
  assert.deepEqual(valid.intake.thirdPartySubstitutes, ['siem', 'edr']);

  const noneOnly = core.buildIntake({ ...answers, thirdPartySubstitutes: ['none'] });
  assert.deepEqual(noneOnly.errors, []);
  assert.deepEqual(noneOnly.intake.thirdPartySubstitutes, ['none']);

  const bad = core.buildIntake({
    ...answers,
    licenseTier: 'e9',
    licenseSku: 'm365-pro',
    infraPosture: 'hybrid',
    thirdPartySubstitutes: ['none', 'siem']
  });
  assert.equal(bad.intake, null);
  for (const f of ['licenseTier', 'licenseSku', 'infraPosture', 'thirdPartySubstitutes']) {
    assert.ok(bad.errors.some((e) => e.field === f), f);
  }

  const baseDoc = JSON.parse(read('tests/portal/fixtures/assessment.json'));
  const v2 = {
    ...baseDoc,
    schema: 'avd-assessment/v2',
    designTrack: {
      quadrant: 'q2-e5-near-zero',
      licenseTier: 'e5',
      infraPosture: 'near-zero',
      earE5: { score: 0.833, active: 5, applicable: 6, notApplicable: 1, standing: 'prior' },
      fixedOverheadRatio: { ratio: 0.02, idleMonthlyUsd: 0.5, standing: 'prior' },
      trapsTriggered: []
    }
  };
  const parsed = core.parseAssessment(JSON.stringify(v2));
  assert.equal(parsed.error, '');
  assert.deepEqual(parsed.assessment.designTrack, v2.designTrack);
});

test('supports ADR 0061 C19 intent/waivers and passes through C21 scoped fields', () => {
  const valid = core.buildIntake({
    ...answers,
    isolationClass: 'cleanroom',
    availabilityClass: 'standard-business',
    legacyAuthRequired: 'entra-kerberos-only',
    waivers: [{
      checkId: 'asm-files-private-endpoint',
      scopeId: 'sub-1a2b3c4d',
      reasonCode: 'third-party-equivalent',
      compensatingControlClass: 'service-endpoints-default-deny',
      approverRole: 'security-architect',
      expiryDays: 90,
      approvedOn: '2026-12-22',
      evidenceHash: 'sha256:' + 'a'.repeat(64)
    }]
  });
  assert.deepEqual(valid.errors, []);
  assert.equal(valid.intake.isolationClass, 'cleanroom');
  assert.equal(valid.intake.waivers.length, 1);

  const badWaiver = core.buildIntake({
    ...answers,
    isolationClass: 'airgap-freeform',
    waivers: [{
      checkId: 'asm-files-private-endpoint',
      scopeId: 'sub-1a2b3c4d',
      reasonCode: 'accepted-risk',
      approverRole: 'risk-owner',
      expiryDays: 45,
      approvedOn: '2026-12-22',
      evidenceHash: 'not-a-hash'
    }]
  });
  assert.equal(badWaiver.intake, null);
  assert.ok(badWaiver.errors.some((e) => e.field === 'isolationClass'));
  assert.ok(badWaiver.errors.some((e) => e.field === 'waivers'));

  const baseDoc = JSON.parse(read('tests/portal/fixtures/assessment.json'));
  const v2 = {
    ...baseDoc,
    schema: 'avd-assessment/v2',
    trackFingerprint: 'sha256:' + 'b'.repeat(64),
    provisional: true,
    designScopes: [{ scopeId: 'est-0a1b2c3d', scopeKind: 'est', presetLabel: 'mixed' }],
    constraintResults: [{ ruleId: 'q3-cost-risk-inversion', scopeId: 'sub-1a2b3c4d', class: 'tension', outcome: 'conditional', waivable: true }]
  };
  const parsed = core.parseAssessment(JSON.stringify(v2));
  assert.equal(parsed.error, '');
  assert.equal(parsed.assessment.trackFingerprint, v2.trackFingerprint);
  assert.equal(parsed.assessment.provisional, true);
  assert.deepEqual(parsed.assessment.designScopes, v2.designScopes);
  assert.deepEqual(parsed.assessment.constraintResults, v2.constraintResults);
});

test('H14: pure-JS SHA-256 fallback matches 4 NIST/WebCrypto vectors when crypto.subtle is absent', async () => {
  const vectors = [
    ['empty string', ''],
    ['single-block ASCII', 'abc'],
    ['56-byte NIST boundary', 'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'],
    ['multi-byte UTF-8', 'AVD \u2014 caf\u00e9 \ud83d\ude00']
  ];
  for (const [label, input] of vectors) {
    const expected = createHash('sha256').update(input, 'utf8').digest('hex');
    assert.equal(core.sha256PureHex(input), expected, `${label} (direct pure)`);
    assert.equal(await core.sha256Hex(input), expected, `${label} (WebCrypto)`);
  }
  const origCrypto = globalThis.crypto;
  Object.defineProperty(globalThis, 'crypto', { value: undefined, configurable: true });
  try {
    for (const [label, input] of vectors) {
      const expected = createHash('sha256').update(input, 'utf8').digest('hex');
      assert.equal(await core.sha256Hex(input), expected, `${label} (fallback when crypto absent)`);
    }
  } finally {
    Object.defineProperty(globalThis, 'crypto', { value: origCrypto, configurable: true });
  }
});

test('H4: masking pre-pass and REPORT_PATTERNS redact secrets, PEMs, quoted passwords, GUIDs, multi-label tenants, sovereign domains, IPs, and preserve neutral markers', () => {
  const sample = [
    'password = "my secret with spaces!"',
    '-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQE\n-----END PRIVATE KEY-----',
    'tenant sub.fabrikam.onmicrosoft.com and gov.fabrikam.onmicrosoft.us',
    'macOS /Users/jdoe/work and enclave host.scloud and portal.ic.gov',
    'public IPv4 203.0.113.5/24 and IPv6 2001:db8:85a3::8a2e:370:7334',
    'hex key 0123456789abcdef0123456789abcdef',
    'Bearer abcdefghijklmnopqrstuvwxyz123456',
    'keep contoso.com and 10.x and <tenant-id> intact'
  ].join('\n');
  const masked = core.maskSensitiveText(sample, { privateNames: ['FabrikamCorp'] });
  for (const leak of ['my secret with spaces!', 'MIIEvQIBADANBgkqhkiG9w0BAQE', 'sub.fabrikam', 'gov.fabrikam', 'jdoe', 'host.scloud', 'portal.ic.gov', '203.0.113.5', '2001:db8:85a3::8a2e:370:7334', '0123456789abcdef0123456789abcdef', 'abcdefghijklmnopqrstuvwxyz123456']) {
    assert.ok(!masked.includes(leak), `maskSensitiveText leaked ${leak}`);
  }
  assert.match(masked, /contoso\.com/);
  assert.match(masked, /10\.x/);
  assert.match(masked, /<tenant-id>/);

  const rep = core.buildReport({ stage: 'Analyze', output: sample, settings: {} }, redact);
  for (const leak of ['my secret with spaces!', 'MIIEvQIBADANBgkqhkiG9w0BAQE', 'sub.fabrikam', 'gov.fabrikam', 'jdoe', 'host.scloud', 'portal.ic.gov', '203.0.113.5', '2001:db8:85a3::8a2e:370:7334', '0123456789abcdef0123456789abcdef', 'abcdefghijklmnopqrstuvwxyz123456']) {
    assert.ok(!rep.body.includes(leak), `buildReport leaked ${leak}`);
  }
});

test('M4: validation guards on buildIntake, parseAssessment, startReview, and Mermaid escaping', () => {
  const badNet = core.buildIntake({
    ...answers,
    userNetworks: [{
      kind: 'office',
      allowsClientEndpoints: 'yes',
      outboundUdpAllowed: 'yes',
      proxyInPath: 'no',
      candidateRegionsRttMs: { 'BAD REGION!': 99999 }
    }]
  });
  assert.equal(badNet.intake, null);
  assert.ok(badNet.errors.some((e) => e.field === 'userNetworks'));

  const badSent = core.buildIntake({
    ...answers,
    userNetworks: [{
      kind: 'office',
      allowsClientEndpoints: 'yes',
      outboundUdpAllowed: 'yes',
      proxyInPath: 'no',
      sentiment: { sampleBand: '1-2', ratingMedian: 99 }
    }]
  });
  assert.equal(badSent.intake, null);

  assert.match(core.parseAssessment('{"schema":"avd-assessment/v2","estate":"est-0a1b2c3d","generatedUtc":"2026-10-20T10:00:00Z","results":[],"planes":[]}').error, /planes/);
  assert.match(core.parseAssessment('{"__proto__":{"polluted":true},"schema":"avd-assessment/v1"}').error, /prototype/i);

  const { assessment } = core.parseAssessment(read('tests/portal/fixtures/assessment.json'));
  const rows = core.startReview(assessment, {
    schema: 'avd-assessment-review/v1',
    estate: 'est-0a1b2c3d',
    decisions: [{ check: 'asm-personal-start-vm-on-connect', outcome: 'warn', disposition: 'constructor', reason: 'toString' }]
  });
  assert.equal(rows[0].disposition, '', 'Object.prototype keys must not match REASONS');

  const hostileMmd = core.buildAsIsMermaid(assessment, {
    existingHub: 'azure-hub',
    identityConstraints: 'entra-only',
    preferredRegions: 'eastus2, bad]%%click'
  });
  assert.doesNotMatch(hostileMmd, /%%|\bclick\b|bad\]/);
  assert.match(hostileMmd, /Regions: eastus2/);
});

test('M1/H13: avdcs-portal-state/v1 schema, valid fixture, re-redaction on export, and negative rejections', () => {
  const schema = JSON.parse(read('site/portal/portal-state.schema.json'));
  assert.equal(schema.$schema, 'https://json-schema.org/draft/2020-12/schema');
  assert.equal(schema.additionalProperties, false);
  assert.equal(schema.properties.schemaVersion.const, 'avdcs-portal-state/v1');

  const validRaw = read('tests/portal/fixtures/portal-state-valid.json');
  const ok = core.importPortalState(validRaw);
  assert.equal(ok.error, '', ok.error);
  assert.equal(ok.state.step, 'review');

  const exported = core.exportPortalState({
    ...ok.state,
    settings: { ...ok.state.settings, subscriptions: 'FabrikamProd' },
    notes: { other: 'Bearer mysecretbearertoken12345678' },
    rawPaste: 'should never be exported'
  }, { redact });
  assert.equal(exported.state.rawPaste, undefined);
  assert.doesNotMatch(exported.json, /mysecretbearertoken12345678/);
  assert.doesNotMatch(exported.json, /FabrikamProd/);

  assert.match(core.importPortalState(read('tests/portal/fixtures/portal-state-invalid-unknown-key.json')).error, /unsupported property/i);
  assert.match(core.importPortalState(read('tests/portal/fixtures/portal-state-invalid-raw-paste.json')).error, /unredacted secret/i);

  const over512 = JSON.stringify({
    schemaVersion: 'avdcs-portal-state/v1',
    step: 'collect',
    settings: {},
    answers: {},
    notes: { other: 'a'.repeat(530000) },
    intakeBuilt: false
  });
  assert.match(core.importPortalState(over512).error, /524288 bytes/);

  let deep = 'leaf';
  for (let i = 0; i < 36; i++) deep = { nested: deep };
  assert.match(core.importPortalState(JSON.stringify({ schemaVersion: 'avdcs-portal-state/v1', step: 'collect', settings: {}, answers: { userSentiment: deep }, notes: {}, intakeBuilt: false })).error, /depth/i);

  assert.match(core.importPortalState('{"schemaVersion":"avdcs-portal-state/v1","step":"collect","settings":{},"answers":{},"notes":{},"intakeBuilt":false,"__proto__":{"a":1}}').error, /prototype/i);
});
