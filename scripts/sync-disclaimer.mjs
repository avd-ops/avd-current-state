// Syncs user-facing readonly notice blocks from site/assets/disclaimer.json into static portals,
// interrogate-core.mjs (plus its sha384 SRI integrity attribute in site/interrogate/index.html),
// README.md, and llms.txt. Zero dependencies; pure ASCII output.
// Usage: node scripts/sync-disclaimer.mjs [--check]
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const checkOnly = process.argv.includes('--check');
const licenseUrl = 'https://github.com/avd-ops/avd-current-state/blob/main/LICENSE';
const repoUrl = 'https://github.com/avd-ops/avd-current-state';

function fail(message) {
  console.error(`sync-disclaimer: ${message}`);
  process.exit(1);
}

function escapeHtmlText(text) {
  return String(text)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function assertSingleLine(name, value) {
  if (typeof value !== 'string' || !value.trim()) {
    fail(`missing or empty string field: ${name}`);
  }
  if (/[\x00-\x1f\x7f]/.test(value)) {
    fail(`control character in single-line field: ${name}`);
  }
  return value;
}

function assertNonEmpty(name, value) {
  if (typeof value !== 'string' || !value.trim()) {
    fail(`missing or empty string field: ${name}`);
  }
  return value;
}

function loadReadonlyProfile() {
  const disclaimerPath = join(root, 'site/assets/disclaimer.json');
  const raw = readFileSync(disclaimerPath, 'utf8');
  const data = JSON.parse(raw);
  if (!Number.isInteger(data.schemaVersion) || data.schemaVersion < 2) {
    fail(`expected schemaVersion >= 2 in site/assets/disclaimer.json`);
  }
  assertSingleLine('tagline', data.tagline);
  const contributeUrl = assertSingleLine('contributeUrl', data.contributeUrl);
  if (!/^https:\/\/\S+$/.test(contributeUrl)) {
    fail(`contributeUrl must start with https://`);
  }
  if (!data.profiles || !Object.hasOwn(data.profiles, 'readonly')) {
    fail('missing profiles.readonly in site/assets/disclaimer.json');
  }
  const p = data.profiles.readonly;
  return {
    tagline: data.tagline,
    contributeUrl,
    summaryLong: assertSingleLine('profiles.readonly.summaryLong', p.summaryLong),
    summaryShort: assertSingleLine('profiles.readonly.summaryShort', p.summaryShort),
    oneLine: assertSingleLine('profiles.readonly.oneLine', p.oneLine),
    affiliation: assertNonEmpty('profiles.readonly.affiliation', p.affiliation),
    scope: assertNonEmpty('profiles.readonly.scope', p.scope),
    warranty: assertNonEmpty('profiles.readonly.warranty', p.warranty),
    dataHandling: assertNonEmpty('profiles.readonly.dataHandling', p.dataHandling),
    dataHandlingUnredacted: assertNonEmpty('profiles.readonly.dataHandlingUnredacted', p.dataHandlingUnredacted),
    contribute: assertNonEmpty('profiles.readonly.contribute', p.contribute),
  };
}

function linkLicenseHtml(warranty) {
  const escaped = escapeHtmlText(warranty);
  return escaped.replace('MIT License', `<a href="${licenseUrl}">MIT License</a>`);
}

function replaceBlock(text, file, startMarker, endMarker, body, inline = false) {
  const startIdx = text.indexOf(startMarker);
  if (startIdx < 0) fail(`${file}: missing start marker ${startMarker}`);
  const endIdx = text.indexOf(endMarker, startIdx + startMarker.length);
  if (endIdx < 0) fail(`${file}: missing end marker ${endMarker}`);
  const replacement = inline
    ? `${startMarker}${body}${endMarker}`
    : `${startMarker}\n${body}\n${endMarker}`;
  return text.slice(0, startIdx) + replacement + text.slice(endIdx + endMarker.length);
}

function buildNoticeHtml(d) {
  const summaryLong = escapeHtmlText(d.summaryLong);
  const summaryShort = escapeHtmlText(d.summaryShort);
  const affiliation = escapeHtmlText(d.affiliation);
  const scope = escapeHtmlText(d.scope);
  const warrantyHtml = linkLicenseHtml(d.warranty);
  const dataHandling = escapeHtmlText(d.dataHandling);
  return [
    `<details class="notice" id="disclaimer"><summary><strong class="long">${summaryLong}</strong><strong class="short">${summaryShort}</strong></summary>`,
    `<div class="full"><ul><li>${affiliation}</li>`,
    `<li>${scope}</li>`,
    `<li>${warrantyHtml}</li>`,
    `<li>${dataHandling}</li></ul></div></details>`,
  ].join('\n');
}

const d = loadReadonlyProfile();
const summaryLong = escapeHtmlText(d.summaryLong);
const affiliation = escapeHtmlText(d.affiliation);
const warrantyHtml = linkLicenseHtml(d.warranty);
const oneLineHtml = escapeHtmlText(d.oneLine);
const contributeHtml = escapeHtmlText(d.contribute);
const noticeHtml = buildNoticeHtml(d);

const updates = [];

function planUpdate(relPath, transform, requireAscii = true) {
  const fullPath = join(root, relPath);
  const current = readFileSync(fullPath, 'utf8');
  const next = transform(current);
  if (requireAscii && /[^\x00-\x7e]/.test(next)) {
    fail(`${relPath}: non-ASCII character detected after sync`);
  }
  if (next.includes('\r')) {
    fail(`${relPath}: CRLF line ending detected after sync`);
  }
  updates.push({ relPath, fullPath, current, next });
}

// 1. interrogate-core.mjs first so we can compute its updated sha384 SRI digest for site/interrogate/index.html.
let interrogateCoreBytes = null;
planUpdate('site/interrogate/interrogate-core.mjs', (text) => {
  const updated = replaceBlock(
    text,
    'site/interrogate/interrogate-core.mjs',
    '/* generated:disclaimer-oneline */',
    '/* /generated:disclaimer-oneline */',
    ` ${JSON.stringify(d.oneLine)} `,
    true,
  );
  interrogateCoreBytes = Buffer.from(updated, 'utf8');
  return updated;
});
const interrogateCoreSri = 'sha384-' + createHash('sha384').update(interrogateCoreBytes).digest('base64');

// 2. site/index.html
planUpdate('site/index.html', (text) =>
  replaceBlock(
    text,
    'site/index.html',
    '<!-- shell:notice -->',
    '<!-- /shell:notice -->',
    `<p class="warn"><strong>${summaryLong}</strong> ${affiliation} ${warrantyHtml}</p>`,
    true,
  ),
);

// 3. site/portal/index.html
planUpdate('site/portal/index.html', (text) => {
  let next = replaceBlock(text, 'site/portal/index.html', '<!-- shell:notice -->', '<!-- /shell:notice -->', noticeHtml, true);
  next = replaceBlock(
    next,
    'site/portal/index.html',
    '<!-- shell:disclaimer-footer -->',
    '<!-- /shell:disclaimer-footer -->',
    `<footer class="disclaimer">${summaryLong} ${warrantyHtml} ${affiliation} ${contributeHtml} <a href="${repoUrl}">avd-current-state on GitHub</a>.</footer>`,
    true,
  );
  return next;
});

// 4. site/status/index.html
planUpdate('site/status/index.html', (text) => {
  let next = replaceBlock(text, 'site/status/index.html', '<!-- shell:notice -->', '<!-- /shell:notice -->', noticeHtml, true);
  next = replaceBlock(
    next,
    'site/status/index.html',
    '<!-- shell:disclaimer-footer -->',
    '<!-- /shell:disclaimer-footer -->',
    `<footer class="disclaimer">\n    <p>${oneLineHtml} Everything runs in your browser.</p>\n  </footer>`,
    true,
  );
  return next;
});

// 5. site/interrogate/index.html (notice, footer, and interrogate-core.mjs sha384 SRI)
planUpdate('site/interrogate/index.html', (text) => {
  let next = replaceBlock(text, 'site/interrogate/index.html', '<!-- shell:notice -->', '<!-- /shell:notice -->', noticeHtml, true);
  next = replaceBlock(
    next,
    'site/interrogate/index.html',
    '<!-- shell:disclaimer-footer -->',
    '<!-- /shell:disclaimer-footer -->',
    `<footer class="disclaimer">${summaryLong} ${warrantyHtml} ${affiliation}</footer>`,
    true,
  );
  const sriRe = /(<link\s+rel="modulepreload"\s+href="interrogate-core\.mjs"\s+integrity=")sha384-[A-Za-z0-9+/=]+(")/;
  if (!sriRe.test(next)) {
    fail('site/interrogate/index.html: could not locate modulepreload integrity attribute for interrogate-core.mjs');
  }
  next = next.replace(sriRe, `$1${interrogateCoreSri}$2`);
  return next;
});

// 6. README.md
const readmeWarranty = d.warranty.replace('MIT License', '[MIT License](LICENSE)');
const readmeBody = [
  '> [!WARNING]',
  `> **${d.summaryLong}**`,
  '>',
  `> - ${d.affiliation}`,
  `> - ${d.scope}`,
  `> - ${readmeWarranty}`,
  `> - ${d.dataHandling}`,
  `> - **${d.contribute}** See [Contributing](#contributing).`,
].join('\n');
planUpdate('README.md', (text) =>
  replaceBlock(text, 'README.md', '<!-- generated:disclaimer begin -->', '<!-- generated:disclaimer end -->', readmeBody, false),
  false,
);

// 7. llms.txt
const llmsBody = `Part of [avd-ops](https://avd-ops.dev/), the open toolkit for Azure Virtual Desktop. ${d.summaryLong} ${d.affiliation} ${d.scope}`;
if (/[^\x00-\x7e]/.test(readmeBody)) {
  fail('README.md: non-ASCII character in generated disclaimer body');
}
planUpdate('llms.txt', (text) =>
  replaceBlock(text, 'llms.txt', '<!-- generated:disclaimer-line begin -->', '<!-- generated:disclaimer-line end -->', llmsBody, false),
);

const drifted = updates.filter((u) => u.next !== u.current);
if (checkOnly) {
  if (drifted.length > 0) {
    console.error(`sync-disclaimer: drift detected in ${drifted.map((u) => u.relPath).join(', ')}`);
    process.exit(1);
  }
  console.log(`RESULT PASS disclaimer notices current (${updates.length} files, interrogate-core.mjs ${interrogateCoreSri})`);
  process.exit(0);
}

for (const u of drifted) {
  writeFileSync(u.fullPath, u.next, 'utf8');
}
console.log(`RESULT PASS synced ${drifted.length}/${updates.length} file(s) (interrogate-core.mjs ${interrogateCoreSri})`);
