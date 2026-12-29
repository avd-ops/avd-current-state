/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   interrogate-core.js: pure zero-dependency UMD module for the zero-LLM deterministic AVD design
   interrogation engine (avd-ops ADR 0062 Phase 3 / ADR 0074 Wave 2). Runs identically in browsers
   (<script defer>) and Node.js 22+ (createRequire).
   No DOM, no network calls, no persistent browser storage, strict RFC 8785 (JCS) + Unicode NFC parity. */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.InterrogateCore = factory();
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  const MAX_SAFE_INT = 9007199254740991;
  const MIN_SAFE_INT = -MAX_SAFE_INT;

  const K_TRUE = 'T';
  const K_FALSE = 'F';
  const K_UNKNOWN = 'U';

  const SAT = 'SAT';
  const UNSAT = 'UNSAT';
  const SAT_UNKNOWN = 'UNKNOWN';

  const PROV_OBSERVED = 'observed-c11';
  const PROV_CONFIRMED = 'confirmed';
  const PROV_PRIOR = 'prior';
  const PROV_GAC = 'gac-deduced';
  const PROV_LLM = 'llm-proposed';
  const PROV_UNKNOWN = 'unknown';
  const PROV_UNDECIDED = 'undecided';
  const META_PROVENANCES = new Set([PROV_UNKNOWN, PROV_UNDECIDED]);

  const SOURCE_OBSERVED = 'observed-c11';
  const SOURCE_HUMAN = 'human';
  const SOURCE_PRIOR = 'prior';
  const SOURCE_GAC = 'gac-deduced';
  const SOURCE_LLM = 'llm-proposed';
  const VALID_DECISION_SOURCES = new Set([SOURCE_OBSERVED, SOURCE_HUMAN, SOURCE_PRIOR, SOURCE_GAC, SOURCE_LLM]);

  const STRICT_V1_ESTATE_RE = /^est-[0-9a-f]{8}$/;
  const STRICT_V1_SCOPE_RE = /^(est|sub|hp)-[0-9a-f]{8}$/;
  const SCOPE_V2_RE = /^(est|sub|hp)-[0-9a-z]{4,12}$/;

  const VAR_SCOPE_PREFIX = {
    cloud: 'est',
    identityLane: 'est',
    licenseTier: 'est',
    licenseSku: 'est',
    infraPosture: 'est',
    availabilityClass: 'est',
    isolationClass: 'est',
    legacyAuthRequired: 'est',
    desktopOfficeDeployed: 'est',
    hasWindowsClientAddOn: 'est',
    isolationEdges: 'est',
    sentinelEnabled: 'sub',
    sentinelDataLakeAttached: 'sub',
    sentinelGrantMisuseDetected: 'sub',
    mediaTier: 'sub',
    cloudOnlyServiceEnabled: 'sub',
    sharesBoundaryWithStandard: 'sub',
    endpointPosture: 'sub',
    poolType: 'hp',
    hostPlacement: 'hp',
    maxSessionLimit: 'hp',
    gpuVendor: 'hp',
    estimatedHosts: 'hp',
    hostCount: 'hp',
    hostAgent: 'hp',
    appMultiSessionCompat: 'hp',
    connectivity: 'hp'
  };

  const VALID_USE_CASE_PRIORS = {
    'task-worker': { poolType: 'pooled', gpuVendor: 'none' },
    'knowledge-worker': { poolType: 'pooled', gpuVendor: 'none' },
    developer: { poolType: 'personal', gpuVendor: 'none' },
    'graphics-power': { gpuVendor: 'nvidia' },
    'contact-center': { poolType: 'pooled', gpuVendor: 'none' },
    'external-contractor': { poolType: 'pooled', gpuVendor: 'none' },
    'external-customer': { poolType: 'pooled', gpuVendor: 'none' },
    'legacy-app': { poolType: 'personal', appMultiSessionCompat: 'incompatible' },
    'regulated-data': { isolationClass: 'regulated-itar-cui' }
  };

  const VALID_USE_CASE_IDS = [
    'task-worker',
    'knowledge-worker',
    'developer',
    'graphics-power',
    'contact-center',
    'external-contractor',
    'external-customer',
    'legacy-app',
    'app-near-data',
    'regulated-data',
    'temporary-workforce'
  ];

  const VALID_WAIVER_ROLES = new Set(['security-architect', 'cloud-platform-lead', 'compliance-officer', 'risk-owner']);
  const VALID_WAIVER_EXPIRY_DAYS = new Set([30, 90, 180, 365]);
  const ISO_DATE_RE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/;
  const UTC_TS_RE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?Z$/;
  const SHA256_PREFIXED_RE = /^sha256:[0-9a-f]{64}$/;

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

  const RESERVED_JSON_KEYS = new Set([
    '__proto__',
    'constructor',
    'prototype',
    'psobject',
    'psbase',
    'psadapted',
    'psextended',
    'pstypenames'
  ]);

  const SHA256_K = new Uint32Array([
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
  ]);

  class PackIntegrityError extends Error {
    constructor(message) {
      super(message);
      this.name = 'PackIntegrityError';
    }
  }

  class CatalogIntegrityError extends Error {
    constructor(message) {
      super(message);
      this.name = 'CatalogIntegrityError';
    }
  }

  class StaleCatalogError extends Error {
    constructor(message) {
      super(message);
      this.name = 'StaleCatalogError';
    }
  }

  class BoundedJsonError extends Error {
    constructor(message) {
      super(message);
      this.name = 'BoundedJsonError';
    }
  }

  // ---------------------------------------------------------------------------
  // 1. True RFC 8785 (JCS) + Unicode NFC Serializer & WebCrypto SHA-256
  // ---------------------------------------------------------------------------

  function assertNoLoneSurrogates(s) {
    for (let i = 0; i < s.length; i++) {
      const code = s.charCodeAt(i);
      if (code >= 0xd800 && code <= 0xdbff) {
        const next = i + 1 < s.length ? s.charCodeAt(i + 1) : 0;
        if (next >= 0xdc00 && next <= 0xdfff) {
          i += 1;
        } else {
          throw new RangeError(`lone UTF-16 high surrogate U+${code.toString(16).toUpperCase()} invalid in RFC 8785 JCS`);
        }
      } else if (code >= 0xdc00 && code <= 0xdfff) {
        throw new RangeError(`lone UTF-16 low surrogate U+${code.toString(16).toUpperCase()} invalid in RFC 8785 JCS`);
      }
    }
  }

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
      else if (code >= 0xd800 && code <= 0xdbff) {
        const next = i + 1 < s.length ? s.charCodeAt(i + 1) : 0;
        if (next >= 0xdc00 && next <= 0xdfff) {
          out += s[i] + s[i + 1];
          i += 1;
        } else {
          throw new RangeError(`lone UTF-16 high surrogate U+${code.toString(16).toUpperCase()} invalid in RFC 8785 JCS`);
        }
      } else if (code >= 0xdc00 && code <= 0xdfff) {
        throw new RangeError(`lone UTF-16 low surrogate U+${code.toString(16).toUpperCase()} invalid in RFC 8785 JCS`);
      } else out += s[i];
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

  function jcsDumps(obj, opts) {
    const useNfc = !(opts && opts.nfc === false);
    if (obj === null) return 'null';
    if (typeof obj === 'boolean') return obj ? 'true' : 'false';
    if (typeof obj === 'number') return jcsFormatNumber(obj);
    if (typeof obj === 'bigint') {
      throw new RangeError('bigint exceeds RFC 8785 safe integer contract; encode as string');
    }
    if (typeof obj === 'string') {
      assertNoLoneSurrogates(obj);
      return jcsEscapeString(useNfc ? obj.normalize('NFC') : obj);
    }
    if (Array.isArray(obj)) {
      return '[' + obj.map((item) => jcsDumps(item, opts)).join(',') + ']';
    }
    if (typeof obj === 'object') {
      const rawKeys = Object.keys(obj);
      if (!useNfc) {
        const keys = rawKeys.sort(utf16Compare);
        const parts = keys.map((k) => `${jcsEscapeString(k)}:${jcsDumps(obj[k], opts)}`);
        return '{' + parts.join(',') + '}';
      }
      const nfcMap = new Map();
      for (let i = 0; i < rawKeys.length; i++) {
        const rk = rawKeys[i];
        if (obj[rk] === undefined) continue;
        assertNoLoneSurrogates(rk);
        const nfcKey = rk.normalize('NFC');
        if (nfcMap.has(nfcKey)) {
          throw new BoundedJsonError(`Duplicate object key after Unicode NFC normalization: "${rk}"`);
        }
        nfcMap.set(nfcKey, obj[rk]);
      }
      const keys = Array.from(nfcMap.keys()).sort(utf16Compare);
      const parts = keys.map((k) => `${jcsEscapeString(k)}:${jcsDumps(nfcMap.get(k), opts)}`);
      return '{' + parts.join(',') + '}';
    }
    throw new TypeError(`unsupported type for JCS serialization: ${typeof obj}`);
  }

  function sha256BytesHexSync(input) {
    const u8 = input instanceof Uint8Array
      ? input
      : input instanceof ArrayBuffer
        ? new Uint8Array(input)
        : new TextEncoder().encode(String(input));
    const bitLen = u8.length * 8;
    const padLen = ((u8.length + 9 + 63) >> 6) << 6;
    const padded = new Uint8Array(padLen);
    padded.set(u8);
    padded[u8.length] = 0x80;
    const dv = new DataView(padded.buffer);
    dv.setUint32(padLen - 8, Math.floor(bitLen / 0x100000000), false);
    dv.setUint32(padLen - 4, bitLen >>> 0, false);

    let h0 = 0x6a09e667;
    let h1 = 0xbb67ae85;
    let h2 = 0x3c6ef372;
    let h3 = 0xa54ff53a;
    let h4 = 0x510e527f;
    let h5 = 0x9b05688c;
    let h6 = 0x1f83d9ab;
    let h7 = 0x5be0cd19;

    const w = new Uint32Array(64);
    const rotr = (x, n) => (x >>> n) | (x << (32 - n));

    for (let off = 0; off < padLen; off += 64) {
      for (let i = 0; i < 16; i++) {
        w[i] = dv.getUint32(off + i * 4, false);
      }
      for (let i = 16; i < 64; i++) {
        const s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        const s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) >>> 0;
      }
      let a = h0;
      let b = h1;
      let c = h2;
      let d = h3;
      let e = h4;
      let f = h5;
      let g = h6;
      let h = h7;
      for (let i = 0; i < 64; i++) {
        const S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        const ch = (e & f) ^ (~e & g);
        const temp1 = (h + S1 + ch + SHA256_K[i] + w[i]) >>> 0;
        const S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        const maj = (a & b) ^ (a & c) ^ (b & c);
        const temp2 = (S0 + maj) >>> 0;
        h = g;
        g = f;
        f = e;
        e = (d + temp1) >>> 0;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) >>> 0;
      }
      h0 = (h0 + a) >>> 0;
      h1 = (h1 + b) >>> 0;
      h2 = (h2 + c) >>> 0;
      h3 = (h3 + d) >>> 0;
      h4 = (h4 + e) >>> 0;
      h5 = (h5 + f) >>> 0;
      h6 = (h6 + g) >>> 0;
      h7 = (h7 + h) >>> 0;
    }

    const words = [h0, h1, h2, h3, h4, h5, h6, h7];
    let hex = '';
    for (let i = 0; i < words.length; i++) {
      hex += words[i].toString(16).padStart(8, '0');
    }
    return hex;
  }

  async function sha256BytesHex(input) {
    const bytes = input instanceof Uint8Array
      ? input
      : input instanceof ArrayBuffer
        ? new Uint8Array(input)
        : new TextEncoder().encode(String(input));
    if (typeof globalThis !== 'undefined' && globalThis.crypto && globalThis.crypto.subtle && typeof globalThis.crypto.subtle.digest === 'function') {
      const digest = await globalThis.crypto.subtle.digest('SHA-256', bytes);
      return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
    }
    return sha256BytesHexSync(bytes);
  }

  async function sha256JcsHex(obj) {
    const hex = await sha256BytesHex(new TextEncoder().encode(jcsDumps(obj)));
    return `sha256:${hex}`;
  }

  async function computeDesignFingerprint(resolvedScopeVectors, activeWaivers) {
    const vecSorted = [...(resolvedScopeVectors || [])].sort((a, b) => utf16Compare(jcsDumps(a), jcsDumps(b)));
    const waivSorted = [...(activeWaivers || [])].sort((a, b) => utf16Compare(jcsDumps(a), jcsDumps(b)));
    return sha256JcsHex({ activeWaivers: waivSorted, resolvedScopeVectors: vecSorted });
  }

  async function computeTrackFingerprint(resolvedScopeVectors, activeWaivers) {
    return computeDesignFingerprint(resolvedScopeVectors, activeWaivers);
  }

  function isWaiverActive(waiver, evaluationDate) {
    if (!waiver || typeof waiver !== 'object') return false;
    const approvedOn = waiver.approvedOn;
    const approverRole = waiver.approverRole;
    const expiryDays = waiver.expiryDays;
    const evidenceHash = waiver.evidenceHash;
    if (typeof approvedOn !== 'string' || !ISO_DATE_RE.test(approvedOn)) return false;
    if (typeof approverRole !== 'string' || !VALID_WAIVER_ROLES.has(approverRole)) return false;
    if (typeof expiryDays !== 'number' || !Number.isInteger(expiryDays) || !VALID_WAIVER_EXPIRY_DAYS.has(expiryDays)) return false;
    if (typeof evidenceHash !== 'string' || !SHA256_PREFIXED_RE.test(evidenceHash)) return false;
    if (typeof evaluationDate !== 'string' || !ISO_DATE_RE.test(evaluationDate)) return false;
    const appMs = Date.parse(`${approvedOn}T00:00:00Z`);
    const evalMs = Date.parse(`${evaluationDate}T00:00:00Z`);
    if (Number.isNaN(appMs) || Number.isNaN(evalMs)) return false;
    const checkAppIso = new Date(appMs).toISOString().slice(0, 10);
    const checkEvalIso = new Date(evalMs).toISOString().slice(0, 10);
    if (checkAppIso !== approvedOn || checkEvalIso !== evaluationDate) return false;
    if (appMs > evalMs) return false;
    const expMs = appMs + (expiryDays * 86400000);
    if (!Number.isFinite(expMs) || expMs > 253402214400000) return false;
    return expMs >= evalMs;
  }

  function filterActiveWaivers(waivers, evaluationDate) {
    return (waivers || []).filter((w) => isWaiverActive(w, evaluationDate)).map((w) => ({ ...w }));
  }

  function scanBoundedJsonKeysAndDepth(text, maxDepth) {
    const stack = [];
    const n = text.length;
    let i = 0;

    const skipWs = () => {
      while (i < n && (text[i] === ' ' || text[i] === '\t' || text[i] === '\r' || text[i] === '\n')) i++;
    };

    const readStringToken = () => {
      const start = i;
      i++;
      while (i < n) {
        const ch = text[i];
        if (ch === '\\') {
          i += 2;
          continue;
        }
        if (ch === '"') {
          i++;
          return JSON.parse(text.slice(start, i));
        }
        i++;
      }
      return null;
    };

    const markValueDone = () => {
      if (stack.length > 0 && stack[stack.length - 1].type === 'object') {
        stack[stack.length - 1].expect = 'commaOrEnd';
      }
    };

    while (i < n) {
      skipWs();
      if (i >= n) break;
      const ch = text[i];
      const top = stack.length > 0 ? stack[stack.length - 1] : null;

      if (top && top.type === 'object' && top.expect === 'key') {
        if (ch === '}') {
          stack.pop();
          i++;
          markValueDone();
          continue;
        }
        if (ch === '"') {
          const key = readStringToken();
          if (key === null) return;
          const nfc = key.normalize('NFC');
          const lower = nfc.toLowerCase();
          if (RESERVED_JSON_KEYS.has(lower) || lower.startsWith('ps')) {
            throw new BoundedJsonError(`Rejected disallowed JSON key "${key}"`);
          }
          if (top.seenNfc.has(nfc)) {
            throw new BoundedJsonError(`Rejected duplicate JSON key after Unicode NFC normalization: "${key}"`);
          }
          if (top.seenExact.has(key)) {
            throw new BoundedJsonError(`Rejected duplicate JSON key "${key}"`);
          }
          top.seenNfc.add(nfc);
          top.seenExact.add(key);
          top.expect = 'colon';
          continue;
        }
        return;
      }

      if (top && top.type === 'object' && top.expect === 'colon') {
        if (ch === ':') {
          top.expect = 'value';
          i++;
          continue;
        }
        return;
      }

      if (ch === '{') {
        if (stack.length + 1 > maxDepth) {
          throw new BoundedJsonError(`JSON nesting depth exceeds maximum (${maxDepth})`);
        }
        stack.push({ type: 'object', seenExact: new Set(), seenNfc: new Set(), expect: 'key' });
        i++;
      } else if (ch === '[') {
        if (stack.length + 1 > maxDepth) {
          throw new BoundedJsonError(`JSON nesting depth exceeds maximum (${maxDepth})`);
        }
        stack.push({ type: 'array' });
        i++;
      } else if (ch === '}' || ch === ']') {
        stack.pop();
        i++;
        markValueDone();
      } else if (ch === ',') {
        if (top && top.type === 'object') top.expect = 'key';
        i++;
      } else if (ch === '"') {
        if (readStringToken() === null) return;
        markValueDone();
      } else {
        while (i < n && !' \t\r\n,}]'.includes(text[i])) i++;
        markValueDone();
      }
    }
  }

  function parseBoundedJson(rawBytesOrStr, opts) {
    const o = opts || {};
    const maxBytes = typeof o.maxBytes === 'number' ? o.maxBytes : 524288;
    const maxDepth = typeof o.maxDepth === 'number' ? o.maxDepth : 12;
    let text;
    if (rawBytesOrStr instanceof Uint8Array || rawBytesOrStr instanceof ArrayBuffer) {
      const u8 = rawBytesOrStr instanceof Uint8Array ? rawBytesOrStr : new Uint8Array(rawBytesOrStr);
      if (u8.length > maxBytes) throw new BoundedJsonError(`JSON payload size ${u8.length} exceeds maxBytes=${maxBytes}`);
      if (u8.length >= 3 && u8[0] === 0xef && u8[1] === 0xbb && u8[2] === 0xbf) {
        throw new BoundedJsonError('UTF-8 BOM rejected in JSON payload');
      }
      text = new TextDecoder('utf-8', { fatal: true }).decode(u8);
    } else {
      text = String(rawBytesOrStr || '');
      const len = new TextEncoder().encode(text).length;
      if (len > maxBytes) throw new BoundedJsonError(`JSON payload size ${len} exceeds maxBytes=${maxBytes}`);
      if (text.charCodeAt(0) === 0xfeff) throw new BoundedJsonError('UTF-8 BOM rejected in JSON payload');
    }
    scanBoundedJsonKeysAndDepth(text, maxDepth);
    let parsed;
    try {
      parsed = JSON.parse(text);
    } catch (err) {
      throw new BoundedJsonError(`Malformed JSON payload: ${err.message}`);
    }
    const validateTree = (val, d) => {
      if (d > maxDepth) throw new BoundedJsonError(`JSON nesting depth exceeds maximum (${maxDepth})`);
      if (typeof val === 'number') {
        if (!Number.isFinite(val) || Math.abs(val) > MAX_SAFE_INT) {
          throw new BoundedJsonError(`Unsafe or non-finite JSON number: ${String(val)}`);
        }
        return;
      }
      if (!val || typeof val !== 'object') return;
      if (Array.isArray(val)) {
        for (let i = 0; i < val.length; i++) validateTree(val[i], d + 1);
      } else {
        for (const k of Object.keys(val)) {
          const lower = k.normalize('NFC').toLowerCase();
          if (RESERVED_JSON_KEYS.has(lower) || /^PS/.test(k)) {
            throw new BoundedJsonError(`Rejected disallowed JSON key "${k}"`);
          }
          validateTree(val[k], d + 1);
        }
      }
    };
    validateTree(parsed, 1);
    return parsed;
  }

  function toUtf8RawBytes(rawInput, ErrorCtor) {
    if (rawInput instanceof Uint8Array) return rawInput;
    if (rawInput instanceof ArrayBuffer) return new Uint8Array(rawInput);
    if (typeof rawInput === 'string') return new TextEncoder().encode(rawInput);
    throw new ErrorCtor('payload input must be Uint8Array, ArrayBuffer, or string');
  }

  async function verifyAndParsePack(rawBytes, expectedSha256Hex, opts) {
    const o = opts || {};
    const expected = String(expectedSha256Hex || '').trim().toLowerCase().replace(/^sha256:/, '');
    if (!SHA256_HEX_RE.test(expected)) {
      throw new PackIntegrityError('invalid pinned SHA-256 digest format');
    }
    const bytes = toUtf8RawBytes(rawBytes, PackIntegrityError);
    if (bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) {
      throw new PackIntegrityError('UTF-8 BOM rejected before SHA-256 verification');
    }
    if (o.strictLf !== false && bytes.includes(0x0d)) {
      throw new PackIntegrityError('pack payload contains CR bytes; LF-only UTF-8 required');
    }
    if (typeof o.expectedBytes === 'number' && bytes.length !== o.expectedBytes) {
      throw new PackIntegrityError(`interrogation-pack.json byte length mismatch (got ${bytes.length}, expected ${o.expectedBytes})`);
    }
    const actual = await sha256BytesHex(bytes);
    if (actual !== expected) {
      throw new PackIntegrityError(`interrogation-pack.json SHA-256 mismatch (got ${actual}, expected ${expected})`);
    }
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    return JSON.parse(text);
  }

  async function verifyAndParseCatalog(rawBytes, expectedSha256Hex, opts) {
    const o = opts || {};
    const expected = String(expectedSha256Hex || '').trim().toLowerCase().replace(/^sha256:/, '');
    if (!SHA256_HEX_RE.test(expected)) {
      throw new CatalogIntegrityError('invalid pinned catalog SHA-256 digest format');
    }
    const bytes = toUtf8RawBytes(rawBytes, CatalogIntegrityError);
    if (bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf) {
      throw new CatalogIntegrityError('UTF-8 BOM rejected before catalog SHA-256 verification');
    }
    if (o.strictLf !== false && bytes.includes(0x0d)) {
      throw new CatalogIntegrityError('catalog payload contains CR bytes; LF-only UTF-8 required');
    }
    if (typeof o.expectedBytes === 'number' && bytes.length !== o.expectedBytes) {
      throw new CatalogIntegrityError(`pricing-catalog byte length mismatch (got ${bytes.length}, expected ${o.expectedBytes})`);
    }
    const actual = await sha256BytesHex(bytes);
    if (actual !== expected) {
      throw new CatalogIntegrityError(`pricing-catalog SHA-256 mismatch (got ${actual}, expected ${expected})`);
    }
    const parsed = parseBoundedJson(bytes, { maxBytes: o.maxBytes || 8 * 1024 * 1024, maxDepth: o.maxDepth || 16 });
    if (!parsed || typeof parsed !== 'object' || parsed.schema !== 'avd-pricing-catalog/v1') {
      throw new CatalogIntegrityError('invalid catalog schema (expected avd-pricing-catalog/v1)');
    }
    const pricedAt = parsed.pricedAtUtc;
    if (typeof pricedAt !== 'string' || !UTC_TS_RE.test(pricedAt)) {
      throw new CatalogIntegrityError(`invalid pricedAtUtc timestamp: ${String(pricedAt)}`);
    }
    if (o.expectedPricedAtUtc && pricedAt !== o.expectedPricedAtUtc) {
      throw new CatalogIntegrityError(`catalog pricedAtUtc mismatch (got ${pricedAt}, expected ${o.expectedPricedAtUtc})`);
    }
    const pricedMs = Date.parse(pricedAt);
    if (Number.isNaN(pricedMs)) {
      throw new CatalogIntegrityError(`unparseable pricedAtUtc: ${pricedAt}`);
    }
    let nowMs;
    if (o.nowUtc === undefined || o.nowUtc === null) {
      nowMs = Date.now();
    } else if (o.nowUtc instanceof Date) {
      nowMs = o.nowUtc.getTime();
    } else if (typeof o.nowUtc === 'string') {
      nowMs = Date.parse(o.nowUtc);
    } else {
      throw new CatalogIntegrityError('invalid nowUtc timestamp');
    }
    if (!Number.isFinite(nowMs)) {
      throw new CatalogIntegrityError(`invalid nowUtc timestamp: ${String(o.nowUtc)}`);
    }
    const ageDays = (nowMs - pricedMs) / 86400000;
    if (ageDays < 0) {
      throw new StaleCatalogError(`catalog timestamp is in the future (clock skew: ageDays=${ageDays.toFixed(4)})`);
    }
    const warnDays = typeof o.snapshotWarnDays === 'number'
      ? o.snapshotWarnDays
      : (typeof parsed.snapshotWarnDays === 'number' ? parsed.snapshotWarnDays : 30);
    if (typeof warnDays === 'boolean' || !Number.isInteger(warnDays) || warnDays < 0) {
      throw new CatalogIntegrityError('snapshotWarnDays must be a non-negative integer');
    }
    const stale = ageDays > warnDays;
    if (stale && o.strictStale === true) {
      throw new StaleCatalogError(`catalog snapshot is stale: ageDays=${ageDays.toFixed(2)} > snapshotWarnDays=${warnDays}`);
    }
    parsed._catalogSha256 = `sha256:${actual}`;
    parsed._stalePriceSnapshot = stale;
    parsed._ageDays = ageDays;
    parsed._pricingStatus = stale ? 'unknown' : 'priced';
    return parsed;
  }

  function isAllowedDocUrl(url) {
    const s = String(url || '').trim();
    if (!s) return false;
    if (s.startsWith('./') || s.startsWith('../')) return true;
    return ALLOWED_DOC_URLS.some((prefix) => s.startsWith(prefix));
  }

  // ---------------------------------------------------------------------------
  // 2. External Bootstrap Preflight Assertion (Browser: LLM always disabled)
  // ---------------------------------------------------------------------------

  function evaluatePreflight({ cloud = '', isolationClass = '', offline = true } = {}) {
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

  function resolveSlot(assignments, fieldName) {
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

  function evalExprK3(expr, assignments) {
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

  function finalizeCited(cited) {
    const out = {};
    for (const [k, s] of Object.entries(cited)) out[k] = [...s].sort(utf16Compare);
    return out;
  }

  function pruneDomainsGac(domains, constraints, maxCartesian = 256) {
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

  function createSatBudget(perCallMs = 2000, totalBudgetMs = 15000) {
    return { perCallMs, totalBudgetMs, totalElapsedMs: 0 };
  }

  function nowMs() {
    return (typeof performance !== 'undefined' && typeof performance.now === 'function')
      ? performance.now()
      : Date.now();
  }

  function existsCompletion(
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

  function quickXplain(baseDomains, bgConstraints, pinnedBg, cUser, retired = [], budget = null) {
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

  function fastDiag(baseDomains, bgConstraints, pinnedBg, cOrdered, retired = [], budget = null) {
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

  function proposeReplacementRepairs(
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

  function inheritRetiredOnSplit(parentRetired, baseCohortId, excCohortId) {
    const baseOut = parentRetired.map((item) => ({ ...item, cohortId: baseCohortId }));
    const excOut = parentRetired
      .filter((item) => item.scope === 'est' || item.scope === 'sub')
      .map((item) => ({ ...item, cohortId: excCohortId }));
    return { baseRetired: baseOut, excRetired: excOut };
  }

  // ---------------------------------------------------------------------------
  // 5. Global-Aggregate Rules, Wave-00 Formula & Three-Valued Cost Guard
  // ---------------------------------------------------------------------------

  function wave00Size(totalUsers) {
    if (totalUsers <= 0) return 0;
    return Math.min(totalUsers, Math.min(250, Math.max(5, Math.ceil(0.03 * totalUsers))));
  }

  function sampleBandOrSuppress(exactUsers) {
    if (typeof exactUsers !== 'number' || !Number.isFinite(exactUsers)) return null;
    if (exactUsers < 10) return null;
    if (exactUsers <= 25) return '10-25';
    if (exactUsers <= 100) return '26-100';
    return '100+';
  }

  function evaluateAggregateRule(rule, cohorts) {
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

  function evaluateCostGuard(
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
    if (Number.isNaN(retrievedMs) || Number.isNaN(asOfMs) || ((asOfMs - retrievedMs) / 86400000) > maxAgeDays || ((asOfMs - retrievedMs) < 0)) {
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

  function lintExportRedaction(doc) {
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

  function validateLlmProposals(proposals, scrubbedInput, mutableDomains, observedC11Vars) {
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

  function selectNextQuestion(questions, assignments, domains, localConstraints, orderingMode = 'active-info-gain') {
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

  function preloadC11Facts(snapshot) {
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
        if (typeof la.sentinelEnabled === 'boolean' || typeof la.sentinelDataLakeAttached === 'boolean') {
          sSlots['sub.sentinelGrantMisuseDetected'] = makeObservedSlot(misuse);
        }
      }
      const storage = Array.isArray(sub.storageAccounts) ? sub.storageAccounts : [];
      for (const sa of storage) {
        if (sa && sa.sku) {
          const sku = String(sa.sku).toLowerCase();
          if (sku.includes('hdd') || sku.includes('standard')) {
            sSlots['sub.mediaTier'] = makeObservedSlot('hdd');
            break;
          }
          if (sku.includes('premium') || sku.includes('ssd')) {
            sSlots['sub.mediaTier'] = makeObservedSlot('ssd');
            break;
          }
        }
      }
      subscriptions[sub.id] = sSlots;

      for (const hp of (Array.isArray(sub.hostPools) ? sub.hostPools : [])) {
        if (!hp || !hp.id) continue;
        const hSlots = {};
        if (hp.type) {
          const t = String(hp.type).toLowerCase();
          if (t === 'pooled' || t === 'personal') hSlots['hp.poolType'] = makeObservedSlot(t);
        }
        if (hp.hostPlacement) {
          const pl = String(hp.hostPlacement).toLowerCase();
          if (pl === 'azure' || pl === 'azure-local') hSlots['hp.hostPlacement'] = makeObservedSlot(pl);
        }
        if (typeof hp.maxSessionLimit === 'number') hSlots['hp.maxSessionLimit'] = makeObservedSlot(hp.maxSessionLimit);
        const sh = hp.sessionHosts;
        if (sh && typeof sh === 'object') {
          if (typeof sh.gpuHosts === 'number' && sh.gpuHosts === 0) hSlots['hp.gpuVendor'] = makeObservedSlot('none');
          if (typeof sh.total === 'number') hSlots['hp.hostCount'] = makeObservedSlot(sh.total);
        }
        hostPools[hp.id] = hSlots;
      }
    }

    return { schema: 'avd-interrogation-preload/v1', estate: estateId, estateSlots, subscriptions, hostPools };
  }

  function makeDeclaredSlot(value, provenance, citedRules = [], source = null, confirmed = null) {
    if (provenance === PROV_OBSERVED || source === SOURCE_OBSERVED) {
      throw new Error('observed-c11 provenance/source cannot be set via declared slot');
    }
    if (source === SOURCE_GAC && provenance !== PROV_GAC) {
      throw new Error('gac-deduced source requires gac-deduced provenance');
    }
    if (source !== null && source !== undefined && !VALID_DECISION_SOURCES.has(source)) {
      throw new Error(`invalid decision source '${String(source)}'`);
    }
    let effSource;
    let effConfirmed;
    if (META_PROVENANCES.has(provenance)) {
      effSource = source || null;
      effConfirmed = false;
    } else if (provenance === PROV_PRIOR) {
      effSource = source || SOURCE_PRIOR;
      effConfirmed = confirmed !== null && confirmed !== undefined ? Boolean(confirmed) : false;
    } else if (provenance === PROV_GAC) {
      effSource = SOURCE_GAC;
      effConfirmed = true;
    } else if (provenance === PROV_LLM) {
      effSource = source || SOURCE_LLM;
      effConfirmed = confirmed !== null && confirmed !== undefined ? Boolean(confirmed) : false;
    } else {
      effSource = source || SOURCE_HUMAN;
      effConfirmed = confirmed === null || confirmed === undefined ? true : Boolean(confirmed);
    }
    return {
      observed: null,
      declared: {
        value,
        provenance,
        source: effSource,
        confirmed: effConfirmed,
        citedRules: [...(citedRules || [])]
      }
    };
  }

  function buildDomainsFromPack(pack) {
    const domains = {};
    function addVal(vn, val) {
      if (val === undefined || val === null) return;
      if (!Object.prototype.hasOwnProperty.call(domains, vn)) domains[vn] = [];
      const vk = valueKey(val);
      if (!domains[vn].some((x) => valueKey(x) === vk)) domains[vn].push(val);
    }
    for (const q of (pack && pack.questions) || []) {
      for (const opt of q.options || []) {
        for (const [vn, val] of Object.entries(opt.sets || {})) addVal(String(vn), val);
      }
    }
    for (const r of (pack && pack.localRules) || []) {
      for (const clause of r.when || []) {
        const vn = String(clause.field);
        if (clause.op === 'in' && Array.isArray(clause.value)) {
          for (const item of clause.value) addVal(vn, item);
        } else {
          addVal(vn, clause.value);
        }
      }
      for (const fixKey of ['positiveFixture', 'negativeFixture']) {
        for (const [vn, val] of Object.entries(r[fixKey] || {})) addVal(String(vn), val);
      }
    }
    return domains;
  }

  function compilePackLocalConstraints(pack, includeSoft = false) {
    const allowedClasses = includeSoft
      ? new Set(['infeasible', 'ineligible', 'tension'])
      : new Set(['infeasible', 'ineligible']);
    const out = [];
    for (const r of (pack && pack.localRules) || []) {
      if (!allowedClasses.has(r.class)) continue;
      const varsUsed = [...new Set((r.when || []).map((c) => String(c.field)))];
      const whenExpr = Array.isArray(r.when) ? { all: r.when } : r.when;
      out.push({
        ruleId: String(r.id),
        varsUsed,
        check: (assign) => {
          const wrapped = {};
          for (const [k, v] of Object.entries(assign)) wrapped[k] = makeDeclaredSlot(v, PROV_CONFIRMED);
          return evalExprK3(whenExpr, wrapped) === K_FALSE;
        }
      });
    }
    return out;
  }

  function applyPersonaPriors(personaIds, assignments, domains) {
    for (const pid of personaIds || []) {
      const priors = VALID_USE_CASE_PRIORS[pid] || {};
      for (const [vn, val] of Object.entries(priors)) {
        if (!Object.prototype.hasOwnProperty.call(domains, vn)) continue;
        const existing = assignments[vn];
        if (existing && (existing.observed || (existing.declared && existing.declared.provenance === PROV_CONFIRMED))) continue;
        assignments[vn] = makeDeclaredSlot(val, PROV_PRIOR);
      }
    }
  }

  function flattenPreloadToAssignments(preload, domains, cohortId, stampId) {
    const assignments = {};
    const pinnedBg = {};
    if (!preload) return { assignments, pinnedBg };
    function apply(slotMap) {
      if (!slotMap || typeof slotMap !== 'object') return;
      for (const [fullKey, slot] of Object.entries(slotMap)) {
        const obs = slot && slot.observed;
        if (!obs || obs.value === undefined || obs.value === null) continue;
        const parts = String(fullKey).split('.');
        const leaf = parts[parts.length - 1];
        if (!Object.prototype.hasOwnProperty.call(domains, leaf)) continue;
        if (!domains[leaf].some((d) => valueKey(d) === valueKey(obs.value))) continue;
        assignments[leaf] = makeObservedSlot(obs.value);
        pinnedBg[leaf] = obs.value;
      }
    }
    apply(preload.estateSlots);
    const subs = preload.subscriptions || {};
    if (Object.prototype.hasOwnProperty.call(subs, stampId)) apply(subs[stampId]);
    else if (Object.keys(subs).length === 1) apply(Object.values(subs)[0]);
    const hps = preload.hostPools || {};
    if (Object.prototype.hasOwnProperty.call(hps, cohortId)) apply(hps[cohortId]);
    else if (Object.keys(hps).length === 1) apply(Object.values(hps)[0]);
    return { assignments, pinnedBg };
  }

  function setDeclaredSlot(assignments, vn, value, epistemicMeta, citedRules = [], source = null, confirmed = null) {
    if (epistemicMeta === PROV_OBSERVED || source === SOURCE_OBSERVED) {
      throw new Error('observed-c11 provenance/source cannot be set via setDeclaredSlot');
    }
    if (source === SOURCE_GAC && epistemicMeta !== PROV_GAC) {
      throw new Error('gac-deduced source requires gac-deduced provenance');
    }
    const existing = assignments[vn];
    if (existing && existing.observed) return;
    assignments[vn] = makeDeclaredSlot(value, epistemicMeta, citedRules, source, confirmed);
  }

  function resolveSlotProvenance(assignments, fieldName) {
    const slot = assignments && Object.prototype.hasOwnProperty.call(assignments, fieldName)
      ? assignments[fieldName]
      : null;
    if (!slot) return { value: null, tag: 'absent', source: null, confirmed: false };
    const obs = slot.observed;
    if (obs && typeof obs === 'object' && obs.value !== undefined && obs.value !== null) {
      return { value: obs.value, tag: PROV_OBSERVED, source: SOURCE_OBSERVED, confirmed: true };
    }
    const decl = slot.declared;
    if (decl && typeof decl === 'object') {
      const prov = String(decl.provenance || 'absent');
      if (META_PROVENANCES.has(prov)) return { value: null, tag: prov, source: null, confirmed: false };
      let effSource;
      let effConfirmed;
      if (prov === PROV_PRIOR) {
        effSource = String(decl.source || SOURCE_PRIOR);
        effConfirmed = decl.confirmed !== undefined && decl.confirmed !== null ? Boolean(decl.confirmed) : false;
      } else if (prov === PROV_GAC) {
        effSource = String(decl.source || SOURCE_GAC);
        effConfirmed = true;
      } else if (prov === PROV_LLM) {
        effSource = String(decl.source || SOURCE_LLM);
        effConfirmed = decl.confirmed !== undefined && decl.confirmed !== null ? Boolean(decl.confirmed) : false;
      } else {
        effSource = String(decl.source || SOURCE_HUMAN);
        effConfirmed = decl.confirmed === undefined || decl.confirmed === null ? true : Boolean(decl.confirmed);
      }
      if (decl.value !== undefined && decl.value !== null) {
        return { value: decl.value, tag: prov, source: effSource, confirmed: effConfirmed };
      }
    }
    return { value: null, tag: 'absent', source: null, confirmed: false };
  }

  function scopePrefixForVar(varName, varScope) {
    if (Object.prototype.hasOwnProperty.call(VAR_SCOPE_PREFIX, varName)) return VAR_SCOPE_PREFIX[varName];
    if (varScope && ['est', 'sub', 'hp'].includes(varScope[varName])) return varScope[varName];
    return 'hp';
  }

  function formatConflictVal(val) {
    if (val === true) return 'True';
    if (val === false) return 'False';
    return String(val);
  }

  function orderedUserAssertions(assignments) {
    const priors = [];
    const confirmed = [];
    for (const vn of Object.keys(assignments).sort(utf16Compare)) {
      const { value, tag } = resolveSlot(assignments, vn);
      if (value === null || value === undefined) continue;
      if (tag === PROV_PRIOR) priors.push([vn, value]);
      else if (tag === PROV_CONFIRMED) confirmed.push([vn, value]);
    }
    return priors.concat(confirmed);
  }

  function assignmentsToScopeVectors(cohortId, assignments, varScope = null, bundleVersion = 'v2') {
    const decisions = [];
    for (const vn of Object.keys(assignments).sort(utf16Compare)) {
      const { value, tag, source, confirmed } = resolveSlotProvenance(assignments, vn);
      if (tag === 'absent') continue;
      if (bundleVersion === 'v2' && META_PROVENANCES.has(tag)) continue;
      if (source === SOURCE_LLM && !confirmed) {
        throw new Error(`unconfirmed llm-proposed value for '${vn}' cannot be exported`);
      }
      const decl = assignments[vn] && assignments[vn].declared;
      const cited = decl && Array.isArray(decl.citedRules) ? [...decl.citedRules] : [];
      const prefix = scopePrefixForVar(vn, varScope);
      if (bundleVersion === 'v1') {
        decisions.push({ cohortId, field: `${prefix}.${vn}`, value, provenance: tag, citedRules: cited });
      } else {
        decisions.push({ cohortId, field: `${prefix}.${vn}`, value, source, confirmed, citedRules: cited });
      }
    }
    return decisions;
  }

  function cohortLoadBearingVars(pack) {
    const lb = new Set();
    for (const q of (pack && pack.questions) || []) {
      if (q.loadBearing) for (const v of q.binds || []) lb.add(String(v));
    }
    for (const r of (pack && pack.localRules) || []) {
      if (r.class === 'infeasible' || r.class === 'ineligible') {
        for (const c of r.when || []) lb.add(String(c.field));
      }
    }
    return lb;
  }

  function runDeterministicSolveStep({
    pack,
    baseDomains,
    hardConstraints,
    pinnedBg = {},
    cohortId = 'hp-00000001',
    assignments,
    retired = [],
    askedQuestions = new Set(),
    budget = null,
    orderingMode = 'active-info-gain',
    maxRepairIterations = 25,
    repairCount = 0,
    autoRepair = false
  }) {
    const localRules = (pack && pack.localRules) || [];
    const questions = (pack && pack.questions) || [];
    const resolvedConflicts = [];
    let pendingConflict = null;
    let repairsUsed = repairCount;

    while (true) {
      const cOrdered = orderedUserAssertions(assignments);
      const assignMap = {};
      for (const [k, v] of cOrdered) assignMap[k] = v;
      const st = existsCompletion(baseDomains, hardConstraints, pinnedBg, assignMap, retired, budget);
      if (st.status === SAT) break;
      if (st.status === SAT_UNKNOWN) {
        return { status: 'incomplete', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      if (repairsUsed >= maxRepairIterations) {
        return { status: 'incomplete', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      const qx = quickXplain(baseDomains, hardConstraints, pinnedBg, cOrdered, retired, budget);
      if (qx.status === SAT_UNKNOWN) {
        return { status: 'incomplete', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      const fd = fastDiag(baseDomains, hardConstraints, pinnedBg, cOrdered, retired, budget);
      if (fd.status === SAT_UNKNOWN) {
        return { status: 'incomplete', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      if (!fd.mcs.length) {
        return { status: 'blocked', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      const mcsKeys = new Set(fd.mcs.map(([k]) => k));
      const remainingAssertions = {};
      for (const [k, v] of cOrdered) if (!mcsKeys.has(k)) remainingAssertions[k] = v;
      const retractedVars = [...new Set(fd.mcs.map(([k]) => k))];
      const prospectiveRetired = [...retired];
      for (const pair of fd.mcs) {
        if (!prospectiveRetired.some(([rk, rv]) => rk === pair[0] && valueKey(rv) === valueKey(pair[1]))) {
          prospectiveRetired.push(pair);
        }
      }
      const replRes = proposeReplacementRepairs(baseDomains, hardConstraints, pinnedBg, remainingAssertions, retractedVars, prospectiveRetired, budget);
      if (replRes.status === SAT_UNKNOWN) {
        return { status: 'incomplete', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      if (!replRes.repairs.length) {
        return { status: 'blocked', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
      }
      const musVars = new Set(qx.mus.map(([k]) => k));
      let matchedRules = localRules
        .filter((r) => (r.class === 'infeasible' || r.class === 'ineligible') && (r.when || []).some((c) => musVars.has(String(c.field))))
        .map((r) => String(r.id))
        .sort(utf16Compare);
      if (!matchedRules.length) {
        matchedRules = hardConstraints
          .filter((c) => c.varsUsed.some((u) => musVars.has(u)))
          .map((c) => String(c.ruleId))
          .sort(utf16Compare);
      }
      if (!matchedRules.length) matchedRules = ['unspecified-rule'];

      const preview = {
        cohortId,
        ruleIds: matchedRules,
        mus: qx.mus.map(([k, v]) => `${k}=${formatConflictVal(v)}`),
        mcs: fd.mcs.map(([k, v]) => `${k}=${formatConflictVal(v)}`),
        chosenReplacement: {}
      };

      if (!autoRepair) {
        pendingConflict = { preview, mus: qx.mus, mcs: fd.mcs, replacements: replRes.repairs, matchedRules };
        return { status: 'conflict', curDomains: baseDomains, nextQuestion: null, resolvedConflicts, pendingConflict, repairCount: repairsUsed };
      }

      const chosen = { ...replRes.repairs[0] };
      for (const pair of fd.mcs) {
        if (!retired.some(([rk, rv]) => rk === pair[0] && valueKey(rv) === valueKey(pair[1]))) {
          retired.push(pair);
        }
      }
      for (const [k, newVal] of Object.entries(chosen)) {
        setDeclaredSlot(assignments, k, newVal, PROV_CONFIRMED, matchedRules, SOURCE_HUMAN, true);
      }
      preview.chosenReplacement = chosen;
      resolvedConflicts.push(preview);
      repairsUsed += 1;
    }

    const curDomains = {};
    for (const [k, v] of Object.entries(baseDomains)) curDomains[k] = [...v];
    for (const vn of Object.keys(assignments)) {
      const { value, tag } = resolveSlot(assignments, vn);
      if ((tag === PROV_OBSERVED || tag === PROV_CONFIRMED || tag === PROV_PRIOR || tag === PROV_GAC) && value !== null && curDomains[vn]) {
        curDomains[vn] = [value];
      }
    }
    const gac = pruneDomainsGac(curDomains, hardConstraints);
    const prunedDomains = gac.domains || curDomains;
    if (gac.domains) {
      for (const [vn, vals] of Object.entries(prunedDomains)) {
        if (vals.length === 1 && !Object.prototype.hasOwnProperty.call(assignments, vn)) {
          let citing = gac.citedRules[vn] || [];
          if (!citing.length) {
            citing = hardConstraints.filter((c) => c.varsUsed.includes(vn)).map((c) => c.ruleId).sort(utf16Compare);
          }
          setDeclaredSlot(assignments, vn, vals[0], PROV_GAC, citing, SOURCE_GAC, true);
        }
      }
    }

    const remainingQuestions = questions.filter((q) => !askedQuestions.has(q.id));
    const nextQuestion = selectNextQuestion(remainingQuestions, assignments, prunedDomains, hardConstraints, orderingMode);
    return { status: 'ready', curDomains: prunedDomains, nextQuestion, resolvedConflicts, pendingConflict: null, repairCount: repairsUsed };
  }

  async function runInterrogationSession({
    pack,
    packSha256,
    preflight,
    estateId = 'est-00000001',
    cohortId = 'hp-00000001',
    stampId = 'sub-00000001',
    cohortUsers = 100,
    personaIds = [],
    c11Snapshot = null,
    confirmedProposals = [],
    answers = null,
    subsetSplits = null,
    orderingMode = 'active-info-gain',
    nowIso = null,
    maxLeafCohorts = 16,
    maxRepairIterations = 25,
    maxSatPerCallMs = 2000,
    totalSatBudgetMs = 15000,
    bundleVersion = 'v2',
    waivers = []
  }) {
    const effectiveNowIso = nowIso || new Date().toISOString().slice(0, 10);
    const baseDomains = buildDomainsFromPack(pack);
    const hardConstraints = compilePackLocalConstraints(pack, false);
    const lbVars = cohortLoadBearingVars(pack);
    const questions = pack.questions || [];
    const localRules = pack.localRules || [];
    const aggRules = pack.aggregateRules || [];
    const snap = pack.retailRateSnapshot || {};
    const activeWaivers = filterActiveWaivers(waivers, effectiveNowIso);
    const varScope = {};
    for (const q of questions) for (const v of q.binds || []) varScope[String(v)] = String(q.scope || 'hp');

    if (!preflight || !preflight.allowed) {
      const exitStatus = (preflight && preflight.exitStatus) || 'incomplete';
      return {
        bundle: await buildInterrogationBundle({
          status: exitStatus,
          ruleSetSha256: packSha256,
          cohorts: [],
          decisions: [],
          conflicts: [],
          blockers: [],
          costGuardOutcome: 'unknown',
          activeWaivers,
          version: bundleVersion
        })
      };
    }

    const preload = c11Snapshot ? preloadC11Facts(c11Snapshot) : null;
    const { assignments: initAssignments, pinnedBg } = flattenPreloadToAssignments(preload, baseDomains, cohortId, stampId);
    applyPersonaPriors(personaIds, initAssignments, baseDomains);

    for (const prop of confirmedProposals || []) {
      if (!prop || typeof prop !== 'object') throw new TypeError('invalid proposal entry');
      if (Object.prototype.hasOwnProperty.call(prop, 'quoteSpan')) {
        throw new Error('proposal quoteSpan must be stripped before entering interrogation session');
      }
      const isV2Ok = prop.confirmed === true && (prop.source === SOURCE_LLM || prop.source === SOURCE_HUMAN);
      const propSrc = prop.source === undefined ? SOURCE_LLM : prop.source;
      const isV1Ok = prop.selected === true && prop.provenance === PROV_CONFIRMED && (propSrc === SOURCE_LLM || propSrc === SOURCE_HUMAN);
      if (!isV2Ok && !isV1Ok) {
        throw new Error("unconfirmed or invalid-source proposal rejected: proposals require confirmed=true (or selected=true and provenance='confirmed') with source in ('llm-proposed', 'human')");
      }
      const vn = String(prop.var || '');
      const val = prop.value;
      if (!Object.prototype.hasOwnProperty.call(baseDomains, vn) || Object.prototype.hasOwnProperty.call(pinnedBg, vn)) continue;
      if (!baseDomains[vn].some((d) => valueKey(d) === valueKey(val))) {
        throw new Error(`proposal value out of standard domain for '${vn}'`);
      }
      if (typeof propSrc !== 'string' || (propSrc !== SOURCE_LLM && propSrc !== SOURCE_HUMAN)) {
        throw new Error(`invalid proposal source '${String(propSrc)}'`);
      }
      setDeclaredSlot(initAssignments, vn, val, PROV_CONFIRMED, [], propSrc, true);
    }

    const budget = createSatBudget(maxSatPerCallMs, totalSatBudgetMs);
    const c11Check = existsCompletion(baseDomains, hardConstraints, pinnedBg, {}, [], budget);
    if (c11Check.status !== SAT) {
      const exitStatus = c11Check.status === SAT_UNKNOWN ? 'incomplete' : 'blocked';
      return {
        bundle: await buildInterrogationBundle({
          status: exitStatus,
          ruleSetSha256: packSha256,
          cohorts: [{ cohortId, stampId, exactUserCount: cohortUsers, outcome: exitStatus === 'blocked' ? 'blocked' : 'unresolved' }],
          decisions: assignmentsToScopeVectors(cohortId, initAssignments, varScope, bundleVersion),
          conflicts: [],
          blockers: [],
          costGuardOutcome: 'unknown',
          activeWaivers,
          version: bundleVersion
        })
      };
    }

    const cohorts = [{
      cohortId,
      stampId,
      exactUserCount: Number(cohortUsers),
      assignments: initAssignments,
      retired: [],
      consumedBreaks: new Set(),
      askedQuestions: new Set(),
      outcome: 'allowed'
    }];
    const resolvedConflicts = [];
    let costGuardOutcome = 'non-positive';
    let costGuardUsed = false;
    let repairCount = 0;
    let overallStatus = null;

    for (let idx = 0; idx < cohorts.length && overallStatus === null; idx++) {
      const cohort = cohorts[idx];
      while (true) {
        const step = runDeterministicSolveStep({
          pack,
          baseDomains,
          hardConstraints,
          pinnedBg,
          cohortId: cohort.cohortId,
          assignments: cohort.assignments,
          retired: cohort.retired,
          askedQuestions: cohort.askedQuestions,
          budget,
          orderingMode,
          maxRepairIterations,
          repairCount,
          autoRepair: true
        });
        repairCount = step.repairCount;
        for (const c of step.resolvedConflicts) resolvedConflicts.push(c);
        if (step.status !== 'ready') {
          if (step.status === 'blocked') cohort.outcome = 'blocked';
          overallStatus = step.status;
          break;
        }
        const nextQ = step.nextQuestion;
        if (!nextQ) break;
        cohort.askedQuestions.add(nextQ.id);

        let opt;
        let subsetUsers = null;
        if (answers && Object.prototype.hasOwnProperty.call(answers, nextQ.id)) {
          const ansId = answers[nextQ.id];
          opt = (nextQ.options || []).find((o) => o.id === ansId);
          if (!opt) throw new Error(`answer '${ansId}' is not valid for '${nextQ.id}'`);
          if (subsetSplits && Object.prototype.hasOwnProperty.call(subsetSplits, nextQ.id)) {
            subsetUsers = Number(subsetSplits[nextQ.id]);
          }
        } else {
          const metaOpt = (nextQ.options || []).find((o) => META_PROVENANCES.has(o.epistemicMeta));
          if (!metaOpt) break;
          opt = metaOpt;
        }
        const meta = String(opt.epistemicMeta || PROV_CONFIRMED);
        for (const [vn, val] of Object.entries(opt.sets || {})) {
          if (META_PROVENANCES.has(meta)) setDeclaredSlot(cohort.assignments, String(vn), null, meta);
          else setDeclaredSlot(cohort.assignments, String(vn), val, meta, [], SOURCE_HUMAN, true);
        }

        const bp = nextQ.breakProbe;
        if (
          opt.triggersBreakProbe &&
          bp && bp.supportsSubsetSplit &&
          !cohort.consumedBreaks.has(bp.predicateId) &&
          subsetUsers !== null &&
          subsetUsers > 0 &&
          subsetUsers < cohort.exactUserCount
        ) {
          if (cohorts.length >= maxLeafCohorts) {
            overallStatus = 'incomplete';
            break;
          }
          cohort.consumedBreaks.add(bp.predicateId);
          const baseUsers = cohort.exactUserCount - subsetUsers;
          const existingIds = new Set(cohorts.map((ch) => String(ch.cohortId || '')));
          if (preload && preload.hostPools && typeof preload.hostPools === 'object') {
            for (const k of Object.keys(preload.hostPools)) existingIds.add(String(k));
          }
          let excIdx = cohorts.length + 1;
          while (existingIds.has(`hp-${excIdx.toString(16).padStart(8, '0')}`)) {
            excIdx += 1;
          }
          const excId = `hp-${excIdx.toString(16).padStart(8, '0')}`;
          cohort.exactUserCount = baseUsers;
          setDeclaredSlot(cohort.assignments, 'appMultiSessionCompat', 'compatible', PROV_CONFIRMED, [], SOURCE_HUMAN, true);
          const retDicts = cohort.retired.map(([rk, rv]) => ({ cohortId: cohort.cohortId, var: rk, value: rv, scope: varScope[rk] || 'hp' }));
          const inherited = inheritRetiredOnSplit(retDicts, cohort.cohortId, excId);
          cohort.retired = inherited.baseRetired.map((d) => [d.var, d.value]);
          const excAssign = JSON.parse(JSON.stringify(cohort.assignments));
          setDeclaredSlot(excAssign, 'poolType', 'personal', PROV_CONFIRMED, [], SOURCE_HUMAN, true);
          setDeclaredSlot(excAssign, 'appMultiSessionCompat', 'incompatible', PROV_CONFIRMED, [], SOURCE_HUMAN, true);
          cohorts.push({
            cohortId: excId,
            stampId: cohort.stampId,
            exactUserCount: subsetUsers,
            assignments: excAssign,
            retired: inherited.excRetired.map((d) => [d.var, d.value]),
            consumedBreaks: new Set(cohort.consumedBreaks),
            askedQuestions: new Set(cohort.askedQuestions),
            outcome: 'conditional'
          });
          const cg = evaluateCostGuard(
            snap,
            effectiveNowIso,
            'pooled-to-personal',
            Math.max(2, Math.ceil((baseUsers + subsetUsers) / 28)),
            Math.max(2, Math.ceil(baseUsers / 28)),
            subsetUsers,
            'v1-premium',
            baseUsers + subsetUsers,
            [baseUsers, subsetUsers]
          );
          costGuardUsed = true;
          if (cg.outcome === 'unknown') costGuardOutcome = 'unknown';
          else if (cg.outcome === 'positive' && costGuardOutcome !== 'unknown') costGuardOutcome = 'positive';
        }
      }
    }

    const storageByStamp = {};
    if (c11Snapshot && typeof c11Snapshot === 'object') {
      for (const sub of (Array.isArray(c11Snapshot.subscriptions) ? c11Snapshot.subscriptions : [])) {
        if (sub && sub.id) {
          for (const sa of (Array.isArray(sub.storageAccounts) ? sub.storageAccounts : [])) {
            if (sa && sa.id && PSEUDONYM_RE.test(String(sa.id))) {
              storageByStamp[String(sub.id)] = String(sa.id);
              break;
            }
          }
        }
      }
    }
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
    for (const arule of aggRules) {
      const out = evaluateAggregateRule(arule, aggRecords);
      if (out === 'blocked') overallStatus = overallStatus || 'blocked';
      else if (out === 'conditional') {
        for (const ch of cohorts) if (ch.outcome === 'allowed') ch.outcome = 'conditional';
      }
    }

    const allDecisions = [];
    const allBlockers = [];
    for (const ch of cohorts) {
      allDecisions.push(...assignmentsToScopeVectors(ch.cohortId, ch.assignments, varScope, bundleVersion));
      for (const vn of Object.keys(ch.assignments).sort(utf16Compare)) {
        const { tag } = resolveSlot(ch.assignments, vn);
        if (META_PROVENANCES.has(tag) && lbVars.has(vn)) {
          const citing = hardConstraints.filter((c) => c.varsUsed.includes(vn)).map((c) => c.ruleId).sort(utf16Compare);
          allBlockers.push({ cohortId: ch.cohortId, field: `${scopePrefixForVar(vn, varScope)}.${vn}`, epistemicState: tag, citedRules: citing });
          if (ch.outcome === 'allowed') ch.outcome = 'unresolved';
        }
      }
      for (const rule of localRules) {
        if (rule.class === 'tension') {
          const whenExpr = Array.isArray(rule.when) ? { all: rule.when } : rule.when;
          if (evalExprK3(whenExpr, ch.assignments) === K_TRUE && ch.outcome === 'allowed') {
            ch.outcome = 'conditional';
          }
        }
      }
    }

    if (overallStatus === null) overallStatus = allBlockers.length ? 'aligned-with-blockers' : 'aligned';
    if (!costGuardUsed) costGuardOutcome = 'non-positive';

    const bundle = await buildInterrogationBundle({
      status: overallStatus,
      ruleSetSha256: packSha256,
      cohorts,
      decisions: allDecisions,
      conflicts: resolvedConflicts,
      blockers: allBlockers,
      costGuardOutcome,
      activeWaivers,
      version: bundleVersion
    });
    return { bundle };
  }

  function normalizeDecisionForBundle(dec, bundleVersion) {
    const out = { ...dec };
    if (bundleVersion === 'v2') {
      if (Object.prototype.hasOwnProperty.call(out, 'source') && Object.prototype.hasOwnProperty.call(out, 'confirmed')) {
        delete out.provenance;
      } else {
        const prov = String(out.provenance || PROV_CONFIRMED);
        delete out.provenance;
        if (META_PROVENANCES.has(prov)) {
          throw new Error(`decision '${out.field}' with epistemic state '${prov}' belongs in blockers[], not decisions[]`);
        }
        if (prov === PROV_OBSERVED) { out.source = SOURCE_OBSERVED; out.confirmed = true; }
        else if (prov === PROV_GAC) { out.source = SOURCE_GAC; out.confirmed = true; }
        else if (prov === PROV_PRIOR) { out.source = SOURCE_PRIOR; out.confirmed = false; }
        else if (prov === PROV_LLM) throw new Error('unconfirmed llm-proposed decision cannot be exported');
        else { out.source = SOURCE_HUMAN; out.confirmed = true; }
      }
      if (!VALID_DECISION_SOURCES.has(out.source)) throw new Error(`invalid decision source '${out.source}'`);
      if ([SOURCE_OBSERVED, SOURCE_GAC, SOURCE_LLM].includes(out.source) && out.confirmed !== true) {
        throw new Error(`decision source '${out.source}' requires confirmed=true`);
      }
      return {
        cohortId: out.cohortId,
        field: out.field,
        value: out.value,
        source: out.source,
        confirmed: Boolean(out.confirmed),
        citedRules: Array.isArray(out.citedRules) ? [...out.citedRules] : []
      };
    }
    if (!Object.prototype.hasOwnProperty.call(out, 'provenance') && Object.prototype.hasOwnProperty.call(out, 'source')) {
      const src = String(out.source);
      const conf = Boolean(out.confirmed);
      delete out.source;
      delete out.confirmed;
      if (src === SOURCE_OBSERVED) out.provenance = PROV_OBSERVED;
      else if (src === SOURCE_GAC) out.provenance = PROV_GAC;
      else if (src === SOURCE_PRIOR) out.provenance = conf ? PROV_CONFIRMED : PROV_PRIOR;
      else out.provenance = PROV_CONFIRMED;
    } else {
      delete out.source;
      delete out.confirmed;
    }
    return {
      cohortId: out.cohortId,
      field: out.field,
      value: out.value,
      provenance: out.provenance,
      citedRules: Array.isArray(out.citedRules) ? [...out.citedRules] : []
    };
  }

  async function buildInterrogationBundle({
    status = 'aligned-with-blockers',
    ruleSetSha256,
    cohorts = [],
    decisions = [],
    conflicts = [],
    blockers = [],
    costGuardOutcome = 'unknown',
    activeWaivers = [],
    version = 'v2'
  }) {
    if (version !== 'v1' && version !== 'v2') {
      throw new Error(`unsupported bundle version '${version}'`);
    }
    let suppressed = 0;
    let exportedCohorts = [];
    let visibleIds = new Set();
    for (const ch of cohorts) {
      const band = Object.prototype.hasOwnProperty.call(ch, 'exactUserCount')
        ? sampleBandOrSuppress(ch.exactUserCount)
        : ch.sampleBand;
      if (!band || !EXPORT_ALLOWED_BANDS.has(band)) {
        suppressed += 1;
        continue;
      }
      const cid = String(ch.cohortId);
      visibleIds.add(cid);
      exportedCohorts.push({
        cohortId: cid,
        stampId: String(ch.stampId),
        sampleBand: band,
        outcome: ch.outcome || 'allowed'
      });
    }
    const hasSuppressed = suppressed > 0;
    if (version === 'v1' && hasSuppressed) {
      throw new Error('Refusing lossy avd-interrogation-bundle/v1 emission when hasSuppressedSmallCohorts is true');
    }
    if (hasSuppressed && exportedCohorts.length === 1) {
      exportedCohorts = [];
      visibleIds = new Set();
    }

    const filteredDecisions = decisions.filter((d) => visibleIds.has(String(d.cohortId)));
    const filteredConflicts = conflicts.filter((c) => visibleIds.has(String(c.cohortId)));
    const filteredBlockers = blockers.filter((b) => visibleIds.has(String(b.cohortId)));

    const visibleStampIds = new Set(exportedCohorts.map((ch) => ch.stampId));
    const visibleWaivers = visibleIds.size === 0
      ? []
      : (activeWaivers || []).filter((w) => {
        const sid = String((w && w.scopeId) || '');
        return sid.startsWith('est-')
          || (sid.startsWith('sub-') && visibleStampIds.has(sid))
          || (sid.startsWith('hp-') && visibleIds.has(sid));
      });

    const normalizedDecisions = filteredDecisions.map((d) => normalizeDecisionForBundle(d, version));
    const prefixedSha = ruleSetSha256.startsWith('sha256:') ? ruleSetSha256 : `sha256:${ruleSetSha256}`;

    let bundle;
    if (version === 'v1') {
      for (const ch of exportedCohorts) {
        if (!STRICT_V1_SCOPE_RE.test(ch.cohortId)) {
          throw new Error(`Refusing lossy v1 bundle: cohortId '${ch.cohortId}' is incompatible with 8-hex scopeId`);
        }
        if (!STRICT_V1_SCOPE_RE.test(ch.stampId)) {
          throw new Error(`Refusing lossy v1 bundle: stampId '${ch.stampId}' is incompatible with 8-hex scopeId`);
        }
      }
      for (const [colName, items] of [['decisions', normalizedDecisions], ['conflicts', filteredConflicts], ['blockers', filteredBlockers]]) {
        for (const item of items) {
          const cid = String((item && item.cohortId) || '');
          if (!STRICT_V1_SCOPE_RE.test(cid)) {
            throw new Error(`Refusing lossy v1 bundle: ${colName}[].cohortId '${cid}' is incompatible with 8-hex scopeId`);
          }
        }
      }
      const trackFingerprint = await computeDesignFingerprint(normalizedDecisions, visibleWaivers);
      bundle = {
        schema: 'avd-interrogation-bundle/v1',
        status,
        ruleSetSha256: prefixedSha,
        trackFingerprint,
        suppressedSmallCohortCount: 0,
        cohorts: exportedCohorts,
        decisions: normalizedDecisions,
        conflicts: filteredConflicts,
        blockers: filteredBlockers,
        costGuardOutcome
      };
    } else {
      const designFingerprint = await computeDesignFingerprint(normalizedDecisions, visibleWaivers);
      bundle = {
        schema: 'avd-interrogation-bundle/v2',
        status,
        ruleSetSha256: prefixedSha,
        designFingerprint,
        hasSuppressedSmallCohorts: hasSuppressed,
        cohorts: exportedCohorts,
        decisions: normalizedDecisions,
        conflicts: filteredConflicts,
        blockers: filteredBlockers,
        costGuardOutcome
      };
    }
    const issues = lintExportRedaction(bundle);
    if (issues.length) {
      throw new Error(`Export redaction failed: ${issues.join('; ')}`);
    }
    return bundle;
  }

  function buildIntakeFromBundle(bundle, opts) {
    const issues = lintExportRedaction(bundle);
    if (issues.length) throw new Error(`Bundle rejected by redaction check: ${issues.join('; ')}`);
    const o = opts || {};
    const version = o.version || 'v2';
    if (version !== 'v1' && version !== 'v2') throw new Error(`unsupported intake version '${version}'`);
    const bundleSchema = String((bundle && bundle.schema) || '');
    if (bundleSchema !== 'avd-interrogation-bundle/v1' && bundleSchema !== 'avd-interrogation-bundle/v2') {
      throw new Error(`unsupported bundle schema '${bundleSchema}'`);
    }
    const hasSuppressed = bundleSchema === 'avd-interrogation-bundle/v2'
      ? Boolean(bundle.hasSuppressedSmallCohorts)
      : Number(bundle.suppressedSmallCohortCount || 0) > 0;

    if (bundleSchema === 'avd-interrogation-bundle/v2') {
      for (const d of bundle.decisions || []) {
        if (d.source === SOURCE_LLM && d.confirmed !== true) {
          throw new Error('bundle contains unconfirmed llm-proposed decision');
        }
      }
    }

    if (version === 'v1') {
      if (hasSuppressed) {
        throw new Error('Refusing lossy avd-intake/v1 conversion when hasSuppressedSmallCohorts is true');
      }
      if (!STRICT_V1_ESTATE_RE.test(String(o.estate || ''))) {
        throw new Error(`Refusing lossy v1 conversion: estate '${o.estate}' is incompatible with avd-intake/v1 8-hex estateId`);
      }
      for (const col of ['cohorts', 'decisions', 'conflicts', 'blockers']) {
        for (const item of bundle[col] || []) {
          const cid = String((item && item.cohortId) || '');
          if (cid && !STRICT_V1_SCOPE_RE.test(cid)) {
            throw new Error(`Refusing lossy v1 conversion: cohortId '${cid}' is incompatible with avd-intake/v1 8-hex scopeId`);
          }
        }
      }
      const hasV2Only = bundleSchema === 'avd-interrogation-bundle/v2'
        || (Array.isArray(o.useCases) && o.useCases.length > 0)
        || (Array.isArray(o.controlSubstitutes) && o.controlSubstitutes.length > 0);
      if (!o.allowLossyV1 && hasV2Only) {
        throw new Error('Refusing lossy v2 -> v1 conversion without allowLossyV1=true');
      }
    }

    const cohortsList = Array.isArray(bundle.cohorts) ? bundle.cohorts : [];
    const stampByCohort = {};
    const distinctStamps = [];
    for (const ch of cohortsList) {
      if (ch && ch.cohortId && ch.stampId) {
        const chId = String(ch.cohortId);
        const stId = String(ch.stampId);
        stampByCohort[chId] = stId;
        if (!distinctStamps.includes(stId)) distinctStamps.push(stId);
      }
    }

    const scopeDecls = {};
    const top = {};
    const hostAgents = [];
    let identityConstraints = o.identityConstraints || 'undecided';
    let cloud = o.cloud || '';
    const validScopeFields = ['isolationClass', 'availabilityClass', 'legacyAuthRequired', 'infraPosture', 'licenseTier', 'licenseSku'];
    const validScopeSet = new Set(validScopeFields);
    const scopeRe = version === 'v1' ? STRICT_V1_SCOPE_RE : SCOPE_V2_RE;

    for (const d of (bundle.decisions || [])) {
      const parts = String(d.field || '').split('.');
      const prefix = parts.length > 1 ? parts[0] : 'hp';
      const leaf = parts[parts.length - 1];
      const cid = String(d.cohortId || '');
      if (d.value === null || d.value === undefined) continue;
      if (leaf === 'identityLane' && ['entra-only', 'hybrid-ad', 'entra-ds', 'undecided'].includes(d.value)) {
        identityConstraints = d.value;
        continue;
      }
      if (leaf === 'cloud' && (d.value === 'commercial' || d.value === 'usgov')) {
        cloud = d.value;
        continue;
      }
      if (leaf === 'hostAgent' && d.value && !hostAgents.includes(d.value)) {
        hostAgents.push(d.value);
        continue;
      }
      if (validScopeSet.has(leaf)) {
        let targetScopeId = null;
        if (prefix === 'est') {
          const est = String(o.estate || '');
          if (est.startsWith('est-') && scopeRe.test(est)) targetScopeId = est;
        } else if (prefix === 'sub') {
          let cand = '';
          if (Object.prototype.hasOwnProperty.call(stampByCohort, cid)) cand = stampByCohort[cid];
          else if (cid.startsWith('sub-') && scopeRe.test(cid)) cand = cid;
          else if (distinctStamps.length === 1) cand = distinctStamps[0];
          if (cand.startsWith('sub-') && scopeRe.test(cand)) targetScopeId = cand;
        } else if (prefix === 'hp') {
          if (cid.startsWith('hp-') && scopeRe.test(cid)) targetScopeId = cid;
        }
        if (targetScopeId) {
          if (!scopeDecls[targetScopeId]) scopeDecls[targetScopeId] = { scopeId: targetScopeId };
          scopeDecls[targetScopeId][leaf] = d.value;
          if (top[leaf] === undefined) top[leaf] = d.value;
        }
      }
    }
    const wh = o.workingHours || {
      start: '08:00',
      end: '17:00',
      days: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri'],
      timeZone: 'UTC'
    };
    const intake = {
      schema: version === 'v2' ? 'avd-intake/v2' : 'avd-intake/v1',
      estate: o.estate,
      answeredOn: o.answeredOn,
      residency: { required: Boolean(o.residencyRequired), regions: o.residencyRequired ? (o.residencyRegions || []) : [] },
      preferredRegions: o.preferredRegions || [],
      existingHub: o.existingHub || 'none',
      identityConstraints,
      workingHours: wh
    };
    if (cloud) intake.cloud = cloud;
    for (const k of validScopeFields) if (top[k] !== undefined) intake[k] = top[k];
    if (hostAgents.length) intake.hostAgents = hostAgents;
    const declList = Object.values(scopeDecls);
    if (declList.length) intake.scopeDeclarations = declList;
    if (Array.isArray(o.waivers) && o.waivers.length) {
      if (hasSuppressed) {
        const visCohorts = new Set(cohortsList.map((ch) => String((ch && ch.cohortId) || '')));
        const visStamps = new Set(cohortsList.map((ch) => String((ch && ch.stampId) || '')));
        if (visCohorts.size > 0) {
          const filteredWaivers = o.waivers.filter((w) => {
            const sid = String((w && w.scopeId) || '');
            return sid.startsWith('est-')
              || (sid.startsWith('sub-') && visStamps.has(sid))
              || (sid.startsWith('hp-') && visCohorts.has(sid));
          });
          if (filteredWaivers.length) intake.waivers = filteredWaivers;
        }
      } else {
        intake.waivers = o.waivers;
      }
    }
    if (version === 'v2') {
      if (Array.isArray(o.useCases) && o.useCases.length) {
        intake.useCases = [...new Set(o.useCases)];
      }
      if (cohortsList.length) intake.sampleBand = String(cohortsList[0].sampleBand);
      intake.hasSuppressedSmallCohorts = hasSuppressed;
      if (Array.isArray(o.controlSubstitutes) && o.controlSubstitutes.length) {
        intake.controlSubstitutes = o.controlSubstitutes;
      }
      const designFp = bundle.designFingerprint;
      if (typeof designFp === 'string' && SHA256_PREFIXED_RE.test(designFp)) {
        intake.interrogation = {
          ruleSetSha256: String(bundle.ruleSetSha256),
          designFingerprint: designFp,
          status: String(bundle.status),
          costGuardOutcome: String(bundle.costGuardOutcome)
        };
      }
    }
    return intake;
  }

  function renderDecisionRegisterMarkdown(bundle) {
    const isV2 = bundle.schema === 'avd-interrogation-bundle/v2';
    const fpLabel = isV2 ? 'Design fingerprint' : 'Track fingerprint';
    const fpVal = isV2 ? bundle.designFingerprint : bundle.trackFingerprint;
    const supVal = isV2 ? bundle.hasSuppressedSmallCohorts : bundle.suppressedSmallCohortCount;
    const lines = [
      '# Deterministic Design Interrogation Decision Register',
      '',
      `- Schema: ${bundle.schema}`,
      `- Status: ${bundle.status}`,
      `- Rule set: ${bundle.ruleSetSha256}`,
      `- ${fpLabel}: ${fpVal}`,
      `- Cost guard outcome: ${bundle.costGuardOutcome}`,
      `- Suppressed small cohorts (<10 users): ${supVal}`,
      '',
      '## Decisions',
      ''
    ];
    for (const d of (bundle.decisions || [])) {
      const provStr = Object.prototype.hasOwnProperty.call(d, 'source')
        ? `${d.source}, confirmed=${String(Boolean(d.confirmed))}`
        : String(d.provenance);
      lines.push(`- ${d.cohortId} / ${d.field}: ${String(d.value)} (${provStr})`);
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
    lines.push('', /* generated:disclaimer-oneline */ "Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft." /* /generated:disclaimer-oneline */);
    return lines.join('\n') + '\n';
  }

  return {
    MAX_SAFE_INT,
    MIN_SAFE_INT,
    K_TRUE,
    K_FALSE,
    K_UNKNOWN,
    SAT,
    UNSAT,
    SAT_UNKNOWN,
    PROV_OBSERVED,
    PROV_CONFIRMED,
    PROV_PRIOR,
    PROV_GAC,
    PROV_LLM,
    PROV_UNKNOWN,
    PROV_UNDECIDED,
    SOURCE_OBSERVED,
    SOURCE_HUMAN,
    SOURCE_PRIOR,
    SOURCE_GAC,
    SOURCE_LLM,
    VAR_SCOPE_PREFIX,
    VALID_USE_CASE_PRIORS,
    VALID_USE_CASE_IDS,
    PackIntegrityError,
    CatalogIntegrityError,
    StaleCatalogError,
    BoundedJsonError,
    utf16Compare,
    jcsDumps,
    sha256BytesHexSync,
    sha256BytesHex,
    sha256JcsHex,
    computeDesignFingerprint,
    computeTrackFingerprint,
    isWaiverActive,
    filterActiveWaivers,
    parseBoundedJson,
    verifyAndParsePack,
    verifyAndParseCatalog,
    isAllowedDocUrl,
    evaluatePreflight,
    resolveSlot,
    evalExprK3,
    pruneDomainsGac,
    createSatBudget,
    existsCompletion,
    quickXplain,
    fastDiag,
    proposeReplacementRepairs,
    inheritRetiredOnSplit,
    wave00Size,
    sampleBandOrSuppress,
    evaluateAggregateRule,
    evaluateCostGuard,
    lintExportRedaction,
    validateLlmProposals,
    selectNextQuestion,
    preloadC11Facts,
    buildDomainsFromPack,
    compilePackLocalConstraints,
    applyPersonaPriors,
    flattenPreloadToAssignments,
    setDeclaredSlot,
    scopePrefixForVar,
    assignmentsToScopeVectors,
    runDeterministicSolveStep,
    runInterrogationSession,
    buildInterrogationBundle,
    buildIntakeFromBundle,
    renderDecisionRegisterMarkdown
  };
});
