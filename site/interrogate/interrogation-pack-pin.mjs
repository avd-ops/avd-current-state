/* Read-only community tool, provided as is without warranty; not affiliated with the author's employer or Microsoft. MIT.
   interrogation-pack-pin.mjs: build-pinned external SHA-256 digest for the vendored avd-assess
   interrogation-pack.json snapshot (avd-ops ADR 0062). Verified via WebCrypto before JSON.parse(). */

export const PACK_ASSESS_COMMIT = '10ac7885e47730c12476f63d413b363d7d9200b0';
export const PACK_SHA256 = 'e1bc2a109ef62d63ff8360322e95039a6df74ae80175fa6505df0cad31af356f';
export const PACK_BYTES = 57342;
export const PACK_URL = './interrogation-pack.json';
