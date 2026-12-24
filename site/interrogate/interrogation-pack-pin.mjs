/* Personal project, not for production, as is; not affiliated with the author's employer or Microsoft. MIT.
   interrogation-pack-pin.mjs: build-pinned external SHA-256 digest for the vendored avd-assess
   interrogation-pack.json snapshot (avd-ops ADR 0062). Verified via WebCrypto before JSON.parse(). */

export const PACK_ASSESS_COMMIT = '9d953686b9360379e22bf682b6a8c26072e1465c';
export const PACK_SHA256 = '1f1a9909cc3ae95660895de3b5c061c53fdce8be6ba96c1af76036a56941cb8f';
export const PACK_BYTES = 34288;
export const PACK_URL = './interrogation-pack.json';
