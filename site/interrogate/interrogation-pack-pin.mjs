/* Personal project, not for production, as is; not affiliated with the author's employer, Liquidware or Microsoft. MIT.
   interrogation-pack-pin.mjs: build-pinned external SHA-256 digest for the vendored avd-assess
   interrogation-pack.json snapshot (avd-ops ADR 0062). Verified via WebCrypto before JSON.parse(). */

export const PACK_ASSESS_COMMIT = 'f80c3f2bbdccde2c95637db578b1e74397c5c8dd';
export const PACK_SHA256 = '1f1a9909cc3ae95660895de3b5c061c53fdce8be6ba96c1af76036a56941cb8f';
export const PACK_BYTES = 34288;
export const PACK_URL = './interrogation-pack.json';
