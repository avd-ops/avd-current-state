/* Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft. MIT.
   interrogate-ui.mjs: hardened browser UI for the zero-LLM deterministic design interrogation engine
   (avd-ops ADR 0062 Phase 3). Uses textContent and programmatic DOM nodes only, volatile in-memory
   state only, and verifies fetched pack bytes with WebCrypto SHA-256 before JSON.parse(). */

import { PACK_SHA256, PACK_URL } from './interrogation-pack-pin.mjs';
import {
  PROV_CONFIRMED,
  PROV_OBSERVED,
  PROV_UNDECIDED,
  PROV_UNKNOWN,
  buildIntakeFromBundle,
  buildInterrogationBundle,
  evaluatePreflight,
  isAllowedDocUrl,
  jcsDumps,
  preloadC11Facts,
  renderDecisionRegisterMarkdown,
  selectNextQuestion,
  verifyAndParsePack
} from './interrogate-core.mjs';

const $ = (id) => document.getElementById(id);

function clearEl(el) {
  while (el.firstChild) el.removeChild(el.firstChild);
}

function el(tag, attrs, text) {
  const node = document.createElement(tag);
  if (attrs) {
    for (const [k, v] of Object.entries(attrs)) {
      if (v === undefined || v === null) continue;
      if (k === 'href' && !isAllowedDocUrl(v)) continue;
      node.setAttribute(k, String(v));
    }
  }
  if (text !== undefined && text !== null) node.textContent = String(text);
  return node;
}

// Volatile in-memory state only (never written to persistent browser storage).
const state = {
  pack: null,
  preflight: null,
  preload: null,
  cohortId: 'hp-00000001',
  stampId: 'sub-1a2b3c4d',
  exactUserCount: 50,
  assignments: {},
  decisions: [],
  blockers: [],
  conflicts: [],
  bundle: null,
  intake: null
};

function setStatus(id, text, cls) {
  const node = $(id);
  if (!node) return;
  node.textContent = text;
  node.className = cls || 'muted';
}

function downloadText(filename, content, mime) {
  const blob = new Blob([content], { type: mime || 'application/json' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function syncObservedFromPreload() {
  if (!state.preload) return;
  for (const [k, v] of Object.entries(state.preload.estateSlots || {})) {
    state.assignments[k] = v;
  }
  const subKeys = Object.keys(state.preload.subscriptions || {});
  if (subKeys.length) {
    state.stampId = subKeys[0];
    for (const [k, v] of Object.entries(state.preload.subscriptions[subKeys[0]] || {})) {
      state.assignments[k] = v;
    }
  }
  const hpKeys = Object.keys(state.preload.hostPools || {});
  if (hpKeys.length) {
    state.cohortId = hpKeys[0];
    for (const [k, v] of Object.entries(state.preload.hostPools[hpKeys[0]] || {})) {
      state.assignments[k] = v;
    }
  }
}

function renderPreloadSummary() {
  const host = $('preload-summary');
  clearEl(host);
  if (!state.preload) return;
  const subCount = Object.keys(state.preload.subscriptions || {}).length;
  const hpCount = Object.keys(state.preload.hostPools || {}).length;
  host.appendChild(el('p', { class: 'muted' }, `Loaded immutable observed-c11 facts for ${state.preload.estate || 'estate'}: ${subCount} subscription(s), ${hpCount} host pool(s).`));
  const ul = el('ul');
  for (const [k, slot] of Object.entries(state.assignments)) {
    if (slot && slot.observed) {
      ul.appendChild(el('li', null, `${k} = ${String(slot.observed.value)} (observed-c11, immutable)`));
    }
  }
  host.appendChild(ul);
}

function renderQuestion() {
  const host = $('question-host');
  clearEl(host);
  if (!state.pack || !state.preflight || !state.preflight.allowed) {
    host.appendChild(el('p', { class: 'muted' }, 'Confirm bootstrap preflight above to begin deterministic interrogation.'));
    return;
  }

  const domains = {};
  for (const q of state.pack.questions) {
    for (const vn of q.binds) {
      if (!domains[vn]) {
        domains[vn] = q.options.map((o) => o.sets[vn]).filter((x) => x !== undefined && x !== null);
      }
    }
  }

  const nextQ = selectNextQuestion(state.pack.questions, state.assignments, domains, [], 'active-info-gain');
  if (!nextQ) {
    host.appendChild(el('p', null, 'All eligible behavioral probes are answered or resolved. Build the export bundle below.'));
    return;
  }

  const card = el('article', { class: 'q-card' });
  card.appendChild(el('h3', null, nextQ.prompt));
  card.appendChild(el('p', { class: 'muted' }, nextQ.disambiguationNote));
  const opts = el('div', { class: 'actions' });
  for (const opt of nextQ.options) {
    const btn = el('button', { type: 'button', class: 'secondary' }, opt.label);
    btn.addEventListener('click', () => {
      for (const [vn, val] of Object.entries(opt.sets || {})) {
        if (state.assignments[vn] && state.assignments[vn].observed) continue;
        const prov = opt.epistemicMeta === PROV_UNKNOWN ? PROV_UNKNOWN
          : opt.epistemicMeta === PROV_UNDECIDED ? PROV_UNDECIDED
            : PROV_CONFIRMED;
        state.assignments[vn] = { observed: null, declared: { value: val, provenance: prov, citedRules: [] } };
      }
      renderQuestion();
      renderSummary();
    });
    opts.appendChild(btn);
  }
  card.appendChild(opts);
  host.appendChild(card);
}

function collectOutputs() {
  const decisions = [];
  const blockers = [];
  for (const [field, slot] of Object.entries(state.assignments)) {
    if (slot && slot.observed) {
      decisions.push({
        cohortId: state.cohortId,
        field,
        value: slot.observed.value,
        provenance: PROV_OBSERVED,
        citedRules: []
      });
    } else if (slot && slot.declared) {
      const prov = slot.declared.provenance;
      if (prov === PROV_UNKNOWN || prov === PROV_UNDECIDED) {
        blockers.push({ cohortId: state.cohortId, field, epistemicState: prov, citedRules: [] });
      } else {
        decisions.push({
          cohortId: state.cohortId,
          field,
          value: slot.declared.value,
          provenance: prov,
          citedRules: slot.declared.citedRules || []
        });
      }
    }
  }
  state.decisions = decisions;
  state.blockers = blockers;
}

function renderSummary() {
  collectOutputs();
  const host = $('summary-host');
  clearEl(host);
  host.appendChild(el('p', { class: 'muted' }, `Decisions: ${state.decisions.length} | Discovery blockers: ${state.blockers.length} | Conflicts: ${state.conflicts.length}`));
}

async function loadVerifiedPack() {
  setStatus('pack-status', 'Fetching and verifying interrogation-pack.json via WebCrypto SHA-256...', 'muted');
  try {
    const resp = await fetch(PACK_URL, { credentials: 'omit', cache: 'no-store' });
    if (!resp.ok) throw new Error(`HTTP ${resp.status} loading pack`);
    const buf = await resp.arrayBuffer();
    state.pack = await verifyAndParsePack(new Uint8Array(buf), PACK_SHA256);
    setStatus('pack-status', `Pack verified (sha256:${PACK_SHA256.slice(0, 12)}..., ${state.pack.questions.length} questions, ${state.pack.aggregateRules.length} aggregate rules).`, 'good');
  } catch (err) {
    state.pack = null;
    setStatus('pack-status', `Fail-closed: ${err && err.message ? err.message : String(err)}`, 'poor');
  }
}

function wireEvents() {
  $('preflight-confirm').addEventListener('click', () => {
    const cloud = $('pf-cloud').value;
    const isolationClass = $('pf-isolation').value;
    const res = evaluatePreflight({ cloud, isolationClass, offline: true });
    state.preflight = res;
    if (!res.allowed) {
      setStatus('preflight-status', `Blocked (${res.exitStatus}): ${res.reason}.`, 'poor');
      $('workspace').classList.add('hidden');
      return;
    }
    setStatus('preflight-status', `Ready (${res.cloud} / ${res.isolationClass}). Browser LLM is always disabled.`, 'good');
    $('workspace').classList.remove('hidden');
    renderQuestion();
    renderSummary();
  });

  $('c11-file').addEventListener('change', async (ev) => {
    const file = ev.target.files && ev.target.files[0];
    if (!file) return;
    try {
      const text = await file.text();
      const snap = JSON.parse(text);
      state.preload = preloadC11Facts(snap);
      syncObservedFromPreload();
      renderPreloadSummary();
      renderQuestion();
      renderSummary();
    } catch (err) {
      setStatus('c11-error', `Could not read C11 snapshot: ${err.message}`, 'poor');
    }
  });

  $('build-bundle').addEventListener('click', async () => {
    if (!state.pack) return;
    collectOutputs();
    const status = state.blockers.length ? 'aligned-with-blockers' : 'aligned';
    try {
      const userCount = Number($('cohort-users').value || 0);
      state.bundle = await buildInterrogationBundle({
        status,
        ruleSetSha256: PACK_SHA256,
        cohorts: [{ cohortId: state.cohortId, stampId: state.stampId, exactUserCount: userCount, outcome: 'allowed' }],
        decisions: state.decisions,
        conflicts: state.conflicts,
        blockers: state.blockers,
        costGuardOutcome: 'unknown'
      });
      state.intake = buildIntakeFromBundle(state.bundle, {
        estate: (state.preload && state.preload.estate) || 'est-00000000',
        answeredOn: new Date().toISOString().slice(0, 10),
        residencyRequired: false,
        residencyRegions: [],
        preferredRegions: [],
        existingHub: 'none',
        workingHours: { start: '07:00', end: '19:00', days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'], timeZone: 'UTC' }
      });
      $('download-bundle').disabled = false;
      $('download-intake').disabled = false;
      $('download-md').disabled = false;
      setStatus('export-status', `Built redacted bundle (${state.bundle.status}, suppressed small cohorts: ${state.bundle.suppressedSmallCohortCount}).`, 'good');
    } catch (err) {
      setStatus('export-status', `Export refused: ${err.message}`, 'poor');
    }
  });

  $('download-bundle').addEventListener('click', () => {
    if (state.bundle) downloadText('interrogation-bundle.json', jcsDumps(state.bundle), 'application/json');
  });
  $('download-intake').addEventListener('click', () => {
    if (state.intake) downloadText('intake.json', JSON.stringify(state.intake, null, 2), 'application/json');
  });
  $('download-md').addEventListener('click', () => {
    if (state.bundle) downloadText('decision-register.md', renderDecisionRegisterMarkdown(state.bundle), 'text/markdown');
  });
}

wireEvents();
loadVerifiedPack();
