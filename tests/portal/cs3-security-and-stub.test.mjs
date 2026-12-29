// PR-CS-3 verification tests:
// - runin-cloud radio wiring, Preview label, and CLI -Cloud behavior
// - Stage 4 -Assess command mismatch fix
// - ADR 0055 section 2 F1 crafted-input rejections and parameter allowlists
// - scripts/Build-GhPagesStub.mjs deterministic stub output and open-redirect safety
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';
import vm from 'node:vm';

import { ALLOWED_ORIGIN, STUBS, assertTargetUrl } from '../../scripts/Build-GhPagesStub.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const core = createRequire(import.meta.url)('../../site/portal/assess-core.js');

function listFilesRecursive(dir, base = dir) {
  const out = [];
  for (const ent of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, ent.name);
    if (ent.isDirectory()) out.push(...listFilesRecursive(full, base));
    else out.push(full.slice(base.length + 1).replace(/\\/g, '/'));
  }
  return out.sort();
}

test('runin-cloud radio is wired to portal state and commands with US Gov Preview label', () => {
  const html = read('site/portal/index.html');
  const js = read('site/portal/portal.js');
  assert.match(html, /name="runin-cloud" value="commercial" checked><span>Commercial<\/span>/);
  assert.match(html, /name="runin-cloud" value="usgov"><span>Azure US Gov \/ GCC High \(Preview\)<\/span>/);
  assert.match(js, /input\[name="runin-cloud"\]/);
  assert.match(js, /state\.settings\.cloud = i\.value === 'usgov' \? 'usgov' : 'commercial'/);
  assert.match(js, /core\.readerCommand\(state\.settings\)/);
  assert.match(js, /syncCloud\(\)/);

  const commercialCollect = core.collectCommand({ cloud: 'commercial' });
  assert.doesNotMatch(commercialCollect, /-Cloud\b/);
  assert.doesNotMatch(commercialCollect, /AzureUSGovernment/);

  const usgovCollect = core.collectCommand({ cloud: 'usgov' });
  assert.match(usgovCollect, /-Cloud 'usgov'/);
  assert.match(usgovCollect, /Connect-AzAccount -Environment AzureUSGovernment -UseDeviceAuthentication/);

  const commercialAnalyze = core.analyzeCommand({ cloud: 'commercial', resourceGroup: 'rg-avd' });
  assert.doesNotMatch(commercialAnalyze, /-Cloud\b/);

  const usgovAnalyze = core.analyzeCommand({ cloud: 'usgov', resourceGroup: 'rg-avd' });
  assert.match(usgovAnalyze, /-Cloud 'usgov'/);
  assert.match(usgovAnalyze, /Connect-AzAccount -Environment AzureUSGovernment -UseDeviceAuthentication/);

  const usgovReader = core.readerCommand({ cloud: 'usgov' });
  assert.match(usgovReader, /Connect-AzAccount -Environment AzureUSGovernment -UseDeviceAuthentication/);
  assert.doesNotMatch(core.readerCommand({ cloud: 'commercial' }), /AzureUSGovernment/);
});

test('Stage 3 and Stage 4 accurately name avd_current_state_facts.ps1 -Assess and avd-assessment-<timestamp>.json', () => {
  const html = read('site/portal/index.html');
  assert.match(html, /avd_current_state_facts\.ps1 -PackagePath \$out -KeyPath \(Join-Path \$out 'estate\.key'\) -OutputPath \$out -Assess -IntakePath \(Join-Path \$out 'intake\.json'\)/);
  assert.match(html, /avd-assessment-&lt;timestamp&gt;\.json/);
  assert.match(html, /id="review-interrogate-hint"[\s\S]*avd_current_state_facts\.ps1 -Assess -IntakePath/);

  const bad = core.parseAssessment('{not json');
  assert.equal(bad.assessment, null);
  assert.match(bad.error, /avd_current_state_facts\.ps1 -Assess/);
  assert.match(bad.error, /avd-assessment-<timestamp>\.json/);
});

test('ADR 0055 section 2 F1 rejects all forbidden characters and never silently strips them', () => {
  const crafted = [
    ['ASCII single quote', "Contoso'Prod"],
    ['left smart single quote U+2018', 'Contoso\u2018Prod'],
    ['right smart single quote U+2019', 'Contoso\u2019Prod'],
    ['low-9 smart quote U+201A', 'Contoso\u201aProd'],
    ['reversed smart quote U+201B', 'Contoso\u201bProd'],
    ['CR newline', 'Contoso\rProd'],
    ['LF newline', 'Contoso\nProd'],
    ['leading LF before trim', '\nContoso'],
    ['trailing CR before trim', 'Contoso\r'],
    ['C0 NUL U+0000', 'Contoso\u0000Prod'],
    ['C0 BEL U+0007', 'Contoso\u0007Prod'],
    ['C0 ESC U+001B', 'Contoso\u001bProd'],
    ['DEL U+007F', 'Contoso\u007fProd'],
    ['C1 PAD U+0080', 'Contoso\u0080Prod'],
    ['C1 NEL U+0085', 'Contoso\u0085Prod'],
    ['C1 CSI U+009B', 'Contoso\u009bProd'],
    ['C1 APC U+009F', 'Contoso\u009fProd'],
    ['bidi LRE U+202A', 'Contoso\u202aProd'],
    ['bidi RLE U+202B', 'Contoso\u202bProd'],
    ['bidi PDF U+202C', 'Contoso\u202cProd'],
    ['bidi LRO U+202D', 'Contoso\u202dProd'],
    ['bidi RLO U+202E', 'Contoso\u202eProd'],
    ['bidi LRI U+2066', 'Contoso\u2066Prod'],
    ['bidi RLI U+2067', 'Contoso\u2067Prod'],
    ['bidi FSI U+2068', 'Contoso\u2068Prod'],
    ['bidi PDI U+2069', 'Contoso\u2069Prod'],
    ['Unicode Tag U+E0000', 'Contoso\u{e0000}Prod'],
    ['Unicode Tag U+E0001', 'Contoso\u{e0001}Prod'],
    ['Unicode Tag U+E0041', 'Contoso\u{e0041}Prod'],
    ['Unicode Tag U+E007F', 'Contoso\u{e007f}Prod'],
    ['zero-width space U+200B', 'Contoso\u200bProd'],
    ['zero-width non-joiner U+200C', 'Contoso\u200cProd'],
    ['zero-width joiner U+200D', 'Contoso\u200dProd'],
    ['LRM U+200E', 'Contoso\u200eProd'],
    ['RLM U+200F', 'Contoso\u200fProd'],
    ['BOM/ZWNBSP U+FEFF', '\ufeffContoso']
  ];

  for (const [label, value] of crafted) {
    assert.throws(() => core.psQuote(value), /forbidden character/, `psQuote must reject ${label}`);
    assert.throws(() => core.analyzeCommand({ validationSubscription: value }), /forbidden character/, `validationSubscription must reject ${label}`);
    assert.throws(() => core.analyzeCommand({ resourceGroup: value }), /forbidden character/, `resourceGroup must reject ${label}`);
    if (value !== 'Contoso\nProd' && value !== '\nContoso') {
      assert.throws(() => core.collectCommand({ subscriptions: value }), /forbidden character/, `subscriptions must reject ${label}`);
    }
  }

  // Parameter allowlists reject unknown clouds and planes
  assert.throws(() => core.collectCommand({ cloud: 'secret' }), /commercial or usgov/);
  assert.throws(() => core.analyzeCommand({ cloud: 'usgov; calc' }), /forbidden character|commercial or usgov/);
  assert.throws(() => core.readerCommand({ cloud: 'dod' }), /commercial or usgov/);
  assert.throws(() => core.collectCommand({ planes: ['azure', 'invalid-plane'] }), /Unsupported control plane/);
  assert.throws(() => core.analyzeCommand({ planes: ["azure'"] }), /forbidden character/);
  assert.throws(() => core.collectCommand({ subscriptions: 'Sub A\r\nSub B' }), /forbidden character/);
});

test('Build-GhPagesStub emits exactly 5 locked redirect stubs preserving query and fragment safely', () => {
  const tmp = mkdtempSync(join(tmpdir(), 'avdcs-pages-stub-'));
  try {
    const scriptPath = join(root, 'scripts/Build-GhPagesStub.mjs');
    execFileSync(process.execPath, [scriptPath, '--out-dir', tmp], { cwd: root, stdio: 'pipe' });
    const files = listFilesRecursive(tmp);
    assert.deepEqual(files, [
      '404.html',
      'index.html',
      'interrogate/index.html',
      'portal/index.html',
      'status/index.html'
    ]);

    for (const stub of STUBS) {
      const html = readFileSync(join(tmp, stub.relPath), 'utf8');
      assert.doesNotMatch(html, /[^\x00-\x7e]/, `${stub.relPath}: ASCII only`);
      assert.doesNotMatch(html, /\r/, `${stub.relPath}: LF only`);
      assert.match(html, /Read-only community tool\. Use at your own risk\. No warranty\./, stub.relPath);
      assert.doesNotMatch(html, /not for production/i, stub.relPath);
      assert.doesNotMatch(html, /portal\.js|assess-core\.js|assess-catalog\.js|status\.js|interrogate-ui\.(?:js|mjs)|interrogate-core\.js|workload-plan-core\.js|pricing-catalog-pin\.js|pricing-catalog-data\.js|interrogation-pack-pin\.js|interrogation-pack-data\.js|engine\//i, stub.relPath);
      assert.match(html, new RegExp(`<meta http-equiv="refresh" content="0; url=${stub.target.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}">`));
      assert.match(html, new RegExp(`<link rel="canonical" href="${stub.target.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}">`));
      assert.doesNotMatch(html, /innerHTML|outerHTML|document\.write|\beval\s*\(|new Function/);

      // Run the emitted inline redirect script in a sandbox with ?state= and #fragment.
      const scriptMatch = html.match(/<script>\n([\s\S]*?)\n<\/script>/);
      assert.ok(scriptMatch, `${stub.relPath}: missing inline redirect script`);
      const replaced = [];
      const ctx = vm.createContext({
        URL,
        window: {
          location: {
            search: '?state=abc123&next=https://evil.example',
            hash: '#step-2',
            replace(href) { replaced.push(href); }
          }
        }
      });
      vm.runInContext(scriptMatch[1], ctx);
      assert.equal(replaced.length, 1, stub.relPath);
      const outUrl = new URL(replaced[0]);
      assert.equal(outUrl.origin, ALLOWED_ORIGIN, stub.relPath);
      assert.equal(outUrl.pathname, new URL(stub.target).pathname, stub.relPath);
      assert.equal(outUrl.search, '?state=abc123&next=https://evil.example', stub.relPath);
      assert.equal(outUrl.hash, '#step-2', stub.relPath);
    }

    // Reject untrusted origins in generator helper.
    assert.throws(() => assertTargetUrl('https://evil.example/workbench/assess/'), /must stay on/);
    assert.throws(() => assertTargetUrl('http://avd-ops.app/workbench/assess/'), /must stay on/);
    assert.throws(() => assertTargetUrl('javascript:alert(1)'), /must stay on/);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
