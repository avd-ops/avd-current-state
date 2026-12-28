/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   interrogate-ui.mjs: hardened browser UI for the zero-LLM deterministic design interrogation engine
   (avd-ops ADR 0062 Phase 3). Uses textContent and programmatic DOM nodes only, volatile in-memory
   state only, and verifies fetched pack bytes with WebCrypto SHA-256 before JSON.parse(). */

import { PACK_SHA256, PACK_URL } from './interrogation-pack-pin.mjs';
import {
  K_TRUE,
  PROV_CONFIRMED,
  PROV_PRIOR,
  PROV_UNDECIDED,
  PROV_UNKNOWN,
  SOURCE_HUMAN,
  VALID_USE_CASE_IDS,
  applyPersonaPriors,
  assignmentsToScopeVectors,
  buildDomainsFromPack,
  buildIntakeFromBundle,
  buildInterrogationBundle,
  compilePackLocalConstraints,
  evalExprK3,
  evaluateAggregateRule,
  evaluateCostGuard,
  evaluatePreflight,
  flattenPreloadToAssignments,
  inheritRetiredOnSplit,
  isAllowedDocUrl,
  jcsDumps,
  preloadC11Facts,
  renderDecisionRegisterMarkdown,
  resolveSlot,
  runDeterministicSolveStep,
  scopePrefixForVar,
  utf16Compare,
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
  baseDomains: null,
  hardConstraints: [],
  varScope: {},
  preflight: null,
  preload: null,
  storageByStamp: {},
  pinnedBg: {},
  cohortId: 'hp-00000001',
  stampId: 'sub-1a2b3c4d',
  cohorts: [],
  activeCohortIdx: 0,
  conflicts: [],
  decisions: [],
  blockers: [],
  aggregateFindings: [],
  aggregateBlocked: false,
  solverHaltedStatus: null,
  costGuardOutcome: 'non-positive',
  costGuardUsed: false,
  repairCount: 0,
  sessionNowIso: new Date().toISOString().slice(0, 10),
  bundle: null,
  intake: null
};

export function buildStorageByStamp(snapshot) {
  const out = {};
  if (!snapshot || typeof snapshot !== 'object') return out;
  for (const sub of (Array.isArray(snapshot.subscriptions) ? snapshot.subscriptions : [])) {
    if (!sub || !sub.id) continue;
    for (const sa of (Array.isArray(sub.storageAccounts) ? sub.storageAccounts : [])) {
      if (sa && sa.id && /^(est|sub|hp|st)-[0-9a-z]{4,12}$/.test(String(sa.id))) {
        out[String(sub.id)] = String(sa.id);
        break;
      }
    }
  }
  return out;
}

export function resetSessionStateForPreload(sessionState = state) {
  sessionState.pinnedBg = {};
  sessionState.cohortId = 'hp-00000001';
  sessionState.stampId = 'sub-1a2b3c4d';
  sessionState.cohorts = [];
  sessionState.activeCohortIdx = 0;
  sessionState.conflicts = [];
  sessionState.decisions = [];
  sessionState.blockers = [];
  sessionState.aggregateFindings = [];
  sessionState.aggregateBlocked = false;
  sessionState.solverHaltedStatus = null;
  sessionState.costGuardOutcome = 'non-positive';
  sessionState.costGuardUsed = false;
  sessionState.repairCount = 0;
  sessionState.sessionNowIso = new Date().toISOString().slice(0, 10);
  sessionState.bundle = null;
  sessionState.intake = null;
  return sessionState;
}

export function nextExceptionCohortId(cohorts, preload = null) {
  const used = new Set((cohorts || []).map((c) => String(c.cohortId || '')));
  if (preload && preload.hostPools) {
    for (const id of Object.keys(preload.hostPools)) used.add(String(id));
  }
  let excIdx = (cohorts ? cohorts.length : 0) + 1;
  while (true) {
    const cand = `hp-${excIdx.toString(16).padStart(8, '0')}`;
    if (!used.has(cand)) return cand;
    excIdx += 1;
  }
}

export function syncCohortPersonaPriors(personaIds, assignments, domains) {
  if (!assignments || !domains) return;
  for (const vn of Object.keys(assignments)) {
    const slot = assignments[vn];
    if (slot && !slot.observed && slot.declared && slot.declared.provenance === PROV_PRIOR) {
      delete assignments[vn];
    }
  }
  applyPersonaPriors(personaIds, assignments, domains);
}

export function resolveBundleStatus({ solverHaltedStatus = null, aggregateBlocked = false, blockers = [] } = {}) {
  if (solverHaltedStatus === 'blocked' || solverHaltedStatus === 'incomplete') return solverHaltedStatus;
  if (aggregateBlocked) return 'blocked';
  return (blockers && blockers.length) ? 'aligned-with-blockers' : 'aligned';
}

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

function getSelectedUseCases() {
  const host = $('use-cases-host');
  if (!host) return [];
  const selected = [];
  for (const input of host.querySelectorAll('input[type="checkbox"]')) {
    if (input.checked && input.value) selected.push(input.value);
  }
  return selected;
}

function getExactUserCount() {
  const input = $('cohort-users');
  const n = input ? Number(input.value) : 50;
  return Number.isFinite(n) && n >= 1 ? Math.floor(n) : 50;
}

function getStorageTier() {
  const sel = $('storage-tier');
  return sel && sel.value ? sel.value : 'v1-premium';
}

function ensureInitialCohort() {
  if (state.cohorts.length) return;
  state.cohorts = [{
    cohortId: state.cohortId,
    stampId: state.stampId,
    exactUserCount: getExactUserCount(),
    assignments: {},
    retired: [],
    consumedBreaks: new Set(),
    askedQuestions: new Set(),
    outcome: 'allowed'
  }];
  state.activeCohortIdx = 0;
  state.conflicts = [];
  state.aggregateBlocked = false;
  state.solverHaltedStatus = null;
  state.costGuardOutcome = 'non-positive';
  state.costGuardUsed = false;
  state.repairCount = 0;
  state.sessionNowIso = new Date().toISOString().slice(0, 10);
}

function applyPreloadAndPriors() {
  ensureInitialCohort();
  const base = state.cohorts[0];
  if (state.preload && state.baseDomains) {
    const subKeys = Object.keys(state.preload.subscriptions || {});
    if (subKeys.length) state.stampId = subKeys[0];
    const hpKeys = Object.keys(state.preload.hostPools || {});
    if (hpKeys.length) state.cohortId = hpKeys[0];
    base.cohortId = state.cohortId;
    base.stampId = state.stampId;
    if (state.storageByStamp && state.storageByStamp[base.stampId]) {
      base.storageAccountId = state.storageByStamp[base.stampId];
    }
    const flat = flattenPreloadToAssignments(state.preload, state.baseDomains, base.cohortId, base.stampId);
    state.pinnedBg = flat.pinnedBg;
    for (const [k, slot] of Object.entries(flat.assignments)) {
      base.assignments[k] = slot;
    }
  }
  if (state.baseDomains) {
    syncCohortPersonaPriors(getSelectedUseCases(), base.assignments, state.baseDomains);
  }
}

function renderUseCasesSelector() {
  const host = $('use-cases-host');
  if (!host) return;
  clearEl(host);
  for (const uc of VALID_USE_CASE_IDS) {
    const lbl = el('label', { class: 'field' });
    const cb = el('input', { type: 'checkbox', value: uc });
    cb.addEventListener('change', () => {
      if (state.cohorts.length && state.baseDomains) {
        syncCohortPersonaPriors(getSelectedUseCases(), state.cohorts[0].assignments, state.baseDomains);
        renderStep2();
      }
    });
    lbl.appendChild(cb);
    lbl.appendChild(el('span', null, uc));
    host.appendChild(lbl);
  }
}

function renderPreloadSummary() {
  const host = $('preload-summary');
  clearEl(host);
  if (!state.preload) return;
  const subCount = Object.keys(state.preload.subscriptions || {}).length;
  const hpCount = Object.keys(state.preload.hostPools || {}).length;
  host.appendChild(el('p', { class: 'muted' }, `Loaded immutable observed-c11 facts for ${state.preload.estate || 'estate'}: ${subCount} subscription(s), ${hpCount} host pool(s).`));
  const base = state.cohorts[0];
  if (!base) return;
  const ul = el('ul');
  for (const [k, slot] of Object.entries(base.assignments)) {
    if (slot && slot.observed) {
      ul.appendChild(el('li', null, `${k} = ${String(slot.observed.value)} (observed-c11, immutable)`));
    }
  }
  host.appendChild(ul);
}

function renderConflicts(solveRes) {
  const host = $('conflict-host');
  if (!host) return;
  clearEl(host);
  if (!solveRes || solveRes.status !== 'conflict' || !solveRes.pendingConflict) return;
  const pc = solveRes.pendingConflict;
  const box = el('article', { class: 'q-card' });
  box.appendChild(el('h3', null, `Conflict detected in ${pc.preview.cohortId}`));
  box.appendChild(el('p', { class: 'muted' }, `Rules: ${pc.preview.ruleIds.join(', ')} | MUS: [${pc.preview.mus.join(', ')}] | MCS: [${pc.preview.mcs.join(', ')}]`));
  const actions = el('div', { class: 'actions' });
  for (const rep of pc.replacements) {
    const label = Object.entries(rep).map(([k, v]) => `${k}=${String(v)}`).join(', ');
    const btn = el('button', { type: 'button', class: 'secondary' }, `Apply repair: ${label}`);
    btn.addEventListener('click', () => {
      const cohort = state.cohorts[state.activeCohortIdx];
      for (const [rk, rv] of pc.mcs) {
        if (!cohort.retired.some(([ek, ev]) => ek === rk && ev === rv)) {
          cohort.retired.push([rk, rv]);
        }
      }
      for (const [k, newVal] of Object.entries(rep)) {
        if (cohort.assignments[k] && cohort.assignments[k].observed) continue;
        cohort.assignments[k] = {
          observed: null,
          declared: {
            value: newVal,
            provenance: PROV_CONFIRMED,
            source: SOURCE_HUMAN,
            confirmed: true,
            citedRules: pc.matchedRules
          }
        };
      }
      state.conflicts.push({ ...pc.preview, chosenReplacement: rep });
      state.repairCount += 1;
      renderStep2();
    });
    actions.appendChild(btn);
  }
  box.appendChild(actions);
  host.appendChild(box);
}

const CHANGE_IMPACT_LABELS = Object.freeze({
  immutable: 'One-way door (immutable)',
  disruptive: 'Disruptive to change',
  mutable: 'Mutable'
});

export function normalizeChangeImpact(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const level = String(raw.level || '');
  if (!Object.prototype.hasOwnProperty.call(CHANGE_IMPACT_LABELS, level)) return null;
  const note = typeof raw.note === 'string' ? raw.note.trim() : '';
  if (!note) return null;
  return { level, label: CHANGE_IMPACT_LABELS[level], note };
}

export function normalizeGuidance(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const minimum = typeof raw.minimum === 'string' ? raw.minimum.trim() : '';
  const microsoft = typeof raw.microsoft === 'string' ? raw.microsoft.trim() : '';
  const recommended = typeof raw.recommended === 'string' ? raw.recommended.trim() : '';
  const whyDiffers = typeof raw.whyDiffers === 'string' ? raw.whyDiffers.trim() : '';
  if (!minimum || !microsoft || !recommended || !whyDiffers) return null;
  return { minimum, microsoft, recommended, whyDiffers };
}

export function normalizeOptionDisables(opt) {
  if (!opt || typeof opt !== 'object') return { postureImpact: null, disables: [] };
  const rawPi = typeof opt.postureImpact === 'string' ? opt.postureImpact : null;
  const postureImpact = (rawPi === 'baseline' || rawPi === 'reduced' || rawPi === 'enhanced') ? rawPi : null;
  const disables = Array.isArray(opt.disables)
    ? opt.disables.map((x) => (typeof x === 'string' ? x.trim() : '')).filter(Boolean)
    : [];
  return { postureImpact, disables };
}

function renderQuestion(solveRes) {
  const host = $('question-host');
  clearEl(host);
  if (!state.pack || !state.preflight || !state.preflight.allowed) {
    host.appendChild(el('p', { class: 'muted' }, 'Confirm bootstrap preflight above to begin deterministic interrogation.'));
    return;
  }
  if (!solveRes) return;
  if (solveRes.status === 'conflict') {
    host.appendChild(el('p', { class: 'poor' }, 'Resolve the active conflict below to continue interrogation.'));
    return;
  }
  if (solveRes.status === 'blocked' || solveRes.status === 'incomplete') {
    host.appendChild(el('p', { class: 'poor' }, `Solver halted with status '${solveRes.status}'.`));
    return;
  }
  const nextQ = solveRes.nextQuestion;
  if (!nextQ) {
    if (state.activeCohortIdx + 1 < state.cohorts.length) {
      state.activeCohortIdx += 1;
      renderStep2();
      return;
    }
    host.appendChild(el('p', null, 'All eligible behavioral probes are answered or resolved. Build the export bundle below.'));
    return;
  }

  const cohort = state.cohorts[state.activeCohortIdx];
  const card = el('article', { class: 'q-card' });
  card.appendChild(el('h3', null, `[${cohort.cohortId}] ${nextQ.prompt}`));

  const impact = normalizeChangeImpact(nextQ.changeImpact);
  if (impact) {
    const impactRow = el('div', { class: 'ig-impact-row' });
    impactRow.appendChild(el('span', { class: `ig-impact ig-impact-${impact.level}` }, impact.label));
    impactRow.appendChild(el('span', { class: 'muted ig-impact-note' }, impact.note));
    card.appendChild(impactRow);
  }

  card.appendChild(el('p', { class: 'muted' }, nextQ.disambiguationNote));

  const guidance = normalizeGuidance(nextQ.guidance);
  if (guidance) {
    const details = el('details', { class: 'ig-guidance' });
    details.appendChild(el('summary', null, 'Guidance triad: minimum vs. Microsoft vs. recommended'));
    const dl = el('dl', { class: 'ig-triad' });
    for (const [term, text] of [
      ['Minimum', guidance.minimum],
      ['Microsoft', guidance.microsoft],
      ['Recommended', guidance.recommended]
    ]) {
      dl.appendChild(el('dt', null, term));
      dl.appendChild(el('dd', null, text));
    }
    details.appendChild(dl);
    details.appendChild(el('p', { class: 'ig-why-differs muted' }, `Why they differ: ${guidance.whyDiffers}`));
    card.appendChild(details);
  }

  let splitInput = null;
  if (nextQ.breakProbe && nextQ.breakProbe.supportsSubsetSplit && !cohort.consumedBreaks.has(nextQ.breakProbe.predicateId)) {
    const splitField = el('label', { class: 'field' });
    splitField.appendChild(el('span', null, nextQ.breakProbe.subsetPrompt || 'Subset user count (optional exception split)'));
    splitInput = el('input', { type: 'number', id: 'break-split-users', min: '0', max: String(Math.max(0, cohort.exactUserCount - 1)), value: '0' });
    splitField.appendChild(splitInput);
    card.appendChild(splitField);
  }

  const opts = el('div', { class: 'actions ig-options' });
  for (const opt of nextQ.options) {
    const optWrap = el('div', { class: 'ig-option-item' });
    const btn = el('button', { type: 'button', class: 'secondary' }, opt.label);
    btn.addEventListener('click', () => {
      cohort.askedQuestions.add(nextQ.id);
      const meta = String(opt.epistemicMeta || PROV_CONFIRMED);
      for (const [vn, val] of Object.entries(opt.sets || {})) {
        if (cohort.assignments[vn] && cohort.assignments[vn].observed) continue;
        if (meta === PROV_UNKNOWN || meta === PROV_UNDECIDED) {
          cohort.assignments[vn] = { observed: null, declared: { value: null, provenance: meta, source: null, confirmed: false, citedRules: [] } };
        } else {
          cohort.assignments[vn] = { observed: null, declared: { value: val, provenance: meta, source: SOURCE_HUMAN, confirmed: true, citedRules: [] } };
        }
      }
      const subsetUsers = splitInput ? Number(splitInput.value || 0) : 0;
      const bp = nextQ.breakProbe;
      if (
        opt.triggersBreakProbe &&
        bp && bp.supportsSubsetSplit &&
        !cohort.consumedBreaks.has(bp.predicateId) &&
        Number.isFinite(subsetUsers) &&
        subsetUsers > 0 &&
        subsetUsers < cohort.exactUserCount
      ) {
        cohort.consumedBreaks.add(bp.predicateId);
        const baseUsers = cohort.exactUserCount - subsetUsers;
        const excId = nextExceptionCohortId(state.cohorts, state.preload);
        cohort.exactUserCount = baseUsers;
        cohort.assignments.appMultiSessionCompat = { observed: null, declared: { value: 'compatible', provenance: PROV_CONFIRMED, source: SOURCE_HUMAN, confirmed: true, citedRules: [] } };
        const retDicts = cohort.retired.map(([rk, rv]) => ({ cohortId: cohort.cohortId, var: rk, value: rv, scope: scopePrefixForVar(rk, state.varScope) }));
        const inherited = inheritRetiredOnSplit(retDicts, cohort.cohortId, excId);
        cohort.retired = inherited.baseRetired.map((d) => [d.var, d.value]);
        const excAssign = JSON.parse(JSON.stringify(cohort.assignments));
        excAssign.poolType = { observed: null, declared: { value: 'personal', provenance: PROV_CONFIRMED, source: SOURCE_HUMAN, confirmed: true, citedRules: [] } };
        excAssign.appMultiSessionCompat = { observed: null, declared: { value: 'incompatible', provenance: PROV_CONFIRMED, source: SOURCE_HUMAN, confirmed: true, citedRules: [] } };
        state.cohorts.push({
          cohortId: excId,
          stampId: cohort.stampId,
          storageAccountId: cohort.storageAccountId,
          exactUserCount: subsetUsers,
          assignments: excAssign,
          retired: inherited.excRetired.map((d) => [d.var, d.value]),
          consumedBreaks: new Set(cohort.consumedBreaks),
          askedQuestions: new Set(cohort.askedQuestions),
          outcome: 'conditional'
        });
        const cg = evaluateCostGuard(
          (state.pack && state.pack.retailRateSnapshot) || {},
          state.sessionNowIso,
          'pooled-to-personal',
          Math.max(2, Math.ceil((baseUsers + subsetUsers) / 28)),
          Math.max(2, Math.ceil(baseUsers / 28)),
          subsetUsers,
          getStorageTier(),
          baseUsers + subsetUsers,
          [baseUsers, subsetUsers]
        );
        state.costGuardUsed = true;
        if (cg.outcome === 'unknown') state.costGuardOutcome = 'unknown';
        else if (cg.outcome === 'positive' && state.costGuardOutcome !== 'unknown') state.costGuardOutcome = 'positive';
      }
      renderStep2();
    });
    optWrap.appendChild(btn);
    const { disables } = normalizeOptionDisables(opt);
    if (disables.length > 0) {
      const note = el('div', { class: 'ig-disables', role: 'note' });
      note.appendChild(el('span', { class: 'ig-disables-title' }, 'Reduces posture - disables:'));
      const list = el('ul', { class: 'ig-disables-list' });
      for (const ctrl of disables) {
        list.appendChild(el('li', null, ctrl));
      }
      note.appendChild(list);
      optWrap.appendChild(note);
    }
    opts.appendChild(optWrap);
  }
  card.appendChild(opts);
  host.appendChild(card);
}

export function collectCohortOutputs({
  pack,
  cohorts,
  hardConstraints,
  varScope = {},
  storageByStamp = {},
  costGuardUsed = false,
  currentCostGuardOutcome = 'non-positive'
}) {
  const decisions = [];
  const blockers = [];
  const lbVars = new Set();
  for (const q of (pack && pack.questions) || []) {
    if (q.loadBearing) for (const v of q.binds || []) lbVars.add(String(v));
  }
  for (const r of (pack && pack.localRules) || []) {
    if (r.class === 'infeasible' || r.class === 'ineligible') {
      for (const c of r.when || []) lbVars.add(String(c.field));
    }
  }
  for (const ch of cohorts) {
    decisions.push(...assignmentsToScopeVectors(ch.cohortId, ch.assignments, varScope, 'v2'));
    for (const field of Object.keys(ch.assignments).sort(utf16Compare)) {
      const { tag } = resolveSlot(ch.assignments, field);
      if ((tag === PROV_UNKNOWN || tag === PROV_UNDECIDED) && lbVars.has(field)) {
        const prefix = scopePrefixForVar(field, varScope);
        const citing = hardConstraints
          .filter((c) => c.varsUsed.includes(field))
          .map((c) => c.ruleId)
          .sort(utf16Compare);
        blockers.push({ cohortId: ch.cohortId, field: `${prefix}.${field}`, epistemicState: tag, citedRules: citing });
        if (ch.outcome === 'allowed') ch.outcome = 'unresolved';
      }
    }
    for (const rule of (pack && pack.localRules) || []) {
      if (rule.class === 'tension') {
        const expr = Array.isArray(rule.when) ? { all: rule.when } : rule.when;
        if (evalExprK3(expr, ch.assignments) === K_TRUE && ch.outcome === 'allowed') {
          ch.outcome = 'conditional';
        }
      }
    }
  }
  const aggFindings = [];
  let aggregateBlocked = false;
  if (pack && Array.isArray(pack.aggregateRules)) {
    const aggRecords = cohorts.map((ch) => {
      const { value: media } = resolveSlot(ch.assignments, 'mediaTier');
      return {
        cohortId: ch.cohortId,
        poolId: ch.cohortId,
        stampId: ch.stampId,
        storageAccountId: ch.storageAccountId || storageByStamp[ch.stampId] || 'st-00000001',
        estimatedHosts: Math.max(2, Math.ceil(ch.exactUserCount / 28)),
        estimatedSessions: ch.exactUserCount,
        estimatedUsers: ch.exactUserCount,
        mediaTier: media || 'ssd'
      };
    });
    for (const arule of pack.aggregateRules) {
      const out = evaluateAggregateRule(arule, aggRecords);
      aggFindings.push(`${arule.id}: ${out}`);
      if (out === 'blocked') {
        aggregateBlocked = true;
      } else if (out === 'conditional') {
        for (const ch of cohorts) if (ch.outcome === 'allowed') ch.outcome = 'conditional';
      }
    }
  }
  return {
    decisions,
    blockers,
    aggregateFindings: aggFindings,
    aggregateBlocked,
    costGuardOutcome: costGuardUsed ? currentCostGuardOutcome : 'non-positive'
  };
}

function collectOutputs() {
  const res = collectCohortOutputs({
    pack: state.pack,
    cohorts: state.cohorts,
    hardConstraints: state.hardConstraints,
    varScope: state.varScope,
    storageByStamp: state.storageByStamp,
    costGuardUsed: state.costGuardUsed,
    currentCostGuardOutcome: state.costGuardOutcome
  });
  state.decisions = res.decisions;
  state.blockers = res.blockers;
  state.aggregateFindings = res.aggregateFindings;
  state.aggregateBlocked = res.aggregateBlocked;
  state.costGuardOutcome = res.costGuardOutcome;
}

function renderSummary() {
  collectOutputs();
  const host = $('summary-host');
  clearEl(host);
  host.appendChild(el('p', { class: 'muted' }, `Cohorts: ${state.cohorts.length} | Decisions: ${state.decisions.length} | Discovery blockers: ${state.blockers.length} | Conflicts: ${state.conflicts.length} | Cost guard: ${state.costGuardOutcome}`));
  if (state.aggregateFindings.length) {
    host.appendChild(el('p', { class: 'muted' }, `Aggregate checks: ${state.aggregateFindings.join('; ')}`));
  }
}

function renderStep2() {
  if (!state.pack || !state.preflight || !state.preflight.allowed) {
    renderQuestion(null);
    renderConflicts(null);
    renderSummary();
    return;
  }
  ensureInitialCohort();
  const cohort = state.cohorts[state.activeCohortIdx];
  const solveRes = runDeterministicSolveStep({
    pack: state.pack,
    baseDomains: state.baseDomains,
    hardConstraints: state.hardConstraints,
    pinnedBg: state.pinnedBg,
    cohortId: cohort.cohortId,
    assignments: cohort.assignments,
    retired: cohort.retired,
    askedQuestions: cohort.askedQuestions,
    orderingMode: 'active-info-gain',
    repairCount: state.repairCount,
    autoRepair: false
  });
  state.solverHaltedStatus = (solveRes.status === 'blocked' || solveRes.status === 'incomplete') ? solveRes.status : null;
  renderConflicts(solveRes);
  renderQuestion(solveRes);
  renderSummary();
}

async function loadVerifiedPack() {
  setStatus('pack-status', 'Fetching and verifying interrogation-pack.json via WebCrypto SHA-256...', 'muted');
  try {
    const resp = await fetch(PACK_URL, { credentials: 'omit', cache: 'no-store' });
    if (!resp.ok) throw new Error(`HTTP ${resp.status} loading pack`);
    const buf = await resp.arrayBuffer();
    state.pack = await verifyAndParsePack(new Uint8Array(buf), PACK_SHA256);
    state.baseDomains = buildDomainsFromPack(state.pack);
    state.hardConstraints = compilePackLocalConstraints(state.pack, false);
    state.varScope = {};
    for (const q of state.pack.questions || []) {
      for (const v of q.binds || []) state.varScope[String(v)] = String(q.scope || 'hp');
    }
    setStatus('pack-status', `Pack verified (sha256:${PACK_SHA256.slice(0, 12)}..., ${state.pack.questions.length} questions, ${state.pack.aggregateRules.length} aggregate rules).`, 'good');
  } catch (err) {
    state.pack = null;
    setStatus('pack-status', `Fail-closed: ${err && err.message ? err.message : String(err)}`, 'poor');
  }
}

function wireEvents() {
  renderUseCasesSelector();
  $('cohort-users').addEventListener('change', () => {
    if (state.cohorts.length === 1) {
      state.cohorts[0].exactUserCount = getExactUserCount();
      renderSummary();
    }
  });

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
    applyPreloadAndPriors();
    renderStep2();
  });

  $('c11-file').addEventListener('change', async (ev) => {
    const file = ev.target.files && ev.target.files[0];
    if (!file) return;
    try {
      const text = await file.text();
      const snap = JSON.parse(text);
      const nextPreload = preloadC11Facts(snap);
      const nextStorageByStamp = buildStorageByStamp(snap);
      resetSessionStateForPreload(state);
      state.preload = nextPreload;
      state.storageByStamp = nextStorageByStamp;
      $('download-bundle').disabled = true;
      $('download-intake').disabled = true;
      $('download-md').disabled = true;
      setStatus('c11-error', '', 'muted');
      applyPreloadAndPriors();
      renderPreloadSummary();
      renderStep2();
    } catch (err) {
      setStatus('c11-error', `Could not read C11 snapshot: ${err.message}`, 'poor');
    }
  });

  $('build-bundle').addEventListener('click', async () => {
    if (!state.pack) return;
    collectOutputs();
    const status = resolveBundleStatus({
      solverHaltedStatus: state.solverHaltedStatus,
      aggregateBlocked: state.aggregateBlocked,
      blockers: state.blockers
    });
    try {
      if (state.cohorts.length === 1) state.cohorts[0].exactUserCount = getExactUserCount();
      state.bundle = await buildInterrogationBundle({
        status,
        ruleSetSha256: PACK_SHA256,
        cohorts: state.cohorts,
        decisions: state.decisions,
        conflicts: state.conflicts,
        blockers: state.blockers,
        costGuardOutcome: state.costGuardOutcome,
        version: 'v2'
      });
      state.intake = buildIntakeFromBundle(state.bundle, {
        version: 'v2',
        estate: (state.preload && state.preload.estate) || 'est-00000000',
        answeredOn: state.sessionNowIso,
        residencyRequired: false,
        residencyRegions: [],
        preferredRegions: [],
        existingHub: 'none',
        useCases: getSelectedUseCases(),
        cloud: (state.preflight && (state.preflight.cloud === 'commercial' || state.preflight.cloud === 'usgov')) ? state.preflight.cloud : ''
      });
      $('download-bundle').disabled = false;
      $('download-intake').disabled = false;
      $('download-md').disabled = false;
      setStatus('export-status', `Built redacted avd-interrogation-bundle/v2 and avd-intake/v2 (${state.bundle.status}, hasSuppressedSmallCohorts: ${state.bundle.hasSuppressedSmallCohorts}).`, 'good');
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

if (typeof document !== 'undefined') {
  wireEvents();
  loadVerifiedPack();
}
