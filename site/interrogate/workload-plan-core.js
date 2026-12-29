/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   workload-plan-core.js: pure zero-dependency UMD module implementing ADR 0074 Wave 2 deterministic
   workload rightsizing, TCO modeling, 3-stage placement, k-anonymity suppression, and section 6.2.1 planFingerprint
   with 100% parity against scripts/sizing_cost_engine/ (canonical, pricing, sizing, ux_gate, autoscale,
   tco, handoffs, placement). Runs identically in browsers (<script defer>) and Node.js 22+ (createRequire). */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) {
    module.exports = factory(require('./interrogate-core.js'));
  } else {
    root.WorkloadPlanCore = factory(root.InterrogateCore);
  }
})(typeof globalThis !== 'undefined' ? globalThis : this, function (ig) {
  'use strict';

  const MAX_SAFE_INT = 9007199254740991;
  const MAX_JSON_BYTES = 524288;
  const MAX_JSON_DEPTH = 12;

  const HOURS_PER_MONTH = 730;
  const HOURS_PER_MONTH_ANNUALIZED = 730;
  const HOURS_PER_MONTH_CEILING = 744;
  const HOURS_PER_YEAR_RI = 8760;
  const HOURS_PER_3YEAR_RI = 26280;

  const PROFILE_PACKING_FACTOR = 1.25;
  const DEFAULT_OS_OVERHEAD_GIB = 3.0;
  const DEFAULT_U_TARGET = 0.80;

  const CPU_MULTISESSION_MAX_VCPU = 32;
  const MAX_HOSTS_PER_POOL = 150;
  const MAX_CONCURRENT_SESSIONS_PER_POOL = 2500;
  const MAX_HOSTS_PER_STAMP = 400;
  const MAX_USERS_PER_STAMP = 5000;

  const FILES_V1_MIN_GIB = 100;
  const FILES_V1_MAX_POOL_GIB = 102400;
  const FILES_V1_MAX_SHARE_IOPS = 100000;
  const FILES_V1_PACK_IOPS = 80000;

  const FILES_V2_MIN_GIB = 32;
  const FILES_V2_MAX_SHARE_GIB = 262144;
  const FILES_V2_GUARDRAIL_MULTIPLIER = 5;
  const FILES_V2_SSD_MIN_IOPS = 3000;
  const FILES_V2_SSD_MIN_THROUGHPUT_MIBPS = 100;
  const FILES_V2_SSD_MAX_THROUGHPUT_MIBPS = 10340;
  const FILES_V2_SSD_UNCACHED_META_IOPS = 12000;
  const FILES_V2_SSD_MAX_IOPS = 35000;
  const FILES_V2_HDD_MIN_IOPS = 500;
  const FILES_V2_HDD_MIN_THROUGHPUT_MIBPS = 60;
  const FILES_V2_HDD_MAX_IOPS = 50000;
  const FILES_V2_HDD_MAX_THROUGHPUT_MIBPS = 5120;

  function filesV2GuardrailMinGib(tierKind, iopsPerShare, throughputPerShareMibps, { minGiB = FILES_V2_MIN_GIB } = {}) {
    const kind = String(tierKind || '').toLowerCase();
    if (kind !== 'ssd' && kind !== 'hdd') {
      throw new RangeError(`Unsupported Provisioned v2 tierKind: ${String(tierKind)}`);
    }
    const iopsInt = Math.max(0, Math.trunc(Number(iopsPerShare)));
    const tpInt = Math.max(0, Math.ceil(Number(throughputPerShareMibps)));
    const needRecIops = iopsInt > 0 ? Math.floor((iopsInt + FILES_V2_GUARDRAIL_MULTIPLIER - 1) / FILES_V2_GUARDRAIL_MULTIPLIER) : 0;
    const needRecTp = tpInt > 0 ? Math.floor((tpInt + FILES_V2_GUARDRAIL_MULTIPLIER - 1) / FILES_V2_GUARDRAIL_MULTIPLIER) : 0;
    let gIops;
    let gTp;
    if (kind === 'ssd') {
      gIops = Math.max(0, needRecIops - 3000);
      const kTp = Math.max(0, needRecTp - 100);
      gTp = kTp >= 1 ? (kTp - 1) * 10 + 1 : 0;
    } else {
      const kIops = Math.max(0, needRecIops - 1000);
      gIops = kIops >= 1 ? (kIops - 1) * 5 + 1 : 0;
      const kTp = Math.max(0, needRecTp - 60);
      gTp = kTp >= 1 ? (kTp - 1) * 50 + 1 : 0;
    }
    return Math.max(minGiB, gIops, gTp);
  }

  const ANF_LEARN_MIN_POOL_TIB = 1;
  const ANF_FEDERAL_AVD_TEMPLATE_FLOOR_TIB = 4;
  const GIB_PER_TIB = 1024;

  const LOGON_P95_THRESHOLD_SEC = 45.0;
  const INPUT_DELAY_P95_THRESHOLD_MS = 100.0;
  const AGGREGATE_RAM_UTIL_THRESHOLD = 0.85;
  const AGGREGATE_CPU_UTIL_THRESHOLD = 0.85;
  const STORM_IOPS_UTIL_THRESHOLD = 0.80;

  const UX_REMEDIATIONS = {
    'logon-hot': 'Remediate slow logon (FSLogix profile exclusions, GPO/login scripts, WDOT optimization) before downsizing.',
    'input-delay-hot': 'Diagnose host CPU/GPU contention, RDP transport, or region RTT before reducing capacity.',
    'memory-tight': 'Increase host memory SKU or lower maxSessionLimit to keep aggregate host RAM p99 <= 85%.',
    'cpu-tight': 'Upsize vCPU or reduce session density to keep aggregate host CPU p95 <= 85%.',
    'storage-storm-clip': 'Upgrade profile storage tier or provisioned IOPS to keep peak storm IOPS <= 80% of ceiling.',
    'insufficient-telemetry': 'Collect >= 14 days of Analytics telemetry covering peak hours (measurementGate.passed=true) before downsizing.'
  };

  const DEFAULT_HOURLY_CONCURRENCY_24 = [
    0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.10,
    0.55, 0.85, 0.90, 0.90, 0.70, 0.85, 0.90, 0.85,
    0.65, 0.25, 0.05, 0.0, 0.0, 0.0, 0.0, 0.0
  ];

  const FOR_PRESETS = [
    'none',
    'nz_clean',
    'nz_clean_with_jit_dr',
    'ent_std_q3_floor',
    'ent_std_q4_e5',
    'ent_full_q4_e5_anf',
    'nz_leaked'
  ];

  const VALID_TARGETS = [
    'avd-pooled',
    'avd-personal',
    'avd-remoteapp',
    'win365-enterprise',
    'win365-flex-dedicated',
    'win365-flex-shared',
    'win365-reserve',
    'azure-local',
    'avd-hybrid',
    'retain-physical-pc'
  ];

  const WIN365_TARGETS = new Set([
    'win365-enterprise',
    'win365-flex-dedicated',
    'win365-flex-shared',
    'win365-reserve'
  ]);

  const EXCLUDED_NON_TARGETS = ['dev-box', 'avd-classic'];

  const OPS_OVERHEAD_TIER = {
    'win365-enterprise': 'saas-managed',
    'win365-flex-dedicated': 'saas-managed',
    'win365-flex-shared': 'saas-managed',
    'win365-reserve': 'saas-managed',
    'avd-pooled': 'azure-iaas-managed',
    'avd-personal': 'azure-iaas-managed',
    'avd-remoteapp': 'azure-iaas-managed',
    'azure-local': 'customer-hci-hybrid',
    'avd-hybrid': 'customer-hci-hybrid',
    'retain-physical-pc': 'local-pc'
  };

  const OPS_OVERHEAD_RANK = {
    'saas-managed': 0,
    'azure-iaas-managed': 1,
    'customer-hci-hybrid': 2,
    'local-pc': 3
  };

  const C25_STANDING_RANK = {
    prior: 0,
    'c25-pilot': 1,
    'c25-replicated': 2
  };

  const AZURE_LOCAL_N6_WINDOW = [2605, 2611];

  const CANONICAL_RULE_IDS = [
    'win365-flex-shared-global-only',
    'win365-gov-gpu-unavailable',
    'win365-single-session-only',
    'win365-no-entra-ds',
    'win365-no-gateway-privatelink',
    'azure-local-eos-23h2-or-outside-n6',
    'avd-azure-local-disconnected',
    'avd-hybrid-no-client-multisession',
    'avd-hybrid-no-entra-only-server',
    'avd-pooled-needs-local-admin',
    'avd-pooled-strict-1to1',
    'gpu-grid-25-user-cap',
    'cpu-multisession-32-vcpu-cap',
    'devbox-retiring-excluded',
    'avd-classic-retired-excluded'
  ];

  const VALID_METER_STATUSES = new Set(['unavailable', 'quote-required', 'unknown']);
  const SOVEREIGN_VERIFY_NOTICE = 'not publicly documented - verify with Microsoft account team';
  // Match Python canonical string exactly (em-dash escaped in pure ASCII JS)
  const SOVEREIGN_VERIFY_NOTICE_PY = 'not publicly documented \u2014 verify with Microsoft account team';

  const LEARN_DOC_LINKS = {
    win365Overview: 'https://learn.microsoft.com/en-us/windows-365/enterprise/overview',
    win365Gov: 'https://learn.microsoft.com/en-us/windows-365/enterprise/introduction-windows-365-government',
    win365GccSetup: 'https://learn.microsoft.com/en-us/windows-365/enterprise/set-up-tenants-windows-365-gcc',
    win365Reserve: 'https://learn.microsoft.com/en-us/windows-365/enterprise/introduction-windows-365-reserve',
    win365Flex: 'https://learn.microsoft.com/en-us/windows-365/enterprise/introduction-windows-365-flex',
    azureLocalAvd: 'https://learn.microsoft.com/en-us/azure/virtual-desktop/azure-local-overview',
    avdHybrid: 'https://learn.microsoft.com/en-us/azure/virtual-desktop/hybrid-overview'
  };

  const ADR_0069_TEARDOWN_DEPENDENCIES = [
    'Remove DoNotDelete resource locks before cleanup.',
    'Disconnect Azure Arc resource bridge.',
    'Delete Custom Location bound to the cluster.',
    'Remove both associated storage accounts (verify backups before deletion).',
    'Purge soft-deleted Key Vault if purge protection is enabled.'
  ];

  const EXACT_DOLLAR_KEYS = new Set([
    'currentMonthlyTco',
    'rightsizedMonthlyTco',
    'monthlySavingsUsd',
    'costBreakdown',
    'costModels',
    'estateSummary',
    'breakEvenUsdPerUserMonth',
    'pricedCompleteTotalUsd',
    'partialSubtotalUsd',
    'forStandingLandingZoneMonthlyUsd',
    'dualRunPeakMonthUsd',
    'recurringMonthlyTco',
    'monthlyUsd',
    'annualUsd',
    'costPerGoodUserHour',
    'costPerModeledUserHour',
    'deltaMonthlyUsd',
    'breakEvenPerUnitUsd',
    'monthlyCostUsd',
    'floorDeltaUsd',
    'effectiveHourlyUsd',
    'commitmentHourlyUsd',
    'partialMinActiveCommitmentMonthlyUsd',
    'breakEvenUtilizationPct',
    'forStandingAllocatedInfo'
  ]);
  const OVERRIDE_DOLLAR_PROSE_RE = /\$\s*\d/;
  const OVERRIDE_DOLLAR_AMOUNT_RE = /\$\s*\d[\d,]*(?:\.\d+)?(?:\s*\/\s*[A-Za-z]+)*/g;
  const OVERRIDE_TOP_LEVEL_KEYS = new Set([
    '$schema',
    'schema',
    'exportable',
    'effectiveDate',
    'vmRates',
    'windows365Monthly',
    'hybridAndLocal',
    'licensingDeltaMonthly',
    'physicalPcBaseline'
  ]);
  const OVERRIDE_VM_KEY_RE = /^(commercial|usgov):[A-Za-z0-9]{2,32}:Standard_[A-Za-z0-9_]{2,40}$/;
  const OVERRIDE_VM_METER_KEYS = new Set([
    'ahbHourly',
    'windowsPaygHourly',
    'sp1yHourly',
    'sp3yHourly',
    'ri1yTotal',
    'ri3yTotal'
  ]);
  const OVERRIDE_W365_KEY_RE = /^[a-z0-9-]+:(enterprise|flex-dedicated|flex-shared|reserve):[A-Za-z0-9_]+$/;
  const OVERRIDE_HYBRID_KEYS = new Set([
    'azureLocalPhysicalCoreMonthly',
    'azureLocalActiveVcpuMonthly',
    'avdHybridUserFeeMonthly',
    'arcWsPaygHourly',
    'ws2016EsuMonthly'
  ]);
  const OVERRIDE_LIC_KEY_RE = /^[a-z0-9][a-z0-9._-]{1,63}$/;
  const OVERRIDE_BILLING_UNITS = new Set(['perHour', 'perMonth', 'perTermUpfront']);
  const OVERRIDE_PRICE_SEMANTICS = new Set(['hourly', 'upfront-total', 'monthly']);
  const OVERRIDE_VM_METER_EXPECTATIONS = {
    ahbHourly: { billingUnit: 'perHour', priceSemantics: 'hourly' },
    windowsPaygHourly: { billingUnit: 'perHour', priceSemantics: 'hourly' },
    sp1yHourly: { billingUnit: 'perHour', priceSemantics: 'hourly' },
    sp3yHourly: { billingUnit: 'perHour', priceSemantics: 'hourly' },
    ri1yTotal: { billingUnit: 'perTermUpfront', priceSemantics: 'upfront-total' },
    ri3yTotal: { billingUnit: 'perTermUpfront', priceSemantics: 'upfront-total' }
  };
  const OVERRIDE_MONTHLY_EXPECTATION = { billingUnit: 'perMonth', priceSemantics: 'monthly' };
  const OVERRIDE_HYBRID_EXPECTATIONS = {
    azureLocalPhysicalCoreMonthly: OVERRIDE_MONTHLY_EXPECTATION,
    azureLocalActiveVcpuMonthly: OVERRIDE_MONTHLY_EXPECTATION,
    avdHybridUserFeeMonthly: OVERRIDE_MONTHLY_EXPECTATION,
    arcWsPaygHourly: { billingUnit: 'perHour', priceSemantics: 'hourly' },
    ws2016EsuMonthly: OVERRIDE_MONTHLY_EXPECTATION
  };
  const OVERRIDE_DATE_RE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/;
  const OVERRIDE_PC_KEYS = new Set(['deviceCostUsd', 'accessoriesUsd', 'refreshMonths', 'supportMonthlyUsd']);

  const PROTO_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
  const UUID_RE = /\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b/;
  const EMAIL_RE = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/;
  const IPV4_RE = /\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b/;
  const CONTROL_RE = /[\x00-\x1f\x7f]/g;

  class OverrideEgressError extends Error {
    constructor(message) {
      super(message);
      this.name = 'OverrideEgressError';
    }
  }

  class PricingError extends Error {
    constructor(message) {
      super(message);
      this.name = 'PricingError';
    }
  }

  class WorkloadPlanError extends Error {
    constructor(message) {
      super(message);
      this.name = 'WorkloadPlanError';
    }
  }

  // ---------------------------------------------------------------------------
  // 1. Exact Decimal & Half-Away-From-Zero Rounding (Python Decimal parity)
  // ---------------------------------------------------------------------------

  function parseDecimal(val) {
    if (typeof val === 'boolean' || val === null || val === undefined || typeof val === 'bigint') {
      throw new TypeError(`Unsupported numeric value: ${typeof val}`);
    }
    let str;
    if (typeof val === 'number') {
      if (!Number.isFinite(val)) throw new RangeError(`Non-finite float rejected: ${String(val)}`);
      if (Math.abs(val) > MAX_SAFE_INT) throw new RangeError(`Float exceeds safe integer range: ${String(val)}`);
      str = Object.is(val, -0) ? '0' : String(val);
    } else if (typeof val === 'string') {
      str = val.trim();
      if (!/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(str)) {
        throw new RangeError(`Invalid decimal string: ${val}`);
      }
    } else if (val && typeof val === 'object' && typeof val.c === 'bigint' && typeof val.s === 'number') {
      return val;
    } else {
      throw new TypeError(`Unsupported numeric type: ${typeof val}`);
    }

    let sign = 1n;
    if (str[0] === '-') {
      sign = -1n;
      str = str.slice(1);
    } else if (str[0] === '+') {
      str = str.slice(1);
    }

    const parts = str.toLowerCase().split('e');
    const mant = parts[0];
    const exp = parts.length > 1 ? parseInt(parts[1], 10) : 0;
    const dot = mant.indexOf('.');
    const intPart = dot === -1 ? mant : mant.slice(0, dot);
    const fracPart = dot === -1 ? '' : mant.slice(dot + 1);
    const digitsStr = (intPart + fracPart).replace(/^0+/, '') || '0';
    let scale = fracPart.length - exp;
    let coeff = BigInt(digitsStr);
    if (scale < 0) {
      coeff *= 10n ** BigInt(-scale);
      scale = 0;
    }
    if (coeff === 0n) sign = 1n;
    return { c: coeff * sign, s: scale };
  }

  function decAdd(a, b) {
    const da = parseDecimal(a);
    const db = parseDecimal(b);
    if (da.s === db.s) return { c: da.c + db.c, s: da.s };
    if (da.s < db.s) {
      return { c: da.c * (10n ** BigInt(db.s - da.s)) + db.c, s: db.s };
    }
    return { c: da.c + db.c * (10n ** BigInt(da.s - db.s)), s: da.s };
  }

  function decSub(a, b) {
    const db = parseDecimal(b);
    return decAdd(a, { c: -db.c, s: db.s });
  }

  function decMul(a, b) {
    const da = parseDecimal(a);
    const db = parseDecimal(b);
    return { c: da.c * db.c, s: da.s + db.s };
  }

  function decDivNumber(a, b, prec = 28) {
    const da = parseDecimal(a);
    const db = parseDecimal(b);
    if (db.c === 0n) throw new RangeError('Division by zero');
    const neg = (da.c < 0n) !== (db.c < 0n);
    const num = da.c < 0n ? -da.c : da.c;
    const den = db.c < 0n ? -db.c : db.c;
    const shift = prec + db.s - da.s;
    const scaled = shift >= 0 ? num * (10n ** BigInt(shift)) : num / (10n ** BigInt(-shift));
    const q = scaled / den;
    const r = scaled % den;
    const rounded = r * 2n >= den ? q + 1n : q;
    return Number((neg ? '-' : '') + decToString({ c: rounded, s: prec }));
  }

  function decToString(d) {
    if (d.c === 0n) return '0';
    const neg = d.c < 0n;
    const absStr = (neg ? -d.c : d.c).toString();
    let out;
    if (d.s === 0) {
      out = absStr;
    } else if (absStr.length <= d.s) {
      out = `0.${'0'.repeat(d.s - absStr.length)}${absStr}`;
    } else {
      out = `${absStr.slice(0, absStr.length - d.s)}.${absStr.slice(absStr.length - d.s)}`;
    }
    return neg ? `-${out}` : out;
  }

  function roundHalfAway(val, places) {
    if (typeof places !== 'number' || !Number.isInteger(places) || places < 0 || places > 12) {
      throw new RangeError(`Invalid decimal places: ${String(places)}`);
    }
    const d = parseDecimal(val);
    if (d.c === 0n) return 0;
    const neg = d.c < 0n;
    const digits = neg ? -d.c : d.c;
    let rounded;
    if (d.s <= places) {
      rounded = digits * (10n ** BigInt(places - d.s));
    } else {
      const drop = d.s - places;
      const div = 10n ** BigInt(drop);
      const quot = digits / div;
      const rem = digits % div;
      rounded = rem * 2n >= div ? quot + 1n : quot;
    }
    if (rounded === 0n) return 0;
    return Number(decToString({ c: neg ? -rounded : rounded, s: places }));
  }

  function roundUsd(val) {
    return roundHalfAway(val, 2);
  }

  function roundUnitHour(val) {
    return roundHalfAway(val, 4);
  }

  function toCents(val) {
    return Math.round(roundHalfAway(decMul(parseDecimal(val), { c: 100n, s: 0 }), 0));
  }

  function fromCents(cents) {
    if (typeof cents === 'boolean' || typeof cents !== 'number' || !Number.isInteger(cents)) {
      throw new TypeError('cents must be an integer');
    }
    return Number(decToString({ c: BigInt(cents), s: 2 }));
  }

  function addUsd(...vals) {
    let total = 0;
    for (let i = 0; i < vals.length; i++) {
      total += toCents(vals[i]);
    }
    return fromCents(total);
  }

  function mulUsd(amount, factor) {
    return roundUsd(decMul(parseDecimal(amount), parseDecimal(factor)));
  }

  function deepClonePlain(val) {
    if (val === null || typeof val !== 'object') return val;
    if (Array.isArray(val)) return val.map(deepClonePlain);
    const out = {};
    for (const k of Object.keys(val)) {
      if (PROTO_KEYS.has(k)) continue;
      if (val[k] !== undefined) out[k] = deepClonePlain(val[k]);
    }
    return out;
  }

  function utf16Compare(a, b) {
    return ig.utf16Compare(a, b);
  }

  function jcsDumps(obj) {
    return ig.jcsDumps(obj);
  }

  function computePlanFingerprint(plan) {
    if (!plan || typeof plan !== 'object' || Array.isArray(plan)) {
      throw new WorkloadPlanError('plan must be an object to compute planFingerprint');
    }
    const projection = deepClonePlain(plan);
    delete projection.planFingerprint;
    if (Array.isArray(projection.cohorts)) {
      const visible = [];
      for (const c of projection.cohorts) {
        if (!c || typeof c !== 'object' || Array.isArray(c)) {
          visible.push(c);
          continue;
        }
        if (c._suppressed || c.suppressed) continue;
        if (c.userCount !== undefined && c.userCount !== null && typeof c.userCount !== 'boolean' && Number(c.userCount) < 10) {
          continue;
        }
        visible.push(c);
      }
      projection.cohorts = visible;
    }
    const bytes = new TextEncoder().encode(jcsDumps(projection));
    return `sha256:${ig.sha256BytesHexSync(bytes)}`;
  }

  function applyKAnonymityAndComplementarySuppression(cohorts, k = 10) {
    if (typeof k === 'boolean' || typeof k !== 'number' || !Number.isInteger(k) || k < 10) {
      throw new RangeError('k must be an integer >= 10');
    }
    let visible = [];
    let anySuppressed = false;
    for (const cohort of cohorts || []) {
      const rawCount = cohort && Object.prototype.hasOwnProperty.call(cohort, 'userCount')
        ? cohort.userCount
        : (cohort ? cohort.user_count : undefined);
      if (rawCount === null || rawCount === undefined || typeof rawCount === 'boolean' || typeof rawCount !== 'number' || !Number.isFinite(rawCount)) {
        anySuppressed = true;
        continue;
      }
      if (rawCount < k) {
        anySuppressed = true;
        continue;
      }
      visible.push(cohort);
    }
    if (anySuppressed && visible.length === 1) {
      visible = [];
    }
    return { visible, hasSuppressedSmallCohorts: anySuppressed };
  }

  function hexToBytes(hex) {
    const clean = String(hex || '').trim();
    if (!/^[0-9a-fA-F]+$/.test(clean) || clean.length % 2 !== 0) {
      throw new Error('Invalid hex salt string');
    }
    const out = new Uint8Array(clean.length / 2);
    for (let i = 0; i < out.length; i++) {
      out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
    }
    return out;
  }

  function generateSaltedCohortId(rawKey, saltBytes = null) {
    let salt;
    if (saltBytes === null || saltBytes === undefined) {
      salt = new Uint8Array(16);
      if (typeof globalThis !== 'undefined' && globalThis.crypto && typeof globalThis.crypto.getRandomValues === 'function') {
        globalThis.crypto.getRandomValues(salt);
      } else {
        throw new Error('CSPRNG unavailable for salted cohort ID generation');
      }
    } else if (typeof saltBytes === 'string') {
      salt = hexToBytes(saltBytes);
    } else if (saltBytes instanceof Uint8Array) {
      salt = saltBytes;
    } else if (ArrayBuffer.isView(saltBytes) || saltBytes instanceof ArrayBuffer) {
      salt = new Uint8Array(saltBytes.buffer || saltBytes);
    } else {
      throw new Error('saltBytes must be Uint8Array or hex string');
    }
    if (salt.length < 16) {
      throw new Error('saltBytes must be at least 16 bytes (128 bits)');
    }
    const keyBytes = new TextEncoder().encode(`:${String(rawKey).normalize('NFC')}`);
    const payload = new Uint8Array(salt.length + keyBytes.length);
    payload.set(salt, 0);
    payload.set(keyBytes, salt.length);
    return ig.sha256BytesHexSync(payload).slice(0, 8);
  }

  function scanForPii(obj, path = '$') {
    if (typeof obj === 'string') {
      if (UUID_RE.test(obj)) throw new Error(`${path}: UUID/GUID forbidden in exported plan`);
      if (EMAIL_RE.test(obj)) throw new Error(`${path}: email/UPN forbidden in exported plan`);
      if (IPV4_RE.test(obj)) throw new Error(`${path}: IPv4 address forbidden in exported plan`);
      return;
    }
    if (Array.isArray(obj)) {
      for (let i = 0; i < obj.length; i++) scanForPii(obj[i], `${path}[${i}]`);
      return;
    }
    if (obj && typeof obj === 'object') {
      for (const [k, v] of Object.entries(obj)) {
        if (UUID_RE.test(k)) throw new Error(`${path}.${k}: UUID/GUID key forbidden in exported plan`);
        if (EMAIL_RE.test(k)) throw new Error(`${path}.${k}: email/UPN key forbidden in exported plan`);
        if (IPV4_RE.test(k)) throw new Error(`${path}.${k}: IPv4 key forbidden in exported plan`);
        scanForPii(v, `${path}.${k}`);
      }
    }
  }

  function containsNumericValue(obj) {
    if (typeof obj === 'boolean' || obj === null || obj === undefined) return false;
    if (typeof obj === 'number') return true;
    if (Array.isArray(obj)) return obj.some(containsNumericValue);
    if (typeof obj === 'object') return Object.values(obj).some(containsNumericValue);
    return false;
  }

  function hasExactOverrideDollars(obj) {
    if (typeof obj === 'string') return OVERRIDE_DOLLAR_PROSE_RE.test(obj);
    if (Array.isArray(obj)) return obj.some(hasExactOverrideDollars);
    if (obj && typeof obj === 'object') {
      for (const [k, v] of Object.entries(obj)) {
        if (EXACT_DOLLAR_KEYS.has(k) && v !== null && v !== undefined) {
          if (typeof v === 'number') return true;
          if (typeof v === 'object' && containsNumericValue(v)) return true;
        }
        if (hasExactOverrideDollars(v)) return true;
      }
    }
    return false;
  }

  function stripOverrideDollars(plan) {
    const cleaned = deepClonePlain(plan);
    cleaned.exportable = false;
    cleaned.customOverridesApplied = true;
    cleaned.pricingBasis = 'local-override';

    const strip = (obj) => {
      if (typeof obj === 'string') {
        if (OVERRIDE_DOLLAR_PROSE_RE.test(obj)) {
          return obj
            .replace(OVERRIDE_DOLLAR_AMOUNT_RE, '[omitted-override-amount]')
            .replace(/\$\s*\d+/g, '[omitted-override-amount]');
        }
        return obj;
      }
      if (Array.isArray(obj)) return obj.map(strip);
      if (obj && typeof obj === 'object') {
        const out = {};
        for (const [k, v] of Object.entries(obj)) {
          if (EXACT_DOLLAR_KEYS.has(k) || k === 'quoteRequiredAlternatives') continue;
          if (k === 'runnerUpSimplicityCallouts') {
            out[k] = [];
            continue;
          }
          out[k] = strip(v);
        }
        return out;
      }
      return obj;
    };

    const out = strip(cleaned);
    out.planFingerprint = computePlanFingerprint(out);
    return out;
  }

  function enforceExportPolicy(plan, exportMode = 'public-redacted') {
    if (exportMode !== 'local-attach' && exportMode !== 'public-redacted') {
      throw new Error(`Unsupported exportMode: ${String(exportMode)}`);
    }
    const out = deepClonePlain(plan);
    out.exportMode = exportMode;
    if (out.customOverridesApplied === true || out.exportable === false) {
      out.exportable = false;
      if (exportMode === 'public-redacted' && hasExactOverrideDollars(out)) {
        throw new OverrideEgressError(
          'Plan with customOverridesApplied=true or exportable=false cannot export exact dollar breakdowns in public-redacted mode; use stripOverrideDollars() or recompute on retail-list'
        );
      }
    }
    if (exportMode === 'public-redacted') {
      scanForPii(out);
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // 2. Pricing Meter Resolution, Cloud Environment Mapping & Overrides Parser
  // ---------------------------------------------------------------------------

  function resolveMeter(meterObj) {
    if (!meterObj || typeof meterObj !== 'object' || Array.isArray(meterObj)) {
      throw new PricingError(`Meter must be a oneOf wrapper object, got ${typeof meterObj}`);
    }
    const hasValue = Object.prototype.hasOwnProperty.call(meterObj, 'value');
    const hasStatus = Object.prototype.hasOwnProperty.call(meterObj, 'status');
    if (hasValue === hasStatus) {
      throw new PricingError("Meter wrapper must contain exactly one of 'value' or 'status'");
    }
    if (hasValue) {
      const val = meterObj.value;
      if (typeof val === 'boolean' || typeof val !== 'number') {
        throw new PricingError(`Meter value must be a finite number, got ${String(val)}`);
      }
      if (!Number.isFinite(val) || val < 0 || Math.abs(val) > MAX_SAFE_INT) {
        throw new PricingError(`Meter value out of bounds: ${String(val)}`);
      }
      return [val, null];
    }
    const status = meterObj.status;
    if (typeof status !== 'string' || !VALID_METER_STATUSES.has(status)) {
      throw new PricingError(`Invalid meter status: ${String(status)}`);
    }
    return [null, status];
  }

  function riHourlyFromTotal(totalVal, termYears) {
    if (typeof totalVal === 'boolean' || typeof totalVal !== 'number' || !Number.isFinite(totalVal) || totalVal < 0) {
      throw new PricingError(`Invalid reservation total: ${String(totalVal)}`);
    }
    if (termYears === 1) return decDivNumber(totalVal, HOURS_PER_YEAR_RI);
    if (termYears === 3) return decDivNumber(totalVal, HOURS_PER_3YEAR_RI);
    throw new PricingError(`Unsupported reservation termYears: ${String(termYears)}`);
  }

  function normalizeOsFamily(raw) {
    const norm = String(raw === undefined || raw === null ? 'client' : raw).trim().toLowerCase();
    if (!norm || norm === 'client' || norm === 'windows-client') return 'client';
    if (norm === 'server' || norm === 'windows-server') return 'server';
    return norm;
  }

  function validateOverrideMeter(meterObj, label, expected = null) {
    const [val, status] = resolveMeter(meterObj);
    if (val !== null) {
      for (const k of Object.keys(meterObj)) {
        if (k !== 'value' && k !== 'billingUnit' && k !== 'priceSemantics') {
          throw new PricingError(`${label}: unexpected property "${k}"`);
        }
      }
      if (!OVERRIDE_BILLING_UNITS.has(meterObj.billingUnit)) {
        throw new PricingError(`${label}: invalid billingUnit "${String(meterObj.billingUnit)}"`);
      }
      if (!OVERRIDE_PRICE_SEMANTICS.has(meterObj.priceSemantics)) {
        throw new PricingError(`${label}: invalid priceSemantics "${String(meterObj.priceSemantics)}"`);
      }
      if (expected) {
        if (meterObj.billingUnit !== expected.billingUnit || meterObj.priceSemantics !== expected.priceSemantics) {
          throw new PricingError(
            `${label}: expected billingUnit "${expected.billingUnit}" and priceSemantics "${expected.priceSemantics}", got "${meterObj.billingUnit}" / "${meterObj.priceSemantics}"`
          );
        }
      }
      return { value: val, billingUnit: meterObj.billingUnit, priceSemantics: meterObj.priceSemantics };
    }
    for (const k of Object.keys(meterObj)) {
      if (k !== 'status' && k !== 'reason') {
        throw new PricingError(`${label}: unexpected property "${k}"`);
      }
    }
    if (meterObj.reason !== undefined && (typeof meterObj.reason !== 'string' || meterObj.reason.length < 1)) {
      throw new PricingError(`${label}: reason must be a non-empty string`);
    }
    return meterObj.reason !== undefined ? { status, reason: meterObj.reason } : { status };
  }

  function validatePricingOverrides(data) {
    if (!data || typeof data !== 'object' || Array.isArray(data) || data.schema !== 'avd-pricing-overrides/v1') {
      throw new PricingError('Invalid overrides schema (expected avd-pricing-overrides/v1)');
    }
    if (data.exportable !== false) {
      throw new PricingError("avd-pricing-overrides/v1 must declare 'exportable': false");
    }
    for (const k of Object.keys(data)) {
      if (!OVERRIDE_TOP_LEVEL_KEYS.has(k)) {
        throw new PricingError(`avd-pricing-overrides/v1 contains disallowed property "${k}"`);
      }
    }
    if (data.effectiveDate !== undefined && (typeof data.effectiveDate !== 'string' || !OVERRIDE_DATE_RE.test(data.effectiveDate))) {
      throw new PricingError('avd-pricing-overrides/v1 effectiveDate must be YYYY-MM-DD');
    }
    if (data.vmRates !== undefined) {
      if (!data.vmRates || typeof data.vmRates !== 'object' || Array.isArray(data.vmRates)) {
        throw new PricingError('avd-pricing-overrides/v1 vmRates must be an object');
      }
      for (const [vmKey, meters] of Object.entries(data.vmRates)) {
        if (!OVERRIDE_VM_KEY_RE.test(vmKey)) {
          throw new PricingError(`Invalid vmRates key "${vmKey}"`);
        }
        if (!meters || typeof meters !== 'object' || Array.isArray(meters) || Object.keys(meters).length < 1) {
          throw new PricingError(`vmRates["${vmKey}"] must be a non-empty object`);
        }
        for (const [mk, mv] of Object.entries(meters)) {
          if (!OVERRIDE_VM_METER_KEYS.has(mk)) {
            throw new PricingError(`Invalid vmRates meter "${mk}" under "${vmKey}"`);
          }
          validateOverrideMeter(mv, `vmRates["${vmKey}"].${mk}`, OVERRIDE_VM_METER_EXPECTATIONS[mk]);
        }
      }
    }
    if (data.windows365Monthly !== undefined) {
      if (!data.windows365Monthly || typeof data.windows365Monthly !== 'object' || Array.isArray(data.windows365Monthly)) {
        throw new PricingError('avd-pricing-overrides/v1 windows365Monthly must be an object');
      }
      for (const [wk, wv] of Object.entries(data.windows365Monthly)) {
        if (!OVERRIDE_W365_KEY_RE.test(wk)) {
          throw new PricingError(`Invalid windows365Monthly key "${wk}"`);
        }
        validateOverrideMeter(wv, `windows365Monthly["${wk}"]`, OVERRIDE_MONTHLY_EXPECTATION);
      }
    }
    if (data.hybridAndLocal !== undefined) {
      if (!data.hybridAndLocal || typeof data.hybridAndLocal !== 'object' || Array.isArray(data.hybridAndLocal)) {
        throw new PricingError('avd-pricing-overrides/v1 hybridAndLocal must be an object');
      }
      for (const [hk, hv] of Object.entries(data.hybridAndLocal)) {
        if (!OVERRIDE_HYBRID_KEYS.has(hk)) {
          throw new PricingError(`Invalid hybridAndLocal key "${hk}"`);
        }
        validateOverrideMeter(hv, `hybridAndLocal.${hk}`, OVERRIDE_HYBRID_EXPECTATIONS[hk]);
      }
    }
    if (data.licensingDeltaMonthly !== undefined) {
      if (!data.licensingDeltaMonthly || typeof data.licensingDeltaMonthly !== 'object' || Array.isArray(data.licensingDeltaMonthly)) {
        throw new PricingError('avd-pricing-overrides/v1 licensingDeltaMonthly must be an object');
      }
      for (const [lk, lv] of Object.entries(data.licensingDeltaMonthly)) {
        if (!OVERRIDE_LIC_KEY_RE.test(lk)) {
          throw new PricingError(`Invalid licensingDeltaMonthly key "${lk}"`);
        }
        validateOverrideMeter(lv, `licensingDeltaMonthly["${lk}"]`, OVERRIDE_MONTHLY_EXPECTATION);
      }
    }
    if (data.physicalPcBaseline !== undefined) {
      const pc = data.physicalPcBaseline;
      if (!pc || typeof pc !== 'object' || Array.isArray(pc)) {
        throw new PricingError('avd-pricing-overrides/v1 physicalPcBaseline must be an object');
      }
      for (const k of Object.keys(pc)) {
        if (!OVERRIDE_PC_KEYS.has(k)) {
          throw new PricingError(`Invalid physicalPcBaseline property "${k}"`);
        }
      }
      if (typeof pc.deviceCostUsd !== 'number' || !Number.isFinite(pc.deviceCostUsd) || pc.deviceCostUsd < 0) {
        throw new PricingError('physicalPcBaseline.deviceCostUsd must be a number >= 0');
      }
      if (typeof pc.refreshMonths !== 'number' || !Number.isInteger(pc.refreshMonths) || pc.refreshMonths < 1) {
        throw new PricingError('physicalPcBaseline.refreshMonths must be an integer >= 1');
      }
      for (const optKey of ['accessoriesUsd', 'supportMonthlyUsd']) {
        if (pc[optKey] !== undefined && (typeof pc[optKey] !== 'number' || !Number.isFinite(pc[optKey]) || pc[optKey] < 0)) {
          throw new PricingError(`physicalPcBaseline.${optKey} must be a number >= 0`);
        }
      }
    }
    return data;
  }

  function scrubStaleRegionData(regionData) {
    const scrub = (node) => {
      if (Array.isArray(node)) return node.map(scrub);
      if (node && typeof node === 'object') {
        if (
          Object.prototype.hasOwnProperty.call(node, 'value')
          && typeof node.value === 'number'
          && !Object.prototype.hasOwnProperty.call(node, 'status')
        ) {
          return { status: 'unknown', reason: 'stale_price_snapshot' };
        }
        const out = {};
        for (const [k, v] of Object.entries(node)) {
          out[k] = scrub(v);
        }
        return out;
      }
      return node;
    };
    return scrub(regionData);
  }

  function applyPricingOverridesToRegionData(regionData, overrides, { cloudKey, region, win365CloudTopology }) {
    const out = deepClonePlain(regionData || {});
    if (!overrides) return out;

    if (overrides.vmRates && out.vms && typeof out.vms === 'object') {
      const prefix = `${cloudKey}:${region}:`;
      for (const [vmKey, meters] of Object.entries(overrides.vmRates)) {
        if (!vmKey.startsWith(prefix)) continue;
        const sku = vmKey.slice(prefix.length);
        if (!out.vms[sku] || typeof out.vms[sku] !== 'object') continue;
        for (const [mk, mv] of Object.entries(meters)) {
          out.vms[sku][mk] = deepClonePlain(mv);
        }
      }
    }

    if (overrides.windows365Monthly) {
      const edMap = {
        enterprise: 'enterprise',
        'flex-dedicated': 'flexDedicated',
        'flex-shared': 'flexShared',
        reserve: 'reserve'
      };
      const regionLower = String(region || '').toLowerCase();
      const cloudLower = String(cloudKey || '').toLowerCase();
      const topoLower = String(win365CloudTopology || '').toLowerCase();
      const priority = (scope) => {
        if (scope === regionLower) return 3;
        if (scope === topoLower) return 2;
        if (scope === cloudLower) return 1;
        return 0;
      };
      const bestByTarget = new Map();
      for (const [wk, wv] of Object.entries(overrides.windows365Monthly)) {
        const parts = wk.split(':');
        const p = priority(parts[0].toLowerCase());
        if (p === 0) continue;
        const slotKey = `${parts[1]}:${parts[2]}`;
        const prev = bestByTarget.get(slotKey);
        if (!prev || p >= prev.p) {
          bestByTarget.set(slotKey, { p, edition: parts[1], sku: parts[2], meter: wv });
        }
      }
      if (bestByTarget.size > 0) {
        if (!out.windows365Monthly || typeof out.windows365Monthly !== 'object' || Object.prototype.hasOwnProperty.call(out.windows365Monthly, 'status')) {
          out.windows365Monthly = {};
        }
        for (const entry of bestByTarget.values()) {
          const edKey = edMap[entry.edition];
          if (!edKey) continue;
          if (!out.windows365Monthly[edKey] || typeof out.windows365Monthly[edKey] !== 'object') {
            out.windows365Monthly[edKey] = {};
          }
          out.windows365Monthly[edKey][entry.sku] = deepClonePlain(entry.meter);
        }
      }
    }

    if (overrides.hybridAndLocal) {
      if (!out.hybridAndLocal || typeof out.hybridAndLocal !== 'object' || Object.prototype.hasOwnProperty.call(out.hybridAndLocal, 'status')) {
        out.hybridAndLocal = {};
      }
      for (const [hk, hv] of Object.entries(overrides.hybridAndLocal)) {
        out.hybridAndLocal[hk] = deepClonePlain(hv);
      }
    }

    return out;
  }

  function parsePricingOverrides(rawBytesOrStr) {
    const data = ig.parseBoundedJson(rawBytesOrStr, { maxBytes: MAX_JSON_BYTES, maxDepth: MAX_JSON_DEPTH });
    return validatePricingOverrides(data);
  }

  function mapCloudEnvironment(cloudEnv, { gccTopology = 'gcc-fedramp' } = {}) {
    const env = String(cloudEnv || '').trim().toLowerCase();
    if (env === 'commercial') {
      return {
        cloudEnvironment: 'commercial',
        pricingCloudKey: 'commercial',
        constraintsCloud: 'commercial',
        win365CloudTopology: 'commercial-global',
        sovereignNotice: null
      };
    }
    if (env === 'gcc') {
      if (gccTopology !== 'gcc-fedramp' && gccTopology !== 'gcc-gov') {
        throw new PricingError(`Unsupported gccTopology: ${String(gccTopology)}`);
      }
      if (gccTopology === 'gcc-gov') {
        return {
          cloudEnvironment: 'gcc',
          pricingCloudKey: 'usgov',
          constraintsCloud: 'usgov',
          win365CloudTopology: 'gcc-gov',
          sovereignNotice: null
        };
      }
      return {
        cloudEnvironment: 'gcc',
        pricingCloudKey: 'commercial',
        constraintsCloud: 'commercial',
        win365CloudTopology: 'gcc-fedramp',
        sovereignNotice: null
      };
    }
    if (env === 'gcch') {
      return {
        cloudEnvironment: 'gcch',
        pricingCloudKey: 'usgov',
        constraintsCloud: 'usgov',
        win365CloudTopology: 'gcch-native',
        sovereignNotice: null
      };
    }
    if (env === 'dod') {
      return {
        cloudEnvironment: 'dod',
        pricingCloudKey: 'usgov',
        constraintsCloud: 'usgov',
        win365CloudTopology: 'verify-with-microsoft',
        sovereignNotice: null
      };
    }
    if (env === 'ussec' || env === 'usnat') {
      return {
        cloudEnvironment: env,
        pricingCloudKey: 'usgov',
        constraintsCloud: 'usgov',
        win365CloudTopology: 'verify-with-microsoft',
        sovereignNotice: SOVEREIGN_VERIFY_NOTICE_PY
      };
    }
    throw new PricingError(`Unsupported cloudEnvironment: ${String(cloudEnv)}`);
  }

  function getRegionData(catalog, cloudEnv, region, { gccTopology = 'gcc-fedramp' } = {}) {
    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const key = `${mapping.pricingCloudKey}:${region}`;
    const regions = catalog && catalog.regions;
    if (!regions || typeof regions !== 'object') return null;
    const data = regions[key];
    return data && typeof data === 'object' ? data : null;
  }

  function extractInterrogationRateSnapshot(catalog, regionKey = null, { ahubEligibleAttested = false } = {}) {
    const defaults = (catalog && typeof catalog.interrogationDefaults === 'object' && catalog.interrogationDefaults)
      ? catalog.interrogationDefaults
      : {};
    const resolvedKey = regionKey !== null ? regionKey : (defaults.catalogRegionKey || 'commercial:centralus');
    const regions = catalog && catalog.regions;
    const regionData = regions && typeof regions === 'object' ? regions[resolvedKey] : null;
    if (!regionData || typeof regionData !== 'object') {
      throw new PricingError(`Region ${String(resolvedKey)} not found in pricing catalog`);
    }
    const vms = regionData.vms || {};
    const osDisks = regionData.osDisksMonthly || {};
    const profileStorage = regionData.profileStorage || {};
    const vmMeterKey = ahubEligibleAttested ? 'ahbHourly' : 'windowsPaygHourly';

    const vmMeter = (sku, meterKey) => {
      const spec = vms && typeof vms === 'object' ? vms[sku] : null;
      if (!spec || typeof spec !== 'object' || !Object.prototype.hasOwnProperty.call(spec, meterKey)) return null;
      return resolveMeter(spec[meterKey])[0];
    };
    const diskMonthly = (sku) => {
      if (!osDisks || typeof osDisks !== 'object' || !Object.prototype.hasOwnProperty.call(osDisks, sku)) return null;
      return resolveMeter(osDisks[sku])[0];
    };
    const filesV1Monthly = () => {
      const v1 = profileStorage && typeof profileStorage === 'object' ? profileStorage.filesPremiumV1Lrs : null;
      if (!v1 || typeof v1 !== 'object' || !Object.prototype.hasOwnProperty.call(v1, 'gibMonthUsd')) return null;
      return resolveMeter(v1.gibMonthUsd)[0];
    };

    const snapshot = { ...defaults };
    const d8Hr = vmMeter('Standard_D8ads_v5', vmMeterKey);
    const d4Hr = vmMeter('Standard_D4ads_v5', vmMeterKey);
    const p10Mo = diskMonthly('P10_LRS');
    const filesV1 = filesV1Monthly();

    snapshot.vmRateMeterName = vmMeterKey;
    snapshot.d8adsV5HourlyUsd = d8Hr;
    snapshot.d4adsV5ProxyHourlyUsd = d4Hr !== null
      ? d4Hr
      : (
        ahubEligibleAttested && d8Hr !== null && resolvedKey === defaults.catalogRegionKey
          ? (defaults.d4adsV5ProxyHourlyUsd !== undefined ? defaults.d4adsV5ProxyHourlyUsd : null)
          : null
      );
    snapshot.p10OsDiskMonthlyUsd = p10Mo !== null ? p10Mo : snapshot.p10OsDiskMonthlyUsd;
    snapshot.premiumFilesV1PerGibMonthlyUsd = filesV1 !== null ? filesV1 : snapshot.premiumFilesV1PerGibMonthlyUsd;

    if (snapshot.activeHoursPerMonth === undefined) snapshot.activeHoursPerMonth = 180;
    if (snapshot.pooledSessionsPerHost === undefined) snapshot.pooledSessionsPerHost = 24;
    if (snapshot.pooledMinHosts === undefined) snapshot.pooledMinHosts = 2;
    if (snapshot.pooledHeadroomRatio === undefined) snapshot.pooledHeadroomRatio = 0.2;
    if (snapshot.profileBaseGibPerUser === undefined) snapshot.profileBaseGibPerUser = 30;
    if (snapshot.profilePackingFactor === undefined) snapshot.profilePackingFactor = 1.25;
    if (snapshot.filesV1MinGib === undefined) snapshot.filesV1MinGib = 100;
    if (!snapshot.snapshotDate) {
      const pricedAt = (catalog && catalog.pricedAtUtc) || '';
      snapshot.snapshotDate = typeof pricedAt === 'string' && pricedAt.length >= 10 ? pricedAt.slice(0, 10) : null;
    }
    if (snapshot.freshnessDays === undefined) {
      snapshot.freshnessDays = (catalog && catalog.snapshotWarnDays !== undefined) ? catalog.snapshotWarnDays : 30;
    }
    return snapshot;
  }

  // ---------------------------------------------------------------------------
  // 3. Multi-SKU UX-Bounded Sizing, Storage Tier Selection, OS Disk & Quota
  // ---------------------------------------------------------------------------

  function sizeVmSku(sku, skuSpec, opts) {
    const o = opts || {};
    const userCount = o.userCount;
    const peakConcurrentUsers = o.peakConcurrentUsers;
    const cpuP95PerUser = o.cpuP95PerUser;
    const memP99PerUser = o.memP99PerUser;
    const osOverheadGib = o.osOverheadGib !== undefined ? o.osOverheadGib : DEFAULT_OS_OVERHEAD_GIB;
    const uTarget = o.uTarget !== undefined ? o.uTarget : DEFAULT_U_TARGET;
    const gpuRequired = Boolean(o.gpuRequired);
    const vramPerUserGib = o.vramPerUserGib !== undefined ? o.vramPerUserGib : 0.0;
    const isMultisession = o.isMultisession !== undefined ? Boolean(o.isMultisession) : true;
    const deploymentProfile = o.deploymentProfile || 'production';
    const c25MaxPassing = o.c25MaxPassingSessionsPerVcpu !== undefined ? o.c25MaxPassingSessionsPerVcpu : null;
    const c25Standing = o.c25Standing || 'prior';
    const guidanceMax = o.guidanceMaxUsersPerVcpu !== undefined ? o.guidanceMaxUsersPerVcpu : null;

    if (cpuP95PerUser <= 0) throw new RangeError(`cpuP95PerUser must be > 0, got ${String(cpuP95PerUser)}`);
    if (memP99PerUser <= 0) throw new RangeError(`memP99PerUser must be > 0, got ${String(memP99PerUser)}`);
    if (!(uTarget > 0.0 && uTarget <= 1.0)) throw new RangeError(`uTarget must be in (0, 1], got ${String(uTarget)}`);
    if (userCount < 0 || peakConcurrentUsers < 0) throw new RangeError('userCount and peakConcurrentUsers must be >= 0');

    const vcpu = Math.trunc(Number(skuSpec.vcpu || 0));
    const memoryGib = Number(skuSpec.memoryGiB || 0.0);
    const gpuCount = Math.trunc(Number(skuSpec.gpuCount || 0));
    const gpuVramGib = Number(skuSpec.gpuVramGiB || 0.0);
    const gridIncludedMaxUsers = Math.trunc(Number(skuSpec.gridIncludedMaxUsers || 0));

    if (isMultisession && gpuCount === 0 && vcpu > CPU_MULTISESSION_MAX_VCPU) {
      return {
        valid: false,
        sku,
        eliminatedRuleId: 'cpu-multisession-32-vcpu-cap',
        reason: `CPU-only multi-session SKU ${sku} has ${vcpu} vCPU > ${CPU_MULTISESSION_MAX_VCPU} (allowlisted GPU SKUs are exempt)`
      };
    }

    if (memoryGib <= osOverheadGib) {
      return {
        valid: false,
        sku,
        eliminatedRuleId: null,
        reason: `memoryGiB (${memoryGib}) <= osOverheadGib (${osOverheadGib})`
      };
    }

    if (gpuRequired) {
      if (gpuCount <= 0 || gpuVramGib <= 0 || vramPerUserGib <= 0) {
        return {
          valid: false,
          sku,
          eliminatedRuleId: null,
          reason: 'GPU required but SKU lacks sufficient GPU/VRAM or vramPerUserGib <= 0'
        };
      }
      if (gridIncludedMaxUsers <= 0) {
        return {
          valid: false,
          sku,
          eliminatedRuleId: 'gpu-grid-25-user-cap',
          reason: `GPU required and gridIncludedMaxUsers (${gridIncludedMaxUsers}) <= 0`
        };
      }
    }

    let maxSessions;
    let boundBy;
    let baseHosts;
    let stormBuffer;
    let hosts;
    let caps;
    let densityBasis;

    if (!isMultisession) {
      maxSessions = 1;
      boundBy = 'personal-1to1';
      baseHosts = userCount;
      stormBuffer = 0;
      hosts = userCount;
      caps = { cpu: 1, memory: 1 };
      densityBasis = c25MaxPassing !== null ? c25Standing : 'prior';
    } else {
      const usableRamGib = memoryGib - osOverheadGib;
      const cpuCap = Math.floor((vcpu * uTarget) / cpuP95PerUser);
      const memCap = Math.floor((usableRamGib * uTarget) / memP99PerUser);
      caps = { cpu: cpuCap, memory: memCap };

      if (gpuRequired) {
        const vramCap = Math.floor(gpuVramGib / vramPerUserGib);
        if (gridIncludedMaxUsers < vramCap) caps['grid-entitlement'] = gridIncludedMaxUsers;
        else caps.gpu = vramCap;
      }

      densityBasis = 'prior';
      if (c25MaxPassing !== null && c25MaxPassing !== undefined) {
        caps['c25-empirical'] = Math.floor(vcpu * c25MaxPassing);
        densityBasis = (c25Standing === 'c25-pilot' || c25Standing === 'c25-replicated') ? c25Standing : 'c25-pilot';
      } else if (guidanceMax !== null && guidanceMax !== undefined) {
        caps.guidance = Math.floor(vcpu * guidanceMax);
      }

      const priority = ['grid-entitlement', 'gpu', 'c25-empirical', 'memory', 'cpu', 'guidance'];
      const capKeys = Object.keys(caps);
      boundBy = capKeys.reduce((best, k) => {
        if (caps[k] < caps[best]) return k;
        if (caps[k] > caps[best]) return best;
        const pk = priority.indexOf(k);
        const pb = priority.indexOf(best);
        return (pk === -1 ? priority.length : pk) < (pb === -1 ? priority.length : pb) ? k : best;
      }, capKeys[0]);
      maxSessions = caps[boundBy];

      if (maxSessions < 1) {
        return {
          valid: false,
          sku,
          eliminatedRuleId: null,
          reason: `Computed maxSessions (${maxSessions}) < 1 (boundBy=${boundBy})`,
          caps
        };
      }

      if (peakConcurrentUsers === 0) {
        baseHosts = 0;
        stormBuffer = 0;
        hosts = 0;
      } else if (deploymentProfile === 'poc' || deploymentProfile === 'single-host') {
        baseHosts = Math.ceil(peakConcurrentUsers / maxSessions);
        stormBuffer = 0;
        hosts = Math.max(1, baseHosts);
      } else {
        baseHosts = Math.ceil(peakConcurrentUsers / maxSessions);
        stormBuffer = Math.ceil(baseHosts * 0.10);
        hosts = Math.max(2, baseHosts + Math.max(stormBuffer, 1));
      }
    }

    const poolsByHosts = hosts > 0 ? Math.ceil(hosts / MAX_HOSTS_PER_POOL) : 0;
    const poolsBySessions = peakConcurrentUsers > 0 ? Math.ceil(peakConcurrentUsers / MAX_CONCURRENT_SESSIONS_PER_POOL) : 0;
    const poolsRequired = Math.max(poolsByHosts, poolsBySessions);
    const stampsByHosts = hosts > 0 ? Math.ceil(hosts / MAX_HOSTS_PER_STAMP) : 0;
    const stampsByUsers = userCount > 0 ? Math.ceil(userCount / MAX_USERS_PER_STAMP) : 0;
    const stampsRequired = Math.max(stampsByHosts, stampsByUsers);

    return {
      valid: true,
      sku,
      vcpu,
      memoryGiB: memoryGib,
      usableRamGiB: roundUsd(memoryGib - osOverheadGib),
      quotaFamily: skuSpec.quotaFamily || 'unknown',
      gpuCount,
      gridIncludedMaxUsers,
      caps,
      maxSessions,
      boundBy,
      densityBasis,
      deploymentProfile,
      baseHosts,
      stormBuffer,
      hosts,
      totalVcpu: hosts * vcpu,
      sharding: {
        maxHostsPerPool: MAX_HOSTS_PER_POOL,
        maxConcurrentSessionsPerPool: MAX_CONCURRENT_SESSIONS_PER_POOL,
        maxHostsPerStamp: MAX_HOSTS_PER_STAMP,
        maxUsersPerStamp: MAX_USERS_PER_STAMP,
        poolsRequired,
        stampsRequired,
        exceedsPoolHostCap: hosts > MAX_HOSTS_PER_POOL,
        exceedsPoolSessionCap: peakConcurrentUsers > MAX_CONCURRENT_SESSIONS_PER_POOL,
        exceedsStampCap: (hosts > MAX_HOSTS_PER_STAMP) || (userCount > MAX_USERS_PER_STAMP)
      }
    };
  }

  function sizeProfileStorage({
    userCount,
    peakConcurrentUsers,
    profileP95GiB,
    steadyIopsP95,
    stormIopsP95,
    shareCapGiB = FILES_V1_MAX_POOL_GIB,
    stormArrivalFactor = 1.0
  }) {
    if (userCount < 0 || peakConcurrentUsers < 0) throw new RangeError('userCount and peakConcurrentUsers must be >= 0');
    if (profileP95GiB < 0 || steadyIopsP95 < 0 || stormIopsP95 < 0) throw new RangeError('profileP95GiB, steadyIopsP95, and stormIopsP95 must be >= 0');
    if (shareCapGiB <= 0) throw new RangeError('shareCapGiB must be > 0');
    if (typeof stormArrivalFactor !== 'number' || !Number.isFinite(stormArrivalFactor) || !(stormArrivalFactor > 0.0 && stormArrivalFactor <= 1.0)) {
      throw new RangeError('stormArrivalFactor must be in (0, 1]');
    }

    const requiredGiB = Math.ceil(userCount * profileP95GiB * PROFILE_PACKING_FACTOR);
    const shareCount = requiredGiB > 0 ? Math.ceil(requiredGiB / shareCapGiB) : 0;
    const peakStormIops = Math.ceil(peakConcurrentUsers * stormIopsP95 * stormArrivalFactor);
    const monthlyAvgIops = peakConcurrentUsers * (0.75 * steadyIopsP95 + 0.25 * stormIopsP95);

    return {
      requiredGiB,
      packingFactorApplied: PROFILE_PACKING_FACTOR,
      shareCount,
      shareCapGiB,
      peakStormIops,
      monthlyAvgIops: roundUsd(monthlyAvgIops)
    };
  }

  function evalFilesV1(requiredGiB, peakStormIops, tierData) {
    if (!tierData || typeof tierData !== 'object') {
      return { tier: 'filesPremiumV1', feasible: false, status: 'unavailable', monthlyCostUsd: null };
    }
    const [gibRate, err] = Object.prototype.hasOwnProperty.call(tierData, 'gibMonthUsd')
      ? resolveMeter(tierData.gibMonthUsd)
      : [null, 'unavailable'];
    if (gibRate === null) {
      return { tier: 'filesPremiumV1', feasible: false, status: err || 'unavailable', monthlyCostUsd: null };
    }
    const minGiB = Math.trunc(Number(tierData.minGiB !== undefined ? tierData.minGiB : FILES_V1_MIN_GIB));
    const maxShareIops = Math.trunc(Number(tierData.maxShareIops !== undefined ? tierData.maxShareIops : FILES_V1_MAX_SHARE_IOPS));
    const packIops = Math.trunc(Number(tierData.packIops !== undefined ? tierData.packIops : FILES_V1_PACK_IOPS));
    const maxPoolGiB = Math.trunc(Number(tierData.maxPoolGiB !== undefined ? tierData.maxPoolGiB : FILES_V1_MAX_POOL_GIB));

    const baseGiB = Math.max(requiredGiB, minGiB);
    const sharesByCap = requiredGiB > 0 ? Math.ceil(baseGiB / maxPoolGiB) : 1;
    const sharesByIops = peakStormIops > 0 ? Math.ceil(peakStormIops / packIops) : 1;
    const sharesRequired = Math.max(1, sharesByCap, sharesByIops);
    const billableGiB = Math.max(requiredGiB, sharesRequired * minGiB);
    const floorGiB = Math.max(0, billableGiB - requiredGiB);

    const monthlyCost = roundUsd(decMul(billableGiB, gibRate));
    const floorDelta = roundUsd(decMul(floorGiB, gibRate));
    return {
      tier: 'filesPremiumV1',
      feasible: true,
      status: 'priced',
      billableGiB,
      minGiB,
      floorDeltaUsd: floorDelta,
      maxIops: sharesRequired * maxShareIops,
      packIopsCeiling: sharesRequired * packIops,
      sharesRequired,
      monthlyCostUsd: monthlyCost
    };
  }

  function evalFilesV2(
    tierName,
    requiredGiB,
    peakStormIops,
    monthlyAvgIops,
    tierData,
    { maxShareIops, maxThroughputMibps, throughputMibps, hoursPerMonth, allowSharding = true, smbMetadataCaching = null }
  ) {
    if (!tierData || typeof tierData !== 'object') {
      return { tier: tierName, feasible: false, status: 'unavailable', monthlyCostUsd: null };
    }
    const [gibHr, e1] = Object.prototype.hasOwnProperty.call(tierData, 'gibHourUsd') ? resolveMeter(tierData.gibHourUsd) : [null, 'unavailable'];
    const [iopsHr, e2] = Object.prototype.hasOwnProperty.call(tierData, 'iopsHourUsd') ? resolveMeter(tierData.iopsHourUsd) : [null, 'unavailable'];
    const [tpHr, e3] = Object.prototype.hasOwnProperty.call(tierData, 'throughputMibpsHourUsd') ? resolveMeter(tierData.throughputMibpsHourUsd) : [null, 'unavailable'];
    if (gibHr === null || iopsHr === null || tpHr === null) {
      return { tier: tierName, feasible: false, status: e1 || e2 || e3 || 'unavailable', monthlyCostUsd: null };
    }
    const minGiB = Math.trunc(Number(tierData.minGiB !== undefined ? tierData.minGiB : FILES_V2_MIN_GIB));
    const maxPoolGiB = Math.trunc(Number(tierData.maxPoolGiB !== undefined ? tierData.maxPoolGiB : FILES_V2_MAX_SHARE_GIB));
    const tierKind = String(tierName).toLowerCase().includes('hdd') ? 'hdd' : 'ssd';
    const minIops = tierKind === 'hdd' ? FILES_V2_HDD_MIN_IOPS : FILES_V2_SSD_MIN_IOPS;
    const minTp = tierKind === 'hdd' ? FILES_V2_HDD_MIN_THROUGHPUT_MIBPS : FILES_V2_SSD_MIN_THROUGHPUT_MIBPS;
    const throughputPriorApplied = throughputMibps === null || throughputMibps === undefined;
    const reqTp = throughputPriorApplied
      ? roundUsd(Math.max(60.0, (peakStormIops * 16.0) / 1024.0))
      : Number(throughputMibps);

    let sharesRequired;
    if (!allowSharding) {
      if (peakStormIops > maxShareIops) {
        return {
          tier: tierName,
          feasible: false,
          status: 'iops-ceiling-exceeded',
          reason: `peak_storm_iops (${peakStormIops}) > ceiling (${maxShareIops})`,
          maxIops: maxShareIops,
          monthlyCostUsd: null
        };
      }
      if (maxThroughputMibps !== null && reqTp > maxThroughputMibps) {
        return {
          tier: tierName,
          feasible: false,
          status: 'throughput-ceiling-exceeded',
          reason: `throughput_mibps (${reqTp}) > ceiling (${maxThroughputMibps})`,
          maxIops: maxShareIops,
          monthlyCostUsd: null
        };
      }
      sharesRequired = 1;
    } else {
      const sharesByCap = requiredGiB > 0 ? Math.ceil(Math.max(requiredGiB, minGiB) / maxPoolGiB) : 1;
      const sharesByIops = peakStormIops > 0 ? Math.ceil(peakStormIops / maxShareIops) : 1;
      const sharesByTp = (maxThroughputMibps !== null && reqTp > 0) ? Math.ceil(reqTp / maxThroughputMibps) : 1;
      sharesRequired = Math.max(1, sharesByCap, sharesByIops, sharesByTp);
    }

    const iopsPerShare = Math.max(minIops, Math.ceil(peakStormIops / sharesRequired));
    const tpPerShare = Math.max(minTp, Math.ceil(reqTp / sharesRequired));
    const guardrailGiBPerShare = filesV2GuardrailMinGib(tierKind, iopsPerShare, tpPerShare, { minGiB });
    const billableGiB = Math.max(requiredGiB, sharesRequired * guardrailGiBPerShare);
    const floorGiB = Math.max(0, billableGiB - requiredGiB);
    const hrs = parseDecimal(hoursPerMonth);

    const provisionedIops = Math.max(sharesRequired * minIops, Number(peakStormIops));
    const provisionedTp = Math.max(sharesRequired * minTp, reqTp);

    const freeIops = sharesRequired * Number(tierData.freeIopsBase || 0) + Number(tierData.freeIopsPerGiB || 0) * billableGiB;
    const billableIops = Math.max(0.0, provisionedIops - freeIops);

    const freeTp = sharesRequired * Number(tierData.freeThroughputBaseMibps || 0) + Number(tierData.freeThroughputPerGiBMibps || 0) * billableGiB;
    const billableTp = Math.max(0.0, provisionedTp - freeTp);

    const capUsd = decMul(decMul(billableGiB, gibHr), hrs);
    const iopsUsd = decMul(decMul(billableIops, iopsHr), hrs);
    const tpUsd = decMul(decMul(billableTp, tpHr), hrs);
    const floorDelta = roundUsd(decMul(decMul(floorGiB, gibHr), hrs));

    void smbMetadataCaching;
    return {
      tier: tierName,
      feasible: true,
      status: 'priced',
      billableGiB,
      minGiB,
      floorDeltaUsd: floorDelta,
      maxIops: sharesRequired * maxShareIops,
      sharesRequired,
      hoursPerMonthBasis: hoursPerMonth,
      monthlyCostUsd: roundUsd(decAdd(decAdd(capUsd, iopsUsd), tpUsd))
    };
  }

  function isHourlyMeter(meterObj) {
    return Boolean(
      meterObj && typeof meterObj === 'object'
      && (meterObj.priceSemantics === 'hourly' || meterObj.billingUnit === 'perHour')
    );
  }

  function evalAnf(requiredGiB, anfData, { anfTier = 'standard', preferFederalAnfFloor = false, hoursPerMonth = HOURS_PER_MONTH } = {}) {
    if (!anfData || typeof anfData !== 'object' || !Object.prototype.hasOwnProperty.call(anfData, anfTier)) {
      return { tier: `anf:${anfTier}`, feasible: false, status: 'unavailable', monthlyCostUsd: null };
    }
    const meterObj = anfData[anfTier];
    const [gibRate, err] = resolveMeter(meterObj);
    if (gibRate === null) {
      return { tier: `anf:${anfTier}`, feasible: false, status: err || 'unavailable', monthlyCostUsd: null };
    }
    const hourly = isHourlyMeter(meterObj);
    const monthlyGibRate = hourly ? decMul(gibRate, hoursPerMonth) : parseDecimal(gibRate);
    const learnMinTib = Math.trunc(Number(anfData.learnMinPoolTiB !== undefined ? anfData.learnMinPoolTiB : ANF_LEARN_MIN_POOL_TIB));
    const fedMinTib = Math.trunc(Number(anfData.federalAvdTemplateFloorTiB !== undefined ? anfData.federalAvdTemplateFloorTiB : ANF_FEDERAL_AVD_TEMPLATE_FLOOR_TIB));
    const minGiB = (preferFederalAnfFloor ? fedMinTib : learnMinTib) * GIB_PER_TIB;
    const billableGiB = Math.max(requiredGiB, minGiB);
    const floorGiB = Math.max(0, billableGiB - requiredGiB);
    const outAnf = {
      tier: `anf:${anfTier}`,
      feasible: true,
      status: 'priced',
      billableGiB,
      minGiB,
      learnMinPoolTiB: learnMinTib,
      federalAvdTemplateFloorTiB: fedMinTib,
      floorDeltaUsd: roundUsd(decMul(floorGiB, monthlyGibRate)),
      maxIops: null,
      sharesRequired: 1,
      monthlyCostUsd: roundUsd(decMul(billableGiB, monthlyGibRate))
    };
    if (hourly) {
      outAnf.hoursPerMonthBasis = hoursPerMonth;
    }
    return outAnf;
  }

  function selectStorageTier(
    requiredGiB,
    peakStormIops,
    monthlyAvgIops,
    regionProfileStorage,
    {
      throughputMibps = null,
      redundancy = 'LRS',
      preferFederalAnfFloor = false,
      hoursPerMonth = HOURS_PER_MONTH,
      smbMetadataCaching = false,
      allowSharding = true
    } = {}
  ) {
    const suffix = String(redundancy || 'LRS').toUpperCase() === 'ZRS' ? 'Zrs' : 'Lrs';
    const ps = regionProfileStorage || {};
    const ssdIopsCeiling = smbMetadataCaching ? FILES_V2_SSD_MAX_IOPS : FILES_V2_SSD_UNCACHED_META_IOPS;
    const candidates = [
      evalFilesV1(requiredGiB, peakStormIops, ps[`filesPremiumV1${suffix}`]),
      evalFilesV2(
        'filesProvisionedV2Ssd',
        requiredGiB,
        peakStormIops,
        monthlyAvgIops,
        ps[`filesProvisionedV2Ssd${suffix}`],
        {
          maxShareIops: ssdIopsCeiling,
          maxThroughputMibps: FILES_V2_SSD_MAX_THROUGHPUT_MIBPS,
          throughputMibps,
          hoursPerMonth,
          allowSharding,
          smbMetadataCaching
        }
      ),
      evalFilesV2(
        'filesProvisionedV2Hdd',
        requiredGiB,
        peakStormIops,
        monthlyAvgIops,
        ps[`filesProvisionedV2Hdd${suffix}`],
        {
          maxShareIops: FILES_V2_HDD_MAX_IOPS,
          maxThroughputMibps: FILES_V2_HDD_MAX_THROUGHPUT_MIBPS,
          throughputMibps,
          hoursPerMonth,
          allowSharding
        }
      ),
      evalAnf(requiredGiB, ps.anf, { anfTier: 'standard', preferFederalAnfFloor, hoursPerMonth })
    ];

    const feasible = candidates.filter((c) => c.feasible && c.monthlyCostUsd !== null && c.monthlyCostUsd !== undefined);
    let selected = null;
    if (feasible.length > 0) {
      selected = feasible.reduce((best, c) => {
        if (c.monthlyCostUsd < best.monthlyCostUsd) return c;
        if (c.monthlyCostUsd > best.monthlyCostUsd) return best;
        return utf16Compare(c.tier, best.tier) < 0 ? c : best;
      }, feasible[0]);
    }

    return {
      selected,
      evaluatedTiers: candidates,
      bindingStormIops: peakStormIops,
      hoursPerMonthBasis: hoursPerMonth
    };
  }

  function selectOsDisk(
    skuSpec,
    cloudEnv,
    {
      isPooled = true,
      sessionHostConfigEnabled = false,
      osImageGiB = 128,
      preferredManagedSku = 'P10_LRS',
      gccTopology = 'gcc-fedramp'
    } = {}
  ) {
    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const isUsGov = mapping.pricingCloudKey === 'usgov' || mapping.cloudEnvironment !== 'commercial';
    const tempGiB = Math.trunc(Number(skuSpec.tempDiskGiB || 0));
    const cacheGiB = Math.trunc(Number(skuSpec.cacheDiskGiB || 0));
    const fits = Math.max(tempGiB, cacheGiB) >= osImageGiB;
    const eligible = Boolean(skuSpec.ephemeralOsEligible);

    if (!isUsGov && isPooled && sessionHostConfigEnabled && eligible && fits) {
      return {
        diskType: 'ephemeral',
        sku: 'Ephemeral',
        osImageGiB,
        persistent24x7Billing: false,
        notes: 'Ephemeral VMs delete/re-image rather than stop-deallocate; disclose automatedHostPool.bicep CMK/HSM and KeepOne orphan-host billing.'
      };
    }

    return {
      diskType: 'managed',
      sku: preferredManagedSku,
      osImageGiB,
      persistent24x7Billing: true,
      ephemeralRejectedReason: isUsGov
        ? 'usgov-unsupported'
        : !isPooled
          ? 'not-pooled'
          : !sessionHostConfigEnabled
            ? 'session-host-config-disabled'
            : !eligible
              ? 'sku-ineligible'
              : 'disk-does-not-fit'
    };
  }

  function aggregateRegionalQuota(demands, quotaLimits = null) {
    const totals = new Map();
    for (const entry of demands || []) {
      const sub = String(entry.subscription || 'default');
      const reg = String(entry.region || 'unknown');
      const fam = String(entry.quotaFamily || 'unknown');
      const keyStr = JSON.stringify([sub, reg, fam]);
      const prev = totals.get(keyStr);
      const vcpu = Math.trunc(Number(entry.vcpu || 0));
      if (prev) prev.vcpu += vcpu;
      else totals.set(keyStr, { tuple: [sub, reg, fam], vcpu });
    }
    if (totals.size === 0) {
      return { regionalCapacityStatus: 'unknown', families: [] };
    }
    const keys = Array.from(totals.values()).sort((a, b) => {
      for (let i = 0; i < 3; i++) {
        const cmp = utf16Compare(a.tuple[i], b.tuple[i]);
        if (cmp !== 0) return cmp;
      }
      return 0;
    });
    const breakdown = [];
    let worstRank = 0;
    const rankToStatus = ['available', 'constrained', 'quota-exceeded', 'unknown'];

    for (const item of keys) {
      const [sub, reg, fam] = item.tuple;
      const needed = item.vcpu;
      let limitInfo = null;
      if (quotaLimits) {
        const compositeKey = `${sub}:${reg}:${fam}`;
        limitInfo = quotaLimits[compositeKey] || quotaLimits[fam] || null;
      }
      let status;
      let rank;
      let remaining = null;
      let limitVal = null;
      let usedVal = null;
      if (!limitInfo || !Object.prototype.hasOwnProperty.call(limitInfo, 'limit')) {
        status = 'unknown';
        rank = 3;
      } else {
        limitVal = Math.trunc(Number(limitInfo.limit));
        usedVal = Math.trunc(Number(limitInfo.used || 0));
        const totalProj = usedVal + needed;
        remaining = limitVal - totalProj;
        if (totalProj > limitVal) {
          status = 'quota-exceeded';
          rank = 2;
        } else if (limitVal > 0 && (totalProj / limitVal) >= 0.85) {
          status = 'constrained';
          rank = 1;
        } else {
          status = 'available';
          rank = 0;
        }
      }
      worstRank = Math.max(worstRank, rank);
      breakdown.push({
        subscription: sub,
        region: reg,
        quotaFamily: fam,
        requestedVcpu: needed,
        usedVcpu: usedVal,
        limitVcpu: limitVal,
        remainingVcpu: remaining,
        status
      });
    }

    return {
      regionalCapacityStatus: rankToStatus[worstRank],
      families: breakdown
    };
  }

  // ---------------------------------------------------------------------------
  // 4. UX Safety Gate & 730-Hour Autoscale Simulator
  // ---------------------------------------------------------------------------

  function evaluateUxGate({
    logonDurationP95Seconds = null,
    inputDelayP95Ms = null,
    projectedSessionsPerHost = null,
    memP99GiBPerUser = null,
    hostMemoryGiB = null,
    osOverheadGiB = 3.0,
    observedHostRamP99Pct = null,
    cpuP95CoresPerUser = null,
    hostVcpu = null,
    observedHostCpuP95Pct = null,
    peakStormIops = null,
    targetStorageMaxIops = null,
    measurementGatePassed = null
  } = {}) {
    const reasons = [];
    let projectedRamUtilPct = null;
    let projectedCpuUtilPct = null;
    let stormIopsUtilPct = null;

    if (logonDurationP95Seconds !== null && logonDurationP95Seconds !== undefined && logonDurationP95Seconds > LOGON_P95_THRESHOLD_SEC) {
      reasons.push('logon-hot');
    }
    if (inputDelayP95Ms !== null && inputDelayP95Ms !== undefined && inputDelayP95Ms > INPUT_DELAY_P95_THRESHOLD_MS) {
      reasons.push('input-delay-hot');
    }

    let ramTight = false;
    if (
      projectedSessionsPerHost !== null && projectedSessionsPerHost !== undefined &&
      memP99GiBPerUser !== null && memP99GiBPerUser !== undefined &&
      hostMemoryGiB !== null && hostMemoryGiB !== undefined
    ) {
      const usableRam = hostMemoryGiB - osOverheadGiB;
      if (usableRam <= 0) {
        ramTight = true;
        projectedRamUtilPct = 100.0;
      } else {
        const ramRatio = (projectedSessionsPerHost * memP99GiBPerUser) / usableRam;
        projectedRamUtilPct = roundUsd(ramRatio * 100.0);
        if (ramRatio > AGGREGATE_RAM_UTIL_THRESHOLD) ramTight = true;
      }
    }
    if (observedHostRamP99Pct !== null && observedHostRamP99Pct !== undefined && observedHostRamP99Pct > (AGGREGATE_RAM_UTIL_THRESHOLD * 100.0)) {
      ramTight = true;
    }
    if (ramTight) reasons.push('memory-tight');

    let cpuTight = false;
    if (
      projectedSessionsPerHost !== null && projectedSessionsPerHost !== undefined &&
      cpuP95CoresPerUser !== null && cpuP95CoresPerUser !== undefined &&
      hostVcpu !== null && hostVcpu !== undefined
    ) {
      if (hostVcpu <= 0) {
        cpuTight = true;
        projectedCpuUtilPct = 100.0;
      } else {
        const cpuRatio = (projectedSessionsPerHost * cpuP95CoresPerUser) / hostVcpu;
        projectedCpuUtilPct = roundUsd(cpuRatio * 100.0);
        if (cpuRatio > AGGREGATE_CPU_UTIL_THRESHOLD) cpuTight = true;
      }
    }
    if (observedHostCpuP95Pct !== null && observedHostCpuP95Pct !== undefined && observedHostCpuP95Pct > (AGGREGATE_CPU_UTIL_THRESHOLD * 100.0)) {
      cpuTight = true;
    }
    if (cpuTight) reasons.push('cpu-tight');

    if (peakStormIops !== null && peakStormIops !== undefined && targetStorageMaxIops !== null && targetStorageMaxIops !== undefined) {
      if (targetStorageMaxIops <= 0) {
        stormIopsUtilPct = 100.0;
        reasons.push('storage-storm-clip');
      } else {
        const iopsRatio = peakStormIops / targetStorageMaxIops;
        stormIopsUtilPct = roundUsd(iopsRatio * 100.0);
        if (iopsRatio > STORM_IOPS_UTIL_THRESHOLD) reasons.push('storage-storm-clip');
      }
    }

    if (measurementGatePassed === false) {
      reasons.push('insufficient-telemetry');
    }

    const blocked = reasons.length > 0;
    return {
      uxGateBlocked: blocked,
      uxBlockReasons: reasons,
      remediationActions: reasons.map((r) => UX_REMEDIATIONS[r]),
      downsizeStatus: blocked ? 'deferred-pending-ux-fix' : 'allowed',
      projectedRamUtilPct,
      projectedCpuUtilPct,
      stormIopsUtilPct
    };
  }

  function clampInt(val, lo, hi) {
    return Math.max(lo, Math.min(hi, val));
  }

  function simulateAutoscaleSchedule(
    userCount,
    maxSessions,
    totalHosts,
    {
      businessDays = 22,
      hourlyConcurrency = null,
      minActiveHosts = 1,
      minActiveHostsOffhours = null,
      rampUpLeadHour = false,
      drainBufferHosts = 0,
      patchingHostHours = 0.0,
      isPersonal = false,
      startVmOnConnect = false
    } = {}
  ) {
    if (typeof businessDays === 'boolean' || !Number.isInteger(businessDays)) {
      throw new TypeError('businessDays must be an integer');
    }
    if (businessDays < 0 || (businessDays * 24) > HOURS_PER_MONTH) {
      throw new RangeError(`businessDays=${businessDays} invalid: must satisfy 0 <= businessDays * 24 <= ${HOURS_PER_MONTH}`);
    }
    if (userCount < 0 || totalHosts < 0 || maxSessions < 1) {
      throw new RangeError('userCount and totalHosts must be >= 0; maxSessions must be >= 1');
    }
    if (minActiveHosts < 0 || drainBufferHosts < 0 || patchingHostHours < 0) {
      throw new RangeError('minActiveHosts, drainBufferHosts, and patchingHostHours must be >= 0');
    }

    let curve;
    let scheduleSource;
    if (hourlyConcurrency === null || hourlyConcurrency === undefined) {
      curve = [...DEFAULT_HOURLY_CONCURRENCY_24];
      scheduleSource = 'tier1-default-shift-curve';
    } else {
      if (!Array.isArray(hourlyConcurrency) || hourlyConcurrency.length !== 24) {
        throw new RangeError(`hourlyConcurrency must have length 24, got ${hourlyConcurrency && hourlyConcurrency.length}`);
      }
      curve = hourlyConcurrency.map((frac, idx) => {
        if (typeof frac === 'boolean' || typeof frac !== 'number' || !Number.isFinite(frac) || frac < 0.0 || frac > 1.0) {
          throw new RangeError(`hourlyConcurrency[${idx}] must be in [0.0, 1.0]`);
        }
        return frac;
      });
      scheduleSource = 'hourly-concurrency-24';
    }

    const effMinActive = clampInt(minActiveHosts, 0, totalHosts);
    const effMinOffhours = (minActiveHostsOffhours === null || minActiveHostsOffhours === undefined)
      ? effMinActive
      : clampInt(minActiveHostsOffhours, 0, totalHosts);

    const offHoursMonth = HOURS_PER_MONTH - (businessDays * 24);
    const totalHostHours = totalHosts * HOURS_PER_MONTH;

    if (isPersonal && !startVmOnConnect) {
      const activeHostHours = totalHostHours;
      const deallocatedHostHours = 0.0;
      const activeHoursPerUser = userCount > 0 ? HOURS_PER_MONTH : 0.0;
      const dutyCyclePct = totalHostHours > 0 ? 100.0 : 0.0;
      return {
        totalHostHours: roundUsd(totalHostHours),
        activeHostHours: roundUsd(activeHostHours),
        deallocatedHostHours: roundUsd(deallocatedHostHours),
        autoscaleDutyCyclePct: roundUsd(dutyCyclePct),
        activeHoursPerUserMonth: roundUsd(activeHoursPerUser),
        offHoursMonth,
        businessDays,
        scheduleSource: 'personal-always-on',
        minActiveHosts: totalHosts,
        minActiveHostsOffhours: totalHosts
      };
    }

    const effectiveCurve = [...curve];
    if (rampUpLeadHour) {
      for (let h = 1; h < 24; h++) {
        if (curve[h] > 0.0 && curve[h - 1] === 0.0) {
          effectiveCurve[h - 1] = Math.max(effectiveCurve[h - 1], curve[h]);
        }
      }
    }

    let bizDayHostHours = 0;
    let bizDayUserHours = 0.0;
    for (let h = 0; h < 24; h++) {
      const activeUsersH = Math.ceil(userCount * effectiveCurve[h]);
      bizDayUserHours += activeUsersH;
      const rawHostsH = isPersonal
        ? activeUsersH
        : (activeUsersH > 0 ? Math.ceil(activeUsersH / maxSessions) : 0);
      const drainH = activeUsersH > 0 ? drainBufferHosts : 0;
      const hostsH = clampInt(rawHostsH + drainH, effMinActive, totalHosts);
      bizDayHostHours += hostsH;
    }

    const sumBizHours = bizDayHostHours * businessDays;
    const offHoursHostHours = offHoursMonth * effMinOffhours;
    const rawActive = sumBizHours + offHoursHostHours + Number(patchingHostHours);
    const activeHostHours = Math.min(totalHostHours, rawActive);
    const deallocatedHostHours = Math.max(0.0, totalHostHours - activeHostHours);
    const dutyCyclePct = totalHostHours > 0 ? (activeHostHours / totalHostHours) * 100.0 : 0.0;
    const activeHoursPerUser = userCount > 0 ? (bizDayUserHours * businessDays) / userCount : 0.0;

    return {
      totalHostHours: roundUsd(totalHostHours),
      activeHostHours: roundUsd(activeHostHours),
      deallocatedHostHours: roundUsd(deallocatedHostHours),
      autoscaleDutyCyclePct: roundUsd(dutyCyclePct),
      activeHoursPerUserMonth: roundUsd(activeHoursPerUser),
      offHoursMonth,
      businessDays,
      scheduleSource,
      minActiveHosts: effMinActive,
      minActiveHostsOffhours: effMinOffhours
    };
  }

  // ---------------------------------------------------------------------------
  // 5. Layered TCO, 5-Model Commitment Math, FOR Presets & Unit-Hour Metric
  // ---------------------------------------------------------------------------

  function computeFiveModels(
    vmSpec,
    totalHosts,
    activeHostHours,
    {
      ahubEligibleAttested = false,
      minActiveHosts = 0,
      hoursPerMonth = HOURS_PER_MONTH_ANNUALIZED
    } = {}
  ) {
    const [ahbVal, ahbStatus] = Object.prototype.hasOwnProperty.call(vmSpec, 'ahbHourly')
      ? resolveMeter(vmSpec.ahbHourly)
      : [null, 'unavailable'];
    const [winVal, winStatus] = Object.prototype.hasOwnProperty.call(vmSpec, 'windowsPaygHourly')
      ? resolveMeter(vmSpec.windowsPaygHourly)
      : [null, 'unavailable'];

    const computeMeterName = ahubEligibleAttested ? 'ahbHourly' : 'windowsPaygHourly';
    const activePaygHourly = ahubEligibleAttested ? ahbVal : winVal;
    const activePaygStatus = ahubEligibleAttested ? ahbStatus : winStatus;

    const totalHostHours = totalHosts * hoursPerMonth;
    const dutyCyclePct = totalHostHours > 0 ? (activeHostHours / totalHostHours) * 100.0 : 0.0;

    if (activePaygHourly === null) {
      const unavailableRow = {
        status: activePaygStatus || 'unavailable',
        reason: `missing-${computeMeterName}`,
        monthlyUsd: null,
        annualUsd: null
      };
      return {
        computeMeterName,
        ahubEligibleAttested,
        autoscaleDutyCyclePct: roundUsd(dutyCyclePct),
        models: {
          payg: { ...unavailableRow },
          sp1y: { ...unavailableRow },
          sp3y: { ...unavailableRow },
          ri1y: { ...unavailableRow },
          ri3y: { ...unavailableRow }
        }
      };
    }

    const paygMonthly = roundUsd(decMul(activeHostHours, activePaygHourly));
    const models = {
      payg: {
        status: 'priced',
        computeMeterName,
        effectiveHourlyUsd: roundUnitHour(activePaygHourly),
        monthlyUsd: paygMonthly,
        annualUsd: roundUsd(decMul(paygMonthly, 12))
      }
    };

    const windowsDelta = ahubEligibleAttested
      ? parseDecimal(0)
      : ((winVal !== null && ahbVal !== null) ? decSub(winVal, ahbVal) : null);

    const buildCommitmentRow = (meterKey, riYears = null) => {
      if (!Object.prototype.hasOwnProperty.call(vmSpec, meterKey)) {
        return { status: 'unavailable', reason: `missing-${meterKey}`, monthlyUsd: null, annualUsd: null };
      }
      const [rawVal, rawStatus] = resolveMeter(vmSpec[meterKey]);
      if (rawVal === null) {
        return {
          status: rawStatus || 'unavailable',
          reason: `${meterKey}-${rawStatus}`,
          monthlyUsd: null,
          annualUsd: null
        };
      }
      if (!ahubEligibleAttested && windowsDelta === null) {
        return {
          status: ahbStatus || 'unavailable',
          reason: 'missing-ahbHourly-for-windows-delta',
          monthlyUsd: null,
          annualUsd: null
        };
      }
      if (!ahubEligibleAttested && windowsDelta.c < 0n) {
        return {
          status: 'unavailable',
          reason: 'rate-inversion',
          monthlyUsd: null,
          annualUsd: null
        };
      }

      const commitmentHourly = riYears !== null ? riHourlyFromTotal(rawVal, riYears) : rawVal;
      const commDec = parseDecimal(commitmentHourly);
      const commitmentBase = decMul(decMul(totalHosts, hoursPerMonth), commDec);
      const deltaCharge = ahubEligibleAttested
        ? parseDecimal(0)
        : decMul(windowsDelta, activeHostHours);
      const monthly = roundUsd(decAdd(commitmentBase, deltaCharge));

      let breakEvenPct = null;
      let riTrap = false;
      if (ahbVal !== null && ahbVal > 0) {
        breakEvenPct = roundUsd(decDivNumber(decMul(commDec, 100), ahbVal));
        riTrap = dutyCyclePct < breakEvenPct;
      }

      const floorHours = decMul(minActiveHosts, hoursPerMonth);
      const activeHoursDec = parseDecimal(activeHostHours);
      const floorActiveHours = decSub(activeHoursDec, floorHours).c < 0n ? activeHoursDec : floorHours;
      const partialWindowsDelta = ahubEligibleAttested
        ? parseDecimal(0)
        : decMul(windowsDelta, floorActiveHours);
      const partialBase = decAdd(decMul(floorHours, commDec), partialWindowsDelta);
      const diffBurst = decSub(activeHoursDec, floorHours);
      const burstHours = diffBurst.c > 0n ? diffBurst : parseDecimal(0);
      const partialBurst = decMul(burstHours, activePaygHourly);
      const partialMonthly = roundUsd(decAdd(partialBase, partialBurst));

      return {
        status: 'priced',
        computeMeterName,
        commitmentHourlyUsd: roundUnitHour(commitmentHourly),
        monthlyUsd: monthly,
        annualUsd: roundUsd(decMul(monthly, 12)),
        breakEvenUtilizationPct: breakEvenPct,
        riTrapDetected: riTrap,
        partialMinActiveCommitmentMonthlyUsd: partialMonthly
      };
    };

    models.sp1y = buildCommitmentRow('sp1yHourly');
    models.sp3y = buildCommitmentRow('sp3yHourly');
    models.ri1y = buildCommitmentRow('ri1yTotal', 1);
    models.ri3y = buildCommitmentRow('ri3yTotal', 3);

    return {
      computeMeterName,
      ahubEligibleAttested,
      autoscaleDutyCyclePct: roundUsd(dutyCyclePct),
      models
    };
  }

  function resolveStandingMeter(ns, key, missing) {
    if (!Object.prototype.hasOwnProperty.call(ns, key)) {
      missing.push(key);
      return null;
    }
    const [val] = resolveMeter(ns[key]);
    if (val === null) {
      missing.push(key);
      return null;
    }
    return parseDecimal(val);
  }

  function computeForStandingLandingZone(
    preset,
    regionData,
    {
      totalEstateHosts = 0,
      activeHostHours = null,
      isReusedWorkspace = false,
      defaultRouting = 'default',
      anfFloorGiB = 4 * GIB_PER_TIB,
      allocatedAnfGiB = 0,
      hoursPerMonth = HOURS_PER_MONTH_ANNUALIZED
    } = {}
  ) {
    if (!FOR_PRESETS.includes(preset)) {
      throw new RangeError(`Unsupported FOR preset: ${String(preset)}`);
    }
    const baseOut = {
      preset,
      scope: 'landing-zone-estate',
      isReusedWorkspace,
      nonApplesToApplesVsW365: preset === 'none'
    };

    if (preset === 'none') {
      return { ...baseOut, status: 'priced', monthlyUsd: 0.0, components: {}, missingMeters: [] };
    }
    if (preset === 'nz_clean') {
      return {
        ...baseOut,
        status: 'priced',
        monthlyUsd: 1.70,
        components: { entraMinimalStanding: 1.70 },
        missingMeters: []
      };
    }
    if (preset === 'nz_clean_with_jit_dr') {
      return {
        ...baseOut,
        status: 'priced',
        monthlyUsd: 6.70,
        components: { entraMinimalStanding: 1.70, jitRecoveryBaseline: 5.00 },
        missingMeters: []
      };
    }

    const ns = (regionData && typeof regionData === 'object' && regionData.networkAndStanding) ? regionData.networkAndStanding : {};
    const hrs = parseDecimal(hoursPerMonth);
    const nodeHours = parseDecimal(activeHostHours !== null && activeHostHours !== undefined ? activeHostHours : totalEstateHosts * hoursPerMonth);
    const missing = [];
    const components = {};
    const laGrant = isReusedWorkspace ? 0 : 5;

    if (preset === 'nz_leaked') {
      const peHr = resolveStandingMeter(ns, 'privateEndpointHourly', missing);
      const natHr = resolveStandingMeter(ns, 'natGatewayHourly', missing);
      const pipHr = resolveStandingMeter(ns, 'publicIpStaticHourly', missing);
      const laGb = resolveStandingMeter(ns, 'logAnalyticsIngestionPerGb', missing);
      if (missing.length) {
        return { ...baseOut, status: 'unavailable', monthlyUsd: null, components: {}, missingMeters: missing };
      }
      const peCost = decMul(decMul(4, hrs), peHr);
      const natCost = decMul(hrs, natHr);
      const pipCost = decMul(hrs, pipHr);
      const billableGb = Math.max(0, 15 - laGrant);
      const logCost = decMul(billableGb, laGb);
      const fixedMisc = parseDecimal('1.70');
      components.privateEndpoints = roundUsd(peCost);
      components.natGateway = roundUsd(natCost);
      components.publicIpStatic = roundUsd(pipCost);
      components.logAnalytics = roundUsd(logCost);
      components.fixedMiscBase = roundUsd(fixedMisc);
      const totalDec = decAdd(decAdd(decAdd(peCost, natCost), decAdd(pipCost, logCost)), fixedMisc);
      return {
        ...baseOut,
        status: 'priced',
        sentinelIncluded: false,
        fixedMiscMonthlyUsd: roundUsd(fixedMisc),
        monthlyUsd: roundUsd(totalDec),
        billableLogGb: billableGb,
        components,
        missingMeters: []
      };
    }

    const fwKey = preset === 'ent_full_q4_e5_anf' ? 'firewallPremiumHourly' : 'firewallStandardHourly';
    const fwHr = resolveStandingMeter(ns, fwKey, missing);
    const peHr = resolveStandingMeter(ns, 'privateEndpointHourly', missing);
    const dnsMo = resolveStandingMeter(ns, 'privateDnsZoneMonthly', missing);
    const bastionHr = resolveStandingMeter(ns, 'bastionStandardHourly', missing);
    const laGb = resolveStandingMeter(ns, 'logAnalyticsIngestionPerGb', missing);
    const sentGb = resolveStandingMeter(ns, 'sentinelIngestionPerGb', missing);

    let defHr = null;
    if (preset === 'ent_std_q3_floor') {
      defHr = resolveStandingMeter(ns, 'defenderForServersHourly', missing);
    } else {
      defHr = resolveStandingMeter(ns, 'defenderForServersP2MdatpHourly', missing);
    }

    let natHr = null;
    let pipHr = null;
    if (defaultRouting === 'nat') {
      natHr = resolveStandingMeter(ns, 'natGatewayHourly', missing);
      pipHr = resolveStandingMeter(ns, 'publicIpStaticHourly', missing);
    }

    let anfGibRate = null;
    let anfIsHourly = false;
    if (preset === 'ent_full_q4_e5_anf') {
      const anfObj = (regionData && regionData.profileStorage && regionData.profileStorage.anf) || {};
      if (typeof anfObj === 'object' && Object.prototype.hasOwnProperty.call(anfObj, 'standard')) {
        const anfMeter = anfObj.standard;
        const [rateVal] = resolveMeter(anfMeter);
        if (rateVal === null) {
          missing.push('anf.standard');
        } else {
          anfGibRate = parseDecimal(rateVal);
          anfIsHourly = isHourlyMeter(anfMeter);
        }
      } else {
        missing.push('anf.standard');
      }
    }

    if (missing.length) {
      return { ...baseOut, status: 'unavailable', monthlyUsd: null, components: {}, missingMeters: missing };
    }

    const fwCost = decMul(hrs, fwHr);
    const peCost = decMul(decMul(5, hrs), peHr);
    const dnsCost = decMul(3, dnsMo);
    const bastionCost = decMul(hrs, bastionHr);
    const defCost = decMul(nodeHours, defHr);
    const billableGb = Math.max(0, totalEstateHosts - laGrant);
    const logCost = decMul(billableGb, decAdd(laGb, sentGb));

    components.firewall = roundUsd(fwCost);
    components.privateEndpoints = roundUsd(peCost);
    components.privateDnsZones = roundUsd(dnsCost);
    components.bastion = roundUsd(bastionCost);
    components.defenderForServers = roundUsd(defCost);
    components.logAnalyticsAndSentinel = roundUsd(logCost);
    let totalDec = decAdd(decAdd(decAdd(fwCost, peCost), decAdd(dnsCost, bastionCost)), decAdd(defCost, logCost));

    if (natHr !== null) {
      const natCost = decMul(hrs, natHr);
      components.natGateway = roundUsd(natCost);
      totalDec = decAdd(totalDec, natCost);
    }
    if (pipHr !== null) {
      const pipCost = decMul(hrs, pipHr);
      components.publicIpStatic = roundUsd(pipCost);
      totalDec = decAdd(totalDec, pipCost);
    }
    if (anfGibRate !== null) {
      const unusedAnfFloorGiB = Math.max(0, anfFloorGiB - Math.max(0, Math.trunc(Number(allocatedAnfGiB || 0))));
      const anfCost = anfIsHourly
        ? decMul(decMul(unusedAnfFloorGiB, anfGibRate), hrs)
        : decMul(unusedAnfFloorGiB, anfGibRate);
      components.anfPoolFloor = roundUsd(anfCost);
      totalDec = decAdd(totalDec, anfCost);
    }

    return {
      ...baseOut,
      status: 'priced',
      monthlyUsd: roundUsd(totalDec),
      billableLogGb: billableGb,
      components,
      missingMeters: []
    };
  }

  function computeLayerBStorage({
    osDiskSelection,
    totalHosts,
    osDisksMonthly,
    selectedStorageTier,
    backupMonthlyUsd = 0.0
  }) {
    let osDiskMonthly = null;
    let osDiskStatus = 'unavailable';
    if (osDiskSelection && osDiskSelection.diskType === 'ephemeral') {
      osDiskMonthly = 0.0;
      osDiskStatus = 'priced';
    } else {
      const sku = (osDiskSelection && osDiskSelection.sku) || 'P10_LRS';
      if (osDisksMonthly && Object.prototype.hasOwnProperty.call(osDisksMonthly, sku)) {
        const [diskRate, err] = resolveMeter(osDisksMonthly[sku]);
        if (diskRate === null) {
          osDiskMonthly = null;
          osDiskStatus = err || 'unavailable';
        } else {
          osDiskMonthly = roundUsd(decMul(totalHosts, diskRate));
          osDiskStatus = 'priced';
        }
      }
    }

    let profileMonthly = null;
    let profileFloor = 0.0;
    let profileStatus = 'unavailable';
    if (selectedStorageTier && selectedStorageTier.status === 'priced') {
      profileMonthly = roundUsd(selectedStorageTier.monthlyCostUsd);
      profileFloor = roundUsd(selectedStorageTier.floorDeltaUsd !== undefined ? selectedStorageTier.floorDeltaUsd : 0.0);
      profileStatus = 'priced';
    } else if (selectedStorageTier && selectedStorageTier.status) {
      profileStatus = selectedStorageTier.status;
    }

    return {
      osDiskMonthlyUsd: osDiskMonthly,
      osDiskStatus,
      profileStorageMonthlyUsd: profileMonthly,
      profileStorageFloorUsd: profileFloor,
      profileStorageStatus: profileStatus,
      backupMonthlyUsd: roundUsd(backupMonthlyUsd)
    };
  }

  function computeLayerD({
    userCount = 0,
    licensingDeltaPerUserMonthly = 0.0,
    externalUserAccessTier = null,
    cloudEnv = 'commercial',
    isClientOs = true,
    regionExternalRates = null,
    dualRunOneTimeUsd = 0.0,
    physicalPcBaseline = null
  } = {}) {
    const licensingMonthly = roundUsd(decMul(userCount, licensingDeltaPerUserMonthly));
    let externalUsd = 0.0;
    let externalStatus = 'not-applicable';
    let externalWarning = null;

    if (externalUserAccessTier === 'appsOnly' || externalUserAccessTier === 'desktopsAndApps') {
      if (cloudEnv !== 'commercial' || !isClientOs) {
        externalStatus = 'unavailable';
        externalUsd = null;
      } else {
        const rates = regionExternalRates || {
          appsOnly: { value: 5.50 },
          desktopsAndApps: { value: 10.00 }
        };
        if (Object.prototype.hasOwnProperty.call(rates, externalUserAccessTier)) {
          const [val, st] = resolveMeter(rates[externalUserAccessTier]);
          if (val === null) {
            externalUsd = null;
            externalStatus = st || 'unavailable';
          } else {
            externalUsd = roundUsd(decMul(userCount, val));
            externalStatus = 'priced';
            externalWarning = 'Isolate external per-user access in a separate subscription or licensed internal users will be double-charged.';
          }
        } else {
          externalUsd = null;
          externalStatus = 'unavailable';
        }
      }
    }

    let pcMonthly = 0.0;
    if (physicalPcBaseline) {
      const dev = parseDecimal(physicalPcBaseline.deviceCostUsd || 0.0);
      const acc = parseDecimal(physicalPcBaseline.accessoriesUsd || 0.0);
      const refreshMo = Math.trunc(Number(physicalPcBaseline.refreshMonths || 48));
      const support = parseDecimal(physicalPcBaseline.supportMonthlyUsd || 0.0);
      if (refreshMo <= 0) throw new RangeError('physicalPcBaseline.refreshMonths must be > 0');
      const perPc = decAdd(decDivNumber(decAdd(dev, acc), refreshMo), support);
      pcMonthly = roundUsd(decMul(perPc, userCount > 0 ? userCount : 1));
    }

    return {
      licensingDelta: licensingMonthly,
      externalUserAccess: externalUsd,
      externalUserAccessStatus: externalStatus,
      externalUserAccessWarning: externalWarning,
      dualRunOneTime: roundUsd(dualRunOneTimeUsd),
      physicalPcBaseline: pcMonthly
    };
  }

  function computeCostPerUserHour(
    recurringMonthlyTco,
    userCount,
    activeHoursPerUserMonth,
    { isUxValidated = false } = {}
  ) {
    const metricName = isUxValidated ? 'costPerGoodUserHour' : 'costPerModeledUserHour';
    if (recurringMonthlyTco === null || recurringMonthlyTco === undefined) {
      return { metricName, value: null, status: 'unavailable' };
    }
    if (userCount <= 0 || activeHoursPerUserMonth <= 0) {
      return { metricName, value: null, status: 'invalid-denominator' };
    }
    const denom = decMul(userCount, activeHoursPerUserMonth);
    const rate = decDivNumber(recurringMonthlyTco, denom);
    return { metricName, value: roundUnitHour(rate), status: 'priced' };
  }

  function sumRecurringMonthlyTco({ computeMonthly, layerB, layerD = null }) {
    if (computeMonthly === null || computeMonthly === undefined) return null;
    if (layerB.osDiskMonthlyUsd === null || layerB.osDiskMonthlyUsd === undefined) return null;
    if (layerB.profileStorageMonthlyUsd === null || layerB.profileStorageMonthlyUsd === undefined) return null;
    const parts = [
      computeMonthly,
      layerB.osDiskMonthlyUsd,
      layerB.profileStorageMonthlyUsd,
      layerB.backupMonthlyUsd || 0.0
    ];
    if (layerD) {
      parts.push(layerD.licensingDelta || 0.0);
      if (layerD.externalUserAccess === null || layerD.externalUserAccess === undefined) return null;
      parts.push(layerD.externalUserAccess);
    }
    return addUsd(...parts);
  }

  // ---------------------------------------------------------------------------
  // 6. Zero-GUID Handoff Builders
  // ---------------------------------------------------------------------------

  function buildDeployConfigSeed(cohortId, primaryCandidate, region, cloudEnv) {
    const sizing = (primaryCandidate && primaryCandidate.sizing) || {};
    const osDisk = (primaryCandidate && primaryCandidate.osDisk) || {};
    return {
      type: 'deploy-config-seed',
      seedRef: `seeds/${cohortId}.json`,
      target: (primaryCandidate && primaryCandidate.target) || 'avd-pooled',
      cloudEnvironment: cloudEnv,
      region,
      vmSku: sizing.sku !== undefined ? sizing.sku : null,
      hostCount: sizing.hosts !== undefined ? sizing.hosts : null,
      maxSessionLimit: sizing.maxSessions !== undefined ? sizing.maxSessions : null,
      osDiskType: osDisk.diskType !== undefined ? osDisk.diskType : null,
      osDiskSku: osDisk.sku !== undefined ? osDisk.sku : null,
      deployer: 'Azure/FederalAVD'
    };
  }

  function buildByoDeployerHandoff(cohortId, target, candidate, cloudEnv) {
    if (target !== 'azure-local' && target !== 'avd-hybrid') {
      throw new RangeError(`byo-deployer-handoff/v1 supports only azure-local/avd-hybrid, got ${String(target)}`);
    }
    const residuals = target === 'azure-local'
      ? [
        '31-day post-delete ARM residual on v12.2504.1001.20+.',
        'Arc Windows Server 7-day trial with 24-48h metering lag.',
        'Windows Server 2016 ESU Jan 2027 retroactive billing with 5-day lag.'
      ]
      : [
        'avd-hybrid requires dual OS + AVD Hybrid service entitlement.',
        'Arc Windows Server 7-day trial with 24-48h metering lag.',
        'No Azure autoscale deallocation on non-HCI hybrid hosts.'
      ];
    const learnUrl = target === 'azure-local' ? LEARN_DOC_LINKS.azureLocalAvd : LEARN_DOC_LINKS.avdHybrid;
    return {
      schema: 'byo-deployer-handoff/v1',
      type: 'byo-deployer-handoff/v1',
      handoffRef: `handoffs/${cohortId}-${target}.json`,
      target,
      cloudEnvironment: cloudEnv,
      teardownDependencies: [...ADR_0069_TEARDOWN_DEPENDENCIES],
      billingResiduals: residuals,
      guidanceLinks: [learnUrl],
      candidateStatus: (candidate && candidate.status) || 'partial-quote-required'
    };
  }

  function calculateWin365LicenseCount(
    edition,
    {
      userCount = 0,
      peakConcurrentUsers = 0,
      physicalPcFleet = 0,
      expectedConcurrentFailurePct = 0.0
    } = {}
  ) {
    if (edition === 'enterprise') return [Math.max(0, Math.trunc(userCount)), 'dedicated-1-to-1'];
    if (edition === 'flex-shared') return [Math.max(0, Math.trunc(userCount)), 'shared-non-persistent-1-to-1'];
    if (edition === 'flex-dedicated') {
      return [
        Math.max(Math.ceil(Math.max(0, userCount) / 3), Math.max(0, Math.trunc(peakConcurrentUsers))),
        'dedicated-3-to-1'
      ];
    }
    if (edition === 'reserve') {
      if (!(expectedConcurrentFailurePct >= 0.0 && expectedConcurrentFailurePct <= 1.0)) {
        throw new RangeError('expectedConcurrentFailurePct must be a fraction in [0.0, 1.0]');
      }
      return [Math.ceil(Math.max(0, physicalPcFleet) * expectedConcurrentFailurePct), 'reserve-contingency'];
    }
    throw new RangeError(`Unsupported Windows 365 edition: ${String(edition)}`);
  }

  function buildWin365Handoff(
    edition,
    sku,
    {
      userCount = 0,
      peakConcurrentUsers = 0,
      physicalPcFleet = 0,
      expectedConcurrentFailurePct = 0.0,
      cloudEnv = 'commercial',
      region = 'eastus2',
      networkMode = 'mhn',
      gccTopology = 'gcc-fedramp',
      burstDaysPerYear = 10
    } = {}
  ) {
    if (networkMode !== 'mhn' && networkMode !== 'anc') {
      throw new RangeError(`Unsupported networkMode: ${String(networkMode)}`);
    }
    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const cloudTopology = mapping.win365CloudTopology;
    const [licenseCount, concurrencyMode] = calculateWin365LicenseCount(edition, {
      userCount,
      peakConcurrentUsers,
      physicalPcFleet,
      expectedConcurrentFailurePct
    });

    const prerequisites = ['windows-enterprise', 'intune', 'entra-id-p1'];
    const guidanceLinks = [LEARN_DOC_LINKS.win365Overview];
    if (edition === 'reserve') guidanceLinks.push(LEARN_DOC_LINKS.win365Reserve);
    else if (edition === 'flex-dedicated' || edition === 'flex-shared') guidanceLinks.push(LEARN_DOC_LINKS.win365Flex);
    if (cloudTopology === 'gcc-gov' || cloudTopology === 'gcch-native' || cloudTopology === 'verify-with-microsoft') {
      guidanceLinks.push(LEARN_DOC_LINKS.win365Gov);
    }

    const procurementChannel = cloudTopology === 'gcch-native' ? 'EA(LSP)/AOS-G only' : 'EA/CSP/Web';
    const notes = [
      networkMode === 'mhn'
        ? 'MHN includes RAM-tiered outbound egress allowances; zero gateway Private Link.'
        : 'ANC uses customer VNet; include customer-VNet infrastructure meters for T4 FOR parity.'
    ];
    if (cloudTopology === 'gcc-gov' && networkMode === 'anc') {
      guidanceLinks.push(LEARN_DOC_LINKS.win365GccSetup);
      notes.push("Cross-tenant GCC setup requires GCCSetupTool.exe verified via Get-AuthenticodeSignature (Status -eq 'Valid', signer 'Microsoft Corporation').");
    }
    if (mapping.sovereignNotice) {
      notes.push(mapping.sovereignNotice);
    }

    const out = {
      schema: 'win365-handoff/v1',
      type: 'win365-handoff/v1',
      cloudTopology,
      edition,
      sku,
      licenseCount,
      concurrencyMode,
      networkMode,
      procurementChannel,
      prerequisites,
      guidanceLinks,
      notes,
      policyStarter: {
        displayName: `avd-ops-win365-${edition}-starter`,
        provisioningType: edition === 'flex-shared' ? 'shared' : 'dedicated',
        microsoftManagedDesktop: { managedType: 'starterManaged' },
        domainJoinConfigurations: [{ domainJoinType: 'azureADJoin', regionName: region }],
        enableSingleSignOn: true
      }
    };
    if (edition === 'reserve') {
      out.burstQuota = { burstDaysPerYear };
    }
    return out;
  }

  function buildRetainLocalHandoff(cohortId, reason = 'non-vdi-baseline') {
    return {
      type: 'retain-local',
      recordRef: `retain/${cohortId}.json`,
      reason
    };
  }

  // ---------------------------------------------------------------------------
  // 7. Three-Stage Target Placement Pipeline & Workload Plan Orchestrator
  // ---------------------------------------------------------------------------

  function isAzureLocalBuildSupported(buildId, window = AZURE_LOCAL_N6_WINDOW) {
    if (!buildId) return [true, 'no-build-specified'];
    const cleaned = String(buildId).trim().toLowerCase();
    if (cleaned.includes('23h2')) return [false, 'Azure Local 23H2 reached EOS in April 2026'];
    const digits = cleaned.replace(/\D/g, '');
    if (digits.length === 4) {
      const val = parseInt(digits, 10);
      if (val < window[0] || val > window[1]) {
        return [false, `Azure Local build ${digits} outside N-6 window (${window[0]}-${window[1]})`];
      }
      return [true, 'supported-n6'];
    }
    return [true, 'build-unparsed-verify'];
  }

  function stage1EliminateTargets(cohort, { cloudEnv, gccTopology = 'gcc-fedramp' }) {
    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const env = mapping.cloudEnvironment;
    const isNonCommercial = env !== 'commercial';
    const isAirGapped = env === 'ussec' || env === 'usnat';

    const eliminated = [];
    const removed = new Set();
    const elim = (target, stage, ruleId, citationId, reason) => {
      eliminated.push({ target, stage, ruleId, citationId, reason });
      removed.add(target);
    };

    for (const req of cohort.requestedTargets || []) {
      if (req === 'dev-box') {
        elim('dev-box', 'feasibility', 'devbox-retiring-excluded', 'ms-learn-devbox-retire', 'Microsoft Dev Box retires 2028-09-18T17:00:00Z; transition to Windows 365.');
      } else if (req === 'avd-classic') {
        elim('avd-classic', 'feasibility', 'avd-classic-retired-excluded', 'ms-learn-avd-classic-retire', 'AVD Classic retired 2026-09-30; valid strictly as C28 migration source.');
      }
    }

    const needsLocalAdmin = Boolean(cohort.needsLocalAdmin);
    const strict1to1 = Boolean(cohort.strict1to1Isolation);
    const multiSessionRequired = Boolean(cohort.multiSessionRequired);
    const osFamily = normalizeOsFamily(cohort.osFamily);
    const identityLane = String(cohort.identityLane || 'entra-id').toLowerCase();
    const gatewayPlRequired = Boolean(cohort.gatewayPrivateLinkRequired);
    const gpuRequired = Boolean(cohort.gpuRequired);
    const connectivity = String(cohort.connectivity || 'connected').toLowerCase();
    const azureLocalBuild = cohort.azureLocalBuild;
    const fullDesktopRequired = cohort.fullDesktopRequired !== undefined ? Boolean(cohort.fullDesktopRequired) : true;
    const isContingencyOnly = Boolean(cohort.isContingencyOnly);

    if (needsLocalAdmin) {
      elim('avd-pooled', 'entitlement', 'avd-pooled-needs-local-admin', 'adr-0061-pooled-admin', 'Pooled hosts cannot safely grant users local administrator privileges.');
      elim('avd-remoteapp', 'entitlement', 'avd-pooled-needs-local-admin', 'adr-0061-pooled-admin', 'RemoteApp multi-session hosts cannot grant users local administrator privileges.');
    }

    if (strict1to1) {
      elim('avd-pooled', 'feasibility', 'avd-pooled-strict-1to1', 'adr-0061-strict-1to1', 'Strict 1:1 user isolation requires personal/dedicated compute.');
      elim('avd-remoteapp', 'feasibility', 'avd-pooled-strict-1to1', 'adr-0061-strict-1to1', 'Strict 1:1 isolation precludes shared multi-session RemoteApp.');
    }

    if (fullDesktopRequired && !Boolean(cohort.remoteAppOnly)) {
      elim('avd-remoteapp', 'feasibility', 'avd-remoteapp-full-desktop', 'spec-5.1-remoteapp', 'Cohort requires full desktop session rather than single RemoteApp publishing.');
    }

    if (isNonCommercial) {
      elim(
        'win365-flex-shared',
        'sovereignty',
        'win365-flex-shared-global-only',
        'ms-learn-win365-flex-shared',
        isAirGapped ? SOVEREIGN_VERIFY_NOTICE_PY : 'Windows 365 Flex Shared is Global Cloud only and unavailable in US Gov.'
      );
    }

    if (mapping.pricingCloudKey !== 'commercial' && gpuRequired) {
      for (const t of WIN365_TARGETS) {
        if (!removed.has(t)) {
          elim(
            t,
            'sovereignty',
            'win365-gov-gpu-unavailable',
            'ms-learn-win365-gov-gpu',
            isAirGapped ? SOVEREIGN_VERIFY_NOTICE_PY : 'Windows 365 GPU Cloud PCs are unavailable in US Gov regions.'
          );
        }
      }
    }

    if (multiSessionRequired || osFamily === 'server') {
      for (const t of WIN365_TARGETS) {
        if (!removed.has(t)) {
          elim(t, 'feasibility', 'win365-single-session-only', 'ms-learn-win365-single-session', 'Windows 365 supports single-session Windows 10/11 client OS only.');
        }
      }
    }

    if (identityLane === 'entra-ds') {
      for (const t of WIN365_TARGETS) {
        if (!removed.has(t)) {
          elim(t, 'entitlement', 'win365-no-entra-ds', 'ms-learn-win365-identity', 'Windows 365 does not support Microsoft Entra Domain Services.');
        }
      }
    }

    if (gatewayPlRequired) {
      for (const t of WIN365_TARGETS) {
        if (!removed.has(t)) {
          elim(t, 'feasibility', 'win365-no-gateway-privatelink', 'ms-learn-win365-networking', 'Windows 365 does not provide gateway Private Link.');
        }
      }
    }

    if (!isContingencyOnly && !removed.has('win365-reserve') && !Boolean(cohort.includeReserveContingency)) {
      elim('win365-reserve', 'feasibility', 'win365-reserve-contingency-only', 'ms-learn-win365-reserve', 'Windows 365 Reserve is physical-PC contingency/burst only, not primary daily desktop.');
    }

    if (connectivity === 'disconnected' || isAirGapped) {
      elim('azure-local', 'feasibility', 'avd-azure-local-disconnected', 'adr-0061-azure-local-connected', 'AVD on Azure Local requires connected operations; disconnected ops unsupported.');
    } else {
      const [okBuild, buildReason] = isAzureLocalBuildSupported(azureLocalBuild);
      if (!okBuild) {
        elim('azure-local', 'feasibility', 'azure-local-eos-23h2-or-outside-n6', 'ms-learn-azure-local-n6', buildReason);
      }
    }

    if (osFamily === 'client' && multiSessionRequired) {
      elim('avd-hybrid', 'entitlement', 'avd-hybrid-no-client-multisession', 'adr-0069-hybrid-os', 'AVD Hybrid does not support Windows 10/11 client multi-session.');
    }
    if (osFamily === 'server' && (identityLane === 'entra-id' || identityLane === 'entra-only')) {
      elim('avd-hybrid', 'entitlement', 'avd-hybrid-no-entra-only-server', 'adr-0069-hybrid-identity', 'AVD Hybrid requires AD DS/hybrid identity for Windows Server hosts (no Entra-only Server).');
    }

    const feasible = VALID_TARGETS.filter((t) => !removed.has(t));
    return { feasible, eliminated };
  }

  function paretoDominates(a, b) {
    if (a.recurringMonthlyTco === null || a.recurringMonthlyTco === undefined || b.recurringMonthlyTco === null || b.recurringMonthlyTco === undefined) {
      return false;
    }
    const aVec = [
      a.recurringMonthlyTco,
      OPS_OVERHEAD_RANK[a.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[a.opsOverheadTier] : 99,
      -Math.trunc(Number(a.uxIsolationFitRank || 0)),
      -Math.trunc(Number(a.sovereignFitRank || 0))
    ];
    const bVec = [
      b.recurringMonthlyTco,
      OPS_OVERHEAD_RANK[b.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[b.opsOverheadTier] : 99,
      -Math.trunc(Number(b.uxIsolationFitRank || 0)),
      -Math.trunc(Number(b.sovereignFitRank || 0))
    ];
    let weaklyBetter = true;
    let strictlyBetter = false;
    for (let i = 0; i < 4; i++) {
      if (aVec[i] > bVec[i]) {
        weaklyBetter = false;
        break;
      }
      if (aVec[i] < bVec[i]) strictlyBetter = true;
    }
    return weaklyBetter && strictlyBetter;
  }

  function formatQuoteAlternative(cand, { primaryTco, userCount, physicalCoresHint, activeVcpuHint }) {
    const target = cand.target;
    let guidance;
    let unit;
    let breakEven = null;
    if (WIN365_TARGETS.has(target)) {
      breakEven = primaryTco !== null && primaryTco !== undefined
        ? roundUsd(decDivNumber(primaryTco, Math.max(1, userCount)))
        : null;
      guidance = breakEven !== null
        ? `Wins vs. primary if quoted <= $${breakEven.toFixed(2)}/user/mo`
        : 'Supply local override quote in $/user/mo to compare.';
      unit = '$/user/mo';
    } else if (target === 'azure-local') {
      guidance = `Supply local quote in $/physical-core/mo + $/active-vCPU/mo (hint: ${physicalCoresHint} physical cores, ${activeVcpuHint} active vCPUs).`;
      unit = '$/physical-core/mo + $/active-vCPU/mo';
    } else {
      guidance = 'Supply local override quote to evaluate recurring TCO.';
      unit = '$/month';
    }
    return {
      candidateId: cand.candidateId,
      target,
      status: 'partial-quote-required',
      billingUnit: unit,
      breakEvenPerUnitUsd: breakEven,
      guidance
    };
  }

  function isUxGateBlocked(cand) {
    const ux = cand && cand.uxGate;
    if (!ux || typeof ux !== 'object') return false;
    return ux.uxGateBlocked === true || ux.downsizeStatus === 'deferred-pending-ux-fix';
  }

  function selectStage3ParetoAndRecommendation(
    candidates,
    {
      simplicityThreshold = 0.15,
      userCount = 1,
      physicalCoresHint = 1,
      activeVcpuHint = 1
    } = {}
  ) {
    for (const cand of candidates) {
      if (cand.recurringMonthlyTco === null || cand.recurringMonthlyTco === undefined || isUxGateBlocked(cand)) {
        cand.isParetoOptimal = false;
        continue;
      }
      const dominated = candidates.some((other) => other !== cand && !isUxGateBlocked(other) && paretoDominates(other, cand));
      cand.isParetoOptimal = !dominated;
    }

    const priced = candidates.filter((c) => c.status === 'priced' && c.recurringMonthlyTco !== null && c.recurringMonthlyTco !== undefined && !isUxGateBlocked(c));
    const uxBlocked = candidates.filter((c) => c.status === 'priced' && c.recurringMonthlyTco !== null && c.recurringMonthlyTco !== undefined && isUxGateBlocked(c));
    const unpriced = candidates.filter((c) => c.status !== 'priced' || c.recurringMonthlyTco === null || c.recurringMonthlyTco === undefined);

    priced.sort((a, b) => {
      if (a.recurringMonthlyTco !== b.recurringMonthlyTco) return a.recurringMonthlyTco - b.recurringMonthlyTco;
      const ra = OPS_OVERHEAD_RANK[a.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[a.opsOverheadTier] : 99;
      const rb = OPS_OVERHEAD_RANK[b.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[b.opsOverheadTier] : 99;
      if (ra !== rb) return ra - rb;
      const da = -(C25_STANDING_RANK[(a.sizing && a.sizing.densityBasis) || 'prior'] || 0);
      const db = -(C25_STANDING_RANK[(b.sizing && b.sizing.densityBasis) || 'prior'] || 0);
      if (da !== db) return da - db;
      const tCmp = utf16Compare(a.target || '', b.target || '');
      if (tCmp !== 0) return tCmp;
      return utf16Compare((a.sizing && a.sizing.sku) || '', (b.sizing && b.sizing.sku) || '');
    });

    if (priced.length === 0) {
      return {
        primaryCandidateId: null,
        primaryStatus: 'quote-required-only',
        rationale: uxBlocked.length > 0 ? 'deferred-pending-ux-fix' : 'no-fully-priced-feasible-candidates',
        runnerUpCandidateIds: uxBlocked.map((c) => c.candidateId).concat(unpriced.map((c) => c.candidateId)),
        runnerUpSimplicityCallouts: [],
        quoteRequiredAlternatives: unpriced.map((c) => formatQuoteAlternative(c, { primaryTco: null, userCount, physicalCoresHint, activeVcpuHint }))
      };
    }

    const primary = priced[0];
    const primaryTco = Number(primary.recurringMonthlyTco);
    const primaryOpsRank = OPS_OVERHEAD_RANK[primary.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[primary.opsOverheadTier] : 99;

    const simplicityCallouts = [];
    for (let i = 1; i < priced.length; i++) {
      const cand = priced[i];
      const candOpsRank = OPS_OVERHEAD_RANK[cand.opsOverheadTier] !== undefined ? OPS_OVERHEAD_RANK[cand.opsOverheadTier] : 99;
      if (candOpsRank < primaryOpsRank) {
        const candTco = Number(cand.recurringMonthlyTco);
        const delta = roundUsd(candTco - primaryTco);
        if (primaryTco === 0.0) {
          simplicityCallouts.push({
            candidateId: cand.candidateId,
            target: cand.target,
            opsOverheadTier: cand.opsOverheadTier,
            deltaMonthlyUsd: delta,
            pctDelta: null,
            callout: `Simpler ${cand.opsOverheadTier} option is +$${delta.toFixed(2)}/mo above $0.00 primary.`
          });
        } else {
          const pct = (candTco - primaryTco) / primaryTco;
          if (pct <= simplicityThreshold) {
            const pctR = roundUsd(pct * 100.0);
            simplicityCallouts.push({
              candidateId: cand.candidateId,
              target: cand.target,
              opsOverheadTier: cand.opsOverheadTier,
              deltaMonthlyUsd: delta,
              pctDelta: pctR,
              callout: `Simpler ${cand.opsOverheadTier} option within ${pctR.toFixed(2)}% (+$${delta.toFixed(2)}/mo) of primary.`
            });
          }
        }
      }
    }

    const runnerUpIds = priced
      .slice(1, 4)
      .map((c) => c.candidateId)
      .concat(uxBlocked.map((c) => c.candidateId))
      .concat(unpriced.map((c) => c.candidateId));
    const quoteAlts = unpriced.map((c) => formatQuoteAlternative(c, { primaryTco, userCount, physicalCoresHint, activeVcpuHint }));

    return {
      primaryCandidateId: primary.candidateId,
      primaryStatus: 'priced',
      rationale: 'lowest-recurring-tco-matching-posture',
      runnerUpCandidateIds: runnerUpIds,
      runnerUpSimplicityCallouts: simplicityCallouts,
      quoteRequiredAlternatives: quoteAlts
    };
  }

  function buildAvdCandidatesForTarget(
    target,
    cohort,
    regionData,
    {
      cloudEnv,
      gccTopology,
      ahubEligibleAttested,
      inputConfidence,
      eliminated
    }
  ) {
    const isMultisession = target === 'avd-pooled' || target === 'avd-remoteapp';
    const userCount = Math.trunc(Number(cohort.userCount));
    const peakConcurrent = Math.trunc(Number(cohort.peakConcurrentUsers !== undefined ? cohort.peakConcurrentUsers : userCount));
    const cpuP95 = Number(cohort.cpuP95PerUser !== undefined ? cohort.cpuP95PerUser : 0.25);
    const memP99 = Number(cohort.memP99PerUser !== undefined ? cohort.memP99PerUser : 2.0);
    const gpuRequired = Boolean(cohort.gpuRequired);
    const vramPerUser = Number(cohort.vramPerUserGiB !== undefined ? cohort.vramPerUserGiB : 0.0);
    const osOverhead = Number(cohort.osOverheadGiB !== undefined ? cohort.osOverheadGiB : 3.0);
    const deploymentProfile = String(cohort.deploymentProfile || 'production');
    const profileP95GiB = Number(cohort.profileP95GiB !== undefined ? cohort.profileP95GiB : 10.0);
    const steadyIops = Number(cohort.steadyIopsP95 !== undefined ? cohort.steadyIopsP95 : 4.0);
    const stormIops = Number(cohort.stormIopsP95 !== undefined ? cohort.stormIopsP95 : 50.0);
    const businessDays = Math.trunc(Number(cohort.businessDays !== undefined ? cohort.businessDays : 22));
    const hourlyCurve = cohort.hourlyConcurrency !== undefined ? cohort.hourlyConcurrency : null;
    const minActiveHosts = Math.trunc(Number(cohort.minActiveHosts !== undefined ? cohort.minActiveHosts : 1));
    const minActiveOffhours = cohort.minActiveHostsOffhours !== undefined ? cohort.minActiveHostsOffhours : null;
    const sessionHostConfig = Boolean(cohort.sessionHostConfigEnabled);
    const c25Density = cohort.c25MaxPassingSessionsPerVcpu !== undefined ? cohort.c25MaxPassingSessionsPerVcpu : null;
    const c25Standing = String(cohort.c25Standing || 'prior');
    const uxValidated = (inputConfidence === 'observed' || inputConfidence === 'observed-external') && (cohort.measurementGatePassed !== false);

    const storageSizing = sizeProfileStorage({
      userCount,
      peakConcurrentUsers: peakConcurrent,
      profileP95GiB,
      steadyIopsP95: steadyIops,
      stormIopsP95: stormIops
    });
    const tierChoice = selectStorageTier(
      storageSizing.requiredGiB,
      storageSizing.peakStormIops,
      storageSizing.monthlyAvgIops,
      regionData.profileStorage || {},
      {
        throughputMibps: cohort.throughputMibps !== undefined ? cohort.throughputMibps : null,
        redundancy: String(cohort.storageRedundancy || 'LRS')
      }
    );
    const selectedTier = tierChoice.selected;

    const vms = regionData.vms || {};
    const osDisksMonthly = regionData.osDisksMonthly || {};
    const out = [];

    for (const sku of Object.keys(vms).sort(utf16Compare)) {
      const skuSpec = vms[sku];
      const sz = sizeVmSku(sku, skuSpec, {
        userCount,
        peakConcurrentUsers: peakConcurrent,
        cpuP95PerUser: cpuP95,
        memP99PerUser: memP99,
        osOverheadGib: osOverhead,
        gpuRequired,
        vramPerUserGib: vramPerUser,
        isMultisession,
        deploymentProfile,
        c25MaxPassingSessionsPerVcpu: c25Density,
        c25Standing
      });
      if (!sz.valid) {
        if (sz.eliminatedRuleId) {
          eliminated.push({
            target: `${target}:${sku}`,
            stage: 'capacity',
            ruleId: sz.eliminatedRuleId,
            citationId: 'ms-learn-avd-sizing',
            reason: sz.reason
          });
        }
        continue;
      }

      const schedule = simulateAutoscaleSchedule(userCount, sz.maxSessions, sz.hosts, {
        businessDays,
        hourlyConcurrency: hourlyCurve,
        minActiveHosts,
        minActiveHostsOffhours: minActiveOffhours,
        isPersonal: !isMultisession,
        startVmOnConnect: Boolean(cohort.startVmOnConnect)
      });
      const fiveModels = computeFiveModels(skuSpec, sz.hosts, schedule.activeHostHours, {
        ahubEligibleAttested,
        minActiveHosts: schedule.minActiveHosts
      });
      const osDisk = selectOsDisk(skuSpec, cloudEnv, {
        isPooled: isMultisession,
        sessionHostConfigEnabled: sessionHostConfig,
        gccTopology
      });
      const layerB = computeLayerBStorage({
        osDiskSelection: osDisk,
        totalHosts: sz.hosts,
        osDisksMonthly,
        selectedStorageTier: selectedTier
      });
      const layerD = computeLayerD({
        userCount,
        licensingDeltaPerUserMonthly: Number(cohort.licensingDeltaPerUserMonthly || 0.0),
        externalUserAccessTier: cohort.externalUserAccessTier || null,
        cloudEnv,
        isClientOs: normalizeOsFamily(cohort.osFamily) === 'client',
        regionExternalRates: regionData.externalUserAccessMonthly || null,
        dualRunOneTimeUsd: Number(cohort.dualRunOneTimeUsd || 0.0)
      });

      const paygMonthly = fiveModels.models.payg.monthlyUsd;
      const recurringTco = sumRecurringMonthlyTco({ computeMonthly: paygMonthly, layerB, layerD });
      const unitHr = computeCostPerUserHour(recurringTco, userCount, schedule.activeHoursPerUserMonth, {
        isUxValidated: uxValidated
      });
      const uxGate = evaluateUxGate({
        logonDurationP95Seconds: cohort.logonDurationP95Seconds !== undefined ? cohort.logonDurationP95Seconds : null,
        inputDelayP95Ms: cohort.inputDelayP95Ms !== undefined ? cohort.inputDelayP95Ms : null,
        projectedSessionsPerHost: sz.maxSessions,
        memP99GiBPerUser: memP99,
        hostMemoryGiB: sz.memoryGiB,
        osOverheadGiB: osOverhead,
        observedHostRamP99Pct: cohort.observedHostRamP99Pct !== undefined ? cohort.observedHostRamP99Pct : null,
        cpuP95CoresPerUser: cpuP95,
        hostVcpu: sz.vcpu,
        observedHostCpuP95Pct: cohort.observedHostCpuP95Pct !== undefined ? cohort.observedHostCpuP95Pct : null,
        peakStormIops: storageSizing.peakStormIops,
        targetStorageMaxIops: selectedTier && selectedTier.maxIops !== undefined ? selectedTier.maxIops : null,
        measurementGatePassed: cohort.measurementGatePassed !== undefined ? cohort.measurementGatePassed : null
      });

      const standingRank = C25_STANDING_RANK[sz.densityBasis] || 0;
      const isolationBonus = !isMultisession ? 1 : 0;
      const sovereignFit = cloudEnv !== 'commercial' ? 2 : 1;
      let status = recurringTco !== null ? 'priced' : 'partial-quote-required';
      let statusReason = null;
      if (sessionHostConfig && isMultisession) {
        status = 'partial-quote-required';
        statusReason = 'automated-host-pool-unmodeled-residual-meters';
      }

      const cand = {
        candidateId: `${target}:${sku}`,
        target,
        status,
        opsOverheadTier: OPS_OVERHEAD_TIER[target],
        uxIsolationFitRank: standingRank * 2 + isolationBonus,
        sovereignFitRank: sovereignFit,
        sizing: { ...sz, storage: storageSizing, storageTier: selectedTier },
        osDisk,
        autoscaleSchedule: schedule,
        costModels: fiveModels,
        uxGate,
        recurringMonthlyTco: recurringTco,
        costBreakdown: {
          compute: paygMonthly,
          computeMeterName: fiveModels.computeMeterName,
          osDisk: layerB.osDiskMonthlyUsd,
          profileStorage: layerB.profileStorageMonthlyUsd,
          profileStorageFloor: layerB.profileStorageFloorUsd,
          backup: layerB.backupMonthlyUsd,
          licensingDelta: layerD.licensingDelta,
          externalUserAccess: layerD.externalUserAccess,
          dualRunOneTime: layerD.dualRunOneTime,
          physicalPcBaseline: layerD.physicalPcBaseline
        }
      };
      cand[unitHr.metricName] = unitHr.value;
      if (statusReason !== null) {
        cand.statusReason = statusReason;
      }
      out.push(cand);
    }
    return out;
  }

  function buildWin365Candidate(target, cohort, regionData, { cloudEnv, gccTopology }) {
    const edition = target.slice('win365-'.length);
    const editionKeyMap = {
      enterprise: 'enterprise',
      'flex-dedicated': 'flexDedicated',
      'flex-shared': 'flexShared',
      reserve: 'reserve'
    };
    const sku = String(cohort.win365Sku || '4vcpu_16gb_128gb');
    const userCount = Math.trunc(Number(cohort.userCount));
    const peakConcurrent = Math.trunc(Number(cohort.peakConcurrentUsers !== undefined ? cohort.peakConcurrentUsers : userCount));
    const [licCount, concurrencyMode] = calculateWin365LicenseCount(edition, {
      userCount,
      peakConcurrentUsers: peakConcurrent,
      physicalPcFleet: Math.trunc(Number(cohort.physicalPcFleet !== undefined ? cohort.physicalPcFleet : userCount)),
      expectedConcurrentFailurePct: Number(cohort.expectedConcurrentFailurePct !== undefined ? cohort.expectedConcurrentFailurePct : 0.10)
    });

    const w365Data = regionData.windows365Monthly || {};
    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const isAirGapped = cloudEnv === 'ussec' || cloudEnv === 'usnat';

    let monthlyTco = null;
    let status = 'partial-quote-required';
    let reason = isAirGapped ? SOVEREIGN_VERIFY_NOTICE_PY : 'quote-required';

    if (w365Data && typeof w365Data === 'object') {
      if (Object.prototype.hasOwnProperty.call(w365Data, 'status')) {
        const [, st] = resolveMeter(w365Data);
        reason = isAirGapped ? SOVEREIGN_VERIFY_NOTICE_PY : (st || 'quote-required');
      } else {
        const edData = w365Data[editionKeyMap[edition]] || {};
        if (edData && typeof edData === 'object' && Object.prototype.hasOwnProperty.call(edData, sku)) {
          const [perLic, st] = resolveMeter(edData[sku]);
          if (perLic !== null) {
            monthlyTco = roundUsd(decMul(perLic, licCount));
            status = 'priced';
            reason = null;
          } else {
            reason = st || 'quote-required';
          }
        }
      }
    }

    return {
      candidateId: `${target}:${sku}`,
      target,
      status,
      statusReason: reason,
      opsOverheadTier: OPS_OVERHEAD_TIER[target],
      uxIsolationFitRank: 2,
      sovereignFitRank: mapping.win365CloudTopology === 'commercial-global' ? 1 : 2,
      sizing: {
        sku,
        licenseCount: licCount,
        concurrencyMode,
        densityBasis: 'prior'
      },
      recurringMonthlyTco: monthlyTco,
      costBreakdown: {
        compute: monthlyTco,
        computeMeterName: `windows365.${edition}`,
        osDisk: 0.0,
        profileStorage: 0.0,
        profileStorageFloor: 0.0,
        backup: 0.0,
        licensingDelta: 0.0,
        externalUserAccess: 0.0,
        dualRunOneTime: 0.0,
        physicalPcBaseline: 0.0
      },
      costPerModeledUserHour: null
    };
  }

  function buildHybridOrLocalCandidate(target, cohort, regionData = {}) {
    if (target === 'retain-physical-pc') {
      const pcCfg = cohort.physicalPcBaseline;
      const userCount = Math.trunc(Number(cohort.userCount));
      let monthly = null;
      let status = 'partial-quote-required';
      if (pcCfg) {
        const ld = computeLayerD({ userCount, physicalPcBaseline: pcCfg });
        monthly = ld.physicalPcBaseline;
        status = 'priced';
      }
      return {
        candidateId: 'retain-physical-pc:local',
        target,
        status,
        opsOverheadTier: OPS_OVERHEAD_TIER[target],
        uxIsolationFitRank: 1,
        sovereignFitRank: 2,
        sizing: { sku: 'physical-pc', hosts: userCount, densityBasis: 'prior' },
        recurringMonthlyTco: monthly,
        costBreakdown: {
          compute: 0.0,
          computeMeterName: 'retain-physical-pc',
          osDisk: 0.0,
          profileStorage: 0.0,
          profileStorageFloor: 0.0,
          backup: 0.0,
          licensingDelta: 0.0,
          externalUserAccess: 0.0,
          dualRunOneTime: 0.0,
          physicalPcBaseline: monthly
        },
        costPerModeledUserHour: null
      };
    }

    const userCount = Math.trunc(Number(cohort.userCount || 0));
    const hl = (regionData && typeof regionData === 'object' && regionData.hybridAndLocal && typeof regionData.hybridAndLocal === 'object')
      ? regionData.hybridAndLocal
      : {};
    let monthly = null;
    let status = 'partial-quote-required';
    let statusReason = 'quote-required';

    if (target === 'avd-hybrid' && Object.prototype.hasOwnProperty.call(hl, 'avdHybridUserFeeMonthly')) {
      const [userFee, st] = resolveMeter(hl.avdHybridUserFeeMonthly);
      if (userFee !== null) {
        monthly = roundUsd(decMul(userFee, userCount));
        status = 'priced';
        statusReason = null;
      } else if (st) {
        statusReason = st;
      }
    } else if (target === 'azure-local' && Object.prototype.hasOwnProperty.call(hl, 'azureLocalPhysicalCoreMonthly')) {
      const [coreRate, st] = resolveMeter(hl.azureLocalPhysicalCoreMonthly);
      const [vcpuRate] = Object.prototype.hasOwnProperty.call(hl, 'azureLocalActiveVcpuMonthly')
        ? resolveMeter(hl.azureLocalActiveVcpuMonthly)
        : [0.0, null];
      if (coreRate !== null) {
        const physicalCores = Math.max(1, Math.trunc(Number(cohort.physicalCores || Math.ceil(Math.max(1, userCount) / 4))));
        const activeVcpus = Math.max(0, Math.trunc(Number(cohort.activeVcpus !== undefined ? cohort.activeVcpus : userCount)));
        const coreCost = decMul(coreRate, physicalCores);
        const vcpuCost = vcpuRate !== null ? decMul(vcpuRate, activeVcpus) : parseDecimal(0);
        monthly = roundUsd(decAdd(coreCost, vcpuCost));
        status = 'priced';
        statusReason = null;
      } else if (st) {
        statusReason = st;
      }
    }

    return {
      candidateId: `${target}:byo`,
      target,
      status,
      statusReason,
      opsOverheadTier: OPS_OVERHEAD_TIER[target],
      uxIsolationFitRank: 1,
      sovereignFitRank: 2,
      sizing: { sku: 'byo-node', densityBasis: 'prior' },
      recurringMonthlyTco: monthly,
      costBreakdown: {
        compute: monthly,
        computeMeterName: `hybrid.${target}`,
        osDisk: status === 'priced' ? 0.0 : null,
        profileStorage: status === 'priced' ? 0.0 : null,
        profileStorageFloor: 0.0,
        backup: 0.0,
        licensingDelta: 0.0,
        externalUserAccess: 0.0,
        dualRunOneTime: 0.0,
        physicalPcBaseline: 0.0
      },
      costPerModeledUserHour: null
    };
  }

  function buildWorkloadPlan(
    intake,
    catalog,
    {
      overrides = null,
      c11 = null,
      exportMode = 'public-redacted',
      saltBytes = null,
      simplicityThreshold = 0.15,
      kAnonymity = 10
    } = {}
  ) {
    if (typeof kAnonymity === 'boolean' || typeof kAnonymity !== 'number' || !Number.isInteger(kAnonymity) || kAnonymity < 10) {
      throw new RangeError('kAnonymity must be an integer >= 10');
    }
    const cloudEnv = String((intake && intake.cloudEnvironment) || 'commercial').toLowerCase();
    const region = String((intake && intake.region) || 'eastus2');
    const gccTopology = String((intake && intake.gccTopology) || 'gcc-fedramp');
    const designPhilosophy = (intake && intake.designPhilosophy) || {};
    const forPreset = String(designPhilosophy.forStandingPreset || 'none');
    const ahubAttested = Boolean(designPhilosophy.ahubEligibleAttested);
    const isReusedWs = Boolean(designPhilosophy.isReusedWorkspace);
    const defaultRouting = String(designPhilosophy.defaultRouting || 'default');
    const inputConfidence = String((intake && intake.inputConfidence) || 'prior');

    const mapping = mapCloudEnvironment(cloudEnv, { gccTopology });
    const isStaleCatalog = Boolean(catalog && (catalog._stalePriceSnapshot === true || catalog._pricingStatus === 'unknown'));
    const customOverridesApplied = overrides !== null && overrides !== undefined;
    const validatedOverrides = customOverridesApplied ? validatePricingOverrides(deepClonePlain(overrides)) : null;

    let regionData = deepClonePlain(getRegionData(catalog, cloudEnv, region, { gccTopology }) || {});
    if (isStaleCatalog) {
      regionData = scrubStaleRegionData(regionData);
    }
    if (validatedOverrides) {
      regionData = applyPricingOverridesToRegionData(regionData, validatedOverrides, {
        cloudKey: mapping.pricingCloudKey,
        region,
        win365CloudTopology: mapping.win365CloudTopology
      });
    }

    const rawCohorts = Array.isArray(intake && intake.cohorts) ? [...intake.cohorts] : [];
    const { visible: visibleInputs, hasSuppressedSmallCohorts: hasSuppressed } =
      applyKAnonymityAndComplementarySuppression(rawCohorts, kAnonymity);

    const planCohorts = [];
    const effectiveCohorts = [];
    const quotaDemands = [];
    const pricedCompleteParts = [];
    const partialSubtotalParts = [];
    const dualRunParts = [];
    let unpricedCount = 0;
    let hasQuoteRequired = false;
    let hasUnknownMeters = isStaleCatalog;
    let totalEstateHosts = 0;
    let totalActiveHostHours = 0.0;
    let totalAllocatedAnfGiB = 0;
    const excludedMeters = new Set(['backup:not-modeled']);
    const unknownMeters = new Set();

    const residualUsageMeters = [
      'natGatewayPerGb',
      'privateEndpointDataProcessedPerGb',
      'privateDnsQueriesPerMillion',
      'networkInterAzEgressPerGb',
      'nvaDataProcessedPerGb',
      'dcrDropProcessingPerGb',
      'logAnalyticsExtendedRetentionPerGb',
      'logAnalyticsBasicAuxQueryPerGb',
      'monitorAlertRuleMonthly',
      'backupVaultInstanceMonthly',
      'filesSoftDeletedUsagePerGb',
      'filesOverflowSnapshotPerGb',
      'recoveryServicesVaultBaseMonthly',
      'ddosNetworkProtectionMonthly',
      'managedHsmStandardB1Hourly'
    ];
    const nsMeters = (regionData && typeof regionData === 'object' && regionData.networkAndStanding && typeof regionData.networkAndStanding === 'object')
      ? regionData.networkAndStanding
      : {};
    for (const rkey of residualUsageMeters) {
      const rval = nsMeters[rkey];
      if (rval === undefined || rval === null || (typeof rval === 'object' && Object.prototype.hasOwnProperty.call(rval, 'status') && !Object.prototype.hasOwnProperty.call(rval, 'value'))) {
        excludedMeters.add(rkey);
      }
    }

    visibleInputs.forEach((rawCohort, idx) => {
      const cohort = deepClonePlain(rawCohort);
      const rawId = String(cohort.rawId !== undefined ? cohort.rawId : (cohort.cohortId !== undefined ? cohort.cohortId : `cohort-${idx}`));
      const cohortId = generateSaltedCohortId(rawId, saltBytes);
      const personaId = String(cohort.personaId || 'knowledge-worker');
      const cConf = String(cohort.inputConfidence || inputConfidence);

      if (validatedOverrides) {
        if (validatedOverrides.physicalPcBaseline && !cohort.physicalPcBaseline) {
          cohort.physicalPcBaseline = deepClonePlain(validatedOverrides.physicalPcBaseline);
        }
        if (validatedOverrides.licensingDeltaMonthly) {
          const ldMap = validatedOverrides.licensingDeltaMonthly;
          const ldEntry = ldMap[rawId] || ldMap[personaId] || ldMap.default;
          if (ldEntry) {
            const [ldVal] = resolveMeter(ldEntry);
            if (ldVal !== null) cohort.licensingDeltaPerUserMonthly = ldVal;
          }
        }
      }
      effectiveCohorts.push(cohort);

      const { feasible: feasibleTargets, eliminated } = stage1EliminateTargets(cohort, { cloudEnv, gccTopology });
      const candidates = [];
      for (const target of feasibleTargets) {
        if (target === 'avd-pooled' || target === 'avd-personal' || target === 'avd-remoteapp') {
          candidates.push(...buildAvdCandidatesForTarget(target, cohort, regionData, {
            cloudEnv,
            gccTopology,
            ahubEligibleAttested: ahubAttested,
            inputConfidence: cConf,
            eliminated
          }));
        } else if (WIN365_TARGETS.has(target)) {
          candidates.push(buildWin365Candidate(target, cohort, regionData, { cloudEnv, gccTopology }));
        } else {
          candidates.push(buildHybridOrLocalCandidate(target, cohort, regionData));
        }
      }

      const recommendation = selectStage3ParetoAndRecommendation(candidates, {
        simplicityThreshold,
        userCount: Math.trunc(Number(cohort.userCount))
      });
      const primaryCand = candidates.find((c) => c.candidateId === recommendation.primaryCandidateId) || null;

      let handoff;
      if (primaryCand !== null) {
        const pTarget = primaryCand.target;
        if (pTarget === 'avd-pooled' || pTarget === 'avd-personal' || pTarget === 'avd-remoteapp') {
          handoff = buildDeployConfigSeed(cohortId, primaryCand, region, cloudEnv);
          const sz = primaryCand.sizing || {};
          const hosts = Math.trunc(Number(sz.hosts || 0));
          totalEstateHosts += hosts;
          const sched = primaryCand.autoscaleSchedule || {};
          totalActiveHostHours += Number(sched.activeHostHours !== undefined ? sched.activeHostHours : hosts * 730);
          const stTier = sz.storageTier;
          if (stTier && typeof stTier === 'object' && String(stTier.tier || '').startsWith('anf:')) {
            totalAllocatedAnfGiB += Math.trunc(Number(stTier.billableGiB || 0));
          }
          if (primaryCand.statusReason === 'automated-host-pool-unmodeled-residual-meters') {
            excludedMeters.add('automatedHostPool:helperVm');
            excludedMeters.add('automatedHostPool:managedHsm');
            excludedMeters.add('automatedHostPool:keepOneOrphanHosts');
          }
          quotaDemands.push({
            subscription: 'default',
            region,
            quotaFamily: sz.quotaFamily || 'unknown',
            vcpu: Math.trunc(Number(sz.totalVcpu || 0))
          });
        } else if (WIN365_TARGETS.has(pTarget)) {
          handoff = buildWin365Handoff(
            pTarget.slice('win365-'.length),
            String((primaryCand.sizing && primaryCand.sizing.sku) || '4vcpu_16gb_128gb'),
            {
              userCount: Math.trunc(Number(cohort.userCount)),
              peakConcurrentUsers: Math.trunc(Number(cohort.peakConcurrentUsers !== undefined ? cohort.peakConcurrentUsers : cohort.userCount)),
              cloudEnv,
              region,
              gccTopology
            }
          );
        } else if (pTarget === 'azure-local' || pTarget === 'avd-hybrid') {
          handoff = buildByoDeployerHandoff(cohortId, pTarget, primaryCand, cloudEnv);
        } else {
          handoff = buildRetainLocalHandoff(cohortId);
        }

        const pTco = primaryCand.recurringMonthlyTco;
        if (pTco !== null && pTco !== undefined) pricedCompleteParts.push(pTco);
        dualRunParts.push(Number(cohort.dualRunOneTimeUsd || 0.0));
      } else {
        unpricedCount += 1;
        hasQuoteRequired = true;
        const handoffReason = recommendation.rationale === 'deferred-pending-ux-fix'
          ? 'deferred-pending-ux-fix'
          : 'quote-required-only';
        handoff = buildRetainLocalHandoff(cohortId, handoffReason);
      }

      if (candidates.some((c) => c.status !== 'priced')) {
        hasQuoteRequired = true;
      }

      let currentVsRightsized = null;
      if (c11 && typeof cohort.currentPoolId === 'string') {
        const poolId = cohort.currentPoolId;
        const poolInfo = c11.hostPools && c11.hostPools[poolId] && c11.hostPools[poolId].sizing;
        if (poolInfo && primaryCand !== null) {
          const curUx = primaryCand.uxGate || {};
          currentVsRightsized = {
            currentTarget: 'avd-pooled',
            currentVmSku: poolInfo.vmSize,
            currentHostCount: poolInfo.currentHostCount,
            rightsizedTarget: primaryCand.target,
            rightsizedVmSku: primaryCand.sizing && primaryCand.sizing.sku,
            rightsizedHostCount: primaryCand.sizing && primaryCand.sizing.hosts,
            uxGateBlocked: Boolean(curUx.uxGateBlocked),
            uxBlockReasons: [...(curUx.uxBlockReasons || [])],
            downsizeStatus: curUx.downsizeStatus || 'allowed'
          };
        }
      }

      const cohortEntry = {
        cohortId,
        personaId,
        inputConfidence: cConf,
        regionalCapacityStatus: 'unknown',
        eliminatedTargets: eliminated,
        candidates,
        recommendation,
        handoff
      };
      if (currentVsRightsized !== null) {
        cohortEntry.currentVsRightsized = currentVsRightsized;
      }
      planCohorts.push(cohortEntry);
    });

    const quotaAgg = aggregateRegionalQuota(quotaDemands, (intake && intake.quotaLimits) || null);
    for (const cohortEntry of planCohorts) {
      cohortEntry.regionalCapacityStatus = quotaAgg.regionalCapacityStatus;
    }

    const forResult = (isStaleCatalog && forPreset !== 'none')
      ? {
          preset: forPreset,
          scope: 'landing-zone-estate',
          isReusedWorkspace: isReusedWs,
          nonApplesToApplesVsW365: false,
          status: 'unknown',
          monthlyUsd: null,
          components: {},
          missingMeters: ['stale_price_snapshot']
        }
      : computeForStandingLandingZone(forPreset, regionData, {
          totalEstateHosts,
          activeHostHours: totalActiveHostHours,
          isReusedWorkspace: isReusedWs,
          defaultRouting,
          allocatedAnfGiB: totalAllocatedAnfGiB
        });
    if (forResult.status !== 'priced') hasUnknownMeters = true;
    for (const m of forResult.missingMeters || []) {
      unknownMeters.add(m);
    }
    if (isStaleCatalog) {
      unknownMeters.add('stale_price_snapshot');
    }
    for (const cohortEntry of planCohorts) {
      for (const cand of cohortEntry.candidates || []) {
        if (cand.statusReason === 'automated-host-pool-unmodeled-residual-meters') {
          excludedMeters.add('automatedHostPool:helperVm');
          excludedMeters.add('automatedHostPool:managedHsm');
          excludedMeters.add('automatedHostPool:keepOneOrphanHosts');
        } else if (
          cand.status !== 'priced'
          && (cand.target === 'avd-pooled' || cand.target === 'avd-personal' || cand.target === 'avd-remoteapp')
          && cand.costBreakdown
          && cand.costBreakdown.compute === null
        ) {
          unknownMeters.add(`${cand.candidateId}:compute`);
        }
      }
    }

    const pricedTotal = (unpricedCount > 0 || hasUnknownMeters) ? null : addUsd(...pricedCompleteParts);
    const partialSubtotal = pricedCompleteParts.length > 0
      ? addUsd(...pricedCompleteParts, ...partialSubtotalParts)
      : 0.0;

    let plan = {
      schema: 'avd-workload-plan/v1',
      exportMode,
      exportable: !customOverridesApplied,
      pricingCatalogSha256: (catalog && catalog._catalogSha256) || `sha256:${'0'.repeat(64)}`,
      pricedAtUtc: (catalog && catalog.pricedAtUtc) || '',
      stalePriceSnapshot: isStaleCatalog,
      pricingBasis: customOverridesApplied
        ? 'local-override'
        : (hasQuoteRequired ? 'mixed-with-quote-required' : 'retail-list'),
      customOverridesApplied,
      hasSuppressedSmallCohorts: hasSuppressed,
      cloudEnvironment: mapping.cloudEnvironment,
      region,
      inputConfidence,
      tcoDisclosure: {
        includedForPreset: forPreset,
        includedLicensingLayer: effectiveCohorts.some((c) => Number(c.licensingDeltaPerUserMonthly || 0) > 0),
        includedDualRunLayer: effectiveCohorts.some((c) => Number(c.dualRunOneTimeUsd || 0) > 0),
        includedPhysicalPcBaseline: effectiveCohorts.some((c) => c.physicalPcBaseline !== null && c.physicalPcBaseline !== undefined),
        excludedMeters: Array.from(excludedMeters).sort(utf16Compare),
        unknownMeters: Array.from(unknownMeters).sort(utf16Compare),
        ceilingGateSeparate: true,
        survivingCohortsOnly: true,
        forStandingScope: 'landing-zone-estate'
      },
      cohorts: planCohorts,
      estateSummary: {
        pricedCompleteTotalUsd: pricedTotal,
        partialSubtotalUsd: partialSubtotal,
        unpricedCohortCount: unpricedCount,
        forStandingLandingZoneMonthlyUsd: forResult.monthlyUsd,
        hasQuoteRequiredTargets: hasQuoteRequired,
        hasUnknownMeters,
        dualRunPeakMonthUsd: dualRunParts.length > 0 ? addUsd(...dualRunParts) : 0.0,
        writtenCostEstimateCeiling744Ref: 'ceilings/written-cost-estimate-v2.json'
      }
    };
    if (mapping.sovereignNotice) {
      plan.sovereignNotice = mapping.sovereignNotice;
    }
    if (customOverridesApplied && exportMode === 'public-redacted') {
      plan = stripOverrideDollars(plan);
    }
    plan = enforceExportPolicy(plan, exportMode);
    plan.planFingerprint = computePlanFingerprint(plan);
    return plan;
  }

  // ---------------------------------------------------------------------------
  // 8. Raw-HTML-Free Markdown & Formula-Neutralized CSV Exports
  // ---------------------------------------------------------------------------

  function escapeMarkdownText(raw) {
    return String(raw === undefined || raw === null ? '' : raw)
      .replace(CONTROL_RE, '')
      .replace(/\\/g, '\\\\')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/\[/g, '\\[')
      .replace(/\]/g, '\\]');
  }

  function formatSafeMarkdownLink(label, url) {
    const safeUrl = String(url || '').trim();
    if (!/^https:\/\/[^\s<>()]+$/i.test(safeUrl)) {
      throw new WorkloadPlanError(`Refusing non-HTTPS or unsafe Markdown link URL: ${safeUrl}`);
    }
    return `[${escapeMarkdownText(label)}](${safeUrl})`;
  }

  function neutralizeCsvCell(raw) {
    const flattened = String(raw === undefined || raw === null ? '' : raw).replace(/\r\n|\r|\n/g, ' ');
    const trimmedLeading = flattened.replace(/^[ \t\f\v]+/, '');
    const dangerous = trimmedLeading.length > 0 && ['=', '+', '-', '@', '\t', '\r', '|'].includes(trimmedLeading[0]);
    const safe = (dangerous || flattened.startsWith('\t') || flattened.startsWith('\r'))
      ? `'${flattened}`
      : flattened;
    if (safe.includes(',') || safe.includes('"') || safe.includes("'")) {
      return `"${safe.replace(/"/g, '""')}"`;
    }
    return safe;
  }

  function renderWorkloadPlanMarkdown(plan, opts = {}) {
    if (!plan || typeof plan !== 'object') {
      throw new WorkloadPlanError('Workload plan object is required.');
    }
    if (plan.exportMode === 'local-attach' && opts.allowLocalAttach !== true) {
      throw new OverrideEgressError('Refusing public Markdown export of local-attach workload plan.');
    }
    const omitDollars = plan.customOverridesApplied === true || plan.exportable === false;
    const fmtDollar = (val) => {
      if (omitDollars) return '[omitted: local-override]';
      return typeof val === 'number' ? `$${val.toFixed(2)}` : 'n/a';
    };

    const lines = [
      '# AVD Workload Plan Summary',
      '',
      `- Schema: \`${escapeMarkdownText(plan.schema)}\``,
      `- Export Mode: \`${escapeMarkdownText(plan.exportMode)}\``,
      `- Cloud / Region: \`${escapeMarkdownText(plan.cloudEnvironment)}\` / \`${escapeMarkdownText(plan.region)}\``,
      `- Pricing Basis: \`${escapeMarkdownText(plan.pricingBasis)}\``,
      `- Custom Overrides Applied: \`${String(Boolean(plan.customOverridesApplied))}\``,
      `- Stale Price Snapshot: \`${String(Boolean(plan.stalePriceSnapshot))}\``,
      `- Suppressed Small Cohorts (k < 10): \`${String(Boolean(plan.hasSuppressedSmallCohorts))}\``,
      `- Plan Fingerprint: \`${escapeMarkdownText(plan.planFingerprint)}\``
    ];
    if (plan.stalePriceSnapshot) {
      lines.push('- Warning: `stale_price_snapshot` (pricing guard failed closed to `unknown`; refresh catalog before production decisions).');
    }
    if (omitDollars) {
      lines.push('- Override Notice: `customOverridesApplied=true` (`exportable=false`); exact override-derived dollar figures are omitted.');
    }
    lines.push('', '## Cohorts', '', '| Cohort ID | Persona | Primary Candidate | Status | Monthly TCO |', '|---|---|---|---|---:|');
    for (const c of plan.cohorts || []) {
      const recId = c.recommendation ? c.recommendation.primaryCandidateId : null;
      const cand = (c.candidates || []).find((x) => x.candidateId === recId) || (c.candidates || [])[0];
      const tcoText = cand ? fmtDollar(cand.recurringMonthlyTco) : 'n/a';
      lines.push(
        `| ${escapeMarkdownText(c.cohortId || 'cohort')} | ${escapeMarkdownText(c.personaId)} | ${escapeMarkdownText(recId || 'none')} | ${escapeMarkdownText(c.recommendation ? c.recommendation.primaryStatus : 'unknown')} | ${escapeMarkdownText(tcoText)} |`
      );
    }
    lines.push('', `Reference: ${formatSafeMarkdownLink('Microsoft Learn AVD Documentation', 'https://learn.microsoft.com/en-us/azure/virtual-desktop/')}`);
    lines.push('', "Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft.");
    return `${lines.join('\n')}\n`;
  }

  function renderWorkloadPlanCsv(plan, opts = {}) {
    if (!plan || typeof plan !== 'object') {
      throw new WorkloadPlanError('Workload plan object is required.');
    }
    if (plan.exportMode === 'local-attach' && opts.allowLocalAttach !== true) {
      throw new OverrideEgressError('Refusing public CSV export of local-attach workload plan.');
    }
    const omitDollars = plan.customOverridesApplied === true || plan.exportable === false;
    const rows = [
      ['CohortId', 'PersonaId', 'PrimaryCandidateId', 'Target', 'Status', 'Sku', 'Hosts', 'MonthlyTcoUsd', 'CustomOverridesApplied', 'StalePriceSnapshot']
    ];
    for (const c of plan.cohorts || []) {
      const recId = c.recommendation ? c.recommendation.primaryCandidateId : null;
      const cand = (c.candidates || []).find((x) => x.candidateId === recId) || (c.candidates || [])[0] || {};
      const sz = cand.sizing || {};
      const tcoCell = omitDollars
        ? 'omitted-local-override'
        : (typeof cand.recurringMonthlyTco === 'number' ? String(cand.recurringMonthlyTco) : 'n/a');
      rows.push([
        c.cohortId || '',
        c.personaId || '',
        recId || '',
        cand.target || '',
        c.recommendation ? c.recommendation.primaryStatus : '',
        sz.sku || '',
        sz.hosts !== undefined ? String(sz.hosts) : '',
        tcoCell,
        String(Boolean(plan.customOverridesApplied)),
        String(Boolean(plan.stalePriceSnapshot))
      ]);
    }
    return `${rows.map((r) => r.map((cell) => neutralizeCsvCell(cell)).join(',')).join('\n')}\n`;
  }

  return {
    MAX_SAFE_INT,
    MAX_JSON_BYTES,
    MAX_JSON_DEPTH,
    HOURS_PER_MONTH,
    HOURS_PER_MONTH_ANNUALIZED,
    HOURS_PER_MONTH_CEILING,
    PROFILE_PACKING_FACTOR,
    DEFAULT_HOURLY_CONCURRENCY_24,
    FOR_PRESETS,
    VALID_TARGETS,
    WIN365_TARGETS,
    EXCLUDED_NON_TARGETS,
    OPS_OVERHEAD_TIER,
    OPS_OVERHEAD_RANK,
    CANONICAL_RULE_IDS,
    ADR_0069_TEARDOWN_DEPENDENCIES,
    SOVEREIGN_VERIFY_NOTICE: SOVEREIGN_VERIFY_NOTICE_PY,
    OverrideEgressError,
    PricingError,
    WorkloadPlanError,
    roundHalfAway,
    roundUsd,
    roundUnitHour,
    toCents,
    fromCents,
    addUsd,
    mulUsd,
    utf16Compare,
    jcsDumps,
    computePlanFingerprint,
    applyKAnonymityAndComplementarySuppression,
    generateSaltedCohortId,
    hasExactOverrideDollars,
    stripOverrideDollars,
    enforceExportPolicy,
    resolveMeter,
    riHourlyFromTotal,
    normalizeOsFamily,
    parsePricingOverrides,
    mapCloudEnvironment,
    getRegionData,
    extractInterrogationRateSnapshot,
    sizeVmSku,
    sizeProfileStorage,
    selectStorageTier,
    filesV2GuardrailMinGib,
    FILES_V2_SSD_MIN_IOPS,
    FILES_V2_SSD_MIN_THROUGHPUT_MIBPS,
    FILES_V2_HDD_MIN_IOPS,
    FILES_V2_HDD_MIN_THROUGHPUT_MIBPS,
    selectOsDisk,
    aggregateRegionalQuota,
    evaluateUxGate,
    simulateAutoscaleSchedule,
    computeFiveModels,
    computeForStandingLandingZone,
    computeLayerBStorage,
    computeLayerD,
    computeCostPerUserHour,
    sumRecurringMonthlyTco,
    buildDeployConfigSeed,
    buildByoDeployerHandoff,
    calculateWin365LicenseCount,
    buildWin365Handoff,
    buildRetainLocalHandoff,
    isAzureLocalBuildSupported,
    stage1EliminateTargets,
    selectStage3ParetoAndRecommendation,
    buildWorkloadPlan,
    escapeMarkdownText,
    formatSafeMarkdownLink,
    neutralizeCsvCell,
    renderWorkloadPlanMarkdown,
    renderWorkloadPlanCsv
  };
});
