/* Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft. MIT.
   interrogate-core.mjs: pure zero-dependency ES module for the zero-LLM deterministic AVD design
   interrogation engine (avd-ops ADR 0062 Phase 3). Runs identically in browsers and Node.js 22+.
   No DOM, no network calls, no persistent browser storage, strict RFC 8785 (JCS) parity with
   avd-assess/tools/interrogate.py. */

export const MAX_SAFE_INT = 9007199254740991;
export const MIN_SAFE_INT = -MAX_SAFE_INT;

export const K_TRUE = 'T';
export const K_FALSE = 'F';
export const K_UNKNOWN = 'U';

export const SAT = 'SAT';
export const UNSAT = 'UNSAT';
export const SAT_UNKNOWN = 'UNKNOWN';

export const PROV_OBSERVED = 'observed-c11';
export const PROV_CONFIRMED = 'confirmed';
export const PROV_PRIOR = 'prior';
export const PROV_GAC = 'gac-deduced';
export const PROV_LLM = 'llm-proposed';
export const PROV_UNKNOWN = 'unknown';
export const PROV_UNDECIDED = 'undecided';
const META_PROVENANCES = new Set([PROV_UNKNOWN, PROV_UNDECIDED]);

const PSEUDONYM_RE = /^(est|sub|hp|st)-[0-9a-z]{4,12}$/;
const EMAIL_RE = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/;
const UUID_RE = /\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b/;
const IPV4_RE = /\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b/;
const IPV6_RE = /\b(?:[0-9a-fA-F]{1,4}:){2,7}[0-9a-fA-F]{1,4}\b/;
const NETBIOS_USER_RE = /\b[A-Za-z][A-Za-z0-9_-]{1,15}\\[A-Za-z0-9._-]{1,64}\b/;
const AZURE_RES_ID_RE = /\/subscriptions\/[^/\s]+\/resourceGroups\/[^/\s]+/i;
const INTERNAL_FQDN_RE = /\b[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:local|internal|corp|lan|home\.arpa)\b/i;

const EXPORT_ALLOWED_BANDS = new Set(['10-25', '26-100', '100+']);
const FORBIDDEN_EXPORT_KEYS = new Set([
  'evidenceSaltHex',
  'approverRole',
  'approvedOn',
  'quoteSpan',
  'sourcePoolId',
  'groupIds',
  'exactUserCount'
]);

const SHA256_HEX_RE = /^[0-9a-f]{64}$/;
const ALLOWED_DOC_URLS = ['https://learn.microsoft.com/'];

export class PackIntegrityError extends Error {
  constructor(message) {
    super(message);
    this.name = 'PackIntegrityError';
  }
}

// ---------------------------------------------------------------------------
// 1. True RFC 8785 (JCS) Serializer & WebCrypto SHA-256 Verification
// ---------------------------------------------------------------------------

function jcsEscapeString(s) {
  let out = '"';
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code === 0x08) out += '\\b';
    else if (code === 0x09) out += '\\t';
    else if (code === 0x0a) out += '\\n';
    else if (code === 0x0c) out += '\\f';
    else if (code === 0x0d) out += '\\r';
    else if (code === 0x22) out += '\\"';
    else if (code === 0x5c) out += '\\\\';
    else if (code < 0x20) out += '\\u' + code.toString(16).padStart(4, '0');
    else out += s[i];
  }
  return out + '"';
}

function jcsFormatNumber(val) {
  if (typeof val !== 'number' || !Number.isFinite(val)) {
    throw new RangeError('non-finite float invalid in RFC 8785 JCS');
  }
  if (Object.is(val, -0) || val === 0) return '0';
  if (Number.isInteger(val) && (val < MIN_SAFE_INT || val > MAX_SAFE_INT)) {
    throw new RangeError('integer exceeds JS safe integer range [-(2^53-1), +(2^53-1)]');
  }
  return JSON.stringify(val);
}

function utf16Compare(a, b) {
  if (a < b) return -1;
  if (a > b) return 1;
  return 0;
}

export function jcsDumps(obj) {
  if (obj === null) return 'null';
  if (typeof obj === 'boolean') return obj ? 'true' : 'false';
  if (typeof obj === 'number') return jcsFormatNumber(obj);
  if (typeof obj === 'bigint') {
    throw new RangeError('bigint exceeds RFC 8785 safe integer contract; encode as string');
  }
  if (typeof obj === 'string') return jcsEscapeString(obj);
  if (Array.isArray(obj)) {
    return '[' + obj.map((item) => jcsDumps(item)).join(',') + ']';
  }
  if (typeof obj === 'object') {
    const keys = Object.keys(obj).sort(utf16Compare);
    const parts = keys.map((k) => `${jcsEscapeString(k)}:${jcsDumps(obj[k])}`);
    return '{' + parts.join(',') + '}';
  }
  throw new TypeError(`unsupported type for JCS serialization: ${typeof obj}`);
}

export async function sha256BytesHex(input) {
  const bytes = input instanceof Uint8Array
    ? input
    : input instanceof ArrayBuffer
      ? new Uint8Array(input)
      : new TextEncoder().encode(String(input));
  const digest = await globalThis.crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

export async function sha256JcsHex(obj) {
  const hex = await sha256BytesHex(new TextEncoder().encode(jcsDumps(obj)));
  return `sha256:${hex}`;
}

export async function computeTrackFingerprint(resolvedScopeVectors, activeWaivers) {
  const vecSorted = [...(resolvedScopeVectors || [])].sort((a, b) => utf16Compare(jcsDumps(a), jcsDumps(b)));
  const waivSorted = [...(activeWaivers || [])].sort((a, b) => utf16Compare(jcsDumps(a), jcsDumps(b)));
  return sha256JcsHex({ activeWaivers: waivSorted, resolvedScopeVectors: vecSorted });
}

export async function verifyAndParsePack(rawBytes, expectedSha256Hex) {
  const expected = String(expectedSha256Hex || '').trim().toLowerCase().replace(/^sha256:/, '');
  if (!SHA256_HEX_RE.test(expected)) {
    throw new PackIntegrityError('invalid pinned SHA-256 digest format');
  }
  const bytes = rawBytes instanceof Uint8Array
    ? rawBytes
    : rawBytes instanceof ArrayBuffer
      ? new Uint8Array(rawBytes)
      : null;
  if (!bytes) {
    throw new PackIntegrityError('pack input must be Uint8Array or ArrayBuffer');
  }
  const actual = await sha256BytesHex(bytes);
  if (actual !== expected) {
    throw new PackIntegrityError(`interrogation-pack.json SHA-256 mismatch (got ${actual}, expected ${expected})`);
  }
  const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  return JSON.parse(text);
}

export function isAllowedDocUrl(url) {
  const s = String(url || '').trim();
  if (!s) return false;
  if (s.startsWith('./') || s.startsWith('../')) return true;
  return ALLOWED_DOC_URLS.some((prefix) => s.startsWith(prefix));
}

// ---------------------------------------------------------------------------
// 2. External Bootstrap Preflight Assertion (Browser: LLM always disabled)
// ---------------------------------------------------------------------------

export function evaluatePreflight({ cloud = '', isolationClass = '', offline = true } = {}) {
  const c = String(cloud || '').trim().toLowerCase();
  const iso = String(isolationClass || '').trim().toLowerCase();
  const supportedClouds = new Set(['public', 'commercial', 'usgov', 'sovereign-usgov']);
  const supportedIso = new Set(['standard', 'regulated-itar-cui', 'sovereign-usgov', 'cleanroom']);
  if (!supportedClouds.has(c)) {
    return {
      allowed: false,
      exitStatus: 'unsupported-environment',
      reason: `unsupported or unspecified cloud '${c}'`,
      llmAllowed: false,
      cloud: c,
      isolationClass: iso,
      offline: Boolean(offline)
    };
  }
  if (!supportedIso.has(iso)) {
    return {
      allowed: false,
      exitStatus: 'unsupported-environment',
      reason: `unsupported or unspecified isolationClass '${iso}'`,
      llmAllowed: false,
      cloud: c,
      isolationClass: iso,
      offline: Boolean(offline)
    };
  }
  return {
    allowed: true,
    exitStatus: 'ready',
    reason: 'supported',
    llmAllowed: false,
    cloud: c,
    isolationClass: iso,
    offline: Boolean(offline)
  };
}

// ---------------------------------------------------------------------------
// 3. Pure Strong Kleene (K3) Expression Evaluator
// ---------------------------------------------------------------------------

function k3Not(x) {
  if (x === K_TRUE) return K_FALSE;
  if (x === K_FALSE) return K_TRUE;
  return K_UNKNOWN;
}

function k3And(values) {
  let hasUnknown = false;
  for (const v of values) {
    if (v === K_FALSE) return K_FALSE;
    if (v === K_UNKNOWN) hasUnknown = true;
  }
  return hasUnknown ? K_UNKNOWN : K_TRUE;
}

function k3Or(values) {
  let hasUnknown = false;
  for (const v of values) {
    if (v === K_TRUE) return K_TRUE;
    if (v === K_UNKNOWN) hasUnknown = true;
  }
  return hasUnknown ? K_UNKNOWN : K_FALSE;
}

function strictEqual(a, b) {
  return typeof a === typeof b && a === b;
}

export function resolveSlot(assignments, fieldName) {
  const slot = assignments && Object.prototype.hasOwnProperty.call(assignments, fieldName)
    ? assignments[fieldName]
    : null;
  if (!slot) return { value: null, tag: 'absent' };
  const obs = slot.observed;
  if (obs && typeof obs === 'object' && obs.value !== undefined && obs.value !== null) {
    return { value: obs.value, tag: PROV_OBSERVED };
  }
  const decl = slot.declared;
  if (decl && typeof decl === 'object') {
    const prov = String(decl.provenance || 'absent');
    if (META_PROVENANCES.has(prov)) return { value: null, tag: prov };
    if (decl.value !== undefined && decl.value !== null) return { value: decl.value, tag: prov };
  }
  return { value: null, tag: 'absent' };
}

export function evalExprK3(expr, assignments) {
  if (Object.prototype.hasOwnProperty.call(expr, 'all')) {
    return k3And(expr.all.map((sub) => evalExprK3(sub, assignments)));
  }
  if (Object.prototype.hasOwnProperty.call(expr, 'any')) {
    return k3Or(expr.any.map((sub) => evalExprK3(sub, assignments)));
  }
  if (Object.prototype.hasOwnProperty.call(expr, 'not')) {
    return k3Not(evalExprK3(expr.not, assignments));
  }
  if (Object.prototype.hasOwnProperty.call(expr, 'implies')) {
    const [ant, cons] = expr.implies;
    return k3Or([k3Not(evalExprK3(ant, assignments)), evalExprK3(cons, assignments)]);
  }

  const { value: actual, tag } = resolveSlot(assignments, expr.field);
  const op = expr.op;

  if (op === 'is_absent') return tag === 'absent' ? K_TRUE : K_FALSE;
  if (op === 'is_unknown') return tag === PROV_UNKNOWN ? K_TRUE : K_FALSE;
  if (op === 'is_undecided') return tag === PROV_UNDECIDED ? K_TRUE : K_FALSE;
  if (op === 'is_unset') {
    return (tag === 'absent' || tag === PROV_UNKNOWN || tag === PROV_UNDECIDED) ? K_TRUE : K_FALSE;
  }

  if (actual === null || tag === 'absent' || tag === PROV_UNKNOWN || tag === PROV_UNDECIDED) {
    return K_UNKNOWN;
  }
  const expected = expr.value;
  if (op === 'eq') return strictEqual(actual, expected) ? K_TRUE : K_FALSE;
  if (op === 'ne') return strictEqual(actual, expected) ? K_FALSE : K_TRUE;
  if (op === 'in') return expected.some((e) => strictEqual(actual, e)) ? K_TRUE : K_FALSE;
  if (op === 'gt' || op === 'gte' || op === 'lt' || op === 'lte') {
    if (typeof actual !== 'number' || typeof expected !== 'number') return K_UNKNOWN;
    if (op === 'gt') return actual > expected ? K_TRUE : K_FALSE;
    if (op === 'gte') return actual >= expected ? K_TRUE : K_FALSE;
    if (op === 'lt') return actual < expected ? K_TRUE : K_FALSE;
    return actual <= expected ? K_TRUE : K_FALSE;
  }
  throw new Error(`unsupported operator '${op}'`);
}

// ---------------------------------------------------------------------------
// 4. Fixed-Point GAC, Tri-State Sat(), QuickXPlain & Priority FastDiag
// ---------------------------------------------------------------------------

function valueKey(val) {
  return `${typeof val}:${jcsDumps(val)}`;
}

function pairKey(vn, val) {
  return `${vn}=${valueKey(val)}`;
}

function* cartesianProduct(arrays) {
  if (!arrays.length) {
    yield [];
    return;
  }
  const idx = new Array(arrays.length).fill(0);
  while (true) {
    yield arrays.map((a, i) => a[idx[i]]);
    let pos = arrays.length - 1;
    while (pos >= 0) {
      idx[pos] += 1;
      if (idx[pos] < arrays[pos].length) break;
      idx[pos] = 0;
      pos -= 1;
    }
    if (pos < 0) return;
  }
}

export function pruneDomainsGac(domains, constraints, maxCartesian = 256) {
  const ordered = [...constraints].sort((a, b) => utf16Compare(a.ruleId, b.ruleId));
  const cur = {};
  for (const [k, v] of Object.entries(domains)) cur[k] = [...v];
  const cited = {};

  while (true) {
    let changed = false;
    for (const rule of ordered) {
      let prod = 1;
      for (const vn of rule.varsUsed) prod *= (cur[vn] ? cur[vn].length : 0);
      if (prod === 0) return { domains: null, citedRules: finalizeCited(cited) };
      if (rule.varsUsed.length > 3 || prod > maxCartesian) continue;

      const supported = {};
      for (const vn of rule.varsUsed) supported[vn] = new Set();
      const valLists = rule.varsUsed.map((vn) => cur[vn]);
      for (const combo of cartesianProduct(valLists)) {
        const assign = {};
        for (let i = 0; i < rule.varsUsed.length; i++) assign[rule.varsUsed[i]] = combo[i];
        if (rule.check(assign)) {
          for (const vn of rule.varsUsed) supported[vn].add(valueKey(assign[vn]));
        }
      }
      for (const vn of rule.varsUsed) {
        const next = cur[vn].filter((val) => supported[vn].has(valueKey(val)));
        if (!next.length) {
          if (!cited[vn]) cited[vn] = new Set();
          cited[vn].add(rule.ruleId);
          return { domains: null, citedRules: finalizeCited(cited) };
        }
        if (next.length < cur[vn].length) {
          cur[vn] = next;
          if (!cited[vn]) cited[vn] = new Set();
          cited[vn].add(rule.ruleId);
          changed = true;
        }
      }
    }
    if (!changed) break;
  }
  return { domains: cur, citedRules: finalizeCited(cited) };
}

function finalizeCited(cited) {
  const out = {};
  for (const [k, s] of Object.entries(cited)) out[k] = [...s].sort(utf16Compare);
  return out;
}

export function createSatBudget(perCallMs = 2000, totalBudgetMs = 15000) {
  return { perCallMs, totalBudgetMs, totalElapsedMs: 0 };
}

function nowMs() {
  return (typeof performance !== 'undefined' && typeof performance.now === 'function')
    ? performance.now()
    : Date.now();
}

export function existsCompletion(
  baseDomains,
  constraints,
  pinnedBg = {},
  assertions = {},
  retired = [],
  budget = null,
  forceTimeoutForTest = false
) {
  if (forceTimeoutForTest) return { status: SAT_UNKNOWN, witness: null };
  const activeBudget = budget || createSatBudget();
  const start = nowMs();
  const retiredSet = new Set(retired.map(([vn, val]) => pairKey(vn, val)));

  const domains = {};
  for (const [vn, vals] of Object.entries(baseDomains)) {
    const hasPin = Object.prototype.hasOwnProperty.call(pinnedBg, vn);
    const hasDecl = Object.prototype.hasOwnProperty.call(assertions, vn);
    if (hasPin && hasDecl && valueKey(pinnedBg[vn]) !== valueKey(assertions[vn])) {
      return { status: UNSAT, witness: null };
    }
    if (hasPin) {
      const val = pinnedBg[vn];
      if (!vals.some((x) => valueKey(x) === valueKey(val))) return { status: UNSAT, witness: null };
      domains[vn] = [val];
    } else if (hasDecl) {
      const val = assertions[vn];
      if (retiredSet.has(pairKey(vn, val))) return { status: UNSAT, witness: null };
      if (!vals.some((x) => valueKey(x) === valueKey(val))) return { status: UNSAT, witness: null };
      domains[vn] = [val];
    } else {
      const avail = vals.filter((x) => !retiredSet.has(pairKey(vn, x)));
      if (!avail.length) return { status: UNSAT, witness: null };
      domains[vn] = avail;
    }
  }

  const init = pruneDomainsGac(domains, constraints);
  if (init.domains === null) {
    activeBudget.totalElapsedMs += nowMs() - start;
    return { status: UNSAT, witness: null };
  }

  const orderedRules = [...constraints].sort((a, b) => utf16Compare(a.ruleId, b.ruleId));

  function remainingMs() {
    const elapsed = nowMs() - start;
    return Math.min(activeBudget.perCallMs - elapsed, activeBudget.totalBudgetMs - activeBudget.totalElapsedMs - elapsed);
  }

  function backtrack(doms) {
    if (remainingMs() <= 0) return { status: SAT_UNKNOWN, witness: null };
    const unassigned = Object.keys(doms).filter((vn) => doms[vn].length > 1);
    if (!unassigned.length) {
      const cand = {};
      for (const [vn, vals] of Object.entries(doms)) cand[vn] = vals[0];
      for (const rule of orderedRules) {
        if (!rule.check(cand)) return { status: UNSAT, witness: null };
      }
      return { status: SAT, witness: cand };
    }
    unassigned.sort((a, b) => {
      const diff = doms[a].length - doms[b].length;
      return diff !== 0 ? diff : utf16Compare(a, b);
    });
    const pick = unassigned[0];
    for (const val of doms[pick]) {
      const nxt = {};
      for (const [k, v] of Object.entries(doms)) nxt[k] = k === pick ? [val] : [...v];
      const step = pruneDomainsGac(nxt, orderedRules);
      if (step.domains === null) continue;
      const partial = {};
      for (const [k, v] of Object.entries(step.domains)) if (v.length === 1) partial[k] = v[0];
      let earlyFail = false;
      for (const rule of orderedRules) {
        if (rule.varsUsed.every((u) => Object.prototype.hasOwnProperty.call(partial, u)) && !rule.check(partial)) {
          earlyFail = true;
          break;
        }
      }
      if (earlyFail) continue;
      const sub = backtrack(step.domains);
      if (sub.status === SAT || sub.status === SAT_UNKNOWN) return sub;
    }
    return { status: UNSAT, witness: null };
  }

  const out = backtrack(init.domains);
  activeBudget.totalElapsedMs += nowMs() - start;
  return out;
}

function listToMap(items) {
  const out = {};
  for (const [vn, val] of items) {
    if (Object.prototype.hasOwnProperty.call(out, vn) && valueKey(out[vn]) !== valueKey(val)) {
      return { map: null, ok: false };
    }
    out[vn] = val;
  }
  return { map: out, ok: true };
}

export function quickXplain(baseDomains, bgConstraints, pinnedBg, cUser, retired = [], budget = null) {
  const items = [...cUser];
  const checkSub = (sub) => {
    const { map, ok } = listToMap(sub);
    if (!ok) return UNSAT;
    return existsCompletion(baseDomains, bgConstraints, pinnedBg, map, retired, budget).status;
  };
  const root = checkSub(items);
  if (root !== UNSAT) return { status: root, mus: [] };
  if (items.length === 1) return { status: UNSAT, mus: items };

  function qx(b, d, c) {
    if (d.length) {
      const st = checkSub(b);
      if (st === SAT_UNKNOWN) return { status: SAT_UNKNOWN, mus: [] };
      if (st === UNSAT) return { status: UNSAT, mus: [] };
    }
    if (c.length === 1) return { status: UNSAT, mus: [...c] };
    const k = Math.floor(c.length / 2);
    const c1 = c.slice(0, k);
    const c2 = c.slice(k);
    const r2 = qx(b.concat(c1), c1, c2);
    if (r2.status === SAT_UNKNOWN) return r2;
    const r1 = qx(b.concat(r2.mus), r2.mus, c1);
    if (r1.status === SAT_UNKNOWN) return r1;
    return { status: UNSAT, mus: r1.mus.concat(r2.mus) };
  }

  return qx([], [], items);
}

export function fastDiag(baseDomains, bgConstraints, pinnedBg, cOrdered, retired = [], budget = null) {
  const items = [...cOrdered];
  const checkSub = (sub) => {
    const { map, ok } = listToMap(sub);
    if (!ok) return UNSAT;
    return existsCompletion(baseDomains, bgConstraints, pinnedBg, map, retired, budget).status;
  };
  const root = checkSub(items);
  if (root !== UNSAT) return { status: root, mcs: [] };

  function fd(d, c, ac) {
    if (d.length) {
      const st = checkSub(ac);
      if (st === SAT_UNKNOWN) return { status: SAT_UNKNOWN, mcs: [] };
      if (st === SAT) return { status: UNSAT, mcs: [] };
    }
    if (c.length === 1) return { status: UNSAT, mcs: [...c] };
    const k = Math.floor(c.length / 2);
    const c1 = c.slice(0, k);
    const c2 = c.slice(k);
    const c1Keys = new Set(c1.map(([vn, val]) => pairKey(vn, val)));
    const acMinusC1 = ac.filter(([vn, val]) => !c1Keys.has(pairKey(vn, val)));
    const r1 = fd(c1, c2, acMinusC1);
    if (r1.status === SAT_UNKNOWN) return r1;
    const d1Keys = new Set(r1.mcs.map(([vn, val]) => pairKey(vn, val)));
    const acMinusD1 = ac.filter(([vn, val]) => !d1Keys.has(pairKey(vn, val)));
    const r2 = fd(r1.mcs, c1, acMinusD1);
    if (r2.status === SAT_UNKNOWN) return r2;
    return { status: UNSAT, mcs: r1.mcs.concat(r2.mcs) };
  }

  return fd([], items, items);
}

export function proposeReplacementRepairs(
  baseDomains,
  bgConstraints,
  pinnedBg,
  remainingAssertions,
  retractedVars,
  retired = [],
  budget = null,
  maxTuples = 256
) {
  const retiredSet = new Set(retired.map(([vn, val]) => pairKey(vn, val)));
  const candLists = [];
  for (const vn of retractedVars) {
    const opts = (baseDomains[vn] || []).filter((x) => !retiredSet.has(pairKey(vn, x)));
    if (!opts.length) return { status: UNSAT, repairs: [] };
    candLists.push(opts);
  }
  const repairs = [];
  let checked = 0;
  for (const combo of cartesianProduct(candLists)) {
    if (checked >= maxTuples) break;
    checked += 1;
    const candMap = { ...remainingAssertions };
    const repl = {};
    for (let i = 0; i < retractedVars.length; i++) {
      candMap[retractedVars[i]] = combo[i];
      repl[retractedVars[i]] = combo[i];
    }
    const st = existsCompletion(baseDomains, bgConstraints, pinnedBg, candMap, retired, budget).status;
    if (st === SAT_UNKNOWN) return { status: SAT_UNKNOWN, repairs: [] };
    if (st === SAT) repairs.push(repl);
  }
  repairs.sort((a, b) => utf16Compare(jcsDumps(a), jcsDumps(b)));
  return { status: repairs.length ? SAT : UNSAT, repairs };
}

export function inheritRetiredOnSplit(parentRetired, baseCohortId, excCohortId) {
  const baseOut = parentRetired.map((item) => ({ ...item, cohortId: baseCohortId }));
  const excOut = parentRetired
    .filter((item) => item.scope === 'est' || item.scope === 'sub')
    .map((item) => ({ ...item, cohortId: excCohortId }));
  return { baseRetired: baseOut, excRetired: excOut };
}

// ---------------------------------------------------------------------------
// 5. Global-Aggregate Rules, Wave-00 Formula & Three-Valued Cost Guard
// ---------------------------------------------------------------------------

export function wave00Size(totalUsers) {
  if (totalUsers <= 0) return 0;
  return Math.min(totalUsers, Math.min(250, Math.max(5, Math.ceil(0.03 * totalUsers))));
}

export function sampleBandOrSuppress(exactUsers) {
  if (exactUsers < 10) return null;
  if (exactUsers <= 25) return '10-25';
  if (exactUsers <= 100) return '26-100';
  return '100+';
}

export function evaluateAggregateRule(rule, cohorts) {
  const where = rule.where;
  const filtered = [];
  for (const ch of cohorts) {
    if (!where) {
      filtered.push(ch);
    } else {
      const wrapped = {};
      for (const [k, v] of Object.entries(ch)) wrapped[k] = { observed: { value: v, source: 'c11' }, declared: null };
      const res = evalExprK3(where, wrapped);
      if (res === K_TRUE) filtered.push(ch);
      else if (res === K_UNKNOWN) return 'unresolved';
    }
  }
  const agg = rule.jointAggregator;
  const groups = new Map();
  for (const ch of filtered) {
    const gv = ch[agg.groupBy];
    if (gv === undefined || gv === null) continue;
    if (!groups.has(gv)) groups.set(gv, []);
    groups.get(gv).push(ch);
  }
  for (const items of groups.values()) {
    const vals = items.map((it) => it[agg.field]);
    if (vals.some((v) => v === undefined || v === null)) return 'unresolved';
    let total;
    if (agg.fn === 'sum') total = vals.reduce((a, b) => a + b, 0);
    else if (agg.fn === 'max') total = Math.max(...vals);
    else throw new Error(`unsupported aggregate fn '${agg.fn}'`);
    const thr = agg.threshold;
    const op = agg.op;
    const ok = op === 'lte' ? total <= thr
      : op === 'lt' ? total < thr
        : op === 'gte' ? total >= thr
          : op === 'gt' ? total > thr
            : op === 'eq' ? total === thr
              : total !== thr;
    if (!ok) return rule.defaultOutcome;
  }
  return 'allowed';
}

function round2(n) {
  return Math.round((n + Number.EPSILON) * 100) / 100;
}

export function evaluateCostGuard(
  rateSnapshot,
  asOfIsoDate,
  splitKind,
  singlePooledHosts,
  splitPooledHosts,
  personalUsersAdded,
  storageTier,
  totalUsers,
  splitUserCounts,
  sharePlacement = 'new-share-in-shared-account',
  profileGibPerUser = 30.0
) {
  const retrievedMs = Date.parse(`${rateSnapshot && rateSnapshot.retrievedOn}T00:00:00Z`);
  const asOfMs = Date.parse(`${asOfIsoDate}T00:00:00Z`);
  const maxAgeDays = Number(rateSnapshot && rateSnapshot.freshnessDays !== undefined ? rateSnapshot.freshnessDays : 30);
  if (Number.isNaN(retrievedMs) || Number.isNaN(asOfMs) || ((asOfMs - retrievedMs) / 86400000) > maxAgeDays) {
    return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
  }
  const rates = (rateSnapshot && rateSnapshot.rates) || {};
  const duty = (rateSnapshot && rateSnapshot.dutyCycle) || {};
  const activeHrs = duty.activeHoursPerMonth;
  const d8Hr = rates.d8adsV5HourlyUsd;
  const d4Hr = rates.d4adsV5ProxyHourlyUsd;
  const p10Mo = rates.p10OsDiskMonthlyUsd;
  if ([activeHrs, d8Hr, d4Hr, p10Mo].some((x) => x === null || x === undefined)) {
    return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
  }

  const deltaComp = (splitPooledHosts - singlePooledHosts) * d8Hr * activeHrs
    + personalUsersAdded * (d4Hr * activeHrs + p10Mo);

  let deltaStor = 0;
  if (sharePlacement === 'same-share') {
    deltaStor = 0;
  } else if (storageTier === 'v1-premium') {
    const v1Rate = rates.premiumFilesV1PerGibMonthlyUsd;
    if (v1Rate === null || v1Rate === undefined) return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
    const singleGib = Math.max(100, totalUsers * profileGibPerUser * 1.25);
    const splitGib = splitUserCounts.filter((u) => u > 0).reduce((s, u) => s + Math.max(100, u * profileGibPerUser * 1.25), 0);
    deltaStor = (splitGib - singleGib) * v1Rate;
  } else if (storageTier === 'v2-ssd' || storageTier === 'v2-hdd') {
    return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
  } else {
    return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
  }

  if (sharePlacement === 'new-isolated-account') {
    const pe = rates.privateEndpointMonthlyUsd;
    const dns = rates.privateDnsZoneMonthlyUsd;
    if (pe === null || dns === null || pe === undefined || dns === undefined) {
      return { outcome: 'unknown', deltaCompMo: null, deltaStorMo: null };
    }
    deltaStor += pe + dns;
  }

  const totalDelta = round2(deltaComp + deltaStor);
  return {
    outcome: totalDelta > 0 ? 'positive' : 'non-positive',
    deltaCompMo: round2(deltaComp),
    deltaStorMo: round2(deltaStor)
  };
}

// ---------------------------------------------------------------------------
// 6. Runtime Redaction Linter, LLM Proposal Validator & Question Selector
// ---------------------------------------------------------------------------

export function lintExportRedaction(doc) {
  const issues = [];
  function walk(node, path) {
    if (typeof node === 'string') {
      for (const [label, rx] of [
        ['email', EMAIL_RE],
        ['uuid', UUID_RE],
        ['ipv4', IPV4_RE],
        ['ipv6', IPV6_RE],
        ['netbios-user', NETBIOS_USER_RE],
        ['azure-resource-id', AZURE_RES_ID_RE],
        ['internal-fqdn', INTERNAL_FQDN_RE]
      ]) {
        if (rx.test(node)) issues.push(`${path}: matched ${label}`);
      }
    } else if (Array.isArray(node)) {
      for (let i = 0; i < node.length; i++) walk(node[i], `${path}[${i}]`);
    } else if (node && typeof node === 'object') {
      for (const [k, v] of Object.entries(node)) {
        if (FORBIDDEN_EXPORT_KEYS.has(k)) issues.push(`${path}.${k}: forbidden private field in export`);
        if ((k === 'cohortId' || k === 'stampId' || k === 'scopeId' || k === 'storageAccountId') && typeof v === 'string' && !PSEUDONYM_RE.test(v)) {
          issues.push(`${path}.${k}: invalid pseudonym '${v}'`);
        }
        if (k === 'sampleBand' && !EXPORT_ALLOWED_BANDS.has(v)) {
          issues.push(`${path}.${k}: disallowed sampleBand '${v}' (must suppress <10)`);
        }
        walk(v, `${path}.${k}`);
      }
    }
  }
  walk(doc, '$');
  return issues;
}

export function validateLlmProposals(proposals, scrubbedInput, mutableDomains, observedC11Vars) {
  const obsSet = observedC11Vars instanceof Set ? observedC11Vars : new Set(observedC11Vars || []);
  const accepted = [];
  for (const prop of proposals || []) {
    const vn = prop && prop.var;
    const val = prop && prop.proposedValue;
    const quote = prop && prop.quoteSpan;
    if (typeof vn !== 'string' || obsSet.has(vn) || !Object.prototype.hasOwnProperty.call(mutableDomains, vn)) continue;
    if (val === null || val === undefined || !mutableDomains[vn].some((x) => valueKey(x) === valueKey(val))) continue;
    if (typeof quote !== 'string' || !quote || !scrubbedInput.includes(quote)) continue;
    accepted.push({ var: vn, proposedValue: val, provenance: PROV_LLM, selected: false });
  }
  return accepted;
}

export function selectNextQuestion(questions, assignments, domains, localConstraints, orderingMode = 'active-info-gain') {
  if (orderingMode !== 'active-info-gain' && orderingMode !== 'active-mrv') {
    throw new Error(`unsupported orderingMode '${orderingMode}'`);
  }
  const eligible = [];
  for (const q of questions) {
    const allResolved = q.binds.every((vn) => {
      const { tag } = resolveSlot(assignments, vn);
      return tag === PROV_OBSERVED || tag === PROV_CONFIRMED || tag === PROV_GAC;
    });
    if (allResolved) continue;
    if (q.guard !== null && q.guard !== undefined && evalExprK3(q.guard, assignments) === K_FALSE) continue;
    eligible.push(q);
  }
  if (!eligible.length) return null;

  function score(q) {
    const qvars = new Set(q.binds);
    let activeDeg = 0;
    for (const c of localConstraints) {
      const hits = c.varsUsed.some((u) => qvars.has(u));
      const openOther = c.varsUsed.some((u) => !qvars.has(u) && (domains[u] ? domains[u].length : 0) > 1);
      if (hits && openOther) activeDeg += 1;
    }
    const maxDom = Math.max(...q.binds.map((vn) => (domains[vn] ? domains[vn].length : 0)));
    const domKey = orderingMode === 'active-info-gain' ? -maxDom : maxDom;
    return [-activeDeg, domKey, q.id];
  }

  eligible.sort((a, b) => {
    const sa = score(a);
    const sb = score(b);
    if (sa[0] !== sb[0]) return sa[0] - sb[0];
    if (sa[1] !== sb[1]) return sa[1] - sb[1];
    return utf16Compare(sa[2], sb[2]);
  });
  return eligible[0];
}

// ---------------------------------------------------------------------------
// 7. Mode A C11 Preloader, Bundle Builder, Intake Adapter & Markdown Summary
// ---------------------------------------------------------------------------

function makeObservedSlot(value) {
  return { observed: { value, source: 'c11', immutable: true }, declared: null };
}

function deriveLicenseTier(entra) {
  const skus = entra && entra.subscribedSkus;
  if (!skus || typeof skus !== 'object') return null;
  let tier = null;
  for (const [k, v] of Object.entries(skus)) {
    if (typeof v !== 'number' || v <= 0) continue;
    const upper = k.toUpperCase();
    if (upper.includes('E7') || upper.includes('FRONTIER')) return 'e7';
    if (upper.includes('E5')) tier = 'e5';
    else if (tier === null && /E3|F3|SPB|BUSINESS_PREMIUM/.test(upper)) tier = 'floor';
  }
  return tier;
}

export function preloadC11Facts(snapshot) {
  const estateId = String((snapshot && snapshot.estate) || '');
  const estateSlots = {};
  if (snapshot && snapshot.cloud) estateSlots['est.cloud'] = makeObservedSlot(String(snapshot.cloud));
  const licTier = deriveLicenseTier(snapshot && snapshot.entra);
  if (licTier) estateSlots['est.licenseTier'] = makeObservedSlot(licTier);
  const sca = snapshot && snapshot.m365 && snapshot.m365.m365AppsSharedComputerActivation;
  if (typeof sca === 'boolean') estateSlots['est.desktopOfficeDeployed'] = makeObservedSlot(sca);
  if (snapshot && Array.isArray(snapshot.isolationEdges) && snapshot.isolationEdges.length) {
    estateSlots['est.isolationEdges'] = makeObservedSlot(snapshot.isolationEdges);
  }

  const subscriptions = {};
  const hostPools = {};
  for (const sub of (snapshot && Array.isArray(snapshot.subscriptions) ? snapshot.subscriptions : [])) {
    if (!sub || !sub.id) continue;
    const sSlots = {};
    const la = sub.logAnalytics;
    if (la && typeof la === 'object') {
      if (typeof la.sentinelEnabled === 'boolean') sSlots['sub.sentinelEnabled'] = makeObservedSlot(la.sentinelEnabled);
      if (typeof la.sentinelDataLakeAttached === 'boolean') sSlots['sub.sentinelDataLakeAttached'] = makeObservedSlot(la.sentinelDataLakeAttached);
      const misuse = la.sentinelDataLakeAttached === true
        || (la.sentinelEnabled === false && (licTier === 'e5' || licTier === 'e7') && typeof la.uncappedWorkspaces === 'number' && la.uncappedWorkspaces > 0);
      sSlots['sub.sentinelGrantMisuseDetected'] = makeObservedSlot(misuse);
    }
    const storage = Array.isArray(sub.storageAccounts) ? sub.storageAccounts : [];
    if (storage.length) {
      const tiers = new Set();
      for (const sa of storage) {
        const sku = String((sa && sa.sku) || '').toLowerCase();
        if (sku.includes('premium') || sku.includes('ssd')) tiers.add('ssd');
        else if (sku.includes('standard') || sku.includes('hdd')) tiers.add('hdd');
      }
      if (tiers.size === 1) sSlots['sub.mediaTier'] = makeObservedSlot([...tiers][0]);
      else if (tiers.size > 1) sSlots['sub.mediaTier'] = makeObservedSlot('mixed');
    }
    subscriptions[sub.id] = sSlots;

    for (const hp of (Array.isArray(sub.hostPools) ? sub.hostPools : [])) {
      if (!hp || !hp.id) continue;
      const hSlots = {};
      if (hp.type) hSlots['hp.poolType'] = makeObservedSlot(String(hp.type).toLowerCase());
      if (hp.hostPlacement) hSlots['hp.hostPlacement'] = makeObservedSlot(String(hp.hostPlacement).toLowerCase());
      if (typeof hp.maxSessionLimit === 'number') hSlots['hp.maxSessionLimit'] = makeObservedSlot(hp.maxSessionLimit);
      const sh = hp.sessionHosts;
      if (sh && typeof sh === 'object') {
        if (typeof sh.gpuHosts === 'number') hSlots['hp.gpuVendor'] = makeObservedSlot(sh.gpuHosts > 0 ? 'nvidia' : 'none');
        if (typeof sh.total === 'number') hSlots['hp.estimatedHosts'] = makeObservedSlot(sh.total);
      }
      hostPools[hp.id] = hSlots;
    }
  }

  return { schema: 'avd-interrogation-preload/v1', estate: estateId, estateSlots, subscriptions, hostPools };
}

export async function buildInterrogationBundle({
  status = 'aligned-with-blockers',
  ruleSetSha256,
  cohorts = [],
  decisions = [],
  conflicts = [],
  blockers = [],
  costGuardOutcome = 'unknown',
  activeWaivers = []
}) {
  let suppressed = 0;
  const exportedCohorts = [];
  for (const ch of cohorts) {
    const band = typeof ch.exactUserCount === 'number' ? sampleBandOrSuppress(ch.exactUserCount) : ch.sampleBand;
    if (!band || !EXPORT_ALLOWED_BANDS.has(band)) {
      suppressed += 1;
      continue;
    }
    exportedCohorts.push({
      cohortId: ch.cohortId,
      stampId: ch.stampId,
      sampleBand: band,
      outcome: ch.outcome || 'allowed'
    });
  }
  const trackFingerprint = await computeTrackFingerprint(decisions, activeWaivers);
  const bundle = {
    schema: 'avd-interrogation-bundle/v1',
    status,
    ruleSetSha256: ruleSetSha256.startsWith('sha256:') ? ruleSetSha256 : `sha256:${ruleSetSha256}`,
    trackFingerprint,
    suppressedSmallCohortCount: suppressed,
    cohorts: exportedCohorts,
    decisions,
    conflicts,
    blockers,
    costGuardOutcome
  };
  const issues = lintExportRedaction(bundle);
  if (issues.length) {
    throw new Error(`Export redaction failed: ${issues.join('; ')}`);
  }
  return bundle;
}

export function buildIntakeFromBundle(bundle, opts) {
  const issues = lintExportRedaction(bundle);
  if (issues.length) throw new Error(`Bundle rejected by redaction check: ${issues.join('; ')}`);
  const o = opts || {};
  const scopeDecls = {};
  const top = {};
  const hostAgents = [];
  let identityConstraints = o.identityConstraints || 'undecided';
  let cloud = o.cloud || '';
  const validScopeFields = new Set(['isolationClass', 'availabilityClass', 'legacyAuthRequired', 'infraPosture', 'licenseTier', 'licenseSku']);
  for (const d of (bundle.decisions || [])) {
    const parts = String(d.field || '').split('.');
    const leaf = parts[parts.length - 1];
    if (d.value === null || d.value === undefined) continue;
    if (leaf === 'identityLane' && ['entra-only', 'hybrid-ad', 'entra-ds', 'undecided'].includes(d.value)) {
      identityConstraints = d.value;
      continue;
    }
    if (leaf === 'cloud' && (d.value === 'commercial' || d.value === 'usgov')) {
      cloud = d.value;
      continue;
    }
    if (leaf === 'hostAgent' && !hostAgents.includes(d.value)) {
      hostAgents.push(d.value);
      continue;
    }
    if (validScopeFields.has(leaf) && /^(est|sub|hp)-[0-9a-f]{8}$/.test(d.cohortId)) {
      if (!scopeDecls[d.cohortId]) scopeDecls[d.cohortId] = { scopeId: d.cohortId };
      scopeDecls[d.cohortId][leaf] = d.value;
      if (top[leaf] === undefined) top[leaf] = d.value;
    }
  }
  const intake = {
    schema: 'avd-intake/v1',
    estate: o.estate,
    answeredOn: o.answeredOn,
    residency: { required: Boolean(o.residencyRequired), regions: o.residencyRequired ? (o.residencyRegions || []) : [] },
    preferredRegions: o.preferredRegions || [],
    existingHub: o.existingHub || 'none',
    identityConstraints,
    workingHours: o.workingHours
  };
  if (cloud) intake.cloud = cloud;
  for (const k of validScopeFields) if (top[k] !== undefined) intake[k] = top[k];
  if (hostAgents.length) intake.hostAgents = hostAgents;
  const declList = Object.values(scopeDecls);
  if (declList.length) intake.scopeDeclarations = declList;
  if (Array.isArray(o.waivers) && o.waivers.length) intake.waivers = o.waivers;
  return intake;
}

export function renderDecisionRegisterMarkdown(bundle) {
  const lines = [
    '# Deterministic Design Interrogation Decision Register',
    '',
    `- Schema: ${bundle.schema}`,
    `- Status: ${bundle.status}`,
    `- Rule set: ${bundle.ruleSetSha256}`,
    `- Track fingerprint: ${bundle.trackFingerprint}`,
    `- Cost guard outcome: ${bundle.costGuardOutcome}`,
    `- Suppressed small cohorts (<10 users): ${bundle.suppressedSmallCohortCount}`,
    '',
    '## Decisions',
    ''
  ];
  for (const d of (bundle.decisions || [])) {
    lines.push(`- ${d.cohortId} / ${d.field}: ${String(d.value)} (${d.provenance})`);
  }
  lines.push('', '## Discovery Blockers', '');
  if (!(bundle.blockers || []).length) {
    lines.push('- None.');
  } else {
    for (const b of bundle.blockers) {
      lines.push(`- ${b.cohortId} / ${b.field}: ${b.epistemicState}`);
    }
  }
  lines.push('', '## Conflicts', '');
  if (!(bundle.conflicts || []).length) {
    lines.push('- None.');
  } else {
    for (const c of bundle.conflicts) {
      lines.push(`- ${c.cohortId}: MUS [${(c.mus || []).join(', ')}]`);
    }
  }
  lines.push('', 'Personal project, not for production, as is; not affiliated with the author\'s employer, Liquidware or Microsoft.');
  return lines.join('\n') + '\n';
}
