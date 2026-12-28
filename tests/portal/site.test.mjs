// The assessment portal page (site/portal/, docs/assessment-portal-spec.md): the notice, the avd-ops design
// system vendored at one version, no request to another site, and nothing that writes to Azure.
// Run: node --test "tests/portal/*.test.mjs"
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
const read = (f) => readFileSync(join(root, f), 'utf8');
const pages = ['site/index.html', 'site/portal/index.html', 'site/status/index.html'];
const scripts = ['site/assets/portal-theme.js', 'site/portal/portal-config.js', 'site/portal/assess-catalog.js', 'site/portal/assess-core.js', 'site/portal/portal.js', 'site/status/status.js'];

test('the notice comes before the step list, and each script carries it', () => {
  const html = read('site/portal/index.html');
  const top = html.split('<ol class="wz-list"')[0];
  assert.match(top, /Read-only community tool\. Use at your own risk\. No warranty\./);
  assert.match(top, /without warranty of any kind/);
  assert.match(top, /Not affiliated with, endorsed by or supported by my employer or Microsoft\./);
  assert.doesNotMatch(top, /Not for production/i);
  assert.match(read('site/index.html'), /Read-only community tool\. Use at your own risk\. No warranty\./);
  assert.doesNotMatch(read('site/index.html'), /Not for production/i);
  for (const f of scripts) assert.match(read(f).split('\n')[0], /Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft\./, f);
});

test('the avd-ops design system is vendored at one version and nothing else is loaded', () => {
  const v = (f, re) => (read(f).match(re) || [])[1];
  const base = v('site/assets/avd-ops.css', /^\/\* avd-ops design system (v\d+\.\d+\.\d+) /);
  assert.ok(base, 'version line');
  assert.equal(v('site/assets/avd-ops-portal.css', /^\/\* avd-ops portal components (v\d+\.\d+\.\d+) /), base);
  for (const [, src] of read('site/assets/avd-ops.css').matchAll(/url\("([^"]+)"\)/g)) assert.ok(existsSync(join(root, 'site/assets', src)), src);
  for (const [f, re] of [['site/assets/avd-ops-shell.css', /^\/\* avd-ops app shell (v\d+\.\d+\.\d+) /], ['site/assets/theme.js', /^\/\* avd-ops theme and drawer (v\d+\.\d+\.\d+) /]]) assert.equal(v(f, re), base, f);
  const defined = new Set([...read('site/assets/avd-ops.css').matchAll(/(--[\w-]+):/g)].map((m) => m[1]));
  for (const [page, cssFile] of [['site/portal/index.html', 'site/portal/portal.css'], ['site/status/index.html', 'site/status/status.css']]) {
    const html = read(page);
    assert.match(html, /<body class="portal shell">/, page);
    assert.doesNotMatch(html, /<style\b/i, `${page}: no inline <style> blocks`);
    assert.doesNotMatch(html, /style="/, `${page}: no inline styles`);
    const css = read(cssFile);
    assert.doesNotMatch(css, /#[0-9a-fA-F]{3,8}\b|\brgba?\s*\(|:root|@font-face/i, `${cssFile}: hex-free, token-only CSS`);
    for (const [, t] of css.matchAll(/var\((--[\w-]+)/g)) assert.ok(defined.has(t), `${cssFile}: ${t} is not an avd-ops token`);
  }
});

test('no request to another site: every src and stylesheet is local, SRI pinned, defer set, and scripts have zero banned sinks', () => {
  for (const f of pages) {
    const html = read(f);
    for (const [, url] of html.matchAll(/<(?:script|link|img)[^>]+(?:src|href)="([^"]+)"/g)) {
      assert.doesNotMatch(url, /^(https?:)?\/\//, `${f}: ${url}`);
      assert.ok(existsSync(join(root, dirname(f), url.split('#')[0])), `${f}: ${url} resolves`);
    }
    if (f === 'site/portal/index.html' || f === 'site/status/index.html') {
      assert.doesNotMatch(html, /\.\.\/assets\/theme\.js/, `${f}: must use portal-theme.js, not legacy theme.js`);
      for (const m of html.matchAll(/<(?:script|link)\b([^>]+)>/g)) {
        const attrs = m[1];
        const refMatch = attrs.match(/(?:src|href)="([^"]+)"/);
        if (!refMatch) continue;
        const target = refMatch[1];
        if (/rel="icon"/.test(attrs)) continue;
        const sri = (attrs.match(/integrity="(sha384-[A-Za-z0-9+/=]+)"/) || [])[1];
        assert.ok(sri, `${f}: missing sha384 integrity on ${target}`);
        assert.match(attrs, /crossorigin="anonymous"/, `${f}: missing crossorigin="anonymous" on ${target}`);
        const resolved = join(root, dirname(f), target.split('#')[0]);
        const actual = 'sha384-' + createHash('sha384').update(readFileSync(resolved)).digest('base64');
        assert.equal(sri, actual, `${f}: SRI mismatch for ${target}`);
        if (/src=/.test(attrs) && target !== '../assets/portal-theme.js') {
          assert.match(attrs, /\bdefer\b/, `${f}: body script ${target} must have defer`);
        }
      }
    }
  }
  for (const f of scripts.concat(readdirSync(join(root, 'site/assets/engine')).map((e) => `site/assets/engine/${e}`))) {
    const js = read(f);
    assert.doesNotMatch(js, /\bfetch\s*\(|XMLHttpRequest|WebSocket|EventSource|sendBeacon|importScripts|\beval\s*\(|new Function/, f);
    assert.doesNotMatch(js, /innerHTML|outerHTML|insertAdjacentHTML|document\.write/, `${f}: text goes in with textContent`);
    if (f !== 'site/assets/engine/redact.js' && f !== 'site/assets/engine/core.js') {
      assert.doesNotMatch(js, /\.style\.\w+\s*=|setAttribute\(\s*['"]style['"]|<img[^>]+src=["']?(?:data:|blob:)/i, `${f}: zero style or data/blob img sinks`);
    }
  }
  const pTheme = read('site/assets/portal-theme.js');
  assert.doesNotMatch(pTheme, /applyAdopter|PALETTES|FONTS|createElement\(\s*['"]style['"]\s*\)|customCss|wireCustomizer/, 'portal-theme.js must be CSP-safe');
  assert.doesNotMatch(read('site/portal/portal.js'), /localStorage\.setItem\(\s*['"]avdcs-portal-v1['"]/, 'portal.js must not persist avdcs-portal-v1');
  const urls = [...read('site/portal/assess-core.js').matchAll(/https?:\/\/[^\s'"`]+/g)].map((m) => m[0]);
  assert.deepEqual([...new Set(urls)].sort(), ['https://github.com/avd-ops/avd-current-state', 'https://github.com/avd-ops/avd-current-state.git'], 'only allowlisted repo URLs in assess-core.js');
});

test('American English and ASCII in the page and the scripts', () => {
  for (const f of pages.concat(scripts)) {
    const t = read(f);
    assert.doesNotMatch(t, /[^\x00-\x7e]/, `${f}: ASCII only (use entities or escapes)`);
    assert.doesNotMatch(t, /\b(colour|organis|behaviour|licence|analys(e|ing)\b|catalogue|centre)\w*/i, `${f}: American English`);
  }
});

// The portal opens in the avd-ops shell (avd-ops docs/design-system.md, "Shell"): the brand bar with the Docs,
// Deploy and Assess switcher (Assess is this page) and the theme button, but no side list or menu.
test('the portal opens in the avd-ops shell bar, with the credit line', () => {
  const html = read('site/portal/index.html');
  assert.match(html, /<link rel="stylesheet" href="\.\.\/assets\/avd-ops-shell\.css"[^>]*>\s*<link rel="stylesheet" href="portal\.css"[^>]*>\s*<script src="\.\.\/assets\/portal-theme\.js"[^>]*><\/script>/);
  const bar = (html.match(/<header class="bar">([\s\S]*?)<\/header>/) || [])[1] || '';
  assert.match(bar, /<a class="brand" href="https:\/\/avd-ops\.dev\/"><img class="mark" src="\.\.\/assets\/brand\/mark\.svg" alt="" width="44" height="44"><span class="name"><span class="word">avd-ops<\/span><span class="tag">See, then act<\/span><\/span><\/a>/, 'brand as in the horizontal lockup');
  // The research notice sits in the bar (design system 2.3.0): a pill that opens to the full text.
  const notice = (bar.match(/<details class="notice" id="disclaimer">([\s\S]*?)<\/details>/) || [])[1] || '';
  assert.match(notice, /<strong class="short">Use at your own risk<\/strong>/);
  assert.match(notice, /Read-only community tool\. Use at your own risk\. No warranty\./);
  assert.match(notice, /without warranty of any kind/);
  assert.match(notice, /MIT License/);
  assert.match(notice, /Not affiliated with, endorsed by or supported by my employer or Microsoft\./);
  assert.match(notice, /not a production-readiness certification, a compliance attestation or a security audit\./);
  assert.doesNotMatch(notice, /Not for production/i);
  assert.match(bar, /<a href="https:\/\/avd-ops\.dev\/">Docs<\/a><a href="https:\/\/avd-ops\.app\/workbench\/">Workbench<\/a><a href="https:\/\/avd-ops\.app\/deploy\/">Deploy<\/a><a href="\.\/" aria-current="page">Assess<\/a><a href="https:\/\/avd-ops\.app\/benchmark\/">Benchmark<\/a><a href="https:\/\/avd-ops\.dev\/blog\/index\.html">Blog<\/a><a href="https:\/\/avd-ops\.app\/status\/">Status<\/a>/);
  assert.match(html, /https:\/\/avd-ops\.app\/interrogate\//);
  const statusHtml = read('site/status/index.html');
  const statusBar = (statusHtml.match(/<header class="bar">([\s\S]*?)<\/header>/) || [])[1] || '';
  assert.match(statusBar, /<a href="https:\/\/avd-ops\.dev\/">Docs<\/a><a href="https:\/\/avd-ops\.app\/workbench\/">Workbench<\/a><a href="https:\/\/avd-ops\.app\/deploy\/">Deploy<\/a><a href="https:\/\/avd-ops\.app\/assess\/">Assess<\/a><a href="https:\/\/avd-ops\.app\/benchmark\/">Benchmark<\/a><a href="https:\/\/avd-ops\.dev\/blog\/index\.html">Blog<\/a><a href="\.\/" aria-current="page">Status<\/a>/);
  assert.match(statusHtml, /href="\.\.\/portal\/"/);
  assert.match(statusHtml, /href="https:\/\/avd-ops\.app\/workbench\/"/);
  assert.doesNotMatch(statusHtml, /\/assistant\//);
  const rootHtml = read('site/index.html');
  assert.match(rootHtml, /avd-ops\.app\/workbench\/assess\//);
  assert.match(rootHtml, /content="0; url=portal\/"/);
  assert.match(html, /Azure US Gov \/ GCC High \(Preview\)/);
  assert.match(bar, /class="iconbtn dev"/);
  assert.match(bar, /class="iconbtn theme"/);
  assert.match(html, /Assessment Report \(<code>assessment\.json<\/code><span class="dev-id">, C21<\/span>\)/);
  assert.match(html, /Discovery Intake \(<code>intake\.json<\/code><span class="dev-id">, C19<\/span>\)/);
  assert.match(statusHtml, /class="iconbtn dev"/);
  assert.match(statusHtml, /Five-Plane Architecture<span class="dev-id"> \(Decision 0009\)<\/span>/);
  assert.match(statusHtml, /Estate Facts<span class="dev-id"> \(C11\)<\/span>/);
  assert.doesNotMatch(html, /class="iconbtn menu"|class="side"/, 'no side list in a portal');
  assert.match(html, /<p class="credit">A <a href="https:\/\/prignano\.ai\/">prignano\.ai<\/a> production<\/p>/);
});

// design-system.lock.json records the avd-ops tag and commit the copy came from and the hashes of its MANIFEST.json,
// so a local edit to a vendored file fails here; this repo's own styles go in the page, never in the copy.
test('the vendored files match the hashes in design-system.lock.json', () => {
  const lock = JSON.parse(read('site/assets/design-system.lock.json'));
  assert.match(lock.tag, /^ds-v\d+\.\d+\.\d+$/);
  assert.match(lock.commit, /^[0-9a-f]{40}$/);
  assert.ok(read('site/assets/avd-ops.css').startsWith(`/* avd-ops design system ${lock.tag.slice(3)} `), 'the lock names the copy\'s version');
  for (const [f, sha] of Object.entries(lock.files)) {
    assert.equal(createHash('sha256').update(readFileSync(join(root, 'site/assets', f))).digest('hex'), sha, f);
  }
});

test('the vendored disclaimer.json matches disclaimer.lock.json and synced notices are current', () => {
  const lock = JSON.parse(read('site/assets/disclaimer.lock.json'));
  assert.equal(lock.source, 'avd-ops/avd-ops');
  assert.equal(lock.path, 'disclaimer.json');
  assert.match(lock.commit, /^[0-9a-f]{40}$/);
  assert.match(lock.sha256, /^[0-9a-f]{64}$/);
  const actual = createHash('sha256').update(readFileSync(join(root, 'site/assets/disclaimer.json'))).digest('hex');
  assert.equal(actual, lock.sha256, 'site/assets/disclaimer.json hash mismatch');
  execFileSync(process.execPath, [join(root, 'scripts/sync-disclaimer.mjs'), '--check'], { cwd: root, stdio: 'pipe' });
});

// engine.lock.json records the avd-ops portal engine tag and commit the copy came from and each file's hash from
// that commit's MANIFEST.json (avd-ops docs/portal-engine-spec.md, section 6.5). This portal makes no requests, so
// it takes the pure files only: never probe.js.
test('the portal engine copy matches engine.lock.json, needs nothing unlisted, and the page loads it first', () => {
  const lock = JSON.parse(read('site/assets/engine.lock.json'));
  assert.match(lock.tag, /^pe-v\d+\.\d+\.\d+$/);
  assert.match(lock.commit, /^[0-9a-f]{40}$/);
  const present = readdirSync(join(root, 'site/assets/engine')).sort();
  assert.deepEqual(present, Object.keys(lock.files).sort(), 'every engine file is listed and every listed file is present');
  assert.ok(!present.includes('probe.js'), 'no network file');
  const needs = [];
  for (const [f, sha] of Object.entries(lock.files)) {
    const text = readFileSync(join(root, 'site/assets/engine', f));
    assert.equal(createHash('sha256').update(text).digest('hex'), sha, f);
    assert.ok(text.toString().startsWith(`/* avd-ops portal engine ${lock.tag.slice(3)}: ${f}. `), `${f} is ${lock.tag}`);
    for (const [, need] of text.toString().matchAll(/require\('\.\/([\w-]+\.js)'\)/g)) {
      assert.ok(lock.files[need], `${f} needs ${need}`);
      needs.push([f, need]);
    }
  }
  const html = read('site/portal/index.html');
  const at = (src) => html.indexOf(`src="${src}"`);
  assert.ok(at('../assets/engine/core.js') >= 0, 'core.js is loaded');
  for (const [f, need] of needs) assert.ok(at(`../assets/engine/${need}`) >= 0 && at(`../assets/engine/${need}`) < at(`../assets/engine/${f}`), `${need} loads before ${f}`);
  for (const f of Object.keys(lock.files)) assert.ok(at(`../assets/engine/${f}`) >= at('../assets/engine/core.js') && at(`../assets/engine/${f}`) < at('assess-core.js'), `${f} loads after core.js and before assess-core.js`);
});

// The portal is the avd-ops wizard (avd-ops docs/design-system.md, "Wizard"): steps down the left, one step on
// screen at a time, each opening with its title and one purpose line, Back and Next along the bottom.
test('the portal is a wizard: every step has its screen, a title and one purpose line', () => {
  const html = read('site/portal/index.html');
  const js = read('site/portal/portal.js');
  assert.match(html, /<main class="wz-layout">\s*<header class="top wz-rail">/);
  assert.match(html, /<ol class="wz-list" id="steps"[^>]*><\/ol>\s*<ol class="wz-progress" id="steps-bar"[^>]*><\/ol>/);
  assert.match(html, /<nav class="wz-nav wide"[^>]*><div class="in">[\s\S]*?id="back"[\s\S]*?id="where"[\s\S]*?id="next"/);
  const steps = [...js.match(/const STEPS = \[([\s\S]*?)\];/)[1].matchAll(/id: '(\w+)', stage: '(\w+)'/g)];
  assert.deepEqual([...new Set(steps.map((m) => m[2]))], ['collect', 'discover', 'analyze', 'review', 'plan'], 'the five stages, in order');
  for (const [, id] of steps) {
    const sec = (html.match(new RegExp(`<section class="wz-stage[^"]*" id="stage-${id}" data-step="${id}"[^>]*>([\\s\\S]*?)</section>`)) || [])[1];
    assert.ok(sec, `${id} has a screen`);
    assert.match(sec, new RegExp(`^\\s*<h2 id="${id}-title">[^<]+</h2>\\s*<p class="purpose">`), `${id} opens with its title and purpose line`);
    let purpose = '';
    let inTag = false;
    for (const ch of sec.match(/<p class="purpose">([\s\S]*?)<\/p>/)[1]) {
      if (ch === '<') inTag = true;
      else if (ch === '>') inTag = false;
      else if (!inTag) purpose += ch;
    }
    assert.ok(purpose.length <= 100, `${id}: the purpose line is one short line`);
  }
  assert.equal([...html.matchAll(/<section class="wz-stage/g)].length, steps.length, 'one screen per step');
  for (const s of ['settings-panel', 'report-panel']) assert.match(html, new RegExp(`<section class="sheet hidden" id="${s}" role="dialog" aria-modal="true"`), s);
});

test('the status dashboard parses C11+C21+C25 contracts and provides the lab bundle preset', () => {
  const html = read('site/status/index.html');
  const js = read('site/status/status.js');
  assert.match(html, /id="load-sandbox-bundle-btn"/);
  assert.match(html, /value="sandbox"/);
  assert.match(js, /function buildDashboardFromContracts\(/);
  assert.match(js, /avd-current-state-facts\/v1/);
  assert.match(js, /avd-assessment\/v1/);
  assert.match(js, /avd-status-bundle\/v1/);
});
