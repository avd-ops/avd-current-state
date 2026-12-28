// Generates minimal static GitHub Pages redirect stubs pointing to https://avd-ops.app.
// Zero interactive portal bundle or JS engine is copied.
// Usage: node scripts/Build-GhPagesStub.mjs [--out-dir <dir>]
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
export const ALLOWED_ORIGIN = 'https://avd-ops.app';
const LICENSE_URL = 'https://github.com/avd-ops/avd-current-state/blob/main/LICENSE';

export const STUBS = [
  { relPath: 'index.html', title: 'AVD Assessment Portal', target: 'https://avd-ops.app/workbench/assess/' },
  { relPath: 'portal/index.html', title: 'AVD Assessment Portal', target: 'https://avd-ops.app/workbench/assess/' },
  { relPath: 'interrogate/index.html', title: 'Deterministic Design Interrogation', target: 'https://avd-ops.app/interrogate/' },
  { relPath: 'status/index.html', title: 'AVD Estate Status Dashboard', target: 'https://avd-ops.app/status/' },
  { relPath: '404.html', title: 'AVD Assessment Portal', target: 'https://avd-ops.app/workbench/assess/' }
];

function escapeHtml(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function loadReadonlyNotice() {
  const raw = readFileSync(join(root, 'site/assets/disclaimer.json'), 'utf8');
  const data = JSON.parse(raw);
  const p = data && data.profiles && data.profiles.readonly;
  if (!p || typeof p.summaryLong !== 'string' || typeof p.affiliation !== 'string' || typeof p.warranty !== 'string') {
    throw new Error('Missing profiles.readonly fields in site/assets/disclaimer.json');
  }
  return {
    summaryLong: p.summaryLong,
    affiliation: p.affiliation,
    warrantyHtml: escapeHtml(p.warranty).replace('MIT License', `<a href="${LICENSE_URL}">MIT License</a>`)
  };
}

export function assertTargetUrl(target) {
  const parsed = new URL(target);
  if (parsed.origin !== ALLOWED_ORIGIN || parsed.protocol !== 'https:') {
    throw new Error(`Redirect target must stay on ${ALLOWED_ORIGIN}: ${target}`);
  }
  return parsed.href;
}

export function buildStubHtml({ title, target }, notice) {
  const safeTarget = assertTargetUrl(target);
  const escTitle = escapeHtml(title);
  const escTarget = escapeHtml(safeTarget);
  const escSummary = escapeHtml(notice.summaryLong);
  const escAffiliation = escapeHtml(notice.affiliation);
  const lines = [
    '<!doctype html>',
    '<html lang="en">',
    '<head>',
    '<meta charset="utf-8">',
    '<meta name="viewport" content="width=device-width, initial-scale=1">',
    `<title>${escTitle} &mdash; Moved to avd-ops.app</title>`,
    `<link rel="canonical" href="${escTarget}">`,
    `<meta http-equiv="refresh" content="0; url=${escTarget}">`,
    '<style>body{font-family:system-ui,-apple-system,sans-serif;line-height:1.5;max-width:44rem;margin:2rem auto;padding:0 1rem;color:#152232;background:#f7f9fb}.warn{border:1px solid #cbd5e1;background:#fff;padding:.75rem 1rem;border-radius:6px;font-size:.9rem}a{color:#0b7a6e}</style>',
    '<script>',
    '(function () {',
    '  "use strict";',
    `  var origin = ${JSON.stringify(ALLOWED_ORIGIN)};`,
    `  var target = ${JSON.stringify(safeTarget)};`,
    '  try {',
    '    var next = new URL(target);',
    '    if (next.origin !== origin || next.protocol !== "https:") return;',
    '    if (window.location.search) next.search = window.location.search;',
    '    if (window.location.hash) next.hash = window.location.hash;',
    '    if (next.origin === origin && next.protocol === "https:") {',
    '      window.location.replace(next.href);',
    '    }',
    '  } catch (e) {',
    '    /* Keep the static link below. */',
    '  }',
    '})();',
    '</script>',
    '</head>',
    '<body>',
    '<main>',
    `<h1>${escTitle}</h1>`,
    `<p class="warn"><strong>${escSummary}</strong> ${escAffiliation} ${notice.warrantyHtml}</p>`,
    `<p>This page is hosted at <a href="${escTarget}">${escTarget}</a>.</p>`,
    '<p><small>GitHub Pages serves redirect stubs only; the interactive offline portal ships in the release toolkit archive.</small></p>',
    '</main>',
    '</body>',
    '</html>',
    ''
  ];
  const html = lines.join('\n');
  if (/[^\x00-\x7e]/.test(html)) {
    throw new Error(`Non-ASCII character emitted in stub for ${safeTarget}`);
  }
  return html;
}

export function buildGhPagesStub(outDir) {
  const targetDir = resolve(outDir || join(root, 'dist/pages'));
  const notice = loadReadonlyNotice();
  const written = [];
  for (const stub of STUBS) {
    const outPath = join(targetDir, stub.relPath);
    mkdirSync(dirname(outPath), { recursive: true });
    writeFileSync(outPath, buildStubHtml(stub, notice), 'utf8');
    written.push(stub.relPath);
  }
  return { outDir: targetDir, files: written };
}

function parseArgs(argv) {
  let outDir = join(root, 'dist/pages');
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--out-dir') {
      if (i + 1 >= argv.length || !argv[i + 1]) throw new Error('--out-dir requires a path');
      outDir = argv[++i];
    } else if (arg.startsWith('--out-dir=')) {
      const val = arg.slice('--out-dir='.length);
      if (!val) throw new Error('--out-dir requires a non-empty path');
      outDir = val;
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  return { outDir: resolve(process.cwd(), outDir) };
}

const isMain = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isMain) {
  const { outDir } = parseArgs(process.argv.slice(2));
  const result = buildGhPagesStub(outDir);
  console.log(`Built ${result.files.length} GitHub Pages redirect stub(s) in ${result.outDir}`);
}
